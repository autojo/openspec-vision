#!/usr/bin/env bash
# Regression tests for the single-loop boss runtime and single boss skill.
# Everything runs in temporary projects with stub herdr/openspec/harness
# commands; no real workspace or user configuration is touched.

set -u
# Strip outer boss/supervisor/queue settings so nested boss commands start clean.
unset BOSS_CONFIG BOSS_PROFILE BOSS_SUITE_LOCK BOSS_SUPERVISED BOSS_QUEUE_RUN_ID \
  BOSS_QUEUE_START_ID BOSS_QUEUE_LAUNCH_ID BOSS_SUPERVISOR_STOP_BASELINE BOSS_EXPLICIT_RESUME \
  BOSS_CODEX_SETTLE_QUIET_MS BOSS_CODEX_SETTLE_POLL_MS BOSS_ARTIFACT_GUARD_TIMEOUT_MS \
  BOSS_ARTIFACT_GUARD_MAX_TIMEOUT_MS BOSS_ARTIFACT_GUARD_POLL_MS
# Keep unrelated Codex settlement fixtures fast; specific tests override this.
export BOSS_CODEX_SETTLE_QUIET_MS=300

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT
REAL_OPENSPEC="$(command -v openspec || true)"
REAL_SHELL="$(command -v bash)"
REAL_GIT="$(command -v git || true)"

BIN="$TMP/bin"
HOMEDIR="$TMP/home"
STATE="$TMP/host-state"
mkdir -p "$BIN" "$HOMEDIR" "$STATE"
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1" >&2; }
check_eq() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then ok; else bad "$name: expected '$expected', got '$actual'"; fi
}
check_contains() {
  local name="$1" needle="$2" haystack="$3"
  case "$haystack" in
    *"$needle"*) ok ;;
    *) bad "$name: '$needle' not found in '$haystack'" ;;
  esac
}
check_not_contains() {
  local name="$1" needle="$2" haystack="$3"
  case "$haystack" in
    *"$needle"*) bad "$name: '$needle' unexpectedly present in '$haystack'" ;;
    *) ok ;;
  esac
}
wait_for() {
  local i=0
  while [ "$i" -lt 1200 ]; do
    if eval "$1" >/dev/null 2>&1; then return 0; fi
    i=$((i + 1))
    sleep 0.05 2>/dev/null || sleep 1
  done
  return 1
}
wait_for_bg() {
  local name="$1" condition="$2" pid="${3:-}"
  if wait_for "$condition"; then return 0; fi
  bad "$name"
  if [ -n "$pid" ]; then
    kill -9 "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  return 1
}
wait_bounded() {
  local pid="$1" seconds="${2:-20}" ticks=0 max
  max=$((seconds * 20))
  while [ "$ticks" -lt "$max" ]; do
    if ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid"
      return $?
    fi
    ticks=$((ticks + 1))
    sleep 0.05 2>/dev/null || sleep 1
  done
  kill -9 "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  return 124
}

# make_noflock_path <dir> -- a PATH with the usual tools but no flock, so the
# non-flock project run-lock fallback can be exercised.
make_noflock_path() {
  local dir="$1" cmd p
  mkdir -p "$dir"
  for cmd in bash env jq python3 git sed awk grep cut tr wc head tail cat mkdir mv rm cp ln mktemp date sleep dirname basename readlink realpath find sort uniq stat touch chmod expr seq uname id hostname sh; do
    p="$(command -v "$cmd" 2>/dev/null || true)"
    if [ -n "$p" ] && [ -x "$p" ]; then
      ln -sf "$p" "$dir/$cmd"
    fi
  done
  ln -sf "$BIN/herdr" "$dir/herdr"
  ln -sf "$BIN/openspec" "$dir/openspec"
  rm -f "$dir/flock"
}

# archive_delta_check -- verify the change delta specs apply against the current
# main specs without needing the openspec CLI. Also run by tests even when
# openspec is absent in CI.
archive_delta_check() {
  python3 - "$ROOT/openspec" <<'PY'
import glob, os, re, sys
root = sys.argv[1]
change = os.path.join(root, "changes", "boss-autonomous-loop")
specs = os.path.join(root, "specs")
retire = False
for line in open(os.path.join(change, ".openspec.yaml"), encoding="utf-8"):
    if re.match(r"\s*retire_capabilities:\s*true\s*$", line):
        retire = True

def reqs(text):
    parts = re.split(r"^### Requirement: ", text, flags=re.M)
    out = {}
    for part in parts[1:]:
        name = part.splitlines()[0].strip()
        out[name] = re.findall(r"^#### Scenario: (.+)$", part, re.M)
    return out

errors = []
for d in sorted(glob.glob(os.path.join(change, "specs", "*"))):
    if not os.path.isdir(d):
        continue
    cap = os.path.basename(d)
    delta_path = os.path.join(d, "spec.md")
    if not os.path.isfile(delta_path):
        continue
    main_path = os.path.join(specs, cap, "spec.md")
    main_reqs = reqs(open(main_path, encoding="utf-8").read()) if os.path.isfile(main_path) else {}
    text = open(delta_path, encoding="utf-8").read()
    sections = re.split(r"^## ", text, flags=re.M)
    removed = set()
    for sec in sections[1:]:
        title = sec.splitlines()[0].strip()
        body = "\n".join(sec.splitlines()[1:])
        dreq = reqs(body)
        if title.startswith("REMOVED"):
            removed.update(dreq)
            for name in dreq:
                if name not in main_reqs:
                    errors.append(f"{cap}: REMOVED requirement not in main spec: {name}")
        elif title.startswith("ADDED"):
            for name in dreq:
                if name in main_reqs:
                    errors.append(f"{cap}: ADDED requirement already exists: {name}")
        elif title.startswith("MODIFIED"):
            for name, scens in dreq.items():
                if name not in main_reqs:
                    errors.append(f"{cap}: MODIFIED requirement not in main spec: {name}")
                elif set(scens) != set(main_reqs[name]):
                    errors.append(f"{cap}: MODIFIED scenario mismatch: {name}")
    if main_reqs and set(main_reqs) <= removed and not retire:
        errors.append(f"{cap}: removes every requirement without retire_capabilities: true")
if errors:
    sys.stderr.write("\n".join(errors) + "\n")
    sys.exit(1)
print("delta specs apply cleanly")
PY
}

# --------------------------------------------------------------- stubs ---

cat >"$BIN/openspec" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  archive)
    if [ "${OPENSPEC_STUB_ARCHIVE_FAIL:-0}" = "1" ]; then
      printf 'archive validation failed\n' >&2
      exit 1
    fi
    change="${2:-}"
    if [ -d "openspec/changes/$change" ]; then
      mkdir -p openspec/changes/archive
      dest="openspec/changes/archive/$(date +%Y-%m-%d)-$change"
      mv "openspec/changes/$change" "$dest"
    fi
    exit 0
    ;;
  validate) exit 0 ;;
  status)
    printf '%s\n' '{"artifacts":[{"id":"proposal","status":"done"},{"id":"specs","status":"done"},{"id":"tasks","status":"done"}],"applyRequires":["tasks"]}'
    ;;
  instructions)
    printf '%s\n' '{"instruction":"Follow the tasks.","contextFiles":[["openspec/changes/x/proposal.md"]]}'
    ;;
  list) printf '%s\n' '[]' ;;
  *) exit 0 ;;
esac
EOF

cat >"$BIN/herdr" <<'EOF'
#!/usr/bin/env bash
log_file="${HERDR_STUB_LOG:-${TMPDIR:-/tmp}/herdr-stub.log}"
printf '%s\n' "$*" >>"$log_file"
cwd_file="${HERDR_STUB_CWD_FILE:-${TMPDIR:-/tmp}/herdr-stub.cwd}"
round_dir="${HERDR_STUB_ROUND_DIR:-${TMPDIR:-/tmp}}"
case "${1:-} ${2:-}" in
  "pane list")
    printf '{"result":{"panes":[]}}\n'
    ;;
  "workspace create")
    printf '{"result":{"workspace":{"workspace_id":"ws-1"}}}\n'
    ;;
  "tab create")
    cwd=""; label="change"; prev=""
    for a in "$@"; do
      case "$prev" in
        --cwd) cwd="$a" ;;
        --label) label="$a" ;;
      esac
      prev="$a"
    done
    [ -n "$cwd" ] && printf '%s\n' "$cwd" >"$cwd_file"
    [ "$label" != "Boss queue" ] || touch "$round_dir/queue-tab"
    printf '{"result":{"root_pane":{"pane_id":"pane-%s","tab_id":"tab-%s","workspace_id":"ws-1"},"tab":{"tab_id":"tab-%s","workspace_id":"ws-1"}}}\n' "$label" "$label" "$label"
    ;;
  "tab get")
    if [ "${3:-}" = "tab-Boss queue" ] && [ ! -f "$round_dir/queue-tab" ]; then
      exit 1
    fi
    printf '{"result":{"tab":{"tab_id":"tab-1","workspace_id":"ws-1"}}}\n'
    ;;
  "pane run")
    if [ "${HERDR_STUB_PANE_RUN_FAIL:-0}" = "1" ]; then
      printf '{"error":{"code":"pane_unavailable","message":"stub cannot run a status pane"}}\n'
      exit 1
    fi
    exit 0
    ;;
  "agent start")
    if [ -n "${HERDR_AGENT_START_LOG:-}" ]; then
      printf '%s\n' "$*" >>"$HERDR_AGENT_START_LOG"
    fi
    if [ -n "${HERDR_STUB_START_MARKER:-}" ]; then
      : >"$HERDR_STUB_START_MARKER"
    fi
    printf '{"result":{}}\n'
    ;;
  "agent wait")
    if [ -n "${HERDR_STUB_WAIT_FAIL_COUNT:-}" ]; then
      wait_file="${HERDR_STUB_WAIT_COUNT_FILE:-${TMPDIR:-/tmp}/herdr-stub-wait-count}"
      wn=0
      [ -f "$wait_file" ] && wn="$(cat "$wait_file" 2>/dev/null || printf 0)"
      wn=$((wn + 1))
      printf '%s\n' "$wn" >"$wait_file"
      if [ "$wn" -le "$HERDR_STUB_WAIT_FAIL_COUNT" ]; then
        printf '{"error":{"code":"%s","message":"stub readiness timeout"}}\n' "${HERDR_STUB_WAIT_FAIL_CODE:-timeout}"
        exit 1
      fi
    fi
    printf '{"result":{}}\n'
    ;;
  "agent send-keys")
    printf '{"result":{}}\n'
    ;;
  "agent get")
    agent_status="${HERDR_STUB_AGENT_STATUS:-idle}"
    if [ -n "${HERDR_STUB_AGENT_STATUS_FILE:-}" ] && [ -f "$HERDR_STUB_AGENT_STATUS_FILE" ]; then
      agent_status="$(cat "$HERDR_STUB_AGENT_STATUS_FILE" 2>/dev/null || printf idle)"
    fi
    printf '{"result":{"agent":{"pane_id":"pane-1","agent_status":"%s","agent_session":{"value":"%s"}}}}\n' "$agent_status" "${HERDR_STUB_SESSION_ID:-ses-stub}"
    ;;
  "tab close")
    printf '{"result":{}}\n'
    ;;
  "pane read")
    if [ -n "${HERDR_STUB_PANE_FILE:-}" ] && [ -f "$HERDR_STUB_PANE_FILE" ]; then
      cat "$HERDR_STUB_PANE_FILE"
    elif [ "${HERDR_STUB_PANE_SHOW_LAST_PROMPT:-0}" = "1" ] && [ -n "${HERDR_STUB_LAST_PROMPT_FILE:-}" ] && [ -f "$HERDR_STUB_LAST_PROMPT_FILE" ]; then
      cat "$HERDR_STUB_LAST_PROMPT_FILE"
    else
      printf 'pane ready\n'
    fi
    ;;
  "agent prompt")
    [ -f "$cwd_file" ] && cd "$(cat "$cwd_file")"
    text="${4:-}"
    if [ -n "${HERDR_STUB_LAST_PROMPT_FILE:-}" ]; then
      printf '%s\n' "$text" >"$HERDR_STUB_LAST_PROMPT_FILE"
    fi
    if [ -n "${HERDR_STUB_PROMPT_ERROR:-}" ]; then
      if [ -n "${HERDR_STUB_PROMPT_ERROR_FILE:-}" ]; then
        printf 'partial worker edit\n' >>"$HERDR_STUB_PROMPT_ERROR_FILE"
      fi
      printf '{"error":{"code":"%s","message":"stub prompt error"}}\n' "$HERDR_STUB_PROMPT_ERROR"
      exit 1
    fi
    if [ -n "${HERDR_PROMPT_TEXT_LOG:-}" ]; then
      printf '%s\n---PROMPT---\n' "$text" >>"$HERDR_PROMPT_TEXT_LOG"
    fi
    case "$text" in
      *"Explore the change"*)
        printf 'explore\n' >>"$log_file"
        change="$(printf '%s\n' "$text" | sed -n 's/.*change "\([^"]*\)".*/\1/p' | head -n 1)"
        [ -n "$change" ] || change="$(printf '%s\n' "$text" | awk 'NR==1{print $2}')"
        if [ "${HERDR_NO_ARTIFACTS:-0}" != "1" ]; then
          mkdir -p "$PWD/openspec/changes/$change/specs/core"
          printf '# Proposal %s\n' "$change" >"$PWD/openspec/changes/$change/proposal.md"
          if [ "${HERDR_NO_DESIGN:-0}" != "1" ]; then
            printf '# Design %s\n' "$change" >"$PWD/openspec/changes/$change/design.md"
          fi
          printf '# Spec\n' >"$PWD/openspec/changes/$change/specs/core/spec.md"
          printf -- '- [ ] 1.1 Implement it\n' >"$PWD/openspec/changes/$change/tasks.md"
        fi
        ;;
      *"OpenSpec apply workflow"*)
        if ls "$PWD"/openspec/changes/*/proposal.md >/dev/null 2>&1; then
          printf 'apply saw artifacts=yes\n' >>"$log_file"
        else
          printf 'apply saw artifacts=no\n' >>"$log_file"
        fi
        printf 'apply\n' >>"$log_file"
        mkdir -p "$PWD/.boss"
        printf 'applied\n' >>"$PWD/.boss/stub-applied.log"
        if [ -n "${HERDR_APPLY_EDIT_FILE:-}" ]; then
          printf 'worker-edit\n' >>"$PWD/$HERDR_APPLY_EDIT_FILE"
        fi
        if [ -n "${HERDR_APPLY_TOUCH_FILE:-}" ]; then
          touch "$HERDR_APPLY_TOUCH_FILE"
        fi
        if [ -n "${HERDR_APPLY_SLEEP_S:-}" ] && [ "${HERDR_APPLY_SLEEP_S:-0}" -gt 0 ] 2>/dev/null; then
          sleep "$HERDR_APPLY_SLEEP_S"
        fi
        if [ -n "${HERDR_CLAUDE_EXHAUST_FILE:-}" ] && { [ -z "${HERDR_CLAUDE_EXHAUST_MARKER:-}" ] || [ ! -f "$HERDR_CLAUDE_EXHAUST_MARKER" ]; }; then
          python3 -c 'import json,sys,time; now=int(time.time()); reset=now+int(sys.argv[2]); json.dump({"at":time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now)), "rate_limits":{"five_hour":{"used_percentage":95,"resets_at":reset},"seven_day":{"used_percentage":20,"resets_at":now+3600}}}, open(sys.argv[1],"w"))' "$HERDR_CLAUDE_EXHAUST_FILE" "${HERDR_CLAUDE_EXHAUST_RESET_S:-3}"
          if [ -n "${HERDR_CLAUDE_EXHAUST_MARKER:-}" ]; then : >"$HERDR_CLAUDE_EXHAUST_MARKER"; fi
        fi
        ;;
      *"test gate for change"*)
        printf 'test-fix\n' >>"$log_file"
        if [ "${HERDR_NEVER_FIX:-0}" != "1" ]; then
          touch "$PWD/fixed"
        fi
        ;;
      *"reported findings"*)
        printf 'review-fix\n' >>"$log_file"
        mkdir -p "$PWD/.boss"
        printf 'review fix applied\n' >>"$PWD/.boss/stub-review-fixed.log"
        ;;
      *"Independently review"*)
        printf 'review\n' >>"$log_file"
        if [ -n "${HERDR_REVIEW_OPERATOR_EDIT:-}" ]; then
          printf 'operator late edit\n' >>"$PWD/$HERDR_REVIEW_OPERATOR_EDIT"
        fi
        sha="$(git rev-parse HEAD 2>/dev/null || printf unknown)"
        n=0
        [ -f "$round_dir/review-count" ] && n="$(cat "$round_dir/review-count" 2>/dev/null || printf 0)"
        n=$((n + 1))
        printf '%s\n' "$n" >"$round_dir/review-count"
        if [ "${HERDR_NO_VERDICT:-0}" != "1" ]; then
          mkdir -p "$PWD/reviews"
          verdict="clean"
          findings='[]'
          findings_count="${HERDR_REVIEW_FINDINGS_COUNT:-1}"
          if [ "${HERDR_REVIEW_FINDINGS:-0}" = "1" ] && { [ "${HERDR_REVIEW_FINDINGS_ALWAYS:-0}" = "1" ] || [ "$n" -le "$findings_count" ]; }; then
            verdict="findings"
            findings='["Fix the review bug"]'
          fi
          printf '{"verdict":"%s","findings":%s,"reviewed_sha":"%s"}\n' "$verdict" "$findings" "$sha" >"$PWD/reviews/$sha-independent.json"
          printf '# Independent review by stub\n' >"$PWD/reviews/$sha-independent.md"
        fi
        ;;
      *)
        printf 'other\n' >>"$log_file"
        ;;
    esac
    if [ -n "${HERDR_PROMPT_HOOK:-}" ] && [ -x "$HERDR_PROMPT_HOOK" ]; then
      "$HERDR_PROMPT_HOOK" "$text" "$PWD" >/dev/null 2>&1 || true
    fi
    printf '{"result":{}}\n'
    ;;
  "integration install")
    printf '{"result":{}}\n'
    ;;
  "integration status")
    if [ -n "${HERDR_INTEGRATION_STATUS:-}" ]; then
      printf '%s\n' "$HERDR_INTEGRATION_STATUS"
    else
      printf 'opencode: current (v13)\nclaude: current (v11)\ncodex: current (v1)\n'
    fi
    ;;
  *)
    printf '{"result":{}}\n'
    ;;
esac
EOF

cat >"$BIN/opencode" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  --version) printf '%s\n' "${OPENCODE_STUB_VERSION:-opencode v2.1.1}" ;;
  session)
    if [ "${2:-}" = "list" ]; then
      if [ -n "${OPENCODE_STUB_SESSION_ID:-}" ] && { [ -z "${OPENCODE_STUB_SESSION_MARKER:-}" ] || [ -f "$OPENCODE_STUB_SESSION_MARKER" ]; }; then
        now_ms="$(date +%s%3N)"
        created="${OPENCODE_STUB_SESSION_CREATED_MS:-$now_ms}"
        updated="${OPENCODE_STUB_SESSION_UPDATED_MS:-$now_ms}"
        printf '[{"id":"%s","directory":"%s","created":%s,"updated":%s}]\n' "$OPENCODE_STUB_SESSION_ID" "${OPENCODE_STUB_SESSION_DIR:-$PWD}" "$created" "$updated"
        exit 0
      fi
      if [ "${OPENCODE_STUB_SESSION_WAIT_MARKER:-0}" = "1" ]; then
        # The CLI is available but the session has not appeared yet.
        printf '[]\n'
        exit 0
      fi
      # Without a configured stub session, simulate an unavailable OpenCode
      # session list so the runtime can use its explicit stub fallback.
      exit 1
    fi
    exit 0
    ;;
  api)
    if [ "${2:-}" = "get" ]; then
      api_path="${3:-}"
      case "$api_path" in
        /api/session/active)
          if [ -n "${OPENCODE_STUB_ACTIVE_JSON:-}" ]; then
            printf '%s\n' "$OPENCODE_STUB_ACTIVE_JSON"
          elif [ -n "${OPENCODE_STUB_ACTIVE_FILE:-}" ] && [ -f "$OPENCODE_STUB_ACTIVE_FILE" ]; then
            cat "$OPENCODE_STUB_ACTIVE_FILE"
          else
            printf '{"data":{}}\n'
          fi
          exit 0
          ;;
        /api/experimental/job*)
          if [ -n "${OPENCODE_STUB_JOBS_JSON:-}" ]; then
            printf '%s\n' "$OPENCODE_STUB_JOBS_JSON"
          elif [ -n "${OPENCODE_STUB_JOBS_FILE:-}" ] && [ -f "$OPENCODE_STUB_JOBS_FILE" ]; then
            cat "$OPENCODE_STUB_JOBS_FILE"
          else
            printf '{"data":[]}\n'
          fi
          exit 0
          ;;
        */message*)
          if [ -n "${OPENCODE_STUB_MESSAGES_JSON:-}" ]; then
            printf '%s\n' "$OPENCODE_STUB_MESSAGES_JSON"
            exit 0
          fi
          if [ -n "${OPENCODE_STUB_MESSAGES_FILE:-}" ] && [ -f "$OPENCODE_STUB_MESSAGES_FILE" ]; then
            cat "$OPENCODE_STUB_MESSAGES_FILE"
            exit 0
          fi
          if [ "${OPENCODE_STUB_API_SCRIPT_PATHS:-0}" != "1" ]; then
            now_ms="$(date +%s%3N)"
            printf '[{"id":"msg-u","type":"user","time":{"created":%s},"text":"stub prompt"},{"id":"msg-i","type":"idle","time":{"created":%s},"outcome":"succeeded"}]\n' "$((now_ms - 5))" "$now_ms"
            exit 0
          fi
          ;;
      esac
      if [ -n "${OPENCODE_STUB_API_SCRIPT:-}" ] && [ -x "$OPENCODE_STUB_API_SCRIPT" ]; then
        exec "$OPENCODE_STUB_API_SCRIPT" "$api_path"
      fi
      if [ -n "${OPENCODE_STUB_API_FILE:-}" ] && [ -f "$OPENCODE_STUB_API_FILE" ]; then
        cat "$OPENCODE_STUB_API_FILE"
        exit 0
      fi
      exit 1
    fi
    exit 0
    ;;
  *) exit 0 ;;
esac
EOF
cat >"$BIN/codex" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${CODEX_STUB_VERSION:-codex-cli 0.178.0}"
EOF
cat >"$BIN/claude" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${CLAUDE_STUB_VERSION:-claude 1.0.0}"
EOF
chmod +x "$BIN/openspec" "$BIN/herdr" "$BIN/opencode" "$BIN/codex" "$BIN/claude"

# Reset per-test stub state to fresh files under $TMP/run-...
new_stub_state() {
  local name="$1"
  STUB="$TMP/run-$name"
  mkdir -p "$STUB"
  export HERDR_STUB_LOG="$STUB/herdr.log"
  export HERDR_STUB_CWD_FILE="$STUB/tab.cwd"
  export HERDR_STUB_ROUND_DIR="$STUB"
  export HERDR_AGENT_START_LOG="$STUB/starts.log"
  export BOSS_OPENCODE_SESSION_WAIT_MS="${BOSS_OPENCODE_SESSION_WAIT_MS:-0}"
  : >"$HERDR_STUB_LOG"
  : >"$HERDR_AGENT_START_LOG"
}

run_boss() {
  env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" \
    BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
    bash "$ROOT/runtime/bin/boss" "$@"
}
run_boss_fail() {
  env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" \
    BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
    bash "$ROOT/runtime/bin/boss" "$@" 2>&1
}
run_boss_bg() {
  env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" \
    BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
    bash "$ROOT/runtime/bin/boss" "$@"
}

write_config() {
  local project="$1" extra="${2:-}" roles="${3:-}"
  if [ -z "$roles" ]; then
    roles='[roles]
plan = "opencode"
apply = "opencode"
boss = "opencode"'
  fi
  cat >"$project/boss.toml" <<EOF
$roles

[runners.opencode]
kind = "opencode"
model = "deepseek/deepseek-flash"
effort = "max"
apply = "/opsx-apply {change}"

[runners.codex]
kind = "codex"
model = "gpt-6.2-sol"
effort = "high"
profile = "work"
apply = "\$openspec-apply-change {change}"

[runners.claude]
kind = "claude"
model = "claude-opus-5-5"
effort = "high"
args = ["--permission-mode", "bypassPermissions"]
apply = "/openspec-apply-change {change}"

[models."deepseek/deepseek-flash"]
provider = "deepseek"
vendor = "deepseek"
billing = "metered"

[models."gpt-6.2-sol"]
provider = "openai"
vendor = "openai"
billing = "quota"

[models."claude-opus-5-5"]
provider = "anthropic"
vendor = "anthropic"
billing = "quota"

[tests]
command = "if [ -f fixed ]; then echo '2 passed, 0 failed'; else echo '1 passed, 1 failed'; exit 1; fi"
timeout_s = 10
$extra
EOF
}

make_project() {
  local dir="$1" extra="${2:-}" roles="${3:-}"
  mkdir -p "$dir/openspec/changes/archive"
  printf 'schema: spec-driven\n' >"$dir/openspec/config.yaml"
  write_config "$dir" "$extra" "$roles"
  printf '.boss/\nboss.toml\n' >"$dir/.gitignore"
  git -C "$dir" init -q
  git -C "$dir" config user.name "Explorer"
  git -C "$dir" config user.email "explorer@example.com"
  git -C "$dir" add .gitignore openspec/config.yaml
  git -C "$dir" commit -qm "initial code"
}

seed_change() {
  local project="$1" change="$2"
  mkdir -p "$project/openspec/changes/$change/specs/core"
  printf '# Proposal %s\n' "$change" >"$project/openspec/changes/$change/proposal.md"
  printf '# Design %s\n' "$change" >"$project/openspec/changes/$change/design.md"
  printf '# Spec\n' >"$project/openspec/changes/$change/specs/core/spec.md"
  printf -- '- [ ] 1.1 Do it\n' >"$project/openspec/changes/$change/tasks.md"
}

# =============================================================== tests ====

# 1. Project-local config, no global fallback, isolation.
new_stub_state config
P_A="$TMP/proj-a"
P_B="$TMP/proj-b"
mkdir -p "$P_A/openspec" "$P_B/openspec" "$HOMEDIR/.config/openspec-boss"
cat >"$HOMEDIR/.config/openspec-boss/boss.toml" <<'EOF'
[roles]
apply = "global-junk"
[runners.global-junk]
kind = "codex"
model = "global-junk-model"
EOF
cat >"$P_A/boss.toml" <<'EOF'
[roles]
apply = "a-runner"
[runners.a-runner]
kind = "codex"
model = "model-a"
[tests]
command = "echo 1 passed, 0 failed"
timeout_s = 5
EOF
cat >"$P_B/boss.toml" <<'EOF'
[roles]
apply = "b-runner"
[runners.b-runner]
kind = "claude"
model = "model-b"
[tests]
command = "echo 1 passed, 0 failed"
timeout_s = 5
EOF
out="$(run_boss config-json --project "$P_A")"
check_eq "config: A runner" "a-runner" "$(printf '%s' "$out" | jq -r '.roles.apply')"
check_eq "config: A kind" "codex" "$(printf '%s' "$out" | jq -r '.runners["a-runner"].kind')"
out="$(run_boss config-json --project "$P_B")"
check_eq "config: B runner" "b-runner" "$(printf '%s' "$out" | jq -r '.roles.apply')"
check_eq "config: B kind" "claude" "$(printf '%s' "$out" | jq -r '.runners["b-runner"].kind')"
mkdir -p "$TMP/proj-missing"
err="$(run_boss_fail config-json --project "$TMP/proj-missing")"; rc=$?
check_eq "config: missing project rejected" "1" "$rc"
check_contains "config: missing error token" "config_missing" "$err"
check_not_contains "config: missing does not use global runner" "global-junk" "$err"
check_not_contains "config: missing does not list other project" "b-runner" "$err"
check_eq "config: no global boss.toml created" "unchanged" "$(head -n 1 "$HOMEDIR/.config/openspec-boss/boss.toml" | sed 's/\[roles\]/unchanged/')"

# 2. Slim schema validation: old global tables and ACP paths rejected.
new_stub_state schema
P_OLD="$TMP/proj-old"
mkdir -p "$P_OLD"
cat >"$P_OLD/boss.toml" <<'EOF'
[roles]
apply = "x"
[runners.x]
kind = "codex"
[projects]
p = "/tmp"
EOF
err="$(run_boss_fail config-json --project "$P_OLD")"; rc=$?
check_eq "schema: old projects rejected" "1" "$rc"
check_contains "schema: legacy token" "legacy_config" "$err"
for tbl in profiles agents missions; do
  cp "$P_OLD/boss.toml" "$P_OLD/boss.toml.tmp"
  sed -i "s/^\[projects\]/[$tbl]/" "$P_OLD/boss.toml.tmp"
  mv "$P_OLD/boss.toml.tmp" "$P_OLD/boss.toml"
  err="$(run_boss_fail config-json --project "$P_OLD")"
  check_contains "schema: old $tbl rejected" "legacy_config" "$err"
done
cat >"$P_OLD/boss.toml" <<'EOF'
default = "x"
[roles]
apply = "x"
[runners.x]
kind = "codex"
EOF
err="$(run_boss_fail config-json --project "$P_OLD")"
check_contains "schema: global default rejected" "legacy_config" "$err"
cat >"$P_OLD/boss.toml" <<'EOF'
[roles]
apply = "x"
[runners.x]
start = "acp"
command = "opencode"
model = "m"
EOF
err="$(run_boss_fail config-json --project "$P_OLD")"
check_contains "schema: acp runner rejected" "acp_removed" "$err"
cat >"$P_OLD/boss.toml" <<'EOF'
[roles]
apply = "x"
[runners.x]
kind = "opencode"
model = "m"
args = ["--model", "other"]
EOF
err="$(run_boss_fail config-json --project "$P_OLD")"
check_contains "schema: duplicate model flag rejected" "invalid_runner_model" "$err"
cat >"$P_OLD/boss.toml" <<'EOF'
[roles]
apply = "x"
[runners.x]
kind = "opencode"
model = "m"
[tests]
command = "true"
timeout_s = 0
EOF
err="$(run_boss_fail config-json --project "$P_OLD")"
check_contains "schema: invalid timeout rejected" "invalid_test_timeout" "$err"
cat >"$P_OLD/boss.toml" <<'EOF'
[roles]
apply = "x"
[runners.x]
kind = "opencode"
model = "m"
[tests]
command = "echo 1 passed"
timeout_s = 5
EOF
out="$(run_boss config-json --project "$P_OLD")"
check_eq "schema: optional review omitted valid" "null" "$(printf '%s' "$out" | jq -r '.roles.review // "null"')"
cat >"$P_OLD/boss.toml" <<'EOF'
[roles]
apply = "x"
[runners.x]
kind = "opencode"
model = "m"
[review]
runner = "x"
EOF
out="$(run_boss config-json --project "$P_OLD")"
check_eq "schema: optional review runner valid" "x" "$(printf '%s' "$out" | jq -r '.review.runner')"
cat >"$P_OLD/boss.toml" <<'EOF'
[roles]
apply = "codex"
[runners.codex]
kind = "codex"
model = "gpt-6.2-sol"
effort = "high"
args = ["-c", "model_reasoning_effort=low"]
EOF
err="$(run_boss_fail config-json --project "$P_OLD")"
check_contains "schema: codex effort duplicate rejected" "invalid_runner_model" "$err"
cat >"$P_OLD/boss.toml" <<'EOF'
[roles]
apply = "codex"
[runners.codex]
kind = "codex"
model = "gpt-6.2-sol"
profile = "work"
args = ["-p", "other"]
EOF
err="$(run_boss_fail config-json --project "$P_OLD")"
check_contains "schema: codex profile duplicate rejected" "invalid_runner_model" "$err"

# 3. Generated template/gitignore, immutability and tracked warning.
new_stub_state init
P_INIT="$TMP/proj-init"
mkdir -p "$P_INIT/openspec" "$P_INIT/tests"
printf '#!/bin/sh\necho 2 passed, 0 failed\n' >"$P_INIT/tests/run.sh"
chmod +x "$P_INIT/tests/run.sh"
out="$(run_boss init --project "$P_INIT" 2>"$STUB/init.err")"
check_eq "init: created" "created" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "init: gitignored" "true" "$(printf '%s' "$out" | jq -r '.gitignored')"
check_eq "init: warns unpinned" "false" "$(printf '%s' "$out" | jq -r '.pinned')"
check_contains "init: warning names unpinned" "unpinned" "$(printf '%s' "$out" | jq -r '.warnings[0]')"
check_contains "init: stderr warning" "unpinned" "$(cat "$STUB/init.err")"
check_contains "init: template model comment" "# model =" "$(cat "$P_INIT/boss.toml")"
check_contains "init: gitignore has .boss" ".boss/" "$(cat "$P_INIT/.gitignore")"
check_contains "init: gitignore has boss.toml" "boss.toml" "$(cat "$P_INIT/.gitignore")"
check_contains "init: template has codex runner" 'kind = "codex"' "$(cat "$P_INIT/boss.toml")"
check_contains "init: template has claude runner" 'kind = "claude"' "$(cat "$P_INIT/boss.toml")"
check_contains "init: template has opencode runner" 'kind = "opencode"' "$(cat "$P_INIT/boss.toml")"
check_contains "init: claude apply uses installed skill name" 'apply = "/openspec-apply-change {change}"' "$(cat "$P_INIT/boss.toml")"
check_not_contains "init: no legacy claude apply default" '/opsx:apply' "$(cat "$P_INIT/boss.toml")"
check_eq "init: generated config validates" "plan=codex apply=opencode review=claude boss=opencode" \
  "$(run_boss config-json --project "$P_INIT" | jq -r '"plan=\(.roles.plan) apply=\(.roles.apply) review=\(.roles.review) boss=\(.roles.boss)"')"
check_contains "init: no global boss.toml path in template" "# This file is operator-owned" "$(cat "$P_INIT/boss.toml")"
h1="$(sha256sum "$P_INIT/boss.toml" | cut -d' ' -f1)"
out="$(run_boss init --project "$P_INIT")"
check_eq "init: second call exists" "exists" "$(printf '%s' "$out" | jq -r '.status')"
h2="$(sha256sum "$P_INIT/boss.toml" | cut -d' ' -f1)"
check_eq "init: existing config unchanged" "$h1" "$h2"
mkdir -p "$TMP/proj-tracked/openspec"
cp "$P_INIT/boss.toml" "$TMP/proj-tracked/boss.toml"
git -C "$TMP/proj-tracked" init -q
git -C "$TMP/proj-tracked" config user.name T
git -C "$TMP/proj-tracked" config user.email t@e
git -C "$TMP/proj-tracked" add boss.toml
git -C "$TMP/proj-tracked" commit -qm cfg
out="$(run_boss doctor --project "$TMP/proj-tracked" --json)"
check_eq "doctor: tracked config warns" "warn" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="config_tracked") | .status')"
check_contains "doctor: tracked hint names gitignore" "gitignored" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="config_tracked") | .hint')"
check_eq "doctor: did not modify config" "$h1" "$(sha256sum "$TMP/proj-tracked/boss.toml" | cut -d' ' -f1)"
# Claude apply template spelling doctor checks: advisory, read-only.
P_CLDOC="$TMP/proj-claude-doctor"
make_project "$P_CLDOC"
sed -i 's|^apply = "/openspec-apply-change {change}"|apply = "/opsx:apply {change}"|' "$P_CLDOC/boss.toml"
h_cl_legacy="$(sha256sum "$P_CLDOC/boss.toml" | cut -d' ' -f1)"
doc_cl_legacy="$(run_boss doctor --project "$P_CLDOC" --json)"
check_eq "claude doctor legacy: warning" "warn" "$(printf '%s' "$doc_cl_legacy" | jq -r '.checks[] | select(.id=="claude_apply_spelling:claude") | .status')"
cl_legacy_hint="$(printf '%s' "$doc_cl_legacy" | jq -r '.checks[] | select(.id=="claude_apply_spelling:claude") | .hint')"
check_contains "claude doctor legacy: names runner" "claude" "$cl_legacy_hint"
check_contains "claude doctor legacy: names template" "/opsx:apply {change}" "$cl_legacy_hint"
check_contains "claude doctor legacy: names expected command" "/openspec-apply-change {change}" "$cl_legacy_hint"
check_eq "claude doctor legacy: advisory not fail" "advisory" "$(printf '%s' "$doc_cl_legacy" | jq -r 'if .status == "fail" then "fail" else "advisory" end')"
check_eq "claude doctor legacy: no changed files" "false" "$(printf '%s' "$doc_cl_legacy" | jq -r '.changed_files')"
check_eq "claude doctor legacy: config byte-identical" "$h_cl_legacy" "$(sha256sum "$P_CLDOC/boss.toml" | cut -d' ' -f1)"
sed -i 's|^apply = "/opsx:apply {change}"|apply = "/openspec-apply-change {change}"|' "$P_CLDOC/boss.toml"
h_cl_valid="$(sha256sum "$P_CLDOC/boss.toml" | cut -d' ' -f1)"
doc_cl_valid="$(run_boss doctor --project "$P_CLDOC" --json)"
check_eq "claude doctor valid: ok" "ok" "$(printf '%s' "$doc_cl_valid" | jq -r '.checks[] | select(.id=="claude_apply_spelling:claude") | .status')"
check_eq "claude doctor valid: config byte-identical" "$h_cl_valid" "$(sha256sum "$P_CLDOC/boss.toml" | cut -d' ' -f1)"
sed -i 's|^apply = "/openspec-apply-change {change}"|apply = "custom-wrapper {change}"|' "$P_CLDOC/boss.toml"
h_cl_custom="$(sha256sum "$P_CLDOC/boss.toml" | cut -d' ' -f1)"
doc_cl_custom="$(run_boss doctor --project "$P_CLDOC" --json)"
check_eq "claude doctor custom: warning" "warn" "$(printf '%s' "$doc_cl_custom" | jq -r '.checks[] | select(.id=="claude_apply_spelling:claude") | .status')"
cl_custom_hint="$(printf '%s' "$doc_cl_custom" | jq -r '.checks[] | select(.id=="claude_apply_spelling:claude") | .hint')"
check_contains "claude doctor custom: names template" "custom-wrapper {change}" "$cl_custom_hint"
check_contains "claude doctor custom: names expected command" "/openspec-apply-change {change}" "$cl_custom_hint"
check_eq "claude doctor custom: advisory not fail" "advisory" "$(printf '%s' "$doc_cl_custom" | jq -r 'if .status == "fail" then "fail" else "advisory" end')"
check_eq "claude doctor custom: config byte-identical" "$h_cl_custom" "$(sha256sum "$P_CLDOC/boss.toml" | cut -d' ' -f1)"
sed -i 's|^apply = "custom-wrapper {change}"|apply = "custom-wrapper /openspec-apply-change {change}"|' "$P_CLDOC/boss.toml"
doc_cl_custom_ok="$(run_boss doctor --project "$P_CLDOC" --json)"
check_eq "claude doctor custom skill: ok" "ok" "$(printf '%s' "$doc_cl_custom_ok" | jq -r '.checks[] | select(.id=="claude_apply_spelling:claude") | .status')"
grep -v '^apply = "custom-wrapper /openspec-apply-change {change}"$' "$P_CLDOC/boss.toml" >"$P_CLDOC/boss.toml.tmp"
mv "$P_CLDOC/boss.toml.tmp" "$P_CLDOC/boss.toml"
h_cl_default="$(sha256sum "$P_CLDOC/boss.toml" | cut -d' ' -f1)"
doc_cl_default="$(run_boss doctor --project "$P_CLDOC" --json)"
check_eq "claude doctor default: ok" "ok" "$(printf '%s' "$doc_cl_default" | jq -r '.checks[] | select(.id=="claude_apply_spelling:claude") | .status')"
check_contains "claude doctor default: fallback template" "apply template: /openspec-apply-change {change}" \
  "$(printf '%s' "$doc_cl_default" | jq -r '.checks[] | select(.id=="claude_apply_spelling:claude") | .hint')"
check_eq "claude doctor default: config byte-identical" "$h_cl_default" "$(sha256sum "$P_CLDOC/boss.toml" | cut -d' ' -f1)"
P_PYTEST="$TMP/proj-pytest"
mkdir -p "$P_PYTEST/openspec"
printf '[pytest]\n' >"$P_PYTEST/pytest.ini"
run_boss init --project "$P_PYTEST" >"$STUB/init-pytest.json" 2>/dev/null
check_contains "init: detects pytest.ini" 'command = "pytest"' "$(cat "$P_PYTEST/boss.toml")"
# init followed by run must not pause because init wrote .gitignore lines.
new_stub_state init-run
P_INITRUN="$TMP/proj-init-run"
mkdir -p "$P_INITRUN/openspec" "$P_INITRUN/tests"
printf '# project ignores\n*.tmp\n' >"$P_INITRUN/.gitignore"
printf 'schema: spec-driven\n' >"$P_INITRUN/openspec/config.yaml"
printf '#!/bin/sh\necho 2 passed, 0 failed\n' >"$P_INITRUN/tests/run.sh"
chmod +x "$P_INITRUN/tests/run.sh"
git -C "$P_INITRUN" init -q
git -C "$P_INITRUN" config user.name T
git -C "$P_INITRUN" config user.email t@e
git -C "$P_INITRUN" add .gitignore openspec/config.yaml tests/run.sh
git -C "$P_INITRUN" commit -qm init
run_boss init --project "$P_INITRUN" >"$STUB/init-run.json" 2>/dev/null
check_contains "init-run: init wrote gitignore" "boss.toml" "$(cat "$P_INITRUN/.gitignore")"
check_contains "init-run: gitignore is dirty" " M .gitignore" "$(git -C "$P_INITRUN" status --porcelain)"
printf -- '- [ ] init-run-one — pending\n' >"$P_INITRUN/openspec/queue.md"
out="$(run_boss run --project "$P_INITRUN" --once --json)"
check_eq "init-run: not dirty_workspace" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "init-run: archived one" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"
init_base="$(git -C "$P_INITRUN" branch --show-current)"
check_eq "init-run: gitignore committed on base" "present" "$(git -C "$P_INITRUN" show "$init_base:.gitignore" | grep -q '^boss.toml$' && echo present || echo absent)"

# 4. Queue, goal, state, status, journal views.
new_stub_state status
P_STAT="$TMP/proj-status"
make_project "$P_STAT"
printf -- '- [ ] queued-first — pending\n- [ ] queued-second — pending\n' >"$P_STAT/openspec/queue.md"
printf '# Goal\n\nImprove reliability\n' >"$P_STAT/openspec/goal.md"
out="$(run_boss queue --project "$P_STAT" --json)"
check_eq "queue: first item" "queued-first" "$(printf '%s' "$out" | jq -r '.queue[0].change')"
check_eq "queue: next picks queued" "queued-first" "$(run_boss queue next --project "$P_STAT")"
rm -f "$P_STAT/openspec/queue.md"
out="$(run_boss status --project "$P_STAT" --json)"
check_eq "status: goal-derived next change" "improve-reliability" "$(printf '%s' "$out" | jq -r '.next_change')"
run_boss goal set "Keep the app fast" --project "$P_STAT" >/dev/null
check_contains "goal: set writes file" "Keep the app fast" "$(cat "$P_STAT/openspec/goal.md")"
run_boss journal "first note" --project "$P_STAT" >/dev/null
check_contains "journal: append visible" "first note" "$(run_boss journal --project "$P_STAT")"
# seeded state for status text and JSON
mkdir -p "$P_STAT/.boss"
jq -n --arg p "$P_STAT" '{status:"running", active_change:"seeded", phase:"test", branch:"boss/seeded",
  worker:{role:"apply",runner:"opencode",kind:"opencode",agent:"apply-seeded",model_status:"confirmed"},
  last_test:{result:"pass",count:7,failed:0}, last_review:{result:"clean",round:1},
  next_change:"queued-next"}' >"$P_STAT/.boss/state.json"
out="$(run_boss status --project "$P_STAT" --json)"
check_eq "status json: active" "seeded" "$(printf '%s' "$out" | jq -r '.active_change')"
check_eq "status json: phase" "test" "$(printf '%s' "$out" | jq -r '.phase')"
check_eq "status json: branch" "boss/seeded" "$(printf '%s' "$out" | jq -r '.branch')"
check_eq "status json: worker" "apply-seeded" "$(printf '%s' "$out" | jq -r '.worker.agent')"
check_eq "status json: last test count" "7" "$(printf '%s' "$out" | jq -r '.last_test.count')"
check_eq "status json: last review" "clean" "$(printf '%s' "$out" | jq -r '.last_review.result')"
check_eq "status json: next" "queued-next" "$(printf '%s' "$out" | jq -r '.next_change')"
jq '.next_change = "seeded"' "$P_STAT/.boss/state.json" >"$P_STAT/.boss/state.json.tmp" && mv "$P_STAT/.boss/state.json.tmp" "$P_STAT/.boss/state.json"
out="$(run_boss status --project "$P_STAT" --json)"
check_eq "status json: active never reported as next" "null" "$(printf '%s' "$out" | jq -r '.next_change // "null"')"
jq '.next_change = "queued-next"' "$P_STAT/.boss/state.json" >"$P_STAT/.boss/state.json.tmp" && mv "$P_STAT/.boss/state.json.tmp" "$P_STAT/.boss/state.json"
text="$(run_boss status --project "$P_STAT")"
check_contains "status text: active" "seeded" "$text"
check_contains "status text: phase" "test" "$text"
check_contains "status text: branch" "boss/seeded" "$text"
check_contains "status text: worker" "apply-seeded" "$text"
check_contains "status text: last test" "last test: pass" "$text"
check_contains "status text: last review" "last review: clean" "$text"
check_contains "status text: next" "queued-next" "$text"

# 5. Native workers for all three harnesses and no ACP.
new_stub_state workers
P_WORK="$TMP/proj-workers"
make_project "$P_WORK" "" $'[roles]\nplan = "codex"\napply = "opencode"\nreview = "claude"\nboss = "codex"'
seed_change "$P_WORK" "c1"
git -C "$P_WORK" add openspec/changes/c1
git -C "$P_WORK" commit -qm "seed c1"
out="$(run_boss session --project "$P_WORK")"
check_eq "workers: session codex kind" "codex" "$(printf '%s' "$out" | jq -r '.kind')"
out="$(run_boss session --project "$P_WORK" --runner claude)"
check_eq "workers: session claude kind" "claude" "$(printf '%s' "$out" | jq -r '.kind')"
out="$(HERDR_AGENT_START_LOG="$STUB/start-oc-session.log" run_boss session --project "$P_WORK" --runner opencode)"
check_eq "workers: session opencode kind" "opencode" "$(printf '%s' "$out" | jq -r '.kind')"
oc_session_starts="$(cat "$STUB/start-oc-session.log")"
check_contains "workers: session opencode --kind" "--kind opencode" "$oc_session_starts"
check_contains "workers: session opencode mini subcommand" "mini --model deepseek/deepseek-flash#max" "$oc_session_starts"
check_not_contains "workers: session opencode no unsupported --auto" "--auto" "$oc_session_starts"
out="$(run_boss plan start c1 --project "$P_WORK")"
check_eq "workers: plan codex kind" "codex" "$(printf '%s' "$out" | jq -r '.kind')"
out="$(HERDR_AGENT_START_LOG="$STUB/start-oc-plan.log" run_boss plan start c1 --project "$P_WORK" --runner opencode)"
check_eq "workers: plan opencode kind" "opencode" "$(printf '%s' "$out" | jq -r '.kind')"
oc_plan_starts="$(cat "$STUB/start-oc-plan.log")"
check_contains "workers: plan opencode --kind" "--kind opencode" "$oc_plan_starts"
check_contains "workers: plan opencode exact effort" "--model deepseek/deepseek-flash#max" "$oc_plan_starts"
out="$(run_boss review start c1 --project "$P_WORK")"
check_eq "workers: review claude kind" "claude" "$(printf '%s' "$out" | jq -r '.kind')"
out="$(HERDR_AGENT_START_LOG="$STUB/start-oc-review.log" run_boss review start c1 --project "$P_WORK" --runner opencode)"
check_eq "workers: review opencode kind" "opencode" "$(printf '%s' "$out" | jq -r '.kind')"
oc_review_starts="$(cat "$STUB/start-oc-review.log")"
check_contains "workers: review opencode --kind" "--kind opencode" "$oc_review_starts"
check_contains "workers: review opencode exact effort" "--model deepseek/deepseek-flash#max" "$oc_review_starts"
out="$(run_boss review start c1 --project "$P_WORK" --runner codex)"
check_eq "workers: review codex kind" "codex" "$(printf '%s' "$out" | jq -r '.kind')"
out="$(run_boss dispatch c1 --project "$P_WORK" --runner codex)"
check_eq "workers: apply codex kind" "codex" "$(printf '%s' "$out" | jq -r '.kind')"
P_OC_APPLY="$TMP/proj-workers-oc-apply"
make_project "$P_OC_APPLY"
seed_change "$P_OC_APPLY" "oc1"
git -C "$P_OC_APPLY" add openspec/changes/oc1
git -C "$P_OC_APPLY" commit -qm "seed oc1"
out="$(HERDR_AGENT_START_LOG="$STUB/start-oc-apply.log" run_boss dispatch oc1 --project "$P_OC_APPLY" --runner opencode)"
check_eq "workers: apply opencode kind" "opencode" "$(printf '%s' "$out" | jq -r '.kind')"
oc_apply_starts="$(cat "$STUB/start-oc-apply.log")"
check_contains "workers: apply opencode --kind" "--kind opencode" "$oc_apply_starts"
check_contains "workers: apply opencode mini subcommand" "mini --model deepseek/deepseek-flash#max" "$oc_apply_starts"
check_not_contains "workers: apply opencode no unsupported --auto" "--auto" "$oc_apply_starts"
# OpenCode mini reports Herdr agent status idle during a turn; verify the
# session timing wait and no-wait prompt submission path.
SAVE_STUB_KIND="$STUB"; SAVE_HERDR_LOG="$HERDR_STUB_LOG"; SAVE_HERDR_CWD="$HERDR_STUB_CWD_FILE"
SAVE_HERDR_ROUND="$HERDR_STUB_ROUND_DIR"; SAVE_HERDR_STARTS="$HERDR_AGENT_START_LOG"
new_stub_state opencode-settle
P_OC_SETTLE="$TMP/proj-opencode-settle"
make_project "$P_OC_SETTLE" "" $'[roles]\napply = "opencode"\nboss = "opencode"'
seed_change "$P_OC_SETTLE" "oc-settle"
git -C "$P_OC_SETTLE" add openspec/changes/oc-settle
git -C "$P_OC_SETTLE" commit -qm "seed oc-settle"
cat >"$STUB/opencode-api.sh" <<'EOF'
#!/usr/bin/env bash
count_file="$OPENCODE_STUB_API_COUNT"
n=0
[ -f "$count_file" ] && n="$(cat "$count_file" 2>/dev/null || printf 0)"
n=$((n + 1))
printf '%s\n' "$n" >"$count_file"
now="$(date +%s%3N)"
if [ "$n" -le 1 ]; then
  printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "$OPENCODE_STUB_SESSION_ID" "$now" "$((now - 10000))"
else
  printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "$OPENCODE_STUB_SESSION_ID" "$now" "$now"
fi
EOF
chmod +x "$STUB/opencode-api.sh"
out="$(HERDR_STUB_START_MARKER="$STUB/opencode-started" \
  OPENCODE_STUB_SESSION_ID=ses-oc-settle OPENCODE_STUB_SESSION_MARKER="$STUB/opencode-started" \
  OPENCODE_STUB_API_SCRIPT="$STUB/opencode-api.sh" OPENCODE_STUB_API_COUNT="$STUB/opencode-api.count" \
  run_boss dispatch oc-settle --project "$P_OC_SETTLE" --runner opencode)"
check_eq "workers: opencode settle status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "workers: opencode apply completed" "applied" "$(cat "$P_OC_SETTLE/.boss/stub-applied.log" 2>/dev/null || true)"
check_eq "workers: opencode session id stored" "ses-oc-settle" \
  "$(run_boss status --project "$P_OC_SETTLE" --json | jq -r '.worker.session_id // .workers.apply.session_id // empty')"
prompt_log="$(cat "$HERDR_STUB_LOG")"
check_contains "workers: opencode prompt submitted without wait" "agent prompt apply-oc-settle" "$prompt_log"
check_eq "workers: opencode prompt omits --wait" "0" \
  "$(grep -c 'agent prompt apply-oc-settle.*--wait' "$HERDR_STUB_LOG" || true)"
STUB="$SAVE_STUB_KIND"
export HERDR_STUB_LOG="$SAVE_HERDR_LOG" HERDR_STUB_CWD_FILE="$SAVE_HERDR_CWD" \
  HERDR_STUB_ROUND_DIR="$SAVE_HERDR_ROUND" HERDR_AGENT_START_LOG="$SAVE_HERDR_STARTS"
P_CL_APPLY="$TMP/proj-workers-cl-apply"
make_project "$P_CL_APPLY"
seed_change "$P_CL_APPLY" "cl1"
git -C "$P_CL_APPLY" add openspec/changes/cl1
git -C "$P_CL_APPLY" commit -qm "seed cl1"
out="$(HERDR_AGENT_START_LOG="$STUB/start-cl-apply.log" run_boss dispatch cl1 --project "$P_CL_APPLY" --runner claude)"
check_eq "workers: apply claude kind" "claude" "$(printf '%s' "$out" | jq -r '.kind')"
cl_apply_starts="$(cat "$STUB/start-cl-apply.log")"
check_contains "workers: apply claude --kind" "--kind claude" "$cl_apply_starts"
check_contains "workers: apply claude model arg" "--model claude-opus-5-5" "$cl_apply_starts"
starts="$(cat "$HERDR_AGENT_START_LOG")"
check_contains "workers: herdr start --kind codex" "--kind codex" "$starts"
check_contains "workers: herdr start --kind claude" "--kind claude" "$starts"
check_contains "workers: codex model arg" "--model gpt-6.2-sol" "$starts"
check_contains "workers: codex effort arg" "model_reasoning_effort=high" "$starts"
check_contains "workers: codex profile arg" "--profile work" "$starts"
check_contains "workers: codex nudge suppressed" "--config notice.hide_rate_limit_model_nudge=true" "$starts"
check_contains "workers: codex default bypass" "--dangerously-bypass-approvals-and-sandbox" "$starts"
check_contains "workers: claude model arg" "--model claude-opus-5-5" "$starts"
# Prompt/template spellings per engine.
claude_plan="$(run_boss plan start c1 --project "$P_WORK" --runner claude)"
claude_plan_prompt="$(printf '%s' "$claude_plan" | jq -r '.prompt')"
check_contains "claude plan: explore spelling" '/openspec-explore c1' "$claude_plan_prompt"
check_contains "claude plan: propose spelling" '/openspec-propose c1' "$claude_plan_prompt"
check_not_contains "claude plan: no legacy explore spelling" '/opsx:explore' "$claude_plan_prompt"
opencode_plan="$(run_boss plan start c1 --project "$P_WORK" --runner opencode)"
opencode_plan_prompt="$(printf '%s' "$opencode_plan" | jq -r '.prompt')"
check_contains "opencode plan: explore spelling" '/opsx-explore c1' "$opencode_plan_prompt"
check_contains "opencode plan: propose spelling" '/opsx-propose c1' "$opencode_plan_prompt"
claude_explore="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; explore_prompt_for claude "spell-cl"' _ "$ROOT")"
check_contains "claude explore: explore spelling" '/openspec-explore spell-cl' "$claude_explore"
check_contains "claude explore: propose spelling" '/openspec-propose spell-cl' "$claude_explore"
codex_explore="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; explore_prompt_for codex "spell-cx"' _ "$ROOT")"
check_contains "codex explore: explore spelling" '$openspec-explore spell-cx' "$codex_explore"
check_contains "codex explore: propose spelling" '$openspec-propose spell-cx' "$codex_explore"
opencode_explore="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; explore_prompt_for opencode "spell-oc"' _ "$ROOT")"
check_contains "opencode explore: explore spelling" '/opsx-explore spell-oc' "$opencode_explore"
check_contains "opencode explore: propose spelling" '/opsx-propose spell-oc' "$opencode_explore"
claude_template="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; apply_template_for claude' _ "$ROOT")"
check_eq "claude template: default apply" '/openspec-apply-change {change}' "$claude_template"
codex_template="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; apply_template_for codex' _ "$ROOT")"
check_eq "codex template: default apply unchanged" '$openspec-apply-change {change}' "$codex_template"
opencode_template="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; apply_template_for opencode' _ "$ROOT")"
check_eq "opencode template: default apply unchanged" '/opsx-apply {change}' "$opencode_template"
claude_cmd_apply="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; engine_command claude apply' _ "$ROOT")"
check_eq "claude command: apply template from table" '/openspec-apply-change {change}' "$claude_cmd_apply"
codex_cmd_apply="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; engine_command codex apply' _ "$ROOT")"
check_eq "codex command: apply template from table" '$openspec-apply-change {change}' "$codex_cmd_apply"
opencode_cmd_apply="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; engine_command opencode apply' _ "$ROOT")"
check_eq "opencode command: apply template unchanged" '/opsx-apply {change}' "$opencode_cmd_apply"
opencode_cmd_archive="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; engine_command opencode archive' _ "$ROOT")"
check_eq "opencode command: arbitrary fallback unchanged" '/opsx-archive' "$opencode_cmd_archive"
for wrong_prompt in "/opsx:explore c1" "/opsx:propose c1" "/opsx-apply c1" "/opsx-explore c1" "/opsx-propose c1"; do
  : >"$STUB/claude-plan-wrong.log"
  err="$(HERDR_AGENT_START_LOG="$STUB/claude-plan-wrong.log" run_boss_fail plan start c1 --project "$P_WORK" --runner claude --prompt "$wrong_prompt")"; rc=$?
  check_eq "claude plan: wrong spelling rejected ($wrong_prompt)" "1" "$rc"
  check_contains "claude plan: wrong spelling token ($wrong_prompt)" "plan_prompt_engine" "$err"
  check_contains "claude plan: wrong spelling expected ($wrong_prompt)" '/openspec-explore' "$err"
  check_eq "claude plan: no worker started ($wrong_prompt)" "0" \
    "$(wc -l <"$STUB/claude-plan-wrong.log" | tr -d ' ')"
done
for wrong_body in "/openspec-explore c1 /opsx:apply extra" "/openspec-explore c1 /opsx-propose extra"; do
  : >"$STUB/claude-plan-wrong-body.log"
  err="$(HERDR_AGENT_START_LOG="$STUB/claude-plan-wrong-body.log" run_boss_fail plan start c1 --project "$P_WORK" --runner claude --prompt "$wrong_body")"; rc=$?
  check_eq "claude plan: embedded legacy rejected ($wrong_body)" "1" "$rc"
  check_contains "claude plan: embedded legacy token ($wrong_body)" "plan_prompt_engine" "$err"
  check_eq "claude plan: embedded legacy no worker ($wrong_body)" "0" \
    "$(wc -l <"$STUB/claude-plan-wrong-body.log" | tr -d ' ')"
done
: >"$STUB/claude-plan-propose-first.log"
err="$(HERDR_AGENT_START_LOG="$STUB/claude-plan-propose-first.log" run_boss_fail plan start c1 --project "$P_WORK" --runner claude --prompt "/openspec-propose c1")"; rc=$?
check_eq "claude plan: correct propose-first rejected" "1" "$rc"
check_contains "claude plan: propose-first token" "plan_prompt_propose" "$err"
check_eq "claude plan: propose-first no worker" "0" \
  "$(wc -l <"$STUB/claude-plan-propose-first.log" | tr -d ' ')"
# Codex plan prompt spelling gate.
plan_out="$(run_boss plan start c1 --project "$P_WORK")"
plan_prompt="$(printf '%s' "$plan_out" | jq -r '.prompt')"
check_contains "codex plan: explore spelling" '$openspec-explore c1' "$plan_prompt"
check_contains "codex plan: propose spelling" '$openspec-propose c1' "$plan_prompt"
err="$(run_boss_fail plan start c1 --project "$P_WORK" --prompt "/opsx-explore c1")"; rc=$?
check_eq "codex plan: wrong spelling rejected" "1" "$rc"
check_contains "codex plan: wrong spelling token" "plan_prompt_engine" "$err"
# Codex doctor diagnostics read-only.
mkdir -p "$HOMEDIR/.codex"
printf 'sentinel = true\n' >"$HOMEDIR/.codex/config.toml"
codex_cfg_before="$(cat "$HOMEDIR/.codex/config.toml")"
doc_out="$(run_boss doctor --project "$P_WORK" --json)"
check_eq "codex doctor: CLI ok" "ok" "$(printf '%s' "$doc_out" | jq -r '.checks[] | select(.id=="codex_runner:codex") | .status')"
check_eq "codex doctor: integration ok" "ok" "$(printf '%s' "$doc_out" | jq -r '.checks[] | select(.id=="codex_integration:codex") | .status')"
check_eq "codex doctor: bypass warn" "warn" "$(printf '%s' "$doc_out" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .status')"
check_contains "codex doctor: bypass hint" "bypass mode" "$(printf '%s' "$doc_out" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .hint')"
check_contains "codex doctor: deny list hint" "command-pattern deny list" "$(printf '%s' "$doc_out" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .hint')"
codex_tilde='~'
check_contains "codex doctor: config.toml read-only hint" "$codex_tilde/.codex/config.toml" "$(printf '%s' "$doc_out" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .hint')"
check_eq "codex doctor: config.toml untouched" "$codex_cfg_before" "$(cat "$HOMEDIR/.codex/config.toml")"
doc_stale="$(HERDR_INTEGRATION_STATUS=$'opencode: current (v13)\nclaude: current (v11)\ncodex: stale (v1)' run_boss doctor --project "$P_WORK" --json)"
check_eq "codex doctor: stale integration fails" "fail" "$(printf '%s' "$doc_stale" | jq -r '.checks[] | select(.id=="codex_integration:codex") | .status')"
check_contains "codex doctor: stale hint" "not current" "$(printf '%s' "$doc_stale" | jq -r '.checks[] | select(.id=="codex_integration:codex") | .hint')"
doc_unknown="$(HERDR_INTEGRATION_STATUS=$'opencode: current (v13)\nclaude: current (v11)' run_boss doctor --project "$P_WORK" --json)"
check_eq "codex doctor: unknown integration fails" "fail" "$(printf '%s' "$doc_unknown" | jq -r '.checks[] | select(.id=="codex_integration:codex") | .status')"
check_contains "codex doctor: unknown hint" "no codex integration (unknown)" "$(printf '%s' "$doc_unknown" | jq -r '.checks[] | select(.id=="codex_integration:codex") | .hint')"
# Explicit sandbox / bypass precedence.
sed -i '/^profile = "work"/a args = ["--sandbox", "workspace-write"]' "$P_WORK/boss.toml"
: >"$STUB/starts-explicit.log"
HERDR_AGENT_START_LOG="$STUB/starts-explicit.log" run_boss session --project "$P_WORK" --runner codex >/dev/null
explicit_starts="$(cat "$STUB/starts-explicit.log")"
check_contains "codex explicit: sandbox kept" "--sandbox workspace-write" "$explicit_starts"
check_not_contains "codex explicit: no default bypass" "--dangerously-bypass-approvals-and-sandbox" "$explicit_starts"
doc_explicit="$(run_boss doctor --project "$P_WORK" --json)"
check_eq "codex doctor: explicit sandbox ok" "ok" "$(printf '%s' "$doc_explicit" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .status')"
check_contains "codex doctor: explicit sandbox hint" "explicit sandbox/approval flag" "$(printf '%s' "$doc_explicit" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .hint')"
# No duplicate bypass flag when args already carry it.
sed -i 's|^args = \["--sandbox", "workspace-write"\]|args = ["--dangerously-bypass-approvals-and-sandbox"]|' "$P_WORK/boss.toml"
: >"$STUB/starts-duplicate.log"
HERDR_AGENT_START_LOG="$STUB/starts-duplicate.log" run_boss session --project "$P_WORK" --runner codex >/dev/null
dup_starts="$(cat "$STUB/starts-duplicate.log")"
check_eq "codex duplicate bypass: exactly once" "1" "$(printf '%s' "$dup_starts" | grep -o -- '--dangerously-bypass-approvals-and-sandbox' | wc -l | tr -d ' ')"
# Explicit rate-limit nudge setting precedence for -c/--config spellings.
while IFS='|' read -r nudge_label nudge_args_json nudge_token; do
  [ -n "$nudge_label" ] || continue
  sed -i "s|^args = .*|args = $nudge_args_json|" "$P_WORK/boss.toml"
  : >"$STUB/starts-nudge.log"
  HERDR_AGENT_START_LOG="$STUB/starts-nudge.log" run_boss session --project "$P_WORK" --runner codex >/dev/null
  nudge_starts="$(cat "$STUB/starts-nudge.log")"
  check_eq "codex nudge explicit: exactly once ($nudge_label)" "1" \
    "$(printf '%s' "$nudge_starts" | grep -o 'notice.hide_rate_limit_model_nudge' | wc -l | tr -d ' ')"
  check_contains "codex nudge explicit: kept ($nudge_label)" "$nudge_token" "$nudge_starts"
done <<'EOF'
long-false|["--config", "notice.hide_rate_limit_model_nudge=false"]|--config notice.hide_rate_limit_model_nudge=false
short-false|["-c", "notice.hide_rate_limit_model_nudge=false"]|-c notice.hide_rate_limit_model_nudge=false
long-eq-true|["--config=notice.hide_rate_limit_model_nudge=true"]|--config=notice.hide_rate_limit_model_nudge=true
short-eq-true|["-cnotice.hide_rate_limit_model_nudge=true"]|-cnotice.hide_rate_limit_model_nudge=true
EOF
check_eq "codex nudge: config.toml untouched by start args" "$codex_cfg_before" "$(cat "$HOMEDIR/.codex/config.toml")"
sed -i 's|^args = .*|args = ["--dangerously-bypass-approvals-and-sandbox"]|' "$P_WORK/boss.toml"
NOCODEX="$TMP/nocodex-bin"
make_noflock_path "$NOCODEX"
doc_nocodex="$(env PATH="$NOCODEX" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" bash "$ROOT/runtime/bin/boss" doctor --project "$P_WORK" --json)"
check_eq "codex doctor: missing CLI fails" "fail" "$(printf '%s' "$doc_nocodex" | jq -r '.checks[] | select(.id=="codex_runner:codex") | .status')"
check_contains "codex doctor: missing CLI hint" "codex CLI on PATH" "$(printf '%s' "$doc_nocodex" | jq -r '.checks[] | select(.id=="codex_runner:codex") | .hint')"
check_eq "runtime: no ACP wrapper" "absent" "$([ -e "$ROOT/runtime/bin/boss-acp" ] && echo present || echo absent)"
check_eq "runtime: no ACP python" "absent" "$([ -e "$ROOT/runtime/lib/boss_acp.py" ] && echo present || echo absent)"
check_eq "runtime: no ACP process start" "0" "$(grep -R -l 'boss-acp\|boss_acp' "$ROOT/runtime/bin" "$ROOT/runtime/lib" 2>/dev/null | wc -l | tr -d ' ')"
check_contains "removed acp-event command fails cleanly" "command_removed" "$(run_boss_fail acp-event x 2>&1)"

# 6. Model verification fixtures for all three harnesses.
new_stub_state model
P_MODEL="$TMP/proj-model"
make_project "$P_MODEL"
seed_change "$P_MODEL" "m1"
git -C "$P_MODEL" add openspec/changes/m1
git -C "$P_MODEL" commit -qm "seed m1"
mkdir -p "$STUB/codex/2026/12/18" "$STUB/claude"
cat >"$STUB/codex/2026/12/18/rollout-ses-stub.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"ses-stub"}}
{"type":"turn_context","payload":{"model":"gpt-6.2-sol","reasoning_effort":"high"}}
EOF
cat >"$STUB/claude/ses-stub.jsonl" <<'EOF'
{"type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":2}}}
EOF
cat >"$STUB/opencode-api.json" <<'EOF'
{"model":{"id":"deepseek/deepseek-flash"},"variant":"max","cost":0.01,"tokens":{"input":1,"output":2}}
EOF
reset_project_branch() {
  git -C "$P_MODEL" checkout -q master 2>/dev/null || true
  git -C "$P_MODEL" branch -D "boss/$1" >/dev/null 2>&1 || true
  rm -rf "$P_MODEL/.boss"
}
run_dispatch_model() {
  local kind="$1" env_extra="$2"
  reset_project_branch m1
  # shellcheck disable=SC2086
  env $env_extra PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" \
    BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
    bash "$ROOT/runtime/bin/boss" dispatch m1 --project "$P_MODEL" --runner "$kind"
}
out="$(run_dispatch_model codex "BOSS_CODEX_SESSIONS_DIR=$STUB/codex")"
check_eq "model codex: confirmed" "confirmed" "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "model codex: source" "codex_session" "$(printf '%s' "$out" | jq -r '.model.source')"
check_eq "model codex: effort confirmed" "confirmed" "$(printf '%s' "$out" | jq -r '.model.effort_status')"
check_eq "model codex: effort value" "high" "$(printf '%s' "$out" | jq -r '.model.effort_confirmed')"
out="$(run_dispatch_model claude "BOSS_CLAUDE_PROJECTS_DIR=$STUB/claude")"
check_eq "model claude: confirmed" "confirmed" "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "model claude: source" "claude_transcript" "$(printf '%s' "$out" | jq -r '.model.source')"
check_eq "model claude: missing effort unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model.effort_status')"
check_eq "model claude: effort_confirmed null" "null" "$(printf '%s' "$out" | jq -r '.model.effort_confirmed // "null"')"
out="$(run_dispatch_model opencode "OPENCODE_STUB_API_FILE=$STUB/opencode-api.json")"
check_eq "model opencode: confirmed" "confirmed" "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "model opencode: source" "opencode_session" "$(printf '%s' "$out" | jq -r '.model.source')"
check_eq "model opencode: effort confirmed" "confirmed" "$(printf '%s' "$out" | jq -r '.model.effort_status')"
check_eq "model opencode: effort_confirmed value" "max" "$(printf '%s' "$out" | jq -r '.model.effort_confirmed')"
out="$(run_dispatch_model codex "BOSS_CODEX_SESSIONS_DIR=$STUB/empty-codex")"
check_eq "model codex: missing record unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "model codex: missing confirmed null" "null" "$(printf '%s' "$out" | jq -r '.model.confirmed // "null"')"
check_eq "model codex: quota apply continues unverifiable" "started" "$(printf '%s' "$out" | jq -r '.status')"
mkdir -p "$STUB/unknown-codex"
printf '{"type":"session_meta","payload":{"id":"ses-stub"}}\n{"type":"weird","payload":{"foo":"bar"}}\n' >"$STUB/unknown-codex/rollout-ses-stub.jsonl"
out="$(run_dispatch_model codex "BOSS_CODEX_SESSIONS_DIR=$STUB/unknown-codex")"
check_eq "model codex: unknown record unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model.status')"
mkdir -p "$STUB/claude-unknown"
printf '{"type":"weird","sessionId":"ses-stub"}\n' >"$STUB/claude-unknown/ses-stub.jsonl"
out="$(run_dispatch_model claude "BOSS_CLAUDE_PROJECTS_DIR=$STUB/claude-unknown")"
check_eq "model claude: unknown transcript unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model.status')"
out="$(run_dispatch_model claude "BOSS_CLAUDE_PROJECTS_DIR=$STUB/no-claude")"
check_eq "model claude: missing transcript unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model.status')"
out="$(run_dispatch_model opencode "OPENCODE_STUB_API_FILE=$STUB/no-opencode.json")"
check_eq "model opencode: missing api unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model.status')"
printf '{"foo":"bar"}\n' >"$STUB/opencode-unknown.json"
out="$(run_dispatch_model opencode "OPENCODE_STUB_API_FILE=$STUB/opencode-unknown.json")"
check_eq "model opencode: unknown api unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model.status')"
# Codex missing-effort fixture: matching model, no effort in the record.
cat >"$STUB/codex/2026/12/18/rollout-ses-noeffort.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"ses-noeffort"}}
{"type":"turn_context","payload":{"model":"gpt-6.2-sol"}}
EOF
reset_project_branch m1
out="$(env BOSS_CODEX_SESSIONS_DIR="$STUB/codex" HERDR_STUB_SESSION_ID=ses-noeffort PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 bash "$ROOT/runtime/bin/boss" dispatch m1 --project "$P_MODEL" --runner codex)"
check_eq "model codex: missing effort status" "confirmed" "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "model codex: missing effort unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model.effort_status')"
check_eq "model codex: missing effort_confirmed null" "null" "$(printf '%s' "$out" | jq -r '.model.effort_confirmed // "null"')"
# mismatch fixtures
cat >"$STUB/codex/2026/12/18/rollout-ses-mismatch.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"ses-mismatch"}}
{"type":"turn_context","payload":{"model":"other-model","reasoning_effort":"low"}}
EOF
reset_project_branch m1
out="$(env BOSS_CODEX_SESSIONS_DIR="$STUB/codex" HERDR_STUB_SESSION_ID=ses-mismatch PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 bash "$ROOT/runtime/bin/boss" dispatch m1 --project "$P_MODEL" --runner codex)"
check_eq "model codex: mismatch" "mismatch" "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "model codex: mismatch confirmed null" "null" "$(printf '%s' "$out" | jq -r '.model.confirmed // "null"')"
check_eq "model codex: mismatch actual" "other-model" "$(printf '%s' "$out" | jq -r '.model.actual')"
check_eq "model codex: mismatch effort_status independent" "mismatch" "$(printf '%s' "$out" | jq -r '.model.effort_status')"
check_eq "model codex: raw mismatch effort_status independent" "mismatch" "$(printf '%s' "$out" | jq -r '.model_verification.effort_status')"
cat >"$STUB/codex/2026/12/18/rollout-ses-drift.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"ses-drift"}}
{"type":"turn_context","payload":{"model":"gpt-6.2-sol","reasoning_effort":"high"}}
{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-6-luna","reasoning_effort":"medium"}}}
EOF
reset_project_branch m1
out="$(env BOSS_CODEX_SESSIONS_DIR="$STUB/codex" HERDR_STUB_SESSION_ID=ses-drift PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 bash "$ROOT/runtime/bin/boss" dispatch m1 --project "$P_MODEL" --runner codex)"
check_eq "model codex: latest settings drift status" "mismatch" "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "model codex: latest settings drift actual" "gpt-6-luna" "$(printf '%s' "$out" | jq -r '.model.actual')"
mkdir -p "$STUB/claude-mismatch"
printf '{"type":"assistant","sessionId":"ses-mismatch","message":{"model":"other-claude"}}\n' >"$STUB/claude-mismatch/ses-mismatch.jsonl"
reset_project_branch m1
out="$(env BOSS_CLAUDE_PROJECTS_DIR="$STUB/claude-mismatch" HERDR_STUB_SESSION_ID=ses-mismatch PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 bash "$ROOT/runtime/bin/boss" dispatch m1 --project "$P_MODEL" --runner claude)"
check_eq "model claude: mismatch" "mismatch" "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "model claude: mismatch actual" "other-claude" "$(printf '%s' "$out" | jq -r '.model.actual')"
check_eq "model claude: mismatch missing effort unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model_verification.effort_status')"
check_eq "model claude: mismatch state effort unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model.effort_status')"
printf '{"model":{"id":"other/model"},"variant":"max"}\n' >"$STUB/opencode-mismatch.json"
reset_project_branch m1
out="$(env OPENCODE_STUB_API_FILE="$STUB/opencode-mismatch.json" PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 bash "$ROOT/runtime/bin/boss" dispatch m1 --project "$P_MODEL" --runner opencode)"
check_eq "model opencode: mismatch" "mismatch" "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "model opencode: mismatch actual" "other/model" "$(printf '%s' "$out" | jq -r '.model.actual')"
check_eq "model opencode: mismatch effort stays confirmed" "confirmed" "$(printf '%s' "$out" | jq -r '.model_verification.effort_status')"
check_eq "model opencode: mismatch state effort confirmed" "confirmed" "$(printf '%s' "$out" | jq -r '.model.effort_status')"
check_eq "model opencode: mismatch effort_confirmed set" "max" "$(printf '%s' "$out" | jq -r '.model.effort_confirmed')"
check_eq "model opencode: mismatch raw effort set" "max" "$(printf '%s' "$out" | jq -r '.model_verification.effort')"
# model list reports pinned + provider/vendor/billing metadata for Codex.
out="$(run_boss model list --project "$P_MODEL" --json)"
check_eq "model list: codex pinned" "true" "$(printf '%s' "$out" | jq -r '.runners[] | select(.runner=="codex") | .pinned')"
check_eq "model list: codex provider" "openai" "$(printf '%s' "$out" | jq -r '.runners[] | select(.runner=="codex") | .provider')"
check_eq "model list: codex vendor" "openai" "$(printf '%s' "$out" | jq -r '.runners[] | select(.runner=="codex") | .vendor')"
check_eq "model list: codex billing" "quota" "$(printf '%s' "$out" | jq -r '.runners[] | select(.runner=="codex") | .billing')"
out="$(run_boss model check codex --project "$P_MODEL" --json)"
check_eq "model check: codex ok" "ok" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "model check: codex vendor" "openai" "$(printf '%s' "$out" | jq -r '.vendor')"
check_eq "model check: codex billing" "quota" "$(printf '%s' "$out" | jq -r '.billing')"
text="$(run_boss model check codex --project "$P_MODEL")"
check_contains "model check text: provider" "provider=openai" "$text"
check_contains "model check text: vendor" "vendor=openai" "$text"
check_contains "model check text: billing" "billing=quota" "$text"
# Unpinned runner: never fabricate confirmed.
P_UNPIN="$TMP/proj-unpinned"
make_project "$P_UNPIN"
cat >"$P_UNPIN/boss.toml" <<'EOF'
[roles]
plan = "opencode"
apply = "opencode"
boss = "opencode"
[runners.opencode]
kind = "opencode"
apply = "/opsx-apply {change}"
[tests]
command = "echo 1 passed, 0 failed"
timeout_s = 5
EOF
seed_change "$P_UNPIN" "u1"
git -C "$P_UNPIN" add openspec/changes/u1
git -C "$P_UNPIN" commit -qm "unpinned fixture"
out="$(run_boss dispatch u1 --project "$P_UNPIN")"
check_eq "unpinned: status unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "unpinned: flagged" "true" "$(printf '%s' "$out" | jq -r '.model.unpinned')"
check_eq "unpinned: confirmed null" "null" "$(printf '%s' "$out" | jq -r '.model.confirmed // "null"')"
check_eq "unpinned: state effort_status unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model.effort_status')"
check_eq "unpinned: raw effort_status unverifiable" "unverifiable" "$(printf '%s' "$out" | jq -r '.model_verification.effort_status')"
check_eq "unpinned: effort_confirmed null" "null" "$(printf '%s' "$out" | jq -r '.model.effort_confirmed // "null"')"
out="$(run_boss model list --project "$P_UNPIN" --json)"
check_eq "unpinned: model list pinned false" "false" "$(printf '%s' "$out" | jq -r '.runners[] | select(.runner=="opencode") | .pinned')"

# 7. Full serial lifecycle: explore before apply, tests, review findings fix,
# commit, archive, merge and branch cleanup.
new_stub_state loop
P_LOOP="$TMP/proj-loop"
make_project "$P_LOOP" "" $'[roles]\nplan = "codex"\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
printf -- '- [ ] loop-change — pending\n' >"$P_LOOP/openspec/queue.md"
out="$(HERDR_REVIEW_FINDINGS=1 run_boss run --project "$P_LOOP" --once --json)"
check_eq "loop: review finding fixed and archived" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "loop: one archived change" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_eq "loop: active cleared" "null" "$(printf '%s' "$out" | jq -r '.active_change // "null"')"
check_contains "loop: explore before apply" "explore" "$(cat "$HERDR_STUB_LOG")"
check_contains "loop: apply saw artifacts" "apply saw artifacts=yes" "$(cat "$HERDR_STUB_LOG")"
check_eq "loop: review ran twice" "2" "$(grep -c '^review$' "$HERDR_STUB_LOG" || true)"
check_eq "loop: test fix prompt sent" "1" "$(grep -c '^test-fix$' "$HERDR_STUB_LOG" || true)"
check_eq "loop: last review clean" "clean" "$(printf '%s' "$out" | jq -r '.last_review.result')"
check_eq "loop: last review round" "2" "$(printf '%s' "$out" | jq -r '.last_review.round')"
check_eq "loop: archived directory exists" "1" "$(ls -d "$P_LOOP"/openspec/changes/archive/*-loop-change 2>/dev/null | wc -l | tr -d ' ')"
check_eq "loop: archived branch gone" "master" "$(git -C "$P_LOOP" branch --format='%(refname:short)')"
check_eq "loop: merge commits on base" "2" "$(git -C "$P_LOOP" log --oneline --grep='apply loop-change' | wc -l | tr -d ' ')"
check_contains "loop: queue marked done" "- [x] loop-change — done" "$(cat "$P_LOOP/openspec/queue.md")"
check_contains "loop: journal archived" "archived change loop-change" "$(cat "$P_LOOP/.boss/journal.md")"
check_eq "loop: working tree clean" "" "$(git -C "$P_LOOP" status --porcelain)"
check_eq "loop: no worktree created" "1" "$(git -C "$P_LOOP" worktree list | wc -l | tr -d ' ')"
check_not_contains "loop: no vision file read" "vision" "$(cat "$P_LOOP/.boss/state.json")"
check_eq "loop: all worker tabs started" "3" "$(grep -c '^tab create ' "$HERDR_STUB_LOG" || true)"
check_eq "loop: plan tab closed exactly once" "1" "$(grep -c '^tab close tab-plan-loop-change$' "$HERDR_STUB_LOG" || true)"
check_eq "loop: apply tab closed exactly once" "1" "$(grep -c '^tab close tab-loop-change$' "$HERDR_STUB_LOG" || true)"
check_eq "loop: review tab closed exactly once" "1" "$(grep -c '^tab close tab-review-loop-change$' "$HERDR_STUB_LOG" || true)"
check_eq "loop: total worker tab closes" "3" "$(grep -c '^tab close ' "$HERDR_STUB_LOG" || true)"

# 8. Review disabled fast path.
new_stub_state noreview
P_NOREV="$TMP/proj-noreview"
make_project "$P_NOREV"
printf -- '- [ ] no-review — pending\n' >"$P_NOREV/openspec/queue.md"
out="$(run_boss run --project "$P_NOREV" --once --json)"
check_eq "no review: archived" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "no review: skipped result" "skipped" "$(printf '%s' "$out" | jq -r '.last_review.result')"
check_eq "no review: no review prompt" "0" "$(grep -c '^review$' "$HERDR_STUB_LOG" || true)"

# 9. Hard test gate: zero-test, timeout and red return to worker and do not archive.
for mode in zero timeout red; do
  new_stub_state "gate-$mode"
  P_GATE="$TMP/proj-gate-$mode"
  make_project "$P_GATE"
  case "$mode" in
    zero) sed -i 's|^command = .*|command = "echo ok"|' "$P_GATE/boss.toml" ;;
    timeout) sed -i 's|^command = .*|command = "sleep 3"|' "$P_GATE/boss.toml"; sed -i 's|^timeout_s = .*|timeout_s = 1|' "$P_GATE/boss.toml" ;;
    red) sed -i 's|^command = .*|command = "echo 1 passed, 1 failed; exit 1"|' "$P_GATE/boss.toml" ;;
  esac
  printf -- '- [ ] gate-%s — pending\n' "$mode" >"$P_GATE/openspec/queue.md"
  out="$(HERDR_NEVER_FIX=1 BOSS_MAX_APPLY_FIX_ROUNDS=1 run_boss run --project "$P_GATE" --once --json)"
  case "$mode" in
    zero) expected="zero_tests" ;;
    timeout) expected="timeout" ;;
    red) expected="fail" ;;
  esac
  check_eq "gate $mode: result" "$expected" "$(printf '%s' "$out" | jq -r '.last_test.result')"
  check_eq "gate $mode: active kept" "gate-$mode" "$(printf '%s' "$out" | jq -r '.active_change')"
  check_eq "gate $mode: next_change excludes active" "null" "$(printf '%s' "$out" | jq -r '.next_change // "null"')"
  check_eq "gate $mode: not archived" "0" "$(printf '%s' "$out" | jq -r '.archived | length')"
  check_contains "gate $mode: returned to worker" "test-fix" "$(cat "$HERDR_STUB_LOG")"
  check_eq "gate $mode: branch kept" "boss/gate-$mode" "$(git -C "$P_GATE" branch --show-current)"
done
# boss test JSON result for passing count and zero tests
new_stub_state testcmd
P_TEST="$TMP/proj-testcmd"
make_project "$P_TEST"
sed -i 's|^command = .*|command = "if [ -f fixed ]; then echo 2 passed, 0 failed; else echo 1 passed, 1 failed; exit 1; fi"|' "$P_TEST/boss.toml"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_TEST/boss.toml"
out="$(run_boss test --project "$P_TEST" --json)"
check_eq "boss test: pass result" "pass" "$(printf '%s' "$out" | jq -r '.result')"
check_eq "boss test: positive count" "2" "$(printf '%s' "$out" | jq -r '.count')"
sed -i 's|^command = .*|command = "echo ok"|' "$P_TEST/boss.toml"
out="$(run_boss_fail test --project "$P_TEST" --json)"; rc=$?
check_eq "boss test: zero tests fails" "1" "$rc"
check_contains "boss test: zero_tests result" "zero_tests" "$out"
# BOSS_TEST_TIMEOUT_S override follows the positive-integer rule and never
# reaches jq --argjson malformed.
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_TEST/boss.toml"
out="$(env BOSS_TEST_TIMEOUT_S=7 PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 bash "$ROOT/runtime/bin/boss" test --project "$P_TEST" --json)"
check_eq "boss test: valid timeout override result" "pass" "$(printf '%s' "$out" | jq -r '.result')"
check_eq "boss test: valid timeout override value" "7" "$(printf '%s' "$out" | jq -r '.timeout_s')"
for bad_timeout in abc 0 -5 1.5; do
  err="$(env BOSS_TEST_TIMEOUT_S="$bad_timeout" PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 bash "$ROOT/runtime/bin/boss" test --project "$P_TEST" --json 2>&1)"; rc=$?
  check_eq "boss test: timeout override '$bad_timeout' rejected" "1" "$rc"
  check_contains "boss test: timeout override '$bad_timeout' token" "invalid_test_timeout" "$err"
  check_contains "boss test: timeout override '$bad_timeout' message" "BOSS_TEST_TIMEOUT_S" "$err"
done

# 9b. Exploration must write design.md before apply starts.
new_stub_state no-design
P_NODESIGN="$TMP/proj-no-design"
make_project "$P_NODESIGN"
printf -- '- [ ] design-one — pending\n' >"$P_NODESIGN/openspec/queue.md"
out="$(HERDR_NO_DESIGN=1 run_boss run --project "$P_NODESIGN" --once --json)"
check_eq "no design: outcome artifacts_missing" "artifacts_missing" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "no design: active kept" "design-one" "$(printf '%s' "$out" | jq -r '.active_change')"
check_eq "no design: phase explore" "explore" "$(printf '%s' "$out" | jq -r '.phase')"
check_eq "no design: ready false" "false" "$(printf '%s' "$out" | jq -r '.last_result.artifacts.ready')"
check_eq "no design: design false" "false" "$(printf '%s' "$out" | jq -r '.last_result.artifacts.design')"
check_eq "no design: apply never started" "0" "$(grep -c '^apply$' "$HERDR_STUB_LOG" || true)"
check_eq "no design: nothing archived" "0" "$(printf '%s' "$out" | jq -r '.archived | length')"

# 10. One active change; second dispatch refused; goal-derived continuation.
new_stub_state serial
P_SER="$TMP/proj-serial"
make_project "$P_SER"
printf -- '- [ ] c1 — pending\n- [ ] c2 — pending\n' >"$P_SER/openspec/queue.md"
buf="$(run_boss dispatch c1 --project "$P_SER" --no-wait)"
check_eq "serial: first dispatch starts" "started" "$(printf '%s' "$buf" | jq -r '.status')"
err="$(run_boss_fail dispatch c2 --project "$P_SER")"; rc=$?
check_eq "serial: second dispatch refused" "1" "$rc"
check_contains "serial: active_change_exists" "active_change_exists" "$err"
check_eq "serial: only one branch" "boss/c1" "$(git -C "$P_SER" branch --format='%(refname:short)' | grep '^boss/' | head -n 1)"
check_eq "serial: state next_change cleared on start" "null" "$(jq -r '.next_change // "null"' "$P_SER/.boss/state.json")"
serial_status="$(run_boss status --project "$P_SER" --json)"
check_eq "serial: active change reported" "c1" "$(printf '%s' "$serial_status" | jq -r '.active_change')"
check_eq "serial: next change skips active" "c2" "$(printf '%s' "$serial_status" | jq -r '.next_change')"
check_not_contains "serial: next change never active" "c1" "$(printf '%s' "$serial_status" | jq -r '.next_change')"
# goal-derived change visible in queue when started; --once finishes cleanly
new_stub_state goal
P_GOAL="$TMP/proj-goal"
make_project "$P_GOAL"
printf '# Goal\n\nHarden startup checks\n' >"$P_GOAL/openspec/goal.md"
out="$(run_boss run --project "$P_GOAL" --once --json)"
check_contains "goal: derived queue entry visible" "harden-startup-checks" "$(cat "$P_GOAL/openspec/queue.md")"
check_eq "goal: derived change archived" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_eq "goal --once: outcome finished" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "goal --once: next_change null" "null" "$(printf '%s' "$out" | jq -r '.next_change // "null"')"
# goal-only run without --once continues until no concrete next change and
# must not report a derived next_change alongside no_next_change.
new_stub_state goal-loop
P_GOAL_LOOP="$TMP/proj-goal-loop"
make_project "$P_GOAL_LOOP"
printf '# Goal\n\nHarden startup checks\n' >"$P_GOAL_LOOP/openspec/goal.md"
out="$(run_boss run --project "$P_GOAL_LOOP" --json)"
check_eq "goal loop: one archived" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_eq "goal loop: outcome no_next_change" "no_next_change" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "goal loop: next_change null" "null" "$(printf '%s' "$out" | jq -r '.next_change // "null"')"
goal_status="$(run_boss status --project "$P_GOAL_LOOP" --json)"
check_eq "goal loop: status next_change null" "null" "$(printf '%s' "$goal_status" | jq -r '.next_change // "null"')"
check_contains "goal loop: queue marked done" "- [x] harden-startup-checks — done" "$(cat "$P_GOAL_LOOP/openspec/queue.md")"

# 11. Stop at safe boundary, lock conflict, resume without duplicate and crash restart.
new_stub_state stop
P_STOP="$TMP/proj-stop"
make_project "$P_STOP"
printf -- '- [ ] stop-one — pending\n- [ ] stop-two — pending\n' >"$P_STOP/openspec/queue.md"
HERDR_APPLY_SLEEP_S=2 run_boss run --project "$P_STOP" --once >"$STUB/run1.out" 2>"$STUB/run1.err" &
runpid=$!
wait_for '[ -f "$P_STOP/.boss/run.lock" ] && [ -f "$P_STOP/.boss/state.json" ] && [ "$(jq -r ".active_change // empty" "$P_STOP/.boss/state.json")" = stop-one ]'
err="$(run_boss_fail run --project "$P_STOP" --once)"; rc=$?
check_eq "lock: second run refused" "1" "$rc"
check_contains "lock: run_locked token" "run_locked" "$err"
err="$(run_boss_fail dispatch stop-two --project "$P_STOP")"; rc=$?
check_eq "lock: dispatch refuses while loop active" "1" "$rc"
check_contains "lock: dispatch run_locked" "run_locked" "$err"
err="$(run_boss_fail review stop-one --project "$P_STOP" --json)"; rc=$?
check_eq "lock: review refuses while loop active" "1" "$rc"
check_contains "lock: review run_locked" "run_locked" "$err"
err="$(run_boss_fail test --project "$P_STOP" --json)"; rc=$?
check_eq "lock: test refuses while loop active" "1" "$rc"
check_contains "lock: test run_locked" "run_locked" "$err"
stop_out="$(run_boss stop --project "$P_STOP" --json)"
check_contains "stop: request recorded" "stop_requested" "$stop_out"
wait "$runpid" 2>/dev/null || true
state="$(cat "$P_STOP/.boss/state.json")"
check_eq "stop: paused state" "true" "$(printf '%s' "$state" | jq -r '.paused')"
check_eq "stop: no operator request" "null" "$(printf '%s' "$state" | jq -r '.pending_request // "null"')"
check_eq "stop: run json next_change skips active" "stop-two" "$(jq -r '.next_change // "null"' "$STUB/run1.out")"
check_eq "stop: active change kept" "stop-one" "$(printf '%s' "$state" | jq -r '.active_change')"
check_eq "stop: branch kept inspectable" "boss/stop-one" "$(git -C "$P_STOP" branch --show-current)"
check_eq "stop: queue still active" "1" "$(run_boss queue --project "$P_STOP" --json | jq '[.queue[] | select(.status=="active")] | length')"
status_json="$(run_boss status --project "$P_STOP" --json)"
check_eq "stop: status paused" "true" "$(printf '%s' "$status_json" | jq -r '.paused')"
check_eq "stop: status active change" "stop-one" "$(printf '%s' "$status_json" | jq -r '.active_change')"
# Resume archives the same change and does not duplicate it.
HERDR_APPLY_SLEEP_S=0 run_boss resume --project "$P_STOP" --once --json >"$STUB/resume.json"
check_eq "resume: same change archived" "1" "$(jq -r '.archived | length' "$STUB/resume.json")"
check_eq "resume: no duplicate queue entry" "1" "$(grep -c 'stop-one' "$P_STOP/openspec/queue.md" || true)"
check_eq "resume: branch cleaned" "master" "$(git -C "$P_STOP" branch --format='%(refname:short)' | head -n 1)"
# Crash: SIGKILL during a slow apply, restart resumes without duplicate.
new_stub_state crash
P_CRASH="$TMP/proj-crash"
make_project "$P_CRASH"
printf -- '- [ ] crash-one — pending\n' >"$P_CRASH/openspec/queue.md"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  HERDR_APPLY_SLEEP_S=5 bash "$ROOT/runtime/bin/boss" run --project "$P_CRASH" --once >"$STUB/crash1.out" 2>"$STUB/crash1.err" &
cpid=$!
wait_for '[ -f "$P_CRASH/.boss/state.json" ] && [ "$(jq -r ".phase // empty" "$P_CRASH/.boss/state.json")" = apply ]'
kill -9 "$cpid" 2>/dev/null || true
wait "$cpid" 2>/dev/null || true
sleep 0.2
out="$(HERDR_APPLY_SLEEP_S=0 run_boss run --project "$P_CRASH" --once --json)"
check_eq "crash: resumed and archived same change" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_eq "crash: active name same" "crash-one" "$(printf '%s' "$out" | jq -r '.archived[0].change')"
check_eq "crash: single queue entry" "1" "$(grep -c 'crash-one' "$P_CRASH/openspec/queue.md" || true)"
check_eq "crash: no duplicate branch" "master" "$(git -C "$P_CRASH" branch --format='%(refname:short)' | head -n 1)"

# 11b. Non-flock run-lock fallback: status sees held, stop reaches the loop,
# resume cleans up the lock directory.
new_stub_state noflock
NOFLOCK="$TMP/noflock-bin"
make_noflock_path "$NOFLOCK"
P_NF="$TMP/proj-noflock"
make_project "$P_NF"
printf -- '- [ ] nf-one — pending\n' >"$P_NF/openspec/queue.md"
env PATH="$NOFLOCK" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" \
  HERDR_ENV=1 BOSS_SUITE_LOCK=off HERDR_APPLY_SLEEP_S=2 \
  bash "$ROOT/runtime/bin/boss" run --project "$P_NF" --once >"$STUB/nf-run.out" 2>"$STUB/nf-run.err" &
nfpid=$!
wait_for '[ -f "$P_NF/.boss/run.lock.d/pid" ] && [ -f "$P_NF/.boss/state.json" ] && [ "$(jq -r ".active_change // empty" "$P_NF/.boss/state.json")" = nf-one ]'
nf_status="$(env PATH="$NOFLOCK" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_SUITE_LOCK=off BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 bash "$ROOT/runtime/bin/boss" status --project "$P_NF" --json)"
check_eq "noflock: status lock held" "true" "$(printf '%s' "$nf_status" | jq -r '.lock.held')"
nf_stop="$(env PATH="$NOFLOCK" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_SUITE_LOCK=off BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 bash "$ROOT/runtime/bin/boss" stop --project "$P_NF" --json)"
check_contains "noflock: stop requests boundary" "stop_requested" "$nf_stop"
check_eq "noflock: stop marker present" "present" "$([ -f "$P_NF/.boss/stop" ] && echo present || echo absent)"
wait "$nfpid" 2>/dev/null || true
nf_state="$(cat "$P_NF/.boss/state.json")"
check_eq "noflock: loop paused" "true" "$(printf '%s' "$nf_state" | jq -r '.paused')"
check_eq "noflock: active kept" "nf-one" "$(printf '%s' "$nf_state" | jq -r '.active_change')"
check_eq "noflock: lock dir released" "absent" "$([ -e "$P_NF/.boss/run.lock.d" ] && echo present || echo absent)"
env PATH="$NOFLOCK" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_SUITE_LOCK=off BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  bash "$ROOT/runtime/bin/boss" resume --project "$P_NF" --once --json >"$STUB/nf-resume.json"
check_eq "noflock: resume archives same change" "1" "$(jq -r '.archived | length' "$STUB/nf-resume.json")"
check_eq "noflock: lock dir absent after resume" "absent" "$([ -e "$P_NF/.boss/run.lock.d" ] && echo present || echo absent)"

# 11c. Failing openspec archive pauses/reports archive_failed and keeps the
# active change directory and branch.
new_stub_state archivefail
P_ARCH="$TMP/proj-archive-fail"
make_project "$P_ARCH"
printf -- '- [ ] archive-fail — pending\n' >"$P_ARCH/openspec/queue.md"
out="$(OPENSPEC_STUB_ARCHIVE_FAIL=1 run_boss run --project "$P_ARCH" --once --json)"
check_eq "archive fail: outcome" "archive_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "archive fail: paused status" "paused" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "archive fail: active kept" "archive-fail" "$(printf '%s' "$out" | jq -r '.active_change')"
check_eq "archive fail: next_change excludes active" "null" "$(printf '%s' "$out" | jq -r '.next_change // "null"')"
check_eq "archive fail: phase kept" "archive" "$(printf '%s' "$out" | jq -r '.phase')"
check_eq "archive fail: not archived" "0" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_eq "archive fail: result token" "archive_failed" "$(printf '%s' "$out" | jq -r '.last_result.status')"
check_eq "archive fail: active change dir kept" "present" "$([ -d "$P_ARCH/openspec/changes/archive-fail" ] && echo present || echo absent)"
check_eq "archive fail: no archive dir" "0" "$(ls -d "$P_ARCH"/openspec/changes/archive/*-archive-fail 2>/dev/null | wc -l | tr -d ' ')"
check_eq "archive fail: branch kept" "boss/archive-fail" "$(git -C "$P_ARCH" branch --show-current)"
check_eq "archive fail: base not merged" "0" "$(git -C "$P_ARCH" log master --oneline --grep='apply archive-fail' | wc -l | tr -d ' ')"

# 11d. Dirty checkout guard: unrelated uncommitted work is not swept into a
# change commit and is not discarded.
new_stub_state dirty
P_DIRTY="$TMP/proj-dirty"
make_project "$P_DIRTY"
printf 'original\n' >"$P_DIRTY/notes.txt"
git -C "$P_DIRTY" add notes.txt
git -C "$P_DIRTY" commit -qm "add notes"
printf 'operator edit\n' >"$P_DIRTY/notes.txt"
printf -- '- [ ] dirty-one — pending\n' >"$P_DIRTY/openspec/queue.md"
out="$(run_boss run --project "$P_DIRTY" --once --json)"
check_eq "dirty: outcome dirty_workspace" "dirty_workspace" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "dirty: paused" "true" "$(printf '%s' "$out" | jq -r '.paused')"
check_eq "dirty: no active change" "null" "$(printf '%s' "$out" | jq -r '.active_change // "null"')"
check_eq "dirty: nothing archived" "0" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_contains "dirty: operator edit preserved" "operator edit" "$(cat "$P_DIRTY/notes.txt")"
check_eq "dirty: no change branch" "0" "$(git -C "$P_DIRTY" branch --format='%(refname:short)' | grep -c '^boss/' || true)"
err="$(run_boss_fail dispatch dirty-one --project "$P_DIRTY")"; rc=$?
check_eq "dirty: dispatch refused" "1" "$rc"
check_contains "dirty: dispatch token" "dirty_workspace" "$err"

# 11e. Dirty guard before a second new change branch.
new_stub_state dirty-second
P_D2="$TMP/proj-dirty-second"
make_project "$P_D2"
printf -- '- [ ] two-a — pending\n- [ ] two-b — pending\n' >"$P_D2/openspec/queue.md"
out="$(run_boss run --project "$P_D2" --max-changes 1 --json)"
check_eq "dirty second: first archived" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"
printf 'mid-run edit\n' >"$P_D2/operator-midrun.txt"
out="$(run_boss run --project "$P_D2" --once --json)"
check_eq "dirty second: guard outcome" "dirty_workspace" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "dirty second: nothing archived" "0" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_eq "dirty second: active stays null" "null" "$(printf '%s' "$out" | jq -r '.active_change // "null"')"
check_contains "dirty second: operator file kept" "mid-run edit" "$(cat "$P_D2/operator-midrun.txt")"
check_eq "dirty second: no second branch" "0" "$(git -C "$P_D2" branch --format='%(refname:short)' | grep -c '^boss/two-b$' || true)"
check_contains "dirty second: second item still pending" "two-b" "$(cat "$P_D2/openspec/queue.md")"

# 11f. Resumed active change allows its own recorded work but rejects unrelated
# operator edits.
new_stub_state resumed-dirty
P_RESUME="$TMP/proj-resumed-dirty"
make_project "$P_RESUME"
sed -i 's|^command = .*|command = "sleep 3; echo 2 passed, 0 failed"|' "$P_RESUME/boss.toml"
printf 'base\n' >"$P_RESUME/src.txt"
git -C "$P_RESUME" add src.txt
git -C "$P_RESUME" commit -qm "add src"
printf -- '- [ ] resume-one — pending\n' >"$P_RESUME/openspec/queue.md"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  HERDR_APPLY_EDIT_FILE=src.txt bash "$ROOT/runtime/bin/boss" run --project "$P_RESUME" --once \
  >"$STUB/resume-run.out" 2>"$STUB/resume-run.err" &
rpid=$!
wait_for '[ -f "$P_RESUME/.boss/state.json" ] && [ "$(jq -r ".phase // empty" "$P_RESUME/.boss/state.json")" = test ]'
printf 'operator edit\n' >"$P_RESUME/operator.txt"
run_boss stop --project "$P_RESUME" --json >"$STUB/resume-stop.json"
wait "$rpid" 2>/dev/null || true
resume_state="$(cat "$P_RESUME/.boss/state.json")"
check_eq "resumed dirty: stop paused" "true" "$(printf '%s' "$resume_state" | jq -r '.paused')"
check_eq "resumed dirty: owned path recorded" "1" "$(printf '%s' "$resume_state" | jq -r '(.active.owned_paths // []) | index("src.txt") != null | if . then "1" else "0" end')"
check_eq "resumed dirty: pre-stop operator file not adopted" "0" "$(printf '%s' "$resume_state" | jq -r '(.active.owned_paths // []) | index("operator.txt") != null | if . then "1" else "0" end')"
out="$(run_boss run --project "$P_RESUME" --once --json)"
check_eq "resumed dirty: unrelated edit pauses" "dirty_workspace" "$(printf '%s' "$out" | jq -r '.outcome')"
check_contains "resumed dirty: journal wording" "paused on resume: unrelated uncommitted files in the checkout" "$(cat "$P_RESUME/.boss/journal.md")"
check_not_contains "resumed dirty: no duplicate paused wording" "paused paused" "$(cat "$P_RESUME/.boss/journal.md")"
check_eq "resumed dirty: active kept" "resume-one" "$(printf '%s' "$out" | jq -r '.active_change')"
check_eq "resumed dirty: nothing archived yet" "0" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_contains "resumed dirty: operator edit kept" "operator edit" "$(cat "$P_RESUME/operator.txt")"
check_contains "resumed dirty: own work still uncommitted" "worker-edit" "$(cat "$P_RESUME/src.txt")"
rm -f "$P_RESUME/operator.txt"
out="$(run_boss resume --project "$P_RESUME" --once --json)"
check_eq "resumed dirty: own work resumes and archives" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "resumed dirty: archived one" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"
resume_base="$(git -C "$P_RESUME" branch --show-current)"
check_contains "resumed dirty: own work merged" "worker-edit" "$(git -C "$P_RESUME" show "$resume_base:src.txt")"

# 11g. Crash after a tracked worker edit: resume adopts that turn's edit
# instead of pausing dirty_workspace.
new_stub_state crash-dirty
P_CRASH_DIRTY="$TMP/proj-crash-dirty"
make_project "$P_CRASH_DIRTY"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_CRASH_DIRTY/boss.toml"
printf 'base\n' >"$P_CRASH_DIRTY/src.txt"
git -C "$P_CRASH_DIRTY" add src.txt
git -C "$P_CRASH_DIRTY" commit -qm "add src"
printf -- '- [ ] crash-dirty — pending\n' >"$P_CRASH_DIRTY/openspec/queue.md"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  HERDR_APPLY_EDIT_FILE=src.txt HERDR_APPLY_SLEEP_S=5 \
  bash "$ROOT/runtime/bin/boss" run --project "$P_CRASH_DIRTY" --once >"$STUB/crashd.out" 2>"$STUB/crashd.err" &
cdpid=$!
wait_for '[ -f "$P_CRASH_DIRTY/.boss/state.json" ] && [ "$(jq -r ".phase // empty" "$P_CRASH_DIRTY/.boss/state.json")" = apply ] && grep -q worker-edit "$P_CRASH_DIRTY/src.txt"'
kill -9 "$cdpid" 2>/dev/null || true
wait "$cdpid" 2>/dev/null || true
sleep 0.2
check_eq "crash dirty: turn baseline persisted" "true" "$(jq -r '(.active.turn_baseline // null) != null' "$P_CRASH_DIRTY/.boss/state.json")"
out="$(HERDR_APPLY_EDIT_FILE=src.txt HERDR_APPLY_SLEEP_S=0 run_boss run --project "$P_CRASH_DIRTY" --once --json)"
check_eq "crash dirty: resumed not dirty_workspace" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "crash dirty: archived one" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_contains "crash dirty: worker edit merged" "worker-edit" "$(git -C "$P_CRASH_DIRTY" show "$(git -C "$P_CRASH_DIRTY" branch --show-current):src.txt")"

# 11h. Operator edit during a multi-change run pauses before the commit and
# leaves the next change pending.
new_stub_state multi-dirty
P_MULTI="$TMP/proj-multi-dirty"
make_project "$P_MULTI"
sed -i 's|^command = .*|command = "sleep 3; echo 2 passed, 0 failed"|' "$P_MULTI/boss.toml"
printf -- '- [ ] multi-a — pending\n- [ ] multi-b — pending\n' >"$P_MULTI/openspec/queue.md"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  bash "$ROOT/runtime/bin/boss" run --project "$P_MULTI" --json >"$STUB/multi.out" 2>"$STUB/multi.err" &
mpid=$!
wait_for '[ -f "$P_MULTI/.boss/state.json" ] && [ "$(jq -r ".phase // empty" "$P_MULTI/.boss/state.json")" = test ]'
printf 'operator mid-run edit\n' >"$P_MULTI/operator-midrun.txt"
wait "$mpid" 2>/dev/null || true
multi_out="$(cat "$STUB/multi.out")"
check_eq "multi dirty: outcome dirty_workspace" "dirty_workspace" "$(printf '%s' "$multi_out" | jq -r '.outcome')"
check_eq "multi dirty: active kept" "multi-a" "$(printf '%s' "$multi_out" | jq -r '.active_change')"
check_eq "multi dirty: not archived" "0" "$(printf '%s' "$multi_out" | jq -r '.archived | length')"
check_contains "multi dirty: operator file kept" "operator mid-run edit" "$(cat "$P_MULTI/operator-midrun.txt")"
check_eq "multi dirty: no second branch" "0" "$(git -C "$P_MULTI" branch --format='%(refname:short)' | grep -c '^boss/multi-b$' || true)"
check_contains "multi dirty: second change pending" "multi-b" "$(cat "$P_MULTI/openspec/queue.md")"

# 11i. Stale ownership after commit: an operator edit to a previously
# worker-owned file is not exempt on the next gate/archive check.
new_stub_state stale-ownership
P_STALE="$TMP/proj-stale-ownership"
make_project "$P_STALE" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_STALE/boss.toml"
printf 'base\n' >"$P_STALE/src.txt"
git -C "$P_STALE" add src.txt
git -C "$P_STALE" commit -qm "add src"
printf -- '- [ ] stale-one — pending\n' >"$P_STALE/openspec/queue.md"
out="$(HERDR_APPLY_EDIT_FILE=src.txt HERDR_REVIEW_OPERATOR_EDIT=src.txt run_boss run --project "$P_STALE" --once --json)"
check_eq "stale ownership: outcome dirty_workspace" "dirty_workspace" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "stale ownership: active kept" "stale-one" "$(printf '%s' "$out" | jq -r '.active_change')"
check_eq "stale ownership: phase archive" "archive" "$(printf '%s' "$out" | jq -r '.phase')"
check_eq "stale ownership: not archived" "0" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_contains "stale ownership: operator edit kept" "operator late edit" "$(cat "$P_STALE/src.txt")"
stale_base="$(git -C "$P_STALE" rev-parse --verify --quiet master 2>/dev/null || git -C "$P_STALE" rev-parse --verify HEAD~1)"
check_not_contains "stale ownership: operator edit not on base" "operator late edit" "$(git -C "$P_STALE" show "$stale_base:src.txt")"

# 10a. Operator edit to a worker-owned file during the test gate is not swept
# into the apply commit.
new_stub_state owned-edit
P_OWNED="$TMP/proj-owned-edit"
make_project "$P_OWNED"
sed -i 's|^command = .*|command = "sleep 3; echo 2 passed, 0 failed"|' "$P_OWNED/boss.toml"
printf 'base\n' >"$P_OWNED/src.txt"
git -C "$P_OWNED" add src.txt
git -C "$P_OWNED" commit -qm "add src"
printf -- '- [ ] owned-edit — pending\n' >"$P_OWNED/openspec/queue.md"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  HERDR_APPLY_EDIT_FILE=src.txt \
  bash "$ROOT/runtime/bin/boss" run --project "$P_OWNED" --once >"$STUB/owned.out" 2>"$STUB/owned.err" &
opid=$!
wait_for '[ -f "$P_OWNED/.boss/state.json" ] && [ "$(jq -r ".phase // empty" "$P_OWNED/.boss/state.json")" = test ]'
check_eq "owned edit: fingerprint recorded" "40" "$(jq -r '.active.owned_fingerprints["src.txt"] // "" | length' "$P_OWNED/.boss/state.json")"
printf 'operator mid test edit\n' >>"$P_OWNED/src.txt"
wait "$opid" 2>/dev/null || true
owned_out="$(cat "$STUB/owned.out")"
check_eq "owned edit: outcome dirty_workspace" "dirty_workspace" "$(printf '%s' "$owned_out" | jq -r '.outcome')"
check_eq "owned edit: active kept" "owned-edit" "$(printf '%s' "$owned_out" | jq -r '.active_change')"
check_eq "owned edit: phase commit" "commit" "$(printf '%s' "$owned_out" | jq -r '.phase')"
check_eq "owned edit: not archived" "0" "$(printf '%s' "$owned_out" | jq -r '.archived | length')"
check_contains "owned edit: worker edit kept" "worker-edit" "$(cat "$P_OWNED/src.txt")"
check_contains "owned edit: operator edit kept" "operator mid test edit" "$(cat "$P_OWNED/src.txt")"
owned_base="$(git -C "$P_OWNED" rev-parse --verify --quiet master 2>/dev/null || git -C "$P_OWNED" rev-parse HEAD)"
check_not_contains "owned edit: operator edit not on base" "operator mid test edit" "$(git -C "$P_OWNED" show "$owned_base:src.txt")"

# 10b. Dispatch after an archive resets all previous change state without
# deleting .boss.
new_stub_state dispatch-reset
P_DRESET="$TMP/proj-dispatch-reset"
make_project "$P_DRESET" "" $'[roles]\nplan = "codex"\napply = "codex"\nboss = "codex"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_DRESET/boss.toml"
mkdir -p "$STUB/codex/2026/12/18"
cat >"$STUB/codex/2026/12/18/rollout-ses-stub.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"ses-stub"}}
{"type":"turn_context","payload":{"model":"gpt-6.2-sol","reasoning_effort":"high"}}
EOF
printf -- '- [ ] m1 — pending\n' >"$P_DRESET/openspec/queue.md"
out="$(BOSS_CODEX_SESSIONS_DIR="$STUB/codex" run_boss run --project "$P_DRESET" --once --json)"
check_eq "dispatch reset: first change archived" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "dispatch reset: previous model confirmed" "confirmed" "$(jq -r '.model.status' "$P_DRESET/.boss/state.json")"
check_eq "dispatch reset: previous test recorded" "pass" "$(jq -r '.last_test.result' "$P_DRESET/.boss/state.json")"
seed_change "$P_DRESET" "m2"
printf -- '- [ ] m2 — pending\n' >>"$P_DRESET/openspec/queue.md"
out="$(BOSS_CODEX_SESSIONS_DIR="$STUB/codex" run_boss dispatch m2 --project "$P_DRESET" --runner codex --no-wait)"
check_eq "dispatch reset: output model pending" "pending" "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "dispatch reset: output model confirmed null" "null" "$(printf '%s' "$out" | jq -r '.model.confirmed // "null"')"
check_eq "dispatch reset: output worker model pending" "pending" "$(printf '%s' "$out" | jq -r '.worker_model.status')"
check_eq "dispatch reset: no stale model verification" "null" "$(printf '%s' "$out" | jq -r '.model_verification // "null"')"
check_eq "dispatch reset: state model cleared" "null" "$(jq -r '.model // "null"' "$P_DRESET/.boss/state.json")"
check_eq "dispatch reset: state last_test cleared" "null" "$(jq -r '.last_test // "null"' "$P_DRESET/.boss/state.json")"
check_eq "dispatch reset: state last_review cleared" "null" "$(jq -r '.last_review // "null"' "$P_DRESET/.boss/state.json")"
check_eq "dispatch reset: state fix rounds cleared" "0" "$(jq -r '.apply_fix_rounds' "$P_DRESET/.boss/state.json")"
check_eq "dispatch reset: state derived flag cleared" "false" "$(jq -r '.derived_from_goal' "$P_DRESET/.boss/state.json")"
check_eq "dispatch reset: state plan worker cleared" "null" "$(jq -r '.plan_worker // "null"' "$P_DRESET/.boss/state.json")"
check_eq "dispatch reset: state review worker cleared" "null" "$(jq -r '.review_worker // "null"' "$P_DRESET/.boss/state.json")"
out="$(run_boss status --project "$P_DRESET" --json)"
check_eq "dispatch reset: status model pending" "pending" "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "dispatch reset: status last_test cleared" "null" "$(printf '%s' "$out" | jq -r '.last_test // "null"')"
check_eq "dispatch reset: status last_review cleared" "null" "$(printf '%s' "$out" | jq -r '.last_review // "null"')"

# 11j. Dirty guard fails closed on a non-UTF-8 dirty path and on a working-tree
# snapshot failure.
new_stub_state nonutf8
P_NU="$TMP/proj-nonutf8"
make_project "$P_NU"
printf -- '- [ ] nu-one — pending\n' >"$P_NU/openspec/queue.md"
nu_name=$'\xff.txt'
printf 'operator bytes\n' >"$P_NU/$nu_name"
out="$(run_boss run --project "$P_NU" --once --json)"
check_eq "nonutf8: outcome dirty_workspace" "dirty_workspace" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "nonutf8: active null" "null" "$(printf '%s' "$out" | jq -r '.active_change // "null"')"
check_eq "nonutf8: not archived" "0" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_eq "nonutf8: dirty path reported" "1" "$(printf '%s' "$out" | jq -r '(.last_result.paths // []) | if length > 0 then "1" else "0" end')"
check_contains "nonutf8: operator bytes kept" "operator bytes" "$(cat "$P_NU/$nu_name")"

new_stub_state snaperr
P_SE="$TMP/proj-snapshot-error"
make_project "$P_SE"
printf -- '- [ ] snap-err — pending\n' >"$P_SE/openspec/queue.md"
FAILGIT="$TMP/failgit"
mkdir -p "$FAILGIT"
cat >"$FAILGIT/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = "status" ]; then
    printf 'simulated git status failure\\n' >&2
    exit 1
  fi
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$FAILGIT/git"
env PATH="$FAILGIT:$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  bash "$ROOT/runtime/bin/boss" run --project "$P_SE" --once --json >"$STUB/snaperr.out" 2>"$STUB/snaperr.err"
snap_out="$(cat "$STUB/snaperr.out")"
check_eq "snapshot failure: outcome snapshot_error" "snapshot_error" "$(printf '%s' "$snap_out" | jq -r '.outcome')"
check_eq "snapshot failure: status paused" "paused" "$(printf '%s' "$snap_out" | jq -r '.status')"
check_eq "snapshot failure: paused true" "true" "$(printf '%s' "$snap_out" | jq -r '.paused')"
check_eq "snapshot failure: no active change" "null" "$(printf '%s' "$snap_out" | jq -r '.active_change // "null"')"
check_eq "snapshot failure: nothing archived" "0" "$(printf '%s' "$snap_out" | jq -r '.archived | length')"
check_eq "snapshot failure: result status diagnostic" "snapshot_error" "$(printf '%s' "$snap_out" | jq -r '.last_result.status')"
check_contains "snapshot failure: diagnostic text" "simulated git status failure" "$(printf '%s' "$snap_out" | jq -r '.last_result.error')"
check_contains "snapshot failure: journal diagnostic" "working-tree snapshot failed" "$(cat "$P_SE/.boss/journal.md")"
check_eq "snapshot failure: no change branch" "0" "$(git -C "$P_SE" branch --format='%(refname:short)' | grep -c '^boss/' || true)"
check_contains "snapshot failure: queue still pending" "snap-err" "$(cat "$P_SE/openspec/queue.md")"
err="$(env PATH="$FAILGIT:$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 bash "$ROOT/runtime/bin/boss" dispatch snap-err --project "$P_SE" 2>&1)"; rc=$?
check_eq "snapshot failure: dispatch fails closed" "1" "$rc"
check_contains "snapshot failure: dispatch token" "snapshot_error" "$err"
check_contains "snapshot failure: dispatch diagnostic" "simulated git status failure" "$err"

# 12a. A legitimate dirty file named __snapshot_error__ is a path, not an
# error sentinel.
new_stub_state snapshot-name
P_SN="$TMP/proj-snapshot-name"
make_project "$P_SN"
printf -- '- [ ] sn-one — pending\n' >"$P_SN/openspec/queue.md"
printf 'legit file\n' >"$P_SN/__snapshot_error__"
out="$(run_boss run --project "$P_SN" --once --json)"
check_eq "snapshot name: outcome dirty_workspace" "dirty_workspace" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "snapshot name: not snapshot_error" "null" "$(printf '%s' "$out" | jq -r '.last_result.error // "null"')"
check_eq "snapshot name: active null" "null" "$(printf '%s' "$out" | jq -r '.active_change // "null"')"
check_eq "snapshot name: not archived" "0" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_eq "snapshot name: path reported" "true" "$(printf '%s' "$out" | jq -r '(.last_result.paths // []) | index("__snapshot_error__") != null')"
check_contains "snapshot name: file kept" "legit file" "$(cat "$P_SN/__snapshot_error__")"

# 12b. Snapshot failure during a worker turn leaves an ownership-unknown
# marker; a later resume with an operator edit does not adopt or commit it.
new_stub_state finish-snap
P_FS="$TMP/proj-finish-snap"
make_project "$P_FS"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_FS/boss.toml"
printf 'base\n' >"$P_FS/src.txt"
git -C "$P_FS" add src.txt
git -C "$P_FS" commit -qm "add src"
printf -- '- [ ] fs-one — pending\n' >"$P_FS/openspec/queue.md"
FAILGIT2="$STUB/failgit"
mkdir -p "$FAILGIT2"
cat >"$FAILGIT2/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = "status" ] && [ -f "$STUB/finish-fail-flag" ]; then
    printf 'simulated finish snapshot failure\\n' >&2
    exit 1
  fi
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$FAILGIT2/git"
env PATH="$FAILGIT2:$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  HERDR_APPLY_EDIT_FILE=src.txt HERDR_APPLY_TOUCH_FILE="$STUB/finish-fail-flag" \
  bash "$ROOT/runtime/bin/boss" run --project "$P_FS" --once --json >"$STUB/finsnap.out" 2>"$STUB/finsnap.err"
finsnap_out="$(cat "$STUB/finsnap.out")"
check_eq "finish snapshot: outcome snapshot_error" "snapshot_error" "$(printf '%s' "$finsnap_out" | jq -r '.outcome')"
check_eq "finish snapshot: active kept" "fs-one" "$(printf '%s' "$finsnap_out" | jq -r '.active_change')"
check_eq "finish snapshot: not archived" "0" "$(printf '%s' "$finsnap_out" | jq -r '.archived | length')"
check_contains "finish snapshot: baseline error marker" "simulated finish snapshot failure" "$(jq -r '.active.turn_baseline.error // ""' "$P_FS/.boss/state.json")"
check_eq "finish snapshot: ownership unknown marker" "true" "$(jq -r '.active.turn_baseline.ownership_unknown // false' "$P_FS/.boss/state.json")"
check_eq "finish snapshot: worker edit not adopted" "0" "$(jq -r '(.active.owned_paths // []) | index("src.txt") != null | if . then "1" else "0" end' "$P_FS/.boss/state.json")"
rm -f "$STUB/finish-fail-flag"
printf 'operator edit\n' >"$P_FS/op.txt"
fs_req_before="$(jq -r '.pending_request.id // empty' "$P_FS/.boss/state.json")"
out="$(run_boss resume --project "$P_FS" --once --json)"
check_eq "finish snapshot resume: pauses snapshot_error" "snapshot_error" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "finish snapshot resume: new request id" "true" "$([ -n "$fs_req_before" ] && [ "$(jq -r '.pending_request.id // empty' "$P_FS/.boss/state.json")" != "$fs_req_before" ] && echo true || echo false)"
check_eq "finish snapshot resume: active kept" "fs-one" "$(printf '%s' "$out" | jq -r '.active_change')"
check_eq "finish snapshot resume: not archived" "0" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_contains "finish snapshot resume: diagnostic" "ownership unknown" "$(printf '%s' "$out" | jq -r '.last_result.error')"
check_contains "finish snapshot resume: operator edit kept" "operator edit" "$(cat "$P_FS/op.txt")"
check_eq "finish snapshot resume: operator not adopted" "0" "$(jq -r '(.active.owned_paths // []) | index("op.txt") != null | if . then "1" else "0" end' "$P_FS/.boss/state.json")"
check_eq "finish snapshot resume: no apply commit merged" "0" "$(git -C "$P_FS" log master --oneline --grep='apply fs-one' | wc -l | tr -d ' ')"
check_eq "finish snapshot resume: operator not on branch" "0" "$(git -C "$P_FS" cat-file -e boss/fs-one:op.txt 2>/dev/null && echo 1 || echo 0)"

# 12. Two changes through archive and continuation, stop after two.
new_stub_state two
P_TWO="$TMP/proj-two"
make_project "$P_TWO"
printf -- '- [ ] two-a — pending\n- [ ] two-b — pending\n' >"$P_TWO/openspec/queue.md"
out="$(run_boss run --project "$P_TWO" --json)"
check_eq "two: both archived" "2" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_eq "two: outcome no_next_change" "no_next_change" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "two: archived both dirs" "2" "$(ls -d "$P_TWO"/openspec/changes/archive/*-two-* 2>/dev/null | wc -l | tr -d ' ')"
check_eq "two: base branch restored" "master" "$(git -C "$P_TWO" branch --show-current)"
check_eq "two: queue done" "2" "$(grep -c '^- \[x\]' "$P_TWO/openspec/queue.md" || true)"
check_eq "two: journal mentions both" "2" "$(grep -c 'archived change two-' "$P_TWO/.boss/journal.md" || true)"
check_eq "two: state idle" "idle" "$(jq -r '.status' "$P_TWO/.boss/state.json")"
check_eq "two: normal transitions create no request" "null" "$(jq -r '.pending_request // "null"' "$P_TWO/.boss/state.json")"
check_eq "two: normal transitions request journal absent" "0" "$(grep -c 'operator request ' "$P_TWO/.boss/journal.md" || true)"

# 13. Removed surfaces, single skill, specs and wrappers.
err="$(run_boss_fail mission status x 2>&1)"
check_contains "removed: mission command" "command_removed" "$err"
for cmd in mission job finish park retarget retrigger interrupt inbox reconcile wait recover claim; do
  err="$(run_boss_fail "$cmd" x 2>&1)"
  check_contains "removed $cmd fails cleanly" "command_removed" "$err"
done
check_eq "removed: boss-mission file" "absent" "$([ -e "$ROOT/runtime/bin/boss-mission.sh" ] && echo present || echo absent)"
check_eq "removed: boss-jobs file" "absent" "$([ -e "$ROOT/runtime/bin/boss-jobs.sh" ] && echo present || echo absent)"
check_eq "removed: boss-waiter file" "absent" "$([ -e "$ROOT/runtime/bin/boss-waiter" ] && echo present || echo absent)"
check_eq "skill: only boss" "present" "$([ -d "$ROOT/boss" ] && [ ! -e "$ROOT/vision" ] && echo present || echo absent)"
check_eq "skill: vision absent" "absent" "$([ -e "$ROOT/vision/SKILL.md" ] && echo present || echo absent)"
skill_text="$(cat "$ROOT/boss/SKILL.md")"
check_not_contains "skill: no shared run markers" "shared:run:begin" "$skill_text"
check_not_contains "skill: no second skill reference" "vision/SKILL.md" "$skill_text"
check_contains "skill: goal and queue" "openspec/goal.md" "$skill_text"
check_contains "skill: stop and recovery" "boss stop" "$skill_text"
check_contains "skill: evidence rule" "zero executed tests" "$skill_text"
check_contains "skill: reporting rule" "Separate measured proof from inference" "$skill_text"
check_contains "skill: native workers" "--kind codex" "$skill_text"
check_contains "skill: unverifiable" "unverifiable" "$skill_text"
check_contains "skill: codex explore spelling" '$openspec-explore' "$skill_text"
check_contains "skill: codex propose spelling" '$openspec-propose' "$skill_text"
check_contains "skill: claude explore spelling" '/openspec-explore' "$skill_text"
check_contains "skill: claude propose spelling" '/openspec-propose' "$skill_text"
check_contains "skill: claude apply spelling" '/openspec-apply-change {change}' "$skill_text"
check_not_contains "skill: no claude legacy apply" '/opsx:apply' "$skill_text"
check_contains "skill: codex quota billing" 'billing = "quota"' "$skill_text"
check_contains "docs: README codex spellings" '$openspec-explore' "$(cat "$ROOT/README.md")"
check_contains "docs: README claude apply spelling" '/openspec-apply-change {change}' "$(cat "$ROOT/README.md")"
check_not_contains "docs: README no claude legacy apply" '/opsx:apply' "$(cat "$ROOT/README.md")"
check_contains "docs: CHANGELOG codex parity" "Codex engine spellings" "$(cat "$ROOT/CHANGELOG.md")"
boss_version="$(sed -n 's/^BOSS_VERSION="\([^"]*\)"$/\1/p' "$ROOT/runtime/bin/boss-lib.sh")"
skill_version="$(sed -n 's/^  version: "\([^"]*\)"$/\1/p' "$ROOT/boss/SKILL.md" | head -n 1)"
check_eq "skill: BOSS_VERSION parsed" "true" "$([ -n "$boss_version" ] && echo true || echo false)"
check_eq "skill: metadata version parsed" "true" "$([ -n "$skill_version" ] && echo true || echo false)"
check_eq "skill: metadata version matches BOSS_VERSION" "$boss_version" "$skill_version"
check_contains "skill: metadata version in CHANGELOG" "## $boss_version" "$(cat "$ROOT/CHANGELOG.md")"
help_text="$(run_boss --help 2>&1)"
for documented in run stop resume status request answer queue journal doctor test review session; do
  check_contains "skill/help: $documented documented" "boss $documented" "$help_text"
done
if [ -d "$ROOT/openspec/changes/boss-autonomous-loop" ]; then
# Archive compatibility: main specs stay at their pre-change state until the
# change is archived, and the deltas apply cleanly (real archive check when the
# CLI is present; structural delta check always).
arch_out="$(archive_delta_check 2>&1)"; arc=$?
check_eq "archive compat: delta check passes" "0" "$arc"
check_contains "archive compat: delta check message" "delta specs apply cleanly" "$arch_out"
check_contains "archive compat: retire_capabilities declared" "retire_capabilities: true" "$(cat "$ROOT/openspec/changes/boss-autonomous-loop/.openspec.yaml")"
check_eq "archive compat: pre-archive acp spec present" "present" "$([ -f "$ROOT/openspec/specs/acp-runner/spec.md" ] && echo present || echo absent)"
check_eq "archive compat: pre-archive new loop spec absent" "absent" "$([ -e "$ROOT/openspec/specs/boss-autonomous-loop" ] && echo present || echo absent)"
codex_delta="$(cat "$ROOT/openspec/changes/boss-autonomous-loop/specs/codex-native-runner/spec.md")"
check_contains "archive compat: codex delta adds metadata requirement" "### Requirement: Codex model pinning and metadata" "$codex_delta"
check_contains "archive compat: codex delta adds doctor requirement" "### Requirement: Codex doctor diagnostics" "$codex_delta"
check_not_contains "archive compat: codex delta removes stale policy scenario" "Policy reports bypass boundary" "$codex_delta"
if [ -n "$REAL_OPENSPEC" ]; then
  validation="$("$REAL_OPENSPEC" validate --all --strict 2>&1)"
  check_eq "specs: openspec validate --all --strict" "0" "$?"
  check_contains "specs: validate passes" "0 failed" "$validation"
  ARCH_TMP="$TMP/archive-check-copy"
  rm -rf "$ARCH_TMP"
  mkdir -p "$ARCH_TMP"
  cp -r "$ROOT/openspec" "$ARCH_TMP/openspec"
  archive_out="$(cd "$ARCH_TMP" && "$REAL_OPENSPEC" archive boss-autonomous-loop --yes --json 2>&1)"; arc=$?
  check_eq "archive dry-run: succeeds" "0" "$arc"
  check_eq "archive dry-run: archived change named" "boss-autonomous-loop" "$(printf '%s' "$archive_out" | jq -r '.archive.change // empty' 2>/dev/null || true)"
  specs_after="$(ls "$ARCH_TMP/openspec/specs" | sort | tr '\n' ' ' | sed 's/ $//')"
  check_eq "archive dry-run: final spec set" "boss-autonomous-loop boss-project-config boss-skill codex-native-runner" "$specs_after"
  skill_purpose="$(awk '/^## Purpose/{flag=1;next}/^## /{flag=0}flag' "$ARCH_TMP/openspec/specs/boss-skill/spec.md")"
  check_contains "archive dry-run: boss-skill purpose updated" "single self-contained" "$skill_purpose"
  check_not_contains "archive dry-run: boss-skill purpose no missions" "missions" "$skill_purpose"
  check_not_contains "archive dry-run: boss-skill purpose no vision" "vision" "$skill_purpose"
  check_not_contains "archive dry-run: boss-skill purpose no shared run" "shared run" "$skill_purpose"
  codex_after="$(cat "$ARCH_TMP/openspec/specs/codex-native-runner/spec.md")"
  check_contains "archive dry-run: codex metadata req present" "### Requirement: Codex model pinning and metadata" "$codex_after"
  check_contains "archive dry-run: codex doctor req present" "### Requirement: Codex doctor diagnostics" "$codex_after"
  check_not_contains "archive dry-run: no provider gate scenario" "Provider gate applies" "$codex_after"
  check_not_contains "archive dry-run: no policy_check scenario" "policy_check" "$codex_after"
  check_not_contains "archive dry-run: no metered refusal scenario" "Metered native Codex refused" "$codex_after"
  check_not_contains "archive dry-run: no shared block scenario" "Shared block stays identical" "$codex_after"
  check_eq "archive dry-run: change archived on disk" "1" "$(ls -d "$ARCH_TMP"/openspec/changes/archive/*-boss-autonomous-loop 2>/dev/null | wc -l | tr -d ' ')"
else
  # Even without the openspec CLI, assert the delta shape that archive will
  # apply: removed target requirements exist today, added requirements do not,
  # and the retired capabilities are declared.
  check_eq "archive compat: structural check without CLI" "0" "$arc"
fi
fi

# 15. Subscription quota monitoring: adapters, evaluator, config, gating,
# waiting/stop/resume, status/run output and doctor.
new_stub_state quota
QSTUB="$STUB"
QNOW=2000000000
QOBS="$(python3 -c 'import datetime,sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$QNOW")"
QCFG='{"enabled":true,"five_hour_stop_percent":90,"week_stop_percent":97,"poll_s":60,"claude":{"five_hour_stop_percent":90,"week_stop_percent":97},"codex":{"five_hour_stop_percent":90,"week_stop_percent":97}}'
QCFG_OVERRIDE='{"enabled":true,"five_hour_stop_percent":90,"week_stop_percent":97,"poll_s":60,"claude":{"five_hour_stop_percent":90,"week_stop_percent":95},"codex":{"five_hour_stop_percent":90,"week_stop_percent":97}}'
QCFG_DISABLED='{"enabled":false,"five_hour_stop_percent":90,"week_stop_percent":97,"poll_s":60,"claude":{"five_hour_stop_percent":90,"week_stop_percent":97},"codex":{"five_hour_stop_percent":90,"week_stop_percent":97}}'
quota_py() {
  local codex_dir="$1" claude_file="$2"; shift 2
  env BOSS_CODEX_SESSIONS_DIR="$codex_dir" BOSS_CLAUDE_RATE_LIMITS_FILE="$claude_file" \
    python3 "$ROOT/runtime/lib/boss_quota.py" "$@"
}
quota_boss() {
  local codex_dir="$1" claude_file="$2" now="$3"; shift 3
  env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
    TMPDIR="$STUB" BOSS_CODEX_SESSIONS_DIR="$codex_dir" BOSS_CLAUDE_RATE_LIMITS_FILE="$claude_file" BOSS_QUOTA_NOW="$now" \
    bash "$ROOT/runtime/bin/boss" "$@"
}
quota_boss_bg() {
  local codex_dir="$1" claude_file="$2" now="$3"; shift 3
  exec env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
    TMPDIR="$STUB" BOSS_CODEX_SESSIONS_DIR="$codex_dir" BOSS_CLAUDE_RATE_LIMITS_FILE="$claude_file" BOSS_QUOTA_NOW="$now" \
    bash "$ROOT/runtime/bin/boss" "$@"
}
write_claude_quota_file() {
  local file="$1" u5="$2" uw="$3" r5="$4" rw="$5" at="${6:-}"
  [ -n "$at" ] || at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  mkdir -p "$(dirname "$file")"
  jq -nc --arg at "$at" --argjson u5 "$u5" --argjson uw "$uw" --argjson r5 "$r5" --argjson rw "$rw" \
    '{at: $at, rate_limits: {five_hour: {used_percentage: $u5, resets_at: $r5}, seven_day: {used_percentage: $uw, resets_at: $rw}}}' >"$file"
}
write_codex_quota_file() {
  local file="$1" u5="$2" uw="$3" r5="$4" rw="$5" at="${6:-}"
  [ -n "$at" ] || at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  mkdir -p "$(dirname "$file")"
  jq -nc --arg at "$at" --argjson u5 "$u5" --argjson uw "$uw" --argjson r5 "$r5" --argjson rw "$rw" \
    '{timestamp: $at, type: "event_msg", payload: {info: {rate_limits: {primary: {used_percent: $u5, window_minutes: 300, resets_at: $r5}, secondary: {used_percent: $uw, window_minutes: 10080, resets_at: $rw}}}}}' >"$file"
}
quota_tree_state() {
  local dir="$1" f
  find "$dir" -type f 2>/dev/null | sort | while IFS= read -r f; do
    [ -n "$f" ] && sha256sum "$f"
  done
}
seed_quota_active_state() {
  local project="$1" change="$2" phase="${3:-apply}" branch base started
  branch="boss/$(printf '%s' "$change" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9_-]/-/g')"
  base="$(git -C "$project" branch --show-current)"
  if git -C "$project" show-ref --verify --quiet "refs/heads/$branch"; then
    git -C "$project" checkout -q "$branch"
  else
    git -C "$project" checkout -q -b "$branch" "$base"
  fi
  started="$(date '+%Y-%m-%dT%H:%M:%S%z')"
  mkdir -p "$project/.boss"
  jq -n --arg change "$change" --arg phase "$phase" --arg branch "$branch" \
    --arg base "$base" --arg started "$started" '
    {version: 1, active_change: $change, phase: $phase, branch: $branch,
     base_branch: $base, status: "running", paused: false, stop_requested: false,
     started_at: $started, updated_at: $started, workers: {}, worker: null,
     review_worker: null, plan_worker: null, apply_fix_rounds: 0, last_test: null,
     last_review: null, model: null, next_change: null, derived_from_goal: false,
     active: {change: $change, phase: $phase, branch: $branch, base_branch: $base,
       started_at: $started, worker: null, last_test: null, last_review: null,
       owned_paths: [], owned_fingerprints: {}},
     last_result: {status: "started", change: $change, source: "queue", at: $started}}' \
    >"$project/.boss/state.json"
}

# 15a. Read-only adapters: Codex rollouts and Claude statusline state.
QAD="$QSTUB/adapters"
mkdir -p "$QAD/codex/2026/12/18" "$QAD/claude"
QAD_CLAUDE="$QAD/claude/rate-limits.json"
cat >"$QAD/codex/2026/12/18/rollout-a.jsonl" <<EOF
{"timestamp":"$QOBS","type":"event_msg","payload":{"info":{"rate_limits":{"primary":{"used_percent":41,"window_minutes":300,"resets_at":$((QNOW + 3600))},"secondary":{"used_percent":30,"window_minutes":10080,"resets_at":$((QNOW + 7200))}}}}}
EOF
write_claude_quota_file "$QAD_CLAUDE" 45 30 "$((QNOW + 3600))" "$((QNOW + 7200))" "$QOBS"
out="$(quota_py "$QAD/codex" "$QAD_CLAUDE" evaluate --kind codex --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: codex eligible" "eligible" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota adapter: codex five hour used" "41" "$(printf '%s' "$out" | jq -r '.windows.five_hour.used_percent')"
check_eq "quota adapter: codex five hour window" "300" "$(printf '%s' "$out" | jq -r '.windows.five_hour.window_minutes')"
check_eq "quota adapter: codex five hour reset" "$((QNOW + 3600))" "$(printf '%s' "$out" | jq -r '.windows.five_hour.resets_at')"
check_eq "quota adapter: codex week used" "30" "$(printf '%s' "$out" | jq -r '.windows.week.used_percent')"
check_eq "quota adapter: codex week window" "10080" "$(printf '%s' "$out" | jq -r '.windows.week.window_minutes')"
check_eq "quota adapter: codex remaining" "59" "$(printf '%s' "$out" | jq -r '.windows.five_hour.remaining_percent')"
check_contains "quota adapter: codex source" "rollout-a.jsonl" "$(printf '%s' "$out" | jq -r '.source')"
check_eq "quota adapter: codex observed" "$QOBS" "$(printf '%s' "$out" | jq -r '.observed_at')"
# A newer-mtime session whose last rate_limits record is older must not hide
# a newer snapshot from another session (early quota-resume regression).
QMT="$QSTUB/adapters-mtime"
write_codex_quota_file "$QMT/newer-file/2026/12/20/rollout-a.jsonl" 85 44 "$((QNOW + 5000))" "$((QNOW + 7200))" "2026-12-20T14:22:16Z"
write_codex_quota_file "$QMT/older-file/2026/12/20/rollout-b.jsonl" 98 46 "$((QNOW + 5000))" "$((QNOW + 7200))" "2026-12-20T15:29:04Z"
touch -d '2026-12-20 18:33:33' "$QMT/newer-file/2026/12/20/rollout-a.jsonl"
touch -d '2026-12-20 16:29:04' "$QMT/older-file/2026/12/20/rollout-b.jsonl"
out="$(quota_py "$QMT" "$QSTUB/no-claude" evaluate --kind codex --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: newest record wins over mtime" "blocked" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota adapter: newest record used percent" "98" "$(printf '%s' "$out" | jq -r '.windows.five_hour.used_percent')"
check_contains "quota adapter: newest record source" "rollout-b.jsonl" "$(printf '%s' "$out" | jq -r '.source')"
out="$(quota_py "$QAD/codex" "$QAD_CLAUDE" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: claude eligible" "eligible" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota adapter: claude five hour used" "45" "$(printf '%s' "$out" | jq -r '.windows.five_hour.used_percent')"
check_eq "quota adapter: claude week used" "30" "$(printf '%s' "$out" | jq -r '.windows.week.used_percent')"
check_eq "quota adapter: claude reset" "$((QNOW + 7200))" "$(printf '%s' "$out" | jq -r '.windows.week.resets_at')"
check_eq "quota adapter: claude observed" "$QOBS" "$(printf '%s' "$out" | jq -r '.observed_at')"
check_eq "quota adapter: claude source" "$QAD_CLAUDE" "$(printf '%s' "$out" | jq -r '.source')"

# Missing and malformed sources/windows are unknown, never zero.
tmp_missing="$QSTUB/adapters-missing"
out="$(quota_py "$tmp_missing/codex" "$tmp_missing/claude.json" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: missing source unknown" "unknown" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota adapter: missing five hour null" "null" "$(printf '%s' "$out" | jq -r '.windows.five_hour.used_percent // "null"')"
check_eq "quota adapter: missing week null" "null" "$(printf '%s' "$out" | jq -r '.windows.week.used_percent // "null"')"
check_contains "quota adapter: missing warning" "missing" "$(printf '%s' "$out" | jq -r '.warnings | join(" ")')"
QONE="$QSTUB/claude-one-window.json"
jq -nc --arg at "$QOBS" --argjson r "$((QNOW + 3600))" '{at: $at, rate_limits: {five_hour: {used_percentage: 10, resets_at: $r}}}' >"$QONE"
out="$(quota_py "$QSTUB/no-codex" "$QONE" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: present window used" "10" "$(printf '%s' "$out" | jq -r '.windows.five_hour.used_percent')"
check_eq "quota adapter: missing window unknown" "unknown" "$(printf '%s' "$out" | jq -r '.windows.week.status')"
check_eq "quota adapter: missing window null used" "null" "$(printf '%s' "$out" | jq -r '.windows.week.used_percent // "null"')"
check_eq "quota adapter: missing window null remaining" "null" "$(printf '%s' "$out" | jq -r '.windows.week.remaining_percent // "null"')"
check_contains "quota adapter: missing window warning" "window(s) unknown: week" "$(printf '%s' "$out" | jq -r '.warnings | join(" ")')"
QMALW="$QSTUB/claude-malformed-window.json"
jq -nc --arg at "$QOBS" --argjson r "$((QNOW + 3600))" '{at: $at, rate_limits: {five_hour: {used_percentage: "abc", resets_at: "nope"}, seven_day: {used_percentage: 10, resets_at: $r}}}' >"$QMALW"
out="$(quota_py "$QSTUB/no-codex" "$QMALW" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: malformed window null" "null" "$(printf '%s' "$out" | jq -r '.windows.five_hour.used_percent // "null"')"
check_eq "quota adapter: malformed window unknown" "unknown" "$(printf '%s' "$out" | jq -r '.windows.five_hour.status')"
check_eq "quota adapter: malformed other window kept" "10" "$(printf '%s' "$out" | jq -r '.windows.week.used_percent')"
QBAD="$QSTUB/claude-malformed.json"
printf '{not-json\n' >"$QBAD"
out="$(quota_py "$QSTUB/no-codex" "$QBAD" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: malformed unknown" "unknown" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_contains "quota adapter: malformed warning" "malformed" "$(printf '%s' "$out" | jq -r '.warnings | join(" ")')"
QBIGC="$QSTUB/claude-oversized.json"
python3 - "$QBIGC" <<'PY'
import sys
open(sys.argv[1], "w").write('{"pad":"' + ("x" * (1024 * 1024 + 100)) + '"}')
PY
out="$(quota_py "$QSTUB/no-codex" "$QBIGC" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: oversized claude unknown" "unknown" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_contains "quota adapter: oversized claude bound" "exceeds" "$(printf '%s' "$out" | jq -r '.warnings | join(" ")')"
QBIGX="$QSTUB/codex-oversized/2026/rollout-big.jsonl"
mkdir -p "$(dirname "$QBIGX")"
python3 - "$QBIGX" "$QOBS" "$((QNOW + 3600))" <<'PY'
import sys
path, obs, reset = sys.argv[1], sys.argv[2], int(sys.argv[3])
with open(path, "w") as fh:
    fh.write('{"timestamp":"%s","payload":{"info":{"rate_limits":{"primary":{"used_percent":41,"resets_at":%d}}}}}\n' % (obs, reset))
    filler = '{"type":"filler","pad":"' + ("y" * 900) + '"}\n'
    while fh.tell() < 2 * 1024 * 1024:
        fh.write(filler)
PY
out="$(quota_py "$QSTUB/codex-oversized" "$QSTUB/no-claude" evaluate --kind codex --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: oversized codex unknown" "unknown" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota adapter: oversized codex bounded null" "null" "$(printf '%s' "$out" | jq -r '.windows.five_hour.used_percent // "null"')"

# Past reset time makes a window fresh (used reset to zero, no stale block).
QEXP="$QSTUB/claude-expired.json"
write_claude_quota_file "$QEXP" 99 99 "$((QNOW - 100))" "$((QNOW - 50))" "$QOBS"
out="$(quota_py "$QSTUB/no-codex" "$QEXP" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: expired reset eligible" "eligible" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota adapter: expired reset fresh five hour" "0" "$(printf '%s' "$out" | jq -r '.windows.five_hour.used_percent')"
check_eq "quota adapter: expired reset fresh week" "0" "$(printf '%s' "$out" | jq -r '.windows.week.used_percent')"
check_eq "quota adapter: expired reset flag" "true" "$(printf '%s' "$out" | jq -r '.windows.five_hour.reset_passed')"
QXEXP="$QSTUB/codex-expired-reached/2026/rollout.jsonl"
mkdir -p "$(dirname "$QXEXP")"
cat >"$QXEXP" <<EOF
{"timestamp":"$QOBS","payload":{"info":{"rate_limit_reached_type":"primary","rate_limits":{"primary":{"used_percent":100,"resets_at":$((QNOW - 10))},"secondary":{"used_percent":10,"resets_at":$((QNOW + 1000))}}}}}
EOF
out="$(quota_py "$QSTUB/codex-expired-reached" "$QSTUB/no-claude" evaluate --kind codex --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: reached past reset eligible" "eligible" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota adapter: reached past reset fresh" "0" "$(printf '%s' "$out" | jq -r '.windows.five_hour.used_percent')"

# Explicit limit-reached flags block even without percentages.
QLIM="$QSTUB/claude-limit-reached.json"
jq -nc --arg at "$QOBS" '{at: $at, rate_limits: {rate_limit_reached_type: "five_hour"}}' >"$QLIM"
out="$(quota_py "$QSTUB/no-codex" "$QLIM" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: claude reached blocked" "blocked" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota adapter: claude reached flag" "true" "$(printf '%s' "$out" | jq -r '.blocking_windows[0].reached')"
check_eq "quota adapter: claude reached no percent" "null" "$(printf '%s' "$out" | jq -r '.windows.five_hour.used_percent // "null"')"
QX_LIM="$QSTUB/codex-limit-reached/2026/rollout.jsonl"
mkdir -p "$(dirname "$QX_LIM")"
jq -nc --arg at "$QOBS" '{timestamp: $at, payload: {info: {rate_limit_reached_type: "primary", rate_limits: {}}}}' >"$QX_LIM"
out="$(quota_py "$QSTUB/codex-limit-reached" "$QSTUB/no-claude" evaluate --kind codex --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: codex reached blocked" "blocked" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota adapter: codex reached flag" "true" "$(printf '%s' "$out" | jq -r '.blocking_windows[0].reached')"
# Sentinel reached strings are not a reached limit.
QSENT="$QSTUB/claude-sentinel-reached.json"
jq -nc --arg at "$QOBS" --argjson r "$((QNOW + 3600))" '{at: $at, rate_limits: {rate_limit_reached_type: "none", five_hour: {used_percentage: 10, resets_at: $r}, seven_day: {used_percentage: 20, resets_at: $r}}}' >"$QSENT"
out="$(quota_py "$QSTUB/no-codex" "$QSENT" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: sentinel none eligible" "eligible" "$(printf '%s' "$out" | jq -r '.eligibility')"
QSENT2="$QSTUB/claude-sentinel-false.json"
jq -nc --arg at "$QOBS" --argjson r "$((QNOW + 3600))" '{at: $at, rate_limits: {rate_limit_reached_type: "false", five_hour: {used_percentage: 10, resets_at: $r}, seven_day: {used_percentage: 20, resets_at: $r}}}' >"$QSENT2"
out="$(quota_py "$QSTUB/no-codex" "$QSENT2" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: sentinel false eligible" "eligible" "$(printf '%s' "$out" | jq -r '.eligibility')"
# A Codex record carrying only an enclosing reached flag (no rate_limits) blocks.
QX_REACHED_ONLY="$QSTUB/codex-reached-only/2026/rollout.jsonl"
mkdir -p "$(dirname "$QX_REACHED_ONLY")"
jq -nc --arg at "$QOBS" '{timestamp: $at, type: "event_msg", payload: {info: {rate_limit_reached_type: "primary"}}}' >"$QX_REACHED_ONLY"
out="$(quota_py "$QSTUB/codex-reached-only" "$QSTUB/no-claude" evaluate --kind codex --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: reached-only codex blocked" "blocked" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota adapter: reached-only codex flag" "true" "$(printf '%s' "$out" | jq -r '.blocking_windows[0].reached')"
# MAX_CODEX_LINES bounds the scanned tail: an old rate_limits record beyond
# the last 5000 lines is not read and the provider stays unknown.
QX_LINES="$QSTUB/codex-many-lines/2026/rollout.jsonl"
mkdir -p "$(dirname "$QX_LINES")"
python3 - "$QX_LINES" "$QOBS" "$((QNOW + 3600))" <<'PY'
import json, sys
path, obs, reset = sys.argv[1], sys.argv[2], int(sys.argv[3])
with open(path, "w") as fh:
    fh.write(json.dumps({"timestamp": obs, "payload": {"info": {"rate_limits": {"primary": {"used_percent": 41, "resets_at": reset}}}}}) + "\n")
    for i in range(5100):
        fh.write(json.dumps({"type": "filler", "n": i}) + "\n")
PY
out="$(quota_py "$QSTUB/codex-many-lines" "$QSTUB/no-claude" evaluate --kind codex --now "$QNOW" --config-json "$QCFG")"
check_eq "quota adapter: max codex lines bounded" "unknown" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota adapter: max codex lines null" "null" "$(printf '%s' "$out" | jq -r '.windows.five_hour.used_percent // "null"')"

# Read-only: adapter checks never change provider files.
QAD_BEFORE="$(quota_tree_state "$QAD")"
quota_py "$QAD/codex" "$QAD_CLAUDE" evaluate --kind codex --now "$QNOW" --config-json "$QCFG" >/dev/null
quota_py "$QAD/codex" "$QAD_CLAUDE" evaluate --kind claude --now "$QNOW" --config-json "$QCFG" >/dev/null
QAD_AFTER="$(quota_tree_state "$QAD")"
check_eq "quota adapter: provider files untouched" "$QAD_BEFORE" "$QAD_AFTER"

# 15b. Shared eligibility evaluator fixtures.
QEV="$QSTUB/evaluator"
mkdir -p "$QEV"
write_claude_quota_file "$QEV/below.json" 89 96 "$((QNOW + 100))" "$((QNOW + 1000))" "$QOBS"
out="$(quota_py "$QSTUB/no-codex" "$QEV/below.json" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota eval: below threshold eligible" "eligible" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota eval: below threshold no blocking" "0" "$(printf '%s' "$out" | jq -r '.blocking_windows | length')"
check_eq "quota eval: thresholds defaults" "90/97/60" "$(printf '%s' "$out" | jq -r '"\(.thresholds.five_hour_stop_percent)/\(.thresholds.week_stop_percent)/\(.thresholds.poll_s)"')"
check_eq "quota eval: source and observed" "$QEV/below.json|$QOBS" "$(printf '%s' "$out" | jq -r '"\(.source)|\(.observed_at)"')"
check_eq "quota eval: below threshold resume null" "null" "$(printf '%s' "$out" | jq -r '.resume_at // "null"')"
write_claude_quota_file "$QEV/at.json" 90 10 "$((QNOW + 100))" "$((QNOW + 1000))" "$QOBS"
out="$(quota_py "$QSTUB/no-codex" "$QEV/at.json" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota eval: threshold reached blocked" "blocked" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota eval: threshold blocking window" "claude/five_hour/90/90" "$(printf '%s' "$out" | jq -r '.blocking_windows[0] | "\(.provider)/\(.window)/\(.used_percent)/\(.threshold_percent)"')"
check_eq "quota eval: threshold resume_at" "$((QNOW + 100))" "$(printf '%s' "$out" | jq -r '.resume_at')"
write_codex_quota_file "$QEV/multi/2026/rollout.jsonl" 95 99 "$((QNOW + 100))" "$((QNOW + 500))" "$QOBS"
out="$(quota_py "$QEV/multi" "$QSTUB/no-claude" evaluate --kind codex --now "$QNOW" --config-json "$QCFG")"
check_eq "quota eval: multiple windows blocked" "blocked" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota eval: multiple blocking count" "2" "$(printf '%s' "$out" | jq -r '.blocking_windows | length')"
check_eq "quota eval: max reset chosen" "$((QNOW + 500))" "$(printf '%s' "$out" | jq -r '.resume_at')"
write_claude_quota_file "$QEV/override.json" 10 96 "$((QNOW + 100))" "$((QNOW + 1000))" "$QOBS"
out="$(quota_py "$QSTUB/no-codex" "$QEV/override.json" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota eval: default allows week 96" "eligible" "$(printf '%s' "$out" | jq -r '.eligibility')"
out="$(quota_py "$QSTUB/no-codex" "$QEV/override.json" evaluate --kind claude --now "$QNOW" --config-json "$QCFG_OVERRIDE")"
check_eq "quota eval: override blocks week 96" "blocked" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota eval: override threshold value" "95" "$(printf '%s' "$out" | jq -r '.blocking_windows[0].threshold_percent')"
out="$(quota_py "$QSTUB/no-codex" "$QEV/override.json" evaluate --kind claude --now "$QNOW" --config-json "$QCFG_DISABLED")"
check_eq "quota eval: disabled allows work" "eligible" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota eval: disabled threshold flag" "false" "$(printf '%s' "$out" | jq -r '.thresholds.enabled')"
write_claude_quota_file "$QEV/expired.json" 99 99 "$((QNOW - 100))" "$((QNOW - 50))" "$QOBS"
out="$(quota_py "$QSTUB/no-codex" "$QEV/expired.json" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota eval: expired reset eligible" "eligible" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota eval: expired reset fresh" "0" "$(printf '%s' "$out" | jq -r '.windows.five_hour.used_percent')"
out="$(quota_py "$QSTUB/no-codex" "$QSTUB/no-claude" evaluate --kind claude --now "$QNOW" --config-json "$QCFG")"
check_eq "quota eval: unknown data" "unknown" "$(printf '%s' "$out" | jq -r '.eligibility')"
check_eq "quota eval: unknown flag" "true" "$(printf '%s' "$out" | jq -r '.unknown')"
check_contains "quota eval: unknown warning" "unknown" "$(printf '%s' "$out" | jq -r '.warnings | join(" ")')"

# 15c. Project [quota] config validation, defaults and template keys.
QCFGPROJ="$TMP/proj-quota-config"
mkdir -p "$QCFGPROJ/openspec"
write_quota_cfg() {
  local extra="${1:-}" tests_extra="${2:-}"
  cat >"$QCFGPROJ/boss.toml" <<EOF
[roles]
apply = "codex"
[runners.codex]
kind = "codex"
model = "m"
[tests]
command = "echo 1 passed, 0 failed"
timeout_s = 5
$tests_extra
$extra
EOF
}
write_quota_cfg "" ""
out="$(run_boss config-json --project "$QCFGPROJ")"
check_eq "quota config: default enabled" "true" "$(printf '%s' "$out" | jq -r '.quota.enabled')"
check_eq "quota config: default five hour" "90" "$(printf '%s' "$out" | jq -r '.quota.five_hour_stop_percent')"
check_eq "quota config: default week" "97" "$(printf '%s' "$out" | jq -r '.quota.week_stop_percent')"
check_eq "quota config: default poll" "60" "$(printf '%s' "$out" | jq -r '.quota.poll_s')"
check_eq "quota config: defaults inherited claude" "90/97" "$(printf '%s' "$out" | jq -r '"\(.quota.claude.five_hour_stop_percent)/\(.quota.claude.week_stop_percent)"')"
check_eq "quota config: defaults inherited codex" "90/97" "$(printf '%s' "$out" | jq -r '"\(.quota.codex.five_hour_stop_percent)/\(.quota.codex.week_stop_percent)"')"
write_quota_cfg $'[quota]\nenabled = true\nfive_hour_stop_percent = 80\nweek_stop_percent = 95\npoll_s = 5\n[quota.claude]\nweek_stop_percent = 90\n[quota.codex]\nfive_hour_stop_percent = 85' ""
out="$(run_boss config-json --project "$QCFGPROJ")"
check_eq "quota config: overrides accepted" "true/80/95/5" "$(printf '%s' "$out" | jq -r '"\(.quota.enabled)/\(.quota.five_hour_stop_percent)/\(.quota.week_stop_percent)/\(.quota.poll_s)"')"
check_eq "quota config: claude override" "80/90" "$(printf '%s' "$out" | jq -r '"\(.quota.claude.five_hour_stop_percent)/\(.quota.claude.week_stop_percent)"')"
check_eq "quota config: codex override" "85/95" "$(printf '%s' "$out" | jq -r '"\(.quota.codex.five_hour_stop_percent)/\(.quota.codex.week_stop_percent)"')"
write_quota_cfg $'[quota]\nenabled = false' ""
out="$(run_boss config-json --project "$QCFGPROJ")"
check_eq "quota config: disabled accepted" "false" "$(printf '%s' "$out" | jq -r '.quota.enabled')"
qbad=0
for snippet in \
  $'[quota]\nfive_hour_stop_percent = 0' \
  $'[quota]\nfive_hour_stop_percent = 101' \
  $'[quota]\nfive_hour_stop_percent = 90.5' \
  $'[quota]\npoll_s = 0' \
  $'[quota]\npoll_s = 1.5' \
  $'[quota]\nenabled = "yes"' \
  $'[quota]\nunknown_key = 1' \
  $'[quota]\nclaude = "x"' \
  $'[quota.claude]\nweek_stop_percent = 0' \
  $'[quota.claude]\npoll_s = 5'; do
  qbad=$((qbad + 1))
  write_quota_cfg "$snippet" ""
  err="$(run_boss_fail config-json --project "$QCFGPROJ")"; rc=$?
  check_eq "quota config: invalid $qbad rejected" "1" "$rc"
  check_contains "quota config: invalid $qbad token" "invalid_quota_config" "$err"
done
cat >"$QCFGPROJ/boss.toml" <<'EOF'
quota = "nope"
[roles]
apply = "codex"
[runners.codex]
kind = "codex"
model = "m"
EOF
err="$(run_boss_fail config-json --project "$QCFGPROJ")"; rc=$?
check_eq "quota config: non-table quota rejected" "1" "$rc"
check_contains "quota config: non-table token" "invalid_quota_config" "$err"
write_quota_cfg "" $'quota = true'
err="$(run_boss_fail config-json --project "$QCFGPROJ")"; rc=$?
check_eq "quota config: tests quota rejected" "1" "$rc"
check_contains "quota config: tests quota token" "invalid_quota_config" "$err"
QINIT="$TMP/proj-quota-init"
mkdir -p "$QINIT/openspec"
run_boss init --project "$QINIT" >/dev/null 2>&1
qinit_cfg="$(cat "$QINIT/boss.toml")"
for qkey in '# [quota]' '# enabled = true' '# five_hour_stop_percent = 90' '# week_stop_percent = 97' '# poll_s = 60' '# [quota.claude]' '# [quota.codex]'; do
  check_contains "quota template: $qkey" "$qkey" "$qinit_cfg"
done

# 15d. Blocked queued start waits inside boss run, creates nothing while
# waiting, then starts that same queue item after reset.
new_stub_state quota-queued
P_QQ="$TMP/proj-quota-queued"
make_project "$P_QQ" $'[quota]\npoll_s = 1' $'[roles]\nplan = "claude"\napply = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QQ/boss.toml"
printf -- '- [ ] quota-queued — pending\n' >"$P_QQ/openspec/queue.md"
QQ_CODEX="$QSTUB/no-codex-queued"
QQ_CLAUDE="$QSTUB/queued-claude.json"
QNOW_Q="$(date +%s)"
QRESET_Q=$((QNOW_Q + 3600))
write_claude_quota_file "$QQ_CLAUDE" 95 20 "$QRESET_Q" "$((QNOW_Q + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
quota_boss_bg "$QQ_CODEX" "$QQ_CLAUDE" "" run --project "$P_QQ" --once --json >"$STUB/queued.out" 2>"$STUB/queued.err" &
qpid=$!
wait_for_bg "quota queued: waiting state" '[ -f "$P_QQ/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_QQ/.boss/state.json")" = waiting_quota ]' "$qpid"
qq_state="$(cat "$P_QQ/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota queued: waiting status" "waiting_quota" "$(printf '%s' "$qq_state" | jq -r '.status // empty')"
check_eq "quota queued: active null while waiting" "null" "$(printf '%s' "$qq_state" | jq -r '.active_change // "null"')"
check_eq "quota queued: no phase while waiting" "null" "$(printf '%s' "$qq_state" | jq -r '.phase // "null"')"
check_eq "quota queued: pause reason" "quota_exhausted" "$(printf '%s' "$qq_state" | jq -r '.pause_reason // empty')"
check_eq "quota queued: wait context" "pre_start" "$(printf '%s' "$qq_state" | jq -r '.quota_wait.context // empty')"
check_eq "quota queued: wait change" "quota-queued" "$(printf '%s' "$qq_state" | jq -r '.quota_wait.change // empty')"
check_eq "quota queued: wait phase" "explore" "$(printf '%s' "$qq_state" | jq -r '.quota_wait.phase // empty')"
check_eq "quota queued: wait provider" "claude" "$(printf '%s' "$qq_state" | jq -r '.quota_wait.provider // empty')"
check_eq "quota queued: wait window" "five_hour/95/90" "$(printf '%s' "$qq_state" | jq -r '.quota_wait.blocking_windows[0] | "\(.window)/\(.used_percent)/\(.threshold_percent)"')"
check_eq "quota queued: wait resume_at" "$QRESET_Q" "$(printf '%s' "$qq_state" | jq -r '.quota_wait.resume_at')"
check_eq "quota queued: queue stays pending" "pending" "$(run_boss queue --project "$P_QQ" --json | jq -r '.queue[] | select(.change=="quota-queued") | .status')"
check_eq "quota queued: no branch while waiting" "0" "$(git -C "$P_QQ" branch --format='%(refname:short)' | grep -c '^boss/' || true)"
check_eq "quota queued: no tab while waiting" "0" "$(grep -c '^tab create ' "$HERDR_STUB_LOG" || true)"
check_eq "quota queued: no worker while waiting" "0" "$([ -s "$HERDR_AGENT_START_LOG" ] && echo 1 || echo 0)"
check_contains "quota queued: pause journal" "quota pause waiting_quota (pre_start)" "$(cat "$P_QQ/.boss/journal.md")"
check_contains "quota queued: pause window detail" "provider=claude window=five_hour used=95% threshold=90%" "$(cat "$P_QQ/.boss/journal.md")"
: >"$TMP/quota-pause-order.log"
quota_order="$(QUOTA_ORDER_LOG="$TMP/quota-pause-order.log" bash -c '
  . "$1/runtime/bin/boss-lib.sh"
  . "$1/runtime/bin/boss-run.sh"
  quota_runner_kind() { printf "codex\n"; }
  quota_evaluate_kinds_json() { printf "%s" "{\"eligibility\":\"blocked\",\"provider\":\"codex\",\"blocking_windows\":[],\"resume_at\":null}"; }
  quota_record_state() { :; }
  quota_clear_manual_wait() { :; }
  quota_journal_warnings() { :; }
  journal_append() { printf "journal\n" >>"$QUOTA_ORDER_LOG"; }
  state_update() { printf "state\n" >>"$QUOTA_ORDER_LOG"; }
  quota_manual_block /p "{\"kind\":\"codex\"}" pre_start change phase
  cat "$QUOTA_ORDER_LOG"
' _ "$ROOT")"
check_eq "quota pause: journal written before waiting state" "$(printf 'journal\nstate')" "$quota_order"
# Simulate the reset arriving: the stale window's reset time is now past.
write_claude_quota_file "$QQ_CLAUDE" 10 20 "$((QNOW_Q - 1))" "$((QNOW_Q + 3600))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
wait_bounded "$qpid" 20; qrc=$?
check_eq "quota queued: run exits zero" "0" "$qrc"
qout="$(cat "$STUB/queued.out")"
check_eq "quota queued: archived after reset" "finished" "$(printf '%s' "$qout" | jq -r '.outcome')"
check_eq "quota queued: one archived" "1" "$(printf '%s' "$qout" | jq -r '.archived | length')"
check_eq "quota queued: same change archived" "quota-queued" "$(printf '%s' "$qout" | jq -r '.archived[0].change')"
check_eq "quota queued: run quota provider" "claude" "$(printf '%s' "$qout" | jq -r '.quota.provider')"
check_eq "quota queued: run quota windows" "0" "$(printf '%s' "$qout" | jq -r '.quota.windows.five_hour.used_percent')"
check_eq "quota queued: run quota thresholds" "90/97/1" "$(printf '%s' "$qout" | jq -r '"\(.quota.thresholds.five_hour_stop_percent)/\(.quota.thresholds.week_stop_percent)/\(.quota.thresholds.poll_s)"')"
check_eq "quota queued: run quota observed" "present" "$([ -n "$(printf '%s' "$qout" | jq -r '.quota.observed_at // empty')" ] && echo present || echo absent)"
check_eq "quota queued: run quota source" "$QQ_CLAUDE" "$(printf '%s' "$qout" | jq -r '.quota.source')"
check_eq "quota queued: run not blocked" "false" "$(printf '%s' "$qout" | jq -r '.quota.blocked')"
check_eq "quota queued: run not unknown" "false" "$(printf '%s' "$qout" | jq -r '.quota.unknown')"
check_eq "quota queued: run not waiting" "false" "$(printf '%s' "$qout" | jq -r '.waiting_quota')"
check_eq "quota queued: run resume_at null" "null" "$(printf '%s' "$qout" | jq -r '.resume_at // "null"')"
check_eq "quota queued: branch cleaned" "master" "$(git -C "$P_QQ" branch --show-current)"
check_eq "quota queued: single queue entry" "1" "$(grep -c 'quota-queued' "$P_QQ/openspec/queue.md" || true)"
check_contains "quota queued: queue done" "- [x] quota-queued — done" "$(cat "$P_QQ/openspec/queue.md")"
check_contains "quota queued: resume journal" "quota resume: provider claude reset $QRESET_Q resumed change quota-queued phase explore (context pre_start;" "$(cat "$P_QQ/.boss/journal.md")"

# 15e. A worker turn that exhausts quota keeps the phase, runs no tests or
# commit, waits for the short reset and re-prompts with the resume note.
new_stub_state quota-active
P_QA="$TMP/proj-quota-active"
make_project "$P_QA" $'[quota]\npoll_s = 1' $'[roles]\nplan = "opencode"\napply = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QA/boss.toml"
printf -- '- [ ] quota-active — pending\n' >"$P_QA/openspec/queue.md"
seed_quota_active_state "$P_QA" "quota-active" apply
QA_CODEX="$QSTUB/no-codex-active"
QA_CLAUDE="$QSTUB/active-claude.json"
QNOW_A="$(date +%s)"
write_claude_quota_file "$QA_CLAUDE" 10 10 "$((QNOW_A + 3600))" "$((QNOW_A + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
QA_PROMPTS="$STUB/active-prompts.log"
QA_MARKER="$STUB/active-exhausted-once"
: >"$QA_PROMPTS"
export HERDR_PROMPT_TEXT_LOG="$QA_PROMPTS" HERDR_CLAUDE_EXHAUST_FILE="$QA_CLAUDE" \
  HERDR_CLAUDE_EXHAUST_MARKER="$QA_MARKER" HERDR_CLAUDE_EXHAUST_RESET_S=3600
quota_boss_bg "$QA_CODEX" "$QA_CLAUDE" "" run --project "$P_QA" --once --json >"$STUB/active.out" 2>"$STUB/active.err" &
apid=$!
unset HERDR_PROMPT_TEXT_LOG HERDR_CLAUDE_EXHAUST_FILE HERDR_CLAUDE_EXHAUST_MARKER HERDR_CLAUDE_EXHAUST_RESET_S
wait_for_bg "quota active: waiting state" '[ -f "$P_QA/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_QA/.boss/state.json")" = waiting_quota ] && [ "$(jq -r ".phase // empty" "$P_QA/.boss/state.json")" = apply ]' "$apid"
qa_state="$(cat "$P_QA/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota active: waiting status" "waiting_quota" "$(printf '%s' "$qa_state" | jq -r '.status // empty')"
check_eq "quota active: waiting creates no operator request" "null" "$(printf '%s' "$qa_state" | jq -r '.pending_request // "null"')"
check_eq "quota active: waiting request journal absent" "0" "$(grep -c 'operator request ' "$P_QA/.boss/journal.md" || true)"
check_eq "quota active: phase stays apply" "apply" "$(printf '%s' "$qa_state" | jq -r '.phase // empty')"
check_eq "quota active: active change kept" "quota-active" "$(printf '%s' "$qa_state" | jq -r '.active_change // empty')"
check_eq "quota active: branch kept" "boss/quota-active" "$(git -C "$P_QA" branch --show-current)"
check_eq "quota active: wait context" "post_turn" "$(printf '%s' "$qa_state" | jq -r '.quota_wait.context // empty')"
check_eq "quota active: wait phase" "apply" "$(printf '%s' "$qa_state" | jq -r '.quota_wait.phase // empty')"
check_eq "quota active: wait change" "quota-active" "$(printf '%s' "$qa_state" | jq -r '.quota_wait.change // empty')"
check_eq "quota active: wait window" "five_hour/95/90" "$(printf '%s' "$qa_state" | jq -r '.quota_wait.blocking_windows[0] | "\(.window)/\(.used_percent)/\(.threshold_percent)"')"
check_eq "quota active: no test before resume" "null" "$(printf '%s' "$qa_state" | jq -r '.last_test // "null"')"
check_contains "quota active: pause journal" "quota pause waiting_quota (post_turn)" "$(cat "$P_QA/.boss/journal.md")"
check_not_contains "quota active: no test gate journal" "test gate for quota-active" "$(cat "$P_QA/.boss/journal.md")"
qa_status="$(quota_boss "$QA_CODEX" "$QA_CLAUDE" "" status --project "$P_QA" --json)"
check_eq "quota status: waiting status" "waiting_quota" "$(printf '%s' "$qa_status" | jq -r '.status')"
check_eq "quota status: provider" "claude" "$(printf '%s' "$qa_status" | jq -r '.quota.provider')"
check_eq "quota status: window used" "95" "$(printf '%s' "$qa_status" | jq -r '.quota.windows.five_hour.used_percent')"
check_eq "quota status: thresholds" "90/97/1" "$(printf '%s' "$qa_status" | jq -r '"\(.quota.thresholds.five_hour_stop_percent)/\(.quota.thresholds.week_stop_percent)/\(.quota.thresholds.poll_s)"')"
check_eq "quota status: observed" "present" "$([ -n "$(printf '%s' "$qa_status" | jq -r '.quota.observed_at // empty')" ] && echo present || echo absent)"
check_eq "quota status: source" "$QA_CLAUDE" "$(printf '%s' "$qa_status" | jq -r '.quota.source')"
check_eq "quota status: blocked" "true" "$(printf '%s' "$qa_status" | jq -r '.quota.blocked')"
check_eq "quota status: unknown" "false" "$(printf '%s' "$qa_status" | jq -r '.quota.unknown')"
check_eq "quota status: waiting_quota" "true" "$(printf '%s' "$qa_status" | jq -r '.quota.waiting_quota')"
check_eq "quota status: resume_at present" "true" "$(printf '%s' "$qa_status" | jq -r '(.quota.resume_at // null) != null')"
check_eq "quota status: blocking window" "five_hour" "$(printf '%s' "$qa_status" | jq -r '.quota.blocking_windows[0].window')"
check_eq "quota status: top-level waiting" "true" "$(printf '%s' "$qa_status" | jq -r '.waiting_quota')"
check_eq "quota status: top-level resume" "true" "$(printf '%s' "$qa_status" | jq -r '(.resume_at // null) != null')"
# Simulate the reset arriving and let the active phase resume automatically.
write_claude_quota_file "$QA_CLAUDE" 10 20 "$((QNOW_A - 1))" "$((QNOW_A + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
wait_bounded "$apid" 20; arc=$?
check_eq "quota active: run exits zero" "0" "$arc"
aout="$(cat "$STUB/active.out")"
check_eq "quota active: resumed and finished" "finished" "$(printf '%s' "$aout" | jq -r '.outcome')"
check_eq "quota active: one archived" "1" "$(printf '%s' "$aout" | jq -r '.archived | length')"
check_eq "quota active: same change archived" "quota-active" "$(printf '%s' "$aout" | jq -r '.archived[0].change')"
check_eq "quota active: branch cleaned" "master" "$(git -C "$P_QA" branch --show-current)"
check_eq "quota active: no duplicate queue entry" "1" "$(grep -c 'quota-active' "$P_QA/openspec/queue.md" || true)"
check_contains "quota active: resume journal" "resumed change quota-active phase apply" "$(cat "$P_QA/.boss/journal.md")"
check_contains "quota active: resume note sent" "previous worker turn ended because provider quota was exhausted" "$(cat "$QA_PROMPTS")"
check_contains "quota active: resume note says continue" "Continue the existing change and phase" "$(cat "$QA_PROMPTS")"
check_eq "quota active: apply re-prompted after reset" "2" "$(grep -c '^apply$' "$HERDR_STUB_LOG" || true)"

# 15f. Post-turn quota exhaustion with operator stop during wait: state stays
# inspectable, no test/fix/commit runs, and stopped output remains truthful.
new_stub_state quota-stop
P_QS="$TMP/proj-quota-stop"
make_project "$P_QS" $'[quota]\npoll_s = 1' $'[roles]\nplan = "opencode"\napply = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QS/boss.toml"
printf -- '- [ ] quota-stop — pending\n' >"$P_QS/openspec/queue.md"
seed_quota_active_state "$P_QS" "quota-stop" apply
QS_CODEX="$QSTUB/no-codex-stop"
QS_CLAUDE="$QSTUB/stop-claude.json"
QNOW_S="$(date +%s)"
write_claude_quota_file "$QS_CLAUDE" 10 10 "$((QNOW_S + 3600))" "$((QNOW_S + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
QS_MARKER="$STUB/stop-exhausted-once"
export HERDR_CLAUDE_EXHAUST_FILE="$QS_CLAUDE" HERDR_CLAUDE_EXHAUST_MARKER="$QS_MARKER" HERDR_CLAUDE_EXHAUST_RESET_S=3600
quota_boss_bg "$QS_CODEX" "$QS_CLAUDE" "" run --project "$P_QS" --once --json >"$STUB/stop.out" 2>"$STUB/stop.err" &
spid=$!
unset HERDR_CLAUDE_EXHAUST_FILE HERDR_CLAUDE_EXHAUST_MARKER HERDR_CLAUDE_EXHAUST_RESET_S
wait_for_bg "quota stop: waiting state" '[ -f "$P_QS/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_QS/.boss/state.json")" = waiting_quota ]' "$spid"
qs_state="$(cat "$P_QS/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota stop: waiting before stop" "waiting_quota" "$(printf '%s' "$qs_state" | jq -r '.status // empty')"
qs_resume="$(printf '%s' "$qs_state" | jq -r '.quota_wait.resume_at // empty')"
check_eq "quota stop: resume_at present" "present" "$([ -n "$qs_resume" ] && echo present || echo absent)"
qstop_out="$(quota_boss "$QS_CODEX" "$QS_CLAUDE" "" stop --project "$P_QS" --json)"
check_contains "quota stop: request accepted" "stop_requested" "$qstop_out"
wait_bounded "$spid" 15; src=$?
check_eq "quota stop: run exits zero" "0" "$src"
sout="$(cat "$STUB/stop.out")"
check_eq "quota stop: outcome stopped" "stopped" "$(printf '%s' "$sout" | jq -r '.outcome')"
check_eq "quota stop: status paused" "paused" "$(printf '%s' "$sout" | jq -r '.status')"
check_eq "quota stop: paused flag" "true" "$(printf '%s' "$sout" | jq -r '.paused')"
check_eq "quota stop: active kept" "quota-stop" "$(printf '%s' "$sout" | jq -r '.active_change')"
check_eq "quota stop: phase kept" "apply" "$(printf '%s' "$sout" | jq -r '.phase')"
check_eq "quota stop: branch kept" "boss/quota-stop" "$(printf '%s' "$sout" | jq -r '.branch')"
check_eq "quota stop: not archived" "0" "$(printf '%s' "$sout" | jq -r '.archived | length')"
check_eq "quota stop: last result stopped" "stopped" "$(printf '%s' "$sout" | jq -r '.last_result.status')"
check_eq "quota stop: last reason" "operator_stop" "$(printf '%s' "$sout" | jq -r '.last_result.reason')"
check_eq "quota stop: last waiting flag" "true" "$(printf '%s' "$sout" | jq -r '.last_result.waiting_quota')"
check_eq "quota stop: run quota waiting true" "true" "$(printf '%s' "$sout" | jq -r '.quota.waiting_quota')"
check_eq "quota stop: run quota resume_at" "$qs_resume" "$(printf '%s' "$sout" | jq -r '.quota.resume_at')"
check_eq "quota stop: run top waiting true" "true" "$(printf '%s' "$sout" | jq -r '.waiting_quota')"
check_eq "quota stop: run top resume_at" "$qs_resume" "$(printf '%s' "$sout" | jq -r '.resume_at')"
check_eq "quota stop: run wait context" "post_turn" "$(printf '%s' "$sout" | jq -r '.quota.quota_wait.context')"
check_eq "quota stop: no test in state" "null" "$(jq -r '.last_test // "null"' "$P_QS/.boss/state.json")"
check_eq "quota stop: no archive" "0" "$(ls -d "$P_QS"/openspec/changes/archive/*-quota-stop 2>/dev/null | wc -l | tr -d ' ')"
check_contains "quota stop: stop journal" "stop honoured while waiting for quota" "$(cat "$P_QS/.boss/journal.md")"
qs_after="$(quota_boss "$QS_CODEX" "$QS_CLAUDE" "" status --project "$P_QS" --json)"
check_eq "quota stop: status paused" "paused" "$(printf '%s' "$qs_after" | jq -r '.status')"
check_eq "quota stop: status paused flag" "true" "$(printf '%s' "$qs_after" | jq -r '.paused')"
check_eq "quota stop: status active kept" "quota-stop" "$(printf '%s' "$qs_after" | jq -r '.active_change')"
check_eq "quota stop: status phase kept" "apply" "$(printf '%s' "$qs_after" | jq -r '.phase')"
check_eq "quota stop: status waiting true" "true" "$(printf '%s' "$qs_after" | jq -r '.quota.waiting_quota')"
check_eq "quota stop: status wait preserved" "true" "$(printf '%s' "$qs_after" | jq -r '(.quota.quota_wait // null) != null')"
check_eq "quota stop: status resume_at" "$qs_resume" "$(printf '%s' "$qs_after" | jq -r '.quota.resume_at')"
check_eq "quota stop: lock released" "false" "$(printf '%s' "$qs_after" | jq -r '.lock.held')"
qs_text="$(quota_boss "$QS_CODEX" "$QS_CLAUDE" "" status --project "$P_QS")"
check_contains "quota stop: text paused" "status: paused (paused)" "$qs_text"
check_contains "quota stop: text wait line" "quota wait: claude five_hour 95%" "$qs_text"
# Restart while the source is still blocked after the stop: the wait state
# contract (status waiting_quota, paused true, active_wait true) must be kept.
quota_boss_bg "$QS_CODEX" "$QS_CLAUDE" "" run --project "$P_QS" --once --json >"$STUB/stop-restart.out" 2>"$STUB/stop-restart.err" &
srpid=$!
wait_for_bg "quota stop restart: waiting state" '[ -f "$P_QS/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_QS/.boss/state.json")" = waiting_quota ] && [ "$(jq -r ".paused // false" "$P_QS/.boss/state.json")" = true ]' "$srpid"
qs_restart="$(quota_boss "$QS_CODEX" "$QS_CLAUDE" "" status --project "$P_QS" --json)"
check_eq "quota stop restart: status waiting_quota" "waiting_quota" "$(printf '%s' "$qs_restart" | jq -r '.status')"
check_eq "quota stop restart: paused true" "true" "$(printf '%s' "$qs_restart" | jq -r '.paused')"
check_eq "quota stop restart: quota wait active" "true" "$(printf '%s' "$qs_restart" | jq -r '.quota.waiting_quota and .quota.active_wait')"
check_eq "quota stop restart: lock held" "true" "$(printf '%s' "$qs_restart" | jq -r '.lock.held')"
# Editing boss.toml while the process waits must refresh the config cache and
# allow the changed threshold to resume the same active phase.
sed -i 's|^poll_s = 1$|poll_s = 1\nfive_hour_stop_percent = 99|' "$P_QS/boss.toml"
wait_bounded "$srpid" 25; srrc=$?
check_eq "quota stop restart: config refresh resumes" "0" "$srrc"
srout="$(cat "$STUB/stop-restart.out")"
check_eq "quota stop restart: finished" "finished" "$(printf '%s' "$srout" | jq -r '.outcome')"
check_eq "quota stop restart: same change archived" "quota-stop" "$(printf '%s' "$srout" | jq -r '.archived[0].change // empty')"

# 15g. Manual dispatch start is gated without creating a branch, tab or worker.
new_stub_state quota-manual
P_QM="$TMP/proj-quota-manual"
make_project "$P_QM" "" $'[roles]\napply = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QM/boss.toml"
seed_change "$P_QM" "q-manual"
git -C "$P_QM" add openspec/changes/q-manual
git -C "$P_QM" commit -qm "seed q-manual"
printf -- '- [ ] q-manual — pending\n' >"$P_QM/openspec/queue.md"
QM_CLAUDE="$QSTUB/manual-claude.json"
QNOW_M="$(date +%s)"
write_claude_quota_file "$QM_CLAUDE" 96 10 "$((QNOW_M + 3600))" "$((QNOW_M + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
qman_out="$(quota_boss "$QSTUB/no-codex-manual" "$QM_CLAUDE" "" dispatch q-manual --project "$P_QM" --runner claude)"
check_eq "quota manual: dispatch status" "waiting_quota" "$(printf '%s' "$qman_out" | jq -r '.status')"
check_eq "quota manual: dispatch waiting" "true" "$(printf '%s' "$qman_out" | jq -r '.waiting_quota')"
check_eq "quota manual: dispatch provider" "claude" "$(printf '%s' "$qman_out" | jq -r '.provider')"
check_eq "quota manual: dispatch window" "five_hour" "$(printf '%s' "$qman_out" | jq -r '.blocking_windows[0].window')"
check_eq "quota manual: dispatch resume_at" "present" "$([ -n "$(printf '%s' "$qman_out" | jq -r '.resume_at // empty')" ] && echo present || echo absent)"
check_eq "quota manual: no branch" "0" "$(git -C "$P_QM" branch --format='%(refname:short)' | grep -c '^boss/' || true)"
check_eq "quota manual: no tab" "0" "$(grep -c '^tab create ' "$HERDR_STUB_LOG" || true)"
check_eq "quota manual: no worker" "0" "$([ -s "$HERDR_AGENT_START_LOG" ] && echo 1 || echo 0)"
check_eq "quota manual: state waiting" "waiting_quota" "$(jq -r '.status' "$P_QM/.boss/state.json")"
check_eq "quota manual: state active null" "null" "$(jq -r '.active_change // "null"' "$P_QM/.boss/state.json")"
check_eq "quota manual: state resume_at" "present" "$([ -n "$(jq -r '.quota_wait.resume_at // empty' "$P_QM/.boss/state.json")" ] && echo present || echo absent)"
check_eq "quota manual: queue pending" "pending" "$(run_boss queue --project "$P_QM" --json | jq -r '.queue[] | select(.change=="q-manual") | .status')"
write_claude_quota_file "$QM_CLAUDE" 10 10 "$((QNOW_M + 7200))" "$((QNOW_M + 9000))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
qman_retry="$(quota_boss "$QSTUB/no-codex-manual" "$QM_CLAUDE" "" dispatch q-manual --project "$P_QM" --runner claude)"
check_eq "quota manual: retry succeeds" "started" "$(printf '%s' "$qman_retry" | jq -r '.status')"
check_eq "quota manual: retry clears waiting" "null" "$(jq -r '.quota_wait // "null"' "$P_QM/.boss/state.json")"
check_eq "quota manual: retry paused false" "false" "$(jq -r '.paused' "$P_QM/.boss/state.json")"
check_eq "quota manual: retry status running" "running" "$(jq -r '.status' "$P_QM/.boss/state.json")"
qman_status="$(quota_boss "$QSTUB/no-codex-manual" "$QM_CLAUDE" "" status --project "$P_QM" --json)"
check_eq "quota manual: retry status quota waiting false" "false" "$(printf '%s' "$qman_status" | jq -r '.quota.waiting_quota')"
check_eq "quota manual: retry status quota blocked false" "false" "$(printf '%s' "$qman_status" | jq -r '.quota.blocked')"
check_not_contains "quota manual: retry text no wait line" "quota wait:" "$(quota_boss "$QSTUB/no-codex-manual" "$QM_CLAUDE" "" status --project "$P_QM")"

# Manual plan and review starts clear a previous manual waiting state too.
new_stub_state quota-manual-plan
P_QMP="$TMP/proj-quota-manual-plan"
make_project "$P_QMP" "" $'[roles]\nplan = "claude"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QMP/boss.toml"
QMP_CLAUDE="$QSTUB/manual-plan-claude.json"
QNOW_MP="$(date +%s)"
write_claude_quota_file "$QMP_CLAUDE" 96 10 "$((QNOW_MP + 3600))" "$((QNOW_MP + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
qmp_block="$(quota_boss "$QSTUB/no-codex-mp" "$QMP_CLAUDE" "" plan start scope-m --project "$P_QMP")"
check_eq "quota manual plan: blocked" "waiting_quota" "$(printf '%s' "$qmp_block" | jq -r '.status')"
check_eq "quota manual plan: no tab while blocked" "0" "$(grep -c '^tab create ' "$HERDR_STUB_LOG" || true)"
write_claude_quota_file "$QMP_CLAUDE" 10 10 "$((QNOW_MP + 7200))" "$((QNOW_MP + 9000))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
qmp_retry="$(quota_boss "$QSTUB/no-codex-mp" "$QMP_CLAUDE" "" plan start scope-m --project "$P_QMP")"
check_eq "quota manual plan: retry succeeds" "started" "$(printf '%s' "$qmp_retry" | jq -r '.status')"
check_eq "quota manual plan: retry clears waiting" "null" "$(jq -r '.quota_wait // "null"' "$P_QMP/.boss/state.json")"
check_eq "quota manual plan: retry paused false" "false" "$(jq -r '.paused' "$P_QMP/.boss/state.json")"
check_eq "quota manual plan: retry status not waiting" "false" "$(jq -r '.status == "waiting_quota"' "$P_QMP/.boss/state.json")"
check_eq "quota manual plan: retry status quota waiting false" "false" "$(quota_boss "$QSTUB/no-codex-mp" "$QMP_CLAUDE" "" status --project "$P_QMP" --json | jq -r '.quota.waiting_quota')"
check_eq "quota manual plan: tab started" "1" "$(grep -c '^tab create ' "$HERDR_STUB_LOG" || true)"

new_stub_state quota-manual-review
P_QMR="$TMP/proj-quota-manual-review"
make_project "$P_QMR" "" $'[roles]\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QMR/boss.toml"
QMR_CLAUDE="$QSTUB/manual-review-claude.json"
QNOW_MR="$(date +%s)"
write_claude_quota_file "$QMR_CLAUDE" 96 10 "$((QNOW_MR + 3600))" "$((QNOW_MR + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
qmr_block="$(quota_boss "$QSTUB/no-codex-mr" "$QMR_CLAUDE" "" review start q-review --project "$P_QMR" --runner claude)"
check_eq "quota manual review: blocked" "waiting_quota" "$(printf '%s' "$qmr_block" | jq -r '.status')"
check_eq "quota manual review: no tab while blocked" "0" "$(grep -c '^tab create ' "$HERDR_STUB_LOG" || true)"
write_claude_quota_file "$QMR_CLAUDE" 10 10 "$((QNOW_MR + 7200))" "$((QNOW_MR + 9000))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
qmr_retry="$(quota_boss "$QSTUB/no-codex-mr" "$QMR_CLAUDE" "" review start q-review --project "$P_QMR" --runner claude)"
check_eq "quota manual review: retry succeeds" "started" "$(printf '%s' "$qmr_retry" | jq -r '.status')"
check_eq "quota manual review: retry clears waiting" "null" "$(jq -r '.quota_wait // "null"' "$P_QMR/.boss/state.json")"
check_eq "quota manual review: retry paused false" "false" "$(jq -r '.paused' "$P_QMR/.boss/state.json")"
check_eq "quota manual review: retry status not waiting" "false" "$(jq -r '.status == "waiting_quota"' "$P_QMR/.boss/state.json")"
check_eq "quota manual review: retry status quota waiting false" "false" "$(quota_boss "$QSTUB/no-codex-mr" "$QMR_CLAUDE" "" status --project "$P_QMR" --json | jq -r '.quota.waiting_quota')"

# 15h. Crash/kill during a quota wait keeps the run lock while waiting and the
# next boss run resumes the same queued position without duplicating work.
new_stub_state quota-restart
P_QK="$TMP/proj-quota-restart"
make_project "$P_QK" $'[quota]\npoll_s = 1' $'[roles]\nplan = "claude"\napply = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QK/boss.toml"
printf -- '- [ ] quota-first — pending\n- [ ] quota-second — pending\n' >"$P_QK/openspec/queue.md"
seed_quota_active_state "$P_QK" "quota-first" apply
QK_CLAUDE="$QSTUB/restart-claude.json"
QNOW_K="$(date +%s)"
QRESET_K=$((QNOW_K + 3600))
write_claude_quota_file "$QK_CLAUDE" 95 10 "$QRESET_K" "$((QNOW_K + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
quota_boss_bg "$QSTUB/no-codex-restart" "$QK_CLAUDE" "" run --project "$P_QK" --once --json >"$STUB/restart1.out" 2>"$STUB/restart1.err" &
kpid=$!
wait_for_bg "quota restart: waiting state" '[ -f "$P_QK/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_QK/.boss/state.json")" = waiting_quota ]' "$kpid"
qk_state="$(cat "$P_QK/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota restart: waiting status" "waiting_quota" "$(printf '%s' "$qk_state" | jq -r '.status // empty')"
check_eq "quota restart: wait change" "quota-first" "$(printf '%s' "$qk_state" | jq -r '.quota_wait.change // empty')"
check_eq "quota restart: wait phase" "apply" "$(printf '%s' "$qk_state" | jq -r '.quota_wait.phase // empty')"
check_eq "quota restart: wait resume_at" "$QRESET_K" "$(printf '%s' "$qk_state" | jq -r '.quota_wait.resume_at')"
qk_lock="$(quota_boss "$QSTUB/no-codex-restart" "$QK_CLAUDE" "" status --project "$P_QK" --json | jq -r '.lock.held')"
check_eq "quota restart: run lock held while waiting" "true" "$qk_lock"
kill -9 "$kpid" 2>/dev/null || true
wait_bounded "$kpid" 5 >/dev/null 2>&1 || true
sleep 0.2
qk_after_kill="$(cat "$P_QK/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota restart: wait persisted after kill" "waiting_quota" "$(printf '%s' "$qk_after_kill" | jq -r '.status // empty')"
check_eq "quota restart: wait record preserved" "quota-first" "$(printf '%s' "$qk_after_kill" | jq -r '.quota_wait.change // empty')"
check_eq "quota restart: resume_at preserved" "$QRESET_K" "$(printf '%s' "$qk_after_kill" | jq -r '.quota_wait.resume_at')"
check_eq "quota restart: active change preserved" "quota-first" "$(printf '%s' "$qk_after_kill" | jq -r '.active_change // empty')"
check_eq "quota restart: branch preserved" "boss/quota-first" "$(git -C "$P_QK" branch --show-current)"
# Restarting while the source is still blocked keeps status waiting_quota and
# paused=true (no silent paused/running mismatch while the process waits).
quota_boss_bg "$QSTUB/no-codex-restart" "$QK_CLAUDE" "" run --project "$P_QK" --once --json >"$STUB/restart-blocked.out" 2>"$STUB/restart-blocked.err" &
bkpid=$!
wait_for_bg "quota restart: still blocked waiting state" '[ -f "$P_QK/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_QK/.boss/state.json")" = waiting_quota ] && [ "$(jq -r ".paused // false" "$P_QK/.boss/state.json")" = true ]' "$bkpid"
qk_blocked="$(quota_boss "$QSTUB/no-codex-restart" "$QK_CLAUDE" "" status --project "$P_QK" --json)"
check_eq "quota restart blocked: status waiting_quota" "waiting_quota" "$(printf '%s' "$qk_blocked" | jq -r '.status')"
check_eq "quota restart blocked: paused true" "true" "$(printf '%s' "$qk_blocked" | jq -r '.paused')"
check_eq "quota restart blocked: quota wait active" "true" "$(printf '%s' "$qk_blocked" | jq -r '.quota.waiting_quota and .quota.active_wait')"
check_eq "quota restart blocked: wait preserved" "quota-first" "$(printf '%s' "$qk_blocked" | jq -r '.quota.quota_wait.change // empty')"
kill -9 "$bkpid" 2>/dev/null || true
wait_bounded "$bkpid" 5 >/dev/null 2>&1 || true
sleep 0.2
write_claude_quota_file "$QK_CLAUDE" 10 10 "$((QNOW_K + 7200))" "$((QNOW_K + 9000))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
quota_boss_bg "$QSTUB/no-codex-restart" "$QK_CLAUDE" "" run --project "$P_QK" --once --json >"$STUB/restart2.out" 2>"$STUB/restart2.err" &
r2pid=$!
wait_bounded "$r2pid" 30; krc=$?
check_eq "quota restart: restart exits zero" "0" "$krc"
kout="$(cat "$STUB/restart2.out")"
check_eq "quota restart: restarted run finished" "finished" "$(printf '%s' "$kout" | jq -r '.outcome')"
check_eq "quota restart: one archived" "1" "$(printf '%s' "$kout" | jq -r '.archived | length')"
check_eq "quota restart: same queue position" "quota-first" "$(printf '%s' "$kout" | jq -r '.archived[0].change')"
check_eq "quota restart: first done" "- [x] quota-first — done" "$(grep 'quota-first' "$P_QK/openspec/queue.md")"
check_contains "quota restart: second untouched" "- [ ] quota-second — pending" "$(cat "$P_QK/openspec/queue.md")"
check_eq "quota restart: no duplicate queue entry" "1" "$(grep -c 'quota-first' "$P_QK/openspec/queue.md" || true)"
check_eq "quota restart: branch cleaned" "master" "$(git -C "$P_QK" branch --show-current)"
check_contains "quota restart: resume journal" "resumed change quota-first phase apply (context pre_start;" "$(cat "$P_QK/.boss/journal.md")"

# 15i. Seeded status/run output fixture and unknown visibility.
new_stub_state quota-seeded
P_QSEED="$TMP/proj-quota-seeded"
make_project "$P_QSEED" $'[quota]\npoll_s = 15' $'[roles]\napply = "claude"\nboss = "opencode"'
mkdir -p "$P_QSEED/.boss"
QSEED_SRC="$TMP/boss-quota-seed-unused.json"
jq -n --arg src "$QSEED_SRC" --arg at "$QOBS" --argjson r "$((QNOW + 7200))" --argjson r5 "$((QNOW + 3600))" '
  {
    status: "waiting_quota", paused: true, pause_reason: "quota_exhausted",
    active_change: "q-seeded", phase: "review", branch: "boss/q-seeded",
    quota: {
      provider: "claude", kind: "claude", kinds: ["claude"], status: "blocked",
      eligibility: "blocked", blocked: true, unknown: false, enabled: true,
      windows: {
        five_hour: {used_percent: 41, resets_at: $r5},
        week: {used_percent: 98, resets_at: $r}
      },
      thresholds: {enabled: true, poll_s: 15, five_hour_stop_percent: 90, week_stop_percent: 97},
      source: $src, observed_at: $at, observed_epoch: 2000000000, stale: false,
      blocking_windows: [{provider: "claude", window: "week", used_percent: 98,
        threshold_percent: 97, resets_at: $r, source: $src, observed_at: $at, reached: false}],
      resume_at: $r, resume_at_iso: "2033-05-18T05:33:20Z", warnings: [],
      providers: {claude: {provider: "claude", status: "blocked", source: $src,
        observed_at: $at, observed_epoch: 2000000000, stale: false,
        windows: {five_hour: {used_percent: 41, resets_at: $r5}, week: {used_percent: 98, resets_at: $r}},
        blocking_windows: [{provider: "claude", window: "week", used_percent: 98,
          threshold_percent: 97, resets_at: $r, source: $src, observed_at: $at, reached: false}],
        resume_at: $r, thresholds: {five_hour_stop_percent: 90, week_stop_percent: 97},
        unknown_windows: [], warnings: []}}
    },
    quota_wait: {
      provider: "claude", providers: ["claude"], kinds: ["claude"],
      blocking_windows: [{provider: "claude", window: "week", used_percent: 98,
        threshold_percent: 97, resets_at: $r, source: $src, observed_at: $at, reached: false}],
      windows: {five_hour: {used_percent: 41, resets_at: $r5}, week: {used_percent: 98, resets_at: $r}},
      thresholds: {enabled: true, poll_s: 15, five_hour_stop_percent: 90, week_stop_percent: 97},
      source: $src, observed_at: $at, observed_epoch: 2000000000,
      resume_at: $r, resume_at_iso: "2033-05-18T05:33:20Z",
      started_at: $at, updated_at: $at, context: "pre_start",
      change: "q-seeded", active_change: "q-seeded", phase: "review", next_change: null
    },
    last_result: {status: "waiting_quota", provider: "claude", resume_at: $r, change: "q-seeded", phase: "review"}
  }' >"$P_QSEED/.boss/state.json"
qseed_out="$(quota_boss "$QSTUB/no-codex-seed" "$QSTUB/no-claude-seed" "" status --project "$P_QSEED" --json)"
check_eq "quota seeded status: status" "waiting_quota" "$(printf '%s' "$qseed_out" | jq -r '.status')"
check_eq "quota seeded status: provider" "claude" "$(printf '%s' "$qseed_out" | jq -r '.quota.provider')"
check_eq "quota seeded status: windows" "41/98" "$(printf '%s' "$qseed_out" | jq -r '"\(.quota.windows.five_hour.used_percent)/\(.quota.windows.week.used_percent)"')"
check_eq "quota seeded status: thresholds" "90/97/15" "$(printf '%s' "$qseed_out" | jq -r '"\(.quota.thresholds.five_hour_stop_percent)/\(.quota.thresholds.week_stop_percent)/\(.quota.thresholds.poll_s)"')"
check_eq "quota seeded status: observed" "$QOBS" "$(printf '%s' "$qseed_out" | jq -r '.quota.observed_at')"
check_eq "quota seeded status: source" "$QSEED_SRC" "$(printf '%s' "$qseed_out" | jq -r '.quota.source')"
check_eq "quota seeded status: blocked" "true" "$(printf '%s' "$qseed_out" | jq -r '.quota.blocked')"
check_eq "quota seeded status: unknown" "false" "$(printf '%s' "$qseed_out" | jq -r '.quota.unknown')"
check_eq "quota seeded status: waiting" "true" "$(printf '%s' "$qseed_out" | jq -r '.quota.waiting_quota')"
check_eq "quota seeded status: resume_at" "$((QNOW + 7200))" "$(printf '%s' "$qseed_out" | jq -r '.quota.resume_at')"
check_eq "quota seeded status: top waiting" "true" "$(printf '%s' "$qseed_out" | jq -r '.waiting_quota')"
qseed_text="$(quota_boss "$QSTUB/no-codex-seed" "$QSTUB/no-claude-seed" "" status --project "$P_QSEED")"
check_contains "quota seeded text: provider" "quota claude: blocked (5h 41%, week 98%)" "$qseed_text"
check_contains "quota seeded text: wait" "quota wait: claude week 98% (threshold 97%) until 2033-05-18T05:33:20Z" "$qseed_text"
check_eq "quota seeded status: seed source not created" "absent" "$([ -e "$QSEED_SRC" ] && echo present || echo absent)"
P_QUNK="$TMP/proj-quota-unknown-status"
make_project "$P_QUNK" "" $'[roles]\napply = "claude"\nboss = "opencode"'
qunknown_out="$(quota_boss "$QSTUB/no-codex-missing" "$QSTUB/no-claude-missing" "" status --project "$P_QUNK" --json)"
check_eq "quota unknown status: eligibility" "unknown" "$(printf '%s' "$qunknown_out" | jq -r '.quota.eligibility')"
check_eq "quota unknown status: unknown flag" "true" "$(printf '%s' "$qunknown_out" | jq -r '.quota.unknown')"
check_contains "quota unknown status: warning" "unknown" "$(printf '%s' "$qunknown_out" | jq -r '.quota.warnings | join(" ")')"
qunknown_text="$(quota_boss "$QSTUB/no-codex-missing" "$QSTUB/no-claude-missing" "" status --project "$P_QUNK")"
check_contains "quota unknown text: provider" "quota claude: unknown" "$qunknown_text"
check_contains "quota unknown text: warning" "quota warning:" "$qunknown_text"

# 15j. Doctor read-only quota checks for configured Claude/Codex runners,
# freshness/missing warnings, legacy usage-guard status and untouched files.
new_stub_state quota-doctor
P_QDOC="$TMP/proj-quota-doctor"
make_project "$P_QDOC" "" $'[roles]\nplan = "claude"\napply = "codex"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QDOC/boss.toml"
QDOC_CODEX="$QSTUB/doctor-codex"
QDOC_CLAUDE="$QSTUB/doctor-claude.json"
QNOW_D="$(date +%s)"
QOBS_D="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
write_codex_quota_file "$QDOC_CODEX/2026/12/18/rollout.jsonl" 41 30 "$((QNOW_D + 3600))" "$((QNOW_D + 7200))" "$QOBS_D"
write_claude_quota_file "$QDOC_CLAUDE" 45 30 "$((QNOW_D + 3600))" "$((QNOW_D + 7200))" "$QOBS_D"
mkdir -p "$HOMEDIR/.claude/hooks"
printf '#!/bin/sh\n# legacy usage guard fixture\n' >"$HOMEDIR/.claude/hooks/usage-guard.sh"
QDOC_HOOK_BEFORE="$(sha256sum "$HOMEDIR/.claude/hooks/usage-guard.sh")"
QDOC_PROV_BEFORE="$(quota_tree_state "$QSTUB/doctor-codex"; sha256sum "$QDOC_CLAUDE")"
qdoc_out="$(quota_boss "$QDOC_CODEX" "$QDOC_CLAUDE" "" doctor --project "$P_QDOC" --json)"
check_eq "quota doctor: claude fresh ok" "ok" "$(printf '%s' "$qdoc_out" | jq -r '.checks[] | select(.id=="quota_claude") | .status')"
check_eq "quota doctor: codex fresh ok" "ok" "$(printf '%s' "$qdoc_out" | jq -r '.checks[] | select(.id=="quota_codex") | .status')"
check_contains "quota doctor: claude hint source" "$QDOC_CLAUDE" "$(printf '%s' "$qdoc_out" | jq -r '.checks[] | select(.id=="quota_claude") | .hint')"
check_contains "quota doctor: claude hint usage" "5h 45%" "$(printf '%s' "$qdoc_out" | jq -r '.checks[] | select(.id=="quota_claude") | .hint')"
check_contains "quota doctor: codex hint usage" "week 30%" "$(printf '%s' "$qdoc_out" | jq -r '.checks[] | select(.id=="quota_codex") | .hint')"
check_eq "quota doctor: legacy hook ok" "ok" "$(printf '%s' "$qdoc_out" | jq -r '.checks[] | select(.id=="usage_guard") | .status')"
check_contains "quota doctor: legacy hook hint" "usage-guard.sh" "$(printf '%s' "$qdoc_out" | jq -r '.checks[] | select(.id=="usage_guard") | .hint')"
check_contains "quota doctor: legacy hint informational" "informational" "$(printf '%s' "$qdoc_out" | jq -r '.checks[] | select(.id=="usage_guard") | .hint')"
check_eq "quota doctor: provider files untouched" "$QDOC_PROV_BEFORE" "$(quota_tree_state "$QSTUB/doctor-codex"; sha256sum "$QDOC_CLAUDE")"
check_eq "quota doctor: legacy hook untouched" "$QDOC_HOOK_BEFORE" "$(sha256sum "$HOMEDIR/.claude/hooks/usage-guard.sh")"
QDOC_MISS="$QSTUB/doctor-missing"
qdoc_miss="$(quota_boss "$QDOC_MISS/codex" "$QDOC_MISS/claude.json" "" doctor --project "$P_QDOC" --json)"
check_eq "quota doctor: missing claude warns" "warn" "$(printf '%s' "$qdoc_miss" | jq -r '.checks[] | select(.id=="quota_claude") | .status')"
check_eq "quota doctor: missing codex warns" "warn" "$(printf '%s' "$qdoc_miss" | jq -r '.checks[] | select(.id=="quota_codex") | .status')"
check_contains "quota doctor: missing claude hint" "missing" "$(printf '%s' "$qdoc_miss" | jq -r '.checks[] | select(.id=="quota_claude") | .hint')"
check_contains "quota doctor: missing codex hint" "missing" "$(printf '%s' "$qdoc_miss" | jq -r '.checks[] | select(.id=="quota_codex") | .hint')"
check_eq "quota doctor: overall warn" "warn" "$(printf '%s' "$qdoc_miss" | jq -r '.status')"
check_eq "quota doctor: missing paths not created" "absent" "$([ -e "$QDOC_MISS/codex" ] || [ -e "$QDOC_MISS/claude.json" ] && echo present || echo absent)"
QDOC_STALE="$QSTUB/doctor-stale"
write_codex_quota_file "$QDOC_STALE/codex/2026/rollout.jsonl" 41 30 "$((QNOW_D + 3600))" "$((QNOW_D + 7200))" "2020-01-01T00:00:00Z"
write_claude_quota_file "$QDOC_STALE/claude.json" 45 30 "$((QNOW_D + 3600))" "$((QNOW_D + 7200))" "2020-01-01T00:00:00Z"
qdoc_stale="$(quota_boss "$QDOC_STALE/codex" "$QDOC_STALE/claude.json" "" doctor --project "$P_QDOC" --json)"
check_eq "quota doctor: stale claude warns" "warn" "$(printf '%s' "$qdoc_stale" | jq -r '.checks[] | select(.id=="quota_claude") | .status')"
check_contains "quota doctor: stale claude hint" "stale" "$(printf '%s' "$qdoc_stale" | jq -r '.checks[] | select(.id=="quota_claude") | .hint')"
check_eq "quota doctor: stale codex warns" "warn" "$(printf '%s' "$qdoc_stale" | jq -r '.checks[] | select(.id=="quota_codex") | .status')"
check_contains "quota doctor: stale codex hint" "stale" "$(printf '%s' "$qdoc_stale" | jq -r '.checks[] | select(.id=="quota_codex") | .hint')"
QDOC_MAL="$QSTUB/doctor-malformed.json"
printf '{bad\n' >"$QDOC_MAL"
qdoc_mal="$(quota_boss "$QSTUB/no-codex-doc" "$QDOC_MAL" "" doctor --project "$P_QDOC" --json)"
check_eq "quota doctor: malformed claude warns" "warn" "$(printf '%s' "$qdoc_mal" | jq -r '.checks[] | select(.id=="quota_claude") | .status')"
check_contains "quota doctor: malformed claude hint" "malformed" "$(printf '%s' "$qdoc_mal" | jq -r '.checks[] | select(.id=="quota_claude") | .hint')"
QDOC_BLK="$QSTUB/doctor-blocked.json"
write_claude_quota_file "$QDOC_BLK" 10 98 "$((QNOW_D + 3600))" "$((QNOW_D + 7200))" "$QOBS_D"
qdoc_blk="$(quota_boss "$QSTUB/no-codex-doc" "$QDOC_BLK" "" doctor --project "$P_QDOC" --json)"
check_eq "quota doctor: blocked claude warns" "warn" "$(printf '%s' "$qdoc_blk" | jq -r '.checks[] | select(.id=="quota_claude") | .status')"
check_contains "quota doctor: blocked claude hint" "blocked" "$(printf '%s' "$qdoc_blk" | jq -r '.checks[] | select(.id=="quota_claude") | .hint')"
qdoc_partial="$(quota_boss "$QDOC_CODEX" "$QONE" "" doctor --project "$P_QDOC" --json)"
check_eq "quota doctor: partial window warns" "warn" "$(printf '%s' "$qdoc_partial" | jq -r '.checks[] | select(.id=="quota_claude") | .status')"
check_contains "quota doctor: partial window hint" "window(s) unknown" "$(printf '%s' "$qdoc_partial" | jq -r '.checks[] | select(.id=="quota_claude") | .hint')"
qdoc_text="$(quota_boss "$QDOC_CODEX" "$QDOC_CLAUDE" "" doctor --project "$P_QDOC")"
check_contains "quota doctor text: claude check" "quota_claude: ok" "$qdoc_text"
check_contains "quota doctor text: codex check" "quota_codex: ok" "$qdoc_text"
# A partial-window source is visible in the journal on a manual start too.
quota_boss "$QDOC_CODEX" "$QONE" "" plan start partial-window --project "$P_QDOC" >"$QSTUB/partial-plan.out" 2>"$QSTUB/partial-plan.err"
check_contains "quota journal: partial window warning" "claude quota window(s) unknown: week" "$(cat "$P_QDOC/.boss/journal.md")"
rm -f "$HOMEDIR/.claude/hooks/usage-guard.sh"

# 15k. Documentation and skill text cover quota schema, defaults, unknown data,
# waiting_quota, automatic resume and the legacy Claude hook migration note.
q_docs="$(cat "$ROOT/README.md")"
q_skill="$(cat "$ROOT/boss/SKILL.md")"
q_changelog="$(cat "$ROOT/CHANGELOG.md")"
check_contains "quota docs: README schema" "[quota]" "$q_docs"
check_contains "quota docs: README default five hour" "five_hour_stop_percent = 90" "$q_docs"
check_contains "quota docs: README default week" "week_stop_percent = 97" "$q_docs"
check_contains "quota docs: README poll" "poll_s = 60" "$q_docs"
check_contains "quota docs: README claude override" "[quota.claude]" "$q_docs"
check_contains "quota docs: README codex override" "[quota.codex]" "$q_docs"
check_contains "quota docs: README unknown behavior" "unknown" "$q_docs"
check_contains "quota docs: README waiting_quota" "waiting_quota" "$q_docs"
check_contains "quota docs: README usage-guard migration" "usage-guard.sh" "$q_docs"
check_contains "quota docs: README stale warning semantics" "stale observation with a future reset" "$q_docs"
check_contains "quota skill: [quota]" "[quota]" "$q_skill"
check_contains "quota skill: thresholds" "90" "$q_skill"
check_contains "quota skill: week threshold" "97" "$q_skill"
check_contains "quota skill: waiting_quota" "waiting_quota" "$q_skill"
check_contains "quota skill: automatic resume" "automatic" "$q_skill"
check_contains "quota skill: no manual resume" "no manual" "$q_skill"
check_contains "quota changelog: 2.1.0" "## 2.1.0" "$q_changelog"
check_contains "quota changelog: monitoring" "quota" "$q_changelog"
CACHE_TMP="$STUB/cache-tmp"
mkdir -p "$CACHE_TMP"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 TMPDIR="$CACHE_TMP" \
  BOSS_CODEX_SESSIONS_DIR="$QSTUB/no-codex-cache" BOSS_CLAUDE_RATE_LIMITS_FILE="$QSTUB/no-claude-cache" \
  bash "$ROOT/runtime/bin/boss" config-json --project "$P_QDOC" >/dev/null 2>&1
check_eq "quota config cache: private cache cleaned on exit" "0" "$(find "$CACHE_TMP" -type f 2>/dev/null | wc -l | tr -d ' ')"
QREAD="$TMP/proj-readme-quota"
mkdir -p "$QREAD/openspec"
python3 - "$ROOT/README.md" "$QREAD/boss.toml" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
match = re.search(r"```toml\n(.*?)```", text, re.S)
if not match:
    sys.exit("no toml block")
open(sys.argv[2], "w", encoding="utf-8").write(match.group(1))
PY
readme_cfg="$(quota_boss "$QSTUB/no-codex-readme" "$QSTUB/no-claude-readme" "" config-json --project "$QREAD" 2>"$QSTUB/readme.err")"
rrc=$?
check_eq "quota docs: README example config-json" "0" "$rrc"
check_eq "quota docs: README example quota defaults" "90/97/60" "$(printf '%s' "$readme_cfg" | jq -r '"\(.quota.five_hour_stop_percent)/\(.quota.week_stop_percent)/\(.quota.poll_s)"')"
if [ -n "$REAL_OPENSPEC" ] && [ -d "$ROOT/openspec/changes/boss-quota-monitoring" ]; then
  QARCH="$TMP/archive-quota-copy"
  rm -rf "$QARCH"
  mkdir -p "$QARCH"
  cp -r "$ROOT/openspec" "$QARCH/openspec"
  qarch_out="$(cd "$QARCH" && "$REAL_OPENSPEC" archive boss-quota-monitoring --yes --json 2>&1)"; qarc=$?
  check_eq "quota archive: dry-run succeeds" "0" "$qarc"
  check_contains "quota archive: output names change" "boss-quota-monitoring" "$qarch_out"
  check_eq "quota archive: archived directory" "1" "$(ls -d "$QARCH"/openspec/changes/archive/*-boss-quota-monitoring 2>/dev/null | wc -l | tr -d ' ')"
fi

# 15l. Gating matrix: blocked preflight/post-turn paths, fix mismatches,
# bounded waits and the generic prompt hook fixtures.
QHOOK="$TMP/quota-prompt-hook.sh"
cat >"$QHOOK" <<'EOF'
#!/usr/bin/env bash
text="${1:-}"
[ -n "${QUOTA_HOOK_NEEDLE:-}" ] || exit 0
case "$text" in *"$QUOTA_HOOK_NEEDLE"*) ;; *) exit 0 ;; esac
if [ -n "${QUOTA_HOOK_MARKER:-}" ] && [ -f "$QUOTA_HOOK_MARKER" ]; then exit 0; fi
now="$(date +%s)"
if [ -n "${QUOTA_HOOK_PROJECTS_DIR:-}" ]; then
  mkdir -p "$QUOTA_HOOK_PROJECTS_DIR"
  printf '%s\n' '{"type":"assistant","sessionId":"ses-stub","message":{"model":"other-claude"}}' >"$QUOTA_HOOK_PROJECTS_DIR/ses-stub.jsonl"
fi
if [ -n "${QUOTA_HOOK_FILE:-}" ]; then
  used="${QUOTA_HOOK_USED:-95}"
  reset_offset="${QUOTA_HOOK_RESET_OFFSET_S:-3600}"
  jq -nc --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson u "$used" \
    --argjson r "$((now + reset_offset))" --argjson rw "$((now + 7200))" \
    '{at: $at, rate_limits: {five_hour: {used_percentage: $u, resets_at: $r}, seven_day: {used_percentage: 10, resets_at: $rw}}}' >"$QUOTA_HOOK_FILE"
fi
if [ -n "${QUOTA_HOOK_MARKER:-}" ]; then : >"$QUOTA_HOOK_MARKER"; fi
exit 0
EOF
chmod +x "$QHOOK"
quota_hook_export() {
  local needle="$1" file="$2" marker="$3" projects_dir="${4:-}"
  export HERDR_PROMPT_HOOK="$QHOOK" QUOTA_HOOK_NEEDLE="$needle" QUOTA_HOOK_FILE="$file" QUOTA_HOOK_MARKER="$marker"
  if [ -n "$projects_dir" ]; then
    export QUOTA_HOOK_PROJECTS_DIR="$projects_dir" BOSS_CLAUDE_PROJECTS_DIR="$projects_dir"
  else
    unset QUOTA_HOOK_PROJECTS_DIR BOSS_CLAUDE_PROJECTS_DIR
  fi
}
quota_hook_unset() {
  unset HERDR_PROMPT_HOOK QUOTA_HOOK_NEEDLE QUOTA_HOOK_FILE QUOTA_HOOK_MARKER QUOTA_HOOK_PROJECTS_DIR BOSS_CLAUDE_PROJECTS_DIR
}
quota_kill_bg() {
  local pid="$1"
  kill -9 "$pid" 2>/dev/null || true
  wait_bounded "$pid" 5 >/dev/null 2>&1 || true
}

# Blocked preflight before explore.
new_stub_state quota-pre-explore
P_PE="$TMP/proj-quota-pre-explore"
make_project "$P_PE" $'[quota]\npoll_s = 1' $'[roles]\nplan = "claude"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_PE/boss.toml"
seed_quota_active_state "$P_PE" "q-pre-explore" explore
PE_CLAUDE="$STUB/pre-explore-claude.json"
QNOW_PE="$(date +%s)"
write_claude_quota_file "$PE_CLAUDE" 95 10 "$((QNOW_PE + 3600))" "$((QNOW_PE + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
quota_boss_bg "$STUB/no-codex-pe" "$PE_CLAUDE" "" run --project "$P_PE" --once --json >"$STUB/out" 2>"$STUB/err" &
pepid=$!
wait_for_bg "quota preflight explore: waiting" '[ -f "$P_PE/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_PE/.boss/state.json")" = waiting_quota ] && [ "$(jq -r ".phase // empty" "$P_PE/.boss/state.json")" = explore ]' "$pepid"
pe_state="$(cat "$P_PE/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota preflight explore: context" "pre_start" "$(printf '%s' "$pe_state" | jq -r '.quota_wait.context // empty')"
check_eq "quota preflight explore: wait phase" "explore" "$(printf '%s' "$pe_state" | jq -r '.quota_wait.phase // empty')"
check_eq "quota preflight explore: no explore prompt" "0" "$(grep -c '^explore$' "$HERDR_STUB_LOG" || true)"
check_eq "quota preflight explore: no tab" "0" "$(grep -c '^tab create ' "$HERDR_STUB_LOG" || true)"
quota_kill_bg "$pepid"

# Blocked preflight before the test-fix worker.
new_stub_state quota-pre-testfix
P_PTF="$TMP/proj-quota-pre-testfix"
make_project "$P_PTF" $'[quota]\npoll_s = 1' $'[roles]\nplan = "opencode"\napply = "claude"\nboss = "opencode"'
seed_quota_active_state "$P_PTF" "q-pre-testfix" test
PTF_CLAUDE="$STUB/pre-testfix-claude.json"
QNOW_PTF="$(date +%s)"
write_claude_quota_file "$PTF_CLAUDE" 95 10 "$((QNOW_PTF + 3600))" "$((QNOW_PTF + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
quota_boss_bg "$STUB/no-codex-ptf" "$PTF_CLAUDE" "" run --project "$P_PTF" --once --json >"$STUB/out" 2>"$STUB/err" &
ptfpid=$!
wait_for_bg "quota preflight test-fix: waiting" '[ -f "$P_PTF/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_PTF/.boss/state.json")" = waiting_quota ] && [ "$(jq -r ".phase // empty" "$P_PTF/.boss/state.json")" = test ]' "$ptfpid"
ptf_state="$(cat "$P_PTF/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota preflight test-fix: context" "pre_start" "$(printf '%s' "$ptf_state" | jq -r '.quota_wait.context // empty')"
check_eq "quota preflight test-fix: wait phase" "test" "$(printf '%s' "$ptf_state" | jq -r '.quota_wait.phase // empty')"
check_eq "quota preflight test-fix: no fix prompt" "0" "$(grep -c '^test-fix$' "$HERDR_STUB_LOG" || true)"
check_eq "quota preflight test-fix: no tab" "0" "$(grep -c '^tab create ' "$HERDR_STUB_LOG" || true)"
quota_kill_bg "$ptfpid"

# Blocked preflight before review.
new_stub_state quota-pre-review
P_PRV="$TMP/proj-quota-pre-review"
make_project "$P_PRV" $'[quota]\npoll_s = 1' $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_PRV/boss.toml"
seed_quota_active_state "$P_PRV" "q-pre-review" review
PRV_CLAUDE="$STUB/pre-review-claude.json"
QNOW_PRV="$(date +%s)"
write_claude_quota_file "$PRV_CLAUDE" 95 10 "$((QNOW_PRV + 3600))" "$((QNOW_PRV + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
quota_boss_bg "$STUB/no-codex-prv" "$PRV_CLAUDE" "" run --project "$P_PRV" --once --json >"$STUB/out" 2>"$STUB/err" &
prvpid=$!
wait_for_bg "quota preflight review: waiting" '[ -f "$P_PRV/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_PRV/.boss/state.json")" = waiting_quota ] && [ "$(jq -r ".phase // empty" "$P_PRV/.boss/state.json")" = review ]' "$prvpid"
prv_state="$(cat "$P_PRV/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota preflight review: context" "pre_start" "$(printf '%s' "$prv_state" | jq -r '.quota_wait.context // empty')"
check_eq "quota preflight review: wait phase" "review" "$(printf '%s' "$prv_state" | jq -r '.quota_wait.phase // empty')"
check_eq "quota preflight review: no review prompt" "0" "$(grep -c '^review$' "$HERDR_STUB_LOG" || true)"
check_eq "quota preflight review: no tab" "0" "$(grep -c '^tab create ' "$HERDR_STUB_LOG" || true)"
quota_kill_bg "$prvpid"

# Blocked preflight before review-fix (review findings from an unmonitored reviewer).
new_stub_state quota-pre-reviewfix
P_PRF="$TMP/proj-quota-pre-reviewfix"
make_project "$P_PRF" $'[quota]\npoll_s = 1' $'[roles]\nplan = "opencode"\napply = "claude"\nreview = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_PRF/boss.toml"
seed_quota_active_state "$P_PRF" "q-pre-reviewfix" review
PRF_CLAUDE="$STUB/pre-reviewfix-claude.json"
QNOW_PRF="$(date +%s)"
write_claude_quota_file "$PRF_CLAUDE" 95 10 "$((QNOW_PRF + 3600))" "$((QNOW_PRF + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
export HERDR_REVIEW_FINDINGS=1
quota_boss_bg "$STUB/no-codex-prf" "$PRF_CLAUDE" "" run --project "$P_PRF" --once --json >"$STUB/out" 2>"$STUB/err" &
prfpid=$!
unset HERDR_REVIEW_FINDINGS
wait_for_bg "quota preflight review-fix: waiting" '[ -f "$P_PRF/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_PRF/.boss/state.json")" = waiting_quota ] && [ "$(jq -r ".phase // empty" "$P_PRF/.boss/state.json")" = review ]' "$prfpid"
prf_state="$(cat "$P_PRF/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota preflight review-fix: context" "pre_start" "$(printf '%s' "$prf_state" | jq -r '.quota_wait.context // empty')"
check_eq "quota preflight review-fix: review ran" "1" "$(grep -c '^review$' "$HERDR_STUB_LOG" || true)"
check_eq "quota preflight review-fix: no fix prompt" "0" "$(grep -c '^review-fix$' "$HERDR_STUB_LOG" || true)"
quota_kill_bg "$prfpid"

# Post-turn quota exhaustion after explore and after review.
new_stub_state quota-post-explore
P_POE="$TMP/proj-quota-post-explore"
make_project "$P_POE" $'[quota]\npoll_s = 1' $'[roles]\nplan = "claude"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_POE/boss.toml"
seed_quota_active_state "$P_POE" "q-post-explore" explore
POE_CLAUDE="$STUB/post-explore-claude.json"
QNOW_POE="$(date +%s)"
write_claude_quota_file "$POE_CLAUDE" 10 10 "$((QNOW_POE + 3600))" "$((QNOW_POE + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
quota_hook_export "Explore the change" "$POE_CLAUDE" "$STUB/post-explore-marker"
quota_boss_bg "$STUB/no-codex-poe" "$POE_CLAUDE" "" run --project "$P_POE" --once --json >"$STUB/out" 2>"$STUB/err" &
poepid=$!
quota_hook_unset
wait_for_bg "quota post-turn explore: waiting" '[ -f "$P_POE/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_POE/.boss/state.json")" = waiting_quota ] && [ "$(jq -r ".phase // empty" "$P_POE/.boss/state.json")" = explore ]' "$poepid"
poe_state="$(cat "$P_POE/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota post-turn explore: context" "post_turn" "$(printf '%s' "$poe_state" | jq -r '.quota_wait.context // empty')"
check_eq "quota post-turn explore: wait phase" "explore" "$(printf '%s' "$poe_state" | jq -r '.quota_wait.phase // empty')"
check_eq "quota post-turn explore: goal not advanced" "0" "$(grep -c '^apply$' "$HERDR_STUB_LOG" || true)"
quota_kill_bg "$poepid"

new_stub_state quota-post-review
P_POR="$TMP/proj-quota-post-review"
make_project "$P_POR" $'[quota]\npoll_s = 1' $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_POR/boss.toml"
seed_quota_active_state "$P_POR" "q-post-review" review
POR_CLAUDE="$STUB/post-review-claude.json"
QNOW_POR="$(date +%s)"
write_claude_quota_file "$POR_CLAUDE" 10 10 "$((QNOW_POR + 3600))" "$((QNOW_POR + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
quota_hook_export "Independently review" "$POR_CLAUDE" "$STUB/post-review-marker"
quota_boss_bg "$STUB/no-codex-por" "$POR_CLAUDE" "" run --project "$P_POR" --once --json >"$STUB/out" 2>"$STUB/err" &
porpid=$!
quota_hook_unset
wait_for_bg "quota post-turn review: waiting" '[ -f "$P_POR/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_POR/.boss/state.json")" = waiting_quota ] && [ "$(jq -r ".phase // empty" "$P_POR/.boss/state.json")" = review ]' "$porpid"
por_state="$(cat "$P_POR/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota post-turn review: context" "post_turn" "$(printf '%s' "$por_state" | jq -r '.quota_wait.context // empty')"
check_eq "quota post-turn review: wait phase" "review" "$(printf '%s' "$por_state" | jq -r '.quota_wait.phase // empty')"
check_eq "quota post-turn review: review ran" "1" "$(grep -c '^review$' "$HERDR_STUB_LOG" || true)"
check_eq "quota post-turn review: not archived" "0" "$(ls -d "$P_POR"/openspec/changes/archive/*-q-post-review 2>/dev/null | wc -l | tr -d ' ')"
quota_kill_bg "$porpid"

# Verified settled reviews survive the quota gate and are tied to the commit
# and configured reviewer. The findings case also restarts the loop mid-wait.
for checkpoint_case in clean findings stale-commit stale-runner; do
  new_stub_state "review-checkpoint-$checkpoint_case"
  P_CHECKPOINT="$TMP/proj-review-checkpoint-$checkpoint_case"
  make_project "$P_CHECKPOINT" $'[quota]\npoll_s = 1' $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
  sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_CHECKPOINT/boss.toml"
  seed_change "$P_CHECKPOINT" checkpoint
  git -C "$P_CHECKPOINT" add openspec
  git -C "$P_CHECKPOINT" commit -qm "seed checkpoint"
  seed_quota_active_state "$P_CHECKPOINT" checkpoint review
  checkpoint_sha="$(git -C "$P_CHECKPOINT" rev-parse HEAD)"
  mkdir -p "$STUB/projects"
  printf '{"type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":2}}}\n' >"$STUB/projects/ses-stub.jsonl"
  checkpoint_quota="$STUB/quota.json"
  checkpoint_now="$(date +%s)"
  write_claude_quota_file "$checkpoint_quota" 10 10 "$((checkpoint_now + 3600))" "$((checkpoint_now + 7200))"
  quota_hook_export "Independently review" "$checkpoint_quota" "$STUB/quota-blocked"
  checkpoint_findings=0
  [ "$checkpoint_case" != "findings" ] || checkpoint_findings=1
  BOSS_CLAUDE_PROJECTS_DIR="$STUB/projects" HERDR_REVIEW_FINDINGS="$checkpoint_findings" \
    quota_boss_bg "$STUB/no-codex" "$checkpoint_quota" "" run --project "$P_CHECKPOINT" --once --json >"$STUB/first" 2>"$STUB/first.err" &
  checkpoint_pid=$!
  quota_hook_unset
  wait_for_bg "review checkpoint $checkpoint_case: quota wait reached" '[ "$(jq -r .status "$P_CHECKPOINT/.boss/state.json")" = waiting_quota ]' "$checkpoint_pid"
  check_eq "review checkpoint $checkpoint_case: saved before waiting" "pending" "$(jq -r .review_checkpoint.state "$P_CHECKPOINT/.boss/state.json")"
  if [ "$checkpoint_case" != "clean" ]; then
    run_boss stop --project "$P_CHECKPOINT" >/dev/null
    wait_bounded "$checkpoint_pid" 10
    case "$checkpoint_case" in
      stale-commit) git -C "$P_CHECKPOINT" commit --allow-empty -qm "replace reviewed commit" ;;
      stale-runner) sed -i 's|"bypassPermissions"\]|"bypassPermissions", "--fresh-review-fixture"\]|' "$P_CHECKPOINT/boss.toml" ;;
    esac
  fi
  write_claude_quota_file "$checkpoint_quota" 10 10 "$((checkpoint_now - 1))" "$((checkpoint_now + 7200))"
  if [ "$checkpoint_case" = "clean" ]; then
    wait_bounded "$checkpoint_pid" 15
    checkpoint_out="$(cat "$STUB/first")"
  else
    checkpoint_out="$(BOSS_CLAUDE_PROJECTS_DIR="$STUB/projects" BOSS_CLAUDE_RATE_LIMITS_FILE="$checkpoint_quota" \
      HERDR_REVIEW_FINDINGS="$checkpoint_findings" run_boss run --project "$P_CHECKPOINT" --once --json)"
  fi
  check_eq "review checkpoint $checkpoint_case: change archived" "checkpoint" "$(jq -r '.archived[0].change' <<<"$checkpoint_out")"
  check_eq "review checkpoint $checkpoint_case: consumed state cleared" "null" "$(jq -r .review_checkpoint "$P_CHECKPOINT/.boss/state.json")"
  case "$checkpoint_case" in
    clean|findings)
      check_eq "review checkpoint $checkpoint_case: accepted commit prompted once" "1" "$(grep -c "at $checkpoint_sha started" "$P_CHECKPOINT/.boss/journal.md" || true)"
      check_eq "review checkpoint $checkpoint_case: saved evidence consumed once" "1" "$(grep -c 'using the saved verified review' "$P_CHECKPOINT/.boss/journal.md" || true)"
      ;;
    stale-*)
      check_eq "review checkpoint $checkpoint_case: fresh review done" "2" "$(grep -c '^review$' "$HERDR_STUB_LOG" || true)"
      check_eq "review checkpoint $checkpoint_case: stale review not consumed" "0" "$(grep -c 'using the saved verified review' "$P_CHECKPOINT/.boss/journal.md" || true)"
      ;;
  esac
  check_eq "review checkpoint $checkpoint_case: expected fix prompt count" "$checkpoint_findings" "$(grep -c '^review-fix$' "$HERDR_STUB_LOG" || true)"
done

# Mismatch + quota exhaustion after the test-fix worker: the mismatch must be
# enforced after the wait resumes instead of running tests or committing.
new_stub_state quota-fix-test-mismatch
P_PTM="$TMP/proj-quota-fix-test-mismatch"
make_project "$P_PTM" $'[quota]\npoll_s = 1' $'[roles]\nplan = "opencode"\napply = "claude"\nboss = "opencode"'
seed_quota_active_state "$P_PTM" "q-fix-test-m" apply
PTM_CLAUDE="$STUB/fix-test-mismatch-claude.json"
QNOW_PTM="$(date +%s)"
write_claude_quota_file "$PTM_CLAUDE" 10 10 "$((QNOW_PTM + 3600))" "$((QNOW_PTM + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
PTM_PROJECTS="$STUB/fix-test-mismatch-projects"
quota_hook_export "test gate for change" "$PTM_CLAUDE" "$STUB/fix-test-mismatch-marker" "$PTM_PROJECTS"
quota_boss_bg "$STUB/no-codex-ptm" "$PTM_CLAUDE" "" run --project "$P_PTM" --once --json >"$STUB/out" 2>"$STUB/err" &
ptmpid=$!
quota_hook_unset
wait_for_bg "quota test-fix mismatch: waiting" '[ -f "$P_PTM/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_PTM/.boss/state.json")" = waiting_quota ] && [ "$(jq -r ".phase // empty" "$P_PTM/.boss/state.json")" = test ]' "$ptmpid"
ptm_state="$(cat "$P_PTM/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota test-fix mismatch: context" "post_turn" "$(printf '%s' "$ptm_state" | jq -r '.quota_wait.context // empty')"
check_eq "quota test-fix mismatch: fix prompt sent" "1" "$(grep -c '^test-fix$' "$HERDR_STUB_LOG" || true)"
write_claude_quota_file "$PTM_CLAUDE" 10 10 "$((QNOW_PTM - 1))" "$((QNOW_PTM + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
wait_bounded "$ptmpid" 25; ptmrc=$?
check_eq "quota test-fix mismatch: run exits zero" "0" "$ptmrc"
ptm_out="$(cat "$STUB/out")"
check_eq "quota test-fix mismatch: outcome" "model_mismatch" "$(printf '%s' "$ptm_out" | jq -r '.outcome')"
check_eq "quota test-fix mismatch: not archived" "0" "$(printf '%s' "$ptm_out" | jq -r '.archived | length')"
check_eq "quota test-fix mismatch: active kept" "q-fix-test-m" "$(printf '%s' "$ptm_out" | jq -r '.active_change')"
check_eq "quota test-fix mismatch: phase stays test" "test" "$(printf '%s' "$ptm_out" | jq -r '.phase')"
check_eq "quota test-fix mismatch: state mismatch" "mismatch" "$(jq -r '.model.status // empty' "$P_PTM/.boss/state.json")"
check_contains "quota test-fix mismatch: journal" "on model mismatch during test fix" "$(cat "$P_PTM/.boss/journal.md")"
check_eq "quota test-fix mismatch: no commit" "0" "$(git -C "$P_PTM" log master --oneline --grep='apply q-fix-test-m' | wc -l | tr -d ' ')"

# Mismatch + quota exhaustion after the review-fix worker.
new_stub_state quota-fix-review-mismatch
P_PRM="$TMP/proj-quota-fix-review-mismatch"
make_project "$P_PRM" $'[quota]\npoll_s = 1' $'[roles]\nplan = "opencode"\napply = "claude"\nreview = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_PRM/boss.toml"
seed_quota_active_state "$P_PRM" "q-fix-review-m" review
PRM_CLAUDE="$STUB/fix-review-mismatch-claude.json"
QNOW_PRM="$(date +%s)"
write_claude_quota_file "$PRM_CLAUDE" 10 10 "$((QNOW_PRM + 3600))" "$((QNOW_PRM + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
PRM_PROJECTS="$STUB/fix-review-mismatch-projects"
export HERDR_REVIEW_FINDINGS=1
quota_hook_export "reported findings" "$PRM_CLAUDE" "$STUB/fix-review-mismatch-marker" "$PRM_PROJECTS"
quota_boss_bg "$STUB/no-codex-prm" "$PRM_CLAUDE" "" run --project "$P_PRM" --once --json >"$STUB/out" 2>"$STUB/err" &
prmpid=$!
quota_hook_unset
unset HERDR_REVIEW_FINDINGS
wait_for_bg "quota review-fix mismatch: waiting" '[ -f "$P_PRM/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_PRM/.boss/state.json")" = waiting_quota ] && [ "$(jq -r ".phase // empty" "$P_PRM/.boss/state.json")" = review ]' "$prmpid"
prm_state="$(cat "$P_PRM/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "quota review-fix mismatch: context" "post_turn" "$(printf '%s' "$prm_state" | jq -r '.quota_wait.context // empty')"
check_eq "quota review-fix mismatch: fix prompt sent" "1" "$(grep -c '^review-fix$' "$HERDR_STUB_LOG" || true)"
write_claude_quota_file "$PRM_CLAUDE" 10 10 "$((QNOW_PRM - 1))" "$((QNOW_PRM + 7200))" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
wait_bounded "$prmpid" 25; prmrc=$?
check_eq "quota review-fix mismatch: run exits zero" "0" "$prmrc"
prm_out="$(cat "$STUB/out")"
check_eq "quota review-fix mismatch: outcome" "model_mismatch" "$(printf '%s' "$prm_out" | jq -r '.outcome')"
check_eq "quota review-fix mismatch: not archived" "0" "$(printf '%s' "$prm_out" | jq -r '.archived | length')"
check_eq "quota review-fix mismatch: active kept" "q-fix-review-m" "$(printf '%s' "$prm_out" | jq -r '.active_change')"
check_eq "quota review-fix mismatch: phase stays review" "review" "$(printf '%s' "$prm_out" | jq -r '.phase')"
check_eq "quota review-fix mismatch: state mismatch" "mismatch" "$(jq -r '.model.status // empty' "$P_PRM/.boss/state.json")"
check_contains "quota review-fix mismatch: journal" "on model mismatch during review fix" "$(cat "$P_PRM/.boss/journal.md")"
check_not_contains "quota review-fix mismatch: no test gate" "test gate for q-fix-review-m" "$(cat "$P_PRM/.boss/journal.md")"

# 15m. Manual quota clearing must leave unrelated paused states untouched and
# must not invent a state file for non-monitored plan/review starts.
new_stub_state quota-manual-preserve
P_QPRES="$TMP/proj-quota-manual-preserve"
make_project "$P_QPRES" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QPRES/boss.toml"
mkdir -p "$P_QPRES/.boss"
jq -n '{status: "paused", paused: true, stop_requested: true,
  pause_reason: "dirty_workspace", active_change: "c1", phase: "apply",
  last_result: {status: "tests_failed", change: "c1"},
  quota_wait: {provider: "claude", resume_at: 12345},
  quota_resume: {phase: "apply"}}' >"$P_QPRES/.boss/state.json"
qpres_before="$(sha256sum "$P_QPRES/.boss/state.json" | cut -d' ' -f1)"
qpres_plan="$(quota_boss "$QSTUB/no-codex-pres" "$QSTUB/no-claude-pres" "" plan start scope-p --project "$P_QPRES")"
check_eq "quota manual preserve: plan starts" "started" "$(printf '%s' "$qpres_plan" | jq -r '.status')"
check_eq "quota manual preserve: plan leaves state untouched" "$qpres_before" "$(sha256sum "$P_QPRES/.boss/state.json" | cut -d' ' -f1)"
qpres_rev="$(quota_boss "$QSTUB/no-codex-pres" "$QSTUB/no-claude-pres" "" review start q-pres --project "$P_QPRES" --runner opencode)"
check_eq "quota manual preserve: review starts" "started" "$(printf '%s' "$qpres_rev" | jq -r '.status')"
qpres_state="$(cat "$P_QPRES/.boss/state.json")"
check_eq "quota manual preserve: status paused" "paused" "$(printf '%s' "$qpres_state" | jq -r '.status')"
check_eq "quota manual preserve: paused true" "true" "$(printf '%s' "$qpres_state" | jq -r '.paused')"
check_eq "quota manual preserve: stop_requested true" "true" "$(printf '%s' "$qpres_state" | jq -r '.stop_requested')"
check_eq "quota manual preserve: pause reason" "dirty_workspace" "$(printf '%s' "$qpres_state" | jq -r '.pause_reason')"
check_eq "quota manual preserve: last_result kept" "tests_failed" "$(printf '%s' "$qpres_state" | jq -r '.last_result.status')"
check_eq "quota manual preserve: quota_wait kept" "claude" "$(printf '%s' "$qpres_state" | jq -r '.quota_wait.provider')"
check_eq "quota manual preserve: quota_resume kept" "apply" "$(printf '%s' "$qpres_state" | jq -r '.quota_resume.phase')"
qpres_text="$(quota_boss "$QSTUB/no-codex-pres" "$QSTUB/no-claude-pres" "" status --project "$P_QPRES")"
check_contains "quota manual preserve: text keeps paused marker" "status: paused (paused)" "$qpres_text"
new_stub_state quota-manual-nostate
P_QNS="$TMP/proj-quota-manual-nostate"
make_project "$P_QNS" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QNS/boss.toml"
quota_boss "$QSTUB/no-codex-ns" "$QSTUB/no-claude-ns" "" plan start scope-n --project "$P_QNS" >/dev/null
check_eq "quota manual preserve: no state file invented" "absent" "$([ -e "$P_QNS/.boss/state.json" ] && echo present || echo absent)"

# 16. Version, manifest, generated wrappers and installer in a temporary HOME.
new_stub_state install
version_out="$(run_boss --version)"
check_contains "version: names 2.11.0" "2.11.0" "$version_out"
manifest_out="$("$ROOT/scripts/runtime-manifest.sh" --verify 2>&1)"; rc=$?
check_eq "manifest: verify passes" "0" "$rc"
check_contains "manifest: verify output" "runtime matches the manifest" "$manifest_out"
wrap_out="$("$ROOT/scripts/gen-commands.sh" --check 2>&1)"; rc=$?
check_eq "wrappers: generated check passes" "0" "$rc"
check_contains "wrappers: current" "command wrappers are current" "$wrap_out"
check_contains "docs: README project-local config" "no global \`boss.toml\` is created or read" "$(cat "$ROOT/README.md")"
check_contains "docs: CHANGELOG 2.0.0" "## 2.0.0" "$(cat "$ROOT/CHANGELOG.md")"
# installer in a temporary HOME
IHOME="$TMP/install-home"
mkdir -p "$IHOME"
inst_out="$(env PATH="$BIN:$PATH" HOME="$IHOME" "$REAL_SHELL" "$ROOT/install.sh" 2>&1)"; rc=$?
check_eq "installer: succeeds" "0" "$rc"
check_contains "installer: installed boss skill" "installed $IHOME/.config/opencode/skills/boss" "$inst_out"
check_eq "installer: boss skill installed" "present" "$([ -f "$IHOME/.config/opencode/skills/boss/SKILL.md" ] && echo present || echo absent)"
check_eq "installer: Codex boss skill installed" "present" "$([ -f "$IHOME/.agents/skills/boss/SKILL.md" ] && echo present || echo absent)"
check_eq "installer: no vision skill" "absent" "$([ -e "$IHOME/.config/opencode/skills/vision" ] && echo present || echo absent)"
check_eq "installer: runtime installed" "present" "$([ -x "$IHOME/.local/bin/boss" ] && echo present || echo absent)"
check_eq "installer: no global config created" "absent" "$([ -e "$IHOME/.config/openspec-boss/boss.toml" ] && echo present || echo absent)"
check_eq "installer: no retired ACP binary" "absent" "$([ -e "$IHOME/.local/bin/boss-acp" ] && echo present || echo absent)"
installed_version="$(env HOME="$IHOME" "$IHOME/.local/bin/boss" --version 2>&1)"
check_contains "installer: installed version" "2.11.0" "$installed_version"
check_eq "installer: request runtime installed" "present" "$([ -f "$IHOME/.local/bin/boss-request.sh" ] && echo present || echo absent)"
uninst_out="$(env PATH="$BIN:$PATH" HOME="$IHOME" "$REAL_SHELL" "$ROOT/install.sh" --uninstall 2>&1)"; rc=$?
check_eq "installer: uninstall succeeds" "0" "$rc"
check_contains "installer: uninstall reports wrappers removed" "removed the boss command wrappers" "$uninst_out"
check_eq "installer: skill removed" "absent" "$([ -e "$IHOME/.config/opencode/skills/boss" ] && echo present || echo absent)"
check_eq "installer: runtime removed" "absent" "$([ -e "$IHOME/.local/bin/boss" ] && echo present || echo absent)"

# 17. Prompt delivery failure keeps worker-turn ownership consistent and
# apply/fix prompts leave the acceptance suite to the runtime.
new_stub_state prompt-cleanup
locked_apply="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; compose_apply_prompt "/p" "c" "{\"kind\":\"opencode\",\"apply\":\"/opsx-apply {change}\"}" "branch" "TMPDIR=/x npm test"' _ "$ROOT")"
check_contains "prompt suite: apply runtime owns acceptance" "boss runtime owns the acceptance test gate" "$locked_apply"
check_contains "prompt suite: apply allows focused diagnostics" "focused diagnostics" "$locked_apply"
check_not_contains "prompt suite: apply omits full suite command" "TMPDIR=/x npm test" "$locked_apply"
check_not_contains "prompt suite: apply omits run-locked" "boss run-locked" "$locked_apply"
locked_fix="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; compose_test_fix_prompt "/p" "c" "fail" "2" "tail" "npm test"' _ "$ROOT")"
check_contains "prompt suite: test fix runtime owns acceptance" "boss runtime owns the acceptance test gate" "$locked_fix"
check_contains "prompt suite: test fix allows focused diagnostics" "focused diagnostics" "$locked_fix"
check_not_contains "prompt suite: test fix omits run-locked" "boss run-locked" "$locked_fix"
check_not_contains "prompt suite: test fix omits configured suite" "Configured test command" "$locked_fix"
locked_review="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; compose_review_fix_prompt "/p" "c" "finding" "npm test"' _ "$ROOT")"
check_contains "prompt suite: review fix runtime owns acceptance" "boss runtime owns the acceptance test gate" "$locked_review"
check_contains "prompt suite: review fix allows focused diagnostics" "focused diagnostics" "$locked_review"
check_not_contains "prompt suite: review fix omits run-locked" "boss run-locked" "$locked_review"
P_PCF="$TMP/proj-prompt-cleanup"
make_project "$P_PCF" "" $'[roles]\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_PCF/boss.toml"
seed_change "$P_PCF" "pcf"
git -C "$P_PCF" add openspec/changes/pcf
git -C "$P_PCF" commit -qm "seed pcf"
err="$(HERDR_STUB_PROMPT_ERROR=agent_prompt_stalled HERDR_STUB_PROMPT_ERROR_FILE="$P_PCF/partial.txt" \
  BOSS_AGENT_PROMPT_GRACE_MS=50 run_boss_fail dispatch pcf --project "$P_PCF" --runner opencode 2>&1)"; rc=$?
check_eq "prompt failure: dispatch exits nonzero" "1" "$rc"
check_contains "prompt failure: error token" "prompt_failed" "$err"
check_eq "prompt failure: baseline finished" "null" "$(jq -r '.active.turn_baseline // "null"' "$P_PCF/.boss/state.json")"
check_contains "prompt failure: worker edit owned" "partial.txt" "$(jq -r '.active.owned_paths // [] | join(",")' "$P_PCF/.boss/state.json")"
out="$(run_boss run --project "$P_PCF" --once --json)"
check_eq "prompt failure: resume finishes change" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "prompt failure: resume archived change" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"

# 18. Optional [limits] project config, validation, environment overrides and
# resolved reporting.
new_stub_state limits-config
P_LIM="$TMP/proj-limits"
make_project "$P_LIM"
out="$(run_boss config-json --project "$P_LIM")"
check_eq "limits config: default apply fix rounds" "3" "$(printf '%s' "$out" | jq -r '.limits.max_apply_fix_rounds')"
check_eq "limits config: default review rounds" "5" "$(printf '%s' "$out" | jq -r '.limits.max_review_rounds')"
P_LIM2="$TMP/proj-limits-values"
make_project "$P_LIM2" $'[limits]\nmax_apply_fix_rounds = 6\nmax_review_rounds = 20'
out="$(run_boss config-json --project "$P_LIM2")"
check_eq "limits config: project apply fix rounds" "6" "$(printf '%s' "$out" | jq -r '.limits.max_apply_fix_rounds')"
check_eq "limits config: project review rounds" "20" "$(printf '%s' "$out" | jq -r '.limits.max_review_rounds')"
out="$(BOSS_MAX_APPLY_FIX_ROUNDS=7 BOSS_MAX_REVIEW_ROUNDS=9 run_boss config-json --project "$P_LIM2")"
check_eq "limits config: env override apply fix rounds" "7" "$(printf '%s' "$out" | jq -r '.limits.max_apply_fix_rounds')"
check_eq "limits config: env override review rounds" "9" "$(printf '%s' "$out" | jq -r '.limits.max_review_rounds')"
check_contains "limits init: template has limits comment" "# max_review_rounds = 5" "$(cat "$P_INIT/boss.toml")"
P_BADLIM="$TMP/proj-limits-bad"
make_project "$P_BADLIM"
for lim_case in \
  $'max_apply_fix_rounds = 0' \
  $'max_review_rounds = "5"' \
  $'max_review_rounds = 1.5' \
  $'unknown_limit = 2'; do
  cat >"$P_BADLIM/boss.toml" <<EOF
[roles]
apply = "opencode"
[runners.opencode]
kind = "opencode"
model = "deepseek/deepseek-flash"
[limits]
$lim_case
EOF
  err="$(run_boss_fail config-json --project "$P_BADLIM")"; rc=$?
  check_eq "limits config: invalid $(printf '%s' "$lim_case" | tr ' ' '_') rejected" "1" "$rc"
  check_contains "limits config: invalid $(printf '%s' "$lim_case" | tr ' ' '_') token" "invalid_limits_config" "$err"
done
cat >"$P_BADLIM/boss.toml" <<'EOF'
[roles]
apply = "x"
[runners.x]
kind = "codex"
limits = "bad"
EOF
# limits as a runner field is still an unknown runner-related table? Use a
# top-level non-table limits value instead.
cat >"$P_BADLIM/boss.toml" <<'EOF'
limits = "bad"
[roles]
apply = "x"
[runners.x]
kind = "codex"
EOF
err="$(run_boss_fail config-json --project "$P_BADLIM")"; rc=$?
check_eq "limits config: non-table rejected" "1" "$rc"
check_contains "limits config: non-table token" "invalid_limits_config" "$err"
err="$(BOSS_MAX_APPLY_FIX_ROUNDS=0 run_boss_fail config-json --project "$P_LIM2")"; rc=$?
check_eq "limits config: invalid env rejected" "1" "$rc"
check_contains "limits config: invalid env token" "invalid_limits_config" "$err"
lim_doc="$(run_boss doctor --project "$P_LIM2" --json)"
check_eq "limits doctor: ok" "ok" "$(printf '%s' "$lim_doc" | jq -r '.checks[] | select(.id=="limits") | .status')"
check_contains "limits doctor: names values" "max_apply_fix_rounds=6; max_review_rounds=20" "$(printf '%s' "$lim_doc" | jq -r '.checks[] | select(.id=="limits") | .hint')"
lim_status="$(run_boss status --project "$P_LIM2" --json)"
check_eq "limits status: effective apply" "6" "$(printf '%s' "$lim_status" | jq -r '.limits.max_apply_fix_rounds')"
check_eq "limits status: effective review" "20" "$(printf '%s' "$lim_status" | jq -r '.limits.max_review_rounds')"
check_eq "limits status: budget apply" "0/6" "$(printf '%s' "$lim_status" | jq -r '"\(.budgets.apply_fix_rounds)/\(.budgets.max_apply_fix_rounds)"')"
lim_text="$(run_boss status --project "$P_LIM2")"
check_contains "limits status text: limits line" "limits: max_apply_fix_rounds=6 max_review_rounds=20" "$lim_text"
check_contains "limits status text: budget line" "budget window: test-fix 0/6, review 0/20" "$lim_text"

# 19. OpenCode worker identity resolution/backfill and settlement failures.
new_stub_state opencode-identity
P_OC_LATE="$TMP/proj-opencode-late"
make_project "$P_OC_LATE" "" $'[roles]\napply = "opencode"\nboss = "opencode"'
seed_change "$P_OC_LATE" "oc-late"
git -C "$P_OC_LATE" add openspec/changes/oc-late
git -C "$P_OC_LATE" commit -qm "seed oc-late"
cat >"$STUB/oc-api-now.sh" <<'EOF'
#!/usr/bin/env bash
now="$(date +%s%3N)"
printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "$OPENCODE_STUB_SESSION_ID" "$now" "$now"
EOF
chmod +x "$STUB/oc-api-now.sh"
(sleep 0.3; : >"$STUB/late-session-marker") &
out="$(BOSS_OPENCODE_SESSION_WAIT_MS=1500 \
  HERDR_STUB_START_MARKER="$STUB/late-started" \
  OPENCODE_STUB_SESSION_ID=ses-late OPENCODE_STUB_SESSION_MARKER="$STUB/late-session-marker" \
  OPENCODE_STUB_SESSION_WAIT_MARKER=1 \
  OPENCODE_STUB_API_SCRIPT="$STUB/oc-api-now.sh" \
  run_boss dispatch oc-late --project "$P_OC_LATE" --runner opencode)"
check_eq "opencode identity: late session dispatch status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "opencode identity: late session id recorded" "ses-late" "$(jq -r '.workers.apply.session_id // empty' "$P_OC_LATE/.boss/state.json")"
check_eq "opencode identity: late session source recorded" "opencode" "$(jq -r '.workers.apply.session_source // empty' "$P_OC_LATE/.boss/state.json")"
wait 2>/dev/null || true

P_OC_REUSE="$TMP/proj-opencode-reuse"
make_project "$P_OC_REUSE" "" $'[roles]\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "sleep 3; echo 2 passed, 0 failed"|' "$P_OC_REUSE/boss.toml"
seed_change "$P_OC_REUSE" "oc-reuse"
git -C "$P_OC_REUSE" add openspec/changes/oc-reuse
git -C "$P_OC_REUSE" commit -qm "seed oc-reuse"
git -C "$P_OC_REUSE" checkout -q -b boss/oc-reuse
started_ms=$(( $(date +%s%3N) - 60000 ))
started_iso="$(date '+%Y-%m-%dT%H:%M:%S%z')"
mkdir -p "$P_OC_REUSE/.boss"
jq -n --arg change "oc-reuse" --arg branch "boss/oc-reuse" --arg started "$started_iso" --argjson sms "$started_ms" '
  {version:1, active_change:$change, phase:"apply", branch:$branch, base_branch:"master",
   status:"running", paused:false, stop_requested:false, started_at:$started, updated_at:$started,
   workers:{apply:{role:"apply", agent:"apply-oc-reuse", kind:"opencode", runner:"opencode",
     tab_id:"tab-apply-oc-reuse", pane_id:"pane-1", started_at:$started, started_ms:$sms,
     session_id:null, session_source:null}},
   worker:null, review_worker:null, plan_worker:null, apply_fix_rounds:0,
   review_window_shas:[], pending_fix:null, resume_dispatch:null,
   last_test:null, last_review:null, model:null, next_change:null, derived_from_goal:false,
   active:{change:$change, phase:"apply", branch:$branch, base_branch:"master",
     started_at:$started, worker:null, last_test:null, last_review:null,
     owned_paths:[], owned_fingerprints:{}},
   last_result:{status:"started", change:$change, at:$started}}' >"$P_OC_REUSE/.boss/state.json"
printf '%s\n' "$P_OC_REUSE" >"$HERDR_STUB_CWD_FILE"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_OPENCODE_SESSION_WAIT_MS=500 OPENCODE_STUB_SESSION_ID=ses-reuse \
  OPENCODE_STUB_API_SCRIPT="$STUB/oc-api-now.sh" \
  bash "$ROOT/runtime/bin/boss" run --project "$P_OC_REUSE" --once --json >"$STUB/reuse.out" 2>"$STUB/reuse.err" &
reuse_pid=$!
wait_for_bg "opencode identity: reused worker reaches test gate" '[ -f "$P_OC_REUSE/.boss/state.json" ] && [ "$(jq -r ".phase // empty" "$P_OC_REUSE/.boss/state.json")" = test ]' "$reuse_pid"
run_boss stop --project "$P_OC_REUSE" --json >/dev/null
wait "$reuse_pid" 2>/dev/null || true
check_eq "opencode identity: reused session id backfilled" "ses-reuse" "$(jq -r '.workers.apply.session_id // empty' "$P_OC_REUSE/.boss/state.json")"
check_eq "opencode identity: reused session source backfilled" "opencode" "$(jq -r '.workers.apply.session_source // empty' "$P_OC_REUSE/.boss/state.json")"
check_eq "opencode identity: reuse points worker at role" "apply" "$(jq -r '.worker.role // empty' "$P_OC_REUSE/.boss/state.json")"

P_OC_AFTER="$TMP/proj-opencode-after-prompt"
make_project "$P_OC_AFTER" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "sleep 3; echo 2 passed, 0 failed"|' "$P_OC_AFTER/boss.toml"
printf -- '- [ ] oc-after — pending\n' >"$P_OC_AFTER/openspec/queue.md"
cat >"$STUB/after-hook.sh" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  *"OpenSpec apply workflow"*) : >"$STUB/session-after-marker" ;;
esac
exit 0
EOF
chmod +x "$STUB/after-hook.sh"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_OPENCODE_SESSION_WAIT_MS=500 HERDR_PROMPT_HOOK="$STUB/after-hook.sh" \
  OPENCODE_STUB_SESSION_ID=ses-after OPENCODE_STUB_SESSION_MARKER="$STUB/session-after-marker" \
  OPENCODE_STUB_SESSION_WAIT_MARKER=1 OPENCODE_STUB_API_SCRIPT="$STUB/oc-api-now.sh" \
  bash "$ROOT/runtime/bin/boss" run --project "$P_OC_AFTER" --once --json >"$STUB/after.out" 2>"$STUB/after.err" &
after_pid=$!
wait_for_bg "opencode identity: prompt-accepted session reaches test gate" '[ -f "$P_OC_AFTER/.boss/state.json" ] && [ "$(jq -r ".phase // empty" "$P_OC_AFTER/.boss/state.json")" = test ]' "$after_pid"
run_boss stop --project "$P_OC_AFTER" --json >/dev/null
wait "$after_pid" 2>/dev/null || true
check_eq "opencode identity: post-prompt backfill records id" "ses-after" "$(jq -r '.workers.apply.session_id // empty' "$P_OC_AFTER/.boss/state.json")"
check_eq "opencode identity: post-prompt backfill source" "opencode" "$(jq -r '.workers.apply.session_source // empty' "$P_OC_AFTER/.boss/state.json")"

new_stub_state opencode-unresolved
P_OC_UNRES="$TMP/proj-opencode-unresolved"
make_project "$P_OC_UNRES" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_OC_UNRES/boss.toml"
printf -- '- [ ] oc-unres — pending\n' >"$P_OC_UNRES/openspec/queue.md"
out="$(BOSS_OPENCODE_SESSION_WAIT_MS=0 OPENCODE_STUB_SESSION_WAIT_MARKER=1 \
  run_boss run --project "$P_OC_UNRES" --once --json)"
check_eq "opencode settle: unresolved session pauses" "worker_settle_unavailable" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode settle: unresolved result status" "worker_settle_unavailable" "$(printf '%s' "$out" | jq -r '.last_result.status')"
check_eq "opencode settle: unresolved paused" "true" "$(printf '%s' "$out" | jq -r '.paused')"
check_eq "opencode settle: unresolved baseline finished" "null" "$(jq -r '.active.turn_baseline // "null"' "$P_OC_UNRES/.boss/state.json")"
check_not_contains "opencode settle: unresolved never ran test gate" "test gate for oc-unres" "$(cat "$P_OC_UNRES/.boss/journal.md")"

new_stub_state opencode-settle-blocks
P_OC_BLOCKS="$TMP/proj-opencode-settle-blocks"
make_project "$P_OC_BLOCKS" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
cat >"$STUB/gate-blocks.sh" <<EOF
#!/usr/bin/env bash
if [ -f "$STUB/settled-marker" ]; then echo "2 passed, 0 failed"; exit 0; fi
echo "1 passed, 1 failed"
exit 1
EOF
chmod +x "$STUB/gate-blocks.sh"
sed -i "s|^command = .*|command = \"$STUB/gate-blocks.sh\"|" "$P_OC_BLOCKS/boss.toml"
printf -- '- [ ] oc-blocks — pending\n' >"$P_OC_BLOCKS/openspec/queue.md"
cat >"$STUB/oc-api-block.sh" <<EOF
#!/usr/bin/env bash
count_file="\$OPENCODE_STUB_API_COUNT"
now="\$(date +%s%3N)"
if [ -f "$STUB/settled-marker" ]; then
  printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "\$OPENCODE_STUB_SESSION_ID" "\$now" "\$now"
  exit 0
fi
n=0
[ -f "\$count_file" ] && n="\$(cat "\$count_file" 2>/dev/null || printf 0)"
n=\$((n + 1))
printf '%s\n' "\$n" >"\$count_file"
if [ "\$n" -lt 3 ]; then
  printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "\$OPENCODE_STUB_SESSION_ID" "\$now" "0"
else
  : >"$STUB/settled-marker"
  printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "\$OPENCODE_STUB_SESSION_ID" "\$now" "\$now"
fi
EOF
chmod +x "$STUB/oc-api-block.sh"
out="$(BOSS_OPENCODE_SESSION_WAIT_MS=200 \
  HERDR_STUB_START_MARKER="$STUB/blocks-started" \
  OPENCODE_STUB_SESSION_ID=ses-blocks OPENCODE_STUB_SESSION_MARKER="$STUB/blocks-started" \
  OPENCODE_STUB_API_SCRIPT="$STUB/oc-api-block.sh" OPENCODE_STUB_API_COUNT="$STUB/blocks-api.count" \
  run_boss run --project "$P_OC_BLOCKS" --once --json)"
check_eq "opencode settle: busy turn delays test gate" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
blocks_count="$(cat "$STUB/blocks-api.count" 2>/dev/null || printf 0)"
check_eq "opencode settle: busy turn polled to idle" "true" "$([ "${blocks_count:-0}" -ge 3 ] && echo true || echo false)"
check_eq "opencode settle: gate saw settled marker" "present" "$([ -f "$STUB/settled-marker" ] && echo present || echo absent)"

# 20. OpenCode prompt delivery grace: delivery tag, advancing session, lost prompt.
new_stub_state opencode-grace
P_GRACE="$TMP/proj-opencode-grace"
make_project "$P_GRACE" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nboss = "opencode"'
out="$(HERDR_STUB_PROMPT_ERROR=agent_prompt_stalled \
  HERDR_STUB_LAST_PROMPT_FILE="$STUB/last-grace-prompt" HERDR_STUB_PANE_SHOW_LAST_PROMPT=1 \
  BOSS_AGENT_PROMPT_GRACE_MS=500 \
  run_boss plan start grace-tag --project "$P_GRACE" --runner opencode)"
check_eq "prompt grace: visible tag accepted" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "prompt grace: visible tag single submission" "1" "$(grep -c '^agent prompt ' "$HERDR_STUB_LOG" || true)"

new_stub_state opencode-grace-session
P_GRACE_S="$TMP/proj-opencode-grace-session"
make_project "$P_GRACE_S" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nboss = "opencode"'
cat >"$STUB/oc-api-now.sh" <<'EOF'
#!/usr/bin/env bash
now="$(date +%s%3N)"
printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "$OPENCODE_STUB_SESSION_ID" "$now" "$now"
EOF
chmod +x "$STUB/oc-api-now.sh"
out="$(HERDR_STUB_PROMPT_ERROR=agent_prompt_stalled \
  HERDR_STUB_START_MARKER="$STUB/adv-started" \
  OPENCODE_STUB_SESSION_ID=ses-adv OPENCODE_STUB_SESSION_MARKER="$STUB/adv-started" \
  OPENCODE_STUB_API_SCRIPT="$STUB/oc-api-now.sh" \
  BOSS_AGENT_PROMPT_GRACE_MS=500 \
  run_boss plan start grace-adv --project "$P_GRACE_S" --runner opencode)"
check_eq "prompt grace: advancing session accepted" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "prompt grace: advancing session single submission" "1" "$(grep -c '^agent prompt ' "$HERDR_STUB_LOG" || true)"

new_stub_state opencode-grace-lost
P_GRACE_L="$TMP/proj-opencode-grace-lost"
make_project "$P_GRACE_L" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nboss = "opencode"'
err="$(HERDR_STUB_PROMPT_ERROR=agent_prompt_stalled \
  BOSS_AGENT_PROMPT_GRACE_MS=50 \
  run_boss_fail plan start grace-lost --project "$P_GRACE_L" --runner opencode 2>&1)"; rc=$?
check_eq "prompt grace: lost prompt rejected" "1" "$rc"
check_contains "prompt grace: lost prompt token" "prompt_failed" "$err"
check_eq "prompt grace: lost prompt single submission" "1" "$(grep -c '^agent prompt ' "$HERDR_STUB_LOG" || true)"

# 21. Role-scoped worker model/session state updates.
new_stub_state role-scope
P_ROLE="$TMP/proj-role-scope"
make_project "$P_ROLE"
mkdir -p "$P_ROLE/.boss"
jq -n '
  {version:1, active_change:"rs", phase:"review", branch:"boss/rs", status:"running",
   workers:{
     review:{role:"review", agent:"review-rs", kind:"codex", runner:"codex",
       session_id:"ses-review", session_source:"herdr",
       model:{declared:"gpt-6.2-sol", status:"confirmed"}},
     apply:{role:"apply", agent:"apply-rs", kind:"opencode", runner:"opencode",
       session_id:"ses-apply", session_source:"opencode",
       model:{declared:"deepseek/deepseek-flash", status:"confirmed"}}
   },
   worker:{role:"review", agent:"review-rs", kind:"codex", runner:"codex",
     session_id:"ses-review", session_source:"herdr",
     model:{declared:"gpt-6.2-sol", status:"confirmed"}}}' >"$P_ROLE/.boss/state.json"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; verify_worker_model "$2" apply "{\"kind\":\"opencode\",\"model\":\"deepseek/deepseek-flash\",\"effort\":\"max\"}" "2026-01-01T00:00:00+0000" "" >/dev/null; state_update_worker_session "$2" apply "ses-new-apply" "opencode"' \
  _ "$ROOT" "$P_ROLE" 2>/dev/null
check_eq "role scope: review model preserved" "gpt-6.2-sol" "$(jq -r '.workers.review.model.declared' "$P_ROLE/.boss/state.json")"
check_eq "role scope: review session preserved" "ses-review" "$(jq -r '.workers.review.session_id' "$P_ROLE/.boss/state.json")"
check_eq "role scope: review role preserved" "review" "$(jq -r '.workers.review.role' "$P_ROLE/.boss/state.json")"
check_eq "role scope: review pointer not overwritten" "review" "$(jq -r '.worker.role' "$P_ROLE/.boss/state.json")"
check_eq "role scope: review pointer session preserved" "ses-review" "$(jq -r '.worker.session_id' "$P_ROLE/.boss/state.json")"
check_eq "role scope: apply session updated" "ses-new-apply" "$(jq -r '.workers.apply.session_id' "$P_ROLE/.boss/state.json")"

# 22. Late OpenCode edits stay owned and the test gate waits for settlement.
new_stub_state opencode-late-edit
P_LATE_EDIT="$TMP/proj-opencode-late-edit"
make_project "$P_LATE_EDIT" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
cat >"$STUB/gate-late-edit.sh" <<EOF
#!/usr/bin/env bash
if [ -f "$STUB/late-settled" ]; then sleep 3; echo "2 passed, 0 failed"; exit 0; fi
echo "1 passed, 1 failed"
exit 1
EOF
chmod +x "$STUB/gate-late-edit.sh"
sed -i "s|^command = .*|command = \"$STUB/gate-late-edit.sh\"|" "$P_LATE_EDIT/boss.toml"
printf -- '- [ ] late-edit — pending\n' >"$P_LATE_EDIT/openspec/queue.md"
cat >"$STUB/late-hook.sh" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  *"OpenSpec apply workflow"*)
    ( sleep 0.2; printf 'late worker edit\n' >>"\$2/late.txt" ) >/dev/null 2>&1 &
    ;;
esac
exit 0
EOF
chmod +x "$STUB/late-hook.sh"
cat >"$STUB/oc-api-late.sh" <<EOF
#!/usr/bin/env bash
now="\$(date +%s%3N)"
if ! grep -q "OpenSpec apply workflow" "$STUB/late-prompt" 2>/dev/null; then
  printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "\$OPENCODE_STUB_SESSION_ID" "\$now" "\$now"
  exit 0
fi
if [ -f "\$OPENCODE_STUB_LATE_FILE" ]; then
  : >"$STUB/late-settled"
  printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "\$OPENCODE_STUB_SESSION_ID" "\$now" "\$now"
else
  printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "\$OPENCODE_STUB_SESSION_ID" "\$now" "0"
fi
EOF
chmod +x "$STUB/oc-api-late.sh"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_OPENCODE_SESSION_WAIT_MS=200 HERDR_PROMPT_HOOK="$STUB/late-hook.sh" \
  HERDR_STUB_LAST_PROMPT_FILE="$STUB/late-prompt" \
  HERDR_STUB_START_MARKER="$STUB/late-edit-started" \
  OPENCODE_STUB_SESSION_ID=ses-late-edit OPENCODE_STUB_SESSION_MARKER="$STUB/late-edit-started" \
  OPENCODE_STUB_API_SCRIPT="$STUB/oc-api-late.sh" OPENCODE_STUB_LATE_FILE="$P_LATE_EDIT/late.txt" \
  bash "$ROOT/runtime/bin/boss" run --project "$P_LATE_EDIT" --once --json >"$STUB/late-edit.out" 2>"$STUB/late-edit.err" &
late_pid=$!
wait_for_bg "late edit: test gate starts only after settled edit" '[ -f "$P_LATE_EDIT/.boss/state.json" ] && [ "$(jq -r ".phase // empty" "$P_LATE_EDIT/.boss/state.json")" = test ] && [ -f "$P_LATE_EDIT/late.txt" ]' "$late_pid"
run_boss stop --project "$P_LATE_EDIT" --json >/dev/null
wait "$late_pid" 2>/dev/null || true
check_eq "late edit: late file owned" "late.txt" "$(jq -r '.active.owned_paths[0] // empty' "$P_LATE_EDIT/.boss/state.json")"
check_eq "late edit: late file fingerprint recorded" "40" "$(jq -r '.active.owned_fingerprints["late.txt"] // "" | length' "$P_LATE_EDIT/.boss/state.json")"
out="$(run_boss resume --project "$P_LATE_EDIT" --once --json)"
check_eq "late edit: resume does not dirty-pause" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "late edit: late edit archived" "late worker edit" "$(git -C "$P_LATE_EDIT" show "$(git -C "$P_LATE_EDIT" branch --show-current):late.txt" 2>/dev/null | tr -d '\n')"

# 23. Failed OpenCode prompt finishes ownership before pause and resume passes
# the dirty guard.
new_stub_state opencode-prompt-fail-loop
P_PFAIL="$TMP/proj-opencode-prompt-fail-loop"
make_project "$P_PFAIL" "" $'[roles]\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_PFAIL/boss.toml"
seed_change "$P_PFAIL" "pfail"
git -C "$P_PFAIL" add openspec/changes/pfail
git -C "$P_PFAIL" commit -qm "seed pfail"
seed_quota_active_state "$P_PFAIL" "pfail" apply
out="$(HERDR_STUB_PROMPT_ERROR=agent_prompt_stalled \
  HERDR_STUB_PROMPT_ERROR_FILE="$P_PFAIL/partial.txt" BOSS_AGENT_PROMPT_GRACE_MS=50 \
  run_boss run --project "$P_PFAIL" --once --json)"; rc=$?
check_eq "prompt fail loop: run exits zero with paused outcome" "0" "$rc"
check_eq "prompt fail loop: outcome prompt_failed" "prompt_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "prompt fail loop: baseline finished" "null" "$(jq -r '.active.turn_baseline // "null"' "$P_PFAIL/.boss/state.json")"
check_eq "prompt fail loop: partial edit owned" "partial.txt" "$(jq -r '.active.owned_paths[0] // empty' "$P_PFAIL/.boss/state.json")"
out="$(run_boss resume --project "$P_PFAIL" --once --json)"
check_eq "prompt fail loop: resume passes dirty guard" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"

# 24. Resumable test-fix and review budgets with distinct-window counters.
new_stub_state budget-test-fix
P_BUDGET_TEST="$TMP/proj-budget-test"
make_project "$P_BUDGET_TEST" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
cat >"$STUB/gate-test.sh" <<EOF
#!/usr/bin/env bash
count_file="$STUB/test-gate-count"
n=0
[ -f "\$count_file" ] && n="\$(cat "\$count_file")"
n=\$((n + 1))
printf '%s\n' "\$n" >"\$count_file"
if [ -f "\$PWD/fixed" ]; then echo "2 passed, 0 failed"; exit 0; fi
echo "1 passed, 1 failed"
exit 1
EOF
chmod +x "$STUB/gate-test.sh"
sed -i "s|^command = .*|command = \"$STUB/gate-test.sh\"|" "$P_BUDGET_TEST/boss.toml"
printf -- '- [ ] budget-test — pending\n' >"$P_BUDGET_TEST/openspec/queue.md"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_BUDGET_TEST" --once --json)"
check_eq "budget test: pause after limit" "tests_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "budget test: run reports limits apply" "1" "$(printf '%s' "$out" | jq -r '.limits.max_apply_fix_rounds')"
check_eq "budget test: run reports budget counter" "1/1" "$(printf '%s' "$out" | jq -r '"\(.budgets.apply_fix_rounds)/\(.budgets.max_apply_fix_rounds)"')"
check_eq "budget test: result limit" "1" "$(printf '%s' "$out" | jq -r '.last_result.limit // empty')"
check_eq "budget test: result counter" "1" "$(printf '%s' "$out" | jq -r '.last_result.fix_rounds // empty')"
check_eq "budget test: pending fix stored" "tests_failed" "$(jq -r '.pending_fix.kind // empty' "$P_BUDGET_TEST/.boss/state.json")"
check_eq "budget test: two gates before first pause" "2" "$(cat "$STUB/test-gate-count")"
check_contains "budget test: journal names limit" "budget pause for budget-test: test-fix window 1/1 exhausted; effective limit max_apply_fix_rounds=1" "$(cat "$P_BUDGET_TEST/.boss/journal.md")"
# Non-resume restart with an open request does no work at all.
budget_req_id="$(jq -r '.pending_request.id // empty' "$P_BUDGET_TEST/.boss/state.json")"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_BUDGET_TEST" --once --json)"
check_eq "budget test: plain run returns pending_operator_request" "pending_operator_request" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "budget test: plain run keeps request id" "$budget_req_id" "$(printf '%s' "$out" | jq -r '.pending_request.id')"
check_eq "budget test: plain run re-gated not once" "2" "$(cat "$STUB/test-gate-count")"
check_eq "budget test: plain run keeps counter" "1" "$(jq -r '.apply_fix_rounds' "$P_BUDGET_TEST/.boss/state.json")"
# Explicit resume starts a fresh window, dispatches stored failure directly and
# hard-stops again when the fresh window is exhausted.
out="$(HERDR_NEVER_FIX=1 run_boss resume --project "$P_BUDGET_TEST" --once --json)"
check_eq "budget test: fresh window stops again" "tests_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "budget test: resume skipped gate before fix" "3" "$(cat "$STUB/test-gate-count")"
check_contains "budget test: resume journal" "resuming stored test failure for budget-test; sending fix prompt without re-running the gate" "$(cat "$P_BUDGET_TEST/.boss/journal.md")"
check_eq "budget test: default resume records source resume" "resume" "$(jq -r '.last_request.answer.source // empty' "$P_BUDGET_TEST/.boss/state.json")"
check_eq "budget test: default resume choice continue" "continue" "$(jq -r '.last_request.answer.choice // empty' "$P_BUDGET_TEST/.boss/state.json")"
check_eq "budget test: new request has new id" "true" "$([ "$(jq -r '.pending_request.id // empty' "$P_BUDGET_TEST/.boss/state.json")" != "$budget_req_id" ] && echo true || echo false)"
# The next explicit resume sends the stored failure, the fix works and the loop
# advances to commit/archive.
out="$(run_boss resume --project "$P_BUDGET_TEST" --once --json)"
check_eq "budget test: successful resume archives" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "budget test: total gates after successful resume" "4" "$(cat "$STUB/test-gate-count")"
job_budget_journal="$(cat "$P_BUDGET_TEST/.boss/journal.md")"
check_contains "budget test: successful resume journal" "resuming stored test failure for budget-test" "$job_budget_journal"

# 4.1: a green gate resets the fix counter so a later failure gets a full budget.
new_stub_state reset-door
P_RESET="$TMP/proj-budget-reset"
make_project "$P_RESET" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5' $'[roles]\nplan = "codex"\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
cat >"$STUB/gate-reset.sh" <<EOF
#!/usr/bin/env bash
count_file="$STUB/reset-gate-count"
n=0
[ -f "\$count_file" ] && n="\$(cat "\$count_file")"
n=\$((n + 1))
printf '%s\n' "\$n" >"\$count_file"
if [ "\$n" -eq 2 ] || [ "\$n" -eq 4 ]; then echo "2 passed, 0 failed"; exit 0; fi
echo "1 passed, 1 failed"
exit 1
EOF
chmod +x "$STUB/gate-reset.sh"
sed -i "s|^command = .*|command = \"$STUB/gate-reset.sh\"|" "$P_RESET/boss.toml"
printf -- '- [ ] reset-one — pending\n' >"$P_RESET/openspec/queue.md"
out="$(HERDR_REVIEW_FINDINGS=1 BOSS_CLAUDE_PROJECTS_DIR="$STUB/claude-missing" \
  run_boss run --project "$P_RESET" --once --json)"
check_eq "budget reset: green gate resets fix counter" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
reset_journal="$(cat "$P_RESET/.boss/journal.md")"
check_eq "budget reset: test-fix prompt sent twice" "2" "$(grep -c 'returning fail test gate for reset-one' "$P_RESET/.boss/journal.md" || true)"
check_eq "budget reset: second window starts at round 1" "2" "$(grep -c 'returning fail test gate for reset-one to the apply worker (round 1/1)' "$P_RESET/.boss/journal.md" || true)"
check_contains "budget reset: final gate passed" "test gate for reset-one: pass" "$reset_journal"

# 4.2/4.3: review limit retains findings, explicit resume dispatches stored
# findings without re-reviewing, and a fresh window reaching the limit stops again.
new_stub_state review-resume
P_REV="$TMP/proj-review-resume"
make_project "$P_REV" $'[limits]\nmax_apply_fix_rounds = 3\nmax_review_rounds = 1' $'[roles]\nplan = "codex"\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_REV/boss.toml"
mkdir -p "$STUB/claude"
printf '{"type":"assistant","sessionId":"ses-stub","message":{"model":"claude-opus-5-5"}}\n' >"$STUB/claude/ses-stub.jsonl"
printf -- '- [ ] review-resume — pending\n' >"$P_REV/openspec/queue.md"
out="$(HERDR_REVIEW_FINDINGS=1 HERDR_REVIEW_FINDINGS_COUNT=2 BOSS_CLAUDE_PROJECTS_DIR="$STUB/claude" \
  run_boss run --project "$P_REV" --once --json)"
check_eq "review budget: pause at review limit" "review_findings" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "review budget: findings retained" "Fix the review bug" "$(printf '%s' "$out" | jq -r '.last_result.findings[0]')"
check_eq "review budget: window counter and limit" "1/1" "$(printf '%s' "$out" | jq -r '"\(.last_result.window_round)/\(.last_result.limit)"')"
check_eq "review budget: pending findings stored" "review_findings" "$(jq -r '.pending_fix.kind // empty' "$P_REV/.boss/state.json")"
check_contains "review budget: journal names limit" "budget pause for review-resume: review window 1/1 exhausted; effective limit max_review_rounds=1" "$(cat "$P_REV/.boss/journal.md")"
check_eq "review budget: one review before resume" "1" "$(grep -c '^review$' "$HERDR_STUB_LOG" || true)"
out="$(HERDR_REVIEW_FINDINGS=1 HERDR_REVIEW_FINDINGS_COUNT=2 BOSS_CLAUDE_PROJECTS_DIR="$STUB/claude" \
  run_boss resume --project "$P_REV" --once --json)"
check_eq "review budget: fresh window reaches limit again" "review_findings" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "review budget: resume did not re-review same commit" "2" "$(grep -c '^review$' "$HERDR_STUB_LOG" || true)"
check_eq "review budget: review fix prompt sent on resume" "1" "$(grep -c '^review-fix$' "$HERDR_STUB_LOG" || true)"
check_contains "review budget: resume journal" "resuming stored review findings for review-resume; sending fix prompt without re-reviewing the commit" "$(cat "$P_REV/.boss/journal.md")"
check_eq "review budget: monotonic round vs window" "2" "$(jq -r '.last_review.round' "$P_REV/.boss/state.json")"
check_eq "review budget: distinct window count after reset" "1" "$(jq -r '.last_review.window_round' "$P_REV/.boss/state.json")"
out="$(BOSS_CLAUDE_PROJECTS_DIR="$STUB/claude" run_boss resume --project "$P_REV" --once --json)"
check_eq "review budget: clean review archives" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"

# Repeated manual review of the same commit does not increase the window count.
new_stub_state review-same-sha
P_RSHA="$TMP/proj-review-same-sha"
make_project "$P_RSHA" "" $'[roles]\nplan = "codex"\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_RSHA/boss.toml"
printf 'seed\n' >"$P_RSHA/src.txt"
git -C "$P_RSHA" add src.txt
git -C "$P_RSHA" commit -qm "seed"
seed_change "$P_RSHA" "same-sha"
git -C "$P_RSHA" add openspec/changes/same-sha
git -C "$P_RSHA" commit -qm "seed change"
run_boss review start same-sha --project "$P_RSHA" >/dev/null
run_boss review start same-sha --project "$P_RSHA" >/dev/null
check_eq "review budget: same commit window count stays one" "1" "$(jq -r '(.review_window_shas // []) | unique | length' "$P_RSHA/.boss/state.json")"
check_eq "review budget: same commit last window round stays one" "1" "$(jq -r '.last_review.window_round' "$P_RSHA/.boss/state.json")"
check_eq "review budget: monotonic review round increments" "2" "$(jq -r '.last_review.round' "$P_RSHA/.boss/state.json")"

# 25. Operator requests: state shape, tailored choices, every actionable stop,
# non-actionable states and read-only status/request views.
new_stub_state operator-requests
P_OR_T="$TMP/proj-or-tests-failed"
make_project "$P_OR_T" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
sed -i 's|^command = .*|command = "echo 1 passed, 1 failed; exit 1"|' "$P_OR_T/boss.toml"
printf -- '- [ ] or-tests — pending\n' >"$P_OR_T/openspec/queue.md"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_OR_T" --once --json 2>"$STUB/or-tests.err")"
or_req="$(jq -c '.pending_request // null' "$P_OR_T/.boss/state.json")"
or_req_id="$(printf '%s' "$or_req" | jq -r '.id // empty')"
check_eq "or tests: outcome" "tests_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or tests: run pending request id" "$or_req_id" "$(printf '%s' "$out" | jq -r '.pending_request.id // empty')"
check_eq "or tests: id stable prefix" "req-1-" "$(printf '%s' "$or_req_id" | cut -d- -f1-2)-"
check_eq "or tests: status pending" "pending" "$(printf '%s' "$or_req" | jq -r '.status')"
check_eq "or tests: kind" "tests_failed" "$(printf '%s' "$or_req" | jq -r '.kind')"
check_eq "or tests: change" "or-tests" "$(printf '%s' "$or_req" | jq -r '.change')"
check_eq "or tests: phase" "test" "$(printf '%s' "$or_req" | jq -r '.phase')"
check_eq "or tests: reason present" "true" "$(printf '%s' "$or_req" | jq -r '(.reason // "") | length > 0')"
check_eq "or tests: choices budget" "continue,continue-extra,inspect" "$(printf '%s' "$or_req" | jq -r '[.choices[].id] | join(",")')"
check_eq "or tests: continue-extra requires rounds" "true" "$(printf '%s' "$or_req" | jq -r '.choices[] | select(.id=="continue-extra") | .requires_extra_rounds')"
check_eq "or tests: choice descriptions present" "true" "$(printf '%s' "$or_req" | jq -r 'all(.choices[]; ((.description // "") | length > 0) and ((.command // "") | length > 0))')"
check_eq "or tests: answer command names id" "true" "$(printf '%s' "$or_req" | jq -r --arg id "$or_req_id" '.answer_command | contains("boss answer " + $id)')"
check_eq "or tests: resume command" "boss resume" "$(printf '%s' "$or_req" | jq -r '.resume_command')"
check_contains "or tests: consumes with resume" "boss resume" "$(printf '%s' "$or_req" | jq -r '.consumes_with')"
check_eq "or tests: budget context" "test_fix|1|1|1|0|tests_failed" "$(printf '%s' "$or_req" | jq -r '"\(.context.budget_kind)|\(.context.counter)|\(.context.configured_limit)|\(.context.effective_limit)|\(.context.extra_rounds)|\(.context.pending_fix_kind)"')"
check_eq "or tests: pending_fix stored" "tests_failed" "$(jq -r '.pending_fix.kind // empty' "$P_OR_T/.boss/state.json")"
check_eq "or tests: answer field null" "null" "$(jq -r '.answer // "null"' "$P_OR_T/.boss/state.json" | jq -r 'type')"
# Readable run notice on stderr.
or_err="$(cat "$STUB/or-tests.err")"
check_contains "or tests: run notice id" "$or_req_id" "$or_err"
check_contains "or tests: run notice kind" "tests_failed" "$or_err"
check_contains "or tests: run notice choices" "continue-extra --extra-rounds <n>" "$or_err"
check_contains "or tests: run notice answer" "boss answer $or_req_id" "$or_err"
check_contains "or tests: run notice resume" "boss resume" "$or_err"
check_contains "or tests: run notice base/effective" "base limits: max_apply_fix_rounds=1" "$or_err"
check_contains "or tests: run notice effective limits" "effective limits: max_apply_fix_rounds=1" "$or_err"
# Journal creation line carries all request visibility fields.
or_journal="$(cat "$P_OR_T/.boss/journal.md")"
check_contains "or tests: journal created id" "operator request $or_req_id created" "$or_journal"
check_contains "or tests: journal kind" "kind=tests_failed" "$or_journal"
check_contains "or tests: journal reason" "reason=after the test gate stayed red for or-tests" "$or_journal"
check_contains "or tests: journal choices" "choices: continue, continue-extra --extra-rounds <n>, inspect" "$or_journal"
check_contains "or tests: journal answer command" "answer: boss answer $or_req_id <choice> [--extra-rounds <n>]" "$or_journal"
check_contains "or tests: journal resume command" "resume: boss resume consumes the recorded answer" "$or_journal"
check_contains "or tests: journal base limits" "base limits max_apply_fix_rounds=1" "$or_journal"
check_contains "or tests: journal effective limits" "effective limits max_apply_fix_rounds=1" "$or_journal"
# Read-only status/request views expose the request, limits and no duplicates.
or_state_hash="$(sha256sum "$P_OR_T/.boss/state.json" | cut -d' ' -f1)"
or_journal_hash="$(sha256sum "$P_OR_T/.boss/journal.md" | cut -d' ' -f1)"
or_status="$(run_boss status --project "$P_OR_T" --json)"
or_status2="$(run_boss status --project "$P_OR_T" --json)"
or_req_view="$(run_boss request --project "$P_OR_T" --json)"
or_req_text="$(run_boss request --project "$P_OR_T")"
or_status_text="$(run_boss status --project "$P_OR_T")"
check_eq "or tests: status json pending id" "$or_req_id" "$(printf '%s' "$or_status" | jq -r '.pending_request.id')"
check_eq "or tests: status json effective limits" "1/5" "$(printf '%s' "$or_status" | jq -r '"\(.effective_limits.max_apply_fix_rounds)/\(.effective_limits.max_review_rounds)"')"
check_eq "or tests: status json budget overrides object" "true" "$(printf '%s' "$or_status" | jq -r '(.budget_overrides | type) == "object"')"
check_eq "or tests: status json repeated same id" "$or_req_id" "$(printf '%s' "$or_status2" | jq -r '.pending_request.id')"
check_eq "or tests: request json pending id" "$or_req_id" "$(printf '%s' "$or_req_view" | jq -r '.pending_request.id')"
check_eq "or tests: request json choices" "continue,continue-extra,inspect" "$(printf '%s' "$or_req_view" | jq -r '[.pending_request.choices[].id] | join(",")')"
check_contains "or tests: request text id" "operator request: $or_req_id" "$or_req_text"
check_contains "or tests: request text kind" "kind: tests_failed" "$or_req_text"
check_contains "or tests: request text reason" "reason: after the test gate stayed red for or-tests" "$or_req_text"
check_contains "or tests: request text choice continue" "command: boss answer $or_req_id continue" "$or_req_text"
check_contains "or tests: request text choice extra" "boss answer $or_req_id continue-extra --extra-rounds <n>" "$or_req_text"
check_contains "or tests: request text choice inspect" "boss answer $or_req_id inspect" "$or_req_text"
check_contains "or tests: request text resume" "resume command: boss resume" "$or_req_text"
check_contains "or tests: request text base limits" "limits: max_apply_fix_rounds=1 max_review_rounds=5" "$or_req_text"
check_contains "or tests: request text effective limits" "effective limits: max_apply_fix_rounds=1 max_review_rounds=5" "$or_req_text"
check_contains "or tests: status text request id" "operator request: $or_req_id" "$or_status_text"
check_contains "or tests: status text kinds reason" "operator request kind: tests_failed" "$or_status_text"
check_contains "or tests: status text reason" "operator request reason: after the test gate stayed red for or-tests" "$or_status_text"
check_contains "or tests: status text choices" "operator request choices: continue, continue-extra --extra-rounds <n>, inspect" "$or_status_text"
check_contains "or tests: status text answer command" "operator request answer: boss answer $or_req_id <choice> [--extra-rounds <n>]" "$or_status_text"
check_contains "or tests: status text resume command" "operator request resume: boss resume" "$or_status_text"
check_contains "or tests: status text base/effective" "effective limits: max_apply_fix_rounds=1 max_review_rounds=5" "$or_status_text"
check_eq "or tests: read-only state unchanged" "$or_state_hash" "$(sha256sum "$P_OR_T/.boss/state.json" | cut -d' ' -f1)"
check_eq "or tests: read-only journal unchanged" "$or_journal_hash" "$(sha256sum "$P_OR_T/.boss/journal.md" | cut -d' ' -f1)"
check_eq "or tests: no duplicate created lines" "1" "$(grep -c "operator request $or_req_id created" "$P_OR_T/.boss/journal.md" || true)"
or_help="$(run_boss --help 2>&1)"
check_contains "or tests: help request verb" "boss request [--project <path>] [--json]" "$or_help"
check_contains "or tests: help answer verb" "boss answer <id> <choice> [--extra-rounds <n>]" "$or_help"

# Review budget request.
P_OR_R="$TMP/proj-or-review"
make_project "$P_OR_R" $'[limits]\nmax_apply_fix_rounds = 3\nmax_review_rounds = 1' $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_OR_R/boss.toml"
mkdir -p "$STUB/or-claude-req"
printf '{"type":"assistant","sessionId":"ses-stub","message":{"model":"claude-opus-5-5"}}\n' >"$STUB/or-claude-req/ses-stub.jsonl"
printf -- '- [ ] or-review — pending\n' >"$P_OR_R/openspec/queue.md"
rm -f "$STUB/review-count"
out="$(HERDR_REVIEW_FINDINGS=1 BOSS_CLAUDE_PROJECTS_DIR="$STUB/or-claude-req" run_boss run --project "$P_OR_R" --once --json)"
or_r_req="$(jq -c '.pending_request // null' "$P_OR_R/.boss/state.json")"
check_eq "or review: outcome" "review_findings" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or review: request kind" "review_findings" "$(printf '%s' "$or_r_req" | jq -r '.kind')"
check_eq "or review: choices" "continue,continue-extra,inspect" "$(printf '%s' "$or_r_req" | jq -r '[.choices[].id] | join(",")')"
check_eq "or review: context" "review|1|1|1|review_findings" "$(printf '%s' "$or_r_req" | jq -r '"\(.context.budget_kind)|\(.context.counter)|\(.context.configured_limit)|\(.context.effective_limit)|\(.context.pending_fix_kind)"')"
check_eq "or review: reviewed sha in context" "true" "$(printf '%s' "$or_r_req" | jq -r '(.context.reviewed_sha // "") | length > 0')"
check_eq "or review: pending fix kind" "review_findings" "$(jq -r '.pending_fix.kind // empty' "$P_OR_R/.boss/state.json")"

# Prompt failure request.
P_OR_P="$TMP/proj-or-prompt-failed"
make_project "$P_OR_P" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_OR_P/boss.toml"
seed_change "$P_OR_P" "or-prompt"
git -C "$P_OR_P" add openspec/changes/or-prompt
git -C "$P_OR_P" commit -qm "seed or-prompt"
seed_quota_active_state "$P_OR_P" "or-prompt" apply
out="$(HERDR_STUB_PROMPT_ERROR=agent_prompt_stalled HERDR_STUB_PROMPT_ERROR_FILE="$P_OR_P/partial.txt" \
  BOSS_AGENT_PROMPT_GRACE_MS=50 run_boss run --project "$P_OR_P" --once --json)"
or_p_req="$(jq -c '.pending_request // null' "$P_OR_P/.boss/state.json")"
check_eq "or prompt: outcome" "prompt_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or prompt: request kind" "prompt_failed" "$(printf '%s' "$or_p_req" | jq -r '.kind')"
check_eq "or prompt: choices" "retry,inspect" "$(printf '%s' "$or_p_req" | jq -r '[.choices[].id] | join(",")')"
check_eq "or prompt: context phase/operation" "apply|apply" "$(printf '%s' "$or_p_req" | jq -r '"\(.context.phase)|\(.context.operation)"')"
check_contains "or prompt: retry description" "prompt delivery or harness failure" "$(printf '%s' "$or_p_req" | jq -r '.choices[] | select(.id=="retry") | .description')"

# Worker settle unavailable request (OpenCode session unresolved).
P_OR_U="$TMP/proj-or-settle-unavailable"
make_project "$P_OR_U" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_OR_U/boss.toml"
printf -- '- [ ] or-unres — pending\n' >"$P_OR_U/openspec/queue.md"
out="$(BOSS_OPENCODE_SESSION_WAIT_MS=0 OPENCODE_STUB_SESSION_WAIT_MARKER=1 \
  run_boss run --project "$P_OR_U" --once --json)"
or_u_req="$(jq -c '.pending_request // null' "$P_OR_U/.boss/state.json")"
check_eq "or settle unavailable: outcome" "worker_settle_unavailable" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or settle unavailable: request kind" "worker_settle_unavailable" "$(printf '%s' "$or_u_req" | jq -r '.kind')"
check_eq "or settle unavailable: choices" "retry,inspect" "$(printf '%s' "$or_u_req" | jq -r '[.choices[].id] | join(",")')"
check_eq "or settle unavailable: context" "worker_settle_unavailable|explore" "$(printf '%s' "$or_u_req" | jq -r '"\(.context.status)|\(.context.phase)"')"

# Worker settle timeout request (OpenCode session stays busy past the timeout).
P_OR_WT="$TMP/proj-or-settle-timeout"
make_project "$P_OR_WT" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_OR_WT/boss.toml"
printf -- '- [ ] or-wt — pending\n' >"$P_OR_WT/openspec/queue.md"
cat >"$STUB/or-busy-api.sh" <<EOF
#!/usr/bin/env bash
now="\$(date +%s%3N)"
if [ ! -f "$STUB/or-busy-prompt" ]; then
  printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "\$OPENCODE_STUB_SESSION_ID" "\$now" "\$now"
  exit 0
fi
printf '{"data":{"id":"%s","time":{"busy":%s,"idle":0}}}\n' "\$OPENCODE_STUB_SESSION_ID" "\$now"
EOF
chmod +x "$STUB/or-busy-api.sh"
out="$(BOSS_OPENCODE_SESSION_WAIT_MS=200 BOSS_AGENT_SETTLE_TIMEOUT_MS=100 \
  HERDR_STUB_LAST_PROMPT_FILE="$STUB/or-busy-prompt" \
  HERDR_STUB_START_MARKER="$STUB/or-busy-started" \
  OPENCODE_STUB_SESSION_ID=ses-or-busy OPENCODE_STUB_SESSION_MARKER="$STUB/or-busy-started" \
  OPENCODE_STUB_API_SCRIPT="$STUB/or-busy-api.sh" \
  run_boss run --project "$P_OR_WT" --once --json)"
or_wt_req="$(jq -c '.pending_request // null' "$P_OR_WT/.boss/state.json")"
check_eq "or settle timeout: outcome" "worker_settle_timeout" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or settle timeout: request kind" "worker_settle_timeout" "$(printf '%s' "$or_wt_req" | jq -r '.kind')"
check_eq "or settle timeout: choices" "retry,inspect" "$(printf '%s' "$or_wt_req" | jq -r '[.choices[].id] | join(",")')"
check_eq "or settle timeout: context" "worker_settle_timeout|explore" "$(printf '%s' "$or_wt_req" | jq -r '"\(.context.status)|\(.context.phase)"')"

# Stalled Codex prompt with a session model switch (the low-quota nudge case).
new_stub_state codex-prompt-drift
P_CD="$TMP/proj-codex-prompt-drift"
make_project "$P_CD" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "codex"\nboss = "opencode"'
seed_change "$P_CD" "drift-review"
git -C "$P_CD" add openspec/changes/drift-review
git -C "$P_CD" commit -qm "seed drift-review"
seed_quota_active_state "$P_CD" "drift-review" review
mkdir -p "$STUB/codex-drift/2026/12/20"
cat >"$STUB/codex-drift/2026/12/20/rollout-ses-drift-review.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"ses-drift-review"}}
{"type":"turn_context","payload":{"model":"gpt-6.2-sol","reasoning_effort":"high"}}
{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-6-luna","reasoning_effort":"medium"}}}
EOF
printf 'Switch to gpt-6-luna for lower credit usage?\nModel changed to gpt-6-luna high\n' >"$STUB/drift-pane.txt"
out="$(HERDR_STUB_PROMPT_ERROR=agent_prompt_stalled HERDR_STUB_SESSION_ID=ses-drift-review \
  BOSS_CODEX_SESSIONS_DIR="$STUB/codex-drift" HERDR_STUB_PANE_FILE="$STUB/drift-pane.txt" \
  BOSS_AGENT_PROMPT_GRACE_MS=50 run_boss run --project "$P_CD" --once --json)"
cd_req="$(jq -c '.pending_request // null' "$P_CD/.boss/state.json")"
check_eq "codex drift: outcome" "model_mismatch" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "codex drift: request kind" "model_mismatch" "$(printf '%s' "$cd_req" | jq -r '.kind')"
check_eq "codex drift: choices" "retry,inspect" "$(printf '%s' "$cd_req" | jq -r '[.choices[].id] | join(",")')"
check_eq "codex drift: declared model" "gpt-6.2-sol" "$(printf '%s' "$cd_req" | jq -r '.context.model.declared // empty')"
check_eq "codex drift: actual model" "gpt-6-luna" "$(printf '%s' "$cd_req" | jq -r '.context.model.actual // empty')"
check_eq "codex drift: delivery error" "agent_prompt_stalled" "$(printf '%s' "$cd_req" | jq -r '.context.prompt_failure.delivery_error // empty')"
check_contains "codex drift: pane evidence" "Switch to gpt-6-luna" "$(printf '%s' "$cd_req" | jq -r '.context.prompt_failure.pane_tail // empty')"
check_eq "codex drift: single prompt" "1" "$(grep -c '^agent prompt ' "$HERDR_STUB_LOG" || true)"
check_eq "codex drift: active change preserved" "drift-review" "$(jq -r '.active_change' "$P_CD/.boss/state.json")"
check_eq "codex drift: phase preserved" "review" "$(jq -r '.phase' "$P_CD/.boss/state.json")"
check_contains "codex drift: journal names declared/actual" "model changed from gpt-6.2-sol to gpt-6-luna" "$(cat "$P_CD/.boss/journal.md")"

# Stalled Codex prompt with a matching model stays prompt_failed.
new_stub_state codex-prompt-nodrift
P_CN="$TMP/proj-codex-prompt-nodrift"
make_project "$P_CN" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "codex"\nboss = "opencode"'
seed_change "$P_CN" "nodrift-review"
git -C "$P_CN" add openspec/changes/nodrift-review
git -C "$P_CN" commit -qm "seed nodrift-review"
seed_quota_active_state "$P_CN" "nodrift-review" review
mkdir -p "$STUB/codex-nodrift/2026/12/20"
cat >"$STUB/codex-nodrift/2026/12/20/rollout-ses-codex-nodrift.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"ses-codex-nodrift"}}
{"type":"turn_context","payload":{"model":"gpt-6.2-sol","reasoning_effort":"high"}}
EOF
out="$(HERDR_STUB_PROMPT_ERROR=agent_prompt_stalled HERDR_STUB_SESSION_ID=ses-codex-nodrift \
  BOSS_CODEX_SESSIONS_DIR="$STUB/codex-nodrift" BOSS_AGENT_PROMPT_GRACE_MS=50 \
  run_boss run --project "$P_CN" --once --json)"
cn_req="$(jq -c '.pending_request // null' "$P_CN/.boss/state.json")"
check_eq "codex no-drift: outcome" "prompt_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "codex no-drift: request kind" "prompt_failed" "$(printf '%s' "$cn_req" | jq -r '.kind')"
check_eq "codex no-drift: single prompt" "1" "$(grep -c '^agent prompt ' "$HERDR_STUB_LOG" || true)"
check_not_contains "codex no-drift: no model mismatch" "model_mismatch" "$(cat "$P_CN/.boss/journal.md")"

# Stalled Codex prompt with an unreadable session record stays prompt_failed.
new_stub_state codex-prompt-unverifiable
P_CU="$TMP/proj-codex-prompt-unverifiable"
make_project "$P_CU" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "codex"\nboss = "opencode"'
seed_change "$P_CU" "unverifiable-review"
git -C "$P_CU" add openspec/changes/unverifiable-review
git -C "$P_CU" commit -qm "seed unverifiable-review"
seed_quota_active_state "$P_CU" "unverifiable-review" review
mkdir -p "$STUB/codex-unverifiable"
out="$(HERDR_STUB_PROMPT_ERROR=timeout HERDR_STUB_SESSION_ID=ses-unknown-codex \
  BOSS_CODEX_SESSIONS_DIR="$STUB/codex-unverifiable" BOSS_AGENT_PROMPT_GRACE_MS=50 \
  run_boss run --project "$P_CU" --once --json)"
cu_req="$(jq -c '.pending_request // null' "$P_CU/.boss/state.json")"
check_eq "codex unverifiable: outcome" "prompt_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "codex unverifiable: request kind" "prompt_failed" "$(printf '%s' "$cu_req" | jq -r '.kind')"
check_eq "codex unverifiable: single prompt" "1" "$(grep -c '^agent prompt ' "$HERDR_STUB_LOG" || true)"
check_not_contains "codex unverifiable: no model mismatch" "model_mismatch" "$(cat "$P_CU/.boss/journal.md")"

# Model mismatch request.
P_OR_MM="$TMP/proj-or-model-mismatch"
make_project "$P_OR_MM" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_OR_MM/boss.toml"
printf -- '- [ ] or-mm — pending\n' >"$P_OR_MM/openspec/queue.md"
mkdir -p "$STUB/codex-or/2026/12/18"
cat >"$STUB/codex-or/2026/12/18/rollout-ses-or-mm.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"ses-or-mm"}}
{"type":"turn_context","payload":{"model":"other-model","reasoning_effort":"low"}}
EOF
out="$(BOSS_CODEX_SESSIONS_DIR="$STUB/codex-or" HERDR_STUB_SESSION_ID=ses-or-mm \
  run_boss run --project "$P_OR_MM" --once --json)"
or_mm_req="$(jq -c '.pending_request // null' "$P_OR_MM/.boss/state.json")"
check_eq "or model mismatch: outcome" "model_mismatch" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or model mismatch: request kind" "model_mismatch" "$(printf '%s' "$or_mm_req" | jq -r '.kind')"
check_eq "or model mismatch: choices" "retry,inspect" "$(printf '%s' "$or_mm_req" | jq -r '[.choices[].id] | join(",")')"
check_eq "or model mismatch: context actual" "other-model" "$(printf '%s' "$or_mm_req" | jq -r '.context.model.actual // .context.model.expected // empty')"
check_contains "or model mismatch: retry description" "model or runner mismatch" "$(printf '%s' "$or_mm_req" | jq -r '.choices[] | select(.id=="retry") | .description')"

# Dirty workspace request with paths context.
P_OR_D="$TMP/proj-or-dirty"
make_project "$P_OR_D"
printf -- '- [ ] or-dirty — pending\n' >"$P_OR_D/openspec/queue.md"
printf 'dirty\n' >"$P_OR_D/dirty-file.txt"
out="$(run_boss run --project "$P_OR_D" --once --json)"
or_d_req="$(jq -c '.pending_request // null' "$P_OR_D/.boss/state.json")"
check_eq "or dirty: outcome" "dirty_workspace" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or dirty: request kind" "dirty_workspace" "$(printf '%s' "$or_d_req" | jq -r '.kind')"
check_eq "or dirty: choices" "retry,inspect" "$(printf '%s' "$or_d_req" | jq -r '[.choices[].id] | join(",")')"
check_eq "or dirty: paths context" "true" "$(printf '%s' "$or_d_req" | jq -r '(.context.paths // []) | index("dirty-file.txt") != null')"
check_contains "or dirty: retry description names path" "dirty-file.txt" "$(printf '%s' "$or_d_req" | jq -r '.choices[] | select(.id=="retry") | .description')"

# Snapshot error request.
P_OR_S="$TMP/proj-or-snapshot"
make_project "$P_OR_S"
printf -- '- [ ] or-snap — pending\n' >"$P_OR_S/openspec/queue.md"
FAILGIT_OR="$STUB/failgit-or"
mkdir -p "$FAILGIT_OR"
cat >"$FAILGIT_OR/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = "status" ]; then
    printf 'simulated or snapshot failure\\n' >&2
    exit 1
  fi
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$FAILGIT_OR/git"
out="$(env PATH="$FAILGIT_OR:$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  bash "$ROOT/runtime/bin/boss" run --project "$P_OR_S" --once --json)"
or_s_req="$(jq -c '.pending_request // null' "$P_OR_S/.boss/state.json")"
check_eq "or snapshot: outcome" "snapshot_error" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or snapshot: request kind" "snapshot_error" "$(printf '%s' "$or_s_req" | jq -r '.kind')"
check_eq "or snapshot: error context" "true" "$(printf '%s' "$or_s_req" | jq -r '(.context.error // "") | contains("simulated or snapshot failure")')"
check_eq "or snapshot: choices" "retry,inspect" "$(printf '%s' "$or_s_req" | jq -r '[.choices[].id] | join(",")')"

# Archive failure request.
P_OR_A="$TMP/proj-or-archive"
make_project "$P_OR_A"
printf -- '- [ ] or-arch — pending\n' >"$P_OR_A/openspec/queue.md"
out="$(OPENSPEC_STUB_ARCHIVE_FAIL=1 run_boss run --project "$P_OR_A" --once --json)"
or_a_req="$(jq -c '.pending_request // null' "$P_OR_A/.boss/state.json")"
check_eq "or archive: outcome" "archive_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or archive: request kind" "archive_failed" "$(printf '%s' "$or_a_req" | jq -r '.kind')"
check_eq "or archive: error context" "true" "$(printf '%s' "$or_a_req" | jq -r '(.context.error // "") | contains("archive validation failed")')"
check_eq "or archive: choices" "retry,inspect" "$(printf '%s' "$or_a_req" | jq -r '[.choices[].id] | join(",")')"
check_contains "or archive: retry description" "archive error" "$(printf '%s' "$or_a_req" | jq -r '.choices[] | select(.id=="retry") | .description')"

# Missing artifacts request.
P_OR_AR="$TMP/proj-or-artifacts"
make_project "$P_OR_AR"
printf -- '- [ ] or-art — pending\n' >"$P_OR_AR/openspec/queue.md"
out="$(HERDR_NO_DESIGN=1 run_boss run --project "$P_OR_AR" --once --json)"
or_ar_req="$(jq -c '.pending_request // null' "$P_OR_AR/.boss/state.json")"
check_eq "or artifacts: outcome" "artifacts_missing" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or artifacts: request kind" "artifacts_missing" "$(printf '%s' "$or_ar_req" | jq -r '.kind')"
check_eq "or artifacts: design missing context" "false" "$(printf '%s' "$or_ar_req" | jq -r '.context.artifacts.design')"
check_eq "or artifacts: choices" "retry,inspect" "$(printf '%s' "$or_ar_req" | jq -r '[.choices[].id] | join(",")')"
check_contains "or artifacts: retry description" "missing change artifacts" "$(printf '%s' "$or_ar_req" | jq -r '.choices[] | select(.id=="retry") | .description')"

# Review unverifiable request.
P_OR_RU="$TMP/proj-or-review-unverifiable"
make_project "$P_OR_RU" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_OR_RU/boss.toml"
mkdir -p "$STUB/or-claude-ru"
printf '{"type":"assistant","sessionId":"ses-stub","message":{"model":"claude-opus-5-5"}}\n' >"$STUB/or-claude-ru/ses-stub.jsonl"
printf -- '- [ ] or-ru — pending\n' >"$P_OR_RU/openspec/queue.md"
rm -f "$STUB/review-count"
out="$(HERDR_NO_VERDICT=1 BOSS_CLAUDE_PROJECTS_DIR="$STUB/or-claude-ru" run_boss run --project "$P_OR_RU" --once --json)"
or_ru_req="$(jq -c '.pending_request // null' "$P_OR_RU/.boss/state.json")"
check_eq "or review unverifiable: outcome" "review_unverifiable" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or review unverifiable: request kind" "review_unverifiable" "$(printf '%s' "$or_ru_req" | jq -r '.kind')"
check_eq "or review unverifiable: choices" "retry,inspect" "$(printf '%s' "$or_ru_req" | jq -r '[.choices[].id] | join(",")')"
check_eq "or review unverifiable: verdict context" "missing" "$(printf '%s' "$or_ru_req" | jq -r '.context.verdict')"
check_contains "or review unverifiable: retry description" "review verdict" "$(printf '%s' "$or_ru_req" | jq -r '.choices[] | select(.id=="retry") | .description')"

# Non-actionable no-next-change state creates no request.
P_OR_NONE="$TMP/proj-or-none"
make_project "$P_OR_NONE"
or_none_out="$(run_boss run --project "$P_OR_NONE" --once --json)"
check_eq "or none: outcome" "no_next_change" "$(printf '%s' "$or_none_out" | jq -r '.outcome')"
check_eq "or none: no pending request" "null" "$(jq -r '.pending_request // "null"' "$P_OR_NONE/.boss/state.json")"
check_eq "or none: request view null" "null" "$(run_boss request --project "$P_OR_NONE" --json | jq -r '.pending_request // "null"')"
check_eq "or none: no request journal" "0" "$(grep -c 'operator request ' "$P_OR_NONE/.boss/journal.md" || true)"

# 26. Operator request answer CLI: validation, atomic rejection, idempotency.
new_stub_state operator-answer
P_ANS_NONE="$TMP/proj-ans-none"
make_project "$P_ANS_NONE"
err="$(run_boss_fail answer req-x continue --project "$P_ANS_NONE" --json 2>&1)"; rc=$?
check_eq "or answer: no pending rejected" "1" "$rc"
check_contains "or answer: no_pending_request" "no_pending_request" "$err"
check_eq "or answer: no pending state not invented" "absent" "$([ -e "$P_ANS_NONE/.boss/state.json" ] && echo present || echo absent)"

P_ANS="$TMP/proj-ans-budget"
make_project "$P_ANS" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
cat >"$STUB/ans-gate.sh" <<EOF
#!/usr/bin/env bash
count_file="$STUB/ans-gate-count"
n=0; [ -f "\$count_file" ] && n="\$(cat "\$count_file")"
n=\$((n + 1)); printf '%s\n' "\$n" >"\$count_file"
echo "1 passed, 1 failed"; exit 1
EOF
chmod +x "$STUB/ans-gate.sh"
sed -i "s|^command = .*|command = \"$STUB/ans-gate.sh\"|" "$P_ANS/boss.toml"
printf -- '- [ ] ans-budget — pending\n' >"$P_ANS/openspec/queue.md"
ans_cfg_hash="$(sha256sum "$P_ANS/boss.toml" | cut -d' ' -f1)"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_ANS" --once --json)"
ans_id="$(jq -r '.pending_request.id // empty' "$P_ANS/.boss/state.json")"
ans_hash="$(sha256sum "$P_ANS/.boss/state.json" | cut -d' ' -f1)"
ans_gates="$(cat "$STUB/ans-gate-count")"
ans_herdr="$(wc -l <"$HERDR_STUB_LOG" | tr -d ' ')"
check_eq "or answer: request created" "tests_failed" "$(jq -r '.pending_request.kind' "$P_ANS/.boss/state.json")"
for spec in \
  "wrong:req-deadbeef continue:request_not_found" \
  "bogus:$ans_id bogus:invalid_request_choice" \
  "unsupported:$ans_id retry:invalid_request_choice" \
  "extra-on-continue:$ans_id continue --extra-rounds 2:invalid_request_choice" \
  "extra-missing:$ans_id continue-extra:invalid_extra_rounds" \
  "extra-zero:$ans_id continue-extra --extra-rounds 0:invalid_extra_rounds" \
  "extra-negative:$ans_id continue-extra --extra-rounds -2:invalid_extra_rounds" \
  "extra-alpha:$ans_id continue-extra --extra-rounds abc:invalid_extra_rounds" \
  "extra-float:$ans_id continue-extra --extra-rounds 1.5:invalid_extra_rounds"; do
  label="${spec%%:*}"; rest="${spec#*:}"; args="${rest%%:*}"; token="${rest##*:}"
  # shellcheck disable=SC2086
  err="$(run_boss_fail answer $args --project "$P_ANS" --json 2>&1)"; rc=$?
  check_eq "or answer reject $label rc" "1" "$rc"
  check_contains "or answer reject $label token" "$token" "$err"
  check_eq "or answer reject $label state unchanged" "$ans_hash" "$(sha256sum "$P_ANS/.boss/state.json" | cut -d' ' -f1)"
done
ans_out="$(run_boss answer "$ans_id" continue --project "$P_ANS" --json)"
check_eq "or answer: valid continue status" "answered" "$(printf '%s' "$ans_out" | jq -r '.status')"
check_eq "or answer: valid choice" "continue" "$(printf '%s' "$ans_out" | jq -r '.choice')"
check_eq "or answer: source answer" "answer" "$(printf '%s' "$ans_out" | jq -r '.source')"
check_eq "or answer: not already answered" "false" "$(printf '%s' "$ans_out" | jq -r '.already_answered')"
check_eq "or answer: stored status answered" "answered" "$(jq -r '.pending_request.status' "$P_ANS/.boss/state.json")"
check_eq "or answer: state answer choice" "continue" "$(jq -r '.pending_request.answer.choice' "$P_ANS/.boss/state.json")"
check_eq "or answer: did not start work gates" "$ans_gates" "$(cat "$STUB/ans-gate-count")"
check_eq "or answer: did not start work herdr" "$ans_herdr" "$(wc -l <"$HERDR_STUB_LOG" | tr -d ' ')"
check_eq "or answer: did not change counter" "1" "$(jq -r '.apply_fix_rounds' "$P_ANS/.boss/state.json")"
check_eq "or answer: did not change pending fix" "tests_failed" "$(jq -r '.pending_fix.kind' "$P_ANS/.boss/state.json")"
check_eq "or answer: stayed paused" "true" "$(jq -r '.paused' "$P_ANS/.boss/state.json")"
check_eq "or answer: boss.toml unchanged" "$ans_cfg_hash" "$(sha256sum "$P_ANS/boss.toml" | cut -d' ' -f1)"
ans_hash2="$(sha256sum "$P_ANS/.boss/state.json" | cut -d' ' -f1)"
ans_rep="$(run_boss answer "$ans_id" continue --project "$P_ANS" --json)"
check_eq "or answer: repeat succeeds" "answered" "$(printf '%s' "$ans_rep" | jq -r '.status')"
check_eq "or answer: repeat already_answered" "true" "$(printf '%s' "$ans_rep" | jq -r '.already_answered')"
check_eq "or answer: repeat state unchanged" "$ans_hash2" "$(sha256sum "$P_ANS/.boss/state.json" | cut -d' ' -f1)"
err="$(run_boss_fail answer "$ans_id" inspect --project "$P_ANS" --json 2>&1)"; rc=$?
check_eq "or answer: conflicting choice rejected" "1" "$rc"
check_contains "or answer: conflicting choice token" "request_already_answered" "$err"
check_eq "or answer: conflicting choice state unchanged" "$ans_hash2" "$(sha256sum "$P_ANS/.boss/state.json" | cut -d' ' -f1)"
err="$(run_boss_fail answer "$ans_id" continue --extra-rounds 1 --project "$P_ANS" --json 2>&1)"; rc=$?
check_eq "or answer: conflicting extra rejected" "1" "$rc"
check_contains "or answer: conflicting extra token" "request_already_answered" "$err"
check_eq "or answer: conflicting extra state unchanged" "$ans_hash2" "$(sha256sum "$P_ANS/.boss/state.json" | cut -d' ' -f1)"
check_contains "or answer: journal answered line" "operator request $ans_id answered: choice=continue source=answer" "$(cat "$P_ANS/.boss/journal.md")"

# Answer extra validation and recording only (override applied on resume).
P_ANS_X="$TMP/proj-ans-extra"
make_project "$P_ANS_X" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
sed -i "s|^command = .*|command = \"$STUB/ans-gate.sh\"|" "$P_ANS_X/boss.toml"
printf -- '- [ ] ans-extra — pending\n' >"$P_ANS_X/openspec/queue.md"
ansx_cfg_hash="$(sha256sum "$P_ANS_X/boss.toml" | cut -d' ' -f1)"
rm -f "$STUB/ans-gate-count"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_ANS_X" --once --json)"
ansx_id="$(jq -r '.pending_request.id // empty' "$P_ANS_X/.boss/state.json")"
ansx_out="$(run_boss answer "$ansx_id" continue-extra --extra-rounds 2 --project "$P_ANS_X" --json)"
check_eq "or answer extra: choice" "continue-extra" "$(printf '%s' "$ansx_out" | jq -r '.choice')"
check_eq "or answer extra: rounds reported" "2" "$(printf '%s' "$ansx_out" | jq -r '.extra_rounds')"
check_eq "or answer extra: stored rounds" "2" "$(jq -r '.pending_request.answer.extra_rounds' "$P_ANS_X/.boss/state.json")"
check_eq "or answer extra: counter preserved" "1" "$(jq -r '.apply_fix_rounds' "$P_ANS_X/.boss/state.json")"
check_eq "or answer extra: no override before resume" "0" "$(jq -r '(.budget_overrides // {}) | length' "$P_ANS_X/.boss/state.json")"
check_eq "or answer extra: boss.toml unchanged" "$ansx_cfg_hash" "$(sha256sum "$P_ANS_X/boss.toml" | cut -d' ' -f1)"
ansx_hash="$(sha256sum "$P_ANS_X/.boss/state.json" | cut -d' ' -f1)"
ansx_rep="$(run_boss answer "$ansx_id" continue-extra --extra-rounds 2 --project "$P_ANS_X" --json)"
check_eq "or answer extra: repeat idempotent" "true" "$(printf '%s' "$ansx_rep" | jq -r '.already_answered')"
err="$(run_boss_fail answer "$ansx_id" continue-extra --extra-rounds 3 --project "$P_ANS_X" --json 2>&1)"; rc=$?
check_contains "or answer extra: different rounds rejected" "request_already_answered" "$err"
check_eq "or answer extra: reject state unchanged" "$ansx_hash" "$(sha256sum "$P_ANS_X/.boss/state.json" | cut -d' ' -f1)"

# Non-budget choice validation.
P_ANS_D="$TMP/proj-ans-dirty"
make_project "$P_ANS_D"
printf -- '- [ ] ans-dirty — pending\n' >"$P_ANS_D/openspec/queue.md"
printf 'dirty\n' >"$P_ANS_D/dirty-ans.txt"
out="$(run_boss run --project "$P_ANS_D" --once --json)"
ansd_id="$(jq -r '.pending_request.id // empty' "$P_ANS_D/.boss/state.json")"
ansd_hash="$(sha256sum "$P_ANS_D/.boss/state.json" | cut -d' ' -f1)"
err="$(run_boss_fail answer "$ansd_id" continue --project "$P_ANS_D" --json 2>&1)"; rc=$?
check_eq "or answer dirty: continue rejected" "1" "$rc"
check_contains "or answer dirty: invalid choice token" "invalid_request_choice" "$err"
err="$(run_boss_fail answer "$ansd_id" retry --extra-rounds 2 --project "$P_ANS_D" --json 2>&1)"; rc=$?
check_eq "or answer dirty: extra with retry rejected" "1" "$rc"
check_contains "or answer dirty: extra with retry token" "invalid_request_choice" "$err"
check_eq "or answer dirty: state unchanged" "$ansd_hash" "$(sha256sum "$P_ANS_D/.boss/state.json" | cut -d' ' -f1)"

# 27. Request lifecycle with plain run, explicit resume, stop, restart and
# stale ids.
new_stub_state operator-lifecycle
cat >"$STUB/lc-gate.sh" <<EOF
#!/usr/bin/env bash
count_file="$STUB/lc-gate-count"
n=0; [ -f "\$count_file" ] && n="\$(cat "\$count_file")"
n=\$((n + 1)); printf '%s\n' "\$n" >"\$count_file"
if [ -f "\$PWD/fixed" ]; then echo "2 passed, 0 failed"; exit 0; fi
echo "1 passed, 1 failed"; exit 1
EOF
chmod +x "$STUB/lc-gate.sh"
P_LC_T="$TMP/proj-lc-test"
make_project "$P_LC_T" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
sed -i "s|^command = .*|command = \"$STUB/lc-gate.sh\"|" "$P_LC_T/boss.toml"
printf -- '- [ ] lc-test — pending\n' >"$P_LC_T/openspec/queue.md"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_LC_T" --once --json)"
lc_id1="$(jq -r '.pending_request.id // empty' "$P_LC_T/.boss/state.json")"
lc_gates="$(cat "$STUB/lc-gate-count")"
lc_herdr="$(wc -l <"$HERDR_STUB_LOG" | tr -d ' ')"
lc_state_hash="$(sha256sum "$P_LC_T/.boss/state.json" | cut -d' ' -f1)"
lc_journal_hash="$(sha256sum "$P_LC_T/.boss/journal.md" | cut -d' ' -f1)"
lc_plain="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_LC_T" --once --json)"
check_eq "or lifecycle: plain run pending outcome" "pending_operator_request" "$(printf '%s' "$lc_plain" | jq -r '.outcome')"
check_eq "or lifecycle: plain run status paused" "paused" "$(printf '%s' "$lc_plain" | jq -r '.status')"
check_eq "or lifecycle: plain run paused true" "true" "$(printf '%s' "$lc_plain" | jq -r '.paused')"
check_eq "or lifecycle: plain run returns request" "$lc_id1" "$(printf '%s' "$lc_plain" | jq -r '.pending_request.id')"
check_eq "or lifecycle: plain run gates untouched" "$lc_gates" "$(cat "$STUB/lc-gate-count")"
check_eq "or lifecycle: plain run workers untouched" "$lc_herdr" "$(wc -l <"$HERDR_STUB_LOG" | tr -d ' ')"
check_eq "or lifecycle: plain run counter untouched" "1" "$(jq -r '.apply_fix_rounds' "$P_LC_T/.boss/state.json")"
check_eq "or lifecycle: plain run pending_fix untouched" "tests_failed" "$(jq -r '.pending_fix.kind' "$P_LC_T/.boss/state.json")"
check_eq "or lifecycle: plain run state unchanged" "$lc_state_hash" "$(sha256sum "$P_LC_T/.boss/state.json" | cut -d' ' -f1)"
check_eq "or lifecycle: plain run journal unchanged" "$lc_journal_hash" "$(sha256sum "$P_LC_T/.boss/journal.md" | cut -d' ' -f1)"
run_boss answer "$lc_id1" continue --project "$P_LC_T" --json >/dev/null
lc_answered_hash="$(sha256sum "$P_LC_T/.boss/state.json" | cut -d' ' -f1)"
lc_answered_journal_hash="$(sha256sum "$P_LC_T/.boss/journal.md" | cut -d' ' -f1)"
lc_plain_ans="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_LC_T" --once --json)"
check_eq "or lifecycle: answered pending plain run outcome" "pending_operator_request" "$(printf '%s' "$lc_plain_ans" | jq -r '.outcome')"
check_eq "or lifecycle: answered pending request status" "answered" "$(printf '%s' "$lc_plain_ans" | jq -r '.pending_request.status')"
check_eq "or lifecycle: answered pending state unchanged" "$lc_answered_hash" "$(sha256sum "$P_LC_T/.boss/state.json" | cut -d' ' -f1)"
check_eq "or lifecycle: answered pending journal unchanged" "$lc_answered_journal_hash" "$(sha256sum "$P_LC_T/.boss/journal.md" | cut -d' ' -f1)"
# Explicit resume consumes continue, resets the window, dispatches the stored
# failure without re-gating first, and pauses again at the fresh limit.
out="$(HERDR_NEVER_FIX=1 run_boss resume --project "$P_LC_T" --once --json)"
lc_id2="$(jq -r '.pending_request.id // empty' "$P_LC_T/.boss/state.json")"
check_eq "or lifecycle: continue resume outcome" "tests_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or lifecycle: continue resume new id" "true" "$([ -n "$lc_id2" ] && [ "$lc_id2" != "$lc_id1" ] && echo true || echo false)"
check_eq "or lifecycle: continue skipped pre-fix gate" "3" "$(cat "$STUB/lc-gate-count")"
check_eq "or lifecycle: continue last_request id" "$lc_id1" "$(jq -r '.last_request.id' "$P_LC_T/.boss/state.json")"
check_eq "or lifecycle: continue last_request answer" "continue|answer|consumed" "$(jq -r '"\(.last_request.answer.choice)|\(.last_request.answer.source)|\(.last_request.resolution)"' "$P_LC_T/.boss/state.json")"
check_contains "or lifecycle: continue consumed journal" "operator request $lc_id1 consumed: choice=continue (source answer)" "$(cat "$P_LC_T/.boss/journal.md")"
# Inspect clears the request, records it and stays paused without work.
run_boss answer "$lc_id2" inspect --project "$P_LC_T" --json >/dev/null
lc_gates_before_inspect="$(cat "$STUB/lc-gate-count")"
out="$(run_boss resume --project "$P_LC_T" --once --json)"
check_eq "or lifecycle: inspect outcome" "operator_inspect" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or lifecycle: inspect cleared request" "null" "$(jq -r '.pending_request // "null"' "$P_LC_T/.boss/state.json")"
check_eq "or lifecycle: inspect last_request choice" "inspect|consumed" "$(jq -r '"\(.last_request.answer.choice)|\(.last_request.resolution)"' "$P_LC_T/.boss/state.json")"
check_eq "or lifecycle: inspect stayed paused" "true" "$(jq -r '.paused' "$P_LC_T/.boss/state.json")"
check_eq "or lifecycle: inspect preserved pending_fix" "tests_failed" "$(jq -r '.pending_fix.kind' "$P_LC_T/.boss/state.json")"
check_eq "or lifecycle: inspect no work gates" "$lc_gates_before_inspect" "$(cat "$STUB/lc-gate-count")"
check_eq "or lifecycle: inspect no archive" "0" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_contains "or lifecycle: inspect consumed journal" "choice=inspect (source answer); outcome operator_inspect" "$(cat "$P_LC_T/.boss/journal.md")"
lc_after_inspect_hash="$(sha256sum "$P_LC_T/.boss/state.json" | cut -d' ' -f1)"
err="$(run_boss_fail answer "$lc_id2" continue --project "$P_LC_T" --json 2>&1)"; rc=$?
check_eq "or lifecycle: consumed id rejected without pending" "1" "$rc"
check_contains "or lifecycle: consumed id request_not_found" "request_not_found" "$err"
check_eq "or lifecycle: consumed id state unchanged" "$lc_after_inspect_hash" "$(sha256sum "$P_LC_T/.boss/state.json" | cut -d' ' -f1)"
# Resume without a request still preserves the old budget resume behaviour.
out="$(run_boss resume --project "$P_LC_T" --once --json)"
check_eq "or lifecycle: resume after inspect finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or lifecycle: resume after inspect archived one" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"

# Explicit resume on an unanswered non-budget request records retry/source
# resume and preserves the old one-command behaviour.
P_LC_DIRTY="$TMP/proj-lc-dirty-retry"
make_project "$P_LC_DIRTY"
printf -- '- [ ] lc-dirty — pending\n' >"$P_LC_DIRTY/openspec/queue.md"
printf 'dirty\n' >"$P_LC_DIRTY/lc-dirty.txt"
out="$(run_boss run --project "$P_LC_DIRTY" --once --json)"
lc_dirty_id="$(jq -r '.pending_request.id // empty' "$P_LC_DIRTY/.boss/state.json")"
rm -f "$P_LC_DIRTY/lc-dirty.txt"
out="$(run_boss resume --project "$P_LC_DIRTY" --once --json)"
check_eq "or lifecycle: dirty default resume finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or lifecycle: dirty default resume archived" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_eq "or lifecycle: dirty default resume last_request" "$lc_dirty_id|retry|resume|consumed" "$(jq -r '"\(.last_request.id)|\(.last_request.answer.choice)|\(.last_request.answer.source)|\(.last_request.resolution)"' "$P_LC_DIRTY/.boss/state.json")"
check_eq "or lifecycle: dirty default resume cleared request" "null" "$(jq -r '.pending_request // "null"' "$P_LC_DIRTY/.boss/state.json")"

# Answered retry resumes the paused phase.
P_LC_RETRY="$TMP/proj-lc-answered-retry"
make_project "$P_LC_RETRY"
printf -- '- [ ] lc-retry — pending\n' >"$P_LC_RETRY/openspec/queue.md"
printf 'dirty\n' >"$P_LC_RETRY/lc-retry.txt"
out="$(run_boss run --project "$P_LC_RETRY" --once --json)"
lc_retry_id="$(jq -r '.pending_request.id // empty' "$P_LC_RETRY/.boss/state.json")"
rm -f "$P_LC_RETRY/lc-retry.txt"
run_boss answer "$lc_retry_id" retry --project "$P_LC_RETRY" --json >/dev/null
out="$(run_boss resume --project "$P_LC_RETRY" --once --json)"
check_eq "or lifecycle: answered retry finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or lifecycle: answered retry last_request" "retry|answer|consumed" "$(jq -r '"\(.last_request.answer.choice)|\(.last_request.answer.source)|\(.last_request.resolution)"' "$P_LC_RETRY/.boss/state.json")"

# Non-budget inspect stays paused and preserves the cause.
P_LC_DI="$TMP/proj-lc-dirty-inspect"
make_project "$P_LC_DI"
printf -- '- [ ] lc-di — pending\n' >"$P_LC_DI/openspec/queue.md"
printf 'dirty\n' >"$P_LC_DI/lc-di.txt"
out="$(run_boss run --project "$P_LC_DI" --once --json)"
lc_di_id="$(jq -r '.pending_request.id // empty' "$P_LC_DI/.boss/state.json")"
run_boss answer "$lc_di_id" inspect --project "$P_LC_DI" --json >/dev/null
out="$(run_boss resume --project "$P_LC_DI" --once --json)"
check_eq "or lifecycle: non-budget inspect outcome" "operator_inspect" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or lifecycle: non-budget inspect pending null" "null" "$(jq -r '.pending_request // "null"' "$P_LC_DI/.boss/state.json")"
check_eq "or lifecycle: non-budget inspect last_request" "inspect|consumed" "$(jq -r '"\(.last_request.answer.choice)|\(.last_request.resolution)"' "$P_LC_DI/.boss/state.json")"
check_eq "or lifecycle: non-budget inspect keeps dirty state" "dirty_workspace" "$(jq -r '.last_result.status' "$P_LC_DI/.boss/state.json")"
check_contains "or lifecycle: non-budget inspect keeps dirty file" "dirty" "$(cat "$P_LC_DI/lc-di.txt")"

# Consuming a decision and immediately hitting the dirty guard creates a new
# request with a new id.
P_LC_NEW="$TMP/proj-lc-new-id"
make_project "$P_LC_NEW" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
rm -f "$STUB/lc-gate-count"
sed -i "s|^command = .*|command = \"$STUB/lc-gate.sh\"|" "$P_LC_NEW/boss.toml"
printf -- '- [ ] lc-new — pending\n' >"$P_LC_NEW/openspec/queue.md"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_LC_NEW" --once --json)"
lc_new_id1="$(jq -r '.pending_request.id // empty' "$P_LC_NEW/.boss/state.json")"
printf 'operator dirty\n' >"$P_LC_NEW/lc-operator-dirty.txt"
run_boss answer "$lc_new_id1" continue --project "$P_LC_NEW" --json >/dev/null
out="$(HERDR_NEVER_FIX=1 run_boss resume --project "$P_LC_NEW" --once --json)"
lc_new_id2="$(jq -r '.pending_request.id // empty' "$P_LC_NEW/.boss/state.json")"
check_eq "or lifecycle: dirty guard after consume outcome" "dirty_workspace" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or lifecycle: dirty guard after consume new request id" "true" "$([ -n "$lc_new_id2" ] && [ "$lc_new_id2" != "$lc_new_id1" ] && echo true || echo false)"
check_eq "or lifecycle: dirty guard after consume kind" "dirty_workspace" "$(jq -r '.pending_request.kind' "$P_LC_NEW/.boss/state.json")"
check_eq "or lifecycle: dirty guard after consume last_request" "$lc_new_id1|continue|answer" "$(jq -r '"\(.last_request.id)|\(.last_request.answer.choice)|\(.last_request.answer.source)"' "$P_LC_NEW/.boss/state.json")"
check_eq "or lifecycle: dirty guard after consume pending_fix kept" "tests_failed" "$(jq -r '.pending_fix.kind' "$P_LC_NEW/.boss/state.json")"
check_eq "or lifecycle: dirty guard after consume no gate" "2" "$(cat "$STUB/lc-gate-count")"
rm -f "$P_LC_NEW/lc-operator-dirty.txt"
run_boss answer "$lc_new_id2" retry --project "$P_LC_NEW" --json >/dev/null
out="$(run_boss resume --project "$P_LC_NEW" --once --json)"
check_eq "or lifecycle: retry after dirty guard finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or lifecycle: retry after dirty guard archived" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"
check_eq "or lifecycle: retry after dirty guard cleared" "null" "$(jq -r '.pending_request // "null"' "$P_LC_NEW/.boss/state.json")"
check_eq "or lifecycle: retry after dirty guard last_request" "$lc_new_id2|retry|answer|consumed" "$(jq -r '"\(.last_request.id)|\(.last_request.answer.choice)|\(.last_request.answer.source)|\(.last_request.resolution)"' "$P_LC_NEW/.boss/state.json")"

# Pending request and answer survive process restarts with the same id; a stale
# answer id cannot match a newer request.
P_LC_RESTART="$TMP/proj-lc-restart"
make_project "$P_LC_RESTART" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
rm -f "$STUB/lc-gate-count"
sed -i "s|^command = .*|command = \"$STUB/lc-gate.sh\"|" "$P_LC_RESTART/boss.toml"
printf -- '- [ ] lc-restart — pending\n' >"$P_LC_RESTART/openspec/queue.md"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_LC_RESTART" --once --json)"
lc_rs_id1="$(jq -r '.pending_request.id // empty' "$P_LC_RESTART/.boss/state.json")"
lc_rs_choices="$(jq -c '[.pending_request.choices[].id]' "$P_LC_RESTART/.boss/state.json")"
lc_rs_view="$(run_boss request --project "$P_LC_RESTART" --json)"
check_eq "or restart: request id persists" "$lc_rs_id1" "$(printf '%s' "$lc_rs_view" | jq -r '.pending_request.id')"
check_eq "or restart: choices persist" "$lc_rs_choices" "$(printf '%s' "$lc_rs_view" | jq -c '[.pending_request.choices[].id]')"
run_boss answer "$lc_rs_id1" continue-extra --extra-rounds 2 --project "$P_LC_RESTART" --json >/dev/null
lc_rs_answer="$(jq -c '.pending_request.answer' "$P_LC_RESTART/.boss/state.json")"
lc_rs_plain="$(run_boss run --project "$P_LC_RESTART" --once --json)"
lc_rs_view2="$(run_boss request --project "$P_LC_RESTART" --json)"
check_eq "or restart: plain run still pending_operator_request" "pending_operator_request" "$(printf '%s' "$lc_rs_plain" | jq -r '.outcome')"
check_eq "or restart: answered id persists" "$lc_rs_id1" "$(printf '%s' "$lc_rs_view2" | jq -r '.pending_request.id')"
check_eq "or restart: answered status persists" "answered" "$(printf '%s' "$lc_rs_view2" | jq -r '.pending_request.status')"
check_eq "or restart: answer persists" "$lc_rs_answer" "$(printf '%s' "$lc_rs_view2" | jq -c '.pending_request.answer')"
out="$(HERDR_NEVER_FIX=1 run_boss resume --project "$P_LC_RESTART" --once --json)"
lc_rs_id2="$(jq -r '.pending_request.id // empty' "$P_LC_RESTART/.boss/state.json")"
check_eq "or restart: resume consumed once and paused again" "tests_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or restart: newer request has new id" "true" "$([ -n "$lc_rs_id2" ] && [ "$lc_rs_id2" != "$lc_rs_id1" ] && echo true || echo false)"
check_eq "or restart: continue-extra total gates" "4" "$(cat "$STUB/lc-gate-count")"
check_eq "or restart: override active after resume" "3" "$(jq -r '.budget_overrides.tests_failed.effective_limit' "$P_LC_RESTART/.boss/state.json")"
lc_rs_hash="$(sha256sum "$P_LC_RESTART/.boss/state.json" | cut -d' ' -f1)"
err="$(run_boss_fail answer "$lc_rs_id1" continue --project "$P_LC_RESTART" --json 2>&1)"; rc=$?
check_eq "or restart: stale answer id rejected" "1" "$rc"
check_contains "or restart: stale answer token" "request_not_found" "$err"
check_eq "or restart: stale answer state unchanged" "$lc_rs_hash" "$(sha256sum "$P_LC_RESTART/.boss/state.json" | cut -d' ' -f1)"

# Stop cancels a pending request and keeps active/pending-fix state.
P_STOP_OR="$TMP/proj-stop-or"
make_project "$P_STOP_OR" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
rm -f "$STUB/lc-gate-count"
sed -i "s|^command = .*|command = \"$STUB/lc-gate.sh\"|" "$P_STOP_OR/boss.toml"
printf -- '- [ ] stop-or — pending\n' >"$P_STOP_OR/openspec/queue.md"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_STOP_OR" --once --json)"
stop_or_id="$(jq -r '.pending_request.id // empty' "$P_STOP_OR/.boss/state.json")"
stop_or_gates="$(cat "$STUB/lc-gate-count")"
stop_or_out="$(run_boss stop --project "$P_STOP_OR" --json)"
check_eq "or stop: cancelled request id reported" "$stop_or_id" "$(printf '%s' "$stop_or_out" | jq -r '.cancelled_request_id // empty')"
check_eq "or stop: pending request cleared" "null" "$(jq -r '.pending_request // "null"' "$P_STOP_OR/.boss/state.json")"
check_eq "or stop: last_request cancelled" "$stop_or_id|cancelled|stop_cancelled" "$(jq -r '"\(.last_request.id)|\(.last_request.status)|\(.last_request.resolution)"' "$P_STOP_OR/.boss/state.json")"
check_eq "or stop: active change preserved" "stop-or" "$(jq -r '.active_change' "$P_STOP_OR/.boss/state.json")"
check_eq "or stop: pending_fix preserved" "tests_failed" "$(jq -r '.pending_fix.kind' "$P_STOP_OR/.boss/state.json")"
check_eq "or stop: paused state" "true" "$(jq -r '.paused' "$P_STOP_OR/.boss/state.json")"
check_eq "or stop: no work gates" "$stop_or_gates" "$(cat "$STUB/lc-gate-count")"
check_contains "or stop: cancelled journal" "operator request $stop_or_id (tests_failed) cancelled by stop" "$(cat "$P_STOP_OR/.boss/journal.md")"
out="$(run_boss resume --project "$P_STOP_OR" --once --json)"
check_eq "or stop: later explicit resume finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or stop: later explicit resume archived" "1" "$(printf '%s' "$out" | jq -r '.archived | length')"

# Stopping while an override is active expires the override and preserves the
# stored pending fix.
P_STOP_OV="$TMP/proj-stop-or-override"
make_project "$P_STOP_OV" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
rm -f "$STUB/lc-gate-count"
sed -i "s|^command = .*|command = \"$STUB/lc-gate.sh\"|" "$P_STOP_OV/boss.toml"
printf -- '- [ ] stop-ov — pending\n' >"$P_STOP_OV/openspec/queue.md"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_STOP_OV" --once --json)"
stop_ov_id1="$(jq -r '.pending_request.id // empty' "$P_STOP_OV/.boss/state.json")"
run_boss answer "$stop_ov_id1" continue-extra --extra-rounds 2 --project "$P_STOP_OV" --json >/dev/null
out="$(HERDR_NEVER_FIX=1 run_boss resume --project "$P_STOP_OV" --once --json)"
stop_ov_id2="$(jq -r '.pending_request.id // empty' "$P_STOP_OV/.boss/state.json")"
check_eq "or stop override: second pause has override" "3" "$(jq -r '.budget_overrides.tests_failed.effective_limit' "$P_STOP_OV/.boss/state.json")"
stop_ov_gates="$(cat "$STUB/lc-gate-count")"
run_boss stop --project "$P_STOP_OV" --json >/dev/null
check_eq "or stop override: request cancelled" "null" "$(jq -r '.pending_request // "null"' "$P_STOP_OV/.boss/state.json")"
check_eq "or stop override: last_request cancelled id" "$stop_ov_id2" "$(jq -r '.last_request.id' "$P_STOP_OV/.boss/state.json")"
check_eq "or stop override: override cleared" "0" "$(jq -r '(.budget_overrides // {}) | length' "$P_STOP_OV/.boss/state.json")"
check_eq "or stop override: pending_fix preserved" "tests_failed" "$(jq -r '.pending_fix.kind' "$P_STOP_OV/.boss/state.json")"
check_eq "or stop override: no work gates" "$stop_ov_gates" "$(cat "$STUB/lc-gate-count")"
check_contains "or stop override: cleared journal reason" "budget override cleared for tests_failed: base=1 extra=2 effective=3 source=continue-extra request=$stop_ov_id1 reason=cancelled stop" "$(cat "$P_STOP_OV/.boss/journal.md")"
out="$(run_boss resume --project "$P_STOP_OV" --once --json)"
check_eq "or stop override: later resume finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"

# Stop winning the boundary race suppresses request creation.
P_STOP_RACE="$TMP/proj-stop-or-race"
make_project "$P_STOP_RACE" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
cat >"$STUB/race-gate.sh" <<EOF
#!/usr/bin/env bash
count_file="$STUB/lc-gate-count"
n=0; [ -f "\$count_file" ] && n="\$(cat "\$count_file")"
n=\$((n + 1)); printf '%s\n' "\$n" >"\$count_file"
if [ "\$n" -eq 2 ]; then
  bash "$ROOT/runtime/bin/boss" stop --project "\$PWD" --json >/dev/null 2>&1 || true
fi
echo "1 passed, 1 failed"; exit 1
EOF
chmod +x "$STUB/race-gate.sh"
rm -f "$STUB/lc-gate-count"
sed -i "s|^command = .*|command = \"$STUB/race-gate.sh\"|" "$P_STOP_RACE/boss.toml"
printf -- '- [ ] stop-race — pending\n' >"$P_STOP_RACE/openspec/queue.md"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_STOP_RACE" --once --json)"
check_eq "or stop race: stop wins outcome" "stopped" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or stop race: no pending request" "null" "$(jq -r '.pending_request // "null"' "$P_STOP_RACE/.boss/state.json")"
check_eq "or stop race: no last request" "null" "$(jq -r '.last_request // "null"' "$P_STOP_RACE/.boss/state.json")"
check_eq "or stop race: active change kept" "stop-race" "$(jq -r '.active_change' "$P_STOP_RACE/.boss/state.json")"
check_eq "or stop race: paused" "true" "$(jq -r '.paused' "$P_STOP_RACE/.boss/state.json")"
check_contains "or stop race: stop honoured journal" "stop honoured at safe boundary" "$(cat "$P_STOP_RACE/.boss/journal.md")"
check_eq "or stop race: no request created" "0" "$(grep -c 'operator request ' "$P_STOP_RACE/.boss/journal.md" || true)"

# 28. Per-occurrence budget continuation, reporting, expiry and config
# immutability.
new_stub_state operator-extra
cat >"$STUB/ce-gate.sh" <<EOF
#!/usr/bin/env bash
count_file="$STUB/ce-gate-count"
n=0; [ -f "\$count_file" ] && n="\$(cat "\$count_file")"
n=\$((n + 1)); printf '%s\n' "\$n" >"\$count_file"
if [ -f "\$PWD/fixed" ]; then echo "2 passed, 0 failed"; exit 0; fi
echo "1 passed, 1 failed"; exit 1
EOF
chmod +x "$STUB/ce-gate.sh"
P_CE="$TMP/proj-or-continue-extra"
make_project "$P_CE" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
sed -i "s|^command = .*|command = \"$STUB/ce-gate.sh\"|" "$P_CE/boss.toml"
printf -- '- [ ] ce-extra — pending\n' >"$P_CE/openspec/queue.md"
ce_cfg_hash="$(sha256sum "$P_CE/boss.toml" | cut -d' ' -f1)"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_CE" --once --json)"
ce_id1="$(jq -r '.pending_request.id // empty' "$P_CE/.boss/state.json")"
check_eq "or continue-extra: initial gates" "2" "$(cat "$STUB/ce-gate-count")"
run_boss answer "$ce_id1" continue-extra --extra-rounds 2 --project "$P_CE" --json >/dev/null
check_eq "or continue-extra: answer keeps counter" "1" "$(jq -r '.apply_fix_rounds' "$P_CE/.boss/state.json")"
check_eq "or continue-extra: answer keeps override absent" "0" "$(jq -r '(.budget_overrides // {}) | length' "$P_CE/.boss/state.json")"
out="$(HERDR_NEVER_FIX=1 run_boss resume --project "$P_CE" --once --json)"
ce_id2="$(jq -r '.pending_request.id // empty' "$P_CE/.boss/state.json")"
check_eq "or continue-extra: pause after extra rounds" "tests_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or continue-extra: exact gates after two extra rounds" "4" "$(cat "$STUB/ce-gate-count")"
check_eq "or continue-extra: result counter and limits" "3|3|1|2|3" "$(printf '%s' "$out" | jq -r '"\(.last_result.fix_rounds)|\(.last_result.limit)|\(.last_result.base_limit)|\(.last_result.extra_rounds)|\(.last_result.effective_limit)"')"
check_eq "or continue-extra: pending fix limits" "3|1|2|3" "$(jq -r '"\(.pending_fix.limit)|\(.pending_fix.base_limit)|\(.pending_fix.extra_rounds)|\(.pending_fix.effective_limit)"' "$P_CE/.boss/state.json")"
check_eq "or continue-extra: request context limits" "3|1|1|2|3" "$(jq -r '"\(.pending_request.context.counter)|\(.pending_request.context.configured_limit)|\(.pending_request.context.base_limit)|\(.pending_request.context.extra_rounds)|\(.pending_request.context.effective_limit)"' "$P_CE/.boss/state.json")"
check_eq "or continue-extra: new request id" "true" "$([ "$ce_id2" != "$ce_id1" ] && echo true || echo false)"
check_eq "or continue-extra: override state" "1|2|3|$ce_id1|continue-extra" "$(jq -r '"\(.budget_overrides.tests_failed.base_limit)|\(.budget_overrides.tests_failed.extra_rounds)|\(.budget_overrides.tests_failed.effective_limit)|\(.budget_overrides.tests_failed.request_id)|\(.budget_overrides.tests_failed.source)"' "$P_CE/.boss/state.json")"
ce_status="$(run_boss status --project "$P_CE" --json)"
check_eq "or continue-extra: status base limits" "1" "$(printf '%s' "$ce_status" | jq -r '.limits.max_apply_fix_rounds')"
check_eq "or continue-extra: status effective limits" "3" "$(printf '%s' "$ce_status" | jq -r '.effective_limits.max_apply_fix_rounds')"
check_eq "or continue-extra: status budgets effective" "3" "$(printf '%s' "$ce_status" | jq -r '.budgets.max_apply_fix_rounds')"
check_eq "or continue-extra: status override" "1|2|3|$ce_id1|continue-extra" "$(printf '%s' "$ce_status" | jq -r '"\(.budget_overrides.tests_failed.base_limit)|\(.budget_overrides.tests_failed.extra_rounds)|\(.budget_overrides.tests_failed.effective_limit)|\(.budget_overrides.tests_failed.request_id)|\(.budget_overrides.tests_failed.source)"')"
ce_text="$(run_boss status --project "$P_CE")"
check_contains "or continue-extra: status text base" "limits: max_apply_fix_rounds=1 max_review_rounds=5" "$ce_text"
check_contains "or continue-extra: status text effective" "effective limits: max_apply_fix_rounds=3 max_review_rounds=5" "$ce_text"
check_contains "or continue-extra: status text override" "budget override tests_failed: base=1 extra=2 effective=3 source=continue-extra request=$ce_id1" "$ce_text"
check_eq "or continue-extra: run json effective" "3" "$(printf '%s' "$out" | jq -r '.effective_limits.max_apply_fix_rounds')"
check_eq "or continue-extra: run json override" "$ce_id1" "$(printf '%s' "$out" | jq -r '.budget_overrides.tests_failed.request_id')"
ce_journal="$(cat "$P_CE/.boss/journal.md")"
check_contains "or continue-extra: journal override set" "budget override set for tests_failed: base=1 extra=2 effective=3 source=continue-extra request=$ce_id1" "$ce_journal"
check_contains "or continue-extra: journal consumed" "operator request $ce_id1 consumed: choice=continue-extra --extra-rounds 2 (source answer)" "$ce_journal"
check_eq "or continue-extra: config byte-identical" "$ce_cfg_hash" "$(sha256sum "$P_CE/boss.toml" | cut -d' ' -f1)"
# continue clears the override and resets the window to configured base.
run_boss answer "$ce_id2" continue --project "$P_CE" --json >/dev/null
out="$(HERDR_NEVER_FIX=1 run_boss resume --project "$P_CE" --once --json)"
ce_id3="$(jq -r '.pending_request.id // empty' "$P_CE/.boss/state.json")"
check_eq "or continue-extra: fresh continue gates" "5" "$(cat "$STUB/ce-gate-count")"
check_eq "or continue-extra: fresh continue clears override" "0" "$(jq -r '(.budget_overrides // {}) | length' "$P_CE/.boss/state.json")"
check_eq "or continue-extra: next pause base context" "1|1|1|0|1" "$(jq -r '"\(.pending_request.context.counter)|\(.pending_request.context.configured_limit)|\(.pending_request.context.base_limit)|\(.pending_request.context.extra_rounds)|\(.pending_request.context.effective_limit)"' "$P_CE/.boss/state.json")"
check_contains "or continue-extra: journal fresh continue clear" "budget override cleared for tests_failed: base=1 extra=2 effective=3 source=continue-extra request=$ce_id1 reason=fresh continue" "$(cat "$P_CE/.boss/journal.md")"
# inspect with an active override clears that override and starts no work.
run_boss answer "$ce_id3" continue-extra --extra-rounds 1 --project "$P_CE" --json >/dev/null
out="$(HERDR_NEVER_FIX=1 run_boss resume --project "$P_CE" --once --json)"
ce_id4="$(jq -r '.pending_request.id // empty' "$P_CE/.boss/state.json")"
check_eq "or continue-extra: second extension effective" "2" "$(jq -r '.budget_overrides.tests_failed.effective_limit' "$P_CE/.boss/state.json")"
check_eq "or continue-extra: second extension gates" "6" "$(cat "$STUB/ce-gate-count")"
run_boss answer "$ce_id4" inspect --project "$P_CE" --json >/dev/null
out="$(run_boss resume --project "$P_CE" --once --json)"
check_eq "or continue-extra: inspect outcome" "operator_inspect" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or continue-extra: inspect clears override" "0" "$(jq -r '(.budget_overrides // {}) | length' "$P_CE/.boss/state.json")"
check_eq "or continue-extra: inspect keeps pending fix" "tests_failed" "$(jq -r '.pending_fix.kind' "$P_CE/.boss/state.json")"
check_eq "or continue-extra: inspect no extra gates" "6" "$(cat "$STUB/ce-gate-count")"
check_eq "or continue-extra: inspect effective base" "1" "$(run_boss status --project "$P_CE" --json | jq -r '.effective_limits.max_apply_fix_rounds')"
check_contains "or continue-extra: journal inspect clear" "budget override cleared for tests_failed: base=1 extra=1 effective=2 source=continue-extra request=$ce_id3 reason=inspect" "$(cat "$P_CE/.boss/journal.md")"
# Environment overrides stay process-local and never enter boss.toml/state.
ce_env_status="$(BOSS_MAX_APPLY_FIX_ROUNDS=4 run_boss status --project "$P_CE" --json)"
ce_plain_status="$(run_boss status --project "$P_CE" --json)"
check_eq "or continue-extra: env limits process-only" "4|4" "$(printf '%s' "$ce_env_status" | jq -r '"\(.limits.max_apply_fix_rounds)|\(.effective_limits.max_apply_fix_rounds)"')"
check_eq "or continue-extra: env not persisted" "1|1" "$(printf '%s' "$ce_plain_status" | jq -r '"\(.limits.max_apply_fix_rounds)|\(.effective_limits.max_apply_fix_rounds)"')"
check_eq "or continue-extra: config still byte-identical" "$ce_cfg_hash" "$(sha256sum "$P_CE/boss.toml" | cut -d' ' -f1)"
check_eq "or continue-extra: state has no env override name" "0" "$(grep -c 'BOSS_MAX_APPLY_FIX_ROUNDS' "$P_CE/.boss/state.json" || true)"

# Review budget continue-extra keeps the distinct-commit window counter and
# grants exactly the requested extra rounds.
new_stub_state operator-review-extra
P_CER="$TMP/proj-or-review-extra"
make_project "$P_CER" $'[limits]\nmax_apply_fix_rounds = 3\nmax_review_rounds = 1' $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_CER/boss.toml"
mkdir -p "$STUB/claude-cer"
printf '{"type":"assistant","sessionId":"ses-stub","message":{"model":"claude-opus-5-5"}}\n' >"$STUB/claude-cer/ses-stub.jsonl"
cat >"$STUB/hook-cer.sh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  *"reported findings"*) printf 'review fix\n' >>"$2/fix-note.txt" ;;
esac
exit 0
EOF
chmod +x "$STUB/hook-cer.sh"
printf -- '- [ ] cer-one — pending\n' >"$P_CER/openspec/queue.md"
out="$(HERDR_REVIEW_FINDINGS=1 HERDR_REVIEW_FINDINGS_ALWAYS=1 HERDR_PROMPT_HOOK="$STUB/hook-cer.sh" \
  BOSS_CLAUDE_PROJECTS_DIR="$STUB/claude-cer" run_boss run --project "$P_CER" --once --json)"
cer_id1="$(jq -r '.pending_request.id // empty' "$P_CER/.boss/state.json")"
check_eq "or review extra: initial outcome" "review_findings" "$(printf '%s' "$out" | jq -r '.outcome')"
run_boss answer "$cer_id1" continue-extra --extra-rounds 1 --project "$P_CER" --json >/dev/null
out="$(HERDR_REVIEW_FINDINGS=1 HERDR_REVIEW_FINDINGS_ALWAYS=1 HERDR_PROMPT_HOOK="$STUB/hook-cer.sh" \
  BOSS_CLAUDE_PROJECTS_DIR="$STUB/claude-cer" run_boss resume --project "$P_CER" --once --json)"
cer_id2="$(jq -r '.pending_request.id // empty' "$P_CER/.boss/state.json")"
check_eq "or review extra: second pause at extended window" "review_findings" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or review extra: window round two" "2" "$(jq -r '.last_review.window_round' "$P_CER/.boss/state.json")"
check_eq "or review extra: distinct commits two" "2" "$(jq -r '(.review_window_shas // []) | unique | length' "$P_CER/.boss/state.json")"
check_eq "or review extra: reviews ran twice" "2" "$(grep -c '^review$' "$HERDR_STUB_LOG" || true)"
check_eq "or review extra: review fix prompt once" "1" "$(grep -c '^review-fix$' "$HERDR_STUB_LOG" || true)"
check_eq "or review extra: request context extended" "2|1|1|2" "$(jq -r '"\(.pending_request.context.counter)|\(.pending_request.context.configured_limit)|\(.pending_request.context.extra_rounds)|\(.pending_request.context.effective_limit)"' "$P_CER/.boss/state.json")"
check_eq "or review extra: override state" "1|1|2|$cer_id1|continue-extra" "$(jq -r '"\(.budget_overrides.review_findings.base_limit)|\(.budget_overrides.review_findings.extra_rounds)|\(.budget_overrides.review_findings.effective_limit)|\(.budget_overrides.review_findings.request_id)|\(.budget_overrides.review_findings.source)"' "$P_CER/.boss/state.json")"
check_eq "or review extra: status effective review" "2" "$(run_boss status --project "$P_CER" --json | jq -r '.effective_limits.max_review_rounds')"
check_contains "or review extra: journal set" "budget override set for review_findings: base=1 extra=1 effective=2 source=continue-extra request=$cer_id1" "$(cat "$P_CER/.boss/journal.md")"
check_eq "or review extra: new request id" "true" "$([ "$cer_id2" != "$cer_id1" ] && echo true || echo false)"
# Fresh continue clears the review override and resets the distinct-commit window.
run_boss answer "$cer_id2" continue --project "$P_CER" --json >/dev/null
out="$(HERDR_PROMPT_HOOK="$STUB/hook-cer.sh" BOSS_CLAUDE_PROJECTS_DIR="$STUB/claude-cer" \
  run_boss resume --project "$P_CER" --once --json)"
check_eq "or review extra: fresh continue finishes clean" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or review extra: final review clean" "clean" "$(jq -r '.last_review.result' "$P_CER/.boss/state.json")"
check_eq "or review extra: final override cleared" "0" "$(jq -r '(.budget_overrides // {}) | length' "$P_CER/.boss/state.json")"
check_contains "or review extra: journal fresh continue clear" "budget override cleared for review_findings: base=1 extra=1 effective=2 source=continue-extra request=$cer_id1 reason=fresh continue" "$(cat "$P_CER/.boss/journal.md")"

# A clean review expires the review override.
new_stub_state operator-review-clean
P_CER2="$TMP/proj-or-review-clean"
make_project "$P_CER2" $'[limits]\nmax_apply_fix_rounds = 3\nmax_review_rounds = 1' $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_CER2/boss.toml"
mkdir -p "$STUB/claude-cer2"
printf '{"type":"assistant","sessionId":"ses-stub","message":{"model":"claude-opus-5-5"}}\n' >"$STUB/claude-cer2/ses-stub.jsonl"
cat >"$STUB/hook-cer2.sh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  *"reported findings"*) printf 'review fix\n' >>"$2/fix-note.txt" ;;
esac
exit 0
EOF
chmod +x "$STUB/hook-cer2.sh"
printf -- '- [ ] cer2-one — pending\n' >"$P_CER2/openspec/queue.md"
out="$(HERDR_REVIEW_FINDINGS=1 HERDR_PROMPT_HOOK="$STUB/hook-cer2.sh" \
  BOSS_CLAUDE_PROJECTS_DIR="$STUB/claude-cer2" run_boss run --project "$P_CER2" --once --json)"
cer2_id1="$(jq -r '.pending_request.id // empty' "$P_CER2/.boss/state.json")"
check_eq "or review clean expire: initial pause" "review_findings" "$(printf '%s' "$out" | jq -r '.outcome')"
run_boss answer "$cer2_id1" continue-extra --extra-rounds 1 --project "$P_CER2" --json >/dev/null
out="$(HERDR_PROMPT_HOOK="$STUB/hook-cer2.sh" BOSS_CLAUDE_PROJECTS_DIR="$STUB/claude-cer2" \
  run_boss resume --project "$P_CER2" --once --json)"
check_eq "or review clean expire: finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or review clean expire: last review clean" "clean" "$(jq -r '.last_review.result' "$P_CER2/.boss/state.json")"
check_eq "or review clean expire: override cleared" "0" "$(jq -r '(.budget_overrides // {}) | length' "$P_CER2/.boss/state.json")"
check_contains "or review clean expire: journal clear reason" "budget override cleared for review_findings: base=1 extra=1 effective=2 source=continue-extra request=$cer2_id1 reason=clean review" "$(cat "$P_CER2/.boss/journal.md")"

# Green test gate, commit, archive and new-change expiry paths.
new_stub_state operator-expiry
P_EXP_G="$TMP/proj-exp-green"
make_project "$P_EXP_G" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
printf -- '- [ ] exp-green — pending\n' >"$P_EXP_G/openspec/queue.md"
rm -f "$STUB/exp-pass" "$STUB/ce-gate-count"
cat >"$STUB/exp-count-gate.sh" <<EOF
#!/usr/bin/env bash
count_file="$STUB/ce-gate-count"
n=0; [ -f "\$count_file" ] && n="\$(cat "\$count_file")"
n=\$((n + 1)); printf '%s\n' "\$n" >"\$count_file"
if [ -f "$STUB/exp-pass" ]; then echo "2 passed, 0 failed"; exit 0; fi
echo "1 passed, 1 failed"; exit 1
EOF
chmod +x "$STUB/exp-count-gate.sh"
sed -i "s|^command = .*|command = \"$STUB/exp-count-gate.sh\"|" "$P_EXP_G/boss.toml"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_EXP_G" --once --json)"
exp_g_id="$(jq -r '.pending_request.id // empty' "$P_EXP_G/.boss/state.json")"
run_boss answer "$exp_g_id" continue-extra --extra-rounds 1 --project "$P_EXP_G" --json >/dev/null
: >"$STUB/exp-pass"
out="$(run_boss resume --project "$P_EXP_G" --once --json)"
check_eq "or expiry green: finishes after green gate" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or expiry green: override cleared" "0" "$(jq -r '(.budget_overrides // {}) | length' "$P_EXP_G/.boss/state.json")"
check_contains "or expiry green: journal reason" "budget override cleared for tests_failed: base=1 extra=1 effective=2 source=continue-extra request=$exp_g_id reason=green test gate" "$(cat "$P_EXP_G/.boss/journal.md")"

P_EXP_COMMIT="$TMP/proj-exp-commit"
make_project "$P_EXP_COMMIT" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
seed_change "$P_EXP_COMMIT" "exp-commit"
printf -- '- [ ] exp-commit — active\n' >"$P_EXP_COMMIT/openspec/queue.md"
git -C "$P_EXP_COMMIT" add openspec/changes/exp-commit openspec/queue.md
git -C "$P_EXP_COMMIT" commit -qm "seed exp-commit"
git -C "$P_EXP_COMMIT" checkout -q -b boss/exp-commit
mkdir -p "$P_EXP_COMMIT/.boss"
exp_now="$(date '+%Y-%m-%dT%H:%M:%S%z')"
jq -n --arg at "$exp_now" '
  {version:1, active_change:"exp-commit", phase:"commit", branch:"boss/exp-commit",
   base_branch:"master", status:"paused", paused:true, stop_requested:false,
   started_at:$at, updated_at:$at, workers:{}, worker:null,
   review_worker:null, plan_worker:null, apply_fix_rounds:1, review_window_shas:[],
   budget_overrides:{tests_failed:{extra_rounds:1,base_limit:1,effective_limit:2,
     request_id:"req-old-commit",source:"continue-extra",updated_at:$at}},
   pending_fix:null, resume_dispatch:null, last_test:null, last_review:null,
   model:null, next_change:null, derived_from_goal:false,
   active:{change:"exp-commit",phase:"commit",branch:"boss/exp-commit",base_branch:"master",
     started_at:$at,worker:null,last_test:null,last_review:null,owned_paths:[],owned_fingerprints:{}},
   last_result:{status:"tests_passed",change:"exp-commit",at:$at}}' >"$P_EXP_COMMIT/.boss/state.json"
out="$(run_boss run --project "$P_EXP_COMMIT" --once --json)"
check_eq "or expiry commit: outcome" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or expiry commit: override cleared" "0" "$(jq -r '(.budget_overrides // {}) | length' "$P_EXP_COMMIT/.boss/state.json")"
check_contains "or expiry commit: journal reason" "budget override cleared for tests_failed: base=1 extra=1 effective=2 source=continue-extra request=req-old-commit reason=commit" "$(cat "$P_EXP_COMMIT/.boss/journal.md")"

P_EXP_ARCH="$TMP/proj-exp-archive"
make_project "$P_EXP_ARCH" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
seed_change "$P_EXP_ARCH" "exp-archive"
printf -- '- [ ] exp-archive — active\n' >"$P_EXP_ARCH/openspec/queue.md"
git -C "$P_EXP_ARCH" add openspec/changes/exp-archive openspec/queue.md
git -C "$P_EXP_ARCH" commit -qm "seed exp-archive"
git -C "$P_EXP_ARCH" checkout -q -b boss/exp-archive
mkdir -p "$P_EXP_ARCH/.boss"
jq -n --arg at "$exp_now" '
  {version:1, active_change:"exp-archive", phase:"archive", branch:"boss/exp-archive",
   base_branch:"master", status:"paused", paused:true, stop_requested:false,
   started_at:$at, updated_at:$at, workers:{}, worker:null,
   review_worker:null, plan_worker:null, apply_fix_rounds:1, review_window_shas:["deadbeef"],
   budget_overrides:{
     tests_failed:{extra_rounds:1,base_limit:1,effective_limit:2,request_id:"req-old-arch-t",source:"continue-extra",updated_at:$at},
     review_findings:{extra_rounds:2,base_limit:1,effective_limit:3,request_id:"req-old-arch-r",source:"continue-extra",updated_at:$at}},
   pending_fix:null, resume_dispatch:null, last_test:null, last_review:null,
   model:null, next_change:null, derived_from_goal:false,
   active:{change:"exp-archive",phase:"archive",branch:"boss/exp-archive",base_branch:"master",
     started_at:$at,worker:null,last_test:null,last_review:null,owned_paths:[],owned_fingerprints:{}},
   last_result:{status:"committed",change:"exp-archive",at:$at}}' >"$P_EXP_ARCH/.boss/state.json"
out="$(run_boss run --project "$P_EXP_ARCH" --once --json)"
check_eq "or expiry archive: outcome" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or expiry archive: overrides cleared" "0" "$(jq -r '(.budget_overrides // {}) | length' "$P_EXP_ARCH/.boss/state.json")"
check_contains "or expiry archive: journal test-fix reason" "budget override cleared for tests_failed: base=1 extra=1 effective=2 source=continue-extra request=req-old-arch-t reason=archive" "$(cat "$P_EXP_ARCH/.boss/journal.md")"
check_contains "or expiry archive: journal review reason" "budget override cleared for review_findings: base=1 extra=2 effective=3 source=continue-extra request=req-old-arch-r reason=archive" "$(cat "$P_EXP_ARCH/.boss/journal.md")"

P_EXP_NEW="$TMP/proj-exp-new-change"
make_project "$P_EXP_NEW" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
printf -- '- [ ] exp-new — pending\n' >"$P_EXP_NEW/openspec/queue.md"
mkdir -p "$P_EXP_NEW/.boss"
jq -n --arg at "$exp_now" '
  {version:1, active_change:null, phase:null, branch:null, base_branch:null,
   status:"idle", paused:false, stop_requested:false, started_at:$at, updated_at:$at,
   workers:{}, worker:null, review_worker:null, plan_worker:null, apply_fix_rounds:0,
   review_window_shas:[], pending_fix:null, resume_dispatch:null, last_test:null,
   last_review:null, model:null, next_change:"exp-new", derived_from_goal:false,
   budget_overrides:{tests_failed:{extra_rounds:1,base_limit:1,effective_limit:2,
     request_id:"req-old-new",source:"continue-extra",updated_at:$at}},
   last_result:{status:"archived",change:"old",at:$at}}' >"$P_EXP_NEW/.boss/state.json"
out="$(run_boss run --project "$P_EXP_NEW" --once --json)"
check_eq "or expiry new change: outcome" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "or expiry new change: override cleared" "0" "$(jq -r '(.budget_overrides // {}) | length' "$P_EXP_NEW/.boss/state.json")"
check_contains "or expiry new change: journal reason" "budget override cleared for tests_failed: base=1 extra=1 effective=2 source=continue-extra request=req-old-new reason=new change" "$(cat "$P_EXP_NEW/.boss/journal.md")"

# 29. Skill, docs and release metadata contracts.
skill_op="$(cat "$ROOT/boss/SKILL.md")"
check_contains "or skill: section" "## Operator requests" "$skill_op"
check_contains "or skill: pending request" "pending operator request" "$skill_op"
check_contains "or skill: stop kind" "stop kind" "$skill_op"
check_contains "or skill: reason" "reason" "$skill_op"
check_contains "or skill: tailored choices" "all tailored choices" "$skill_op"
check_contains "or skill: answer command" "boss answer <id> <choice>" "$skill_op"
check_contains "or skill: resume command" "boss resume" "$skill_op"
check_contains "or skill: wait for operator" "Wait for the operator's own decision" "$skill_op"
check_contains "or skill: never answer" "Never answer" "$skill_op"
check_contains "or skill: never modify limits" "Never modify \`[limits]\`" "$skill_op"
check_contains "or skill: continue-extra" "continue-extra" "$skill_op"
check_contains "or skill: current window" "only for the current window" "$skill_op"
check_not_contains "or skill: no automatic answer instruction" "automatically answer" "$skill_op"
check_not_contains "or skill: no automatic resume instruction" "automatically resume the paused loop" "$skill_op"
check_not_contains "or skill: no config edit instruction" "edit \`[limits]\` in \`boss.toml\` to unblock" "$skill_op"
readme_op="$(cat "$ROOT/README.md")"
check_contains "or docs: README request command" "boss request [--project <path>] [--json]" "$readme_op"
check_contains "or docs: README answer command" "boss answer <id> <choice> [--extra-rounds <n>]" "$readme_op"
check_contains "or docs: README pending_request" "pending_request" "$readme_op"
check_contains "or docs: README budget_overrides" "budget_overrides" "$readme_op"
check_contains "or docs: README continue-extra" "continue-extra" "$readme_op"
check_contains "or docs: README current window only" "only for the current window" "$readme_op"
check_contains "or docs: README request lifecycle" "pending_operator_request" "$readme_op"
check_contains "or docs: README stop cancels" "cancels an open request" "$readme_op"
check_contains "or docs: README runtime file" "boss-request.sh" "$readme_op"
changelog_op="$(cat "$ROOT/CHANGELOG.md")"
check_contains "or changelog: release heading" "## 2.3.0" "$changelog_op"
check_contains "or changelog: operator requests" "operator request" "$changelog_op"
check_contains "or changelog: continue-extra" "continue-extra" "$changelog_op"
check_contains "or changelog: budget_overrides" "budget_overrides" "$changelog_op"
check_contains "or changelog: version" "\`BOSS_VERSION\` is \`2.3.0\`" "$changelog_op"

# 30. Foreground supervisor lifecycle, lock/status and stop.
new_stub_state supervisor-lifecycle
P_SUP="$TMP/proj-supervisor"
make_project "$P_SUP"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_SUPERVISOR_POLL_MS=50 \
  bash "$ROOT/runtime/bin/boss" supervise --project "$P_SUP" >"$STUB/sup.out" 2>"$STUB/sup.err" &
sup_pid=$!
wait_for_bg "supervisor: reaches idle" '[ -f "$P_SUP/.boss/supervisor.json" ] && [ "$(jq -r ".status // empty" "$P_SUP/.boss/supervisor.json")" = "idle" ]' "$sup_pid"
check_eq "supervisor: pid recorded" "$sup_pid" "$(jq -r '.pid' "$P_SUP/.boss/supervisor.json")"
sup_hash_before="$(sha256sum "$P_SUP/.boss/supervisor.json" | cut -d' ' -f1)"
err="$(run_boss_fail supervise --project "$P_SUP" 2>&1)"; rc=$?
check_eq "supervisor: second refused rc" "1" "$rc"
check_contains "supervisor: second refused token" "supervisor_locked" "$err"
check_eq "supervisor: second leaves state unchanged" "$sup_hash_before" "$(sha256sum "$P_SUP/.boss/supervisor.json" | cut -d' ' -f1)"
sup_status="$(run_boss status --project "$P_SUP" --json)"
check_eq "supervisor status: live true" "true" "$(printf '%s' "$sup_status" | jq -r '.supervisor.live')"
check_eq "supervisor status: idle" "idle" "$(printf '%s' "$sup_status" | jq -r '.supervisor.status')"
check_eq "supervisor status: pid" "$sup_pid" "$(printf '%s' "$sup_status" | jq -r '.supervisor.pid')"
sup_text="$(run_boss status --project "$P_SUP")"
check_contains "supervisor status text: live line" "supervisor: idle (pid $sup_pid) live" "$sup_text"
sup_help="$(run_boss --help 2>&1)"
check_contains "supervisor help: supervise verb" "boss supervise [--project <path>]" "$sup_help"
check_contains "supervisor journal: started" "supervisor started (pid $sup_pid)" "$(cat "$P_SUP/.boss/journal.md")"
check_contains "supervisor log: started" "supervisor started pid=$sup_pid" "$(cat "$P_SUP/.boss/supervisor.log")"
sup_stop="$(run_boss stop --project "$P_SUP" --json)"
check_eq "supervisor stop: marker requested" "true" "$(printf '%s' "$sup_stop" | jq -r '.supervisor_stop_requested')"
wait_bounded "$sup_pid" 10; sup_rc=$?
check_eq "supervisor stop: exits zero" "0" "$sup_rc"
check_eq "supervisor stop: state stopped" "stopped" "$(jq -r '.status' "$P_SUP/.boss/supervisor.json")"
check_eq "supervisor stop: stop reason" "operator_stop" "$(jq -r '.stop_reason' "$P_SUP/.boss/supervisor.json")"
check_eq "supervisor stop: status not live" "false" "$(run_boss status --project "$P_SUP" --json | jq -r '.supervisor.live')"
check_eq "supervisor stop: marker present until next start" "present" "$([ -f "$P_SUP/.boss/supervisor.stop" ] && echo present || echo absent)"
# Stale supervisor state is reported truthfully and a fresh start recovers it.
jq -n '{status: "running", pid: 999999, started_at: "2026-01-01T00:00:00+0000", updated_at: "2026-01-01T00:00:00+0000"}' >"$P_SUP/.boss/supervisor.json"
sup_stale="$(run_boss status --project "$P_SUP" --json)"
check_eq "supervisor stale: status" "stale" "$(printf '%s' "$sup_stale" | jq -r '.supervisor.status')"
check_eq "supervisor stale: flagged" "true" "$(printf '%s' "$sup_stale" | jq -r '.supervisor.stale')"
check_eq "supervisor stale: not live" "false" "$(printf '%s' "$sup_stale" | jq -r '.supervisor.live')"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_SUPERVISOR_POLL_MS=50 \
  bash "$ROOT/runtime/bin/boss" supervise --project "$P_SUP" >"$STUB/sup2.out" 2>"$STUB/sup2.err" &
sup_pid2=$!
wait_for_bg "supervisor: stale recovery starts" '[ -f "$P_SUP/.boss/supervisor.json" ] && [ "$(jq -r ".pid // 0" "$P_SUP/.boss/supervisor.json")" = "'"$sup_pid2"'" ] && [ "$(jq -r ".status // empty" "$P_SUP/.boss/supervisor.json")" = "idle" ]' "$sup_pid2"
check_eq "supervisor stale recovery: old stop token ignored" "$(cat "$P_SUP/.boss/supervisor.stop")" "$(jq -r '.stop_baseline' "$P_SUP/.boss/supervisor.json")"
run_boss stop --project "$P_SUP" --json >/dev/null
wait_bounded "$sup_pid2" 10 >/dev/null || true

# 31. Supervisor stop while waiting for an answer and while a child runs.
new_stub_state supervisor-stop-wait
SUP_GATE="$TMP/sup-gate.sh"
cat >"$SUP_GATE" <<'EOF'
#!/usr/bin/env bash
if [ -f "$PWD/fixed" ]; then echo "2 passed, 0 failed"; exit 0; fi
echo "1 passed, 1 failed"; exit 1
EOF
chmod +x "$SUP_GATE"
P_SUP_SW="$TMP/proj-supervisor-stop-wait"
make_project "$P_SUP_SW" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
sed -i "s|^command = .*|command = \"$SUP_GATE\"|" "$P_SUP_SW/boss.toml"
printf -- '- [ ] sup-sw — pending\n' >"$P_SUP_SW/openspec/queue.md"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_SUP_SW" --once --json)"
sw_id="$(jq -r '.pending_request.id // empty' "$P_SUP_SW/.boss/state.json")"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_SUPERVISOR_POLL_MS=50 \
  bash "$ROOT/runtime/bin/boss" supervise --project "$P_SUP_SW" >"$STUB/sw.out" 2>"$STUB/sw.err" &
sw_pid=$!
wait_for_bg "supervisor stop-wait: waiting request" '[ -f "$P_SUP_SW/.boss/supervisor.json" ] && [ "$(jq -r ".status // empty" "$P_SUP_SW/.boss/supervisor.json")" = "waiting_request" ] && [ "$(jq -r ".waiting_request_id // empty" "$P_SUP_SW/.boss/supervisor.json")" = "'"$sw_id"'" ]' "$sw_pid"
sup_sw_status="$(run_boss status --project "$P_SUP_SW" --json)"
check_eq "supervisor waiting status: status" "waiting_request" "$(printf '%s' "$sup_sw_status" | jq -r '.supervisor.status')"
check_eq "supervisor waiting status: request id" "$sw_id" "$(printf '%s' "$sup_sw_status" | jq -r '.supervisor.waiting_request_id')"
check_contains "supervisor waiting status text: request id" "waiting_request=$sw_id" "$(run_boss status --project "$P_SUP_SW")"
run_boss stop --project "$P_SUP_SW" --json >/dev/null
wait_bounded "$sw_pid" 10 >/dev/null || true
check_eq "supervisor stop-wait: request cancelled" "null" "$(jq -r '.pending_request // "null"' "$P_SUP_SW/.boss/state.json")"
check_eq "supervisor stop-wait: supervisor stopped" "stopped" "$(jq -r '.status' "$P_SUP_SW/.boss/supervisor.json")"
check_eq "supervisor stop-wait: paused state" "true" "$(jq -r '.paused' "$P_SUP_SW/.boss/state.json")"

new_stub_state supervisor-stop-child
P_SUP_SC="$TMP/proj-supervisor-stop-child"
make_project "$P_SUP_SC"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_SUP_SC/boss.toml"
printf -- '- [ ] sup-sc — pending\n' >"$P_SUP_SC/openspec/queue.md"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_SUPERVISOR_POLL_MS=50 HERDR_APPLY_SLEEP_S=2 \
  bash "$ROOT/runtime/bin/boss" supervise --project "$P_SUP_SC" >"$STUB/sc.out" 2>"$STUB/sc.err" &
sc_pid=$!
wait_for_bg "supervisor stop-child: apply phase reached" '[ -f "$P_SUP_SC/.boss/state.json" ] && [ "$(jq -r ".phase // empty" "$P_SUP_SC/.boss/state.json")" = "apply" ]' "$sc_pid"
kill -TERM "$sc_pid"
wait_for_bg "supervisor stop-child: stop through signal" '[ -f "$P_SUP_SC/.boss/supervisor.stop" ]' "$sc_pid"
check_eq "supervisor stop-child: status while waiting" "stopping" "$(run_boss status --project "$P_SUP_SC" --json | jq -r '.supervisor.status')"
check_eq "supervisor stop-child: run lock still held" "true" "$(run_boss status --project "$P_SUP_SC" --json | jq -r '.lock.held')"
wait_bounded "$sc_pid" 15; sc_rc=$?
check_eq "supervisor stop-child: exits zero" "0" "$sc_rc"
check_eq "supervisor stop-child: supervisor stopped" "stopped" "$(jq -r '.status' "$P_SUP_SC/.boss/supervisor.json")"
check_eq "supervisor stop-child: no archive" "0" "$(git -C "$P_SUP_SC" log --oneline --grep='archive sup-sc' | wc -l | tr -d ' ')"
check_eq "supervisor stop-child: paused" "true" "$(jq -r '.paused' "$P_SUP_SC/.boss/state.json")"
check_eq "supervisor stop-child: one child only" "1" "$(grep -c 'child mode=' "$P_SUP_SC/.boss/supervisor.log" || true)"
check_eq "supervisor stop-child: branch remains inspectable" "boss/sup-sc" "$(git -C "$P_SUP_SC" branch --show-current)"

# 32. Supervisor waits without auto-answer, then auto-resumes after boss answer;
# operator inspect exits cleanly.
new_stub_state supervisor-answer
P_SUP_ANS="$TMP/proj-supervisor-answer"
make_project "$P_SUP_ANS" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
sed -i "s|^command = .*|command = \"$SUP_GATE\"|" "$P_SUP_ANS/boss.toml"
printf -- '- [ ] sup-ans — pending\n' >"$P_SUP_ANS/openspec/queue.md"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_SUP_ANS" --once --json)"
ans_sup_id="$(jq -r '.pending_request.id // empty' "$P_SUP_ANS/.boss/state.json")"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_SUPERVISOR_POLL_MS=50 HERDR_NEVER_FIX=0 \
  bash "$ROOT/runtime/bin/boss" supervise --project "$P_SUP_ANS" >"$STUB/ans.out" 2>"$STUB/ans.err" &
ans_pid=$!
wait_for_bg "supervisor answer: waiting request" '[ -f "$P_SUP_ANS/.boss/supervisor.json" ] && [ "$(jq -r ".status // empty" "$P_SUP_ANS/.boss/supervisor.json")" = "waiting_request" ] && [ "$(jq -r ".waiting_request_id // empty" "$P_SUP_ANS/.boss/supervisor.json")" = "'"$ans_sup_id"'" ]' "$ans_pid"
sleep 0.2
check_eq "supervisor answer: no auto answer" "pending" "$(jq -r '.pending_request.status' "$P_SUP_ANS/.boss/state.json")"
check_eq "supervisor answer: no work before answer" "0" "$(grep -c 'detected answer' "$P_SUP_ANS/.boss/journal.md" || true)"
run_boss answer "$ans_sup_id" continue --project "$P_SUP_ANS" --json >/dev/null
wait_for_bg "supervisor answer: auto-resume archives" '[ -f "$P_SUP_ANS/.boss/state.json" ] && [ "$(jq -r ".active_change // empty" "$P_SUP_ANS/.boss/state.json")" = "" ] && [ "$(jq -r ".status // empty" "$P_SUP_ANS/.boss/state.json")" = "idle" ] && [ "$(jq -r ".status // empty" "$P_SUP_ANS/.boss/supervisor.json")" = "idle" ]' "$ans_pid"
check_eq "supervisor answer: resume journal once" "1" "$(grep -c 'detected answer for operator request' "$P_SUP_ANS/.boss/journal.md" || true)"
check_eq "supervisor answer: resume child finished" "1" "$(grep -c 'supervisor child (resume) exited code 0 outcome no_next_change' "$P_SUP_ANS/.boss/journal.md" || true)"
check_eq "supervisor answer: archived change" "1" "$(ls -d "$P_SUP_ANS"/openspec/changes/archive/*-sup-ans 2>/dev/null | wc -l | tr -d ' ')"
check_eq "supervisor answer: fix dispatched and gate green" "present" "$([ -f "$P_SUP_ANS/fixed" ] && echo present || echo absent)"
run_boss stop --project "$P_SUP_ANS" --json >/dev/null
wait_bounded "$ans_pid" 10 >/dev/null || true

new_stub_state supervisor-inspect
P_SUP_INSP="$TMP/proj-supervisor-inspect"
make_project "$P_SUP_INSP" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 5'
sed -i "s|^command = .*|command = \"$SUP_GATE\"|" "$P_SUP_INSP/boss.toml"
printf -- '- [ ] sup-insp — pending\n' >"$P_SUP_INSP/openspec/queue.md"
out="$(HERDR_NEVER_FIX=1 run_boss run --project "$P_SUP_INSP" --once --json)"
insp_id="$(jq -r '.pending_request.id // empty' "$P_SUP_INSP/.boss/state.json")"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_SUPERVISOR_POLL_MS=50 \
  bash "$ROOT/runtime/bin/boss" supervise --project "$P_SUP_INSP" >"$STUB/insp.out" 2>"$STUB/insp.err" &
insp_pid=$!
wait_for_bg "supervisor inspect: waiting request" '[ -f "$P_SUP_INSP/.boss/supervisor.json" ] && [ "$(jq -r ".status // empty" "$P_SUP_INSP/.boss/supervisor.json")" = "waiting_request" ]' "$insp_pid"
run_boss answer "$insp_id" inspect --project "$P_SUP_INSP" --json >/dev/null
wait_bounded "$insp_pid" 10; insp_rc=$?
check_eq "supervisor inspect: exits zero" "0" "$insp_rc"
check_eq "supervisor inspect: stopped state" "stopped" "$(jq -r '.status' "$P_SUP_INSP/.boss/supervisor.json")"
check_eq "supervisor inspect: stop reason" "operator_inspect" "$(jq -r '.stop_reason' "$P_SUP_INSP/.boss/supervisor.json")"
check_eq "supervisor inspect: child outcome" "operator_inspect" "$(jq -r '.child_outcome' "$P_SUP_INSP/.boss/supervisor.json")"
check_eq "supervisor inspect: request consumed" "null" "$(jq -r '.pending_request // "null"' "$P_SUP_INSP/.boss/state.json")"
check_eq "supervisor inspect: stays paused" "true" "$(jq -r '.paused' "$P_SUP_INSP/.boss/state.json")"

# 33. Idle queue watching, crash retry/backoff and run-lock wait.
new_stub_state supervisor-idle
P_SUP_IDLE="$TMP/proj-supervisor-idle"
make_project "$P_SUP_IDLE"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_SUPERVISOR_POLL_MS=50 \
  bash "$ROOT/runtime/bin/boss" supervise --project "$P_SUP_IDLE" >"$STUB/idle.out" 2>"$STUB/idle.err" &
idle_pid=$!
wait_for_bg "supervisor idle: idle state" '[ -f "$P_SUP_IDLE/.boss/supervisor.json" ] && [ "$(jq -r ".status // empty" "$P_SUP_IDLE/.boss/supervisor.json")" = "idle" ] && grep -q "supervisor idle" "$P_SUP_IDLE/.boss/journal.md"' "$idle_pid"
idle_journal_lines="$(wc -l <"$P_SUP_IDLE/.boss/journal.md" | tr -d ' ')"
sleep 0.25
check_eq "supervisor idle: journal quiet" "$idle_journal_lines" "$(wc -l <"$P_SUP_IDLE/.boss/journal.md" | tr -d ' ')"
check_eq "supervisor idle: one idle line" "1" "$(grep -c 'supervisor idle' "$P_SUP_IDLE/.boss/journal.md" || true)"
printf -- '- [ ] sup-idle — pending\n' >"$P_SUP_IDLE/openspec/queue.md"
wait_for_bg "supervisor idle: picks up new queue work" 'ls -d "$P_SUP_IDLE"/openspec/changes/archive/*-sup-idle >/dev/null 2>&1' "$idle_pid"
check_eq "supervisor idle: archived new work" "1" "$(ls -d "$P_SUP_IDLE"/openspec/changes/archive/*-sup-idle 2>/dev/null | wc -l | tr -d ' ')"
run_boss stop --project "$P_SUP_IDLE" --json >/dev/null
wait_bounded "$idle_pid" 10 >/dev/null || true

new_stub_state supervisor-retry
P_SUP_FAIL="$TMP/proj-supervisor-fail"
make_project "$P_SUP_FAIL"
sed -i 's|^timeout_s = .*|timeout_s = 0|' "$P_SUP_FAIL/boss.toml"
printf -- '- [ ] sup-fail — pending\n' >"$P_SUP_FAIL/openspec/queue.md"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_SUPERVISOR_POLL_MS=20 BOSS_SUPERVISOR_RETRY_BASE_MS=10 BOSS_SUPERVISOR_RETRY_MAX_MS=20 BOSS_SUPERVISOR_MAX_RETRIES=2 \
  bash "$ROOT/runtime/bin/boss" supervise --project "$P_SUP_FAIL" >"$STUB/fail.out" 2>"$STUB/fail.err" &
fail_pid=$!
wait_bounded "$fail_pid" 10; fail_rc=$?
check_eq "supervisor retry: exits nonzero after cap" "1" "$fail_rc"
check_eq "supervisor retry: failed state" "failed" "$(jq -r '.status' "$P_SUP_FAIL/.boss/supervisor.json")"
check_eq "supervisor retry: attempt count" "3" "$(jq -r '.retry_attempt' "$P_SUP_FAIL/.boss/supervisor.json")"
check_eq "supervisor retry: last error recorded" "true" "$(jq -r '(.last_error // "") | length > 0' "$P_SUP_FAIL/.boss/supervisor.json")"
check_eq "supervisor retry: three child attempts" "3" "$(grep -c 'supervisor child (run) exited code 1' "$P_SUP_FAIL/.boss/journal.md" || true)"
check_contains "supervisor retry: retry journal 1" "supervisor retry 1/2 scheduled" "$(cat "$P_SUP_FAIL/.boss/journal.md")"
check_contains "supervisor retry: retry journal 2" "supervisor retry 2/2 scheduled" "$(cat "$P_SUP_FAIL/.boss/journal.md")"
check_contains "supervisor retry: failed journal" "supervisor failed after 3 failed child attempt" "$(cat "$P_SUP_FAIL/.boss/journal.md")"

new_stub_state supervisor-runlock
P_SUP_LOCK="$TMP/proj-supervisor-runlock"
make_project "$P_SUP_LOCK"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_SUP_LOCK/boss.toml"
printf -- '- [ ] sup-lock — pending\n' >"$P_SUP_LOCK/openspec/queue.md"
mkdir -p "$P_SUP_LOCK/.boss"
(
  flock -x 8
  printf '%s\n' "$BASHPID" >"$P_SUP_LOCK/.boss/run.lock"
  touch "$STUB/lock-ready"
  wait_for '[ -f "$STUB/lock-release" ]'
) 8<>"$P_SUP_LOCK/.boss/run.lock" &
lock_pid=$!
wait_for_bg "supervisor run-locked: holder ready" '[ -f "$STUB/lock-ready" ]' "$lock_pid"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_SUPERVISOR_POLL_MS=50 BOSS_SUPERVISOR_RETRY_BASE_MS=10 BOSS_SUPERVISOR_MAX_RETRIES=2 \
  bash "$ROOT/runtime/bin/boss" supervise --project "$P_SUP_LOCK" >"$STUB/lock.out" 2>"$STUB/lock.err" &
lock_sup_pid=$!
wait_for_bg "supervisor run-locked: waits without retry cap" '[ -f "$P_SUP_LOCK/.boss/supervisor.json" ] && [ "$(jq -r ".last_error // empty" "$P_SUP_LOCK/.boss/supervisor.json")" = "run_locked" ] && [ "$(jq -r ".retry_attempt // 0" "$P_SUP_LOCK/.boss/supervisor.json")" = "0" ]' "$lock_sup_pid"
sleep 0.3
check_eq "supervisor run-locked: holder shown" "$lock_pid" "$(jq -r '.lock_owner_pid' "$P_SUP_LOCK/.boss/supervisor.json")"
check_eq "supervisor run-locked: JSON holder shown" "$lock_pid" "$(run_boss status --project "$P_SUP_LOCK" --json | jq -r '.lock.owner_pid')"
check_contains "supervisor run-locked: text holder shown" "owner_pid=$lock_pid" "$(run_boss status --project "$P_SUP_LOCK")"
check_eq "supervisor run-locked: no child starts while held" "0" "$(grep -c 'child mode=' "$P_SUP_LOCK/.boss/supervisor.log" || true)"
check_eq "supervisor run-locked: no active child while held" "null" "$(jq -r '.child_pid' "$P_SUP_LOCK/.boss/supervisor.json")"
touch "$STUB/lock-release"
wait "$lock_pid" 2>/dev/null || true
wait_for_bg "supervisor run-locked: advances after lock release" 'ls -d "$P_SUP_LOCK"/openspec/changes/archive/*-sup-lock >/dev/null 2>&1 && grep -q "outcome=no_next_change" "$P_SUP_LOCK/.boss/supervisor.log"' "$lock_sup_pid"
check_eq "supervisor run-locked: one child completed" "1" "$(grep -c 'child mode=' "$P_SUP_LOCK/.boss/supervisor.log" || true)"
check_eq "supervisor run-locked: retry cap untouched" "0" "$(jq -r '.retry_attempt' "$P_SUP_LOCK/.boss/supervisor.json")"
check_eq "supervisor run-locked: one wait journal line" "1" "$(grep -c 'waiting for the project run lock (run_locked)' "$P_SUP_LOCK/.boss/journal.md" || true)"
run_boss stop --project "$P_SUP_LOCK" --json >/dev/null
wait_bounded "$lock_sup_pid" 10 >/dev/null || true

# A live suite owns both locks through its process group's shutdown.
new_stub_state supervisor-live-suite
P_LIVE="$TMP/proj-live-suite"
make_project "$P_LIVE"
seed_change "$P_LIVE" live-suite
git -C "$P_LIVE" add openspec/changes/live-suite
git -C "$P_LIVE" commit -qm "seed live suite"
seed_quota_active_state "$P_LIVE" live-suite test
cat >"$STUB/long-suite" <<'EOF'
#!/usr/bin/env bash
trap '' TERM
sleep 30 &
printf '%s\n' "$!" >"$PWD/.boss/test-descendant"
wait
EOF
chmod +x "$STUB/long-suite"
sed -i "s|^command = .*|command = \"$STUB/long-suite\"|; s|^timeout_s = .*|timeout_s = 30|" "$P_LIVE/boss.toml"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" HERDR_ENV=1 \
  BOSS_SUPERVISOR_POLL_MS=50 bash "$ROOT/runtime/bin/boss" supervise --project "$P_LIVE" >"$STUB/out" 2>"$STUB/err" &
live_pid=$!
wait_for_bg "live suite: descendant started" '[ -s "$P_LIVE/.boss/test-descendant" ]' "$live_pid"
live_descendant="$(cat "$P_LIVE/.boss/test-descendant")"
kill -TERM "$live_pid"
wait_for_bg "live suite: still stopping" '[ -f "$P_LIVE/.boss/supervisor.stop" ] && [ "$(jq -r .status "$P_LIVE/.boss/test-operation.json")" = stopping ]' "$live_pid"
check_eq "live suite: CLI reports stopping" "stopping" "$(run_boss stop --project "$P_LIVE" --json | jq -r .status)"
check_contains "live suite: text reports stopping" "status: stopping" "$(run_boss status --project "$P_LIVE")"
check_contains "live suite: overlapping start refused" "run_locked" "$(run_boss_fail run --project "$P_LIVE" --once)"
wait_bounded "$live_pid" 15; live_rc=$?
check_eq "live suite: supervisor clean stop" "0" "$live_rc"
check_eq "live suite: cancelled operation" "interrupted" "$(jq -r .status "$P_LIVE/.boss/test-operation.json")"
check_eq "live suite: descendant cannot execute" "0" "$(ps -o stat= -p "$live_descendant" | awk 'NF && $1 !~ /^Z/ { n++ } END {print n+0}')"
check_eq "live suite: no previous interrupted pass" "null" "$(jq -r .last_test "$P_LIVE/.boss/state.json")"
check_eq "live suite: locks released" "true" "$(if flock -n "$P_LIVE/.boss/run.lock" -c : && flock -n "$STATE/locks/suite.lock" -c :; then echo true; fi)"
# Simulate stale recorded activity after the process group has exited.
jq '.status = "running"' "$P_LIVE/.boss/test-operation.json" >"$STUB/stale.json"
mv "$STUB/stale.json" "$P_LIVE/.boss/test-operation.json"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_LIVE/boss.toml"
out="$(run_boss run --project "$P_LIVE" --once --json)"
check_eq "live suite: restart runs a fresh gate" "pass" "$(jq -r '.last_result.status // "" | if . == "archived" then "pass" else . end' <<<"$out")"
check_eq "live suite: restart archives change" "live-suite" "$(jq -r '.archived[0].change' <<<"$out")"

# Stop while a separate project's suite has ownership.
new_stub_state supervisor-foreign-suite-lock
P_FOREIGN="$TMP/proj-foreign-suite-wait"
make_project "$P_FOREIGN"
seed_quota_active_state "$P_FOREIGN" foreign-suite test
mkdir -p "$STATE/locks"
(
  flock -x 9
  printf '{"project":"other-project","pid":%s}\n' "$BASHPID" >"$STATE/locks/suite.lock"
  touch "$STUB/foreign-ready"
  wait_for '[ -f "$STUB/foreign-release" ]'
) 9<>"$STATE/locks/suite.lock" &
foreign_pid=$!
wait_for_bg "foreign suite: holder ready" '[ -f "$STUB/foreign-ready" ]' "$foreign_pid"
run_boss_bg supervise --project "$P_FOREIGN" >"$STUB/out" 2>"$STUB/err" &
foreign_sup=$!
wait_for_bg "foreign suite: acceptance waits" '[ -f "$P_FOREIGN/.boss/test-operation.json" ] && [ "$(jq -r .status "$P_FOREIGN/.boss/test-operation.json")" = waiting_suite_lock ]' "$foreign_sup"
check_eq "foreign suite: start time absent while waiting" "null" "$(jq -r .started_at "$P_FOREIGN/.boss/test-operation.json")"
check_eq "foreign suite: live holder shown" "other-project" "$(run_boss status --project "$P_FOREIGN" --json | jq -r '.current_test.holder.project')"
check_contains "foreign suite: text describes the wait" "test: waiting for suite lock" "$(run_boss status --project "$P_FOREIGN")"
run_boss stop --project "$P_FOREIGN" --json >/dev/null
wait_bounded "$foreign_sup" 5; foreign_rc=$?
check_eq "foreign suite: supervisor exits before holder releases" "0" "$foreign_rc"
check_eq "foreign suite: only wait cancelled" "interrupted" "$(jq -r .status "$P_FOREIGN/.boss/test-operation.json")"
check_eq "foreign suite: unrelated lock still held" "true" "$(if ! flock -n "$STATE/locks/suite.lock" -c :; then echo true; fi)"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|; s|^timeout_s = .*|timeout_s = 1|' "$P_FOREIGN/boss.toml"
run_boss_bg run --project "$P_FOREIGN" --once --json >"$STUB/wait-budget" 2>"$STUB/wait-budget.err" &
test_budget_pid=$!
wait_for_bg "foreign suite: second attempt waits again" '[ "$(jq -r .status "$P_FOREIGN/.boss/test-operation.json")" = waiting_suite_lock ]' "$test_budget_pid"
sleep 1.2
touch "$STUB/foreign-release"
wait "$foreign_pid" 2>/dev/null || true
wait_bounded "$test_budget_pid" 12
check_eq "foreign suite: lock wait does not spend test timeout" "pass" "$(jq -r .last_test.result "$STUB/wait-budget")"

# The queue mode keeps archive progress across replacement children.
new_stub_state queue-drain
P_DRAIN="$TMP/proj-queue-drain"
make_project "$P_DRAIN"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_DRAIN/boss.toml"
printf 'Keep improving the project.\n' >"$P_DRAIN/openspec/goal.md"
printf -- '- [ ] drain-one — pending\n- [ ] drain-two — pending\n' >"$P_DRAIN/openspec/queue.md"
seed_change "$P_DRAIN" drain-one
git -C "$P_DRAIN" add openspec
git -C "$P_DRAIN" commit -qm "seed queue"
seed_quota_active_state "$P_DRAIN" drain-one test
run_id="fixture-queue"
jq --arg id "$run_id" '.queue_run = {id:$id, archived:[{change:"previous-child"}]}' \
  "$P_DRAIN/.boss/state.json" >"$STUB/state"
mv "$STUB/state" "$P_DRAIN/.boss/state.json"
BOSS_QUEUE_LAUNCH_ID="$run_id" BOSS_SUPERVISOR_POLL_MS=50 run_boss_bg supervise --project "$P_DRAIN" >"$STUB/out" 2>"$STUB/err" &
drain_pid=$!
wait_bounded "$drain_pid" 60; drain_rc=$?
check_eq "queue drain: supervisor exits" "0" "$drain_rc"
check_eq "queue drain: terminal outcome" "queue_drained" "$(jq -r .status "$P_DRAIN/.boss/supervisor.json")"
check_eq "queue drain: persisted progress and order" "previous-child,drain-one,drain-two" "$(jq -r '.queue_run.archived | map(.change) | join(",")' "$P_DRAIN/.boss/state.json")"
check_eq "queue drain: no goal-derived change" "2" "$(grep -c ' — done$' "$P_DRAIN/openspec/queue.md")"
check_eq "queue drain: archive count belongs to run" "3" "$(jq -r .archived_count "$P_DRAIN/.boss/supervisor.json")"
BOSS_QUEUE_LAUNCH_ID="empty-queue" run_boss supervise --project "$P_DRAIN" >/dev/null
check_eq "queue drain: empty queue completes" "0" "$(jq -r .archived_count "$P_DRAIN/.boss/supervisor.json")"

new_stub_state queue-launch
P_LAUNCH="$TMP/proj-queue-launch"
make_project "$P_LAUNCH"
seed_change "$P_LAUNCH" launch-one
git -C "$P_LAUNCH" add openspec
git -C "$P_LAUNCH" commit -qm "seed launch"
seed_quota_active_state "$P_LAUNCH" launch-one test
jq '.last_test = {result:"pass", log:"historical.log"}' "$P_LAUNCH/.boss/state.json" >"$STUB/historical"
mv "$STUB/historical" "$P_LAUNCH/.boss/state.json"
cat >"$STUB/wait-suite" <<'EOF'
#!/usr/bin/env bash
echo "fixture test progress"
while [ ! -f .boss/allow-suite ]; do sleep 0.05; done
echo "2 passed, 0 failed"
EOF
chmod +x "$STUB/wait-suite"
sed -i "s|^command = .*|command = \"$STUB/wait-suite\"|; s|^timeout_s = .*|timeout_s = 30|" "$P_LAUNCH/boss.toml"
run_boss_bg queue run --project "$P_LAUNCH" --json >"$STUB/start-one" &
launch_one=$!
run_boss_bg queue run --project "$P_LAUNCH" --json >"$STUB/start-two" &
launch_two=$!
wait_bounded "$launch_one" 12; one_rc=$?
wait_bounded "$launch_two" 12; two_rc=$?
check_eq "queue launch: both callers return" "0/0" "$one_rc/$two_rc"
check_eq "queue launch: same owner" "$(jq -r .run_id "$STUB/start-one")" "$(jq -r .run_id "$STUB/start-two")"
check_eq "queue launch: one supervised start" "1" "$(grep -c 'supervisor started' "$P_LAUNCH/.boss/supervisor.log" || true)"
wait_for_bg "queue launch: test proceeds after both callers exit" '[ -f "$P_LAUNCH/.boss/test-operation.json" ] && [ "$(jq -r .status "$P_LAUNCH/.boss/test-operation.json")" = running ]'
live_status="$(run_boss status --project "$P_LAUNCH" --json)"
check_eq "live status: tests running" "tests_running" "$(jq -r .activity <<<"$live_status")"
check_eq "live status: log is different from last test" "true" "$(jq -r '.current_test.log != .last_test.log' <<<"$live_status")"
wait_for_bg "live status: elapsed time increases" '[ "$(run_boss status --project "$P_LAUNCH" --json | jq -r .current_test.elapsed_s)" -gt "$(jq -r .current_test.elapsed_s <<<"$live_status")" ]'
view_run="$(jq -er .run_id "$STUB/start-one")"
view_tab="$(jq -er .status_tab.tab_id "$STUB/start-one")"
check_eq "queue view: both calls reuse tab" "$view_tab" "$(jq -r .status_tab.tab_id "$STUB/start-two")"
check_eq "queue view: just one no-focus tab" "1" "$(grep -c -- '--label Boss queue --no-focus' "$HERDR_STUB_LOG" || true)"
run_boss_bg __queue-view-watch "$P_LAUNCH" "$view_run" "$view_tab" >"$STUB/watch-text" &
view_pid=$!
wait_for_bg "queue view: active test output shown" 'grep -q "fixture test progress" "$STUB/watch-text"' "$view_pid"
rm "$STUB/queue-tab"
run_boss queue run --project "$P_LAUNCH" --json >"$STUB/reopen"
check_eq "queue view: reopened for the same run" "$view_run" "$(jq -r '.status_tab.run_id' "$STUB/reopen")"
check_eq "queue view: missing tab recreated once" "2" "$(grep -c -- '--label Boss queue --no-focus' "$HERDR_STUB_LOG" || true)"
touch "$P_LAUNCH/.boss/allow-suite"
wait_for_bg "queue launch: detached run drains" '[ "$(jq -r .status "$P_LAUNCH/.boss/supervisor.json")" = queue_drained ]'
check_eq "live status: queue drained" "queue_drained" "$(run_boss status --project "$P_LAUNCH" --json | jq -r .activity)"
wait_bounded "$view_pid" 10
check_contains "queue view: terminal count shown" "Queue drained · 1 archived" "$(cat "$STUB/watch-text")"
P_NO_VIEW="$TMP/proj-queue-no-view"
make_project "$P_NO_VIEW"
view_result="$(HERDR_STUB_PANE_RUN_FAIL=1 run_boss queue run --project "$P_NO_VIEW" --json)"
check_eq "queue view: pane failure reported separately" "unavailable" "$(jq -r .status_tab.status <<<"$view_result")"
wait_for_bg "queue view: CLI works without tab" '[ "$(run_boss status --project "$P_NO_VIEW" --json | jq -r .activity)" = queue_drained ]'

new_stub_state queue-existing-owners
P_OWNER="$TMP/proj-queue-owner"
make_project "$P_OWNER"
seed_quota_active_state "$P_OWNER" foreground-one test
sed -i "s|^command = .*|command = \"$TMP/run-queue-launch/wait-suite\"|; s|^timeout_s = .*|timeout_s = 30|" "$P_OWNER/boss.toml"
run_boss_bg run --project "$P_OWNER" --once --json >"$STUB/foreground" &
owner_pid=$!
wait_for_bg "queue launch: standalone gate runs" '[ -f "$P_OWNER/.boss/test-operation.json" ] && [ "$(jq -r .status "$P_OWNER/.boss/test-operation.json")" = running ]' "$owner_pid"
check_eq "queue launch: keep existing foreground owner" "existing/foreground" "$(run_boss queue run --project "$P_OWNER" --json | jq -r '.action + "/" + .mode')"
run_boss stop --project "$P_OWNER" >/dev/null
wait_bounded "$owner_pid" 10
P_WATCH="$TMP/proj-existing-watch"
make_project "$P_WATCH"
run_boss_bg supervise --project "$P_WATCH" >"$STUB/watch" 2>&1 &
watch_pid=$!
wait_for_bg "queue launch: continuous owner ready" '[ -f "$P_WATCH/.boss/supervisor.json" ] && [ "$(jq -r .status "$P_WATCH/.boss/supervisor.json")" = idle ]' "$watch_pid"
check_eq "queue launch: keep existing continuous owner" "existing/continuous" "$(run_boss queue run --project "$P_WATCH" --json | jq -r '.action + "/" + .mode')"
run_boss stop --project "$P_WATCH" >/dev/null
wait_bounded "$watch_pid" 10

new_stub_state queue-startup-race
P_RACE="$TMP/proj-queue-startup-race"
make_project "$P_RACE"
printf -- '- [ ] race-one — pending\n' >"$P_RACE/openspec/queue.md"
mkdir -p "$P_RACE/.boss"
cat >"$STUB/delayed-supervisor" <<'EOF'
#!/usr/bin/env bash
touch .boss/launcher-entered
while [ ! -f .boss/launcher-release ]; do sleep 0.05; done
exec bash "$QUEUE_TEST_RUNTIME" "$@"
EOF
QUEUE_TEST_RUNTIME="$ROOT/runtime/bin/boss" PATH="$BIN:$PATH" HOME="$HOMEDIR" \
  BOSS_STATE_DIR="$STATE" HERDR_ENV=1 python3 "$ROOT/runtime/lib/boss_process.py" start-queue "$P_RACE" "$STUB/delayed-supervisor" 8 >"$STUB/race" &
race_pid=$!
wait_for_bg "queue launch: start in flight before supervisor lock" '[ -f "$P_RACE/.boss/launcher-entered" ]' "$race_pid"
run_boss stop --project "$P_RACE" >/dev/null
touch "$P_RACE/.boss/launcher-release"
wait_bounded "$race_pid" 10
wait_for_bg "queue launch: newer stop honored" '[ -f "$P_RACE/.boss/supervisor.json" ] && [ "$(jq -r .status "$P_RACE/.boss/supervisor.json")" = stopped ]'
check_eq "queue launch: newer stop prevents child" "0" "$(grep -c 'child mode=' "$P_RACE/.boss/supervisor.log" || true)"

P_FAILED_START="$TMP/proj-queue-start-failure"
make_project "$P_FAILED_START"
printf 'exit 42\n' >"$STUB/fails"
start_failure="$(python3 "$ROOT/runtime/lib/boss_process.py" start-queue "$P_FAILED_START" "$STUB/fails" 3)"
check_eq "queue launch: failure has explicit status" "startup_failed" "$(jq -r .status <<<"$start_failure")"
check_eq "queue launch: no fabricated supervisor state" "false" "$(if [ -f "$P_FAILED_START/.boss/supervisor.json" ]; then echo true; else echo false; fi)"

mkdir -p "$P_FAILED_START/.boss"
printf '{"pid":999999,"mode":"queue","status":"running","run_id":"stale-fixture"}\n' >"$P_FAILED_START/.boss/supervisor.json"
check_eq "queue launch: recover stale run identity" "stale-fixture" "$(run_boss queue run --project "$P_FAILED_START" --json | jq -r .run_id)"
wait_for_bg "queue launch: recovered empty queue drains" '[ "$(jq -r .status "$P_FAILED_START/.boss/supervisor.json")" = queue_drained ]'

new_stub_state queue-request
P_QUEUE_REQUEST="$TMP/proj-queue-request"
make_project "$P_QUEUE_REQUEST" $'[limits]\nmax_apply_fix_rounds = 1'
printf -- '- [ ] queue-request — pending\n' >"$P_QUEUE_REQUEST/openspec/queue.md"
printf 'Keep improving the project.\n' >"$P_QUEUE_REQUEST/openspec/goal.md"
git -C "$P_QUEUE_REQUEST" add openspec
git -C "$P_QUEUE_REQUEST" commit -qm "seed queue and goal"
HERDR_NEVER_FIX=1 run_boss run --project "$P_QUEUE_REQUEST" --once --json >/dev/null 2>"$STUB/pause"
queue_request_id="$(jq -er .pending_request.id "$P_QUEUE_REQUEST/.boss/state.json")"
request_start="$(HERDR_NEVER_FIX=0 BOSS_SUPERVISOR_POLL_MS=50 run_boss queue run --project "$P_QUEUE_REQUEST" --json)"
wait_for_bg "queue request: existing request is visible" '[ "$(jq -r .status "$P_QUEUE_REQUEST/.boss/supervisor.json")" = waiting_request ]'
request_repeat="$(run_boss queue run --project "$P_QUEUE_REQUEST" --json)"
check_eq "queue request: still the same run" "$(jq -r .run_id <<<"$request_start")" "$(jq -r .run_id <<<"$request_repeat")"
check_eq "queue request: still the same request" "$queue_request_id" "$(jq -r .waiting_request_id <<<"$request_repeat")"
check_eq "queue request: no child while unanswered" "0" "$(grep -c 'child mode=' "$P_QUEUE_REQUEST/.boss/supervisor.log" || true)"
run_boss answer "$queue_request_id" continue --project "$P_QUEUE_REQUEST" --json >/dev/null
wait_for_bg "queue request: stays in queue mode after answer" '[ "$(jq -r .status "$P_QUEUE_REQUEST/.boss/supervisor.json")" = queue_drained ]'
check_eq "queue request: one child resumes the answer" "1" "$(grep -c 'child mode=resume .*outcome=queue_drained' "$P_QUEUE_REQUEST/.boss/supervisor.log" || true)"
check_eq "queue request: one change completed" "1" "$(jq -r .archived_count "$P_QUEUE_REQUEST/.boss/supervisor.json")"

new_stub_state unattended-config
P_UNATT_CFG="$TMP/proj-unattended-config"
make_project "$P_UNATT_CFG"
check_eq "unattended config: missing values default to zero" "0/0" "$(run_boss config-json --project "$P_UNATT_CFG" | jq -r '.unattended | "\(.extra_test_fix_windows)/\(.extra_review_windows)"')"
write_config "$P_UNATT_CFG" $'[unattended]\nextra_test_fix_windows = 2'
check_eq "unattended config: keys resolve independently" "2/0" "$(run_boss config-json --project "$P_UNATT_CFG" | jq -r '.unattended | "\(.extra_test_fix_windows)/\(.extra_review_windows)"')"
for invalid_allowance in -1 0.5 1.0 true; do
  write_config "$P_UNATT_CFG" "$(printf '[unattended]\nextra_review_windows = %s' "$invalid_allowance")"
  err="$(run_boss_fail queue run --project "$P_UNATT_CFG")"; rc=$?
  check_eq "unattended config: $invalid_allowance rejected at startup" "1" "$rc"
  check_contains "unattended config: $invalid_allowance names the key" "unattended.extra_review_windows" "$err"
done
check_eq "unattended config: invalid startup creates no supervisor" "absent" "$([ -f "$P_UNATT_CFG/.boss/supervisor.json" ] && echo present || echo absent)"

# Run budgets are pre-authorized per change and never recorded as user answers.
new_stub_state unattended-windows
P_UNATT="$TMP/proj-unattended-windows"
make_project "$P_UNATT" $'[limits]\nmax_apply_fix_rounds = 1\nmax_review_rounds = 2\n[unattended]\nextra_test_fix_windows = 1' \
  $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "opencode"'
cat >"$STUB/budget-gate" <<'EOF'
#!/usr/bin/env bash
n="$(grep -c '^test-fix$' "$HERDR_STUB_LOG" || true)"
if [ "$n" = "2" ] && ! grep -q '^review-fix$' "$HERDR_STUB_LOG"; then
  echo "2 passed, 0 failed"
  exit 0
fi
echo "1 passed, 1 failed"
exit 1
EOF
chmod +x "$STUB/budget-gate"
sed -i "s|^command = .*|command = \"$STUB/budget-gate\"|" "$P_UNATT/boss.toml"
cp "$P_UNATT/boss.toml" "$STUB/config-before"
printf -- '- [ ] policy-one — pending\n' >"$P_UNATT/openspec/queue.md"
HERDR_NEVER_FIX=1 HERDR_REVIEW_FINDINGS=1 BOSS_QUEUE_RUN_ID="policy-test" \
  run_boss run --project "$P_UNATT" --json >"$STUB/first" 2>"$STUB/first.err"
check_eq "unattended test: single grant persists after green gate" "1" "$(jq -r '.unattended_budget.used.extra_test_fix_windows' "$P_UNATT/.boss/state.json")"
check_eq "unattended test: budget exhaustion creates actionable pause" "tests_failed" "$(jq -r '.pending_request.kind' "$STUB/first")"
check_eq "unattended test: grant dispatches stored test once" "3" "$(grep -c '^test-fix$' "$HERDR_STUB_LOG" || true)"
check_eq "unattended test: no fabricated operator answer" "null" "$(jq -r '.last_request' "$STUB/first")"
check_eq "unattended test: one request after the bounded grant" "1" "$(grep -c 'operator request .* created:' "$P_UNATT/.boss/journal.md" || true)"
check_eq "unattended test: config remains identical" "yes" "$(cmp -s "$P_UNATT/boss.toml" "$STUB/config-before" && echo yes)"
before_restart_grants="$(grep -c 'unattended policy granted' "$P_UNATT/.boss/journal.md" || true)"
run_boss stop --project "$P_UNATT" >/dev/null
HERDR_NEVER_FIX=1 BOSS_QUEUE_RUN_ID="policy-restarted" run_boss run --project "$P_UNATT" --json >"$STUB/restarted" 2>"$STUB/restarted.err"
check_eq "unattended test: restart does not grant again" "$before_restart_grants" "$(grep -c 'unattended policy granted' "$P_UNATT/.boss/journal.md" || true)"
check_eq "unattended test: restart still exhausted" "tests_failed" "$(jq -r .outcome "$STUB/restarted")"

new_stub_state unattended-review-window
P_UNATT_REV="$TMP/proj-unattended-review"
make_project "$P_UNATT_REV" $'[limits]\nmax_review_rounds = 1\n[unattended]\nextra_review_windows = 1' \
  $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_UNATT_REV/boss.toml"
printf -- '- [ ] review-policy — pending\n' >"$P_UNATT_REV/openspec/queue.md"
HERDR_REVIEW_FINDINGS=1 HERDR_REVIEW_FINDINGS_ALWAYS=1 BOSS_QUEUE_RUN_ID="policy-review" \
  run_boss run --project "$P_UNATT_REV" --json >"$STUB/result" 2>"$STUB/err"
check_eq "unattended review: grant starts a fix without re-review" "review,review-fix,review" "$(grep -E '^(review|review-fix)$' "$HERDR_STUB_LOG" | paste -sd ',' -)"
check_eq "unattended review: hard limit blocks after one grant" "review_findings" "$(jq -r '.pending_request.kind' "$STUB/result")"
check_eq "unattended review: recorded project allowance, no answer" "project_policy/null" "$(jq -r '"\(.unattended_budget.last_grant.source)/\(.last_request)"' "$P_UNATT_REV/.boss/state.json")"

new_stub_state unattended-per-change
P_PER_CHANGE="$TMP/proj-unattended-per-change"
make_project "$P_PER_CHANGE" $'[limits]\nmax_apply_fix_rounds = 1\n[unattended]\nextra_test_fix_windows = 1'
cat >"$STUB/per-change-gate" <<'EOF'
#!/usr/bin/env bash
branch="$(git branch --show-current)"
key=".boss/attempt-${branch#boss/}"
n=0
if [ -f "$key" ]; then read -r n <"$key"; fi
printf '%s\n' "$((n + 1))" >"$key"
if [ "$n" -eq 2 ]; then echo "2 passed, 0 failed"; exit 0; fi
echo "1 passed, 1 failed"
exit 1
EOF
chmod +x "$STUB/per-change-gate"
sed -i "s|^command = .*|command = \"$STUB/per-change-gate\"|" "$P_PER_CHANGE/boss.toml"
printf -- '- [ ] allowance-one — pending\n- [ ] allowance-two — pending\n' >"$P_PER_CHANGE/openspec/queue.md"
HERDR_NEVER_FIX=1 BOSS_QUEUE_RUN_ID="policy-per-change" run_boss run --project "$P_PER_CHANGE" --json >"$STUB/result" 2>"$STUB/err"
check_eq "unattended per-change: both archive with independent allowances" "allowance-one,allowance-two" "$(jq -r '.archived | map(.change) | join(",")' "$STUB/result")"
check_eq "unattended per-change: each grants exactly once" "2" "$(grep -c 'unattended policy granted' "$P_PER_CHANGE/.boss/journal.md" || true)"

# Run the cross-project stop/restart scenario through the public queue CLI.
new_stub_state queue-cross-project
P_CROSS="$TMP/proj-cross-queue"
P_OTHER="$TMP/proj-other-suite"
make_project "$P_CROSS"
make_project "$P_OTHER"
seed_change "$P_CROSS" cross-one
git -C "$P_CROSS" add openspec
git -C "$P_CROSS" commit -qm "seed cross-project queue"
seed_quota_active_state "$P_CROSS" cross-one test
mkdir -p "$P_OTHER/.boss"
cat >"$STUB/cross-suite" <<'EOF'
#!/usr/bin/env bash
printf 'started\n' >>.boss/test-attempts
while [ ! -f .boss/finish-suite ]; do sleep 0.05; done
echo "2 passed, 0 failed"
EOF
chmod +x "$STUB/cross-suite"
sed -i "s|^command = .*|command = \"$STUB/cross-suite\"|; s|^timeout_s = .*|timeout_s = 30|" "$P_CROSS/boss.toml"
run_boss_bg run-locked --project "$P_OTHER" --json -- bash -c '
  touch .boss/holder-ready
  for ((i=0;i<500;i++)); do
    [ ! -f .boss/release ] || exit 0
    sleep 0.05
  done
  exit 1' >"$STUB/other" &
cross_holder=$!
wait_for_bg "cross project: other project takes suite lock" '[ -f "$P_OTHER/.boss/holder-ready" ]' "$cross_holder"
first_cross="$(run_boss queue run --project "$P_CROSS" --json)"
wait_for_bg "cross project: queue waiting on another suite" '[ "$(jq -r .status "$P_CROSS/.boss/test-operation.json")" = waiting_suite_lock ]'
check_eq "cross project: visible holder has the real project path" "$P_OTHER" "$(run_boss status --project "$P_CROSS" --json | jq -r '.current_test.holder.project')"
run_boss stop --project "$P_CROSS" >/dev/null
wait_for_bg "cross project: waiting queue stops" '[ "$(jq -r .status "$P_CROSS/.boss/supervisor.json")" = stopped ]'
check_eq "cross project: no test starts behind the foreign lock" "absent" "$([ -f "$P_CROSS/.boss/test-attempts" ] && echo present || echo absent)"
second_cross="$(run_boss queue run --project "$P_CROSS" --json)"
check_eq "cross project: explicit restart uses a new run" "true" "$(jq -nr --arg a "$(jq -r .run_id <<<"$first_cross")" --arg b "$(jq -r .run_id <<<"$second_cross")" '$a != $b')"
wait_for_bg "cross project: resumed queue still waits" '[ "$(jq -r .status "$P_CROSS/.boss/test-operation.json")" = waiting_suite_lock ]'
touch "$P_OTHER/.boss/release"
wait_bounded "$cross_holder" 10
wait_for_bg "cross project: suite starts once after release" '[ -s "$P_CROSS/.boss/test-attempts" ]'
check_eq "cross project: CLI shows the running test" "tests_running" "$(run_boss status --project "$P_CROSS" --json | jq -r .activity)"
repeat_cross="$(run_boss queue run --project "$P_CROSS" --json)"
check_eq "cross project: repeat during test uses same run" "$(jq -r .run_id <<<"$second_cross")" "$(jq -r .run_id <<<"$repeat_cross")"
touch "$P_CROSS/.boss/finish-suite"
wait_for_bg "cross project: one accepted gate drains queue" '[ "$(jq -r .status "$P_CROSS/.boss/supervisor.json")" = queue_drained ]'
check_eq "cross project: only one suite launched" "1" "$(wc -l <"$P_CROSS/.boss/test-attempts" | tr -d ' ')"
check_eq "cross project: no failed child hot loop" "0" "$(grep -c 'exited=1' "$P_CROSS/.boss/supervisor.log" || true)"
check_eq "cross project: accepted gate has a positive test count" "2" "$(jq -r .last_test.count "$P_CROSS/.boss/state.json")"

# 34. Runner configuration fingerprint restart and bounded worker-start retry.
new_stub_state worker-resilience
cat >"$STUB/oc-api-now.sh" <<'EOF'
#!/usr/bin/env bash
now="$(date +%s%3N)"
printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "$OPENCODE_STUB_SESSION_ID" "$now" "$now"
EOF
chmod +x "$STUB/oc-api-now.sh"
runner_fp() {
  local proj="$1" name="$2"
  bash -c '. "$1/runtime/bin/boss-lib.sh"; cfg="$(config_json "$2")"; r="$(printf "%s" "$cfg" | jq -c --arg n "$3" ".runners[\$n] + {name: \$n}")"; runner_config_fingerprint "$r"' _ "$ROOT" "$proj" "$name"
}
P_FP="$TMP/proj-worker-fp"
make_project "$P_FP" "" $'[roles]\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "sleep 2; echo 2 passed, 0 failed"|' "$P_FP/boss.toml"
seed_change "$P_FP" "fp-one"
git -C "$P_FP" add openspec/changes/fp-one
git -C "$P_FP" commit -qm "seed fp-one"
seed_quota_active_state "$P_FP" "fp-one" apply
fp_now="$(date '+%Y-%m-%dT%H:%M:%S%z')"
fp_now_ms=$(( $(date +%s%3N) - 60000 ))
fp_new="$(runner_fp "$P_FP" opencode)"
jq --arg fp "stale-fingerprint" --arg at "$fp_now" --argjson ms "$fp_now_ms" '
  .workers.apply = {role:"apply", agent:"apply-fp-one", kind:"opencode", runner:"opencode",
    tab_id:"tab-old-fp", pane_id:"pane-old-fp", started_at:$at, started_ms:$ms,
    config_fingerprint:$fp, session_id:null, session_source:null} | .worker = null' \
  "$P_FP/.boss/state.json" >"$P_FP/.boss/state.json.tmp" && mv "$P_FP/.boss/state.json.tmp" "$P_FP/.boss/state.json"
printf '%s\n' "$P_FP" >"$HERDR_STUB_CWD_FILE"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_OPENCODE_SESSION_WAIT_MS=100 HERDR_STUB_START_MARKER="$STUB/fp-started" \
  OPENCODE_STUB_SESSION_ID=ses-fp OPENCODE_STUB_SESSION_MARKER="$STUB/fp-started" \
  OPENCODE_STUB_API_SCRIPT="$STUB/oc-api-now.sh" \
  bash "$ROOT/runtime/bin/boss" run --project "$P_FP" --once --json >"$STUB/fp.out" 2>"$STUB/fp.err" &
fp_pid=$!
wait_for_bg "worker fp: changed config restarts tab" '[ -f "$P_FP/.boss/state.json" ] && [ "$(jq -r ".phase // empty" "$P_FP/.boss/state.json")" = "test" ]' "$fp_pid"
run_boss stop --project "$P_FP" --json >/dev/null
wait_bounded "$fp_pid" 10 >/dev/null || true
check_eq "worker fp: old tab closed" "1" "$(grep -c '^tab close tab-old-fp$' "$HERDR_STUB_LOG" || true)"
check_eq "worker fp: fresh tab created" "1" "$(grep -c '^tab create .*--label fp-one' "$HERDR_STUB_LOG" || true)"
check_eq "worker fp: new fingerprint stored" "$fp_new" "$(jq -r '.workers.apply.config_fingerprint' "$P_FP/.boss/state.json")"

# Missing-fingerprint legacy worker is restarted once.
P_FP_OLD="$TMP/proj-worker-fp-legacy"
make_project "$P_FP_OLD" "" $'[roles]\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "sleep 2; echo 2 passed, 0 failed"|' "$P_FP_OLD/boss.toml"
seed_change "$P_FP_OLD" "fp-old"
git -C "$P_FP_OLD" add openspec/changes/fp-old
git -C "$P_FP_OLD" commit -qm "seed fp-old"
seed_quota_active_state "$P_FP_OLD" "fp-old" apply
jq --arg at "$fp_now" --argjson ms "$fp_now_ms" '
  .workers.apply = {role:"apply", agent:"apply-fp-old", kind:"opencode", runner:"opencode",
    tab_id:"tab-old-legacy", pane_id:"pane-old-legacy", started_at:$at, started_ms:$ms,
    session_id:null, session_source:null} | .worker = null' \
  "$P_FP_OLD/.boss/state.json" >"$P_FP_OLD/.boss/state.json.tmp" && mv "$P_FP_OLD/.boss/state.json.tmp" "$P_FP_OLD/.boss/state.json"
printf '%s\n' "$P_FP_OLD" >"$HERDR_STUB_CWD_FILE"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_OPENCODE_SESSION_WAIT_MS=100 HERDR_STUB_START_MARKER="$STUB/fp-old-started" \
  OPENCODE_STUB_SESSION_ID=ses-fp-old OPENCODE_STUB_SESSION_MARKER="$STUB/fp-old-started" \
  OPENCODE_STUB_API_SCRIPT="$STUB/oc-api-now.sh" \
  bash "$ROOT/runtime/bin/boss" run --project "$P_FP_OLD" --once --json >"$STUB/fpold.out" 2>"$STUB/fpold.err" &
fp_old_pid=$!
wait_for_bg "worker fp: missing fingerprint restarts" '[ -f "$P_FP_OLD/.boss/state.json" ] && [ "$(jq -r ".phase // empty" "$P_FP_OLD/.boss/state.json")" = "test" ]' "$fp_old_pid"
run_boss stop --project "$P_FP_OLD" --json >/dev/null
wait_bounded "$fp_old_pid" 10 >/dev/null || true
check_eq "worker fp legacy: old tab closed" "1" "$(grep -c '^tab close tab-old-legacy$' "$HERDR_STUB_LOG" || true)"
check_eq "worker fp legacy: fresh tab created" "1" "$(grep -c '^tab create .*--label fp-old' "$HERDR_STUB_LOG" || true)"

# Unchanged runner fingerprint reuses the live tab without tab create.
P_FP_SAME="$TMP/proj-worker-fp-same"
make_project "$P_FP_SAME" "" $'[roles]\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "sleep 2; echo 2 passed, 0 failed"|' "$P_FP_SAME/boss.toml"
seed_change "$P_FP_SAME" "fp-same"
git -C "$P_FP_SAME" add openspec/changes/fp-same
git -C "$P_FP_SAME" commit -qm "seed fp-same"
seed_quota_active_state "$P_FP_SAME" "fp-same" apply
fp_same="$(runner_fp "$P_FP_SAME" opencode)"
jq --arg fp "$fp_same" --arg at "$fp_now" --argjson ms "$fp_now_ms" '
  .workers.apply = {role:"apply", agent:"apply-fp-same", kind:"opencode", runner:"opencode",
    tab_id:"tab-same", pane_id:"pane-same", started_at:$at, started_ms:$ms,
    config_fingerprint:$fp, session_id:null, session_source:null} | .worker = null' \
  "$P_FP_SAME/.boss/state.json" >"$P_FP_SAME/.boss/state.json.tmp" && mv "$P_FP_SAME/.boss/state.json.tmp" "$P_FP_SAME/.boss/state.json"
printf '%s\n' "$P_FP_SAME" >"$HERDR_STUB_CWD_FILE"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  BOSS_OPENCODE_SESSION_WAIT_MS=100 HERDR_STUB_START_MARKER="$STUB/fp-same-started" \
  OPENCODE_STUB_SESSION_ID=ses-fp-same OPENCODE_STUB_SESSION_MARKER="$STUB/fp-same-started" \
  OPENCODE_STUB_API_SCRIPT="$STUB/oc-api-now.sh" \
  bash "$ROOT/runtime/bin/boss" run --project "$P_FP_SAME" --once --json >"$STUB/fpsame.out" 2>"$STUB/fpsame.err" &
fp_same_pid=$!
wait_for_bg "worker fp: unchanged reuses tab" '[ -f "$P_FP_SAME/.boss/state.json" ] && [ "$(jq -r ".phase // empty" "$P_FP_SAME/.boss/state.json")" = "test" ]' "$fp_same_pid"
run_boss stop --project "$P_FP_SAME" --json >/dev/null
wait_bounded "$fp_same_pid" 10 >/dev/null || true
check_eq "worker fp same: no new tab created" "0" "$(grep -c '^tab create .*--label fp-same' "$HERDR_STUB_LOG" || true)"
check_eq "worker fp same: fingerprint kept" "$fp_same" "$(jq -r '.workers.apply.config_fingerprint' "$P_FP_SAME/.boss/state.json")"

# Worker startup readiness timeout retries once and prompts only the ready tab.
new_stub_state worker-start-retry
P_WS_OK="$TMP/proj-worker-start-retry"
make_project "$P_WS_OK" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_WS_OK/boss.toml"
printf -- '- [ ] ws-ok — pending\n' >"$P_WS_OK/openspec/queue.md"
out="$(HERDR_STUB_WAIT_FAIL_COUNT=1 HERDR_STUB_WAIT_COUNT_FILE="$STUB/ws-wait-count" \
  BOSS_WORKER_START_RETRIES=1 BOSS_WORKER_START_RETRY_MS=10 \
  run_boss run --project "$P_WS_OK" --once --json)"
check_eq "worker start retry: finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "worker start retry: two plan tab attempts plus apply" "3" "$(grep -c '^tab create ' "$HERDR_STUB_LOG" || true)"
check_eq "worker start retry: prompt sent once per worker" "2" "$(grep -c '^agent prompt ' "$HERDR_STUB_LOG" || true)"
check_contains "worker start retry: log records attempt" "worker start for plan-ws-ok failed (attempt 1/2); retrying in 10ms" "$(cat "$TMP/boss.log")"
check_contains "worker start retry: failed tab closed" "tab close tab-plan-ws-ok" "$(cat "$HERDR_STUB_LOG")"

new_stub_state worker-start-all-fail
P_WS_FAIL="$TMP/proj-worker-start-fail"
make_project "$P_WS_FAIL" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_WS_FAIL/boss.toml"
printf -- '- [ ] ws-fail — pending\n' >"$P_WS_FAIL/openspec/queue.md"
out="$(HERDR_STUB_WAIT_FAIL_COUNT=99 HERDR_STUB_WAIT_COUNT_FILE="$STUB/ws-fail-wait-count" \
  BOSS_WORKER_START_RETRIES=1 BOSS_WORKER_START_RETRY_MS=10 \
  run_boss run --project "$P_WS_FAIL" --once --json 2>"$STUB/ws-fail.err")"
check_eq "worker start fail: outcome prompt_failed" "prompt_failed" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "worker start fail: request kind" "prompt_failed" "$(jq -r '.pending_request.kind // empty' "$P_WS_FAIL/.boss/state.json")"
check_eq "worker start fail: no prompt sent" "0" "$(grep -c '^agent prompt ' "$HERDR_STUB_LOG" || true)"
check_eq "worker start fail: retry attempts tab creates" "2" "$(grep -c '^tab create ' "$HERDR_STUB_LOG" || true)"
check_contains "worker start fail: named error" "agent_not_ready" "$(cat "$STUB/ws-fail.err")"

# Dispatch output marks manual/unsupervised operation.
new_stub_state dispatch-manual
P_DISP="$TMP/proj-dispatch-manual"
make_project "$P_DISP"
seed_change "$P_DISP" "disp-one"
git -C "$P_DISP" add openspec/changes/disp-one
git -C "$P_DISP" commit -qm "seed disp-one"
out="$(run_boss dispatch disp-one --project "$P_DISP" --no-wait)"
check_eq "dispatch manual: manual flag" "true" "$(printf '%s' "$out" | jq -r '.manual')"
check_eq "dispatch manual: supervised false" "false" "$(printf '%s' "$out" | jq -r '.supervised')"
check_contains "dispatch manual: hint names supervise" "boss supervise" "$(printf '%s' "$out" | jq -r '.hint')"

# 35. Supervisor skill/docs/wrapper/installer contracts.
skill_sup="$(cat "$ROOT/boss/SKILL.md")"
check_contains "queue skill: natural-language entry" "Nutze den Boss-Skill und arbeite die Queue ab" "$skill_sup"
check_contains "queue skill: direct queue command" 'boss queue run --json' "$skill_sup"
check_contains "queue skill: reports status tab" "Herdr status tab" "$skill_sup"
check_contains "queue wrapper: reports existing run or tab error" "actual run state" "$(cat "$ROOT/commands/opencode/boss-queue.md")"
check_contains "sup skill: foreground command" "boss supervise --project <path>" "$skill_sup"
check_contains "sup skill: persistent Herdr tab" "persistent Herdr tab" "$skill_sup"
check_contains "sup skill: automatic answer continuation" "automatically" "$skill_sup"
check_contains "sup skill: stop both" "boss stop" "$skill_sup"
check_contains "sup skill: dispatch boundary" "one-shot manual" "$skill_sup"
readme_sup="$(cat "$ROOT/README.md")"
check_contains "sup docs: README supervise command" "boss supervise [--project <path>]" "$readme_sup"
check_contains "sup docs: README auto resume" "without a manual \`boss resume\`" "$readme_sup"
check_contains "sup docs: README supervisor state" ".boss/supervisor.json" "$readme_sup"
check_contains "sup docs: README boss-supervisor.sh" "boss-supervisor.sh" "$readme_sup"
check_contains "sup docs: README manual dispatch" "one-shot manual" "$readme_sup"
changelog_sup="$(cat "$ROOT/CHANGELOG.md")"
check_contains "sup changelog: 2.4.0 heading" "## 2.4.0" "$changelog_sup"
check_contains "sup changelog: supervisor" "boss supervise" "$changelog_sup"
check_contains "sup changelog: version" "\`BOSS_VERSION\` is \`2.4.0\`" "$changelog_sup"
check_eq "sup wrapper: opencode supervise" "present" "$([ -f "$ROOT/commands/opencode/boss-supervise.md" ] && echo present || echo absent)"
check_eq "sup wrapper: claude supervise" "present" "$([ -f "$ROOT/commands/claude/boss/supervise.md" ] && echo present || echo absent)"
check_contains "sup installer: includes supervisor module" "boss-supervisor.sh" "$(cat "$ROOT/install.sh")"

# 36. OpenCode turn-based settlement evidence, background jobs, steered
# prompts and settle diagnostics.
new_stub_state opencode-evidence
cat >"$STUB/oc-api-idle.sh" <<'EOF'
#!/usr/bin/env bash
now="$(date +%s%3N)"
printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "$OPENCODE_STUB_SESSION_ID" "$now" "$now"
EOF
chmod +x "$STUB/oc-api-idle.sh"
IDLE_API="$STUB/oc-api-idle.sh"
printf '{"data":{"ses-a":{"type":"running"}}}' >"$STUB/active-running.json"
printf '{"data":{}}' >"$STUB/active-empty.json"
printf 'not-json' >"$STUB/active-bad.json"
printf '[{"id":"m1","type":"user","time":{"created":1},"text":"x"}]' >"$STUB/messages-good.json"
printf '{"data":[]}' >"$STUB/jobs-empty.json"
printf '{"data":[{"id":"job-1","status":"running"}]}' >"$STUB/jobs-running.json"
printf 'not-json' >"$STUB/jobs-bad.json"
ev_rc="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_ACTIVE_FILE="$STUB/active-running.json" \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_is_active ses-a; printf "%s" "$?"' _ "$ROOT")"
check_eq "opencode evidence: active present" "0" "$ev_rc"
ev_rc="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_ACTIVE_FILE="$STUB/active-empty.json" \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_is_active ses-a; printf "%s" "$?"' _ "$ROOT")"
check_eq "opencode evidence: active missing" "1" "$ev_rc"
ev_rc="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_ACTIVE_FILE="$STUB/active-bad.json" \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_is_active ses-a; printf "%s" "$?"' _ "$ROOT")"
check_eq "opencode evidence: active malformed" "2" "$ev_rc"
ev_rc="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_MESSAGES_JSON='[{"id":"m1","type":"idle","time":{"created":1}}]' \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_messages_json ses-a >/dev/null; printf "%s" "$?"' _ "$ROOT")"
check_eq "opencode evidence: messages present" "0" "$ev_rc"
ev_rc="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_MESSAGES_JSON='{"bad":"shape"}' \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_messages_json ses-a >/dev/null; printf "%s" "$?"' _ "$ROOT")"
check_eq "opencode evidence: messages malformed" "1" "$ev_rc"
ev_rc="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_JOBS_FILE="$STUB/jobs-running.json" \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_running_job_count ses-a' _ "$ROOT")"
check_eq "opencode evidence: running job count" "1" "$ev_rc"
ev_rc="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_JOBS_FILE="$STUB/jobs-bad.json" \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_running_job_count ses-a >/dev/null; printf "%s" "$?"' _ "$ROOT")"
check_eq "opencode evidence: jobs malformed fails" "1" "$ev_rc"
ev_rc="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_JOBS_FILE="$STUB/missing-jobs.json" \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_running_job_count ses-a' _ "$ROOT")"
check_eq "opencode evidence: jobs missing uses empty stub" "0" "$ev_rc"

# Clean turn: delivered prompt plus post-delivery idle marker settles.
new_stub_state opencode-turn-clean
P_OC_CLEAN="$TMP/proj-opencode-turn-clean"
make_project "$P_OC_CLEAN" "" $'[roles]\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_OC_CLEAN/boss.toml"
printf -- '- [ ] oc-clean — pending\n' >"$P_OC_CLEAN/openspec/queue.md"
cat >"$STUB/clean-hook.sh" <<EOF
#!/usr/bin/env bash
text="\${1:-}"
now="\$(date +%s%3N)"
nonce="\$(printf '%s' "\$text" | sed -n 's/.*Delivery tag (ignore): //p' | head -n 1)"
jq -nc --argjson now "\$now" --arg nonce "\$nonce" '[{id:"u1",type:"user",time:{created:\$now},text:("prompt " + \$nonce)},{id:"i1",type:"idle",time:{created:\$now},outcome:"succeeded"}]' >"$STUB/messages.json"
EOF
chmod +x "$STUB/clean-hook.sh"
out="$(HERDR_PROMPT_HOOK="$STUB/clean-hook.sh" \
  OPENCODE_STUB_MESSAGES_FILE="$STUB/messages.json" \
  OPENCODE_STUB_SESSION_ID=ses-clean OPENCODE_STUB_SESSION_MARKER="$STUB/clean-started" \
  HERDR_STUB_START_MARKER="$STUB/clean-started" \
  OPENCODE_STUB_API_SCRIPT="$IDLE_API" \
  run_boss run --project "$P_OC_CLEAN" --once --json)"
check_eq "opencode turn clean: finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode turn clean: no stale diagnostic" "null" "$(jq -r '.settle_diagnostic // "null"' "$P_OC_CLEAN/.boss/state.json")"

# Steered prompt: detail busy is older than prompt start, post-delivery idle settles.
new_stub_state opencode-turn-steered
P_OC_STEER="$TMP/proj-opencode-turn-steered"
make_project "$P_OC_STEER" "" $'[roles]\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_OC_STEER/boss.toml"
printf -- '- [ ] oc-steer — pending\n' >"$P_OC_STEER/openspec/queue.md"
cat >"$STUB/oc-api-steered.sh" <<'EOF'
#!/usr/bin/env bash
now="$(date +%s%3N)"
printf '{"data":{"id":"%s","time":{"busy":%s,"idle":%s}}}\n' "$OPENCODE_STUB_SESSION_ID" "$((now - 3600000))" "$now"
EOF
chmod +x "$STUB/oc-api-steered.sh"
cat >"$STUB/steer-hook.sh" <<EOF
#!/usr/bin/env bash
text="\${1:-}"
now="\$(date +%s%3N)"
nonce="\$(printf '%s' "\$text" | sed -n 's/.*Delivery tag (ignore): //p' | head -n 1)"
jq -nc --argjson now "\$now" --arg nonce "\$nonce" '[{id:"u1",type:"user",time:{created:\$now},text:("prompt " + \$nonce)},{id:"i1",type:"idle",time:{created:\$now},outcome:"succeeded"}]' >"$STUB/messages.json"
EOF
chmod +x "$STUB/steer-hook.sh"
out="$(HERDR_PROMPT_HOOK="$STUB/steer-hook.sh" \
  OPENCODE_STUB_MESSAGES_FILE="$STUB/messages.json" \
  OPENCODE_STUB_SESSION_ID=ses-steer OPENCODE_STUB_SESSION_MARKER="$STUB/steer-started" \
  HERDR_STUB_START_MARKER="$STUB/steer-started" \
  OPENCODE_STUB_API_SCRIPT="$STUB/oc-api-steered.sh" \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=10000 \
  run_boss run --project "$P_OC_STEER" --once --json)"
check_eq "opencode turn steered: settles on post-delivery idle" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode turn steered: test gate ran" "true" "$(grep -q 'test gate for oc-steer' "$P_OC_STEER/.boss/journal.md" && echo true || echo false)"

# Stale idle marker: old timestamps satisfy the old criterion, but no idle
# marker exists after prompt delivery, so the turn times out.
new_stub_state opencode-turn-stale
P_OC_STALE="$TMP/proj-opencode-turn-stale"
make_project "$P_OC_STALE" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_OC_STALE/boss.toml"
printf -- '- [ ] oc-stale — pending\n' >"$P_OC_STALE/openspec/queue.md"
cat >"$STUB/stale-hook.sh" <<EOF
#!/usr/bin/env bash
text="\${1:-}"
now="\$(date +%s%3N)"
nonce="\$(printf '%s' "\$text" | sed -n 's/.*Delivery tag (ignore): //p' | head -n 1)"
jq -nc --argjson now "\$now" --arg nonce "\$nonce" '[{id:"old",type:"idle",time:{created:(\$now - 10000)},outcome:"succeeded"},{id:"u1",type:"user",time:{created:\$now},text:("prompt " + \$nonce)}]' >"$STUB/messages.json"
EOF
chmod +x "$STUB/stale-hook.sh"
out="$(HERDR_PROMPT_HOOK="$STUB/stale-hook.sh" \
  OPENCODE_STUB_MESSAGES_FILE="$STUB/messages.json" \
  OPENCODE_STUB_SESSION_ID=ses-stale OPENCODE_STUB_SESSION_MARKER="$STUB/stale-started" \
  HERDR_STUB_START_MARKER="$STUB/stale-started" \
  OPENCODE_STUB_API_SCRIPT="$IDLE_API" \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=3500 \
  run_boss run --project "$P_OC_STALE" --once --json)"
check_eq "opencode turn stale idle: times out" "worker_settle_timeout" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode turn stale idle: no test result" "null" "$(jq -r '.last_test // "null"' "$P_OC_STALE/.boss/state.json")"
check_eq "opencode turn stale idle: no test gate journal" "0" "$(grep -c 'test gate for oc-stale' "$P_OC_STALE/.boss/journal.md" || true)"

# Background job outliving execution idle: timestamps look settled but the
# running job blocks settlement until it clears and a new idle marker arrives.
new_stub_state opencode-job-outlives
P_OC_JOB="$TMP/proj-opencode-job-outlives"
make_project "$P_OC_JOB" $'[limits]\nmax_apply_fix_rounds = 1' $'[roles]\napply = "opencode"\nboss = "opencode"'
cat >"$STUB/job-gate.sh" <<EOF
#!/usr/bin/env bash
if [ -f "$STUB/jobs-cleared" ]; then echo "2 passed, 0 failed"; exit 0; fi
echo "1 passed, 1 failed"
exit 1
EOF
chmod +x "$STUB/job-gate.sh"
sed -i "s|^command = .*|command = \"$STUB/job-gate.sh\"|" "$P_OC_JOB/boss.toml"
printf -- '- [ ] oc-job — pending\n' >"$P_OC_JOB/openspec/queue.md"
printf '{"data":[]}' >"$STUB/jobs.json"
cat >"$STUB/job-hook.sh" <<EOF
#!/usr/bin/env bash
text="\${1:-}"
now="\$(date +%s%3N)"
nonce="\$(printf '%s' "\$text" | sed -n 's/.*Delivery tag (ignore): //p' | head -n 1)"
jq -nc --argjson now "\$now" --arg nonce "\$nonce" '[{id:"u1",type:"user",time:{created:\$now},text:("prompt " + \$nonce)},{id:"i1",type:"idle",time:{created:\$now},outcome:"succeeded"}]' >"$STUB/messages.json"
printf '{"data":[{"id":"job-1","status":"running"}]}' >"$STUB/jobs.json"
( sleep 0.4
  printf '{"data":[]}' >"$STUB/jobs.json"
  now2="\$(date +%s%3N)"
  jq -nc --argjson now "\$now" --argjson now2 "\$now2" --arg nonce "\$nonce" '[{id:"u1",type:"user",time:{created:\$now},text:("prompt " + \$nonce)},{id:"i1",type:"idle",time:{created:\$now},outcome:"succeeded"},{id:"i2",type:"idle",time:{created:\$now2},outcome:"succeeded"}]' >"$STUB/messages.json"
  : >"$STUB/jobs-cleared"
) >/dev/null 2>&1 &
EOF
chmod +x "$STUB/job-hook.sh"
out="$(HERDR_PROMPT_HOOK="$STUB/job-hook.sh" \
  OPENCODE_STUB_MESSAGES_FILE="$STUB/messages.json" \
  OPENCODE_STUB_JOBS_FILE="$STUB/jobs.json" \
  OPENCODE_STUB_SESSION_ID=ses-job OPENCODE_STUB_SESSION_MARKER="$STUB/job-started" \
  HERDR_STUB_START_MARKER="$STUB/job-started" \
  OPENCODE_STUB_API_SCRIPT="$IDLE_API" \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=60000 \
  run_boss run --project "$P_OC_JOB" --once --json)"
check_eq "opencode job outlives: waits then finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode job outlives: gate saw cleared job" "present" "$([ -f "$STUB/jobs-cleared" ] && echo present || echo absent)"
check_eq "opencode job outlives: first gate passed after job" "1" "$(grep -c 'test gate for oc-job: pass' "$P_OC_JOB/.boss/journal.md" || true)"
check_eq "opencode job outlives: no failed gate before job cleared" "0" "$(grep -c 'test gate for oc-job: fail' "$P_OC_JOB/.boss/journal.md" || true)"

# Deterministic regression for the running-job floor race: an idle marker
# written after the poll started must not be rejected by a floor timestamped
# after the evidence reads. The fake clock puts the idle marker between the
# poll-start timestamp and the old post-read timestamp.
new_stub_state opencode-settle-race
oc_race_out="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" bash -c '
  . "$1/runtime/bin/boss-lib.sh"
  now_file="$2"
  job_file="$3"
  printf "0\n" >"$now_file"
  printf "0\n" >"$job_file"
  now_ms() {
    local n
    n="$(cat "$now_file" 2>/dev/null || printf 0)"
    n=$((n + 1))
    printf "%s\n" "$n" >"$now_file"
    printf "%s\n" "$((100000 + n * 10))"
  }
  sleep() { :; }
  log() { :; }
  opencode_session_detail_json() { printf "%s\n" "{\"id\":\"ses-race\",\"time\":{\"busy\":1000,\"idle\":1000}}"; }
  opencode_session_is_active() { return 1; }
  opencode_session_running_job_count() {
    local n
    n="$(cat "$job_file" 2>/dev/null || printf 0)"
    n=$((n + 1))
    printf "%s\n" "$n" >"$job_file"
    if [ "$n" -eq 1 ]; then printf "1\n"; else printf "0\n"; fi
  }
  opencode_session_turn_evidence_json() {
    printf "%s\n" "{\"delivered\":true,\"delivered_at\":900,\"delivered_id\":\"u1\",\"idle_at\":100035,\"idle_id\":\"i2\",\"idle_outcome\":\"succeeded\"}"
  }
  rc=0
  wait_opencode_settle ses-race 2000 900 nonce || rc=$?
  printf "%s\n" "$rc"
' _ "$ROOT" "$STUB/race-now" "$STUB/race-job")"
check_eq "opencode settle race: idle marker after poll start accepted" "0" "$oc_race_out"

# Preflight active session and running job keep the prompt undelivered.
new_stub_state opencode-preflight-busy
P_OC_PRE="$TMP/proj-opencode-preflight-busy"
make_project "$P_OC_PRE" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nboss = "opencode"'
printf -- '- [ ] oc-pre — pending\n' >"$P_OC_PRE/openspec/queue.md"
printf '{"data":{"ses-pre":{"type":"running"}}}' >"$STUB/active.json"
out="$(OPENCODE_STUB_ACTIVE_FILE="$STUB/active.json" \
  OPENCODE_STUB_SESSION_ID=ses-pre OPENCODE_STUB_SESSION_MARKER="$STUB/pre-started" \
  HERDR_STUB_START_MARKER="$STUB/pre-started" \
  OPENCODE_STUB_API_SCRIPT="$IDLE_API" \
  BOSS_OPENCODE_PREPROMPT_TIMEOUT_MS=1000 \
  run_boss run --project "$P_OC_PRE" --once --json)"
check_eq "opencode preflight active: timeout outcome" "worker_settle_timeout" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode preflight active: prompt not sent" "0" "$(grep -c '^agent prompt ' "$HERDR_STUB_LOG" || true)"
check_eq "opencode preflight active: diagnostic reason" "preprompt_timeout" "$(jq -r '.settle_diagnostic.reason // empty' "$P_OC_PRE/.boss/state.json")"
new_stub_state opencode-preflight-job
P_OC_PREJ="$TMP/proj-opencode-preflight-job"
make_project "$P_OC_PREJ" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nboss = "opencode"'
printf -- '- [ ] oc-prej — pending\n' >"$P_OC_PREJ/openspec/queue.md"
printf '{"data":[{"id":"job-pre","status":"running"}]}' >"$STUB/jobs-run.json"
out="$(OPENCODE_STUB_JOBS_FILE="$STUB/jobs-run.json" \
  OPENCODE_STUB_SESSION_ID=ses-prej OPENCODE_STUB_SESSION_MARKER="$STUB/prej-started" \
  HERDR_STUB_START_MARKER="$STUB/prej-started" \
  OPENCODE_STUB_API_SCRIPT="$IDLE_API" \
  BOSS_OPENCODE_PREPROMPT_TIMEOUT_MS=1000 \
  run_boss run --project "$P_OC_PREJ" --once --json)"
check_eq "opencode preflight job: timeout outcome" "worker_settle_timeout" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode preflight job: prompt not sent" "0" "$(grep -c '^agent prompt ' "$HERDR_STUB_LOG" || true)"
check_eq "opencode preflight job: diagnostic jobs" "1" "$(jq -r '.settle_diagnostic.running_jobs // empty' "$P_OC_PREJ/.boss/state.json")"

# Unreadable settlement evidence fails closed and surfaces in request/status.
new_stub_state opencode-settle-unreadable
P_OC_UNREAD="$TMP/proj-opencode-settle-unreadable"
make_project "$P_OC_UNREAD" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nboss = "opencode"'
printf -- '- [ ] oc-unread — pending\n' >"$P_OC_UNREAD/openspec/queue.md"
printf '{"bad":"messages"}' >"$STUB/bad-messages.json"
out="$(OPENCODE_STUB_MESSAGES_FILE="$STUB/bad-messages.json" \
  OPENCODE_STUB_SESSION_ID=ses-unread OPENCODE_STUB_SESSION_MARKER="$STUB/unread-started" \
  HERDR_STUB_START_MARKER="$STUB/unread-started" \
  OPENCODE_STUB_API_SCRIPT="$IDLE_API" \
  run_boss run --project "$P_OC_UNREAD" --once --json)"
unread_req="$(jq -c '.pending_request // null' "$P_OC_UNREAD/.boss/state.json")"
check_eq "opencode unreadable: pauses unavailable" "worker_settle_unavailable" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode unreadable: state diagnostic reason" "unreadable_messages" "$(jq -r '.settle_diagnostic.reason // empty' "$P_OC_UNREAD/.boss/state.json")"
check_eq "opencode unreadable: last result diagnostic" "unreadable_messages" "$(jq -r '.last_result.settle_diagnostic.reason // empty' "$P_OC_UNREAD/.boss/state.json")"
check_eq "opencode unreadable: request context diagnostic" "unreadable_messages" "$(printf '%s' "$unread_req" | jq -r '.context.settle_diagnostic.reason // empty')"
check_contains "opencode unreadable: journal carries evidence" "evidence: reason=unreadable_messages" "$(cat "$P_OC_UNREAD/.boss/journal.md")"
unread_status="$(run_boss status --project "$P_OC_UNREAD" --json)"
check_eq "opencode unreadable: status json diagnostic" "unreadable_messages" "$(printf '%s' "$unread_status" | jq -r '.settle_diagnostic.reason // empty')"
check_contains "opencode unreadable: status text diagnostic" "worker settle evidence: reason=unreadable_messages" "$(run_boss status --project "$P_OC_UNREAD")"
unread_status2="$(run_boss status --project "$P_OC_UNREAD" --json)"
check_eq "opencode unreadable: no duplicate request id" "$(printf '%s' "$unread_req" | jq -r '.id // empty')" "$(printf '%s' "$unread_status2" | jq -r '.pending_request.id // empty')"
check_eq "opencode unreadable: one request created" "1" "$(grep -c 'operator request .* created' "$P_OC_UNREAD/.boss/journal.md" || true)"

# 36b. Paginated OpenCode message history, terminal-session fallback and
# live settle diagnostics.
OC_PAGED_SCRIPT="$TMP/oc-paged-api.py"
OC_HOOK_SCRIPT="$TMP/oc-settle-hook.py"
cat >"$OC_PAGED_SCRIPT" <<'PY'
#!/usr/bin/env python3
import json, os, sys, time
from urllib.parse import urlparse, parse_qs

raw_path = sys.argv[1] if len(sys.argv) > 1 else ""
parsed = urlparse(raw_path)
path = parsed.path
query = parse_qs(parsed.query)
if path.endswith("/message"):
    log_path = os.environ.get("OC_PAGED_QUERY_LOG", "")
    if log_path:
        with open(log_path, "a", encoding="utf-8") as fh:
            fh.write(raw_path + "\n")
    limit = int((query.get("limit") or ["50"])[0])
    if limit > 200:
        sys.stderr.write("limit must not exceed 200\n")
        sys.exit(1)
    cursor = (query.get("cursor") or [""])[0]
    if cursor and cursor == os.environ.get("OC_PAGED_FAIL_CURSOR", ""):
        sys.exit(1)
    if os.environ.get("OC_PAGED_FAIL_MESSAGE", "0") == "1":
        sys.exit(1)
    with open(os.environ["OC_PAGED_MESSAGES_FILE"], "r", encoding="utf-8") as fh:
        messages = json.load(fh)
    page_size = int(os.environ.get("OC_PAGED_PAGE_SIZE", str(limit)) or str(limit))
    if page_size > limit:
        page_size = limit
    if page_size <= 0:
        page_size = limit
    newest_first = list(reversed(messages))
    try:
        start = int(cursor) if cursor else 0
    except ValueError:
        start = 0
    page = newest_first[start:start + page_size]
    cursor_obj = {}
    if start > 0:
        cursor_obj["previous"] = str(max(0, start - page_size))
    if start + page_size < len(newest_first):
        cursor_obj["next"] = str(start + page_size)
    print(json.dumps({"data": page, "cursor": cursor_obj}))
    sys.exit(0)
detail_file = os.environ.get("OC_PAGED_DETAIL_FILE", "")
if detail_file and os.path.exists(detail_file):
    with open(detail_file, "r", encoding="utf-8") as fh:
        sys.stdout.write(fh.read())
    sys.exit(0)
sid = path.rstrip("/").rsplit("/", 1)[-1] if path else ""
now = int(os.environ.get("OC_PAGED_DETAIL_NOW_MS", str(int(time.time() * 1000))))
busy = now - int(os.environ.get("OC_PAGED_BUSY_OFFSET_MS", "1000"))
idle = now - int(os.environ.get("OC_PAGED_IDLE_OFFSET_MS", "0"))
detail = {"id": sid, "time": {"busy": busy, "idle": idle}}
outcome = os.environ.get("OC_PAGED_OUTCOME", "succeeded")
if outcome:
    detail["outcome"] = outcome
print(json.dumps({"data": detail}))
PY
cat >"$OC_HOOK_SCRIPT" <<'PY'
#!/usr/bin/env python3
import json, os, sys, time

text = sys.argv[1] if len(sys.argv) > 1 else ""
now = int(time.time() * 1000)
marker = "Delivery tag (ignore): "
nonce = ""
if marker in text:
    nonce = text.split(marker, 1)[1].splitlines()[0].strip()
mode = os.environ.get("OC_HOOK_MODE", "tag")
total = int(os.environ.get("OC_HOOK_TOTAL", "2"))
sid = os.environ.get("OC_HOOK_SESSION_ID") or os.environ.get("OPENCODE_STUB_SESSION_ID", "")
msgs = []
if mode in ("tag", "no-tag"):
    if mode == "tag":
        msgs.append({"id": "u1", "type": "user", "time": {"created": now}, "text": "prompt " + nonce})
        start_i = 1
    else:
        start_i = 0
    for i in range(start_i, total - 1):
        msgs.append({"id": "a%d" % i, "type": "assistant", "time": {"created": now + 1 + i}, "text": "work"})
    msgs.append({"id": "i1", "type": "idle", "time": {"created": now + 1000}, "outcome": "succeeded"})
elif mode == "cap":
    for i in range(total):
        msgs.append({"id": "a%d" % i, "type": "assistant", "time": {"created": now + 1 + i}, "text": "work"})
messages_file = os.environ.get("OC_HOOK_MESSAGES_FILE", "")
if messages_file:
    with open(messages_file, "w", encoding="utf-8") as fh:
        json.dump(msgs, fh)
detail_file = os.environ.get("OC_HOOK_DETAIL_FILE", "")
if detail_file:
    idle_offset = int(os.environ.get("OC_HOOK_IDLE_OFFSET_MS", "0"))
    busy_offset = int(os.environ.get("OC_HOOK_BUSY_OFFSET_MS", "1000"))
    outcome = os.environ.get("OC_HOOK_OUTCOME", "succeeded")
    detail = {"id": sid, "time": {"busy": now - busy_offset, "idle": now - idle_offset}}
    if outcome:
        detail["outcome"] = outcome
    with open(detail_file, "w", encoding="utf-8") as fh:
        json.dump({"data": detail}, fh)
active_file = os.environ.get("OC_HOOK_ACTIVE_FILE", "")
if active_file:
    content = os.environ.get("OC_HOOK_ACTIVE_CONTENT")
    if content is None:
        content = json.dumps({"data": {sid: {"type": "running"}}})
    with open(active_file, "w", encoding="utf-8") as fh:
        fh.write(content)
jobs_file = os.environ.get("OC_HOOK_JOBS_FILE", "")
if jobs_file:
    content = os.environ.get("OC_HOOK_JOBS_CONTENT", '{"data":[{"id":"job-1","status":"running"}]}')
    with open(jobs_file, "w", encoding="utf-8") as fh:
        fh.write(content)
PY
chmod +x "$OC_PAGED_SCRIPT" "$OC_HOOK_SCRIPT"

oc_paged_project() {
  local dir="$1" change="$2"
  make_project "$dir" "" $'[roles]\napply = "opencode"\nboss = "opencode"'
  sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$dir/boss.toml"
  seed_change "$dir" "$change"
  git -C "$dir" add "openspec/changes/$change"
  git -C "$dir" commit -qm "seed $change"
  printf -- '- [ ] %s — pending\n' "$change" >"$dir/openspec/queue.md"
}

new_stub_state opencode-paged-history
python3 - "$STUB/messages-78.json" 78 1000 <<'PY'
import json, sys
path, total, start = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
msgs = [{"id": "u1", "type": "user", "time": {"created": start}, "text": "prompt tag-78"}]
for i in range(1, total - 1):
    msgs.append({"id": "a%d" % i, "type": "assistant", "time": {"created": start + i}, "text": "work"})
msgs.append({"id": "i1", "type": "idle", "time": {"created": start + total + 100}, "outcome": "succeeded"})
json.dump(msgs, open(path, "w"))
PY
python3 - "$STUB/messages-250.json" 250 1000 <<'PY'
import json, sys
path, total, start = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
msgs = [{"id": "u1", "type": "user", "time": {"created": start}, "text": "prompt tag-250"}]
for i in range(1, total - 1):
    msgs.append({"id": "a%d" % i, "type": "assistant", "time": {"created": start + i}, "text": "work"})
msgs.append({"id": "i1", "type": "idle", "time": {"created": start + total + 100}, "outcome": "succeeded"})
json.dump(msgs, open(path, "w"))
PY
python3 - "$STUB/messages-cap.json" 30 1000 <<'PY'
import json, sys
path, total, start = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
msgs = [{"id": "a%d" % i, "type": "assistant", "time": {"created": start + i}, "text": "work"} for i in range(total)]
json.dump(msgs, open(path, "w"))
PY
python3 - "$STUB/messages-notime.json" <<'PY'
import json, sys
msgs = [
    {"id": "u1", "type": "user", "time": {"created": 5000}, "text": "prompt tag-current"},
    {"id": "i1", "type": "idle", "time": {"created": 7000}, "outcome": "succeeded"},
    {"id": "a1", "type": "assistant", "text": "work"},
    {"id": "a2", "type": "assistant", "time": {"created": 9000}, "text": "work"},
]
json.dump(msgs, open(sys.argv[1], "w"))
PY
ev78="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_API_SCRIPT_PATHS=1 \
  OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages-78.json" OC_PAGED_PAGE_SIZE=50 \
  OC_PAGED_QUERY_LOG="$STUB/query-78.log" \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_turn_evidence_json ses-h 1000 tag-78' _ "$ROOT")"
check_eq "opencode history 78: delivered" "true" "$(printf '%s' "$ev78" | jq -r '.delivered')"
check_eq "opencode history 78: delivered by tag" "tag" "$(printf '%s' "$ev78" | jq -r '.delivered_by')"
check_eq "opencode history 78: idle marker after delivery" "succeeded" "$(printf '%s' "$ev78" | jq -r '.idle_outcome')"
check_eq "opencode history 78: message count" "78" "$(printf '%s' "$ev78" | jq -r '.message_count')"
check_eq "opencode history 78: pages read" "2" "$(printf '%s' "$ev78" | jq -r '.pages_read')"
check_eq "opencode history 78: not capped" "false" "$(printf '%s' "$ev78" | jq -r '.history_capped')"
check_contains "opencode history 78: requested limit 200" "limit=200" "$(cat "$STUB/query-78.log")"
check_contains "opencode history 78: requested newest first" "order=desc" "$(cat "$STUB/query-78.log")"
check_eq "opencode history 78: followed cursor" "1" "$(grep -c 'cursor=' "$STUB/query-78.log" || true)"
ev250="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_API_SCRIPT_PATHS=1 \
  OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages-250.json" OC_PAGED_PAGE_SIZE=200 \
  OC_PAGED_QUERY_LOG="$STUB/query-250.log" \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_turn_evidence_json ses-h 1000 tag-250' _ "$ROOT")"
check_eq "opencode history 250: delivered" "true" "$(printf '%s' "$ev250" | jq -r '.delivered')"
check_eq "opencode history 250: idle marker" "i1" "$(printf '%s' "$ev250" | jq -r '.idle_id')"
check_eq "opencode history 250: idle outcome" "succeeded" "$(printf '%s' "$ev250" | jq -r '.idle_outcome')"
check_eq "opencode history 250: message count" "250" "$(printf '%s' "$ev250" | jq -r '.message_count')"
check_eq "opencode history 250: pages read" "2" "$(printf '%s' "$ev250" | jq -r '.pages_read')"
check_eq "opencode history 250: not capped" "false" "$(printf '%s' "$ev250" | jq -r '.history_capped')"
check_eq "opencode history 250: followed cursor" "1" "$(grep -c 'cursor=' "$STUB/query-250.log" || true)"
fail_msg_rc="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_API_SCRIPT_PATHS=1 \
  OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages-78.json" OC_PAGED_PAGE_SIZE=50 OC_PAGED_FAIL_CURSOR=50 \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_messages_json ses-h >/dev/null; printf "%s" "$?"' _ "$ROOT")"
check_eq "opencode history: page failure returns unreadable" "1" "$fail_msg_rc"
fail_ev_rc="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_API_SCRIPT_PATHS=1 \
  OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages-78.json" OC_PAGED_PAGE_SIZE=50 OC_PAGED_FAIL_CURSOR=50 \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_turn_evidence_json ses-h 1000 tag-78 >/dev/null; printf "%s" "$?"' _ "$ROOT")"
check_eq "opencode history: evidence page failure fails closed" "1" "$fail_ev_rc"
cap_out="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_API_SCRIPT_PATHS=1 \
  OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages-cap.json" OC_PAGED_PAGE_SIZE=10 \
  OC_PAGED_QUERY_LOG="$STUB/query-cap.log" BOSS_OPENCODE_MESSAGES_MAX_PAGES=2 \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_turn_evidence_json ses-h 1 missing' _ "$ROOT")"
check_eq "opencode history cap: not delivered" "false" "$(printf '%s' "$cap_out" | jq -r '.delivered')"
check_eq "opencode history cap: message count" "20" "$(printf '%s' "$cap_out" | jq -r '.message_count')"
check_eq "opencode history cap: pages read" "2" "$(printf '%s' "$cap_out" | jq -r '.pages_read')"
check_eq "opencode history cap: capped reported" "true" "$(printf '%s' "$cap_out" | jq -r '.history_capped')"
check_eq "opencode history cap: page walk bounded" "2" "$(wc -l <"$STUB/query-cap.log" | tr -d ' ')"
notime_out="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" OPENCODE_STUB_API_SCRIPT_PATHS=1 \
  OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages-notime.json" OC_PAGED_PAGE_SIZE=2 \
  OC_PAGED_QUERY_LOG="$STUB/query-notime.log" \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_turn_evidence_json ses-h 5000 tag-current' _ "$ROOT")"
check_eq "opencode history no-timestamp: delivered" "true" "$(printf '%s' "$notime_out" | jq -r '.delivered')"
check_eq "opencode history no-timestamp: idle marker" "succeeded" "$(printf '%s' "$notime_out" | jq -r '.idle_outcome')"
check_eq "opencode history no-timestamp: message count" "4" "$(printf '%s' "$notime_out" | jq -r '.message_count')"
check_eq "opencode history no-timestamp: pages read" "2" "$(printf '%s' "$notime_out" | jq -r '.pages_read')"
check_eq "opencode history no-timestamp: not capped" "false" "$(printf '%s' "$notime_out" | jq -r '.history_capped')"
check_eq "opencode history no-timestamp: followed cursor" "1" "$(grep -c 'cursor=' "$STUB/query-notime.log" || true)"
short_out="$(env PATH="$BIN:$PATH" HOME="$HOMEDIR" \
  OPENCODE_STUB_MESSAGES_JSON='[{"id":"u1","type":"user","time":{"created":1000},"text":"tag-short"},{"id":"i1","type":"idle","time":{"created":2000},"outcome":"succeeded"}]' \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; opencode_session_turn_evidence_json ses-short 1000 tag-short' _ "$ROOT")"
check_eq "opencode history short: delivered" "true" "$(printf '%s' "$short_out" | jq -r '.delivered')"
check_eq "opencode history short: message count" "2" "$(printf '%s' "$short_out" | jq -r '.message_count')"
check_eq "opencode history short: one page" "1" "$(printf '%s' "$short_out" | jq -r '.pages_read')"
check_eq "opencode history short: not capped" "false" "$(printf '%s' "$short_out" | jq -r '.history_capped')"

# Long sessions (78 and 250 messages, prompt older than the newest page) settle
# through paginated delivery evidence instead of waiting for a timeout.
new_stub_state opencode-paged-78
P_OC_H78="$TMP/proj-opencode-paged-78"
oc_paged_project "$P_OC_H78" "oc-h78"
out="$(HERDR_PROMPT_HOOK="$OC_HOOK_SCRIPT" \
  OC_HOOK_MODE=tag OC_HOOK_TOTAL=78 OC_HOOK_MESSAGES_FILE="$STUB/messages.json" \
  OC_HOOK_DETAIL_FILE="$STUB/detail.json" OC_HOOK_SESSION_ID=ses-h78 \
  OPENCODE_STUB_API_SCRIPT_PATHS=1 OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages.json" OC_PAGED_DETAIL_FILE="$STUB/detail.json" \
  OC_PAGED_PAGE_SIZE=50 OC_PAGED_QUERY_LOG="$STUB/query.log" \
  OPENCODE_STUB_SESSION_ID=ses-h78 OPENCODE_STUB_SESSION_MARKER="$STUB/h78-started" \
  HERDR_STUB_START_MARKER="$STUB/h78-started" \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=10000 \
  run_boss run --project "$P_OC_H78" --once --json)"
check_eq "opencode paged 78: settles" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode paged 78: test gate ran" "true" "$(grep -q 'test gate for oc-h78' "$P_OC_H78/.boss/journal.md" && echo true || echo false)"
check_eq "opencode paged 78: diagnostic cleared" "null" "$(jq -r '.settle_diagnostic // "null"' "$P_OC_H78/.boss/state.json")"
check_contains "opencode paged 78: journal records evidence path" "OpenCode worker settle evidence: reason=delivered" "$(cat "$P_OC_H78/.boss/journal.md")"
check_contains "opencode paged 78: journal records delivered_by" "delivered_by=tag" "$(cat "$P_OC_H78/.boss/journal.md")"
check_contains "opencode paged 78: journal records history counts" "messages=78 pages=2 history_capped=false" "$(cat "$P_OC_H78/.boss/journal.md")"
new_stub_state opencode-paged-250
P_OC_H250="$TMP/proj-opencode-paged-250"
oc_paged_project "$P_OC_H250" "oc-h250"
out="$(HERDR_PROMPT_HOOK="$OC_HOOK_SCRIPT" \
  OC_HOOK_MODE=tag OC_HOOK_TOTAL=250 OC_HOOK_MESSAGES_FILE="$STUB/messages.json" \
  OC_HOOK_DETAIL_FILE="$STUB/detail.json" OC_HOOK_SESSION_ID=ses-h250 \
  OPENCODE_STUB_API_SCRIPT_PATHS=1 OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages.json" OC_PAGED_DETAIL_FILE="$STUB/detail.json" \
  OC_PAGED_PAGE_SIZE=200 OC_PAGED_QUERY_LOG="$STUB/query.log" \
  OPENCODE_STUB_SESSION_ID=ses-h250 OPENCODE_STUB_SESSION_MARKER="$STUB/h250-started" \
  HERDR_STUB_START_MARKER="$STUB/h250-started" \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=10000 \
  run_boss run --project "$P_OC_H250" --once --json)"
check_eq "opencode paged 250: settles" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode paged 250: test gate ran" "true" "$(grep -q 'test gate for oc-h250' "$P_OC_H250/.boss/journal.md" && echo true || echo false)"
check_eq "opencode paged 250: diagnostic cleared" "null" "$(jq -r '.settle_diagnostic // "null"' "$P_OC_H250/.boss/state.json")"
check_contains "opencode paged 250: journal records history counts" "messages=250 pages=2 history_capped=false" "$(cat "$P_OC_H250/.boss/journal.md")"
check_eq "opencode paged 250: followed cursor" "true" "$(grep -q 'cursor=200' "$STUB/query.log" && echo true || echo false)"

# Terminal-session fallback: readable history without a delivered prompt, but
# session detail says succeeded/idle after prompt start, inactive and jobs=0.
new_stub_state opencode-terminal-fallback
P_OC_FB="$TMP/proj-opencode-terminal-fallback"
oc_paged_project "$P_OC_FB" "oc-fallback"
out="$(HERDR_PROMPT_HOOK="$OC_HOOK_SCRIPT" \
  OC_HOOK_MODE=no-tag OC_HOOK_TOTAL=60 OC_HOOK_MESSAGES_FILE="$STUB/messages.json" \
  OC_HOOK_DETAIL_FILE="$STUB/detail.json" OC_HOOK_SESSION_ID=ses-fb \
  OPENCODE_STUB_API_SCRIPT_PATHS=1 OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages.json" OC_PAGED_DETAIL_FILE="$STUB/detail.json" \
  OC_PAGED_PAGE_SIZE=200 OC_PAGED_QUERY_LOG="$STUB/query.log" \
  OPENCODE_STUB_SESSION_ID=ses-fb OPENCODE_STUB_SESSION_MARKER="$STUB/fb-started" \
  HERDR_STUB_START_MARKER="$STUB/fb-started" \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=10000 \
  run_boss run --project "$P_OC_FB" --once --json)"
check_eq "opencode fallback: settles" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode fallback: test gate ran" "true" "$(grep -q 'test gate for oc-fallback' "$P_OC_FB/.boss/journal.md" && echo true || echo false)"
check_eq "opencode fallback: diagnostic marks settled" "settled_fallback" "$(jq -r '.settle_diagnostic.reason // empty' "$P_OC_FB/.boss/state.json")"
check_eq "opencode fallback: diagnostic delivered false" "false" "$(jq -r '.settle_diagnostic.delivered' "$P_OC_FB/.boss/state.json")"
check_eq "opencode fallback: diagnostic evidence path" "terminal-session" "$(jq -r '.settle_diagnostic.delivered_by' "$P_OC_FB/.boss/state.json")"
check_eq "opencode fallback: diagnostic fallback flag" "true" "$(jq -r '.settle_diagnostic.fallback' "$P_OC_FB/.boss/state.json")"
check_eq "opencode fallback: diagnostic settled flag" "true" "$(jq -r '.settle_diagnostic.settled' "$P_OC_FB/.boss/state.json")"
check_eq "opencode fallback: diagnostic outcome" "succeeded" "$(jq -r '.settle_diagnostic.outcome' "$P_OC_FB/.boss/state.json")"
check_eq "opencode fallback: diagnostic message count" "60" "$(jq -r '.settle_diagnostic.message_count' "$P_OC_FB/.boss/state.json")"
check_contains "opencode fallback: journal records evidence path" "reason=settled_fallback" "$(cat "$P_OC_FB/.boss/journal.md")"
check_contains "opencode fallback: journal records fallback" "delivered_by=terminal-session fallback=true" "$(cat "$P_OC_FB/.boss/journal.md")"

# Busy session, running job, failed outcome and pre-prompt idle stay on the
# existing timeout path.
new_stub_state opencode-fallback-active
P_OC_FBA="$TMP/proj-opencode-fallback-active"
oc_paged_project "$P_OC_FBA" "oc-fb-active"
out="$(HERDR_PROMPT_HOOK="$OC_HOOK_SCRIPT" \
  OC_HOOK_MODE=no-tag OC_HOOK_TOTAL=5 OC_HOOK_MESSAGES_FILE="$STUB/messages.json" \
  OC_HOOK_DETAIL_FILE="$STUB/detail.json" OC_HOOK_SESSION_ID=ses-fba \
  OC_HOOK_ACTIVE_FILE="$STUB/active.json" \
  OPENCODE_STUB_API_SCRIPT_PATHS=1 OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages.json" OC_PAGED_DETAIL_FILE="$STUB/detail.json" \
  OPENCODE_STUB_ACTIVE_FILE="$STUB/active.json" \
  OPENCODE_STUB_SESSION_ID=ses-fba OPENCODE_STUB_SESSION_MARKER="$STUB/fba-started" \
  HERDR_STUB_START_MARKER="$STUB/fba-started" \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=2000 \
  run_boss run --project "$P_OC_FBA" --once --json)"
check_eq "opencode fallback active: times out" "worker_settle_timeout" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode fallback active: diagnostic timeout" "timeout" "$(jq -r '.settle_diagnostic.reason // empty' "$P_OC_FBA/.boss/state.json")"
check_eq "opencode fallback active: active recorded" "true" "$(jq -r '.settle_diagnostic.active' "$P_OC_FBA/.boss/state.json")"
check_eq "opencode fallback active: no test gate" "0" "$(grep -c 'test gate for oc-fb-active' "$P_OC_FBA/.boss/journal.md" || true)"
new_stub_state opencode-fallback-job
P_OC_FBJ="$TMP/proj-opencode-fallback-job"
oc_paged_project "$P_OC_FBJ" "oc-fb-job"
out="$(HERDR_PROMPT_HOOK="$OC_HOOK_SCRIPT" \
  OC_HOOK_MODE=no-tag OC_HOOK_TOTAL=5 OC_HOOK_MESSAGES_FILE="$STUB/messages.json" \
  OC_HOOK_DETAIL_FILE="$STUB/detail.json" OC_HOOK_SESSION_ID=ses-fbj \
  OC_HOOK_JOBS_FILE="$STUB/jobs.json" \
  OPENCODE_STUB_API_SCRIPT_PATHS=1 OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages.json" OC_PAGED_DETAIL_FILE="$STUB/detail.json" \
  OPENCODE_STUB_JOBS_FILE="$STUB/jobs.json" \
  OPENCODE_STUB_SESSION_ID=ses-fbj OPENCODE_STUB_SESSION_MARKER="$STUB/fbj-started" \
  HERDR_STUB_START_MARKER="$STUB/fbj-started" \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=2000 \
  run_boss run --project "$P_OC_FBJ" --once --json)"
check_eq "opencode fallback job: times out" "worker_settle_timeout" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode fallback job: diagnostic jobs" "1" "$(jq -r '.settle_diagnostic.running_jobs' "$P_OC_FBJ/.boss/state.json")"
check_eq "opencode fallback job: no test gate" "0" "$(grep -c 'test gate for oc-fb-job' "$P_OC_FBJ/.boss/journal.md" || true)"
new_stub_state opencode-fallback-preprompt
P_OC_FBP="$TMP/proj-opencode-fallback-preprompt"
oc_paged_project "$P_OC_FBP" "oc-fb-pre"
out="$(HERDR_PROMPT_HOOK="$OC_HOOK_SCRIPT" \
  OC_HOOK_MODE=no-tag OC_HOOK_TOTAL=5 OC_HOOK_MESSAGES_FILE="$STUB/messages.json" \
  OC_HOOK_DETAIL_FILE="$STUB/detail.json" OC_HOOK_SESSION_ID=ses-fbp \
  OC_HOOK_IDLE_OFFSET_MS=3600000 OC_HOOK_BUSY_OFFSET_MS=4000000 \
  OPENCODE_STUB_API_SCRIPT_PATHS=1 OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages.json" OC_PAGED_DETAIL_FILE="$STUB/detail.json" \
  OPENCODE_STUB_SESSION_ID=ses-fbp OPENCODE_STUB_SESSION_MARKER="$STUB/fbp-started" \
  HERDR_STUB_START_MARKER="$STUB/fbp-started" \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=2000 \
  run_boss run --project "$P_OC_FBP" --once --json)"
check_eq "opencode fallback preprompt: times out" "worker_settle_timeout" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode fallback preprompt: idle before prompt start" "true" "$(jq -r '.settle_diagnostic.idle < .settle_diagnostic.prompt_start_ms' "$P_OC_FBP/.boss/state.json")"
check_eq "opencode fallback preprompt: no test gate" "0" "$(grep -c 'test gate for oc-fb-pre' "$P_OC_FBP/.boss/journal.md" || true)"
# A busy preflight waits for the previous turn to become idle; the previous
# idle timestamp is after the pre-send capture but before the actual send and
# must not settle the new turn through the terminal-session fallback.
new_stub_state opencode-fallback-preflight-idle
P_OC_PFI="$TMP/proj-opencode-fallback-preflight-idle"
oc_paged_project "$P_OC_PFI" "oc-fb-pfi"
printf '{"data":{"ses-pfi":{"type":"running"}}}' >"$STUB/active.json"
(
  sleep 0.7
  printf '{"data":{}}' >"$STUB/active.json"
  flip_now="$(date +%s%3N)"
  printf '{"data":{"id":"ses-pfi","time":{"busy":%s,"idle":%s},"outcome":"succeeded"}}\n' "$((flip_now - 500))" "$flip_now" >"$STUB/detail.json"
) &
pfi_flip=$!
out="$(HERDR_PROMPT_HOOK="$OC_HOOK_SCRIPT" \
  OC_HOOK_MODE=no-tag OC_HOOK_TOTAL=5 OC_HOOK_MESSAGES_FILE="$STUB/messages.json" \
  OC_HOOK_SESSION_ID=ses-pfi \
  OPENCODE_STUB_API_SCRIPT_PATHS=1 OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages.json" OC_PAGED_DETAIL_FILE="$STUB/detail.json" \
  OC_PAGED_PAGE_SIZE=200 \
  OPENCODE_STUB_SESSION_ID=ses-pfi OPENCODE_STUB_ACTIVE_FILE="$STUB/active.json" \
  OPENCODE_STUB_SESSION_MARKER="$STUB/pfi-started" HERDR_STUB_START_MARKER="$STUB/pfi-started" \
  BOSS_OPENCODE_PREPROMPT_TIMEOUT_MS=5000 BOSS_AGENT_SETTLE_TIMEOUT_MS=3000 \
  run_boss run --project "$P_OC_PFI" --once --json)"
wait "$pfi_flip" 2>/dev/null || true
check_eq "opencode fallback preflight idle: times out" "worker_settle_timeout" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode fallback preflight idle: idle older than actual send" "true" "$(jq -r '.settle_diagnostic.idle < .settle_diagnostic.prompt_start_ms' "$P_OC_PFI/.boss/state.json")"
check_eq "opencode fallback preflight idle: no test gate" "0" "$(grep -c 'test gate for oc-fb-pfi' "$P_OC_PFI/.boss/journal.md" || true)"
new_stub_state opencode-fallback-failed
P_OC_FBF="$TMP/proj-opencode-fallback-failed"
oc_paged_project "$P_OC_FBF" "oc-fb-failed"
out="$(HERDR_PROMPT_HOOK="$OC_HOOK_SCRIPT" \
  OC_HOOK_MODE=no-tag OC_HOOK_TOTAL=5 OC_HOOK_MESSAGES_FILE="$STUB/messages.json" \
  OC_HOOK_DETAIL_FILE="$STUB/detail.json" OC_HOOK_SESSION_ID=ses-fbf \
  OC_HOOK_OUTCOME=failed \
  OPENCODE_STUB_API_SCRIPT_PATHS=1 OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages.json" OC_PAGED_DETAIL_FILE="$STUB/detail.json" \
  OPENCODE_STUB_SESSION_ID=ses-fbf OPENCODE_STUB_SESSION_MARKER="$STUB/fbf-started" \
  HERDR_STUB_START_MARKER="$STUB/fbf-started" \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=2000 \
  run_boss run --project "$P_OC_FBF" --once --json)"
check_eq "opencode fallback failed: times out" "worker_settle_timeout" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode fallback failed: outcome recorded" "failed" "$(jq -r '.settle_diagnostic.outcome' "$P_OC_FBF/.boss/state.json")"

# Unreadable active/job evidence keeps the unavailable-evidence path.
new_stub_state opencode-unreadable-active
P_OC_UA="$TMP/proj-opencode-unreadable-active"
oc_paged_project "$P_OC_UA" "oc-unread-active"
out="$(HERDR_PROMPT_HOOK="$OC_HOOK_SCRIPT" \
  OC_HOOK_MODE=no-tag OC_HOOK_TOTAL=5 OC_HOOK_MESSAGES_FILE="$STUB/messages.json" \
  OC_HOOK_DETAIL_FILE="$STUB/detail.json" OC_HOOK_SESSION_ID=ses-ua \
  OC_HOOK_ACTIVE_FILE="$STUB/active-bad.json" OC_HOOK_ACTIVE_CONTENT=not-json \
  OPENCODE_STUB_API_SCRIPT_PATHS=1 OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages.json" OC_PAGED_DETAIL_FILE="$STUB/detail.json" \
  OPENCODE_STUB_ACTIVE_FILE="$STUB/active-bad.json" \
  OPENCODE_STUB_SESSION_ID=ses-ua OPENCODE_STUB_SESSION_MARKER="$STUB/ua-started" \
  HERDR_STUB_START_MARKER="$STUB/ua-started" \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=2000 \
  run_boss run --project "$P_OC_UA" --once --json)"
check_eq "opencode unreadable active: pauses unavailable" "worker_settle_unavailable" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode unreadable active: diagnostic reason" "unreadable_active" "$(jq -r '.settle_diagnostic.reason // empty' "$P_OC_UA/.boss/state.json")"
check_contains "opencode unreadable active: journal evidence" "reason=unreadable_active" "$(cat "$P_OC_UA/.boss/journal.md")"
new_stub_state opencode-unreadable-jobs
P_OC_UJ="$TMP/proj-opencode-unreadable-jobs"
oc_paged_project "$P_OC_UJ" "oc-unread-jobs"
out="$(HERDR_PROMPT_HOOK="$OC_HOOK_SCRIPT" \
  OC_HOOK_MODE=no-tag OC_HOOK_TOTAL=5 OC_HOOK_MESSAGES_FILE="$STUB/messages.json" \
  OC_HOOK_DETAIL_FILE="$STUB/detail.json" OC_HOOK_SESSION_ID=ses-uj \
  OC_HOOK_JOBS_FILE="$STUB/jobs-bad.json" OC_HOOK_JOBS_CONTENT=not-json \
  OPENCODE_STUB_API_SCRIPT_PATHS=1 OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/messages.json" OC_PAGED_DETAIL_FILE="$STUB/detail.json" \
  OPENCODE_STUB_JOBS_FILE="$STUB/jobs-bad.json" \
  OPENCODE_STUB_SESSION_ID=ses-uj OPENCODE_STUB_SESSION_MARKER="$STUB/uj-started" \
  HERDR_STUB_START_MARKER="$STUB/uj-started" \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=2000 \
  run_boss run --project "$P_OC_UJ" --once --json)"
check_eq "opencode unreadable jobs: pauses unavailable" "worker_settle_unavailable" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "opencode unreadable jobs: diagnostic reason" "unreadable_jobs" "$(jq -r '.settle_diagnostic.reason // empty' "$P_OC_UJ/.boss/state.json")"
check_contains "opencode unreadable jobs: journal evidence" "reason=unreadable_jobs" "$(cat "$P_OC_UJ/.boss/journal.md")"

# Live settle diagnostic: persisted and visible in status/journal before the
# timeout, with paginated history cap metadata, then the wait still times out
# because the session is active.
new_stub_state opencode-live-diagnostic
P_OC_LIVE="$TMP/proj-opencode-live-diagnostic"
oc_paged_project "$P_OC_LIVE" "oc-live"
env PATH="$BIN:$PATH" HOME="$HOMEDIR" BOSS_STATE_DIR="$STATE" BOSS_LOG_FILE="$TMP/boss.log" HERDR_ENV=1 \
  HERDR_PROMPT_HOOK="$OC_HOOK_SCRIPT" \
  OC_HOOK_MODE=cap OC_HOOK_TOTAL=5 OC_HOOK_MESSAGES_FILE="$STUB/live-messages.json" \
  OC_HOOK_DETAIL_FILE="$STUB/live-detail.json" OC_HOOK_SESSION_ID=ses-live \
  OC_HOOK_ACTIVE_FILE="$STUB/live-active.json" \
  OPENCODE_STUB_API_SCRIPT_PATHS=1 OPENCODE_STUB_API_SCRIPT="$OC_PAGED_SCRIPT" \
  OC_PAGED_MESSAGES_FILE="$STUB/live-messages.json" OC_PAGED_DETAIL_FILE="$STUB/live-detail.json" \
  OC_PAGED_PAGE_SIZE=1 OC_PAGED_QUERY_LOG="$STUB/live-query.log" \
  BOSS_OPENCODE_MESSAGES_MAX_PAGES=2 BOSS_OPENCODE_SETTLE_DIAGNOSTIC_INTERVAL_MS=200 \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=10000 \
  OPENCODE_STUB_SESSION_ID=ses-live OPENCODE_STUB_ACTIVE_FILE="$STUB/live-active.json" \
  OPENCODE_STUB_SESSION_MARKER="$STUB/live-started" HERDR_STUB_START_MARKER="$STUB/live-started" \
  bash "$ROOT/runtime/bin/boss" run --project "$P_OC_LIVE" --once --json >"$STUB/live.out" 2>"$STUB/live.err" &
live_pid=$!
wait_for_bg "opencode live diagnostic: state shows wait evidence" \
  '[ -f "$P_OC_LIVE/.boss/state.json" ] && jq -e ".phase == \"apply\" and .settle_diagnostic != null and .settle_diagnostic.reason == \"unsettled\" and .settle_diagnostic.settled == false and .settle_diagnostic.delivered == false and .settle_diagnostic.message_count == 2 and .settle_diagnostic.pages_read == 2 and .settle_diagnostic.history_capped == true and .settle_diagnostic.outcome == \"succeeded\" and .settle_diagnostic.active == true and .settle_diagnostic.running_jobs == 0 and (.settle_diagnostic.elapsed_ms // -1) >= 100" "$P_OC_LIVE/.boss/state.json" >/dev/null 2>&1' "$live_pid"
check_eq "opencode live diagnostic: visible before timeout" "true" "$(kill -0 "$live_pid" 2>/dev/null && echo true || echo false)"
live_state="$(cat "$P_OC_LIVE/.boss/state.json")"
check_eq "opencode live diagnostic: state delivered false" "false" "$(printf '%s' "$live_state" | jq -r '.settle_diagnostic.delivered')"
check_eq "opencode live diagnostic: state message count" "2" "$(printf '%s' "$live_state" | jq -r '.settle_diagnostic.message_count')"
check_eq "opencode live diagnostic: state pages" "2" "$(printf '%s' "$live_state" | jq -r '.settle_diagnostic.pages_read')"
check_eq "opencode live diagnostic: state capped" "true" "$(printf '%s' "$live_state" | jq -r '.settle_diagnostic.history_capped')"
check_eq "opencode live diagnostic: state active" "true" "$(printf '%s' "$live_state" | jq -r '.settle_diagnostic.active')"
check_eq "opencode live diagnostic: state jobs" "0" "$(printf '%s' "$live_state" | jq -r '.settle_diagnostic.running_jobs')"
check_eq "opencode live diagnostic: state outcome" "succeeded" "$(printf '%s' "$live_state" | jq -r '.settle_diagnostic.outcome')"
live_status_json="$(run_boss status --project "$P_OC_LIVE" --json)"
check_eq "opencode live diagnostic: status json delivered" "false" "$(printf '%s' "$live_status_json" | jq -r '.settle_diagnostic.delivered')"
check_eq "opencode live diagnostic: status json counts" "2/2/true" "$(printf '%s' "$live_status_json" | jq -r '"\(.settle_diagnostic.message_count)/\(.settle_diagnostic.pages_read)/\(.settle_diagnostic.history_capped)"')"
live_status_text="$(run_boss status --project "$P_OC_LIVE")"
check_contains "opencode live diagnostic: status text reason" "worker settle evidence: reason=unsettled" "$live_status_text"
check_contains "opencode live diagnostic: status text delivered" "delivered=false" "$live_status_text"
check_contains "opencode live diagnostic: status text history" "messages=2 pages=2 history_capped=true" "$live_status_text"
check_contains "opencode live diagnostic: status text outcome" "outcome=succeeded" "$live_status_text"
check_contains "opencode live diagnostic: status text elapsed" "elapsed_ms=" "$live_status_text"
check_contains "opencode live diagnostic: journal live evidence" "OpenCode worker settle evidence: reason=unsettled" "$(cat "$P_OC_LIVE/.boss/journal.md")"
check_contains "opencode live diagnostic: journal live counts" "messages=2 pages=2 history_capped=true" "$(cat "$P_OC_LIVE/.boss/journal.md")"
wait_bounded "$live_pid" 20 || true
live_out="$(cat "$STUB/live.out")"
check_eq "opencode live diagnostic: active session eventually times out" "worker_settle_timeout" "$(printf '%s' "$live_out" | jq -r '.outcome')"

# 36. Complete prewritten change artifacts skip the exploration planner.
new_stub_state skip-explore
P_SKIP="$TMP/proj-skip-explore"
make_project "$P_SKIP"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_SKIP/boss.toml"
seed_change "$P_SKIP" "prewritten"
printf -- '- [ ] prewritten — pending\n' >"$P_SKIP/openspec/queue.md"
out="$(run_boss run --project "$P_SKIP" --once --json)"
check_eq "skip explore: complete change finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "skip explore: complete change archived" "prewritten" "$(printf '%s' "$out" | jq -r '.archived[0].change')"
check_contains "skip explore: journal skip line" "exploration skipped for prewritten: change artifacts already present" "$(cat "$P_SKIP/.boss/journal.md")"
check_not_contains "skip explore: no exploration started" "exploration started for prewritten" "$(cat "$P_SKIP/.boss/journal.md")"
check_eq "skip explore: no plan worker prompt" "0" "$(grep -c '^agent prompt .*plan-prewritten' "$HERDR_STUB_LOG" || true)"
check_eq "skip explore: apply worker prompted" "1" "$(grep -c '^apply$' "$HERDR_STUB_LOG" || true)"
check_eq "skip explore: no plan tab started" "0" "$(grep -c 'agent start plan-prewritten' "$HERDR_AGENT_START_LOG" || true)"
check_eq "skip explore: final result archived" "archived" "$(jq -r '.last_result.status // empty' "$P_SKIP/.boss/state.json")"
check_eq "skip explore: queue marks done" "done" "$(run_boss queue --project "$P_SKIP" --json | jq -r '.queue[] | select(.change=="prewritten") | .status')"

new_stub_state skip-explore-incomplete
P_SKIP_INC="$TMP/proj-skip-explore-incomplete"
make_project "$P_SKIP_INC"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_SKIP_INC/boss.toml"
mkdir -p "$P_SKIP_INC/openspec/changes/partial/specs/core"
printf '# Proposal partial\n' >"$P_SKIP_INC/openspec/changes/partial/proposal.md"
printf '# Spec\n' >"$P_SKIP_INC/openspec/changes/partial/specs/core/spec.md"
printf -- '- [ ] 1.1 Do it\n' >"$P_SKIP_INC/openspec/changes/partial/tasks.md"
printf -- '- [ ] partial — pending\n' >"$P_SKIP_INC/openspec/queue.md"
out="$(HERDR_NO_DESIGN=1 run_boss run --project "$P_SKIP_INC" --once --json)"
check_eq "skip explore: incomplete change still pauses" "artifacts_missing" "$(printf '%s' "$out" | jq -r '.outcome')"
check_contains "skip explore: incomplete runs planner" "exploration started for partial" "$(cat "$P_SKIP_INC/.boss/journal.md")"
check_not_contains "skip explore: incomplete no skip journal" "exploration skipped for partial" "$(cat "$P_SKIP_INC/.boss/journal.md")"
check_eq "skip explore: incomplete plan prompt sent" "1" "$(grep -c '^agent prompt .*plan-partial' "$HERDR_STUB_LOG" || true)"
check_eq "skip explore: incomplete phase stays explore" "explore" "$(printf '%s' "$out" | jq -r '.phase')"

# Resumed artifacts_missing request skips exploration once artifacts are present.
new_stub_state skip-explore-resume
P_SKIP_RESUME="$TMP/proj-skip-explore-resume"
make_project "$P_SKIP_RESUME"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_SKIP_RESUME/boss.toml"
printf -- '- [ ] resumed-pre — pending\n' >"$P_SKIP_RESUME/openspec/queue.md"
out="$(HERDR_NO_DESIGN=1 run_boss run --project "$P_SKIP_RESUME" --once --json)"
resume_req_id="$(jq -r '.pending_request.id // empty' "$P_SKIP_RESUME/.boss/state.json")"
check_eq "skip explore resume: initial artifacts_missing" "artifacts_missing" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "skip explore resume: initial planner ran" "1" "$(grep -c '^agent prompt .*plan-resumed-pre' "$HERDR_STUB_LOG" || true)"
printf '# Design late\n' >"$P_SKIP_RESUME/openspec/changes/resumed-pre/design.md"
run_boss answer "$resume_req_id" retry --project "$P_SKIP_RESUME" --json >/dev/null
out="$(run_boss resume --project "$P_SKIP_RESUME" --once --json)"
check_eq "skip explore resume: finishes after retry" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_contains "skip explore resume: journal skip line" "exploration skipped for resumed-pre: change artifacts already present" "$(cat "$P_SKIP_RESUME/.boss/journal.md")"
check_eq "skip explore resume: planner still prompted once" "1" "$(grep -c '^agent prompt .*plan-resumed-pre' "$HERDR_STUB_LOG" || true)"
check_contains "skip explore resume: planner start recorded once" "exploration started for resumed-pre" "$(cat "$P_SKIP_RESUME/.boss/journal.md")"
check_eq "skip explore resume: request cleared" "null" "$(jq -r '.pending_request // "null"' "$P_SKIP_RESUME/.boss/state.json")"
check_eq "skip explore resume: apply ran" "1" "$(grep -c '^apply$' "$HERDR_STUB_LOG" || true)"

# Complete artifacts skip a blocked plan-runner quota; incomplete changes still wait.
new_stub_state skip-explore-quota
P_QSKIP="$TMP/proj-skip-explore-quota"
make_project "$P_QSKIP" $'[quota]\npoll_s = 1' $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QSKIP/boss.toml"
seed_change "$P_QSKIP" "qskip-pre"
printf -- '- [ ] qskip-pre — pending\n' >"$P_QSKIP/openspec/queue.md"
write_codex_quota_file "$STUB/qskip-codex/2026/12/21/rollout.jsonl" 95 20 "$((QNOW + 5000))" "$((QNOW + 7200))" "$QOBS"
out="$(BOSS_CODEX_SESSIONS_DIR="$STUB/qskip-codex" BOSS_QUOTA_NOW="$QNOW" run_boss run --project "$P_QSKIP" --once --json)"
check_eq "skip explore quota: complete change finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_contains "skip explore quota: journal skip line" "exploration skipped for qskip-pre: change artifacts already present" "$(cat "$P_QSKIP/.boss/journal.md")"
check_not_contains "skip explore quota: no planner run" "exploration started for qskip-pre" "$(cat "$P_QSKIP/.boss/journal.md")"
check_not_contains "skip explore quota: no quota pause" "quota pause waiting_quota" "$(cat "$P_QSKIP/.boss/journal.md")"
check_eq "skip explore quota: no plan worker prompt" "0" "$(grep -c '^agent prompt .*plan-qskip-pre' "$HERDR_STUB_LOG" || true)"
check_eq "skip explore quota: apply worker prompted" "1" "$(grep -c '^apply$' "$HERDR_STUB_LOG" || true)"

new_stub_state skip-explore-quota-incomplete
P_QBLOCK="$TMP/proj-skip-explore-quota-incomplete"
make_project "$P_QBLOCK" $'[quota]\npoll_s = 1' $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QBLOCK/boss.toml"
printf -- '- [ ] qblock-pre — pending\n' >"$P_QBLOCK/openspec/queue.md"
write_codex_quota_file "$STUB/qblock-codex/2026/12/21/rollout.jsonl" 95 20 "$((QNOW + 5000))" "$((QNOW + 7200))" "$QOBS"
BOSS_CODEX_SESSIONS_DIR="$STUB/qblock-codex" BOSS_QUOTA_NOW="$QNOW" \
  run_boss run --project "$P_QBLOCK" --once --json >"$STUB/qblock.out" 2>"$STUB/qblock.err" &
qblock_pid=$!
wait_for_bg "skip explore quota: incomplete waits on plan quota" '[ -f "$P_QBLOCK/.boss/state.json" ] && [ "$(jq -r ".status // empty" "$P_QBLOCK/.boss/state.json")" = "waiting_quota" ]' "$qblock_pid"
qblock_state="$(cat "$P_QBLOCK/.boss/state.json" 2>/dev/null || printf '{}')"
check_eq "skip explore quota incomplete: provider codex" "codex" "$(printf '%s' "$qblock_state" | jq -r '.quota_wait.provider // empty')"
check_eq "skip explore quota incomplete: wait phase explore" "explore" "$(printf '%s' "$qblock_state" | jq -r '.quota_wait.phase // empty')"
check_contains "skip explore quota incomplete: quota pause journal" "quota pause waiting_quota (pre_start)" "$(cat "$P_QBLOCK/.boss/journal.md")"
check_not_contains "skip explore quota incomplete: no planner run" "exploration started for qblock-pre" "$(cat "$P_QBLOCK/.boss/journal.md")"
check_eq "skip explore quota incomplete: no plan prompt" "0" "$(grep -c '^agent prompt .*plan-qblock-pre' "$HERDR_STUB_LOG" || true)"
run_boss stop --project "$P_QBLOCK" --json >/dev/null
wait_bounded "$qblock_pid" 10 >/dev/null || true

# 37. Per-change queue runner overrides: parsing, CLI, precedence, snapshot
# immutability, visibility, early validation and read-only doctor checks.
new_stub_state queue-runner-overrides
P_QRO="$TMP/proj-queue-runner-overrides"
make_project "$P_QRO" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "claude"\nboss = "opencode"'
cat >>"$P_QRO/boss.toml" <<'EOF'

[runners.claude-core]
kind = "claude"
model = "claude-opus-5-5"
apply = "/openspec-apply-change {change}"
EOF
cat >"$P_QRO/openspec/queue.md" <<'EOF'
# Change queue
- [ ] band-fast-sync — pending [apply=claude-core]
- [ ] polar-sdk-9-1 — pending [plan=claude apply=claude-core review=claude]
- [ ] prose-brackets — pending mention [apply=fake] inside prose
- [ ] trailing-prose — pending see [note]
- [ ] malformed — pending [apply=]
- [ ] keep-note — pending — operator note [apply=claude-core]
- [ ] note-done — pending — operator note: done later [apply=claude]
| table-one | pending [apply=claude-core] |
| table-two | active | [plan=claude review=claude] |
| single [apply=claude] |
EOF
qjson="$(run_boss queue --project "$P_QRO" --json)"
check_eq "queue override: list apply parsed" "claude-core" \
  "$(printf '%s' "$qjson" | jq -r '.queue[] | select(.change=="band-fast-sync") | .runners.apply')"
check_eq "queue override: list status unchanged" "pending" \
  "$(printf '%s' "$qjson" | jq -r '.queue[] | select(.change=="band-fast-sync") | .status')"
check_eq "queue override: all roles parsed" "claude/claude-core/claude" \
  "$(printf '%s' "$qjson" | jq -r '.queue[] | select(.change=="polar-sdk-9-1") | "\(.runners.plan)/\(.runners.apply)/\(.runners.review)"')"
check_eq "queue override: prose brackets ignored" "true" \
  "$(printf '%s' "$qjson" | jq -r '(.queue[] | select(.change=="prose-brackets") | has("runners")) | not')"
check_eq "queue override: trailing prose ignored" "true" \
  "$(printf '%s' "$qjson" | jq -r '(.queue[] | select(.change=="trailing-prose") | has("runners")) | not')"
check_eq "queue override: malformed block ignored" "true" \
  "$(printf '%s' "$qjson" | jq -r '(.queue[] | select(.change=="malformed") | has("runners")) | not')"
check_eq "queue override: table trailing block parsed" "claude-core" \
  "$(printf '%s' "$qjson" | jq -r '.queue[] | select(.change=="table-one") | .runners.apply')"
check_eq "queue override: table last cell parsed" "active/claude/claude" \
  "$(printf '%s' "$qjson" | jq -r '.queue[] | select(.change=="table-two") | "\(.status)/\(.runners.plan)/\(.runners.review)"')"
check_eq "queue override: one-column table parsed" "claude" \
  "$(printf '%s' "$qjson" | jq -r '.queue[] | select(.change=="single") | .runners.apply')"
check_eq "queue override: description status word does not win" "pending" \
  "$(printf '%s' "$qjson" | jq -r '.queue[] | select(.change=="note-done") | .status')"
run_boss queue add cli-added --review claude --plan codex --apply claude --project "$P_QRO" >/dev/null
check_contains "queue override: add renders canonical suffix" \
  "- [ ] cli-added — pending [plan=codex apply=claude review=claude]" "$(cat "$P_QRO/openspec/queue.md")"
run_boss queue set cli-added --status active --project "$P_QRO" >/dev/null
check_contains "queue override: status update preserves suffix" \
  "- [ ] cli-added — active [plan=codex apply=claude review=claude]" "$(cat "$P_QRO/openspec/queue.md")"
run_boss queue set cli-added --apply none --project "$P_QRO" >/dev/null
check_contains "queue override: none clears role and keeps order" \
  "- [ ] cli-added — active [plan=codex review=claude]" "$(cat "$P_QRO/openspec/queue.md")"
qafter="$(run_boss queue --project "$P_QRO" --json)"
check_eq "queue override: cleared role absent" "null" \
  "$(printf '%s' "$qafter" | jq -r '.queue[] | select(.change=="cli-added") | .runners.apply // "null"')"
run_boss queue set keep-note --status active --project "$P_QRO" >/dev/null
check_contains "queue override: status rewrite keeps unrelated text" \
  "- [ ] keep-note — active — operator note [apply=claude-core]" "$(cat "$P_QRO/openspec/queue.md")"
run_boss queue set keep-note --review claude --project "$P_QRO" >/dev/null
check_contains "queue override: role update keeps unrelated text" \
  "- [ ] keep-note — active — operator note [apply=claude-core review=claude]" "$(cat "$P_QRO/openspec/queue.md")"
run_boss queue set table-one --status active --project "$P_QRO" >/dev/null
check_contains "queue override: table status update preserves override" \
  "| table-one | active [apply=claude-core] |" "$(cat "$P_QRO/openspec/queue.md")"
run_boss queue set single --review codex --project "$P_QRO" >/dev/null
check_contains "queue override: one-column table keeps suffix" \
  "| single | pending [apply=claude review=codex] |" "$(cat "$P_QRO/openspec/queue.md")"
qsingle="$(run_boss queue --project "$P_QRO" --json)"
check_eq "queue override: one-column table runners exposed" "claude/codex" \
  "$(printf '%s' "$qsingle" | jq -r '.queue[] | select(.change=="single") | "\(.runners.apply)/\(.runners.review)"')"
run_boss queue set note-done --status active --project "$P_QRO" >/dev/null
check_eq "queue override: preserved description status round-trips" "active" \
  "$(run_boss queue --project "$P_QRO" --json | jq -r '.queue[] | select(.change=="note-done") | .status')"
check_contains "queue override: preserved description text remains" \
  "- [ ] note-done — active — operator note: done later [apply=claude]" "$(cat "$P_QRO/openspec/queue.md")"
qhash_invalid_before="$(sha256sum "$P_QRO/openspec/queue.md" | cut -d' ' -f1)"
err="$(run_boss_fail queue set keep-note --status bogus --project "$P_QRO")"; rc=$?
check_eq "queue override: invalid status rejected" "2" "$rc"
check_contains "queue override: invalid status message" "pending, done or active" "$err"
check_eq "queue override: invalid status leaves queue" "$qhash_invalid_before" \
  "$(sha256sum "$P_QRO/openspec/queue.md" | cut -d' ' -f1)"
run_boss queue add review-check --review claude --project "$P_QRO" >/dev/null
run_boss review start review-check --project "$P_QRO" --runner claude --json >/dev/null
check_contains "queue override: explicit review journals cli source" \
  "(reviewer claude, source cli)" "$(cat "$P_QRO/.boss/journal.md")"
qhash_before="$(sha256sum "$P_QRO/openspec/queue.md" | cut -d' ' -f1)"
qdoc="$(run_boss doctor --project "$P_QRO" --json)"
check_eq "queue override: doctor valid overrides ok" "ok" \
  "$(printf '%s' "$qdoc" | jq -r '.checks[] | select(.id=="queue_runners") | .status')"
check_eq "queue override: doctor read-only queue" "$qhash_before" \
  "$(sha256sum "$P_QRO/openspec/queue.md" | cut -d' ' -f1)"
check_contains "queue override docs: README annotation" "- [ ] band-fast-sync — pending [apply=claude-core]" "$(cat "$ROOT/README.md")"
check_contains "queue override docs: README clear flag" "boss queue set band-fast-sync --apply none" "$(cat "$ROOT/README.md")"
check_contains "queue override docs: skill annotation" "[plan=claude apply=claude-core review=claude]" "$(cat "$ROOT/boss/SKILL.md")"

# Precedence and snapshot resolution (direct runtime helpers, no worker loops).
P_QRES="$TMP/proj-queue-resolution"
make_project "$P_QRES" "" $'[roles]\nplan = "opencode"\napply = "opencode"\nreview = "codex"\nboss = "opencode"'
cat >>"$P_QRES/boss.toml" <<'EOF'

[runners.claude-core]
kind = "claude"
model = "claude-opus-5-5"
apply = "/openspec-apply-change {change}"
EOF
printf -- '- [ ] res-change — pending [plan=codex apply=claude-core review=claude]\n' >"$P_QRES/openspec/queue.md"
resolve_roles="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; for r in plan apply review; do role_runner_name_and_source "$2" "$r" "" "$3"; done' _ "$ROOT" "$P_QRES" res-change)"
check_eq "queue override resolution: plan/apply/review from queue" \
  $'codex\tqueue\nclaude-core\tqueue\nclaude\tqueue' "$resolve_roles"
resolved_json="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; for r in plan apply review; do resolve_role_runner "$2" "$r" "" "$3" | jq -r .name; done' _ "$ROOT" "$P_QRES" res-change)"
check_eq "queue override resolution: each role selects runner" $'codex\nclaude-core\nclaude' "$resolved_json"
explicit_pair="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; role_runner_name_and_source "$2" apply opencode "$3"' _ "$ROOT" "$P_QRES" res-change)"
check_eq "queue override resolution: explicit CLI wins" $'opencode\tcli' "$explicit_pair"
explicit_name="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; resolve_role_runner "$2" apply opencode "$3" | jq -r .name' _ "$ROOT" "$P_QRES" res-change)"
check_eq "queue override resolution: explicit runner JSON" "opencode" "$explicit_name"
mkdir -p "$P_QRES/.boss"
jq -n '{version:1, active_change:"res-change", phase:"apply", status:"running"}' >"$P_QRES/.boss/state.json"
bash -c '. "$1/runtime/bin/boss-lib.sh"; ensure_active_change_runners_snapshot "$2" res-change' _ "$ROOT" "$P_QRES"
check_eq "queue override snapshot: built from queue" "res-change/queue/claude-core" \
  "$(jq -r '"\(.change_runners.change)/\(.change_runners.source)/\(.change_runners.runners.apply)"' "$P_QRES/.boss/state.json")"
run_boss queue set res-change --apply opencode --project "$P_QRES" >/dev/null
qres="$(run_boss queue --project "$P_QRES" --json)"
check_eq "queue override snapshot: queue edit visible" "opencode" \
  "$(printf '%s' "$qres" | jq -r '.queue[] | select(.change=="res-change") | .runners.apply')"
st_res="$(run_boss status --project "$P_QRES" --json)"
check_eq "queue override snapshot: status keeps snapshot runner" "claude-core/queue-snapshot" \
  "$(printf '%s' "$st_res" | jq -r '"\(.effective_runners.apply.runner)/\(.effective_runners.apply.source)"')"
snap_plan="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; role_runner_name_and_source "$2" plan "" res-change' _ "$ROOT" "$P_QRES")"
check_eq "queue override snapshot: plan snapshot source" $'codex\tqueue-snapshot' "$snap_plan"
snap_review="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; role_runner_name_and_source "$2" review "" res-change' _ "$ROOT" "$P_QRES")"
check_eq "queue override snapshot: review snapshot source" $'claude\tqueue-snapshot' "$snap_review"
eff_json="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; effective_runners_json "$2" res-change' _ "$ROOT" "$P_QRES")"
check_eq "queue override snapshot: effective runners JSON" "claude-core/queue-snapshot" \
  "$(printf '%s' "$eff_json" | jq -r '"\(.apply.runner)/\(.apply.source)"')"
# Older active state without a snapshot rebuilds it on first resume.
jq 'del(.change_runners)' "$P_QRES/.boss/state.json" >"$STUB/res-state"
mv "$STUB/res-state" "$P_QRES/.boss/state.json"
run_boss queue set res-change --apply claude-core --project "$P_QRES" >/dev/null
bash -c '. "$1/runtime/bin/boss-lib.sh"; ensure_active_change_runners_snapshot "$2" res-change' _ "$ROOT" "$P_QRES"
check_eq "queue override snapshot: older active rebuilt on resume" "claude-core" \
  "$(jq -r '.change_runners.runners.apply' "$P_QRES/.boss/state.json")"
check_contains "queue override snapshot: rebuild journaled" \
  "runner overrides snapshotted for res-change (source queue): plan=codex apply=claude-core review=claude" \
  "$(cat "$P_QRES/.boss/journal.md")"

# Complete artifacts with an apply override skip exploration and use it.
new_stub_state queue-override-run
P_QOR_RUN="$TMP/proj-queue-override-run"
make_project "$P_QOR_RUN"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QOR_RUN/boss.toml"
cat >>"$P_QOR_RUN/boss.toml" <<'EOF'

[runners.claude-core]
kind = "claude"
model = "claude-opus-5-5"
apply = "/openspec-apply-change {change}"
EOF
seed_change "$P_QOR_RUN" "band-fast-sync"
git -C "$P_QOR_RUN" add openspec
git -C "$P_QOR_RUN" commit -qm "seed band-fast-sync"
printf -- '- [ ] band-fast-sync — pending [apply=claude-core]\n' >"$P_QOR_RUN/openspec/queue.md"
st_before="$(run_boss status --project "$P_QOR_RUN" --json)"
check_eq "queue override status: next queue runners" "claude-core" \
  "$(printf '%s' "$st_before" | jq -r '.next_queue_runners.runners.apply')"
check_eq "queue override status: effective apply" "claude-core/queue" \
  "$(printf '%s' "$st_before" | jq -r '"\(.effective_runners.apply.runner)/\(.effective_runners.apply.source)"')"
st_text="$(run_boss status --project "$P_QOR_RUN")"
check_contains "queue override status text: effective runner" "effective runners:" "$st_text"
check_contains "queue override status text: runner source" "apply=claude-core[queue]" "$st_text"
out="$(run_boss run --project "$P_QOR_RUN" --once --json)"
check_eq "queue override run: finished" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "queue override run: effective apply runner" "claude-core" \
  "$(printf '%s' "$out" | jq -r '.effective_runners.apply.runner')"
check_eq "queue override run: effective apply source" "queue-snapshot" \
  "$(printf '%s' "$out" | jq -r '.effective_runners.apply.source')"
check_contains "queue override run: skip journal names apply runner" \
  "exploration skipped for band-fast-sync: change artifacts already present; apply uses claude-core (source queue-snapshot)" \
  "$(cat "$P_QOR_RUN/.boss/journal.md")"
check_contains "queue override run: apply phase journal runner" \
  "apply runner claude-core, source queue-snapshot" "$(cat "$P_QOR_RUN/.boss/journal.md")"
check_eq "queue override run: no plan prompt" "0" \
  "$(grep -c '^agent prompt .*plan-band-fast-sync' "$HERDR_STUB_LOG" || true)"
check_eq "queue override run: apply starts claude" "1" \
  "$(grep -c 'agent start apply-band-fast-sync --kind claude' "$HERDR_AGENT_START_LOG" || true)"
check_eq "queue override run: apply not global opencode" "0" \
  "$(grep -c 'agent start apply-band-fast-sync --kind opencode' "$HERDR_AGENT_START_LOG" || true)"
check_eq "queue override run: snapshot cleared after archive" "null" \
  "$(jq -r '.change_runners // "null"' "$P_QOR_RUN/.boss/state.json")"
check_contains "queue override run: done line keeps override" \
  "- [x] band-fast-sync — done [apply=claude-core]" "$(cat "$P_QOR_RUN/openspec/queue.md")"

# Unknown override runner fails before any branch, tab or worker and doctor
# reports it read-only.
new_stub_state queue-override-unknown
P_QOR_UK="$TMP/proj-queue-override-unknown"
make_project "$P_QOR_UK"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_QOR_UK/boss.toml"
seed_change "$P_QOR_UK" "unknown-runner-change"
git -C "$P_QOR_UK" add openspec
git -C "$P_QOR_UK" commit -qm "seed unknown-runner-change"
printf -- '- [ ] unknown-runner-change — pending [apply=missing-runner]\n' >"$P_QOR_UK/openspec/queue.md"
err="$(run_boss_fail run --project "$P_QOR_UK" --once --json)"; rc=$?
check_eq "queue override unknown: run fails" "1" "$rc"
check_contains "queue override unknown: error token" "unknown_runner" "$err"
check_contains "queue override unknown: names missing runner" "missing-runner" "$err"
check_eq "queue override unknown: no branch" "0" \
  "$(git -C "$P_QOR_UK" branch --format='%(refname:short)' | grep -c '^boss/' || true)"
check_eq "queue override unknown: no tab" "0" \
  "$(grep -c '^tab create ' "$HERDR_STUB_LOG" || true)"
check_eq "queue override unknown: no worker start" "0" \
  "$(wc -l <"$HERDR_AGENT_START_LOG" | tr -d ' ')"
check_contains "queue override unknown: queue untouched" \
  "- [ ] unknown-runner-change — pending [apply=missing-runner]" "$(cat "$P_QOR_UK/openspec/queue.md")"
uk_hash_before="$(sha256sum "$P_QOR_UK/openspec/queue.md" | cut -d' ' -f1)"
uk_doc="$(run_boss doctor --project "$P_QOR_UK" --json)"
check_eq "queue override unknown: doctor fails" "fail" \
  "$(printf '%s' "$uk_doc" | jq -r '.checks[] | select(.id=="queue_runners") | .status')"
check_contains "queue override unknown: doctor names runner" "missing-runner" \
  "$(printf '%s' "$uk_doc" | jq -r '.checks[] | select(.id=="queue_runners") | .hint')"
check_eq "queue override unknown: doctor read-only" "$uk_hash_before" \
  "$(sha256sum "$P_QOR_UK/openspec/queue.md" | cut -d' ' -f1)"
err="$(run_boss_fail queue run --project "$P_QOR_UK" --json)"; rc=$?
check_eq "queue override unknown: queue run fails" "1" "$rc"
check_contains "queue override unknown: queue run error token" "unknown_runner" "$err"
check_contains "queue override unknown: queue run names runner" "missing-runner" "$err"
check_eq "queue override unknown: queue run starts no supervisor" "absent" \
  "$([ -f "$P_QOR_UK/.boss/supervisor.json" ] && echo present || echo absent)"
check_eq "queue override unknown: queue run opens no status tab" "0" \
  "$(grep -c 'Boss queue' "$HERDR_STUB_LOG" || true)"

# 38. Codex settle evidence and bounded explore artifact guard.
codex_default_quiet="$(env -u BOSS_CODEX_SETTLE_QUIET_MS PATH="$BIN:$PATH" HOME="$HOMEDIR" \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; printf "%s\n" "$BOSS_CODEX_SETTLE_QUIET_MS"' _ "$ROOT")"
check_eq "codex settle: default quiet window is meaningful" "15000" "$codex_default_quiet"

# Early Herdr idle followed by late Codex session activity and late artifacts:
# old behavior paused with artifacts_missing immediately after Herdr idle.
new_stub_state codex-settle-early
P_CSE="$TMP/proj-codex-settle-early"
make_project "$P_CSE" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_CSE/boss.toml"
printf -- '- [ ] codex-early — pending\n' >"$P_CSE/openspec/queue.md"
mkdir -p "$STUB/codex-early/2026/12/22"
EARLY_SESSION="$STUB/codex-early/2026/12/22/rollout-ses-early.jsonl"
printf '{"type":"session_meta","payload":{"id":"ses-early"},"timestamp":%s}\n' "$(date +%s%3N)" >"$EARLY_SESSION"
cat >"$STUB/early-hook.sh" <<'EOF'
#!/usr/bin/env bash
text="${1:-}"; dir="${2:-}"
case "$text" in *"Explore the change"*) ;; *) exit 0 ;; esac
session="$CODEX_EARLY_SESSION"
change="$(printf '%s\n' "$text" | sed -n 's/.*change "\([^"]*\)".*/\1/p' | head -n 1)"
[ -n "$change" ] || exit 0
(
  for i in 1 2 3 4 5 6 7 8; do
    sleep 0.15
    printf '{"type":"event_msg","payload":{"type":"token_count"},"timestamp":%s}\n' "$(date +%s%3N)" >>"$session"
  done
  sleep 0.1
  printf '{"type":"event_msg","payload":{"type":"task_complete"},"timestamp":%s}\n' "$(date +%s%3N)" >>"$session"
) >/dev/null 2>&1 &
(
  sleep 0.45
  mkdir -p "$dir/openspec/changes/$change/specs/core"
  printf '# Proposal late\n' >"$dir/openspec/changes/$change/proposal.md"
  printf '# Spec late\n' >"$dir/openspec/changes/$change/specs/core/spec.md"
  sleep 0.35
  printf '# Design late\n' >"$dir/openspec/changes/$change/design.md"
  sleep 0.35
  printf -- '- [ ] 1.1 Do it late\n' >"$dir/openspec/changes/$change/tasks.md"
  sleep 0.25
) >/dev/null 2>&1 &
EOF
chmod +x "$STUB/early-hook.sh"
out="$(HERDR_NO_ARTIFACTS=1 HERDR_PROMPT_HOOK="$STUB/early-hook.sh" \
  HERDR_STUB_SESSION_ID=ses-early CODEX_EARLY_SESSION="$EARLY_SESSION" \
  BOSS_CODEX_SESSIONS_DIR="$STUB/codex-early" \
  BOSS_CODEX_SETTLE_QUIET_MS=1500 BOSS_CODEX_SETTLE_POLL_MS=50 \
  BOSS_ARTIFACT_GUARD_POLL_MS=50 BOSS_ARTIFACT_GUARD_TIMEOUT_MS=10000 \
  run_boss run --project "$P_CSE" --once --json)"
check_eq "codex settle early: late artifacts reach archive" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "codex settle early: archived change" "codex-early" "$(printf '%s' "$out" | jq -r '.archived[0].change // empty')"
check_not_contains "codex settle early: no premature artifacts_missing" "artifacts_missing" "$(cat "$P_CSE/.boss/journal.md")"
check_eq "codex settle early: turn complete evidence" "turn_complete" "$(jq -r '.settle_diagnostic.reason // empty' "$P_CSE/.boss/state.json")"
check_eq "codex settle early: session evidence readable" "true" "$(jq -r '.settle_diagnostic.session_readable // false' "$P_CSE/.boss/state.json")"
check_eq "codex settle early: diagnostic source" "codex_session+project" "$(jq -r '.settle_diagnostic.source // empty' "$P_CSE/.boss/state.json")"
check_contains "codex settle early: journal records settle evidence" "Codex worker settle evidence: reason=turn_complete" "$(cat "$P_CSE/.boss/journal.md")"
check_eq "codex settle early: artifact guard ready" "artifacts_ready" "$(jq -r '.artifact_guard.outcome // empty' "$P_CSE/.boss/state.json")"

# A genuinely quiet Codex turn still settles normally after the quiet window.
new_stub_state codex-settle-quiet
P_CSQ="$TMP/proj-codex-settle-quiet"
make_project "$P_CSQ" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_CSQ/boss.toml"
printf -- '- [ ] codex-quiet — pending\n' >"$P_CSQ/openspec/queue.md"
mkdir -p "$STUB/codex-quiet/2026/12/22"
printf '{"type":"session_meta","payload":{"id":"ses-quiet"},"timestamp":%s}\n' "$(date +%s%3N)" >"$STUB/codex-quiet/2026/12/22/rollout-ses-quiet.jsonl"
out="$(HERDR_STUB_SESSION_ID=ses-quiet BOSS_CODEX_SESSIONS_DIR="$STUB/codex-quiet" \
  BOSS_CODEX_SETTLE_QUIET_MS=200 BOSS_CODEX_SETTLE_POLL_MS=50 BOSS_ARTIFACT_GUARD_POLL_MS=50 \
  run_boss run --project "$P_CSQ" --once --json)"
check_eq "codex settle quiet: finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "codex settle quiet: reason quiet" "quiet" "$(jq -r '.settle_diagnostic.reason // empty' "$P_CSQ/.boss/state.json")"
check_eq "codex settle quiet: session readable" "true" "$(jq -r '.settle_diagnostic.session_readable // false' "$P_CSQ/.boss/state.json")"
check_contains "codex settle quiet: journal evidence" "Codex worker settle evidence: reason=quiet" "$(cat "$P_CSQ/.boss/journal.md")"

# Unreadable Codex session and project evidence falls back to Herdr without
# inventing evidence; the artifact guard still pauses for missing artifacts.
new_stub_state codex-settle-unreadable
P_CSU="$TMP/proj-codex-settle-unreadable"
make_project "$P_CSU" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
printf -- '- [ ] codex-unread — pending\n' >"$P_CSU/openspec/queue.md"
out="$(HERDR_NO_ARTIFACTS=1 HERDR_STUB_SESSION_ID=ses-unread \
  BOSS_CODEX_SESSIONS_DIR="$STUB/no-codex-sessions" \
  BOSS_CODEX_SETTLE_QUIET_MS=200 BOSS_CODEX_SETTLE_POLL_MS=50 BOSS_ARTIFACT_GUARD_POLL_MS=50 \
  BOSS_ARTIFACT_GUARD_TIMEOUT_MS=1000 \
  run_boss run --project "$P_CSU" --once --json)"
check_eq "codex settle unreadable: fallback quiet pause" "artifacts_missing" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "codex settle unreadable: fallback reason" "herdr_fallback" "$(jq -r '.settle_diagnostic.reason // empty' "$P_CSU/.boss/state.json")"
check_eq "codex settle unreadable: no invented session" "false" "$(jq -r '.settle_diagnostic.session_readable // false' "$P_CSU/.boss/state.json")"
check_eq "codex settle unreadable: fallback source" "herdr" "$(jq -r '.settle_diagnostic.source // empty' "$P_CSU/.boss/state.json")"
check_contains "codex settle unreadable: journal fallback" "Codex worker settle evidence: reason=herdr_fallback" "$(cat "$P_CSU/.boss/journal.md")"

# Unreadable evidence must not settle a worker whose Herdr state is working;
# fallback only applies after Herdr is terminal.
new_stub_state codex-unreadable-working
P_CUW="$TMP/proj-codex-unreadable-working"
make_project "$P_CUW" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
printf -- '- [ ] codex-working — pending\n' >"$P_CUW/openspec/queue.md"
cat >"$STUB/codex-working-hook.sh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  *"Explore the change"*) printf 'working' >"$HERDR_STUB_AGENT_STATUS_FILE" ;;
esac
exit 0
EOF
chmod +x "$STUB/codex-working-hook.sh"
out="$(HERDR_NO_ARTIFACTS=1 HERDR_PROMPT_HOOK="$STUB/codex-working-hook.sh" \
  HERDR_STUB_AGENT_STATUS_FILE="$STUB/codex-working.status" \
  HERDR_STUB_SESSION_ID=ses-working BOSS_CODEX_SESSIONS_DIR="$STUB/no-codex-sessions" \
  BOSS_CODEX_SETTLE_QUIET_MS=200 BOSS_CODEX_SETTLE_POLL_MS=50 BOSS_AGENT_SETTLE_TIMEOUT_MS=700 \
  run_boss run --project "$P_CUW" --once --json)"
cuw_req="$(jq -c '.pending_request // null' "$P_CUW/.boss/state.json")"
check_eq "codex unreadable working: timeout instead of fallback settle" "worker_settle_timeout" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "codex unreadable working: request kind" "worker_settle_timeout" "$(printf '%s' "$cuw_req" | jq -r '.kind')"
check_eq "codex unreadable working: diagnostic timeout" "timeout" "$(jq -r '.settle_diagnostic.reason // empty' "$P_CUW/.boss/state.json")"
check_eq "codex unreadable working: active change preserved" "codex-working" "$(jq -r '.active_change // empty' "$P_CUW/.boss/state.json")"

# A Codex worker whose session continues to show activity times out with the
# existing named settle-timeout outcome.
new_stub_state codex-settle-stuck
P_CSS="$TMP/proj-codex-settle-stuck"
make_project "$P_CSS" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
printf -- '- [ ] codex-stuck — pending\n' >"$P_CSS/openspec/queue.md"
mkdir -p "$STUB/codex-stuck/2026/12/22"
STUCK_SESSION="$STUB/codex-stuck/2026/12/22/rollout-ses-stuck.jsonl"
printf '{"type":"session_meta","payload":{"id":"ses-stuck"},"timestamp":%s}\n' "$(date +%s%3N)" >"$STUCK_SESSION"
cat >"$STUB/stuck-hook.sh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in *"Explore the change"*) ;; *) exit 0 ;; esac
(
  i=0
  while [ "$i" -lt 100 ]; do
    printf '{"type":"event_msg","payload":{"type":"token_count"},"timestamp":%s}\n' "$(date +%s%3N)" >>"$CODEX_STUCK_SESSION"
    i=$((i + 1))
    [ -f "$CODEX_STUCK_STOP" ] && break
    sleep 0.1
  done
) >/dev/null 2>&1 &
EOF
chmod +x "$STUB/stuck-hook.sh"
out="$(HERDR_NO_ARTIFACTS=1 HERDR_PROMPT_HOOK="$STUB/stuck-hook.sh" \
  HERDR_STUB_SESSION_ID=ses-stuck CODEX_STUCK_SESSION="$STUCK_SESSION" \
  CODEX_STUCK_STOP="$STUB/stuck-stop" \
  BOSS_CODEX_SESSIONS_DIR="$STUB/codex-stuck" \
  BOSS_CODEX_SETTLE_QUIET_MS=500 BOSS_CODEX_SETTLE_POLL_MS=50 \
  BOSS_AGENT_SETTLE_TIMEOUT_MS=1000 \
  run_boss run --project "$P_CSS" --once --json)"
: >"$STUB/stuck-stop"
stuck_req="$(jq -c '.pending_request // null' "$P_CSS/.boss/state.json")"
check_eq "codex settle stuck: named timeout outcome" "worker_settle_timeout" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "codex settle stuck: request kind" "worker_settle_timeout" "$(printf '%s' "$stuck_req" | jq -r '.kind')"
check_eq "codex settle stuck: diagnostic timeout" "timeout" "$(jq -r '.settle_diagnostic.reason // empty' "$P_CSS/.boss/state.json")"
check_eq "codex settle stuck: active change preserved" "codex-stuck" "$(jq -r '.active_change // empty' "$P_CSS/.boss/state.json")"
check_contains "codex settle stuck: journal timeout evidence" "reason=timeout" "$(cat "$P_CSS/.boss/journal.md")"

# Bounded artifact guard: activity and late artifact writes extend the guard,
# and it advances as soon as all artifacts are ready.
new_stub_state artifact-guard-late
P_AGL="$TMP/proj-artifact-guard-late"
make_project "$P_AGL"
mkdir -p "$P_AGL/.boss"
AGL_STARTED="$(date +%s%3N)"
jq -n --argjson sm "$AGL_STARTED" '{version:1, active_change:"guard-late", phase:"explore", branch:"boss/guard-late",
  status:"running", paused:false,
  workers:{plan:{kind:"codex", agent:"plan-guard-late", pane_id:"pane-guard",
    session_id:"ses-none", runner:"codex", started_ms:$sm}},
  settle_diagnostic:{reason:"old", prompt_start_ms:1}}' >"$P_AGL/.boss/state.json"
(
  sleep 0.15
  mkdir -p "$P_AGL/openspec/changes/guard-late/specs/core"
  printf '# Proposal late\n' >"$P_AGL/openspec/changes/guard-late/proposal.md"
  printf '# Spec late\n' >"$P_AGL/openspec/changes/guard-late/specs/core/spec.md"
  sleep 0.2
  printf '# Design late\n' >"$P_AGL/openspec/changes/guard-late/design.md"
  sleep 0.2
  printf -- '- [ ] 1.1 Do it late\n' >"$P_AGL/openspec/changes/guard-late/tasks.md"
) >/dev/null 2>&1 &
agl_rc=0
guard_out="$(HERDR_STUB_SESSION_ID=ses-none BOSS_CODEX_SESSIONS_DIR="$STUB/no-codex-sessions" \
  BOSS_CODEX_SETTLE_QUIET_MS=400 BOSS_ARTIFACT_GUARD_POLL_MS=50 \
  BOSS_ARTIFACT_GUARD_TIMEOUT_MS=10000 \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; . "$1/runtime/bin/boss-apply.sh"; guard_plan_artifacts "$2" guard-late' \
  _ "$ROOT" "$P_AGL")" || agl_rc=$?
check_eq "artifact guard late: returns ready" "0" "$agl_rc"
check_eq "artifact guard late: outcome ready" "artifacts_ready" "$(printf '%s' "$guard_out" | jq -r '.outcome')"
check_eq "artifact guard late: state outcome ready" "artifacts_ready" "$(jq -r '.artifact_guard.outcome // empty' "$P_AGL/.boss/state.json")"
check_eq "artifact guard late: artifact mtimes recorded" "true" \
  "$(jq -r '(.artifact_guard.artifact_mtimes | length) >= 4' "$P_AGL/.boss/state.json")"
check_eq "artifact guard late: worker evidence recorded" "true" \
  "$(jq -r '.artifact_guard.worker.project_readable == true' "$P_AGL/.boss/state.json")"
check_eq "artifact guard late: prompt start falls back to worker start" "$AGL_STARTED" \
  "$(jq -r '.artifact_guard.worker.prompt_start_ms // empty' "$P_AGL/.boss/state.json")"
check_contains "artifact guard late: journal outcome" "artifact guard for guard-late: outcome=artifacts_ready" \
  "$(cat "$P_AGL/.boss/journal.md")"

# Active worker writes across multiple quiet windows extend the guard only
# while the bounded deadline allows, then complete.
new_stub_state artifact-guard-extend
P_AGX="$TMP/proj-artifact-guard-extend"
make_project "$P_AGX"
mkdir -p "$P_AGX/.boss"
AGX_STARTED="$(date +%s%3N)"
jq -n --argjson sm "$AGX_STARTED" '{version:1, active_change:"guard-extend", phase:"explore", branch:"boss/guard-extend",
  status:"running", paused:false,
  workers:{plan:{kind:"codex", agent:"plan-guard-extend", pane_id:"pane-guard",
    session_id:"ses-none", runner:"codex", started_ms:$sm}},
  settle_diagnostic:{reason:"old", prompt_start_ms:1}}' >"$P_AGX/.boss/state.json"
(
  for _ in 1 2 3 4 5 6 7; do
    sleep 0.12
    printf 'activity\n' >>"$P_AGX/worker-activity.txt"
  done
) >/dev/null 2>&1 &
(
  sleep 0.2
  mkdir -p "$P_AGX/openspec/changes/guard-extend/specs/core"
  printf '# Proposal\n' >"$P_AGX/openspec/changes/guard-extend/proposal.md"
  printf '# Spec\n' >"$P_AGX/openspec/changes/guard-extend/specs/core/spec.md"
  sleep 0.35
  printf '# Design\n' >"$P_AGX/openspec/changes/guard-extend/design.md"
  sleep 0.35
  printf -- '- [ ] 1.1 Do it\n' >"$P_AGX/openspec/changes/guard-extend/tasks.md"
) >/dev/null 2>&1 &
agx_rc=0
guard_x_out="$(HERDR_STUB_SESSION_ID=ses-none BOSS_CODEX_SESSIONS_DIR="$STUB/no-codex-sessions" \
  BOSS_CODEX_SETTLE_QUIET_MS=250 BOSS_ARTIFACT_GUARD_POLL_MS=50 \
  BOSS_ARTIFACT_GUARD_TIMEOUT_MS=10000 \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; . "$1/runtime/bin/boss-apply.sh"; guard_plan_artifacts "$2" guard-extend' \
  _ "$ROOT" "$P_AGX")" || agx_rc=$?
check_eq "artifact guard extend: returns ready within bounds" "0" "$agx_rc"
check_eq "artifact guard extend: outcome ready" "artifacts_ready" "$(printf '%s' "$guard_x_out" | jq -r '.outcome')"
check_eq "artifact guard extend: extended past one quiet window" "true" \
  "$(printf '%s' "$guard_x_out" | jq -r '(.elapsed_ms // 0) >= 500')"
check_eq "artifact guard extend: activity evidence recorded" "true" \
  "$(printf '%s' "$guard_x_out" | jq -r '(.artifact_mtimes | length) >= 4 and (.changed_latest_ms != null)')"

# A quiet gap longer than the quiet window must not pause a Codex guard early:
# late artifacts after an 800 ms gap arrive while the bounded guard still runs.
new_stub_state artifact-guard-gap
P_AGG="$TMP/proj-artifact-guard-gap"
make_project "$P_AGG"
mkdir -p "$P_AGG/.boss" "$STUB/codex-gap/2026/12/22"
AGG_STARTED="$(date +%s%3N)"
AGG_OLD=$((AGG_STARTED - 60000))
printf '{"type":"session_meta","payload":{"id":"ses-gap"},"timestamp":%s}\n{"type":"event_msg","payload":{"type":"task_complete"},"timestamp":%s}\n' \
  "$AGG_OLD" "$AGG_OLD" >"$STUB/codex-gap/2026/12/22/rollout-ses-gap.jsonl"
printf 'unrelated operator file\n' >"$P_AGG/unrelated-old.txt"
touch -d '2020-01-01 00:00:00' "$P_AGG/unrelated-old.txt"
jq -n --argjson sm "$AGG_STARTED" '{version:1, active_change:"guard-gap", phase:"explore", branch:"boss/guard-gap",
  status:"running", paused:false,
  workers:{plan:{kind:"codex", agent:"plan-guard-gap", pane_id:"pane-guard",
    session_id:"ses-gap", runner:"codex", started_ms:$sm}},
  settle_diagnostic:{reason:"old", prompt_start_ms:1}}' >"$P_AGG/.boss/state.json"
(
  sleep 0.8
  mkdir -p "$P_AGG/openspec/changes/guard-gap/specs/core"
  printf '# Proposal late gap\n' >"$P_AGG/openspec/changes/guard-gap/proposal.md"
  printf '# Spec late gap\n' >"$P_AGG/openspec/changes/guard-gap/specs/core/spec.md"
  sleep 0.1
  printf '# Design late gap\n' >"$P_AGG/openspec/changes/guard-gap/design.md"
  sleep 0.1
  printf -- '- [ ] 1.1 Do it late\n' >"$P_AGG/openspec/changes/guard-gap/tasks.md"
) >/dev/null 2>&1 &
agg_rc=0
guard_gap_out="$(HERDR_STUB_SESSION_ID=ses-gap BOSS_CODEX_SESSIONS_DIR="$STUB/codex-gap" \
  BOSS_CODEX_SETTLE_QUIET_MS=200 BOSS_ARTIFACT_GUARD_POLL_MS=50 \
  BOSS_ARTIFACT_GUARD_TIMEOUT_MS=4000 \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; . "$1/runtime/bin/boss-apply.sh"; guard_plan_artifacts "$2" guard-gap' \
  _ "$ROOT" "$P_AGG")" || agg_rc=$?
check_eq "artifact guard gap: waits past quiet window for late artifacts" "0" "$agg_rc"
check_eq "artifact guard gap: outcome ready" "artifacts_ready" "$(printf '%s' "$guard_gap_out" | jq -r '.outcome')"
check_eq "artifact guard gap: old turn-complete marker ignored" "false" \
  "$(printf '%s' "$guard_gap_out" | jq -r '.worker.turn_complete // false')"
check_eq "artifact guard gap: old unrelated dirty path ignored" "true" \
  "$(printf '%s' "$guard_gap_out" | jq -r '((.changed_paths // []) | index("unrelated-old.txt")) == null')"
check_eq "artifact guard gap: prompt start uses worker start" "$AGG_STARTED" \
  "$(printf '%s' "$guard_gap_out" | jq -r '.worker.prompt_start_ms // empty')"

# Non-Codex plan workers honor project activity and artifact writes too: a
# Claude guard with regular writes must not pause on the first poll.
new_stub_state artifact-guard-claude
P_AGC="$TMP/proj-artifact-guard-claude"
make_project "$P_AGC"
mkdir -p "$P_AGC/.boss"
AGC_STARTED="$(date +%s%3N)"
jq -n --argjson sm "$AGC_STARTED" '{version:1, active_change:"guard-claude", phase:"explore", branch:"boss/guard-claude",
  status:"running", paused:false,
  workers:{plan:{kind:"claude", agent:"plan-guard-claude", pane_id:"pane-guard",
    runner:"claude", started_ms:$sm}},
  settle_diagnostic:{reason:"old", prompt_start_ms:1}}' >"$P_AGC/.boss/state.json"
cat >"$STUB/claude-guard-activity.sh" <<'EOF'
#!/usr/bin/env bash
dir="$1"
stop="$2"
change="$3"
i=0
while [ "$i" -lt 100 ] && [ ! -f "$stop" ]; do
  printf 'activity\n' >>"$dir/worker-activity.txt"
  case "$i" in
    1) mkdir -p "$dir/openspec/changes/$change/specs/core"; printf '# Proposal\n' >"$dir/openspec/changes/$change/proposal.md"; printf '# Spec\n' >"$dir/openspec/changes/$change/specs/core/spec.md" ;;
    4) printf '# Design\n' >"$dir/openspec/changes/$change/design.md" ;;
    7) printf -- '- [ ] 1.1 Do it\n' >"$dir/openspec/changes/$change/tasks.md" ;;
  esac
  i=$((i + 1))
  sleep 0.1
done
EOF
chmod +x "$STUB/claude-guard-activity.sh"
"$STUB/claude-guard-activity.sh" "$P_AGC" "$STUB/claude-guard.stop" guard-claude >/dev/null 2>&1 &
agc_rc=0
guard_c_out="$(HERDR_STUB_SESSION_ID=ses-none \
  BOSS_CODEX_SETTLE_QUIET_MS=250 BOSS_ARTIFACT_GUARD_POLL_MS=50 \
  BOSS_ARTIFACT_GUARD_TIMEOUT_MS=5000 \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; . "$1/runtime/bin/boss-apply.sh"; guard_plan_artifacts "$2" guard-claude' \
  _ "$ROOT" "$P_AGC")" || agc_rc=$?
: >"$STUB/claude-guard.stop"
check_eq "artifact guard claude: activity prevents early pause" "0" "$agc_rc"
check_eq "artifact guard claude: outcome ready" "artifacts_ready" "$(printf '%s' "$guard_c_out" | jq -r '.outcome')"
check_eq "artifact guard claude: activity evidence recorded" "true" \
  "$(printf '%s' "$guard_c_out" | jq -r '(.changed_latest_ms != null)')"

# Activity continuing past the initial guard deadline extends the deadline up to
# the bounded cap and still accepts the late artifacts.
new_stub_state artifact-guard-extend-deadline
P_AGE="$TMP/proj-artifact-guard-extend-deadline"
make_project "$P_AGE"
mkdir -p "$P_AGE/.boss"
AGE_STARTED="$(date +%s%3N)"
jq -n --argjson sm "$AGE_STARTED" '{version:1, active_change:"guard-deadline", phase:"explore", branch:"boss/guard-deadline",
  status:"running", paused:false,
  workers:{plan:{kind:"codex", agent:"plan-guard-deadline", pane_id:"pane-guard",
    session_id:"ses-none", runner:"codex", started_ms:$sm}},
  settle_diagnostic:{reason:"old", prompt_start_ms:1}}' >"$P_AGE/.boss/state.json"
cat >"$STUB/deadline-activity.sh" <<'EOF'
#!/usr/bin/env bash
dir="$1"
stop="$2"
change="$3"
i=0
while [ "$i" -lt 100 ] && [ ! -f "$stop" ]; do
  printf 'activity\n' >>"$dir/worker-activity.txt"
  case "$i" in
    11)
      mkdir -p "$dir/openspec/changes/$change/specs/core"
      printf '# Proposal late deadline\n' >"$dir/openspec/changes/$change/proposal.md"
      printf '# Spec late deadline\n' >"$dir/openspec/changes/$change/specs/core/spec.md"
      printf '# Design late deadline\n' >"$dir/openspec/changes/$change/design.md"
      printf -- '- [ ] 1.1 Do it late\n' >"$dir/openspec/changes/$change/tasks.md"
      ;;
  esac
  i=$((i + 1))
  sleep 0.15
done
EOF
chmod +x "$STUB/deadline-activity.sh"
"$STUB/deadline-activity.sh" "$P_AGE" "$STUB/deadline-activity.stop" guard-deadline >/dev/null 2>&1 &
age_rc=0
guard_age_out="$(HERDR_STUB_SESSION_ID=ses-none BOSS_CODEX_SESSIONS_DIR="$STUB/no-codex-sessions" \
  BOSS_CODEX_SETTLE_QUIET_MS=200 BOSS_ARTIFACT_GUARD_POLL_MS=50 \
  BOSS_ARTIFACT_GUARD_TIMEOUT_MS=800 BOSS_ARTIFACT_GUARD_MAX_TIMEOUT_MS=5000 \
  bash -c '. "$1/runtime/bin/boss-lib.sh"; . "$1/runtime/bin/boss-apply.sh"; guard_plan_artifacts "$2" guard-deadline' \
  _ "$ROOT" "$P_AGE")" || age_rc=$?
: >"$STUB/deadline-activity.stop"
check_eq "artifact guard deadline: activity extends past initial timeout" "0" "$age_rc"
check_eq "artifact guard deadline: outcome ready" "artifacts_ready" "$(printf '%s' "$guard_age_out" | jq -r '.outcome')"
check_eq "artifact guard deadline: elapsed exceeds initial timeout" "true" \
  "$(printf '%s' "$guard_age_out" | jq -r '(.elapsed_ms // 0) >= 900')"
check_eq "artifact guard deadline: extension recorded within cap" "true" \
  "$(printf '%s' "$guard_age_out" | jq -r '(.extended_ms // 0) > 0 and (.timeout_ms == 800) and (.max_timeout_ms == 5000)')"

# Active worker never becomes quiet: guard ends in the existing settle timeout
# outcome through the explore branch, preserving the active change.
new_stub_state artifact-guard-timeout
P_AGT="$TMP/proj-artifact-guard-timeout"
make_project "$P_AGT" "" $'[roles]\nplan = "claude"\napply = "opencode"\nboss = "opencode"'
printf -- '- [ ] guard-timeout — pending\n' >"$P_AGT/openspec/queue.md"
cat >"$STUB/guard-timeout-hook.sh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  *"Explore the change"*) printf 'working' >"$HERDR_STUB_AGENT_STATUS_FILE" ;;
esac
exit 0
EOF
chmod +x "$STUB/guard-timeout-hook.sh"
out="$(HERDR_NO_ARTIFACTS=1 HERDR_PROMPT_HOOK="$STUB/guard-timeout-hook.sh" \
  HERDR_STUB_AGENT_STATUS_FILE="$STUB/guard-timeout.status" \
  BOSS_ARTIFACT_GUARD_TIMEOUT_MS=700 BOSS_ARTIFACT_GUARD_MAX_TIMEOUT_MS=1200 \
  BOSS_ARTIFACT_GUARD_POLL_MS=50 BOSS_CODEX_SETTLE_QUIET_MS=300 \
  run_boss run --project "$P_AGT" --once --json)"
agt_req="$(jq -c '.pending_request // null' "$P_AGT/.boss/state.json")"
check_eq "artifact guard timeout: outcome" "worker_settle_timeout" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "artifact guard timeout: request kind" "worker_settle_timeout" "$(printf '%s' "$agt_req" | jq -r '.kind')"
check_eq "artifact guard timeout: guard outcome" "worker_settle_timeout" \
  "$(jq -r '.artifact_guard.outcome // empty' "$P_AGT/.boss/state.json")"
check_eq "artifact guard timeout: bounded extension cap recorded" "700/1200" \
  "$(jq -r '"\(.artifact_guard.timeout_ms)/\(.artifact_guard.max_timeout_ms)"' "$P_AGT/.boss/state.json")"
check_eq "artifact guard timeout: last result carries guard" "worker_settle_timeout" \
  "$(jq -r '.last_result.artifact_guard.outcome // empty' "$P_AGT/.boss/state.json")"
check_eq "artifact guard timeout: active change preserved" "guard-timeout" \
  "$(jq -r '.active_change // empty' "$P_AGT/.boss/state.json")"
check_eq "artifact guard timeout: phase preserved" "explore" \
  "$(jq -r '.phase // empty' "$P_AGT/.boss/state.json")"
check_eq "artifact guard timeout: apply never started" "0" \
  "$(grep -c '^apply$' "$HERDR_STUB_LOG" || true)"
check_contains "artifact guard timeout: journal outcome" "artifact guard for guard-timeout: outcome=worker_settle_timeout" \
  "$(cat "$P_AGT/.boss/journal.md")"

# A quiet worker with genuinely missing artifacts still pauses with
# artifacts_missing and carries the guard evidence in the request context.
new_stub_state artifact-guard-missing
P_AGM="$TMP/proj-artifact-guard-missing"
make_project "$P_AGM" "" $'[roles]\nplan = "codex"\napply = "opencode"\nboss = "opencode"'
printf -- '- [ ] guard-missing — pending\n' >"$P_AGM/openspec/queue.md"
out="$(HERDR_NO_ARTIFACTS=1 HERDR_STUB_SESSION_ID=ses-missing \
  BOSS_CODEX_SESSIONS_DIR="$STUB/no-codex-sessions" \
  BOSS_CODEX_SETTLE_QUIET_MS=200 BOSS_CODEX_SETTLE_POLL_MS=50 \
  BOSS_ARTIFACT_GUARD_POLL_MS=50 BOSS_ARTIFACT_GUARD_TIMEOUT_MS=1000 \
  run_boss run --project "$P_AGM" --once --json)"
agm_req="$(jq -c '.pending_request // null' "$P_AGM/.boss/state.json")"
check_eq "artifact guard missing: pause outcome" "artifacts_missing" "$(printf '%s' "$out" | jq -r '.outcome')"
check_eq "artifact guard missing: guard outcome" "artifacts_missing" \
  "$(jq -r '.artifact_guard.outcome // empty' "$P_AGM/.boss/state.json")"
check_eq "artifact guard missing: request context guard evidence" "artifacts_missing" \
  "$(printf '%s' "$agm_req" | jq -r '.context.artifact_guard.outcome // empty')"
check_eq "artifact guard missing: active change inspectable" "guard-missing|explore" \
  "$(jq -r '"\(.active_change // "")|\(.phase // "")"' "$P_AGM/.boss/state.json")"
check_eq "artifact guard missing: journal outcome" "1" \
  "$(grep -c 'artifact guard for guard-missing: outcome=artifacts_missing' "$P_AGM/.boss/journal.md" || true)"

# Complete prewritten changes still skip exploration and the guard.
new_stub_state artifact-guard-skip
P_AGS="$TMP/proj-artifact-guard-skip"
make_project "$P_AGS"
sed -i 's|^command = .*|command = "echo 2 passed, 0 failed"|' "$P_AGS/boss.toml"
seed_change "$P_AGS" "guard-skip"
git -C "$P_AGS" add openspec
git -C "$P_AGS" commit -qm "seed guard-skip"
printf -- '- [ ] guard-skip — pending\n' >"$P_AGS/openspec/queue.md"
out="$(run_boss run --project "$P_AGS" --once --json)"
check_eq "artifact guard skip: complete prewritten finishes" "finished" "$(printf '%s' "$out" | jq -r '.outcome')"
check_contains "artifact guard skip: exploration skipped" "exploration skipped for guard-skip: change artifacts already present" \
  "$(cat "$P_AGS/.boss/journal.md")"
check_eq "artifact guard skip: no plan worker prompt" "0" \
  "$(grep -c '^agent prompt .*plan-guard-skip' "$HERDR_STUB_LOG" || true)"

# --------------------------------------------------------------- result ---
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
