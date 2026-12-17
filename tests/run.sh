#!/usr/bin/env bash
# Regression tests for the boss runtime and the vision skill.
#
# Everything runs in a temporary HOME with stub `herdr`, `openspec` and
# `opencode` commands, so no real workspace, apply, global config or other
# project is touched. The installer tests use a separate temporary HOME.

set -u
# Keep the project suite deterministic when the caller (boss test) was started
# with a lock override; individual lock tests set BOSS_SUITE_LOCK per command.
unset BOSS_SUITE_LOCK

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
# Physical TMP: the runtime keys state files on the canonical project path, and
# macOS TMPDIR lies under /var, which is a symlink to /private/var.
TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

BIN="$TMP/bin"
STATE="$TMP/state"
CONFIG="$TMP/boss.toml"
SOCKET="$TMP/herdr.sock"
mkdir -p "$BIN" "$STATE"
PASS=0
FAIL=0

cleanup_server() {
  if [ -n "${SOCKET_PID:-}" ]; then
    kill "$SOCKET_PID" >/dev/null 2>&1 || true
  fi
}
trap 'cleanup_server; rm -rf "$TMP"' EXIT

ok() {
  PASS=$((PASS + 1))
}

bad() {
  FAIL=$((FAIL + 1))
  printf 'FAIL: %s\n' "$1" >&2
}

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

# process_running <pid> -- 0 when the pid is alive and not a zombie.
process_running() {
  local pid="$1" st
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  st="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' | cut -c1)"
  [ "$st" != "Z" ]
}

# check_order <name> <first> <second> <haystack> -- first must appear before
# second in the text (byte offset), also when the prompt is one line.
check_order() {
  local name="$1" first="$2" second="$3" haystack="$4" fo so
  fo="$(printf '%s' "$haystack" | grep -Fbo -- "$first" | head -n 1 | cut -d: -f1)"
  so="$(printf '%s' "$haystack" | grep -Fbo -- "$second" | head -n 1 | cut -d: -f1)"
  if [ -n "$fo" ] && [ -n "$so" ] && [ "$fo" -lt "$so" ]; then
    ok
  else
    bad "$name: '$first' (offset ${fo:-none}) does not precede '$second' (offset ${so:-none})"
  fi
}

# file_mode <path> -- permission bits as an octal string, on Linux and BSD/macOS.
file_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null || printf 'unknown'
}

# --------------------------------------------------------------- stubs ---

cat >"$BIN/openspec" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  validate)
    if [ "${OPENSPEC_STUB_VALIDATE_FAIL:-0}" = "1" ]; then
      printf '%s\n' "validation error: missing scenario"
      exit 1
    fi
    exit 0
    ;;
  status)
    printf '%s\n' '{"artifacts":[{"id":"proposal","status":"done"},{"id":"specs","status":"done"},{"id":"tasks","status":"done"}],"applyRequires":["tasks"]}'
    ;;
  *) exit 0 ;;
esac
EOF

cat >"$BIN/opencode" <<'EOF'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
  "acp "*)
    exec python3 "$(dirname "$0")/fake_acp_agent.py" "$@"
    ;;
  "--version ")
    printf '%s\n' "${OPENCODE_STUB_VERSION:-opencode v2.1.1}"
    ;;
  "run "*)
    if [ -n "${OPENCODE_RUN_LOG:-}" ]; then
      printf '%s\n' "$*" >>"$OPENCODE_RUN_LOG"
    fi
    case "$*" in
      *"#nope"*) printf '%s\n' '{"error":"unknown model variant"}' >&2; exit 1 ;;
    esac
    printf '{"type":"step_start","sessionID":"%s"}\n' "${OPENCODE_STUB_SESSION_ID:-ses_stub_job}"
    if [ -n "${OPENCODE_STUB_VERDICT_REL:-}" ] \
       && printf '%s' "$*" | grep -q -- '--model '; then
      mkdir -p "$(dirname "$OPENCODE_STUB_VERDICT_REL")" 2>/dev/null || true
      verdict_text="${OPENCODE_STUB_VERDICT:-}"
      [ -n "$verdict_text" ] || verdict_text='{"verdict":"clean","findings":[]}'
      printf '%s\n' "$verdict_text" >"$OPENCODE_STUB_VERDICT_REL"
    fi
    if [ -n "${OPENCODE_STUB_JOB_SLEEP:-}" ]; then sleep "$OPENCODE_STUB_JOB_SLEEP"; fi
    printf '{"type":"step_finish","sessionID":"%s","part":{"reason":"stop","cost":0.01,"tokens":{"input":1,"output":1}}}\n' \
      "${OPENCODE_STUB_SESSION_ID:-ses_stub_job}"
    exit 0
    ;;
  "debug config")
    if [ -n "${OPENCODE_STUB_CWD_LOG:-}" ]; then
      printf 'debug:%s\n' "$PWD" >>"$OPENCODE_STUB_CWD_LOG"
    fi
    [ "${OPENCODE_STUB_DEBUG_FAIL:-0}" = "1" ] && exit 1
    if [ -n "${OPENCODE_STUB_DEBUG_CONFIG:-}" ]; then
      printf '%s\n' "$OPENCODE_STUB_DEBUG_CONFIG"
    else
      printf '%s\n' '[{"type":"document","path":"/stub/opencode.jsonc","info":{"permissions":[{"action":"*","resource":"*","effect":"allow"}]}}]'
    fi
    ;;
  "api get")
    [ "${OPENCODE_STUB_API_FAIL:-0}" = "1" ] && exit 1
    case "${3:-}" in
      /api/session/*)
        if [ -n "${OPENCODE_STUB_SESSION_JSON:-}" ]; then
          printf '%s\n' "$OPENCODE_STUB_SESSION_JSON"
          exit 0
        fi
        exit 1
        ;;
    esac
    if [ -n "${OPENCODE_STUB_API_CONFIG:-}" ]; then
      printf '%s\n' "$OPENCODE_STUB_API_CONFIG"
    else
      exit 1
    fi
    ;;
  "api post")
    if [ -n "${OPENCODE_STUB_SESSION_LOG:-}" ]; then
      printf 'abort %s\n' "${3:-}" >>"$OPENCODE_STUB_SESSION_LOG"
    fi
    if [ "${OPENCODE_STUB_SESSION_ABORT_FAIL:-0}" = "1" ]; then
      exit 1
    fi
    case " ${OPENCODE_STUB_SESSION_ABORT_FAIL_IDS:-} " in
      *" ${3##*/} "*) exit 1 ;;
    esac
    case " ${OPENCODE_STUB_SESSION_ABORT_NOT_FOUND_IDS:-} " in
      *" ${3##*/} "*)
        printf '{"error":{"code":"SessionNotFoundError","message":"session not found","status":404}}\n' >&2
        exit 1
        ;;
    esac
    if [ -n "${OPENCODE_STUB_SESSION_STORE:-}" ] && [ -f "$OPENCODE_STUB_SESSION_STORE" ] \
       && ! jq -e --arg id "${3##*/}" 'any(.[]?; (.id // "") == $id)' "$OPENCODE_STUB_SESSION_STORE" >/dev/null 2>&1; then
      printf '{"error":{"code":"SessionNotFoundError","message":"session not found","status":404}}\n' >&2
      exit 1
    fi
    exit 0
    ;;
  "session export")
    if [ -n "${OPENCODE_STUB_SESSION_EXPORT_COST:-}" ]; then
      printf '{"info":{"cost":%s,"tokens":{"input":%s,"output":%s,"reasoning":0}}}\n' \
        "$OPENCODE_STUB_SESSION_EXPORT_COST" \
        "${OPENCODE_STUB_SESSION_EXPORT_INPUT:-10}" \
        "${OPENCODE_STUB_SESSION_EXPORT_OUTPUT:-5}"
    else
      printf '{"info":{"cost":0,"tokens":{"input":0,"output":0,"reasoning":0}}}\n'
    fi
    ;;
  "session list")
    if [ -n "${OPENCODE_STUB_SESSION_LOG:-}" ]; then
      printf 'list\n' >>"$OPENCODE_STUB_SESSION_LOG"
    fi
    if [ "${OPENCODE_STUB_SESSION_LIST_FAIL:-0}" = "1" ]; then
      exit 1
    fi
    if [ -n "${OPENCODE_STUB_SESSION_STORE:-}" ] && [ -f "$OPENCODE_STUB_SESSION_STORE" ]; then
      cat "$OPENCODE_STUB_SESSION_STORE"
    elif [ -n "${OPENCODE_STUB_SESSIONS_JSON:-}" ]; then
      printf '%s\n' "$OPENCODE_STUB_SESSIONS_JSON"
    else
      printf '[]\n'
    fi
    ;;
  "session delete")
    if [ -n "${OPENCODE_STUB_SESSION_LOG:-}" ]; then
      printf 'delete %s\n' "${3:-}" >>"$OPENCODE_STUB_SESSION_LOG"
    fi
    if [ "${OPENCODE_STUB_SESSION_DELETE_FAIL:-0}" = "1" ]; then
      exit 1
    fi
    case " ${OPENCODE_STUB_SESSION_DELETE_FAIL_IDS:-} " in
      *" ${3:-} "*) exit 1 ;;
    esac
    if [ -n "${OPENCODE_STUB_SESSION_STORE:-}" ] && [ -f "$OPENCODE_STUB_SESSION_STORE" ]; then
      if ! jq -e --arg id "${3:-}" 'any(.[]?; (.id // "") == $id)' "$OPENCODE_STUB_SESSION_STORE" >/dev/null 2>&1; then
        printf '{"error":{"code":"SessionNotFoundError","message":"session not found","status":404}}\n' >&2
        exit 1
      fi
      tmp="$OPENCODE_STUB_SESSION_STORE.tmp.$$"
      if jq -c --arg id "${3:-}" 'map(select((.id // "") != $id))' "$OPENCODE_STUB_SESSION_STORE" >"$tmp" 2>/dev/null; then
        mv "$tmp" "$OPENCODE_STUB_SESSION_STORE"
      else
        rm -f "$tmp"
      fi
    fi
    case " ${OPENCODE_STUB_SESSION_DELETE_NOT_FOUND_IDS:-} " in
      *" ${3:-} "*)
        printf '{"error":{"code":"SessionNotFoundError","message":"session not found","status":404}}\n' >&2
        exit 1
        ;;
    esac
    exit 0
    ;;
  *) exit 0 ;;
esac
EOF

cat >"$BIN/herdr" <<'EOF'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
  "integration install")
    if [ -n "${HERDR_INTEGRATION_INSTALL_LOG:-}" ]; then
      printf '%s\n' "${3:-}" >>"$HERDR_INTEGRATION_INSTALL_LOG"
    fi
    printf '%s\n' '{"result":{}}'
    ;;
  "integration status")
    if [ -n "${HERDR_INTEGRATION_STATUS:-}" ]; then
      printf '%s\n' "$HERDR_INTEGRATION_STATUS"
    else
      printf 'claude: current (v11)\nopencode: current (v13)\ncodex: current (v1)\n'
    fi
    ;;
  "agent list")
    printf '{"result":{"agents":%s}}\n' "${HERDR_AGENTS_JSON:-[]}"
    ;;
  "pane list")
    if [ -n "${HERDR_PANE_LIST_FAIL_AT:-}" ]; then
      count_file="${HERDR_PANE_LIST_COUNT_FILE:-$HOME/herdr-pane-list-count}"
      pc=0
      [ -f "$count_file" ] && pc="$(cat "$count_file" 2>/dev/null || printf 0)"
      case "$pc" in ''|*[!0-9]*) pc=0 ;; esac
      pc=$((pc + 1))
      printf '%s\n' "$pc" >"$count_file"
      if [ "$pc" -eq "$HERDR_PANE_LIST_FAIL_AT" ]; then
        printf '%s\n' '{"error":{"code":"pane_list_failed","message":"stub transient pane list failure"}}'
        exit 1
      fi
    fi
    if [ "${HERDR_PANE_LIST_FAIL:-0}" = "1" ]; then
      printf '%s\n' '{"error":{"code":"pane_list_failed","message":"stub pane list failure"}}'
      exit 1
    fi
    if [ -n "${HERDR_PANES_JSON:-}" ]; then
      panes_json="$HERDR_PANES_JSON"
      [ -f "$panes_json" ] && panes_json="$(cat "$panes_json")"
      printf '{"result":{"panes":%s}}\n' "$panes_json"
    else
      printf '{"result":{"panes":[{"pane_id":"p-boss","tab_id":"tab-boss","workspace_id":"ws-1","cwd":"%s","foreground_cwd":"%s"}]}}\n' "$PWD" "$PWD"
    fi
    ;;
  "pane process-info")
    pane=""
    i=1
    while [ "$i" -le "$#" ]; do
      eval "arg=\${$i}"
      if [ "$arg" = "--pane" ]; then
        i=$((i + 1))
        eval "pane=\${$i}"
      fi
      i=$((i + 1))
    done
    if [ -n "${HERDR_PROCESS_LEGACY_JSON:-}" ]; then
      # Old flat shape: result.<pane process fields>.
      printf '%s' "$HERDR_PROCESS_LEGACY_JSON" | jq -c --arg p "$pane" '{result: (.[$p] // {pane_id: $p})}'
    elif [ -n "${HERDR_PROCESS_JSON:-}" ]; then
      # Real Herdr shape: result.process_info.<pane process fields>.
      printf '%s' "$HERDR_PROCESS_JSON" | jq -c --arg p "$pane" '{result: {process_info: (.[$p] // {pane_id: $p})}}'
    else
      printf '{"result":{"process_info":{"pane_id":"%s"}}}\n' "$pane"
    fi
    ;;
  "workspace create")
    if [ -n "${HERDR_WORKSPACE_CREATE_LOG:-}" ]; then
      printf '%s\n' "$*" >>"$HERDR_WORKSPACE_CREATE_LOG"
    fi
    printf '%s\n' '{"result":{"workspace":{"workspace_id":"ws-1"}}}'
    ;;
  "tab create")
    if [ -n "${HERDR_TAB_CREATE_LOG:-}" ]; then
      printf '%s\n' "$*" >>"$HERDR_TAB_CREATE_LOG"
    fi
    label=""; ws="ws-1"; cwd=""
    i=1
    while [ "$i" -le "$#" ]; do
      eval "arg=\${$i}"
      case "$arg" in
        --label) i=$((i + 1)); eval "label=\${$i}" ;;
        --workspace) i=$((i + 1)); eval "ws=\${$i}" ;;
        --cwd) i=$((i + 1)); eval "cwd=\${$i}" ;;
      esac
      i=$((i + 1))
    done
    [ -n "$label" ] || label="change"
    printf '{"result":{"root_pane":{"pane_id":"pane-%s","tab_id":"tab-%s","workspace_id":"%s","cwd":"%s"},"tab":{"tab_id":"tab-%s","workspace_id":"%s"}}}\n' \
      "$label" "$label" "$ws" "$cwd" "$label" "$ws"
    ;;
  "agent start")
    if [ -n "${HERDR_AGENT_START_LOG:-}" ]; then
      printf '%s\n' "$*" >>"$HERDR_AGENT_START_LOG"
    fi
    [ -n "${HERDR_EVENT_LOG:-}" ] && printf 'start\n' >>"$HERDR_EVENT_LOG"
    if [ -n "${HERDR_AGENT_START_BUSY_COUNT:-}" ]; then
      busy_file="${HERDR_AGENT_START_BUSY_FILE:-$HOME/herdr-start-busy}"
      bn=0
      [ -f "$busy_file" ] && bn="$(wc -l <"$busy_file" | tr -d ' ')"
      bn=$((bn + 1))
      printf '%s\n' "$bn" >>"$busy_file"
      if [ "$bn" -le "$HERDR_AGENT_START_BUSY_COUNT" ]; then
        printf '%s\n' '{"error":{"code":"agent_pane_busy","message":"stub pane busy"}}'
        exit 1
      fi
    fi
    if [ "${HERDR_AGENT_START_FAIL:-0}" = "1" ]; then
      printf '%s\n' '{"error":{"code":"agent_not_ready","message":"stub start blocked"}}'
      exit 1
    fi
    printf '%s\n' '{"result":{}}'
    ;;
  "agent prompt")
    if [ -n "${HERDR_PROMPT_LOG:-}" ]; then
      printf '%s\n' "$*" >>"$HERDR_PROMPT_LOG"
    fi
    [ -n "${HERDR_EVENT_LOG:-}" ] && printf 'prompt\n' >>"$HERDR_EVENT_LOG"
    if [ -n "${HERDR_PROMPT_SLEEP:-}" ]; then
      sleep "$HERDR_PROMPT_SLEEP"
    fi
    if [ -n "${HERDR_PANE_APPEND_FILE:-}" ]; then
      printf '%s\n' "$*" >>"$HERDR_PANE_APPEND_FILE"
    fi
    if [ -n "${HERDR_PANE_APPEND_OTHER:-}" ] && [ -n "${HERDR_PANE_READ_FILE:-}" ]; then
      printf '%s\n' "$HERDR_PANE_APPEND_OTHER" >>"$HERDR_PANE_READ_FILE"
    fi
    if [ -n "${HERDR_AGENT_SEQ_FILE:-}" ] && [ "${HERDR_AGENT_SEQ_BUMP:-0}" = "1" ]; then
      seq_now=0
      [ -f "$HERDR_AGENT_SEQ_FILE" ] && seq_now="$(cat "$HERDR_AGENT_SEQ_FILE" 2>/dev/null || printf 0)"
      case "$seq_now" in ''|*[!0-9]*) seq_now=0 ;; esac
      printf '%s\n' "$((seq_now + 1))" >"$HERDR_AGENT_SEQ_FILE"
    fi
    if [ -n "${HERDR_PROMPT_TIMEOUT_COUNT:-}" ]; then
      timeout_file="${HERDR_PROMPT_TIMEOUT_FILE:-$HOME/herdr-prompt-timeouts}"
      tn=0
      [ -f "$timeout_file" ] && tn="$(wc -l <"$timeout_file" | tr -d ' ')"
      tn=$((tn + 1))
      printf '%s\n' "$tn" >>"$timeout_file"
      if [ "$tn" -le "$HERDR_PROMPT_TIMEOUT_COUNT" ]; then
        printf '%s\n' '{"error":{"code":"timeout","message":"stub timeout"}}'
        exit 1
      fi
    fi
    if [ -n "${HERDR_PROMPT_BLOCKED_COUNT:-}" ]; then
      blocked_file="${HERDR_PROMPT_BLOCKED_FILE:-$HOME/herdr-prompt-blocked}"
      bn=0
      [ -f "$blocked_file" ] && bn="$(wc -l <"$blocked_file" | tr -d ' ')"
      bn=$((bn + 1))
      printf '%s\n' "$bn" >>"$blocked_file"
      if [ "$bn" -le "$HERDR_PROMPT_BLOCKED_COUNT" ]; then
        printf '%s\n' '{"error":{"code":"agent_blocked","message":"stub blocked before input"}}'
        exit 1
      fi
    fi
    if [ -n "${HERDR_PROMPT_STALL_COUNT:-}" ]; then
      stall_file="${HERDR_PROMPT_STALL_FILE:-$HOME/herdr-prompt-stalls}"
      n=0
      [ -f "$stall_file" ] && n="$(wc -l <"$stall_file" | tr -d ' ')"
      n=$((n + 1))
      printf '%s\n' "$n" >>"$stall_file"
      if [ "$n" -le "$HERDR_PROMPT_STALL_COUNT" ]; then
        printf '%s\n' '{"error":{"code":"agent_prompt_stalled","message":"stub stall"}}'
        exit 1
      fi
    fi
    printf '%s\n' '{"result":{}}'
    ;;
  "pane read")
    [ -n "${HERDR_EVENT_LOG:-}" ] && printf 'read\n' >>"$HERDR_EVENT_LOG"
    if [ -n "${HERDR_PANE_READ_FILE:-}" ] && [ -f "$HERDR_PANE_READ_FILE" ]; then
      cat "$HERDR_PANE_READ_FILE"
    elif [ -n "${HERDR_PANE_READ_TEXT:-}" ]; then
      read_text="$HERDR_PANE_READ_TEXT"
      [ -f "$read_text" ] && read_text="$(cat "$read_text")"
      printf '%s\n' "$read_text"
    else
      printf '%s\n' '{"result":{}}'
    fi
    ;;
  "agent send-keys")
    if [ -n "${HERDR_SEND_KEYS_LOG:-}" ]; then
      printf '%s\n' "$*" >>"$HERDR_SEND_KEYS_LOG"
    fi
    [ -n "${HERDR_EVENT_LOG:-}" ] && printf 'keys\n' >>"$HERDR_EVENT_LOG"
    if [ "${HERDR_SEND_KEYS_CLEAR_PANE:-0}" = "1" ] && [ -n "${HERDR_PANE_READ_FILE:-}" ]; then
      : >"$HERDR_PANE_READ_FILE"
    fi
    if [ -n "${HERDR_SEND_KEYS_STATUS_FILE:-}" ] && [ -n "${HERDR_SEND_KEYS_STATUS:-}" ]; then
      printf '%s\n' "$HERDR_SEND_KEYS_STATUS" >"$HERDR_SEND_KEYS_STATUS_FILE"
    fi
    printf '%s\n' '{"result":{}}'
    ;;
  "pane run")
    if [ -n "${HERDR_PANE_RUN_LOG:-}" ]; then
      printf '%s\n' "$*" >>"$HERDR_PANE_RUN_LOG"
    fi
    printf '%s\n' '{"result":{}}'
    ;;
  "agent get")
    [ -n "${HERDR_AGENT_GET_SLEEP:-}" ] && sleep "$HERDR_AGENT_GET_SLEEP"
    id="${3:-}"
    case " ${HERDR_LIVE_PANES:-} " in
      *" $id "*)
        seq="${HERDR_AGENT_STATE_SEQ:-1}"
        if [ -n "${HERDR_AGENT_SEQ_FILE:-}" ] && [ -f "$HERDR_AGENT_SEQ_FILE" ]; then
          seq="$(cat "$HERDR_AGENT_SEQ_FILE" 2>/dev/null || printf '%s' "$seq")"
        fi
        agent_status="${HERDR_AGENT_STATUS:-idle}"
        if [ -n "${HERDR_AGENT_STATUS_FILE:-}" ] && [ -f "$HERDR_AGENT_STATUS_FILE" ]; then
          agent_status="$(cat "$HERDR_AGENT_STATUS_FILE" 2>/dev/null || true)"
          [ -n "$agent_status" ] || agent_status="${HERDR_AGENT_STATUS:-idle}"
        fi
        session_json=""
        [ -n "${HERDR_AGENT_SESSION_ID:-}" ] && session_json=",\"agent_session\":{\"value\":\"$HERDR_AGENT_SESSION_ID\"}"
        printf '{"result":{"agent":{"pane_id":"%s","agent_status":"%s","state_change_seq":%s%s}}}\n' "$id" "$agent_status" "${seq:-1}" "$session_json"
        ;;
      *) exit 1 ;;
    esac
    ;;
  "agent wait")
    if [ "${HERDR_AGENT_WAIT_FAIL:-0}" = "1" ]; then
      printf '%s\n' '{"error":{"code":"agent_not_found","message":"name lost"}}'
      exit 1
    fi
    if [ -n "${HERDR_AGENT_STATUS_FILE:-}" ]; then
      untils=""
      timeout_ms=""
      i=3
      while [ "$i" -le "$#" ]; do
        eval "arg=\${$i}"
        case "$arg" in
          --until)
            i=$((i + 1))
            if [ "$i" -le "$#" ]; then eval "val=\${$i}"; untils="$untils $val"; fi
            ;;
          --timeout)
            i=$((i + 1))
            if [ "$i" -le "$#" ]; then eval "val=\${$i}"; timeout_ms="$val"; fi
            ;;
        esac
        i=$((i + 1))
      done
      if [ -z "$untils" ]; then
        printf '%s\n' '{"result":{}}'
        exit 0
      fi
      case "$timeout_ms" in ''|*[!0-9]*) timeout_ms=0 ;; esac
      if [ "$timeout_ms" -le 0 ]; then
        printf '%s\n' '{"error":{"code":"timeout","message":"stub wait timeout"}}'
        exit 1
      fi
      ticks=$(( (timeout_ms + 49) / 50 ))
      while :; do
        st="$(cat "$HERDR_AGENT_STATUS_FILE" 2>/dev/null || printf idle)"
        for want in $untils; do
          if [ "$st" = "$want" ]; then
            printf '%s\n' '{"result":{}}'
            exit 0
          fi
        done
        if [ "$ticks" -le 0 ]; then
          printf '%s\n' '{"error":{"code":"timeout","message":"stub wait timeout"}}'
          exit 1
        fi
        ticks=$((ticks - 1))
        sleep 0.05
      done
    fi
    printf '%s\n' '{"result":{}}'
    ;;
  "agent rename")
    if [ -n "${HERDR_RENAME_LOG:-}" ]; then
      printf '%s %s\n' "${3:-}" "${4:-}" >>"$HERDR_RENAME_LOG"
    fi
    printf '%s\n' '{"result":{}}'
    ;;
  "workspace list")
    ws_json="${HERDR_WORKSPACES_JSON:-[]}"
    [ -f "$ws_json" ] && ws_json="$(cat "$ws_json")"
    printf '{"result":{"workspaces":%s}}\n' "$ws_json"
    ;;
  "tab list")
    if [ "${HERDR_TAB_LIST_FAIL:-0}" = "1" ]; then
      printf '%s\n' '{"error":{"code":"tab_list_failed","message":"stub tab list failure"}}'
      exit 1
    fi
    ws=""
    i=3
    while [ "$i" -le "$#" ]; do
      eval "arg=\${$i}"
      case "$arg" in
        --workspace) i=$((i + 1)); eval "ws=\${$i}" ;;
      esac
      i=$((i + 1))
    done
    tabs="${HERDR_TABS_JSON:-[]}"
    [ -f "$tabs" ] && tabs="$(cat "$tabs")"
    if [ -n "$ws" ]; then
      tabs="$(printf '%s' "$tabs" | jq -c --arg w "$ws" 'map(select(.workspace_id == $w))')"
    fi
    printf '{"result":{"tabs":%s}}\n' "$tabs"
    ;;
  "tab get")
    id="${3:-}"
    if [ "${HERDR_TAB_GET_FAIL:-0}" = "1" ]; then
      printf '%s\n' '{"error":{"code":"tab_get_failed","message":"stub tab get failure"}}'
      exit 1
    fi
    case " ${HERDR_DEAD_TABS:-} " in
      *" $id "*) exit 1 ;;
    esac
    printf '{"result":{"tab":{"tab_id":"%s","label":"","workspace_id":"ws-1"}}}\n' "$id"
    ;;
  "tab close")
    id="${3:-}"
    if [ -n "${HERDR_TAB_CLOSE_LOG:-}" ]; then
      printf '%s\n' "$id" >>"$HERDR_TAB_CLOSE_LOG"
    fi
    [ -n "${HERDR_EVENT_LOG:-}" ] && printf 'close\n' >>"$HERDR_EVENT_LOG"
    case " ${HERDR_DEAD_TABS:-} " in
      *" $id "*) exit 1 ;;
    esac
    case " ${HERDR_CLOSE_FAIL_TABS:-} " in
      *" $id "*) exit 1 ;;
    esac
    printf '%s\n' '{"result":{}}'
    ;;
  "worktree create"|"worktree open"|"worktree list"|"worktree remove")
    action="${2:-}"
    cwd=""; branch=""; base=""; path=""; label=""; workspace=""
    seen_cwd=0; seen_path=0
    i=3
    while [ "$i" -le "$#" ]; do
      eval "arg=\${$i}"
      case "$arg" in
        --cwd) seen_cwd=1; i=$((i + 1)); eval "cwd=\${$i}" ;;
        --branch) i=$((i + 1)); eval "branch=\${$i}" ;;
        --base) i=$((i + 1)); eval "base=\${$i}" ;;
        --path) seen_path=1; i=$((i + 1)); eval "path=\${$i}" ;;
        --label) i=$((i + 1)); eval "label=\${$i}" ;;
        --workspace) i=$((i + 1)); eval "workspace=\${$i}" ;;
      esac
      i=$((i + 1))
    done
    [ -n "$cwd" ] || cwd="$PWD"
    map_file="${HERDR_WORKTREE_MAP:-}"
    if [ "$action" = "create" ]; then
      if [ "${HERDR_WORKTREE_CREATE_FAIL:-0}" = "after" ]; then
        git -C "$cwd" worktree add -q -b "$branch" "$path" "${base:-HEAD}" >/dev/null 2>&1 || true
        printf '%s\n' '{"error":{"code":"worktree_create_failed","message":"stub failure after create"}}'
        exit 1
      fi
      if [ "${HERDR_WORKTREE_CREATE_FAIL:-0}" = "1" ]; then
        printf '%s\n' '{"error":{"code":"worktree_create_failed","message":"stub create failure"}}'
        exit 1
      fi
      git -C "$cwd" worktree add -q -b "$branch" "$path" "${base:-HEAD}" >/dev/null 2>&1 || {
        printf '%s\n' '{"error":{"code":"worktree_create_failed","message":"git worktree add failed"}}'
        exit 1
      }
      [ -n "$label" ] || label="$(basename "$path")"
      ws="ws-wt-$label"
      if [ -n "$map_file" ]; then
        mkdir -p "$(dirname "$map_file")"
        jq -nc --arg w "$ws" --arg p "$path" --arg b "$cwd" '{workspace:$w,path:$p,base:$b}' >>"$map_file"
      fi
      if [ "${HERDR_WORKTREE_CREATE_MINIMAL:-0}" = "1" ]; then
        printf '%s\n' '{"result":{}}'
      else
        printf '{"result":{"worktree":{"path":"%s","branch":"%s","open_workspace_id":"%s"},"workspace":{"workspace_id":"%s"}}}\n' \
          "$path" "$branch" "$ws" "$ws"
      fi
      exit 0
    fi
    if [ "$action" = "remove" ]; then
      if [ -n "${HERDR_WORKTREE_REMOVE_LOG:-}" ]; then
        printf '%s\n' "$*" >>"$HERDR_WORKTREE_REMOVE_LOG"
      fi
      if [ "${HERDR_WORKTREE_REMOVE_FAIL:-0}" = "1" ]; then
        printf '%s\n' '{"error":{"code":"worktree_remove_failed","message":"stub remove failure"}}'
        exit 1
      fi
      if [ "$seen_cwd" -eq 1 ] || [ "$seen_path" -eq 1 ]; then
        if [ "$seen_cwd" -eq 1 ]; then printf '%s\n' 'unknown option: --cwd'
        else printf '%s\n' 'unknown option: --path'; fi
        exit 0
      fi
      if [ -n "$workspace" ] && [ -n "$map_file" ] && [ -f "$map_file" ]; then
        entry="$(jq -sr --arg w "$workspace" \
          'map(select(.workspace == $w)) | .[-1] // empty | [.base, .path] | @tsv' \
          "$map_file" 2>/dev/null || true)"
        if [ -n "$entry" ]; then
          rbase="${entry%%$'\t'*}"
          rpath="${entry#*$'\t'}"
          git -C "$rbase" worktree remove --force "$rpath" >/dev/null 2>&1 || true
        fi
      fi
      printf '%s\n' '{"result":{}}'
      exit 0
    fi
    if [ "$action" = "open" ]; then
      [ -n "$label" ] || label="$(basename "$path")"
      printf '{"result":{"worktree":{"path":"%s","branch":"%s","open_workspace_id":"ws-wt-%s"}}}\n' \
        "$path" "$branch" "$label"
      exit 0
    fi
    # list: linked worktrees only; the real row carries open_workspace_id.
    rows="[]"; cur=""; br=""
    while IFS= read -r line; do
      case "$line" in
        "worktree "*) cur="${line#worktree }" ;;
        "branch "*) br="${line#branch }"; br="${br#refs/heads/}"
          rows="$(printf '%s' "$rows" | jq -c --arg p "$cur" --arg b "$br" \
            --arg w "ws-wt-$(basename "$cur")" '. + [{path:$p,branch:$b,open_workspace_id:$w}]')" ;;
      esac
    done < <(git -C "$cwd" worktree list --porcelain 2>/dev/null | tail -n +5)
    printf '{"result":{"worktrees":%s}}\n' "$rows"
    exit 0
    ;;
  *)
    printf '%s\n' '{"result":{}}'
    ;;
esac
EOF

cat >"$BIN/fake_acp_agent.py" <<'PYEOF'
#!/usr/bin/env python3
"""Fake ACP agent for the boss regression suite."""
import json
import os
import subprocess
import sys

DETACHED_SPAWNED = False


def spawn_detached(path):
    global DETACHED_SPAWNED
    if not path:
        return
    try:
        import signal
        signal.signal(signal.SIGCHLD, signal.SIG_IGN)
        child = subprocess.Popen(
            [sys.executable, "-c", "import time; time.sleep(90)"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
            env=os.environ.copy(),
            close_fds=True,
        )
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(str(child.pid) + "\n")
        DETACHED_SPAWNED = True
    except Exception:
        pass

MODE = os.environ.get("FAKE_ACP_MODE", "allow")
MODE_FILE = os.environ.get("FAKE_ACP_MODE_FILE")
if MODE_FILE:
    try:
        with open(MODE_FILE, encoding="utf-8") as handle:
            MODE = handle.read().strip() or MODE
    except OSError:
        pass
SESSION = "sess-fake"
MODELS = [m.strip() for m in os.environ.get("FAKE_ACP_MODELS", "model-a,model-b").split(",") if m.strip()]
MODES = ["auto", "approve", "smart_approve", "chat"]
EFFORTS = [e.strip() for e in os.environ.get("FAKE_ACP_EFFORTS", "low,medium,high,xhigh").split(",") if e.strip()]


def out(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def note(kind, update):
    out({"jsonrpc": "2.0", "method": "session/update",
         "params": {"sessionId": SESSION, "update": dict(update, sessionUpdate=kind)}})


def result(req_id, value):
    out({"jsonrpc": "2.0", "id": req_id, "result": value})


def error(req_id, message):
    out({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32000, "message": message}})


def config_options(model="model-a", effort="medium"):
    return [
        {"id": "model", "name": "Model", "type": "select", "currentValue": model,
         "options": [{"value": m, "name": m} for m in MODELS]},
        {"id": "effort", "name": "Effort", "type": "select", "category": "thought_level",
         "currentValue": effort,
         "options": [{"value": e, "name": e} for e in EFFORTS]},
        {"id": "provider", "name": "Provider", "type": "select", "currentValue": "fake",
         "options": [{"value": "fake", "name": "fake"}]},
    ]


def modes():
    return {"availableModes": [{"id": m, "name": m} for m in MODES], "currentModeId": "auto"}


def emit_updates():
    note("agent_message_chunk", {"messageId": "m1",
                                 "content": {"type": "text", "text": "Hello from fake"}})
    note("tool_call", {"toolCallId": "tc1", "title": "shell", "kind": "other",
                       "status": "pending", "rawInput": {"command": "ls"}})
    usage = {"inputTokens": 3, "outputTokens": 5}
    cost = os.environ.get("FAKE_ACP_USAGE_COST")
    if cost:
        usage["cost"] = float(cost)
    note("usage_update", {"usage": usage})


def ask_permission(command, title, tool_id="tc1", req_id=9000, options=None):
    if options is None:
        options = [
            {"optionId": "allow_once", "name": "Allow once", "kind": "allow_once"},
            {"optionId": "allow_always", "name": "Always allow", "kind": "allow_always"},
            {"optionId": "reject_once", "name": "Reject once", "kind": "reject_once"},
        ]
    out({"jsonrpc": "2.0", "id": req_id, "method": "session/request_permission",
         "params": {"sessionId": SESSION,
                    "toolCall": {"toolCallId": tool_id, "title": title, "kind": "other",
                                 "rawInput": {"command": command}},
                    "options": options}})


def log_option(req_id, msg):
    path = os.environ.get("FAKE_ACP_OPTION_LOG")
    if not path:
        return
    try:
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(json.dumps({"id": req_id, "response": msg}) + "\n")
    except OSError:
        pass


def main():
    prompt = None
    prompt_kind = None
    pending = set()
    state = {"model": "model-a", "effort": "medium"}
    for line in sys.stdin:
        if not line.strip():
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError:
            continue
        method = msg.get("method")
        req_id = msg.get("id")
        params = msg.get("params") or {}

        if req_id is not None and ("result" in msg or "error" in msg):
            log_option(req_id, msg)
            if req_id not in pending or prompt is None:
                continue
            pending.discard(req_id)
            kind = prompt_kind
            if kind == "deny":
                note("agent_message_chunk", {"messageId": "m2",
                                              "content": {"type": "text", "text": "denied"}})
                result(prompt, {"stopReason": "end_turn", "usage": {"inputTokens": 1}})
                prompt = None
                prompt_kind = None
            elif kind == "cancel_tool":
                note("tool_call_update", {"toolCallId": "tc1", "status": "in_progress"})
            elif not pending:
                note("agent_message_chunk", {"messageId": "m3",
                                              "content": {"type": "text", "text": "answered"}})
                result(prompt, {"stopReason": "end_turn", "usage": {"inputTokens": 2}})
                prompt = None
                prompt_kind = None
            continue

        if method == "initialize":
            if MODE == "no_handshake":
                spawn_detached(os.environ.get("FAKE_ACP_DETACHED_ON_INIT", ""))
                error(req_id, "fake handshake failure")
                continue
            init_log = os.environ.get("FAKE_ACP_INIT_LOG")
            if init_log:
                with open(init_log, "w", encoding="utf-8") as handle:
                    json.dump(params, handle)
            env_log = os.environ.get("FAKE_ACP_ENV_LOG")
            if env_log:
                with open(env_log, "w", encoding="utf-8") as handle:
                    json.dump({"XDG_CONFIG_HOME": os.environ.get("XDG_CONFIG_HOME", ""),
                               "XDG_DATA_HOME": os.environ.get("XDG_DATA_HOME", ""),
                               "BOSS_APPLY_TOKEN": os.environ.get("BOSS_APPLY_TOKEN", "")}, handle)
            spawn_detached(os.environ.get("FAKE_ACP_DETACHED_ON_INIT", ""))
            result(req_id, {"protocolVersion": 1,
                            "agentCapabilities": {
                                "loadSession": MODE not in ("no_load", "no_load_close_stdout")},
                            "agentInfo": {"name": "fake-acp",
                                          "version": os.environ.get("FAKE_ACP_VERSION", "1")}})
        elif method == "session/new":
            if MODE == "bad_session":
                error(req_id, "fake session/new failure")
                continue
            sid = SESSION
            seq_file = os.environ.get("FAKE_ACP_SESSION_SEQ_FILE", "")
            if seq_file:
                count = 0
                try:
                    with open(seq_file) as fh:
                        count = int(fh.read().strip() or "0")
                except Exception:
                    count = 0
                count += 1
                try:
                    with open(seq_file, "w") as fh:
                        fh.write(str(count))
                except Exception:
                    pass
                sid = SESSION + "-" + str(count)
            new = {"sessionId": sid}
            if MODE != "no_modes":
                new["modes"] = modes()
            if MODE != "no_config":
                new["configOptions"] = config_options(state["model"], state["effort"])
            result(req_id, new)
        elif method == "session/set_config_option":
            cid = params.get("configId")
            value = params.get("value")
            if cid == "model":
                if value not in MODELS:
                    error(req_id, "unknown model %s" % value)
                    continue
                state["model"] = value
                state["effort"] = "medium"
                if MODE == "reports_other":
                    state["model"] = "model-b"
                shown = state["model"]
                shown_effort = "high" if MODE == "effort_default" else state["effort"]
                result(req_id, {"configOptions": config_options(shown, shown_effort)})
                continue
            if cid == "effort":
                if value not in EFFORTS:
                    error(req_id, "unknown effort %s" % value)
                    continue
                state["effort"] = value
                shown_effort = "default" if MODE == "effort_default" else value
                result(req_id, {"configOptions": config_options(state["model"], shown_effort)})
                continue
            result(req_id, {})
        elif method == "session/set_mode":
            if params.get("modeId") not in MODES:
                error(req_id, "unknown mode %s" % params.get("modeId"))
                continue
            result(req_id, {})
        elif method == "session/load":
            note("agent_message_chunk", {"messageId": "m1",
                                          "content": {"type": "text", "text": "Hello from fake"}})
            note("tool_call", {"toolCallId": "tc1", "title": "shell", "kind": "other",
                               "status": "completed", "rawInput": {"command": "ls"}})
            note("agent_message_chunk", {"messageId": "m9",
                                          "content": {"type": "text", "text": "after reload"}})
            if MODE == "load_no_config":
                result(req_id, {"modes": modes()})
            else:
                result(req_id, {"modes": modes(),
                                "configOptions": config_options(state["model"], state["effort"])})
        elif method == "session/delete":
            if MODE == "no_delete":
                error(req_id, "delete not supported")
                continue
            result(req_id, {})
        elif method == "session/close":
            result(req_id, {})
            return 0
        elif method == "session/prompt":
            prompt = req_id
            prompt_kind = MODE
            pending.clear()
            if not DETACHED_SPAWNED:
                spawn_detached(os.environ.get("FAKE_ACP_DETACHED_PID_FILE", ""))
            if MODE in ("close_stdout", "no_load_close_stdout"):
                # The child keeps running but can no longer answer: the reader
                # sees EOF while the process is still alive.
                sys.stdout.flush()
                os.close(sys.stdout.fileno())
                import time as _time
                _time.sleep(60)
                return 0
            if MODE == "exit_on_prompt":
                sys.stdout.flush()
                return 0
            if MODE == "stream":
                # One message streamed in chunks, then a whitespace-only chunk
                # (another message id) and a usage update: last_update must
                # describe the message, not the last token.
                for chunk in ("Refactor the", " status JSON", " now."):
                    note("agent_message_chunk", {"messageId": "m1",
                                                 "content": {"type": "text", "text": chunk}})
                note("agent_message_chunk", {"messageId": "m2",
                                             "content": {"type": "text", "text": "  \n "}})
                note("usage_update", {"usage": {"inputTokens": 7, "outputTokens": 9}})
                result(req_id, {"stopReason": "end_turn", "usage": {"inputTokens": 7}})
                prompt = None
                prompt_kind = None
                continue
            if MODE == "credit":
                error(req_id, "credit_balance_exhausted: insufficient credits")
                prompt = None
                prompt_kind = None
                continue
            emit_updates()
            if MODE == "deviation":
                # A later config_option_update that deviates must be treated as
                # a mismatch: the supervisor cancels the turn.
                note("config_option_update", {"configOptions": config_options("model-b", state["effort"])})
            elif MODE == "progress":
                # A tool call that runs longer than a short stall interval but
                # keeps emitting updates: progress, not a stall.
                import threading
                import time as _time

                def progress_ticker():
                    for _ in range(6):
                        _time.sleep(0.4)
                        note("tool_call_update", {"toolCallId": "tc1", "title": "shell",
                                                  "status": "in_progress"})
                    _time.sleep(0.2)
                    note("agent_message_chunk", {"messageId": "m6",
                                                 "content": {"type": "text",
                                                             "text": "done"}})
                    result(req_id, {"stopReason": "end_turn", "usage": {"inputTokens": 4}})

                threading.Thread(target=progress_ticker, daemon=True).start()
            elif MODE == "stall_resume":
                # Silence past the stall interval, then new activity clears it.
                import threading
                import time as _time

                def resume_ticker():
                    _time.sleep(3.0)
                    note("agent_message_chunk", {"messageId": "m5",
                                                 "content": {"type": "text",
                                                             "text": "back again"}})
                    _time.sleep(0.2)
                    result(req_id, {"stopReason": "end_turn", "usage": {"inputTokens": 5}})

                threading.Thread(target=resume_ticker, daemon=True).start()
            elif MODE in ("cancel", "cancel_unconfirmed", "slow"):
                pass
            elif MODE == "ask_two":
                ask_permission("alpha", "first", tool_id="tc-a", req_id=9100)
                pending.add(9100)
                ask_permission("beta", "second", tool_id="tc-b", req_id=9101)
                pending.add(9101)
            elif MODE == "ask_no_once":
                ask_permission("alpha", "first", req_id=9100, options=[
                    {"optionId": "allow_always", "name": "Always allow", "kind": "allow_always"},
                    {"optionId": "reject_once", "name": "Reject once", "kind": "reject_once"},
                ])
                pending.add(9100)
            elif MODE == "ask":
                ask_permission("deploy production", "deploy")
                pending.add(9000)
            elif MODE == "deny":
                ask_permission("git push --force origin main", "shell")
                pending.add(9000)
            elif MODE == "cancel_tool":
                ask_permission("sleep 60", "shell")
                pending.add(9000)
            else:
                ask_permission("ls -la", "shell")
                pending.add(9000)
        elif method == "session/cancel":
            if prompt is not None and MODE in ("cancel", "cancel_tool", "deviation"):
                note("agent_message_chunk", {"messageId": "m4",
                                              "content": {"type": "text", "text": "cancelled"}})
                result(prompt, {"stopReason": "cancelled"})
                prompt = None
                prompt_kind = None
                pending.clear()
        elif method is not None and req_id is not None:
            result(req_id, {})
    return 0


if __name__ == "__main__":
    sys.exit(main())
PYEOF

cat >"$BIN/fake-opencode" <<'EOF'
#!/usr/bin/env bash
exec python3 "$(dirname "$0")/fake_acp_agent.py" "$@"
EOF

cat >"$BIN/setsid" <<'EOF'
#!/usr/bin/env bash
if [ -n "${BOSS_TEST_SETSID_LOG:-}" ]; then
  printf '%s\n' "$*" >>"$BOSS_TEST_SETSID_LOG"
fi
if [ "${BOSS_TEST_SETSID_BACKGROUND:-0}" = "1" ]; then
  while [ $# -gt 0 ]; do
    case "$1" in
      -f) shift ;;
      *) break ;;
    esac
  done
  "$@" >/dev/null 2>&1 &
  exit 0
fi
exit 0
EOF

# deadline <seconds> <command>... -- run a command, stopping it after the
# deadline. This is the runtime's own helper (run_with_deadline), so the suite
# behaves the same on Linux and on macOS, where timeout(1) does not exist and a
# bare 'timeout' call would only produce 'command not found'.
cat >"$BIN/deadline" <<EOF
#!/usr/bin/env bash
. "$ROOT/runtime/bin/boss-lib.sh"
run_with_deadline "\$@"
EOF

cat >"$BIN/git" <<EOF
#!/usr/bin/env bash
if [ -n "\${BOSS_TEST_GIT_FAIL:-}" ] && printf '%s ' "\$*" | grep -Eq "\$BOSS_TEST_GIT_FAIL"; then
  printf 'stub git failure: %s\n' "\$*" >&2
  exit 1
fi
if [ -n "\${BOSS_TEST_GIT_SKIP:-}" ] && printf '%s ' "\$*" | grep -Eq "\$BOSS_TEST_GIT_SKIP"; then
  exit 0
fi
exec "$(command -v git)" "\$@"
EOF

chmod +x "$BIN/openspec" "$BIN/herdr" "$BIN/opencode" "$BIN/setsid" "$BIN/deadline" \
  "$BIN/fake-opencode" "$BIN/fake_acp_agent.py" "$BIN/git"

# A tiny Herdr socket server for the pane.report_metadata call.
python3 - "$SOCKET" <<'PY' &
import json, os, socket, sys
path = sys.argv[1]
try:
    os.unlink(path)
except FileNotFoundError:
    pass
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(path)
s.listen(8)
while True:
    conn, _ = s.accept()
    try:
        f = conn.makefile("rw")
        for line in f:
            if not line.strip():
                continue
            f.write(json.dumps({"id": "boss", "result": {}}) + "\n")
            f.flush()
    finally:
        conn.close()
PY
SOCKET_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [ -S "$SOCKET" ] && break
  sleep 0.1
done

# --------------------------------------------------------------- helpers ---

base_config() {
  local file="$1" project="${2:-}"
  {
    printf 'default = "opencode"\n'
    if [ -n "$project" ]; then
      printf '\n[projects]\nmission-test = "%s"\n' "$project"
    fi
    printf '\n[runners.opencode]\nkind = "opencode"\nargs = []\napply = "/opsx-apply {change}"\n'
    printf '\n[missions]\n'
  } >"$file"
}

run_boss() {
  env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="${BOSS_CONFIG:-$CONFIG}" BOSS_STATE_DIR="$STATE" \
  BOSS_LOG_FILE="$TMP/boss.log" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
    HERDR_ENV=1 HERDR_PANE_ID="${BOSS_TEST_PANE:-p-boss}" HERDR_WORKSPACE_ID="${BOSS_TEST_WORKSPACE:-ws-1}" \
    HERDR_SOCKET_PATH="$SOCKET" HERDR_LIVE_PANES="${HERDR_LIVE_PANES:-}" \
    HERDR_RENAME_LOG="${HERDR_RENAME_LOG:-}" \
    HERDR_INTEGRATION_STATUS="${HERDR_INTEGRATION_STATUS:-}" \
    HERDR_AGENT_START_LOG="${HERDR_AGENT_START_LOG:-}" \
    HERDR_AGENT_START_FAIL="${HERDR_AGENT_START_FAIL:-}" \
    HERDR_AGENT_START_BUSY_COUNT="${HERDR_AGENT_START_BUSY_COUNT:-}" \
    HERDR_AGENT_START_BUSY_FILE="${HERDR_AGENT_START_BUSY_FILE:-}" \
    HERDR_AGENT_WAIT_FAIL="${HERDR_AGENT_WAIT_FAIL:-}" \
    HERDR_EVENT_LOG="${HERDR_EVENT_LOG:-}" \
    HERDR_SEND_KEYS_LOG="${HERDR_SEND_KEYS_LOG:-}" \
    HERDR_TAB_CREATE_LOG="${HERDR_TAB_CREATE_LOG:-}" \
    HERDR_TABS_JSON="${HERDR_TABS_JSON:-}" \
    HERDR_DEAD_TABS="${HERDR_DEAD_TABS:-}" \
    HERDR_TAB_CLOSE_LOG="${HERDR_TAB_CLOSE_LOG:-}" \
    HERDR_WORKSPACES_JSON="${HERDR_WORKSPACES_JSON:-}" \
    HERDR_PROMPT_LOG="${HERDR_PROMPT_LOG:-}" \
    HERDR_PROMPT_STALL_COUNT="${HERDR_PROMPT_STALL_COUNT:-}" \
    HERDR_PROMPT_STALL_FILE="${HERDR_PROMPT_STALL_FILE:-}" \
    HERDR_PROMPT_BLOCKED_COUNT="${HERDR_PROMPT_BLOCKED_COUNT:-}" \
    HERDR_PROMPT_BLOCKED_FILE="${HERDR_PROMPT_BLOCKED_FILE:-}" \
    HERDR_PROMPT_TIMEOUT_COUNT="${HERDR_PROMPT_TIMEOUT_COUNT:-}" \
    HERDR_PROMPT_TIMEOUT_FILE="${HERDR_PROMPT_TIMEOUT_FILE:-}" \
    HERDR_AGENT_STATE_SEQ="${HERDR_AGENT_STATE_SEQ:-}" \
    HERDR_AGENT_SEQ_FILE="${HERDR_AGENT_SEQ_FILE:-}" \
    HERDR_AGENT_SEQ_BUMP="${HERDR_AGENT_SEQ_BUMP:-}" \
    HERDR_WORKSPACE_CREATE_LOG="${HERDR_WORKSPACE_CREATE_LOG:-}" \
    HERDR_AGENT_STATUS="${HERDR_AGENT_STATUS:-}" \
    HERDR_AGENT_GET_SLEEP="${HERDR_AGENT_GET_SLEEP:-}" \
    HERDR_PANE_APPEND_OTHER="${HERDR_PANE_APPEND_OTHER:-}" \
    HERDR_AGENT_SESSION_ID="${HERDR_AGENT_SESSION_ID:-}" \
    HERDR_PANE_READ_TEXT="${HERDR_PANE_READ_TEXT:-}" \
    HERDR_PANE_READ_FILE="${HERDR_PANE_READ_FILE:-}" \
    HERDR_PANE_APPEND_FILE="${HERDR_PANE_APPEND_FILE:-}" \
    HERDR_AGENTS_JSON="${HERDR_AGENTS_JSON:-}" \
    OPENCODE_RUN_LOG="${OPENCODE_RUN_LOG:-}" \
    BOSS_AGENT_PROMPT_RETRY_S="${BOSS_AGENT_PROMPT_RETRY_S:-}" \
    HERDR_WORKTREE_CREATE_FAIL="${HERDR_WORKTREE_CREATE_FAIL:-}" \
    HERDR_WORKTREE_CREATE_MINIMAL="${HERDR_WORKTREE_CREATE_MINIMAL:-}" \
    HERDR_WORKTREE_MAP="${HERDR_WORKTREE_MAP:-$TMP/herdr-worktrees.jsonl}" \
    HERDR_WORKTREE_REMOVE_LOG="${HERDR_WORKTREE_REMOVE_LOG:-}" \
    HERDR_WORKTREE_REMOVE_FAIL="${HERDR_WORKTREE_REMOVE_FAIL:-}" \
    FAIL_MARKER="${FAIL_MARKER:-}" \
    OPENCODE_STUB_VERSION="${OPENCODE_STUB_VERSION:-}" \
    OPENCODE_STUB_DEBUG_CONFIG="${OPENCODE_STUB_DEBUG_CONFIG:-}" \
    OPENCODE_STUB_CWD_LOG="${OPENCODE_STUB_CWD_LOG:-}" \
    OPENCODE_STUB_DEBUG_FAIL="${OPENCODE_STUB_DEBUG_FAIL:-}" \
    OPENCODE_STUB_API_CONFIG="${OPENCODE_STUB_API_CONFIG:-}" \
    OPENCODE_STUB_API_FAIL="${OPENCODE_STUB_API_FAIL:-}" \
    OPENCODE_STUB_SESSION_STORE="${OPENCODE_STUB_SESSION_STORE:-}" \
    OPENCODE_STUB_SESSIONS_JSON="${OPENCODE_STUB_SESSIONS_JSON:-}" \
    OPENCODE_STUB_SESSION_LOG="${OPENCODE_STUB_SESSION_LOG:-}" \
    OPENCODE_STUB_SESSION_LIST_FAIL="${OPENCODE_STUB_SESSION_LIST_FAIL:-}" \
    OPENCODE_STUB_SESSION_ABORT_FAIL="${OPENCODE_STUB_SESSION_ABORT_FAIL:-}" \
    OPENCODE_STUB_SESSION_ABORT_FAIL_IDS="${OPENCODE_STUB_SESSION_ABORT_FAIL_IDS:-}" \
    OPENCODE_STUB_SESSION_DELETE_FAIL="${OPENCODE_STUB_SESSION_DELETE_FAIL:-}" \
    OPENCODE_STUB_SESSION_DELETE_FAIL_IDS="${OPENCODE_STUB_SESSION_DELETE_FAIL_IDS:-}" \
    OPENSPEC_STUB_VALIDATE_FAIL="${OPENSPEC_STUB_VALIDATE_FAIL:-}" \
    bash "$ROOT/runtime/bin/boss" "$@"
}

run_boss_fail() {
  env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="${BOSS_CONFIG:-$CONFIG}" BOSS_STATE_DIR="$STATE" \
  BOSS_LOG_FILE="$TMP/boss.log" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
    HERDR_ENV=1 HERDR_PANE_ID="${BOSS_TEST_PANE:-p-boss}" HERDR_WORKSPACE_ID="${BOSS_TEST_WORKSPACE:-ws-1}" \
    HERDR_SOCKET_PATH="$SOCKET" HERDR_LIVE_PANES="${HERDR_LIVE_PANES:-}" \
    HERDR_RENAME_LOG="${HERDR_RENAME_LOG:-}" \
    HERDR_INTEGRATION_STATUS="${HERDR_INTEGRATION_STATUS:-}" \
    HERDR_AGENT_START_LOG="${HERDR_AGENT_START_LOG:-}" \
    HERDR_AGENT_START_FAIL="${HERDR_AGENT_START_FAIL:-}" \
    HERDR_AGENT_START_BUSY_COUNT="${HERDR_AGENT_START_BUSY_COUNT:-}" \
    HERDR_AGENT_START_BUSY_FILE="${HERDR_AGENT_START_BUSY_FILE:-}" \
    HERDR_AGENT_WAIT_FAIL="${HERDR_AGENT_WAIT_FAIL:-}" \
    HERDR_EVENT_LOG="${HERDR_EVENT_LOG:-}" \
    HERDR_SEND_KEYS_LOG="${HERDR_SEND_KEYS_LOG:-}" \
    HERDR_TAB_CREATE_LOG="${HERDR_TAB_CREATE_LOG:-}" \
    HERDR_TABS_JSON="${HERDR_TABS_JSON:-}" \
    HERDR_DEAD_TABS="${HERDR_DEAD_TABS:-}" \
    HERDR_TAB_CLOSE_LOG="${HERDR_TAB_CLOSE_LOG:-}" \
    HERDR_WORKSPACES_JSON="${HERDR_WORKSPACES_JSON:-}" \
    HERDR_PROMPT_LOG="${HERDR_PROMPT_LOG:-}" \
    HERDR_PROMPT_STALL_COUNT="${HERDR_PROMPT_STALL_COUNT:-}" \
    HERDR_PROMPT_STALL_FILE="${HERDR_PROMPT_STALL_FILE:-}" \
    HERDR_PROMPT_BLOCKED_COUNT="${HERDR_PROMPT_BLOCKED_COUNT:-}" \
    HERDR_PROMPT_BLOCKED_FILE="${HERDR_PROMPT_BLOCKED_FILE:-}" \
    HERDR_PROMPT_TIMEOUT_COUNT="${HERDR_PROMPT_TIMEOUT_COUNT:-}" \
    HERDR_PROMPT_TIMEOUT_FILE="${HERDR_PROMPT_TIMEOUT_FILE:-}" \
    HERDR_AGENT_STATE_SEQ="${HERDR_AGENT_STATE_SEQ:-}" \
    HERDR_AGENT_SEQ_FILE="${HERDR_AGENT_SEQ_FILE:-}" \
    HERDR_AGENT_SEQ_BUMP="${HERDR_AGENT_SEQ_BUMP:-}" \
    HERDR_WORKSPACE_CREATE_LOG="${HERDR_WORKSPACE_CREATE_LOG:-}" \
    HERDR_AGENT_STATUS="${HERDR_AGENT_STATUS:-}" \
    HERDR_AGENT_GET_SLEEP="${HERDR_AGENT_GET_SLEEP:-}" \
    HERDR_PANE_APPEND_OTHER="${HERDR_PANE_APPEND_OTHER:-}" \
    HERDR_AGENT_SESSION_ID="${HERDR_AGENT_SESSION_ID:-}" \
    HERDR_PANE_READ_TEXT="${HERDR_PANE_READ_TEXT:-}" \
    HERDR_PANE_READ_FILE="${HERDR_PANE_READ_FILE:-}" \
    HERDR_PANE_APPEND_FILE="${HERDR_PANE_APPEND_FILE:-}" \
    HERDR_AGENTS_JSON="${HERDR_AGENTS_JSON:-}" \
    OPENCODE_RUN_LOG="${OPENCODE_RUN_LOG:-}" \
    BOSS_AGENT_PROMPT_RETRY_S="${BOSS_AGENT_PROMPT_RETRY_S:-}" \
    HERDR_WORKTREE_CREATE_FAIL="${HERDR_WORKTREE_CREATE_FAIL:-}" \
    HERDR_WORKTREE_CREATE_MINIMAL="${HERDR_WORKTREE_CREATE_MINIMAL:-}" \
    HERDR_WORKTREE_MAP="${HERDR_WORKTREE_MAP:-$TMP/herdr-worktrees.jsonl}" \
    HERDR_WORKTREE_REMOVE_LOG="${HERDR_WORKTREE_REMOVE_LOG:-}" \
    HERDR_WORKTREE_REMOVE_FAIL="${HERDR_WORKTREE_REMOVE_FAIL:-}" \
    FAIL_MARKER="${FAIL_MARKER:-}" \
    OPENCODE_STUB_VERSION="${OPENCODE_STUB_VERSION:-}" \
    OPENCODE_STUB_DEBUG_CONFIG="${OPENCODE_STUB_DEBUG_CONFIG:-}" \
    OPENCODE_STUB_CWD_LOG="${OPENCODE_STUB_CWD_LOG:-}" \
    OPENCODE_STUB_DEBUG_FAIL="${OPENCODE_STUB_DEBUG_FAIL:-}" \
    OPENCODE_STUB_API_CONFIG="${OPENCODE_STUB_API_CONFIG:-}" \
    OPENCODE_STUB_API_FAIL="${OPENCODE_STUB_API_FAIL:-}" \
    OPENCODE_STUB_SESSION_STORE="${OPENCODE_STUB_SESSION_STORE:-}" \
    OPENCODE_STUB_SESSIONS_JSON="${OPENCODE_STUB_SESSIONS_JSON:-}" \
    OPENCODE_STUB_SESSION_LOG="${OPENCODE_STUB_SESSION_LOG:-}" \
    OPENCODE_STUB_SESSION_LIST_FAIL="${OPENCODE_STUB_SESSION_LIST_FAIL:-}" \
    OPENCODE_STUB_SESSION_ABORT_FAIL="${OPENCODE_STUB_SESSION_ABORT_FAIL:-}" \
    OPENCODE_STUB_SESSION_ABORT_FAIL_IDS="${OPENCODE_STUB_SESSION_ABORT_FAIL_IDS:-}" \
    OPENCODE_STUB_SESSION_DELETE_FAIL="${OPENCODE_STUB_SESSION_DELETE_FAIL:-}" \
    OPENCODE_STUB_SESSION_DELETE_FAIL_IDS="${OPENCODE_STUB_SESSION_DELETE_FAIL_IDS:-}" \
    OPENSPEC_STUB_VALIDATE_FAIL="${OPENSPEC_STUB_VALIDATE_FAIL:-}" \
    bash "$ROOT/runtime/bin/boss" "$@" 2>&1
}

run_boss_state() {
  local st="$1"; shift
  env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="${BOSS_CONFIG:-$CONFIG}" BOSS_STATE_DIR="$st" \
  BOSS_LOG_FILE="$TMP/boss.log" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
    HERDR_ENV=1 HERDR_PANE_ID="${BOSS_TEST_PANE:-p-boss}" HERDR_WORKSPACE_ID="${BOSS_TEST_WORKSPACE:-ws-1}" \
    HERDR_SOCKET_PATH="$SOCKET" HERDR_LIVE_PANES="${HERDR_LIVE_PANES:-}" \
    HERDR_RENAME_LOG="${HERDR_RENAME_LOG:-}" \
    HERDR_INTEGRATION_STATUS="${HERDR_INTEGRATION_STATUS:-}" \
    HERDR_AGENT_START_LOG="${HERDR_AGENT_START_LOG:-}" \
    HERDR_AGENT_START_FAIL="${HERDR_AGENT_START_FAIL:-}" \
    HERDR_AGENT_START_BUSY_COUNT="${HERDR_AGENT_START_BUSY_COUNT:-}" \
    HERDR_AGENT_START_BUSY_FILE="${HERDR_AGENT_START_BUSY_FILE:-}" \
    HERDR_AGENT_WAIT_FAIL="${HERDR_AGENT_WAIT_FAIL:-}" \
    HERDR_EVENT_LOG="${HERDR_EVENT_LOG:-}" \
    HERDR_SEND_KEYS_LOG="${HERDR_SEND_KEYS_LOG:-}" \
    HERDR_TAB_CREATE_LOG="${HERDR_TAB_CREATE_LOG:-}" \
    HERDR_TABS_JSON="${HERDR_TABS_JSON:-}" \
    HERDR_DEAD_TABS="${HERDR_DEAD_TABS:-}" \
    HERDR_TAB_CLOSE_LOG="${HERDR_TAB_CLOSE_LOG:-}" \
    HERDR_WORKSPACES_JSON="${HERDR_WORKSPACES_JSON:-}" \
    HERDR_PROMPT_LOG="${HERDR_PROMPT_LOG:-}" \
    HERDR_PROMPT_STALL_COUNT="${HERDR_PROMPT_STALL_COUNT:-}" \
    HERDR_PROMPT_STALL_FILE="${HERDR_PROMPT_STALL_FILE:-}" \
    HERDR_PROMPT_BLOCKED_COUNT="${HERDR_PROMPT_BLOCKED_COUNT:-}" \
    HERDR_PROMPT_BLOCKED_FILE="${HERDR_PROMPT_BLOCKED_FILE:-}" \
    HERDR_PROMPT_TIMEOUT_COUNT="${HERDR_PROMPT_TIMEOUT_COUNT:-}" \
    HERDR_PROMPT_TIMEOUT_FILE="${HERDR_PROMPT_TIMEOUT_FILE:-}" \
    HERDR_AGENT_STATE_SEQ="${HERDR_AGENT_STATE_SEQ:-}" \
    HERDR_AGENT_SEQ_FILE="${HERDR_AGENT_SEQ_FILE:-}" \
    HERDR_AGENT_SEQ_BUMP="${HERDR_AGENT_SEQ_BUMP:-}" \
    HERDR_WORKSPACE_CREATE_LOG="${HERDR_WORKSPACE_CREATE_LOG:-}" \
    HERDR_AGENT_STATUS="${HERDR_AGENT_STATUS:-}" \
    HERDR_AGENT_GET_SLEEP="${HERDR_AGENT_GET_SLEEP:-}" \
    HERDR_PANE_APPEND_OTHER="${HERDR_PANE_APPEND_OTHER:-}" \
    HERDR_AGENT_SESSION_ID="${HERDR_AGENT_SESSION_ID:-}" \
    HERDR_PANE_READ_TEXT="${HERDR_PANE_READ_TEXT:-}" \
    HERDR_PANE_READ_FILE="${HERDR_PANE_READ_FILE:-}" \
    HERDR_PANE_APPEND_FILE="${HERDR_PANE_APPEND_FILE:-}" \
    HERDR_AGENTS_JSON="${HERDR_AGENTS_JSON:-}" \
    OPENCODE_RUN_LOG="${OPENCODE_RUN_LOG:-}" \
    BOSS_AGENT_PROMPT_RETRY_S="${BOSS_AGENT_PROMPT_RETRY_S:-}" \
    HERDR_WORKTREE_CREATE_FAIL="${HERDR_WORKTREE_CREATE_FAIL:-}" \
    HERDR_WORKTREE_CREATE_MINIMAL="${HERDR_WORKTREE_CREATE_MINIMAL:-}" \
    HERDR_WORKTREE_MAP="${HERDR_WORKTREE_MAP:-$TMP/herdr-worktrees.jsonl}" \
    HERDR_WORKTREE_REMOVE_LOG="${HERDR_WORKTREE_REMOVE_LOG:-}" \
    HERDR_WORKTREE_REMOVE_FAIL="${HERDR_WORKTREE_REMOVE_FAIL:-}" \
    FAIL_MARKER="${FAIL_MARKER:-}" \
    OPENCODE_STUB_VERSION="${OPENCODE_STUB_VERSION:-}" \
    OPENCODE_STUB_DEBUG_CONFIG="${OPENCODE_STUB_DEBUG_CONFIG:-}" \
    OPENCODE_STUB_CWD_LOG="${OPENCODE_STUB_CWD_LOG:-}" \
    OPENCODE_STUB_DEBUG_FAIL="${OPENCODE_STUB_DEBUG_FAIL:-}" \
    OPENCODE_STUB_API_CONFIG="${OPENCODE_STUB_API_CONFIG:-}" \
    OPENCODE_STUB_API_FAIL="${OPENCODE_STUB_API_FAIL:-}" \
    OPENCODE_STUB_SESSION_STORE="${OPENCODE_STUB_SESSION_STORE:-}" \
    OPENCODE_STUB_SESSIONS_JSON="${OPENCODE_STUB_SESSIONS_JSON:-}" \
    OPENCODE_STUB_SESSION_LOG="${OPENCODE_STUB_SESSION_LOG:-}" \
    OPENCODE_STUB_SESSION_LIST_FAIL="${OPENCODE_STUB_SESSION_LIST_FAIL:-}" \
    OPENCODE_STUB_SESSION_ABORT_FAIL="${OPENCODE_STUB_SESSION_ABORT_FAIL:-}" \
    OPENCODE_STUB_SESSION_ABORT_FAIL_IDS="${OPENCODE_STUB_SESSION_ABORT_FAIL_IDS:-}" \
    OPENCODE_STUB_SESSION_DELETE_FAIL="${OPENCODE_STUB_SESSION_DELETE_FAIL:-}" \
    OPENCODE_STUB_SESSION_DELETE_FAIL_IDS="${OPENCODE_STUB_SESSION_DELETE_FAIL_IDS:-}" \
    OPENSPEC_STUB_VALIDATE_FAIL="${OPENSPEC_STUB_VALIDATE_FAIL:-}" \
    bash "$ROOT/runtime/bin/boss" "$@"
}

run_boss_fail_state() {
  local st="$1"; shift
  env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="${BOSS_CONFIG:-$CONFIG}" BOSS_STATE_DIR="$st" \
  BOSS_LOG_FILE="$TMP/boss.log" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
    HERDR_ENV=1 HERDR_PANE_ID="${BOSS_TEST_PANE:-p-boss}" HERDR_WORKSPACE_ID="${BOSS_TEST_WORKSPACE:-ws-1}" \
    HERDR_SOCKET_PATH="$SOCKET" HERDR_LIVE_PANES="${HERDR_LIVE_PANES:-}" \
    HERDR_RENAME_LOG="${HERDR_RENAME_LOG:-}" \
    HERDR_INTEGRATION_STATUS="${HERDR_INTEGRATION_STATUS:-}" \
    HERDR_AGENT_START_LOG="${HERDR_AGENT_START_LOG:-}" \
    HERDR_AGENT_START_FAIL="${HERDR_AGENT_START_FAIL:-}" \
    HERDR_AGENT_START_BUSY_COUNT="${HERDR_AGENT_START_BUSY_COUNT:-}" \
    HERDR_AGENT_START_BUSY_FILE="${HERDR_AGENT_START_BUSY_FILE:-}" \
    HERDR_AGENT_WAIT_FAIL="${HERDR_AGENT_WAIT_FAIL:-}" \
    HERDR_EVENT_LOG="${HERDR_EVENT_LOG:-}" \
    HERDR_SEND_KEYS_LOG="${HERDR_SEND_KEYS_LOG:-}" \
    HERDR_TAB_CREATE_LOG="${HERDR_TAB_CREATE_LOG:-}" \
    HERDR_TABS_JSON="${HERDR_TABS_JSON:-}" \
    HERDR_DEAD_TABS="${HERDR_DEAD_TABS:-}" \
    HERDR_TAB_CLOSE_LOG="${HERDR_TAB_CLOSE_LOG:-}" \
    HERDR_WORKSPACES_JSON="${HERDR_WORKSPACES_JSON:-}" \
    HERDR_PROMPT_LOG="${HERDR_PROMPT_LOG:-}" \
    HERDR_PROMPT_STALL_COUNT="${HERDR_PROMPT_STALL_COUNT:-}" \
    HERDR_PROMPT_STALL_FILE="${HERDR_PROMPT_STALL_FILE:-}" \
    HERDR_PROMPT_BLOCKED_COUNT="${HERDR_PROMPT_BLOCKED_COUNT:-}" \
    HERDR_PROMPT_BLOCKED_FILE="${HERDR_PROMPT_BLOCKED_FILE:-}" \
    HERDR_PROMPT_TIMEOUT_COUNT="${HERDR_PROMPT_TIMEOUT_COUNT:-}" \
    HERDR_PROMPT_TIMEOUT_FILE="${HERDR_PROMPT_TIMEOUT_FILE:-}" \
    HERDR_AGENT_STATE_SEQ="${HERDR_AGENT_STATE_SEQ:-}" \
    HERDR_AGENT_SEQ_FILE="${HERDR_AGENT_SEQ_FILE:-}" \
    HERDR_AGENT_SEQ_BUMP="${HERDR_AGENT_SEQ_BUMP:-}" \
    HERDR_WORKSPACE_CREATE_LOG="${HERDR_WORKSPACE_CREATE_LOG:-}" \
    HERDR_AGENT_STATUS="${HERDR_AGENT_STATUS:-}" \
    HERDR_AGENT_GET_SLEEP="${HERDR_AGENT_GET_SLEEP:-}" \
    HERDR_PANE_APPEND_OTHER="${HERDR_PANE_APPEND_OTHER:-}" \
    HERDR_AGENT_SESSION_ID="${HERDR_AGENT_SESSION_ID:-}" \
    HERDR_PANE_READ_TEXT="${HERDR_PANE_READ_TEXT:-}" \
    HERDR_PANE_READ_FILE="${HERDR_PANE_READ_FILE:-}" \
    HERDR_PANE_APPEND_FILE="${HERDR_PANE_APPEND_FILE:-}" \
    HERDR_AGENTS_JSON="${HERDR_AGENTS_JSON:-}" \
    OPENCODE_RUN_LOG="${OPENCODE_RUN_LOG:-}" \
    BOSS_AGENT_PROMPT_RETRY_S="${BOSS_AGENT_PROMPT_RETRY_S:-}" \
    HERDR_WORKTREE_CREATE_FAIL="${HERDR_WORKTREE_CREATE_FAIL:-}" \
    HERDR_WORKTREE_CREATE_MINIMAL="${HERDR_WORKTREE_CREATE_MINIMAL:-}" \
    HERDR_WORKTREE_MAP="${HERDR_WORKTREE_MAP:-$TMP/herdr-worktrees.jsonl}" \
    HERDR_WORKTREE_REMOVE_LOG="${HERDR_WORKTREE_REMOVE_LOG:-}" \
    HERDR_WORKTREE_REMOVE_FAIL="${HERDR_WORKTREE_REMOVE_FAIL:-}" \
    FAIL_MARKER="${FAIL_MARKER:-}" \
    OPENCODE_STUB_VERSION="${OPENCODE_STUB_VERSION:-}" \
    OPENCODE_STUB_DEBUG_CONFIG="${OPENCODE_STUB_DEBUG_CONFIG:-}" \
    OPENCODE_STUB_CWD_LOG="${OPENCODE_STUB_CWD_LOG:-}" \
    OPENCODE_STUB_DEBUG_FAIL="${OPENCODE_STUB_DEBUG_FAIL:-}" \
    OPENCODE_STUB_API_CONFIG="${OPENCODE_STUB_API_CONFIG:-}" \
    OPENCODE_STUB_API_FAIL="${OPENCODE_STUB_API_FAIL:-}" \
    OPENCODE_STUB_SESSION_STORE="${OPENCODE_STUB_SESSION_STORE:-}" \
    OPENCODE_STUB_SESSIONS_JSON="${OPENCODE_STUB_SESSIONS_JSON:-}" \
    OPENCODE_STUB_SESSION_LOG="${OPENCODE_STUB_SESSION_LOG:-}" \
    OPENCODE_STUB_SESSION_LIST_FAIL="${OPENCODE_STUB_SESSION_LIST_FAIL:-}" \
    OPENCODE_STUB_SESSION_ABORT_FAIL="${OPENCODE_STUB_SESSION_ABORT_FAIL:-}" \
    OPENCODE_STUB_SESSION_ABORT_FAIL_IDS="${OPENCODE_STUB_SESSION_ABORT_FAIL_IDS:-}" \
    OPENCODE_STUB_SESSION_DELETE_FAIL="${OPENCODE_STUB_SESSION_DELETE_FAIL:-}" \
    OPENCODE_STUB_SESSION_DELETE_FAIL_IDS="${OPENCODE_STUB_SESSION_DELETE_FAIL_IDS:-}" \
    OPENSPEC_STUB_VALIDATE_FAIL="${OPENSPEC_STUB_VALIDATE_FAIL:-}" \
    bash "$ROOT/runtime/bin/boss" "$@" 2>&1
}

run_lib() {
  env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="${BOSS_CONFIG:-$CONFIG}" BOSS_STATE_DIR="$STATE" \
  BOSS_LOG_FILE="$TMP/boss.log" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
    HERDR_AGENTS_JSON="${HERDR_AGENTS_JSON:-}" \
    HERDR_TABS_JSON="${HERDR_TABS_JSON:-}" \
    HERDR_PANES_JSON="${HERDR_PANES_JSON:-}" \
    HERDR_TAB_CLOSE_LOG="${HERDR_TAB_CLOSE_LOG:-}" \
    HERDR_DEAD_TABS="${HERDR_DEAD_TABS:-}" \
    HERDR_INTEGRATION_STATUS="${HERDR_INTEGRATION_STATUS:-}" \
    HERDR_WORKTREE_MAP="${HERDR_WORKTREE_MAP:-$TMP/herdr-worktrees.jsonl}" \
    HERDR_WORKTREE_REMOVE_LOG="${HERDR_WORKTREE_REMOVE_LOG:-}" \
    HERDR_WORKTREE_REMOVE_FAIL="${HERDR_WORKTREE_REMOVE_FAIL:-}" \
    OPENCODE_STUB_VERSION="${OPENCODE_STUB_VERSION:-}" \
    OPENCODE_STUB_DEBUG_CONFIG="${OPENCODE_STUB_DEBUG_CONFIG:-}" \
    OPENCODE_STUB_CWD_LOG="${OPENCODE_STUB_CWD_LOG:-}" \
    OPENCODE_STUB_DEBUG_FAIL="${OPENCODE_STUB_DEBUG_FAIL:-}" \
    OPENCODE_STUB_API_CONFIG="${OPENCODE_STUB_API_CONFIG:-}" \
    OPENCODE_STUB_API_FAIL="${OPENCODE_STUB_API_FAIL:-}" \
    OPENCODE_STUB_SESSION_STORE="${OPENCODE_STUB_SESSION_STORE:-}" \
    OPENCODE_STUB_SESSIONS_JSON="${OPENCODE_STUB_SESSIONS_JSON:-}" \
    OPENCODE_STUB_SESSION_LOG="${OPENCODE_STUB_SESSION_LOG:-}" \
    OPENCODE_STUB_SESSION_LIST_FAIL="${OPENCODE_STUB_SESSION_LIST_FAIL:-}" \
    OPENCODE_STUB_SESSION_ABORT_FAIL="${OPENCODE_STUB_SESSION_ABORT_FAIL:-}" \
    OPENCODE_STUB_SESSION_ABORT_FAIL_IDS="${OPENCODE_STUB_SESSION_ABORT_FAIL_IDS:-}" \
    OPENCODE_STUB_SESSION_DELETE_FAIL="${OPENCODE_STUB_SESSION_DELETE_FAIL:-}" \
    OPENCODE_STUB_SESSION_DELETE_FAIL_IDS="${OPENCODE_STUB_SESSION_DELETE_FAIL_IDS:-}" \
    OPENSPEC_STUB_VALIDATE_FAIL="${OPENSPEC_STUB_VALIDATE_FAIL:-}" \
    bash -c '. "$1/runtime/bin/boss-lib.sh"; shift; "$@"' _ "$ROOT" "$@"
}

# run_boss_noherdr -- run the CLI without a Herdr pane, for the not_in_herdr
# paths. Every other helper sets HERDR_ENV=1.
run_boss_noherdr() {
  env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="${BOSS_CONFIG:-$CONFIG}" BOSS_STATE_DIR="$STATE" \
  BOSS_LOG_FILE="$TMP/boss.log" BOSS_PROFILE="${BOSS_TEST_PROFILE-}" HERDR_ENV=0 \
    HERDR_TAB_CREATE_LOG="${HERDR_TAB_CREATE_LOG:-}" \
    bash "$ROOT/runtime/bin/boss" "$@"
}

# run_lib_state <state-dir> <function...> -- the same library call against a
# dedicated state root, so tests can control open_apply_count and lock_holders.
run_lib_state() {
  local st="$1"; shift
  env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="${BOSS_CONFIG:-$CONFIG}" BOSS_STATE_DIR="$st" \
  BOSS_LOG_FILE="$TMP/boss.log" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
    HERDR_AGENTS_JSON="${HERDR_AGENTS_JSON:-}" \
    HERDR_TABS_JSON="${HERDR_TABS_JSON:-}" \
    HERDR_PANES_JSON="${HERDR_PANES_JSON:-}" \
    HERDR_DEAD_TABS="${HERDR_DEAD_TABS:-}" \
    HERDR_TAB_CLOSE_LOG="${HERDR_TAB_CLOSE_LOG:-}" \
    HERDR_INTEGRATION_STATUS="${HERDR_INTEGRATION_STATUS:-}" \
    HERDR_WORKTREE_MAP="${HERDR_WORKTREE_MAP:-$TMP/herdr-worktrees.jsonl}" \
    OPENCODE_STUB_SESSION_STORE="${OPENCODE_STUB_SESSION_STORE:-}" \
    OPENCODE_STUB_SESSIONS_JSON="${OPENCODE_STUB_SESSIONS_JSON:-}" \
    OPENCODE_STUB_SESSION_LOG="${OPENCODE_STUB_SESSION_LOG:-}" \
    OPENCODE_STUB_SESSION_LIST_FAIL="${OPENCODE_STUB_SESSION_LIST_FAIL:-}" \
    OPENCODE_STUB_SESSION_ABORT_FAIL="${OPENCODE_STUB_SESSION_ABORT_FAIL:-}" \
    OPENCODE_STUB_SESSION_ABORT_FAIL_IDS="${OPENCODE_STUB_SESSION_ABORT_FAIL_IDS:-}" \
    OPENCODE_STUB_SESSION_DELETE_FAIL="${OPENCODE_STUB_SESSION_DELETE_FAIL:-}" \
    OPENCODE_STUB_SESSION_DELETE_FAIL_IDS="${OPENCODE_STUB_SESSION_DELETE_FAIL_IDS:-}" \
    bash -c '. "$1/runtime/bin/boss-lib.sh"; shift; "$@"' _ "$ROOT" "$@"
}

# run_apply_lib <function...> -- same as run_lib, but also sources
# boss-apply.sh so prompt/start helpers can be called directly.
run_apply_lib() {
  env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="${BOSS_CONFIG:-$CONFIG}" BOSS_STATE_DIR="$STATE" \
  BOSS_LOG_FILE="$TMP/boss.log" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
    HERDR_LIVE_PANES="${HERDR_LIVE_PANES:-}" \
    HERDR_AGENT_STATUS="${HERDR_AGENT_STATUS:-}" \
    HERDR_AGENT_GET_SLEEP="${HERDR_AGENT_GET_SLEEP:-}" \
    HERDR_PANE_APPEND_OTHER="${HERDR_PANE_APPEND_OTHER:-}" \
    HERDR_AGENT_SESSION_ID="${HERDR_AGENT_SESSION_ID:-}" \
    HERDR_PROMPT_LOG="${HERDR_PROMPT_LOG:-}" \
    HERDR_PROMPT_STALL_COUNT="${HERDR_PROMPT_STALL_COUNT:-}" \
    HERDR_PROMPT_STALL_FILE="${HERDR_PROMPT_STALL_FILE:-}" \
    HERDR_PROMPT_BLOCKED_COUNT="${HERDR_PROMPT_BLOCKED_COUNT:-}" \
    HERDR_PROMPT_BLOCKED_FILE="${HERDR_PROMPT_BLOCKED_FILE:-}" \
    HERDR_PROMPT_TIMEOUT_COUNT="${HERDR_PROMPT_TIMEOUT_COUNT:-}" \
    HERDR_PROMPT_TIMEOUT_FILE="${HERDR_PROMPT_TIMEOUT_FILE:-}" \
    HERDR_AGENT_STATE_SEQ="${HERDR_AGENT_STATE_SEQ:-}" \
    HERDR_AGENT_SEQ_FILE="${HERDR_AGENT_SEQ_FILE:-}" \
    HERDR_AGENT_SEQ_BUMP="${HERDR_AGENT_SEQ_BUMP:-}" \
    HERDR_WORKSPACE_CREATE_LOG="${HERDR_WORKSPACE_CREATE_LOG:-}" \
    HERDR_PANE_READ_TEXT="${HERDR_PANE_READ_TEXT:-}" \
    HERDR_PANE_READ_FILE="${HERDR_PANE_READ_FILE:-}" \
    HERDR_PANE_APPEND_FILE="${HERDR_PANE_APPEND_FILE:-}" \
    BOSS_AGENT_PROMPT_RETRY_S="${BOSS_AGENT_PROMPT_RETRY_S:-}" \
    bash -c '. "$1/runtime/bin/boss-lib.sh"; . "$1/runtime/bin/boss-apply.sh"; shift; "$@"' \
    _ "$ROOT" "$@"
}

# change_artifact_path <repo-root> <change> <file> -- active artifact path, or
# the archived one after archiving moved it. Prints nothing when neither
# exists.
change_artifact_path() {
  local root="$1" change="$2" file="$3" active archived
  active="$root/openspec/changes/$change/$file"
  if [ -f "$active" ]; then
    printf '%s\n' "$active"
    return 0
  fi
  archived="$(ls "$root"/openspec/changes/archive/*-"$change"/"$file" 2>/dev/null | sed -n '1p')"
  [ -n "$archived" ] && printf '%s\n' "$archived"
  return 0
}

make_project() {
  local dir="$1"; shift
  mkdir -p "$dir/openspec/changes/archive" "$dir/openspec/missions"
  printf 'schema: spec-driven\n' >"$dir/openspec/config.yaml"
}

make_change() {
  local project="$1" change="$2" tasks="$3"
  local dir="$project/openspec/changes/$change"
  mkdir -p "$dir"
  printf '# Proposal: %s\n' "$change" >"$dir/proposal.md"
  printf '# Specs\n' >"$dir/specs.md"
  printf '%s\n' "$tasks" >"$dir/tasks.md"
}

# make_review_state <state-dir> <project> <change> -- a minimal apply state so
# 'boss review' can locate the change without a real dispatch.
make_review_state() {
  local st="$1" project="$2" change="$3" name
  name="$(run_lib normalize_name "$change")"
  mkdir -p "$st/applies"
  jq -n --arg p "$project" --arg c "$change" \
    '{change:$c,project:$p,workspace_id:"ws-1",agent:("apply-" + $c),
      pane_id:null,tab_id:null,waiter_pid:null,merge_state:"none",merged:false,
      merge_test:"not_run"}' \
    >"$st/applies/$(run_lib sha1_hex "$project")-$name.json"
}

make_mission() {
  local project="$1" slug="$2" changes="$3"
  cat >"$project/openspec/missions/$slug.md" <<EOF
# Mission: $slug

## Goal

Test mission.

## Non-Goals

## Constraints

## Authorization

| Category | Decision | Bound |
| --- | --- | --- |

## Stop Conditions

## Open Questions

## Plan

planning: planned
reconcile: explore

## Changes

$changes
EOF
}

park_change() {
  local project="$1" change="$2"
  run_lib append_event "$(run_lib events_file_for "$project" "$change")" park '{}'
}

# make_git_project <dir> -- a git repository with a committed README, so a plan
# commit has a clean base to start from.
make_git_project() {
  local dir="$1"
  make_project "$dir"
  printf 'base\n' >"$dir/README.md"
  git -C "$dir" init -q
  git -C "$dir" config user.name "Explorer"
  git -C "$dir" config user.email "explorer@example.com"
  git -C "$dir" add README.md openspec/config.yaml
  git -C "$dir" commit -qm "initial code"
}

# plan_commit <project> <change> -- convenience wrapper around the CLI.
plan_commit() {
  run_boss plan commit "$2" --project "$1"
}

# ------------------------------------------------------------ ACP helpers ---

# acp_config <file> <project> [<policy>] [<extra>] -- a boss config with one
# full ACP runner and a minimal native one. <extra> is appended verbatim, so a
# test can add a second runner.
acp_config() {
  local file="$1" project="$2" policy="${3:-allow}" extra="${4:-}"
  cat >"$file" <<EOF
default = "opencode-acp"

[projects]
acp-test = "$project"

[runners.opencode-acp]
start = "acp"
command = "fake-opencode"
model = "model-a"
mode = ""
policy = "$policy"
apply = "Follow the returned tasks."

[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"

[missions]
$extra
EOF
}

# acp_state <state-root> <project> <change> -- path of the apply state file.
acp_state() {
  printf '%s/applies/%s-%s.json\n' "$1" "$(run_lib sha1_hex "$2")" \
    "$(printf '%s' "$3" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9_-]/-/g')"
}

# acp_events_file <state-root> <project> <change> -- the apply event log.
acp_events_file() {
  printf '%s/cycles/%s-%s.events.jsonl\n' "$1" "$(run_lib sha1_hex "$2")" \
    "$(printf '%s' "$3" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9_-]/-/g')"
}

# acp_count <file> <event> -- number of events of that name.
acp_count() {
  jq -Rrc --arg e "$2" 'select(length > 0) | (fromjson? | select(type == "object")) | select(.event == $e)' \
    "$1" 2>/dev/null | wc -l | tr -d ' '
}

# acp_wait_event <file> <event> [<tries>] -- wait until the log carries it.
acp_wait_event() {
  local file="$1" event="$2" tries="${3:-100}" i=0
  while [ "$i" -lt "$tries" ]; do
    [ "$(acp_count "$file" "$event")" -gt 0 ] && return 0
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

# acp_wait_phase <state-file> <phase> [<tries>] -- wait for an ACP phase.
acp_wait_phase() {
  local sf="$1" want="$2" tries="${3:-150}" i=0
  while [ "$i" -lt "$tries" ]; do
    if [ "$(jq -r '.acp.phase // empty' "$sf" 2>/dev/null || true)" = "$want" ]; then
      return 0
    fi
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

# acp_wait_stop <state-file> [<tries>] -- wait for a recorded stop reason.
acp_wait_stop() {
  local sf="$1" tries="${2:-150}" i=0
  while [ "$i" -lt "$tries" ]; do
    if [ -n "$(jq -r '.acp.last_stop_reason // empty' "$sf" 2>/dev/null || true)" ]; then
      return 0
    fi
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

# acp_live_agents -- one reachable dispatcher for the wake path.
ACP_AGENTS='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]'

# kill_acp_supervisor <state-file> -- stop a test supervisor without the boss.
kill_acp_supervisor() {
  local pid
  pid="$(jq -r '.acp.supervisor_pid // empty' "$1" 2>/dev/null || true)"
  [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
}

# =============================================================== tests ====

# 1. Default markers, criteria and waiting_human.
P="$TMP/project-1"
make_project "$P"
make_change "$P" human-default $'- [x] 1.1 done\n- [ ] 2.1 [Nutzer] Konto verknüpfen. Prüfen: Konto ist verknüpft.\n- [ ] 2.2 [human] Kaufen. Prüfen: Kaufbeleg liegt vor.'
park_change "$P" human-default
st="$(run_lib mission_done_state "$P" human-default)"
check_eq "default markers: state" "waiting_human" "$(printf '%s' "$st" | jq -r '.state')"
check_eq "default markers: human_open" "2" "$(printf '%s' "$st" | jq -r '.tasks.human_open')"
check_eq "default markers: criterion" "Konto ist verknüpft." "$(printf '%s' "$st" | jq -r '.human_tasks[0].criterion')"

# 2. Custom markers replace the defaults.
P="$TMP/project-2"
make_project "$P"
make_change "$P" custom-marker $'- [ ] 1.1 [Mensch] Abnehmen. Prüfen: bestanden.'
park_change "$P" custom-marker
CUSTOM="$TMP/custom.toml"
base_config "$CUSTOM"
printf 'human_markers = ["[Mensch]"]\n' >>"$CUSTOM"
st="$(BOSS_CONFIG="$CUSTOM" run_lib mission_done_state "$P" custom-marker)"
check_eq "custom marker: state" "waiting_human" "$(printf '%s' "$st" | jq -r '.state')"

# 3. Unmarked open task keeps the change in progress even when parked.
P="$TMP/project-3"
make_project "$P"
make_change "$P" mixed $'- [ ] 1.1 [Nutzer] Konto verknüpfen.\n- [ ] 1.2 Code schreiben.'
park_change "$P" mixed
st="$(run_lib mission_done_state "$P" mixed)"
check_eq "unmarked task: state" "in_progress" "$(printf '%s' "$st" | jq -r '.state')"
check_eq "unmarked task: agent_open" "1" "$(printf '%s' "$st" | jq -r '.tasks.agent_open')"

# 4. Checked-off human tasks leave waiting_human without a resume.
P="$TMP/project-4"
make_project "$P"
make_change "$P" checked $'- [x] 1.1 [Nutzer] Konto verknüpfen.'
park_change "$P" checked
st="$(run_lib mission_done_state "$P" checked)"
check_eq "checked tasks: state" "in_progress" "$(printf '%s' "$st" | jq -r '.state')"
check_eq "checked tasks: not parked" "in_progress" "$(printf '%s' "$st" | jq -r '.state')"

# 5. Park writes event, inbox, journal and keeps the mission doc unchanged.
P="$TMP/project-5"
make_project "$P"
make_change "$P" park-me $'- [x] 1.0 done\n- [ ] 2.1 [Nutzer] Konto verknüpfen. Prüfen: Konto ist verknüpft.'
make_mission "$P" v1 "- park-me"
base_config "$CONFIG" "$P"
before="$(cksum "$P/openspec/missions/v1.md")"
out="$(run_boss park park-me --project mission-test --note "human links the account")"
check_eq "park: status" "parked" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "park: workspace released" "true" "$(printf '%s' "$out" | jq -r '.workspace_released')"
state_file="$STATE/applies/$(run_lib sha1_hex "$P")-park-me.json"
check_eq "park: state flag" "true" "$(jq -r '.parked' "$state_file")"
check_eq "park: note" "human links the account" "$(jq -r '.parked_note' "$state_file")"
check_contains "park: event" '"event":"park"' "$(cat "$STATE/cycles/$(run_lib sha1_hex "$P")-park-me.events.jsonl")"
check_contains "park: inbox" "Konto ist verknüpft." "$(cat "$STATE/inbox/"*.json)"
check_contains "park: journal" "Prüfkriterium: Konto ist verknüpft." "$(cat "$P/openspec/journal.md")"
after="$(cksum "$P/openspec/missions/v1.md")"
check_eq "park: mission doc unchanged" "$before" "$after"
mission_status="$(run_boss mission status v1 --project mission-test)"
check_eq "park: mission status" "waiting_human" "$(printf '%s' "$mission_status" | jq -r '.changes[0].state')"

# 6. Status and wait --all expose waiting_human and skip the parked state.
status="$(run_boss status park-me --project mission-test --json | jq -c '{state,human_tasks}')"
check_eq "status: waiting_human" "waiting_human" "$(printf '%s' "$status" | jq -r '.state')"
check_eq "status: human task" "2.1 [Nutzer] Konto verknüpfen. Prüfen: Konto ist verknüpft." "$(printf '%s' "$status" | jq -r '.human_tasks[0].text')"
w="$(run_boss wait --all --project "$P")"
check_eq "wait --all: parked" "parked" "$(printf '%s' "$w" | jq -r '.[0].status')"

# 7. Park refuses a change with unmarked agent work.
P="$TMP/project-7"
make_project "$P"
make_change "$P" needs-agent $'- [ ] 2.1 [Nutzer] Konto verknüpfen.\n- [ ] 2.2 Code schreiben.'
err="$(run_boss_fail park needs-agent --project "$P")"
check_contains "park refuses agent work" "agent_tasks_open" "$err"
check_contains "park refuses agent work: names task" "Code schreiben" "$err"

# 8. Resume without a live apply starts a fresh dispatch.
P="$TMP/project-8"
make_project "$P"
make_change "$P" resume-me $'- [ ] 2.1 [Nutzer] Konto verknüpfen. Prüfen: Konto ist verknüpft.'
make_mission "$P" v1 "- resume-me"
run_boss park resume-me --project "$P" >/dev/null
out="$(run_boss resume resume-me --project "$P" --note "account is linked")"
check_eq "resume: started" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "resume: fresh agent" "apply-resume-me" "$(printf '%s' "$out" | jq -r '.agent')"
last="$(run_lib mission_park_event "$P" resume-me)"
check_eq "resume: park cleared" "dispatch" "$last"

# 9. Resume with a live apply only clears the park.
P="$TMP/project-9"
make_project "$P"
make_change "$P" live-resume $'- [ ] 2.1 [Nutzer] Konto verknüpfen.'
mkdir -p "$STATE/applies"
jq -n --arg c live-resume --arg p "$P" '{change:$c,project:$p,agent:"apply-live-resume",pane_id:"p-live",tab_id:"tab-live",workspace_id:"ws-1",waiter_pid:null,parked:true,parked_at:"2026-01-01T00:00:00+0000"}' >"$STATE/applies/$(run_lib sha1_hex "$P")-live-resume.json"
run_lib append_event "$(run_lib events_file_for "$P" live-resume)" park '{}' >/dev/null
out="$(HERDR_LIVE_PANES=p-live run_boss resume live-resume --project "$P")"
check_eq "resume live: started" "false" "$(printf '%s' "$out" | jq -r '.started')"
check_eq "resume live: status" "resumed" "$(printf '%s' "$out" | jq -r '.status')"

# 10. Dependencies parse additively; legacy bullets keep the old order.
P="$TMP/project-10"
make_project "$P"
make_mission "$P" v1 $'- alpha\n- beta (after: alpha; human-ok: alpha)\n- gamma (after: alpha, beta)'
status="$(run_boss mission status v1 --project "$P")"
check_eq "deps: beta after" "alpha" "$(printf '%s' "$status" | jq -r '.dependencies[] | select(.name=="beta") | .after[0]')"
check_eq "deps: beta human-ok" "alpha" "$(printf '%s' "$status" | jq -r '.dependencies[] | select(.name=="beta") | .human_ok[0]')"
check_eq "deps: gamma after count" "2" "$(printf '%s' "$status" | jq -r '.dependencies[] | select(.name=="gamma") | .after | length')"
check_eq "deps: alpha plain" "[]" "$(printf '%s' "$status" | jq -c '.dependencies[] | select(.name=="alpha") | .after')"
make_mission "$P" legacy $'- old-one\n- old-two'
status="$(run_boss mission status legacy --project "$P")"
check_eq "legacy: order" "old-one old-two" "$(printf '%s' "$status" | jq -r '.changes | map(.change) | join(" ")')"
check_eq "legacy: no deps" "0" "$(printf '%s' "$status" | jq -r '.dependencies | map(.after | length) | add // 0')"

# 11. mission next skips a parked change and honours human-ok.
P="$TMP/project-11"
make_project "$P"
make_change "$P" alpha $'- [ ] 1.1 [Nutzer] Konto verknüpfen.'
make_change "$P" beta $'- [ ] 1.1 Code schreiben.'
make_change "$P" gamma $'- [ ] 1.1 Code schreiben.'
make_mission "$P" v1 $'- alpha\n- beta (after: alpha; human-ok: alpha)\n- gamma (after: alpha)'
run_boss park alpha --project "$P" >/dev/null
out="$(run_boss mission next v1 --project "$P" --skip-reconcile)"
check_eq "next: human-ok target" "beta" "$(printf '%s' "$out" | jq -r '.change')"
check_eq "next: human-ok status" "started" "$(printf '%s' "$out" | jq -r '.status')"

# 12. waiting_human bundles the handoff, and no runner is needed.
P="$TMP/project-12"
make_project "$P"
make_change "$P" parked $'- [ ] 2.1 [Nutzer] Konto verknüpfen. Prüfen: Konto ist verknüpft.\n- [ ] 2.2 [human] Kaufen. Prüfen: Beleg liegt vor.'
make_mission "$P" v1 "- parked"
run_boss park parked --project "$P" >/dev/null
out="$(env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$STATE" BOSS_PROFILE="${BOSS_TEST_PROFILE-}" HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID=ws-1 HERDR_SOCKET_PATH="$SOCKET" bash "$ROOT/runtime/bin/boss" mission next v1 --project "$P" 2>/dev/null)"
check_eq "handoff: status" "waiting_human" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "handoff: change" "parked" "$(printf '%s' "$out" | jq -r '.handoff[0].change')"
check_eq "handoff: tasks" "2" "$(printf '%s' "$out" | jq -r '.handoff[0].tasks | length')"
check_eq "handoff: criterion" "Beleg liegt vor." "$(printf '%s' "$out" | jq -r '.handoff[0].tasks[1].criterion')"

# 13. Checking off the parked tasks makes the change selectable again.
printf -- '- [x] 2.1 [Nutzer] Konto verknüpfen.\n- [x] 2.2 [human] Kaufen.\n' >"$P/openspec/changes/parked/tasks.md"
out="$(run_boss mission next v1 --project "$P" --skip-reconcile)"
check_eq "checked resume: change" "parked" "$(printf '%s' "$out" | jq -r '.change')"
check_eq "checked resume: status" "started" "$(printf '%s' "$out" | jq -r '.status')"

# 14. A legacy mission still selects its first unfinished change.
P="$TMP/project-14a"
make_project "$P"
make_change "$P" old-one $'- [ ] 1.1 Code.'
make_change "$P" old-two $'- [ ] 1.1 Code.'
make_mission "$P" legacy $'- old-one\n- old-two'
out="$(run_boss mission next legacy --project "$P")"
check_eq "legacy next: first change" "old-one" "$(printf '%s' "$out" | jq -r '.change')"

# 15. Dependency deadlock is not called mission_complete.
P="$TMP/project-14"
make_project "$P"
make_change "$P" lonely $'- [ ] 1.1 Code.'
make_mission "$P" v1 "- lonely (after: missing-change)"
out="$(run_boss mission next v1 --project "$P")"
check_eq "deadlock: status" "mission_blocked" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "deadlock: remaining" "lonely" "$(printf '%s' "$out" | jq -r '.remaining[0]')"

# 15. The waiter exits quietly for a parked change.
P="$TMP/project-15"
make_project "$P"
make_change "$P" quiet $'- [ ] 1.1 [Nutzer] Konto verknüpfen.'
run_boss park quiet --project "$P" >/dev/null
state_file="$STATE/applies/$(run_lib sha1_hex "$P")-quiet.json"
if "$BIN/deadline" 3 env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$STATE" BOSS_PROFILE="${BOSS_TEST_PROFILE-}" bash "$ROOT/runtime/bin/boss-waiter" "$state_file" >/dev/null 2>&1; then
  ok
else
  bad "waiter: parked change did not exit quietly"
fi

# 16. Doctor warns about a first human change without dependencies.
P="$TMP/project-16"
make_project "$P"
make_change "$P" first-human $'- [ ] 1.1 [Nutzer] Konto verknüpfen.'
make_mission "$P" v1 "- first-human"
doctor="$(run_boss doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor: human dependency warn" "warn" "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_human_dependencies") | .status')"
make_mission "$P" v1 $'- first-human\n- later (after: first-human)'
doctor="$(run_boss doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor: dependency declared" "ok" "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_human_dependencies") | .status')"

# 17. Documentation and skill mention the new behavior.
skill="$(cat "$ROOT/vision/SKILL.md")"
readme="$(cat "$ROOT/README.md")"
check_contains "skill: park" "boss park" "$skill"
check_contains "skill: resume" "boss resume" "$skill"
check_contains "skill: waiting_human" "waiting_human" "$skill"
check_contains "skill: human-ok" "human-ok" "$skill"
check_contains "skill: markers" "human_markers" "$skill"
check_contains "readme: park" "boss park" "$readme"
check_contains "readme: dependencies" "human-ok" "$readme"

# ------------------------------------------------- caller identity tests ---

REAL="$(pwd -P)"
PANES_MATCH="$(jq -nc --arg c "$REAL" '[{pane_id:"p-boss",workspace_id:"ws-1",cwd:$c}]')"
PANES_INCIDENT="$(jq -nc --arg c "$REAL" '[
  {pane_id:"p-beta",workspace_id:"ws-beta",cwd:"/tmp/beta"},
  {pane_id:"p-alpha",workspace_id:"ws-1",cwd:$c}]')"
PROC_INCIDENT="$(jq -nc --argjson a "$$" '{
  "p-beta":{pane_id:"p-beta",shell_pid:null,foreground_processes:[]},
  "p-alpha":{pane_id:"p-alpha",shell_pid:null,foreground_processes:[{pid:$a,name:"bash"}]}}')"
PROC_EMPTY='{"p-beta":{"pane_id":"p-beta","foreground_processes":[]},"p-alpha":{"pane_id":"p-alpha","foreground_processes":[]}}'

# 17a. process-info parsing: the real nested shape, the legacy flat shape and
# an empty shape.
PROC_REAL="$(jq -nc --argjson a "$$" '{"p-x":{shell_pid:42,foreground_processes:[{pid:$a,name:"bash"}]}}')"
pids="$(HERDR_PROCESS_JSON="$PROC_REAL" run_lib boss_pane_process_pids p-x)"
check_contains "process-info: real foreground pid" "$$" "$pids"
check_contains "process-info: real shell pid" "42" "$pids"

PROC_LEGACY="$(jq -nc --argjson a "$$" '{"p-x":{shell_pid:41,foreground_pid:42,foreground_pids:[43],processes:[{pid:44},45],pids:[46]}}')"
pids="$(HERDR_PROCESS_LEGACY_JSON="$PROC_LEGACY" run_lib boss_pane_process_pids p-x)"
for pid in 41 42 43 44 45 46; do
  check_contains "process-info: legacy pid $pid" "$pid" "$pids"
done

pids="$(HERDR_PROCESS_LEGACY_JSON='{"p-x":{}}' run_lib boss_pane_process_pids p-x)"
check_eq "process-info: empty shape" "" "$pids"

# 17b. A missing workspace id fails closed even with a living pane, and writes
# neither a registry nor an apply state.
out="$(HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID="" \
  HERDR_PANES_JSON="$PANES_MATCH" run_lib boss_caller_identity_json "")"
check_eq "resolver: missing workspace" "missing" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "resolver: missing workspace code" "caller_pane_missing" "$(printf '%s' "$out" | jq -r '.code')"
check_contains "resolver: missing workspace message" "HERDR_WORKSPACE_ID" "$(printf '%s' "$out" | jq -r '.message')"

P="$TMP/project-no-ws"
make_project "$P"
make_change "$P" no-ws '- [ ] 1.1 Code.'
NOWS="$TMP/no-ws-state"
mkdir -p "$NOWS"
sf="$NOWS/applies/$(run_lib sha1_hex "$P")-no-ws.json"
err="$(env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$NOWS" \
BOSS_LOG_FILE="$TMP/boss.log" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
  HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID="" \
  HERDR_SOCKET_PATH="$SOCKET" HERDR_PANES_JSON="$PANES_MATCH" \
  bash "$ROOT/runtime/bin/boss" claim 2>&1)"
check_contains "claim: missing workspace fails" "HERDR_WORKSPACE_ID" "$err"
if [ -f "$NOWS/bosses/ws-1.json" ]; then bad "claim: missing workspace wrote registry"; else ok; fi
err="$(env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$NOWS" \
BOSS_LOG_FILE="$TMP/boss.log" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
  HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID="" \
  HERDR_SOCKET_PATH="$SOCKET" HERDR_PANES_JSON="$PANES_MATCH" \
  bash "$ROOT/runtime/bin/boss" dispatch no-ws --project "$P" 2>&1)"
check_contains "dispatch: missing workspace fails" "HERDR_WORKSPACE_ID" "$err"
if [ -f "$sf" ]; then bad "dispatch: missing workspace wrote apply state"; else ok; fi


# 18. The resolver accepts a matching environment, fails stale/missing ones
# and reports the pane found by process ancestry.
out="$(HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID=ws-1 \
  HERDR_PANES_JSON="$PANES_MATCH" run_lib boss_caller_identity_json "")"
check_eq "resolver: matching env" "ok" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "resolver: matching source" "env" "$(printf '%s' "$out" | jq -r '.source')"

out="$(HERDR_ENV=1 HERDR_PANE_ID=p-none HERDR_WORKSPACE_ID=ws-1 \
  HERDR_PANES_JSON="$PANES_MATCH" run_lib boss_caller_identity_json "")"
check_eq "resolver: missing pane" "missing" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "resolver: missing code" "caller_pane_missing" "$(printf '%s' "$out" | jq -r '.code')"

out="$(HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID=ws-1 \
  HERDR_PANES_JSON="$PANES_MATCH" HERDR_AGENTS_JSON='[]' \
  run_lib boss_caller_identity_json "no-such-target")"
check_eq "resolver: invalid override" "invalid_override" "$(printf '%s' "$out" | jq -r '.status')"

out="$(HERDR_ENV=1 HERDR_PANE_ID=p-beta HERDR_WORKSPACE_ID=ws-beta \
  HERDR_PANES_JSON="$PANES_INCIDENT" HERDR_PROCESS_JSON="$PROC_INCIDENT" \
  HERDR_AGENTS_JSON='[]' run_lib boss_caller_identity_json "")"
check_eq "resolver: stale env" "mismatch" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "resolver: stale code" "caller_pane_mismatch" "$(printf '%s' "$out" | jq -r '.code')"
check_eq "resolver: detected pane" "p-alpha" "$(printf '%s' "$out" | jq -r '.detected_pane.pane_id')"
check_contains "resolver: names likely pane" "p-alpha" "$(printf '%s' "$out" | jq -r '.message')"

out="$(HERDR_ENV=1 HERDR_PANE_ID=p-beta HERDR_WORKSPACE_ID=ws-beta \
  HERDR_PANES_JSON="$PANES_INCIDENT" HERDR_PROCESS_JSON="$PROC_EMPTY" \
  HERDR_AGENTS_JSON='[]' run_lib boss_caller_identity_json "")"
check_eq "resolver: no ancestry match" "null" "$(printf '%s' "$out" | jq -c '.detected_pane')"
check_contains "resolver: unverified" "unverified" "$(printf '%s' "$out" | jq -r '.message')"

PANES_OTHER="$(jq -nc --arg c "$REAL" '[{pane_id:"p-boss",workspace_id:"ws-1",cwd:$c},{pane_id:"p-other",workspace_id:"ws-2",cwd:"/tmp/other"}]')"
out="$(HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID=ws-1 \
  HERDR_PANES_JSON="$PANES_OTHER" HERDR_AGENTS_JSON='[]' \
  run_lib boss_caller_identity_json "p-other")"
check_eq "resolver: as pane" "ok" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "resolver: as pane source" "as" "$(printf '%s' "$out" | jq -r '.source')"
check_eq "resolver: as pane workspace" "ws-2" "$(printf '%s' "$out" | jq -r '.workspace_id')"

AGENTS_NAMED='[{"name":"boss-wc","pane_id":"p-agent","workspace_id":"ws-9","cwd":"/agent"}]'
PANES_AGENT='[{"pane_id":"p-agent","workspace_id":"ws-9","cwd":"/agent"}]'
out="$(HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID=ws-1 \
  HERDR_PANES_JSON="$PANES_AGENT" HERDR_AGENTS_JSON="$AGENTS_NAMED" \
  run_lib boss_caller_identity_json "boss-wc")"
check_eq "resolver: as agent" "ok" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "resolver: as agent pane" "p-agent" "$(printf '%s' "$out" | jq -r '.pane_id')"
check_eq "resolver: as agent name" "boss-wc" "$(printf '%s' "$out" | jq -r '.agent')"

# 19. claim fails closed on the stale environment and writes nothing; --as
# repairs it with the real pane.
err="$(BOSS_TEST_PANE=p-beta BOSS_TEST_WORKSPACE=ws-beta \
  HERDR_PANES_JSON="$PANES_INCIDENT" HERDR_PROCESS_JSON="$PROC_INCIDENT" \
  run_boss_fail claim)"
check_contains "claim: stale env fails" "caller_pane_mismatch" "$err"
if [ -f "$STATE/bosses/ws-beta.json" ]; then
  bad "claim: stale env wrote a registry entry"
else
  ok
fi
out="$(BOSS_TEST_PANE=p-beta BOSS_TEST_WORKSPACE=ws-beta \
  HERDR_PANES_JSON="$PANES_INCIDENT" HERDR_PROCESS_JSON="$PROC_INCIDENT" \
  run_boss claim --as p-alpha)"
check_eq "claim: --as succeeds" "claimed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "claim: --as registry pane" "p-alpha" "$(jq -r '.pane_id' "$STATE/bosses/ws-1.json")"

# 19b. Claim guard: a pane that already carries another registered living boss
# name is never renamed without --force. This is the exact cross-project repro: a
# stale HERDR_PANE_ID in workspace wD asking to claim the boss-w3 name.
CL="$TMP/claim-state"
mkdir -p "$CL/bosses" "$CL/applies"
PANES_TWO_WS="$(jq -nc --arg c "$REAL" '[
  {pane_id:"w3:p1",workspace_id:"w3",cwd:$c},
  {pane_id:"wD:p1",workspace_id:"wD",cwd:"/tmp/wd"}]')"
AGENTS_TWO_WS="$(jq -nc --arg c "$REAL" '[
  {name:"boss-w3",pane_id:"w3:p1",workspace_id:"w3",cwd:$c},
  {name:"boss-wd",pane_id:"wD:p1",workspace_id:"wD",cwd:"/tmp/wd"}]')"
PROC_TWO_WS="$(jq -nc --argjson a "$$" '{
  "w3:p1":{shell_pid:null,foreground_processes:[{pid:$a}]},
  "wD:p1":{shell_pid:null,foreground_processes:[]}}')"
jq -n '{workspace_id:"wD",pane_id:"wD:p1",agent:"boss-wd",claimed_at:"2026-01-01T00:00:00+0000"}' \
  >"$CL/bosses/wd.json"
wd_before="$(cksum "$CL/bosses/wd.json")"
RENAME_CLAIM="$TMP/rename-claim.log"
: >"$RENAME_CLAIM"
err="$(HERDR_RENAME_LOG="$RENAME_CLAIM" BOSS_TEST_PANE=wD:p1 BOSS_TEST_WORKSPACE=wD \
  HERDR_PANES_JSON="$PANES_TWO_WS" HERDR_AGENTS_JSON="$AGENTS_TWO_WS" \
  HERDR_PROCESS_JSON="$PROC_TWO_WS" run_boss_fail_state "$CL" claim --name boss-w3)"
check_contains "claim repro: stale env refused" "caller_pane_mismatch" "$err"
check_contains "claim repro: names real pane" "w3:p1" "$err"
check_eq "claim repro: registry unchanged" "$wd_before" "$(cksum "$CL/bosses/wd.json")"
check_eq "claim repro: no rename" "" "$(cat "$RENAME_CLAIM")"
if [ -f "$CL/bosses/w3.json" ]; then bad "claim repro: wrote a w3 registry"; else ok; fi

err="$(HERDR_RENAME_LOG="$RENAME_CLAIM" HERDR_PANES_JSON="$PANES_TWO_WS" \
  HERDR_AGENTS_JSON="$AGENTS_TWO_WS" run_boss_fail_state "$CL" claim --as wD:p1 --name boss-w3)"
check_contains "claim repro: explicit --as refused" "boss_exists" "$err"
check_contains "claim repro: naming the foreign boss" "boss-wd" "$err"
check_eq "claim repro: registry still unchanged" "$wd_before" "$(cksum "$CL/bosses/wd.json")"
check_eq "claim repro: --as did not rename" "" "$(cat "$RENAME_CLAIM")"

# The explicit --force is the only exception and reports 'renamed'.
out="$(HERDR_RENAME_LOG="$RENAME_CLAIM" HERDR_PANES_JSON="$PANES_TWO_WS" \
  HERDR_AGENTS_JSON="$AGENTS_TWO_WS" run_boss_state "$CL" claim --as wD:p1 --name boss-w3 --force)"
check_eq "claim force: status" "renamed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "claim force: registry agent" "boss-w3" "$(jq -r '.agent' "$CL/bosses/wd.json")"
check_contains "claim force: rename recorded" "wD:p1 boss-w3" "$(cat "$RENAME_CLAIM")"

# Auto-claiming paths never force. The session path calls boss_claim_pane with
# three arguments, so a foreign registered name still aborts.
out="$(HERDR_RENAME_LOG="$RENAME_CLAIM" HERDR_PANES_JSON="$PANES_TWO_WS" \
  HERDR_AGENTS_JSON="$AGENTS_TWO_WS" run_boss_state "$CL" claim --as w3:p1 --name boss-w3)"
check_eq "claim unnamed: status" "claimed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "claim unnamed: registry pane" "w3:p1" "$(jq -r '.pane_id' "$CL/bosses/w3.json")"
out="$(HERDR_RENAME_LOG="$RENAME_CLAIM" HERDR_PANES_JSON="$PANES_TWO_WS" \
  HERDR_AGENTS_JSON="$AGENTS_TWO_WS" run_boss_state "$CL" claim --as w3:p1 --name boss-w3)"
check_eq "claim repeat: already_claimed" "already_claimed" "$(printf '%s' "$out" | jq -r '.status')"
err="$(HERDR_RENAME_LOG="$RENAME_CLAIM" HERDR_PANES_JSON="$PANES_TWO_WS" \
  HERDR_AGENTS_JSON="$AGENTS_TWO_WS" run_boss_state "$CL" claim --as w3:p1 --name boss-w3x 2>&1)"
check_contains "claim rename guard: refused" "boss_exists" "$err"
check_eq "claim rename guard: registry kept" "boss-w3" "$(jq -r '.agent' "$CL/bosses/w3.json")"
out="$(HERDR_RENAME_LOG="$RENAME_CLAIM" HERDR_PANES_JSON="$PANES_TWO_WS" \
  HERDR_AGENTS_JSON="$AGENTS_TWO_WS" run_boss_state "$CL" claim --as w3:p1 --name boss-w3x --force)"
check_eq "claim rename force: status" "renamed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "claim rename force: registry agent" "boss-w3x" "$(jq -r '.agent' "$CL/bosses/w3.json")"

# A dispatch whose auto-claim would rename a foreign boss aborts instead.
P="$TMP/project-claim-dispatch"
make_project "$P"
make_change "$P" claim-dispatch '- [ ] 1.1 Code.'
sf="$CL/applies/$(run_lib sha1_hex "$P")-claim-dispatch.json"
PANES_DISPATCH="$(jq -nc --arg c "$REAL" '[{pane_id:"p-disp",workspace_id:"ws-disp",cwd:$c}]')"
AGENTS_DISPATCH='[{"name":"boss-wd","pane_id":"p-disp","workspace_id":"ws-disp","cwd":"/tmp/wd"}]'
jq -n '{workspace_id:"wd",pane_id:"p-disp",agent:"boss-wd",claimed_at:"2026-01-01T00:00:00+0000"}' \
  >"$CL/bosses/wd.json"
wd_disp_before="$(cksum "$CL/bosses/wd.json")"
err="$(HERDR_RENAME_LOG="$RENAME_CLAIM" BOSS_TEST_PANE=p-disp BOSS_TEST_WORKSPACE=ws-disp \
  HERDR_PANES_JSON="$PANES_DISPATCH" HERDR_AGENTS_JSON="$AGENTS_DISPATCH" \
  run_boss_fail_state "$CL" dispatch claim-dispatch --project "$P")"
check_contains "dispatch auto-claim: refused foreign rename" "boss_exists" "$err"
check_eq "dispatch auto-claim: registry unchanged" "$wd_disp_before" "$(cksum "$CL/bosses/wd.json")"
if [ -f "$sf" ]; then bad "dispatch auto-claim: wrote apply state"; else ok; fi

# 20. dispatch from a stale environment fails before any registry or state write.
P="$TMP/project-stale-dispatch"
make_project "$P"
make_change "$P" stale-dispatch '- [ ] 1.1 Code.'
sf="$STATE/applies/$(run_lib sha1_hex "$P")-stale-dispatch.json"
err="$(BOSS_TEST_PANE=p-beta BOSS_TEST_WORKSPACE=ws-beta \
  HERDR_PANES_JSON="$PANES_INCIDENT" HERDR_PROCESS_JSON="$PROC_INCIDENT" \
  run_boss_fail dispatch stale-dispatch --project "$P")"
check_contains "dispatch: stale env fails" "caller_pane_mismatch" "$err"
if [ -f "$sf" ]; then bad "dispatch: stale env wrote apply state"; else ok; fi
if [ -f "$STATE/bosses/ws-beta.json" ]; then bad "dispatch: stale env wrote registry"; else ok; fi

# 21. A same-workspace, same-project dispatch records the verified dispatcher
# scope and a wake target; a cross-project dispatch (same or other workspace)
# adds the project flag and warning.
P="$TMP/project-same-ws"
make_project "$P"
make_change "$P" same-ws '- [ ] 1.1 Code.'
out="$(cd "$P" && run_boss dispatch same-ws --project "$P")"
sf="$STATE/applies/$(run_lib sha1_hex "$P")-same-ws.json"
check_eq "dispatch same: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "dispatch same: boss workspace" "ws-1" "$(jq -r '.boss_workspace' "$sf")"
check_eq "dispatch same: boss cwd" "$P" "$(jq -r '.boss_cwd' "$sf")"
check_eq "dispatch same: no cross flag" "false" "$(jq -r '.boss_cross_workspace' "$sf")"
check_eq "dispatch same: no cross-project flag" "false" "$(jq -r '.boss_cross_project' "$sf")"
check_eq "dispatch same: wake target workspace" "ws-1" "$(printf '%s' "$out" | jq -r '.wake_target.workspace')"
check_eq "dispatch same: no warnings" "0" "$(printf '%s' "$out" | jq -r '.warnings | length')"

# 21b. A project opened through a symlink is the same project. A pane reports
# the directory the user opened, the calling process sees the physical path -
# on macOS every TMPDIR is such a case (/var and /tmp are symlinks).
SYM_REAL="$TMP/project-symlink-real"
make_project "$SYM_REAL"
make_change "$SYM_REAL" symlinked '- [ ] 1.1 Code.'
ln -s "$SYM_REAL" "$TMP/project-symlink"
out="$(cd "$TMP/project-symlink" && run_boss dispatch symlinked --project "$TMP/project-symlink")"
check_eq "symlinked project: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "symlinked project: state keys on the real path" "1" \
  "$([ -f "$STATE/applies/$(run_lib sha1_hex "$SYM_REAL")-symlinked.json" ] && printf 1 || printf 0)"

P="$TMP/project-cross-project"
make_project "$P"
make_change "$P" cross-project '- [ ] 1.1 Code.'
out="$(run_boss dispatch cross-project --project "$P")"
sf="$STATE/applies/$(run_lib sha1_hex "$P")-cross-project.json"
check_eq "dispatch cross-project: same workspace" "ws-1" "$(jq -r '.boss_workspace' "$sf")"
check_eq "dispatch cross-project: workspace flag" "false" "$(jq -r '.boss_cross_workspace' "$sf")"
check_eq "dispatch cross-project: project flag" "true" "$(jq -r '.boss_cross_project' "$sf")"
check_eq "dispatch cross-project: one warning" "1" "$(printf '%s' "$out" | jq -r '.warnings | length')"
check_contains "dispatch cross-project: warning text" "cross-project" "$(printf '%s' "$out" | jq -r '.warnings[0]')"

P="$TMP/project-cross-ws"
make_project "$P"
make_change "$P" cross-ws '- [ ] 1.1 Code.'
PANES_CROSS="$(jq -nc --arg c "$REAL" '[{pane_id:"p-other",workspace_id:"ws-2",cwd:$c}]')"
out="$(BOSS_TEST_PANE=p-other BOSS_TEST_WORKSPACE=ws-2 \
  HERDR_PANES_JSON="$PANES_CROSS" HERDR_AGENTS_JSON='[]' \
  run_boss dispatch cross-ws --project "$P")"
sf="$STATE/applies/$(run_lib sha1_hex "$P")-cross-ws.json"
check_eq "dispatch cross: boss workspace" "ws-2" "$(jq -r '.boss_workspace' "$sf")"
check_eq "dispatch cross: cross flag" "true" "$(jq -r '.boss_cross_workspace' "$sf")"
check_eq "dispatch cross: cross-project flag" "true" "$(jq -r '.boss_cross_project' "$sf")"
check_eq "dispatch cross: two warnings" "2" "$(printf '%s' "$out" | jq -r '.warnings | length')"
check_eq "dispatch cross: wake target workspace" "ws-2" "$(printf '%s' "$out" | jq -r '.wake_target.workspace')"

# A dispatcher whose cwd is unknown keeps the legacy workspace-only rule.
P="$TMP/project-no-cwd"
make_project "$P"
make_change "$P" no-cwd '- [ ] 1.1 Code.'
PANES_NO_CWD='[{"pane_id":"p-nocwd","workspace_id":"ws-1"}]'
out="$(HERDR_PANES_JSON="$PANES_NO_CWD" HERDR_AGENTS_JSON='[]' \
  run_boss dispatch no-cwd --project "$P" --as p-nocwd)"
sf="$STATE/applies/$(run_lib sha1_hex "$P")-no-cwd.json"
check_eq "dispatch no-cwd: blank boss cwd" "null" "$(jq -r '.boss_cwd' "$sf")"
check_eq "dispatch no-cwd: project flag" "false" "$(jq -r '.boss_cross_project' "$sf")"
check_eq "dispatch no-cwd: no warnings" "0" "$(printf '%s' "$out" | jq -r '.warnings | length')"

# 22. Wake-time filtering: same workspace, flagged cross, unflagged legacy,
# moved registry entry and no safe candidate.
WF="$TMP/wake-same.json"
jq -n '{change:"w",project:"/p",workspace_id:"ws-1",boss:"boss-a",boss_pane:"p-a",boss_workspace:"ws-1",boss_cross_workspace:false}' >"$WF"
AG_SAME='[{"name":"boss-a","pane_id":"p-a","workspace_id":"ws-1"}]'
check_eq "wake: same-workspace dispatcher" "boss-a" \
  "$(HERDR_AGENTS_JSON="$AG_SAME" run_lib boss_resolve_agent "$WF" | sed -n '1p')"

WF2="$TMP/wake-cross-flagged.json"
jq -n '{change:"w",project:"/p",workspace_id:"ws-1",boss:"boss-a",boss_pane:"p-a",boss_workspace:"ws-2",boss_cross_workspace:true}' >"$WF2"
AG_CROSS='[{"name":"boss-a","pane_id":"p-a","workspace_id":"ws-2"}]'
check_eq "wake: flagged cross dispatcher" "boss-a" \
  "$(HERDR_AGENTS_JSON="$AG_CROSS" run_lib boss_resolve_agent "$WF2" | sed -n '1p')"

WF3="$TMP/wake-legacy-cross.json"
jq -n '{change:"w",project:"/p",workspace_id:"ws-1",boss:"boss-a",boss_pane:"p-a"}' >"$WF3"
mkdir -p "$STATE/bosses"
run_lib boss_write_registry "$STATE/bosses/ws-1.json" ws-1 p-ws boss-w >/dev/null
AG_LEGACY='[{"name":"boss-a","pane_id":"p-a","workspace_id":"ws-2"},{"name":"boss-w","pane_id":"p-ws","workspace_id":"ws-1"}]'
check_eq "wake: legacy cross skipped" "boss-w" \
  "$(HERDR_AGENTS_JSON="$AG_LEGACY" run_lib boss_resolve_agent "$WF3" | sed -n '1p')"
check_eq "wake: legacy cross reason" "cross_workspace" \
  "$(HERDR_AGENTS_JSON="$AG_LEGACY" run_lib boss_wake_plan "$WF3" | jq -r '.skipped[0].reason')"

jq -n '{change:"w",project:"/p",workspace_id:"ws-1",boss:"boss-a",boss_pane:"p-a",boss_workspace:"ws-1"}' >"$TMP/wake-legacy-same.json"
check_eq "wake: legacy same workspace" "boss-a" \
  "$(HERDR_AGENTS_JSON='[{"name":"boss-a","pane_id":"p-a","workspace_id":"ws-1"}]' \
    run_lib boss_resolve_agent "$TMP/wake-legacy-same.json" | sed -n '1p')"

jq -n '{change:"w",project:"/p",workspace_id:"ws-1",boss:"boss-a",boss_pane:"p-a"}' >"$TMP/wake-no-safe.json"
check_eq "wake: no safe candidate" "" \
  "$(HERDR_AGENTS_JSON="$AG_CROSS" run_lib boss_resolve_agent "$TMP/wake-no-safe.json")"

jq -n '{change:"w",project:"/p",workspace_id:"ws-1"}' >"$TMP/wake-moved.json"
check_eq "wake: moved registry skipped" "moved" \
  "$(HERDR_AGENTS_JSON='[{"name":"boss-w","pane_id":"p-ws","workspace_id":"ws-9"}]' \
    run_lib boss_wake_plan "$TMP/wake-moved.json" | jq -r '.skipped[0].reason')"

# 22a. Project-scoped wake safety: a same-workspace dispatcher whose recorded
# cwd is unrelated is skipped, an explicit cross-project flag allows it, and a
# legacy state without boss_cwd keeps the workspace-only rule.
P_WAKE="$TMP/project-wake"
make_project "$P_WAKE"
WF_CP="$TMP/wake-cross-project.json"
jq -n --arg p "$P_WAKE" '{change:"w",project:$p,workspace_id:"ws-1",
  boss:"boss-a",boss_pane:"p-a",boss_workspace:"ws-1",
  boss_cwd:"/tmp/other-project",boss_cross_workspace:false,boss_cross_project:false}' >"$WF_CP"
AG_CP='[{"name":"boss-a","pane_id":"p-a","workspace_id":"ws-1","cwd":"/tmp/other-project"}]'
check_eq "wake: cross-project dispatcher skipped" "" \
  "$(HERDR_AGENTS_JSON="$AG_CP" run_lib boss_resolve_agent "$WF_CP")"
check_eq "wake: cross-project reason" "cross_project" \
  "$(HERDR_AGENTS_JSON="$AG_CP" run_lib boss_wake_plan "$WF_CP" | jq -r '.skipped[0].reason')"

jq '.boss_cross_project = true' "$WF_CP" >"$TMP/wake-cross-project-flag.json"
check_eq "wake: flagged cross-project dispatcher" "boss-a" \
  "$(HERDR_AGENTS_JSON="$AG_CP" run_lib boss_resolve_agent "$TMP/wake-cross-project-flag.json" | sed -n '1p')"

# Legacy without boss_cross_project reads as false and without boss_cwd keeps
# the workspace-only rule.
jq -n '{change:"w",project:"/p",workspace_id:"ws-1",boss:"boss-a",boss_pane:"p-a",boss_workspace:"ws-1"}' \
  >"$TMP/wake-legacy-noflag.json"
check_eq "wake: legacy no flag allowed" "boss-a" \
  "$(HERDR_AGENTS_JSON='[{"name":"boss-a","pane_id":"p-a","workspace_id":"ws-1","cwd":"/tmp/other"}]' \
    run_lib boss_resolve_agent "$TMP/wake-legacy-noflag.json" | sed -n '1p')"

# 22b. A workspace boss whose known cwd is unrelated is skipped as
# cross_project; a related cwd keeps it as a candidate.
WF_WS="$TMP/wake-workspace-boss.json"
jq -n --arg p "$P_WAKE" '{change:"w",project:$p,workspace_id:"ws-1"}' >"$WF_WS"
check_eq "wake: workspace boss cross-project reason" "cross_project" \
  "$(HERDR_AGENTS_JSON='[{"name":"boss-w","pane_id":"p-ws","workspace_id":"ws-1","cwd":"/tmp/other-project"}]' \
    run_lib boss_wake_plan "$WF_WS" | jq -r '.skipped[0].reason')"
AG_WS_REL="$(jq -nc --arg p "$P_WAKE" '[{name:"boss-w",pane_id:"p-ws",workspace_id:"ws-1",cwd:$p}]')"
check_eq "wake: workspace boss related cwd" "boss-w" \
  "$(HERDR_AGENTS_JSON="$AG_WS_REL" run_lib boss_resolve_agent "$WF_WS" | sed -n '1p')"

# 23. retarget: default caller, explicit target, unknown apply, and the wake
# order after a retarget.
P="$TMP/project-retarget"
make_project "$P"
jq -n --arg p "$P" '{change:"retarget-me",project:$p,workspace_id:"ws-1",agent:"apply-retarget-me",
  pane_id:"apply-pane",tab_id:"tab",boss:"boss-old",boss_pane:"p-old",
  boss_workspace:"ws-1",boss_cross_workspace:false,waiter_pid:null}' \
  >"$STATE/applies/$(run_lib sha1_hex "$P")-retarget-me.json"
sf="$STATE/applies/$(run_lib sha1_hex "$P")-retarget-me.json"
AG_RET='[{"name":"boss-old","pane_id":"p-old","workspace_id":"ws-1"},{"name":"boss-new","pane_id":"p-boss","workspace_id":"ws-1"}]'
out="$(HERDR_AGENTS_JSON="$AG_RET" run_boss retarget retarget-me --project "$P")"
check_eq "retarget: status" "retargeted" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "retarget: new boss" "boss-new" "$(jq -r '.boss' "$sf")"
check_eq "retarget: new pane" "p-boss" "$(jq -r '.boss_pane' "$sf")"
check_eq "retarget: old target kept in result" "boss-old" "$(printf '%s' "$out" | jq -r '.old.boss')"
check_contains "retarget: event" '"event":"retarget"' \
  "$(cat "$STATE/cycles/$(run_lib sha1_hex "$P")-retarget-me.events.jsonl")"
check_eq "retarget: next wake uses new target" "boss-new" \
  "$(HERDR_AGENTS_JSON="$AG_RET" run_lib boss_resolve_agent "$sf" | sed -n '1p')"

out="$(HERDR_AGENTS_JSON="$AG_RET" HERDR_PANES_JSON="$PANES_OTHER" \
  run_boss retarget retarget-me --project "$P" --to p-other)"
check_eq "retarget: explicit cross flag" "true" "$(jq -r '.boss_cross_workspace' "$sf")"
check_eq "retarget: explicit workspace" "ws-2" "$(jq -r '.boss_workspace' "$sf")"

err="$(HERDR_AGENTS_JSON="$AG_RET" run_boss_fail retarget no-such-apply --project "$P")"
check_contains "retarget: unknown apply" "no_apply" "$err"

# 23a. Retarget is state-only: an explicit target in a free workspace is not
# renamed and creates no registry; the default caller path leaves a pre-existing
# registry byte-for-byte unchanged.
PT="$TMP/project-retarget-free"
make_project "$PT"
RET1="$TMP/retarget-free-state"
mkdir -p "$RET1/applies"
jq -n --arg p "$PT" '{change:"free-target",project:$p,workspace_id:"ws-1",
  agent:"apply-free-target",pane_id:"apply-pane",tab_id:"tab",
  boss:"boss-old",boss_pane:"p-old",boss_workspace:"ws-1",waiter_pid:null}' \
  >"$RET1/applies/$(run_lib sha1_hex "$PT")-free-target.json"
RENAME_LOG="$TMP/rename-free.log"
: >"$RENAME_LOG"
out="$(HERDR_RENAME_LOG="$RENAME_LOG" HERDR_AGENTS_JSON="$AG_RET" HERDR_PANES_JSON="$PANES_OTHER" \
  run_boss_state "$RET1" retarget free-target --project "$PT" --to p-other)"
check_eq "retarget free: status" "retargeted" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "retarget free: new workspace" "ws-2" "$(jq -r '.boss_workspace' "$RET1/applies/$(run_lib sha1_hex "$PT")-free-target.json")"
if [ -f "$RET1/bosses/ws-2.json" ]; then bad "retarget free: created a registry entry"; else ok; fi
check_eq "retarget free: no rename" "" "$(cat "$RENAME_LOG")"

RET2="$TMP/retarget-registry-state"
mkdir -p "$RET2/applies" "$RET2/bosses"
jq -n --arg p "$PT" '{change:"keep-registry",project:$p,workspace_id:"ws-1",
  agent:"apply-keep-registry",pane_id:"apply-pane",tab_id:"tab",
  boss:"boss-old",boss_pane:"p-old",boss_workspace:"ws-1",waiter_pid:null}' \
  >"$RET2/applies/$(run_lib sha1_hex "$PT")-keep-registry.json"
jq -n '{workspace_id:"ws-1",pane_id:"p-ws",agent:"boss-w",claimed_at:"2026-01-01T00:00:00+0000"}' \
  >"$RET2/bosses/ws-1.json"
before="$(cksum "$RET2/bosses/ws-1.json")"
RENAME_LOG2="$TMP/rename-default.log"
: >"$RENAME_LOG2"
out="$(HERDR_RENAME_LOG="$RENAME_LOG2" HERDR_AGENTS_JSON="$AG_RET" \
  run_boss_state "$RET2" retarget keep-registry --project "$PT")"
check_eq "retarget default: status" "retargeted" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "retarget default: dispatcher updated" "boss-new" \
  "$(jq -r '.boss' "$RET2/applies/$(run_lib sha1_hex "$PT")-keep-registry.json")"
check_eq "retarget default: registry unchanged" "$before" "$(cksum "$RET2/bosses/ws-1.json")"
check_eq "retarget default: no rename" "" "$(cat "$RENAME_LOG2")"

# 23b. 'boss claim --as' remains the separate registry repair after a
# state-only retarget.
RET3="$TMP/retarget-claim-state"
mkdir -p "$RET3/applies"
jq -n --arg p "$PT" '{change:"claim-after-retarget",project:$p,workspace_id:"ws-1",
  agent:"apply-claim-after-retarget",pane_id:"apply-pane",tab_id:"tab",
  boss:"boss-old",boss_pane:"p-old",boss_workspace:"ws-1",waiter_pid:null}' \
  >"$RET3/applies/$(run_lib sha1_hex "$PT")-claim-after-retarget.json"
PANES_CLAIM='[{"pane_id":"p-claim3","workspace_id":"ws-3","cwd":"/tmp/claim3"}]'
AGENTS_CLAIM='[{"name":"boss-claim3","pane_id":"p-claim3","workspace_id":"ws-3","cwd":"/tmp/claim3"}]'
out="$(HERDR_AGENTS_JSON="$AGENTS_CLAIM" HERDR_PANES_JSON="$PANES_CLAIM" \
  run_boss_state "$RET3" retarget claim-after-retarget --project "$PT" --to p-claim3)"
check_eq "retarget claim: state target" "boss-claim3" \
  "$(jq -r '.boss' "$RET3/applies/$(run_lib sha1_hex "$PT")-claim-after-retarget.json")"
if [ -f "$RET3/bosses/ws-3.json" ]; then bad "retarget claim: retarget wrote registry"; else ok; fi
out="$(HERDR_AGENTS_JSON="$AGENTS_CLAIM" HERDR_PANES_JSON="$PANES_CLAIM" \
  run_boss_state "$RET3" claim --as p-claim3 --name boss-claim3)"
check_eq "claim repair: status" "claimed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "claim repair: registry pane" "p-claim3" "$(jq -r '.pane_id' "$RET3/bosses/ws-3.json")"

# 23c. A cross-project retarget records the flag and the next wake still uses
# the target; a same-project retarget records false.
RET4="$TMP/retarget-project-state"
mkdir -p "$RET4/applies"
jq -n --arg p "$PT" '{change:"cross-project-retarget",project:$p,workspace_id:"ws-1",
  agent:"apply-cross-project-retarget",pane_id:"apply-pane",tab_id:"tab",
  boss:"boss-old",boss_pane:"p-old",boss_workspace:"ws-1",waiter_pid:null}' \
  >"$RET4/applies/$(run_lib sha1_hex "$PT")-cross-project-retarget.json"
P_OTHER="$TMP/project-other"
make_project "$P_OTHER"
PANES_PROJ="$(jq -nc --arg a "$PT" --arg b "$P_OTHER" '[
  {pane_id:"p-proj",workspace_id:"ws-1",cwd:$a},
  {pane_id:"p-otherproj",workspace_id:"ws-1",cwd:$b}]')"
AGENTS_PROJ="$(jq -nc --arg a "$PT" --arg b "$P_OTHER" '[
  {name:"boss-proj",pane_id:"p-proj",workspace_id:"ws-1",cwd:$a},
  {name:"boss-otherproj",pane_id:"p-otherproj",workspace_id:"ws-1",cwd:$b}]')"
out="$(HERDR_AGENTS_JSON="$AGENTS_PROJ" HERDR_PANES_JSON="$PANES_PROJ" \
  run_boss_state "$RET4" retarget cross-project-retarget --project "$PT" --to p-proj)"
check_eq "retarget project: same flag" "false" \
  "$(jq -r '.boss_cross_project' "$RET4/applies/$(run_lib sha1_hex "$PT")-cross-project-retarget.json")"
out="$(HERDR_AGENTS_JSON="$AGENTS_PROJ" HERDR_PANES_JSON="$PANES_PROJ" \
  run_boss_state "$RET4" retarget cross-project-retarget --project "$PT" --to p-otherproj)"
check_eq "retarget project: cross flag" "true" "$(jq -r '.boss_cross_project' \
  "$RET4/applies/$(run_lib sha1_hex "$PT")-cross-project-retarget.json")"
check_eq "retarget project: result flag" "true" "$(printf '%s' "$out" | jq -r '.boss_cross_project')"
check_eq "retarget project: result new flag" "true" "$(printf '%s' "$out" | jq -r '.new.boss_cross_project')"
check_eq "retarget project: next wake uses target" "boss-otherproj" \
  "$(HERDR_AGENTS_JSON="$AGENTS_PROJ" run_lib boss_resolve_agent \
    "$RET4/applies/$(run_lib sha1_hex "$PT")-cross-project-retarget.json" | sed -n '1p')"

check_eq "retarget wrapper count" "20" "$(ls "$ROOT/commands/opencode"/boss-*.md | wc -l | tr -d ' ')"
check_eq "retarget claude wrapper count" "20" "$(ls "$ROOT/commands/claude/boss"/*.md | wc -l | tr -d ' ')"
help_out="$(run_boss_fail --help)"
check_contains "retarget: help" "boss retarget" "$help_out"

# 24. Wake visibility: next target and the last wake in status JSON/text.
# Point the apply back at the same-workspace caller before inspecting its plan.
HERDR_AGENTS_JSON="$AG_RET" run_boss retarget retarget-me --project "$P" >/dev/null
ev="$(run_lib events_file_for "$P" retarget-me)"
run_lib boss_record_wake_event "$ev" retarget-me "$P" boss-old sleeper >/dev/null
out="$(HERDR_AGENTS_JSON="$AG_RET" run_boss status retarget-me --project "$P" --json)"
check_eq "status: next wake source" "dispatcher" "$(printf '%s' "$out" | jq -r '.wake_target.source')"
check_eq "status: last wake event" "wake" "$(printf '%s' "$out" | jq -r '.last_wake.event')"
check_eq "status: last wake target" "boss-old" "$(printf '%s' "$out" | jq -r '.last_wake.target')"
txt="$(HERDR_AGENTS_JSON="$AG_RET" run_boss status retarget-me --project "$P" 2>/dev/null)"
check_contains "status: text next wake" "wake next:" "$txt"
check_contains "status: text last wake" "last wake: boss-old" "$txt"

# 24a. Review defines the same wake block as status and completes in text mode
# without an unbound variable.
P="$TMP/project-review-text"
make_project "$P"
make_change "$P" review-text '- [ ] 1.1 Code.'
jq -n --arg p "$P" '{change:"review-text",project:$p,workspace_id:"ws-1",
  agent:"apply-review-text",pane_id:"apply-pane",tab_id:"tab",
  boss:"boss-rev",boss_pane:"p-rev",boss_workspace:"ws-1",boss_cwd:$p,waiter_pid:null}' \
  >"$STATE/applies/$(run_lib sha1_hex "$P")-review-text.json"
AG_REV="$(jq -nc --arg p "$P" '[{name:"boss-rev",pane_id:"p-rev",workspace_id:"ws-1",cwd:$p}]')"
ev_rev="$(run_lib events_file_for "$P" review-text)"
HERDR_AGENTS_JSON="$AG_REV" run_lib boss_record_wake_event "$ev_rev" review-text "$P" boss-rev sleeper >/dev/null
if txt="$(HERDR_AGENTS_JSON="$AG_REV" run_boss review review-text --project "$P" 2>&1)"; then
  ok
else
  bad "review text: non-zero exit"
fi
check_contains "review text: wake next" "wake next:" "$txt"
check_contains "review text: wake target" "boss-rev" "$txt"
check_contains "review text: last wake" "last wake: boss-rev" "$txt"
check_not_contains "review text: no unbound variable" "unbound variable" "$txt"
check_eq "review text: no test run" "not_run" \
  "$(HERDR_AGENTS_JSON="$AG_REV" run_boss review review-text --project "$P" --json | jq -r '.quality.tests.result')"

review_json="$(HERDR_AGENTS_JSON="$AG_REV" run_boss review review-text --project "$P" --json)"
status_json="$(HERDR_AGENTS_JSON="$AG_REV" run_boss status review-text --project "$P" --json)"
check_eq "review json: wake fields match status" \
  "$(printf '%s' "$status_json" | jq -c '{wake_plan,wake_target,last_wake}')" \
  "$(printf '%s' "$review_json" | jq -c '{wake_plan,wake_target,last_wake}')"
check_eq "review json: events file" "$ev_rev" "$(printf '%s' "$review_json" | jq -r '.events_file')"

P="$TMP/project-skip-status"
make_project "$P"
jq -n --arg p "$P" '{change:"skip-me",project:$p,workspace_id:"ws-1",agent:"apply-skip-me",
  pane_id:"apply-pane",tab_id:"tab",boss:"boss-old",boss_pane:"p-old",boss_workspace:"ws-2",
  waiter_pid:null}' >"$STATE/applies/$(run_lib sha1_hex "$P")-skip-me.json"
out="$(HERDR_AGENTS_JSON='[{"name":"boss-old","pane_id":"p-old","workspace_id":"ws-2"}]' \
  run_boss status skip-me --project "$P" --json)"
check_eq "status: no safe target" "null" "$(printf '%s' "$out" | jq -c '.wake_target')"
check_eq "status: skipped reason" "cross_workspace" "$(printf '%s' "$out" | jq -r '.wake_plan.skipped[0].reason')"
txt="$(HERDR_AGENTS_JSON='[{"name":"boss-old","pane_id":"p-old","workspace_id":"ws-2"}]' \
  run_boss status skip-me --project "$P" 2>/dev/null)"
check_contains "status: text skipped" "wake skipped: boss-old (dispatcher, reason: cross_workspace)" "$txt"

ev2="$(run_lib events_file_for "$P" skip-me)"
run_lib boss_record_wake_failed_event "$ev2" skip-me "$P" idle "no_candidate" \
  '{"candidates":[],"skipped":[{"target":"boss-old","source":"dispatcher","reason":"cross_workspace"}]}' >/dev/null
out="$(HERDR_AGENTS_JSON='[]' run_boss status skip-me --project "$P" --json)"
check_eq "status: failed wake event" "wake_failed" "$(printf '%s' "$out" | jq -r '.last_wake.event')"
check_eq "status: failed wake reason" "no_candidate" "$(printf '%s' "$out" | jq -r '.last_wake.reason')"
check_eq "status: failed wake skipped" "cross_workspace" "$(printf '%s' "$out" | jq -r '.last_wake.skipped[0].reason')"

# 25. A failed wake keeps the durable inbox item.
inbox_state="$TMP/inbox-state.json"
jq -n --arg p "$TMP/project-inbox" '{change:"inbox-change",project:$p,workspace_id:"ws-1"}' >"$inbox_state"
id="$(run_lib inbox_write "$inbox_state" lost)"
if [ -n "$id" ] && [ -f "$STATE/inbox/$id" ]; then ok; else bad "inbox: item was not written"; fi
run_lib boss_record_wake_failed_event "$(run_lib events_file_for "$TMP/project-inbox" inbox-change)" \
  inbox-change "$TMP/project-inbox" lost "no_candidate" '{"candidates":[],"skipped":[]}' >/dev/null
check_eq "inbox: survives failed wake" "1" \
  "$(run_lib inbox_count "$TMP/project-inbox" inbox-change)"

# 26. Doctor: registry, wake target and caller identity checks.
DOC="$TMP/doctor-state"
mkdir -p "$DOC/bosses" "$DOC/applies"
P="$TMP/project-doctor"
make_project "$P"
make_change "$P" doc-change '- [ ] 1.1 Code.'
jq -n '{workspace_id:"ws-1",pane_id:"p-dead",agent:"boss-ws-1"}' >"$DOC/bosses/ws-1.json"
doctor="$(HERDR_AGENTS_JSON='[]' run_boss_state "$DOC" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor: dead registry" "warn" "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_registry") | .status')"
doctor="$(HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-dead","workspace_id":"ws-1"}]' \
  HERDR_PANES_JSON="$PANES_MATCH" run_boss_state "$DOC" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor: live registry" "ok" "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_registry") | .status')"

jq -n --arg p "$P" '{change:"doc-change",project:$p,workspace_id:"ws-1",agent:"apply-doc-change",
  pane_id:"apply-pane",tab_id:"tab",boss:"boss-old",boss_pane:"p-old",boss_workspace:"ws-2",
  waiter_pid:null}' >"$DOC/applies/$(run_lib sha1_hex "$P")-doc-change.json"
AG_DOC='[{"name":"boss-old","pane_id":"p-old","workspace_id":"ws-2"}]'
doctor="$(HERDR_AGENTS_JSON="$AG_DOC" HERDR_PANES_JSON="$PANES_MATCH" \
  run_boss_state "$DOC" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor: unsafe dispatcher" "warn" "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="wake_target") | .status')"
check_contains "doctor: retarget hint" "boss retarget" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="wake_target") | .hint')"

jq '.boss_workspace = "ws-1"' "$DOC/applies/$(run_lib sha1_hex "$P")-doc-change.json" \
  >"$DOC/applies/tmp.json" && mv "$DOC/applies/tmp.json" "$DOC/applies/$(run_lib sha1_hex "$P")-doc-change.json"
doctor="$(HERDR_AGENTS_JSON='[{"name":"boss-old","pane_id":"p-old","workspace_id":"ws-1"}]' \
  HERDR_PANES_JSON="$PANES_MATCH" run_boss_state "$DOC" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor: healthy dispatcher" "ok" "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="wake_target") | .status')"

PANES_STALE="$(jq -nc '[{pane_id:"p-boss",workspace_id:"ws-1",cwd:"/elsewhere"}]')"
doctor="$(HERDR_PANES_JSON="$PANES_STALE" run_boss_state "$DOC" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor: stale caller warns" "warn" "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="caller_identity") | .status')"
doctor="$(HERDR_PANES_JSON="$PANES_MATCH" run_boss_state "$DOC" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor: correct caller ok" "ok" "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="caller_identity") | .status')"

# 26b. Every write command parses --as with a pane and an agent name.
for cmd in "claim" "dispatch" "mission next" "retrigger" "resume" "park" "finish" "answer"; do
  case "$cmd" in
    "mission next") args="mission next v1 --project $TMP/project-doctor --help" ;;
    *) args="$cmd --help" ;;
  esac
  out="$(run_boss_fail $args --as p-alpha)"
  check_not_contains "--as pane accepted: $cmd" "unknown option: --as" "$out"
  check_contains "--as in help: $cmd" "--as" "$out"
  out="$(run_boss_fail $args --as boss-wc)"
  check_not_contains "--as agent accepted: $cmd" "unknown option: --as" "$out"
done

# 26c. Status names the workspace-boss fallback when the dispatcher is dead.
P="$TMP/project-ws-boss"
make_project "$P"
jq -n --arg p "$P" '{change:"ws-boss-change",project:$p,workspace_id:"ws-1",
  agent:"apply-ws-boss-change",pane_id:"apply-pane",tab_id:"tab",
  boss:"boss-dead",boss_pane:"p-dead",boss_workspace:"ws-1",waiter_pid:null}'   >"$STATE/applies/$(run_lib sha1_hex "$P")-ws-boss-change.json"
run_lib boss_write_registry "$STATE/bosses/ws-1.json" ws-1 p-ws boss-ws-1 >/dev/null
out="$(HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-ws","workspace_id":"ws-1"}]'   run_boss status ws-boss-change --project "$P" --json)"
check_eq "status: workspace-boss fallback source" "workspace_boss" "$(printf '%s' "$out" | jq -r '.wake_target.source')"
check_eq "status: workspace-boss fallback target" "boss-ws-1" "$(printf '%s' "$out" | jq -r '.wake_target.target')"

# 27. Documentation and skill describe the verified identity and wake rules.
skill="$(cat "$ROOT/vision/SKILL.md")"
readme="$(cat "$ROOT/README.md")"
check_contains "skill: caller mismatch" "caller_pane_mismatch" "$skill"
check_contains "skill: --as" "--as" "$skill"
check_contains "skill: retarget" "boss retarget" "$skill"
check_contains "skill: wake order" "dispatcher -> workspace boss" "$skill"
check_contains "skill: state-only retarget" "state-only" "$skill"
check_contains "skill: cross-project skip" "cross_project" "$skill"
check_contains "skill: claim force" "--force" "$skill"
check_contains "skill: renamed status" "renamed" "$skill"
check_contains "skill: legacy wrong-project cwd" "belongs to another project" "$skill"
check_contains "readme: caller mismatch" "caller_pane_mismatch" "$readme"
check_contains "readme: --as" "--as" "$readme"
check_contains "readme: retarget" "boss retarget" "$readme"
check_contains "readme: cross flag" "boss_cross_workspace" "$readme"
check_contains "readme: cross-project flag" "boss_cross_project" "$readme"
check_contains "readme: state-only retarget" "state-only" "$readme"
check_contains "readme: claim repair" "boss claim --as" "$readme"
check_contains "readme: claim force" "--force" "$readme"
check_contains "readme: renamed status" "renamed" "$readme"
check_contains "readme: legacy behavior" "fail-closed" "$readme"
check_contains "readme: legacy unrelated cwd" "unrelated to the apply project" "$readme"

# ------------------------------------------------- OpenCode V1/V2 tests ---

# 28. Version detection: V2, V1 and an unparsable version that warns and keeps
# the legacy path.
check_eq "opencode version: v2" "2" \
  "$(OPENCODE_STUB_VERSION='opencode v2.1.1' run_lib opencode_major_version)"
check_eq "opencode version: v1" "1" \
  "$(OPENCODE_STUB_VERSION='opencode v1.18.4' run_lib opencode_major_version)"
check_eq "opencode version: unknown" "unknown" \
  "$(OPENCODE_STUB_VERSION='opencode not-a-version' run_lib opencode_major_version 2>/dev/null)"
# The runtime logs to BOSS_LOG_FILE (the harness sets it), so the warning is
# asserted on the log, not on stderr.
: >"$TMP/boss.log"
OPENCODE_STUB_VERSION='opencode not-a-version' run_lib opencode_major_version >/dev/null 2>&1
check_contains "opencode version: unknown warns" "cannot determine the OpenCode major version" "$(cat "$TMP/boss.log")"

# 29. Runner defaults: V2 adds --auto and no inline env; V1 keeps the inline
# default. Explicit args and env always win (the five precedence cases).
V2_RUNNER='{"kind":"opencode","args":[]}'
V1_RUNNER='{"kind":"opencode","args":[]}'
check_eq "runner v2: auto args" "--auto" \
  "$(OPENCODE_STUB_VERSION='opencode v2.1.1' run_lib runner_args_of "$V2_RUNNER")"
check_eq "runner v2: no inline env" "" \
  "$(OPENCODE_STUB_VERSION='opencode v2.1.1' run_lib runner_env_of "$V2_RUNNER")"
check_eq "runner v1: no extra args" "" \
  "$(OPENCODE_STUB_VERSION='opencode v1.18.4' run_lib runner_args_of "$V1_RUNNER")"
check_eq "runner v1: inline env" 'OPENCODE_CONFIG_CONTENT={"permission":"allow"}' \
  "$(OPENCODE_STUB_VERSION='opencode v1.18.4' run_lib runner_env_of "$V1_RUNNER")"
check_eq "runner explicit args win on v2" "--standalone" \
  "$(OPENCODE_STUB_VERSION='opencode v2.1.1' \
    run_lib runner_args_of '{"kind":"opencode","args":["--standalone"]}')"
check_eq "runner explicit env wins on v2" "FOO=bar" \
  "$(OPENCODE_STUB_VERSION='opencode v2.1.1' \
    run_lib runner_env_of '{"kind":"opencode","args":[],"env":["FOO=bar"]}')"
check_eq "runner unknown version: no auto" "" \
  "$(OPENCODE_STUB_VERSION='broken' run_lib runner_args_of "$V2_RUNNER" 2>/dev/null)"
check_eq "runner unknown version: inline fallback" 'OPENCODE_CONFIG_CONTENT={"permission":"allow"}' \
  "$(OPENCODE_STUB_VERSION='broken' run_lib runner_env_of "$V2_RUNNER" 2>/dev/null)"
check_eq "runner mode: v2" '{"opencode_version":2,"permission_mode":"auto"}' \
  "$(OPENCODE_STUB_VERSION='opencode v2.1.1' run_lib runner_mode_of "$V2_RUNNER" | jq -c .)"
check_eq "runner mode: v1" '{"opencode_version":1,"permission_mode":"inline"}' \
  "$(OPENCODE_STUB_VERSION='opencode v1.18.4' run_lib runner_mode_of "$V1_RUNNER" | jq -c .)"
check_eq "runner mode: non-opencode" '{"opencode_version":null,"permission_mode":null}' \
  "$(run_lib runner_mode_of '{"kind":"claude","args":[]}')"

# 30. Effective-permission probe: debug config, API fallback, broad deny,
# narrow deny and both queries unavailable.
allow_cfg='[{"type":"document","info":{"permissions":[{"action":"*","resource":"*","effect":"allow"}]}}]'
deny_cfg='[{"type":"document","info":{"permissions":[{"action":"*","resource":"*","effect":"deny"}]}}]'
narrow_cfg='[{"type":"document","info":{"permissions":[{"action":"shell","resource":"git status","effect":"deny"}]}}]'
out="$(OPENCODE_STUB_DEBUG_CONFIG="$allow_cfg" run_lib opencode_permission_probe)"
check_eq "probe: allow" "ok" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "probe: debug source" "debug_config" "$(printf '%s' "$out" | jq -r '.source')"
out="$(OPENCODE_STUB_DEBUG_CONFIG="$deny_cfg" run_lib opencode_permission_probe)"
check_eq "probe: broad deny" "deny" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "probe: names shell" "shell" "$(printf '%s' "$out" | jq -r '.denied | join(",")')"
out="$(OPENCODE_STUB_DEBUG_CONFIG="$narrow_cfg" run_lib opencode_permission_probe)"
check_eq "probe: narrow deny ignored" "ok" "$(printf '%s' "$out" | jq -r '.status')"
out="$(OPENCODE_STUB_DEBUG_CONFIG='{"permissions":[{"action":"external_directory","resource":"*","effect":"deny"}]}' \
  run_lib opencode_permission_probe)"
check_eq "probe: object shape deny" "deny" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "probe: external directory" "external_directory" \
  "$(printf '%s' "$out" | jq -r '.denied | join(",")')"
out="$(OPENCODE_STUB_DEBUG_FAIL=1 OPENCODE_STUB_API_CONFIG="$allow_cfg" \
  run_lib opencode_permission_probe)"
check_eq "probe: api fallback" "api_config" "$(printf '%s' "$out" | jq -r '.source')"
out="$(OPENCODE_STUB_DEBUG_FAIL=1 OPENCODE_STUB_API_FAIL=1 run_lib opencode_permission_probe)"
check_eq "probe: unavailable" "unavailable" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "probe: names failed query" "opencode debug config" \
  "$(printf '%s' "$out" | jq -r '.message')"

# 31. Dispatch and session carry the mode, and the V2 tab gets no inline
# allow-all while the agent start gets --auto.
PV2="$TMP/project-opencode-v2"
make_project "$PV2"
make_change "$PV2" v2-dispatch '- [ ] 1.1 Code.'
V2S="$TMP/opencode-v2-state"
V2_START="$TMP/opencode-v2-start.log"
V2_TAB="$TMP/opencode-v2-tab.log"
out="$(cd "$PV2" && OPENCODE_STUB_VERSION='opencode v2.1.1' \
  HERDR_AGENT_START_LOG="$V2_START" HERDR_TAB_CREATE_LOG="$V2_TAB" \
  run_boss_state "$V2S" dispatch v2-dispatch --project "$PV2")"
sf="$V2S/applies/$(run_lib sha1_hex "$PV2")-v2-dispatch.json"
check_eq "dispatch v2: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "dispatch v2: result version" "2" "$(printf '%s' "$out" | jq -r '.opencode_version')"
check_eq "dispatch v2: result mode" "auto" "$(printf '%s' "$out" | jq -r '.permission_mode')"
check_eq "dispatch v2: state version" "2" "$(jq -r '.opencode_version' "$sf")"
check_eq "dispatch v2: state mode" "auto" "$(jq -r '.permission_mode' "$sf")"
check_contains "dispatch v2: runner gets --auto" "--auto" "$(cat "$V2_START")"
check_not_contains "dispatch v2: no inline env" "OPENCODE_CONFIG_CONTENT" "$(cat "$V2_TAB")"

out="$(cd "$PV2" && OPENCODE_STUB_VERSION='opencode v2.1.1' \
  HERDR_AGENT_START_LOG="$TMP/session-start.log" HERDR_TAB_CREATE_LOG="$TMP/session-tab.log" \
  run_boss_state "$TMP/opencode-session-state" session --project "$PV2")"
check_eq "session v2: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "session v2: version" "2" "$(printf '%s' "$out" | jq -r '.opencode_version')"
check_eq "session v2: mode" "auto" "$(printf '%s' "$out" | jq -r '.permission_mode')"
check_contains "session v2: runner gets --auto" "--auto" "$(cat "$TMP/session-start.log")"
check_not_contains "session v2: no inline env" "OPENCODE_CONFIG_CONTENT" "$(cat "$TMP/session-tab.log")"

# A fresh generated config describes both runner modes without rewriting an
# existing file.
GEN="$TMP/generated-boss.toml"
rm -f "$GEN"
BOSS_CONFIG="$GEN" run_boss_fail_state "$TMP/generated-state" doctor --help >/dev/null 2>&1 || true
check_contains "generated config: --auto" "--auto" "$(cat "$GEN")"
check_contains "generated config: V1 fallback" "OpenCode V1" "$(cat "$GEN")"
check_contains "generated config: apply role" "[roles]" "$(cat "$GEN")"
check_contains "generated config: deepseek apply" 'apply = "opencode-deepseek"' "$(cat "$GEN")"
check_contains "generated config: deepseek runner" "[runners.opencode-deepseek]" "$(cat "$GEN")"

# 32. V1 dispatch keeps the inline environment and gets no --auto.
P="$TMP/project-opencode-v1"
make_project "$P"
make_change "$P" v1-dispatch '- [ ] 1.1 Code.'
V1S="$TMP/opencode-v1-state"
V1_START="$TMP/opencode-v1-start.log"
V1_TAB="$TMP/opencode-v1-tab.log"
out="$(cd "$P" && OPENCODE_STUB_VERSION='opencode v1.18.4' \
  HERDR_AGENT_START_LOG="$V1_START" HERDR_TAB_CREATE_LOG="$V1_TAB" \
  run_boss_state "$V1S" dispatch v1-dispatch --project "$P")"
sf="$V1S/applies/$(run_lib sha1_hex "$P")-v1-dispatch.json"
check_eq "dispatch v1: result version" "1" "$(printf '%s' "$out" | jq -r '.opencode_version')"
check_eq "dispatch v1: result mode" "inline" "$(printf '%s' "$out" | jq -r '.permission_mode')"
check_eq "dispatch v1: state mode" "inline" "$(jq -r '.permission_mode' "$sf")"
check_not_contains "dispatch v1: no --auto" "--auto" "$(cat "$V1_START")"
check_contains "dispatch v1: inline env" 'OPENCODE_CONFIG_CONTENT={"permission":"allow"}' "$(cat "$V1_TAB")"

# An explicit args/env runner is passed exactly as configured on V2.
P="$TMP/project-opencode-explicit"
make_project "$P"
make_change "$P" explicit-runner '- [ ] 1.1 Code.'
VCONF="$TMP/explicit.toml"
cat >"$VCONF" <<'EOF'
default = "opencode"

[runners.opencode]
kind = "opencode"
args = ["--standalone"]
env = ["FOO=bar"]
apply = "/opsx-apply {change}"
EOF
EX_START="$TMP/opencode-explicit-start.log"
EX_TAB="$TMP/opencode-explicit-tab.log"
out="$(cd "$P" && BOSS_CONFIG="$VCONF" OPENCODE_STUB_VERSION='opencode v2.1.1' \
  HERDR_AGENT_START_LOG="$EX_START" HERDR_TAB_CREATE_LOG="$EX_TAB" \
  run_boss_state "$TMP/opencode-explicit-state" dispatch explicit-runner --project "$P")"
check_eq "dispatch explicit: mode auto" "auto" "$(printf '%s' "$out" | jq -r '.permission_mode')"
check_contains "dispatch explicit: args win" "--standalone" "$(cat "$EX_START")"
check_not_contains "dispatch explicit: no auto duplicate" "--auto" "$(cat "$EX_START")"
check_contains "dispatch explicit: env wins" "--env FOO=bar" "$(cat "$EX_TAB")"
check_not_contains "dispatch explicit: no inline env" "OPENCODE_CONFIG_CONTENT" "$(cat "$EX_TAB")"

# 33. Status shows the mode in JSON and text for a V2 apply.
out="$(HERDR_AGENTS_JSON='[]' run_boss_state "$V2S" status v2-dispatch --project "$PV2" --json)"
check_eq "status v2: version" "2" "$(printf '%s' "$out" | jq -r '.opencode_version')"
check_eq "status v2: mode" "auto" "$(printf '%s' "$out" | jq -r '.permission_mode')"
txt="$(HERDR_AGENTS_JSON='[]' run_boss_state "$V2S" status v2-dispatch --project "$PV2" 2>/dev/null)"
check_contains "status v2: text mode" "permission auto" "$txt"

# 34. Doctor: V2 effective config allow, broad deny, unavailable and the
# runner --auto check; V1 keeps the tab-environment check.
D2="$TMP/doctor-opencode-state"
doctor="$(OPENCODE_STUB_VERSION='opencode v2.1.1' OPENCODE_STUB_DEBUG_CONFIG="$allow_cfg" \
  run_boss_state "$D2" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor v2: allow ok" "ok" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_permission") | .status')"
doctor="$(OPENCODE_STUB_VERSION='opencode v2.1.1' OPENCODE_STUB_DEBUG_CONFIG="$deny_cfg" \
  run_boss_state "$D2" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor v2: broad deny warns" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_permission") | .status')"
check_contains "doctor v2: deny hint" "broad deny" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_permission") | .hint')"
doctor="$(OPENCODE_STUB_VERSION='opencode v2.1.1' OPENCODE_STUB_DEBUG_FAIL=1 OPENCODE_STUB_API_FAIL=1 \
  run_boss_state "$D2" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor v2: unavailable warns" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_permission") | .status')"
check_contains "doctor v2: unavailable names query" "opencode debug config" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_permission") | .hint')"
doctor="$(OPENCODE_STUB_VERSION='opencode v2.1.1' run_boss_state "$D2" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor v2: default args get auto" "ok" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="opencode_runner_args") | .status')"
doctor="$(BOSS_CONFIG="$VCONF" OPENCODE_STUB_VERSION='opencode v2.1.1' \
  run_boss_state "$D2" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor v2: explicit args without auto warns" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="opencode_runner_args") | .status')"
# A multi-runner config must not hide the opencode runner: kinds is a
# newline-separated list, so both the permission probe and the --auto check
# must still run when claude is configured alongside opencode.
MULTI="$TMP/multi-runner.toml"
cat >"$MULTI" <<'EOF'
default = "opencode"

[runners.claude]
kind = "claude"
args = ["--permission-mode", "bypassPermissions"]
apply = "/opsx:apply {change}"

[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
doctor="$(BOSS_CONFIG="$MULTI" OPENCODE_STUB_VERSION='opencode v2.1.1' \
  OPENCODE_STUB_DEBUG_CONFIG="$deny_cfg" \
  run_boss_state "$D2" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor multi-runner: permission probe runs" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_permission") | .status')"
check_contains "doctor multi-runner: deny is named" "broad deny" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_permission") | .hint')"
check_eq "doctor multi-runner: args check runs" "ok" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="opencode_runner_args") | .status')"

# The effective-config probe must run in the target project, not in the
# caller's cwd. The stub records the cwd of every 'opencode debug config'.
CWDL="$TMP/opencode-cwd.log"
: >"$CWDL"
doctor="$(cd "$TMP" && OPENCODE_STUB_VERSION='opencode v2.1.1' \
  OPENCODE_STUB_CWD_LOG="$CWDL" OPENCODE_STUB_DEBUG_CONFIG="$allow_cfg" \
  run_boss_state "$D2" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor project cwd: probe status" "ok" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_permission") | .status')"
check_eq "doctor project cwd: probe runs in project" "debug:$P" "$(cat "$CWDL")"

doctor="$(OPENCODE_STUB_VERSION='opencode v1.18.4' OPENCODE_CONFIG_CONTENT='{"permission":"allow"}' \
  run_boss_state "$D2" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor v1: env allow ok" "ok" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_permission") | .status')"
doctor="$(OPENCODE_STUB_VERSION='opencode v1.18.4' OPENCODE_CONFIG_CONTENT="" \
  run_boss_state "$D2" doctor --project "$P" --json 2>/dev/null)"
check_eq "doctor v1: missing env warns" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_permission") | .status')"

# 35. The installer verifies the Herdr opencode and codex integrations in a
# temporary HOME: current succeeds, stale fails with the update hint, Claude is
# unchanged.
IH="$TMP/install-home"
IH2="$TMP/install-claude-home"
SH="$TMP/install-stale-home"
SX="$TMP/install-stale-codex-home"
mkdir -p "$IH" "$IH2" "$SH" "$SX"
IHLOG="$TMP/install-integration.log"; : >"$IHLOG"
if out="$(HOME="$IH" PATH="$BIN:$PATH" HERDR_INTEGRATION_INSTALL_LOG="$IHLOG" \
  HERDR_INTEGRATION_STATUS=$'opencode: current (v13)\nclaude: current (v11)\ncodex: current (v1)' \
  bash "$ROOT/install.sh" 2>&1)"; then ok; else bad "installer current: non-zero exit: $out"; fi
check_contains "installer current: opencode ready" "Herdr integration ready for opencode" "$out"
check_contains "installer current: claude ready" "Herdr integration ready for claude" "$out"
check_contains "installer current: codex ready" "Herdr integration ready for codex" "$out"
check_contains "installer current: codex install invoked" "codex" "$(cat "$IHLOG")"
check_eq "installer current: skill copied" "vision" \
  "$(basename "$(dirname "$IH/.config/opencode/skills/vision/SKILL.md")")"
if [ -x "$IH/.local/bin/boss" ] && [ ! -L "$IH/.local/bin/boss" ]; then
  ok
else
  bad "installer current: boss runtime missing or a symlink"
fi
if [ -z "$(find "$IH/.config/opencode/skills/vision" "$IH/.local/bin" -type l -print -quit 2>/dev/null)" ]; then
  ok
else
  bad "installer current: installed a symlink"
fi
if out="$(HOME="$IH2" PATH="$BIN:$PATH" \
  HERDR_INTEGRATION_STATUS=$'opencode: current (v13)\nclaude: stale (v1)\ncodex: current (v1)' \
  bash "$ROOT/install.sh" 2>&1)"; then ok; else bad "installer claude path: non-zero exit"; fi
check_contains "installer claude path: still ready" "Herdr integration ready for claude" "$out"
check_contains "installer claude path: codex still ready" "Herdr integration ready for codex" "$out"
if out="$(HOME="$SH" PATH="$BIN:$PATH" HERDR_INTEGRATION_STATUS=$'opencode: stale (v11)\nclaude: current (v11)\ncodex: current (v1)' \
  bash "$ROOT/install.sh" 2>&1)"; then
  bad "installer stale: unexpectedly succeeded"
else
  ok
fi
check_contains "installer stale: names v13" "v13" "$out"
check_not_contains "installer stale: no opencode ready" "Herdr integration ready for opencode" "$out"
if out="$(HOME="$SX" PATH="$BIN:$PATH" HERDR_INTEGRATION_STATUS=$'opencode: current (v13)\nclaude: current (v11)\ncodex: stale (v1)' \
  bash "$ROOT/install.sh" 2>&1)"; then
  bad "installer stale codex: unexpectedly succeeded"
else
  ok
fi
check_contains "installer stale codex: names codex" "codex integration is not current" "$out"
check_contains "installer stale codex: names update hint" "herdr integration install codex" "$out"
check_not_contains "installer stale codex: no codex ready" "Herdr integration ready for codex" "$out"

# 36. Documentation names the V1/V2 behavior and the migration knobs.
skill="$(cat "$ROOT/vision/SKILL.md")"
readme="$(cat "$ROOT/README.md")"
for doc in "$readme" "$skill"; do
  check_contains "docs: shared background server" "shared background server" "$doc"
  check_contains "docs: --auto" "--auto" "$doc"
  check_contains "docs: V1 fallback" "V1" "$doc"
  check_contains "docs: effective config" "opencode debug config" "$doc"
  check_contains "docs: herdr integration status" "herdr integration status" "$doc"
  check_contains "docs: integration v13" "v13" "$doc"
done
check_contains "readme: args = [] migration" "args = []" "$readme"
check_contains "readme: standalone opt-in" "--standalone" "$readme"
check_contains "skill: no V2 tab env advice" "OPENCODE_CONFIG_CONTENT" "$skill"

# 37. Per-change mission runners: parsing, status, selection, default,
# unknown runner, resume and retrigger preservation, and doctor.
RCONF="$TMP/runner.toml"
cat >"$RCONF" <<'EOF'
default = "opencode"

[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"

[runners.claude-opus]
kind = "claude"
args = ["--model", "opus", "--permission-mode", "auto"]
apply = "/opsx:apply {change}"
EOF
P="$TMP/project-runner"
make_project "$P"
make_change "$P" research '- [ ] 1.1 Research.'
make_change "$P" coding '- [ ] 1.1 Code.'
make_change "$P" plain '- [ ] 1.1 Code.'
make_mission "$P" v1 $'- research (runner: claude-opus)\n- coding (after: research; human-ok: research; runner: opencode)\n- plain'
status="$(BOSS_CONFIG="$RCONF" run_boss_state "$TMP/runner-status-state" mission status v1 --project "$P")"
check_eq "runner status: research runner" "claude-opus" \
  "$(printf '%s' "$status" | jq -r '.changes[] | select(.change=="research") | .runner')"
check_eq "runner status: coding runner" "opencode" \
  "$(printf '%s' "$status" | jq -r '.changes[] | select(.change=="coding") | .runner')"
check_eq "runner status: plain default" "opencode" \
  "$(printf '%s' "$status" | jq -r '.changes[] | select(.change=="plain") | .runner')"
check_eq "runner status: dependency runner" "claude-opus" \
  "$(printf '%s' "$status" | jq -r '.dependencies[] | select(.name=="research") | .runner')"
check_eq "runner status: dependency default" "opencode" \
  "$(printf '%s' "$status" | jq -r '.dependencies[] | select(.name=="plain") | .runner')"

P_RUN="$TMP/project-runner-next"
make_project "$P_RUN"
make_change "$P_RUN" research '- [ ] 1.1 Research.'
make_change "$P_RUN" coding '- [ ] 1.1 Code.'
make_mission "$P_RUN" v1 $'- research (runner: claude-opus)\n- coding'
RST="$TMP/runner-next-state"
START="$TMP/runner-next-start.log"
out="$(BOSS_CONFIG="$RCONF" HERDR_AGENT_START_LOG="$START" \
  run_boss_state "$RST" mission next v1 --project "$P_RUN")"
check_eq "runner next: custom status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "runner next: custom change" "research" "$(printf '%s' "$out" | jq -r '.change')"
check_eq "runner next: state runner" "claude-opus" \
  "$(jq -r '.runner' "$RST/applies/$(run_lib sha1_hex "$P_RUN")-research.json")"
check_contains "runner next: claude kind" "--kind claude" "$(cat "$START")"
check_contains "runner next: opus args" "--model opus" "$(cat "$START")"

RST2="$TMP/runner-default-state"
START2="$TMP/runner-default-start.log"
P_DEF="$TMP/project-runner-default"
make_project "$P_DEF"
make_change "$P_DEF" defaulting '- [ ] 1.1 Code.'
make_mission "$P_DEF" v1 "- defaulting"
out="$(BOSS_CONFIG="$RCONF" HERDR_AGENT_START_LOG="$START2" \
  run_boss_state "$RST2" mission next v1 --project "$P_DEF")"
check_eq "runner default: change" "defaulting" "$(printf '%s' "$out" | jq -r '.change')"
check_eq "runner default: opencode" "opencode" \
  "$(jq -r '.runner' "$RST2/applies/$(run_lib sha1_hex "$P_DEF")-defaulting.json")"
check_contains "runner default: --auto" "--auto" "$(cat "$START2")"

P_BAD="$TMP/project-runner-bad"
make_project "$P_BAD"
make_change "$P_BAD" bad-runner '- [ ] 1.1 Code.'
make_mission "$P_BAD" v1 "- bad-runner (runner: no-such)"
BST="$TMP/runner-bad-state"
mkdir -p "$BST"
err="$(BOSS_CONFIG="$RCONF" run_boss_fail_state "$BST" mission next v1 --project "$P_BAD")"
check_contains "runner unknown: error" "unknown_runner" "$err"
check_contains "runner unknown: names runner" "no-such" "$err"
check_eq "runner unknown: no applies" "0" "$(find "$BST/applies" -name '*.json' 2>/dev/null | wc -l | tr -d ' ')"

# Resume keeps the original runner.
P_RES="$TMP/project-runner-resume"
make_project "$P_RES"
make_change "$P_RES" resume-runner '- [ ] 1.1 Code.'
RST3="$TMP/runner-resume-state"
mkdir -p "$RST3/applies"
jq -n --arg p "$P_RES" '{change:"resume-runner",project:$p,workspace_id:"ws-1",
  runner:"claude-opus",agent:"apply-resume-runner",pane_id:"p-res",tab_id:"t-res",
  boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",boss_cwd:"/tmp/other",
  boss_cross_workspace:false,boss_cross_project:true,waiter_pid:null,parked:true,
  parked_at:"2026-01-01T00:00:00+0000",apply_cmd:"/opsx:apply resume-runner"}' \
  >"$RST3/applies/$(run_lib sha1_hex "$P_RES")-resume-runner.json"
RSTART="$TMP/runner-resume-start.log"
out="$(BOSS_CONFIG="$RCONF" HERDR_AGENT_START_LOG="$RSTART" \
  run_boss_state "$RST3" resume resume-runner --project "$P_RES")"
check_eq "runner resume: started" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "runner resume: state runner" "claude-opus" \
  "$(jq -r '.runner' "$RST3/applies/$(run_lib sha1_hex "$P_RES")-resume-runner.json")"
check_contains "runner resume: opus args" "--model opus" "$(cat "$RSTART")"

# Retrigger keeps the stored runner and apply command.
P_RET="$TMP/project-runner-retrigger"
make_project "$P_RET"
make_change "$P_RET" retrigger-runner '- [ ] 1.1 Code.'
RST4="$TMP/runner-retrigger-state"
mkdir -p "$RST4/applies"
jq -n --arg p "$P_RET" '{change:"retrigger-runner",project:$p,workspace_id:"ws-1",
  runner:"claude-opus",agent:"apply-retrigger-runner",pane_id:"p-ret",tab_id:"t-ret",
  boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",boss_cwd:"/tmp/other",
  boss_cross_workspace:false,boss_cross_project:true,waiter_pid:null,
  apply_cmd:"/opsx:apply retrigger-runner",yield:"y",lessons:""}' \
  >"$RST4/applies/$(run_lib sha1_hex "$P_RET")-retrigger-runner.json"
out="$(BOSS_CONFIG="$RCONF" HERDR_LIVE_PANES=p-ret \
  run_boss_state "$RST4" retrigger retrigger-runner --project "$P_RET")"
check_eq "runner retrigger: status" "retriggered" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "runner retrigger: keeps runner" "claude-opus" \
  "$(jq -r '.runner' "$RST4/applies/$(run_lib sha1_hex "$P_RET")-retrigger-runner.json")"
check_eq "runner retrigger: keeps apply" "/opsx:apply retrigger-runner" \
  "$(jq -r '.apply_cmd' "$RST4/applies/$(run_lib sha1_hex "$P_RET")-retrigger-runner.json")"

# Doctor reports unknown mission runners and accepts known ones.
DST="$TMP/runner-doctor-state"
doctor="$(BOSS_CONFIG="$RCONF" run_boss_state "$DST" doctor --project "$P_BAD" --json 2>/dev/null)"
check_eq "runner doctor: unknown warns" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_runners") | .status')"
check_contains "runner doctor: names runner" "no-such" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_runners") | .hint')"
doctor="$(BOSS_CONFIG="$RCONF" run_boss_state "$DST" doctor --project "$P" --json 2>/dev/null)"
check_eq "runner doctor: known ok" "ok" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_runners") | .status')"

# Documentation names the runner syntax and assignment rule.
skill="$(cat "$ROOT/vision/SKILL.md")"
readme="$(cat "$ROOT/README.md")"
for doc in "$readme" "$skill"; do
  check_contains "runner docs: syntax" "runner: claude-opus" "$doc"
  check_contains "runner docs: assignment" "claude-sonnet" "$doc"
done
check_contains "runner readme: unknown error" "unknown_runner" "$readme"

# 38. Reconcile gate: dry-run, missing marker, reconcile --done and explicit
# skip. The first change is already done and has a finish boundary.
P="$TMP/project-reconcile"
make_project "$P"
make_change "$P" first '- [x] 1.1 Done.'
make_change "$P" second '- [ ] 1.1 Next.'
make_mission "$P" v1 $'- first\n- second'
run_lib append_event "$(run_lib events_file_for "$P" first)" finish '{}' >/dev/null
out="$(run_boss mission next v1 --project "$P" --dry-run)"
check_eq "reconcile dry: gate required" "reconcile_required" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "reconcile dry: target" "second" "$(printf '%s' "$out" | jq -r '.change')"
check_eq "reconcile dry: no apply" "0" "$(find "$STATE/applies" -name '*-second.json' 2>/dev/null | wc -l | tr -d ' ')"
err="$(run_boss_fail mission next v1 --project "$P")"
check_contains "reconcile gate: error" "reconcile_required" "$err"
check_contains "reconcile gate: names command" "reconcile v1" "$err"
check_eq "reconcile gate: no apply" "0" "$(find "$STATE/applies" -name '*-second.json' 2>/dev/null | wc -l | tr -d ' ')"

out="$(run_boss reconcile v1 --project "$P" --done second --json)"
check_eq "reconcile done: change" "second" "$(printf '%s' "$out" | jq -r '.reconciled.change')"
check_contains "reconcile done: journal" "reconcile-done" "$(cat "$P/openspec/journal.md")"
out="$(run_boss mission next v1 --project "$P" --dry-run)"
check_eq "reconcile done: dry start" "dry_run" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "reconcile done: would start" "true" "$(printf '%s' "$out" | jq -r '.would_start')"

err="$(run_boss_fail reconcile v1 --project "$P" --done not-in-mission)"
check_contains "reconcile unknown: error" "mission_change_unknown" "$err"

out="$(run_boss mission next v1 --project "$P" --skip-reconcile --dry-run)"
check_eq "reconcile skip dry: would start" "true" "$(printf '%s' "$out" | jq -r '.would_start')"

# A real skip writes the mission event and the journal entry.
P_SKIP="$TMP/project-reconcile-skip"
make_project "$P_SKIP"
make_change "$P_SKIP" first '- [x] 1.1 Done.'
make_change "$P_SKIP" second '- [ ] 1.1 Next.'
make_mission "$P_SKIP" v1 $'- first\n- second'
run_lib append_event "$(run_lib events_file_for "$P_SKIP" first)" finish '{}' >/dev/null
out="$(run_boss mission next v1 --project "$P_SKIP" --skip-reconcile)"
check_eq "reconcile skip: starts" "started" "$(printf '%s' "$out" | jq -r '.status')"
sf="$STATE/cycles/$(run_lib sha1_hex "$P_SKIP")-mission-v1.events.jsonl"
check_contains "reconcile skip: event" '"event":"reconcile_skipped"' "$(cat "$sf")"
check_contains "reconcile skip: journal" "reconcile-skipped" "$(cat "$P_SKIP/openspec/journal.md")"

# The first dispatch of a mission has no boundary and needs no marker.
P_FIRST="$TMP/project-reconcile-first"
make_project "$P_FIRST"
make_change "$P_FIRST" only '- [ ] 1.1 Work.'
make_mission "$P_FIRST" v1 "- only"
out="$(run_boss mission next v1 --project "$P_FIRST" --dry-run)"
check_eq "reconcile first: no boundary" "dry_run" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "reconcile first: would start" "true" "$(printf '%s' "$out" | jq -r '.would_start')"

# 39. Strict validation blocks both dispatch paths before a tab or state file.
P_VAL="$TMP/project-validation"
make_project "$P_VAL"
make_change "$P_VAL" invalid-change '- [ ] 1.1 Work.'
make_mission "$P_VAL" v1 "- invalid-change"
VTAB="$TMP/validation-tab.log"
err="$(OPENSPEC_STUB_VALIDATE_FAIL=1 HERDR_TAB_CREATE_LOG="$VTAB" \
  run_boss_fail dispatch invalid-change --project "$P_VAL")"
check_contains "validation dispatch: error" "change_invalid" "$err"
check_contains "validation dispatch: validator output" "missing scenario" "$err"
check_eq "validation dispatch: no tab" "" "$(cat "$VTAB" 2>/dev/null)"
check_eq "validation dispatch: no state" "0" \
  "$(find "$STATE/applies" -name '*invalid-change.json' 2>/dev/null | wc -l | tr -d ' ')"
err="$(OPENSPEC_STUB_VALIDATE_FAIL=1 HERDR_TAB_CREATE_LOG="$VTAB" \
  run_boss_fail mission next v1 --project "$P_VAL")"
check_contains "validation next: error" "change_invalid" "$err"
check_eq "validation next: no state" "0" \
  "$(find "$STATE/applies" -name '*invalid-change.json' 2>/dev/null | wc -l | tr -d ' ')"
# A valid change still dispatches.
out="$(HERDR_TAB_CREATE_LOG="$VTAB" run_boss dispatch invalid-change --project "$P_VAL")"
check_eq "validation valid: started" "started" "$(printf '%s' "$out" | jq -r '.status')"

# 40. External verification markers: classification, prompt, park and status.
P_EXT="$TMP/project-external"
make_project "$P_EXT"
make_change "$P_EXT" mixed-tasks $'- [ ] 1.1 [Nutzer] Ask a person.\n- [ ] 1.2 [Mac] Build on the Mac. Prüfen: Mac log green.\n- [ ] 1.3 Write code.'
tasks="$(run_lib mission_tasks_json "$P_EXT" mixed-tasks)"
check_eq "external: human_open" "1" "$(printf '%s' "$tasks" | jq -r '.human_open')"
check_eq "external: external_open" "1" "$(printf '%s' "$tasks" | jq -r '.external_open')"
check_eq "external: agent_open" "1" "$(printf '%s' "$tasks" | jq -r '.agent_open')"
check_eq "external: task text" "1.2 [Mac] Build on the Mac. Prüfen: Mac log green." \
  "$(printf '%s' "$tasks" | jq -r '.external_tasks[0].text')"

P_EXT_ONLY="$TMP/project-external-only"
make_project "$P_EXT_ONLY"
make_change "$P_EXT_ONLY" ext-only '- [ ] 1.1 [Mac] Build on the Mac. Prüfen: Mac log green.'
make_mission "$P_EXT_ONLY" v1 "- ext-only"
out="$(run_boss park ext-only --project "$P_EXT_ONLY")"
check_eq "external park: status" "parked" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "external park: task" "1.1 [Mac] Build on the Mac. Prüfen: Mac log green." \
  "$(printf '%s' "$out" | jq -r '.external_tasks[0].text')"
status="$(run_boss mission status v1 --project "$P_EXT_ONLY")"
check_eq "external status: waiting_human" "waiting_human" \
  "$(printf '%s' "$status" | jq -r '.changes[0].state')"
check_eq "external status: external list" "1" \
  "$(printf '%s' "$status" | jq -r '.changes[0].external_tasks | length')"

P_EXT_AGENT="$TMP/project-external-agent"
make_project "$P_EXT_AGENT"
make_change "$P_EXT_AGENT" ext-agent $'- [ ] 1.1 [Mac] Build on the Mac.\n- [ ] 1.2 Write code.'
err="$(run_boss_fail park ext-agent --project "$P_EXT_AGENT")"
check_contains "external park: agent refused" "agent_tasks_open" "$err"

P_EXT_PROMPT="$TMP/project-external-prompt"
make_project "$P_EXT_PROMPT"
make_change "$P_EXT_PROMPT" ext-prompt '- [ ] 1.1 [Mac] Build on the Mac. Prüfen: Mac log green.'
EPROMPT="$TMP/external-prompt.log"
out="$(HERDR_PROMPT_LOG="$EPROMPT" run_boss dispatch ext-prompt --project "$P_EXT_PROMPT")"
check_eq "external prompt: started" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "external prompt: instruction" "External verification tasks" "$(cat "$EPROMPT")"
check_contains "external prompt: leave open" "leave their checkboxes open" "$(cat "$EPROMPT")"

# 41. Runner commit policy and review of foreign authors.
P_COMMIT="$TMP/project-commit-policy"
make_project "$P_COMMIT"
make_change "$P_COMMIT" explorer-commit '- [ ] 1.1 Code.'
ECONF="$TMP/commit-explorer.toml"
cat >"$ECONF" <<'EOF'
default = "opencode"
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
ELOG="$TMP/commit-explorer-prompt.log"
out="$(BOSS_CONFIG="$ECONF" HERDR_PROMPT_LOG="$ELOG" \
  run_boss_state "$TMP/commit-explorer-state" dispatch explorer-commit --project "$P_COMMIT")"
check_eq "commit explorer: started" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "commit explorer: no commit" "do not commit" "$(cat "$ELOG")"

P_COMMIT_AGENT="$TMP/project-commit-agent"
make_project "$P_COMMIT_AGENT"
make_change "$P_COMMIT_AGENT" agent-commit '- [ ] 1.1 Code.'
ACONF="$TMP/commit-agent.toml"
cat >"$ACONF" <<'EOF'
default = "opencode"
[runners.opencode]
kind = "opencode"
args = []
commit = "agent"
apply = "/opsx-apply {change}"
EOF
ALOG="$TMP/commit-agent-prompt.log"
out="$(BOSS_CONFIG="$ACONF" HERDR_PROMPT_LOG="$ALOG" \
  run_boss_state "$TMP/commit-agent-state" dispatch agent-commit --project "$P_COMMIT_AGENT")"
check_eq "commit agent: started" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "commit agent: commits" "Commit policy: commit your work" "$(cat "$ALOG")"

ICONF="$TMP/commit-invalid.toml"
cat >"$ICONF" <<'EOF'
default = "opencode"
[runners.opencode]
kind = "opencode"
args = []
commit = "sometimes"
apply = "/opsx-apply {change}"
EOF
err="$(BOSS_CONFIG="$ICONF" run_boss_fail_state "$TMP/commit-invalid-state" dispatch explorer-commit --project "$P_COMMIT")"
check_contains "commit invalid: error" "invalid_runner_commit" "$err"

# Foreign-author review uses a real temporary git repo.
P_GIT="$TMP/project-foreign-git"
make_project "$P_GIT"
make_change "$P_GIT" review-git '- [ ] 1.1 Code.'
git -C "$P_GIT" init -q
git -C "$P_GIT" config user.name "Explorer"
git -C "$P_GIT" config user.email "explorer@example.com"
git -C "$P_GIT" add -A
git -C "$P_GIT" commit -qm "initial"
base="$(git -C "$P_GIT" rev-parse HEAD)"
printf 'foreign\n' >"$P_GIT/foreign.txt"
git -C "$P_GIT" add foreign.txt
git -C "$P_GIT" commit -qm "foreign commit" --author "Foreign Agent <agent@example.local>"
mkdir -p "$STATE/applies"
jq -n --arg p "$P_GIT" --arg b "$base" '{change:"review-git",project:$p,workspace_id:"ws-1",
  agent:"apply-review-git",pane_id:"p-review",tab_id:"t-review",boss:"boss-ws-1",
  boss_pane:"p-boss",boss_workspace:"ws-1",base_head:$b,waiter_pid:null}' \
  >"$STATE/applies/$(run_lib sha1_hex "$P_GIT")-review-git.json"
out="$(run_boss review review-git --project "$P_GIT" --json)"
check_eq "foreign review: count" "1" "$(printf '%s' "$out" | jq -r '.friction.foreign_commits')"
check_eq "foreign review: author" "Foreign Agent" \
  "$(printf '%s' "$out" | jq -r '.quality.git.foreign_commits[0] | split("\t")[1] | split(" <")[0]')"

# 42. Session-level identity: matching, inherited fork, no-session fallback and
# the explicit --as bypass.
AG_SESSION='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1","agent_session":{"value":"sess-good"}}]'
out="$(HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID=ws-1 \
  HERDR_PANES_JSON="$PANES_MATCH" HERDR_AGENTS_JSON="$AG_SESSION" \
  OPENCODE_SESSION_ID=sess-good run_lib boss_caller_identity_json "")"
check_eq "session: matching" "ok" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "session: match flag" "true" "$(printf '%s' "$out" | jq -r '.session_match')"
out="$(HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID=ws-1 \
  HERDR_PANES_JSON="$PANES_MATCH" HERDR_AGENTS_JSON="$AG_SESSION" \
  OPENCODE_SESSION_ID=sess-fork run_lib boss_caller_identity_json "")"
check_eq "session: inherited mismatch" "mismatch" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "session: mismatch code" "caller_session_mismatch" "$(printf '%s' "$out" | jq -r '.code')"
check_eq "session: mismatch flag" "false" "$(printf '%s' "$out" | jq -r '.session_match')"
out="$(HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID=ws-1 \
  HERDR_PANES_JSON="$PANES_MATCH" HERDR_AGENTS_JSON="$AG_SESSION" \
  OPENCODE_SESSION_ID="" run_lib boss_caller_identity_json "")"
check_eq "session: no session fallback" "ok" "$(printf '%s' "$out" | jq -r '.status')"
out="$(HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID=ws-1 \
  HERDR_PANES_JSON="$PANES_MATCH" HERDR_AGENTS_JSON="$AG_SESSION" \
  OPENCODE_SESSION_ID=sess-fork run_lib boss_caller_identity_json "p-boss")"
check_eq "session: explicit bypass" "ok" "$(printf '%s' "$out" | jq -r '.status')"
doctor="$(HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID=ws-1 \
  HERDR_PANES_JSON="$PANES_MATCH" HERDR_AGENTS_JSON="$AG_SESSION" \
  OPENCODE_SESSION_ID=sess-fork run_boss doctor --project "$TMP/project-doctor" --json 2>/dev/null)"
check_eq "session: doctor warns" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="caller_identity") | .status')"
check_contains "session: doctor retarget hint" "retarget" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="caller_identity") | .hint')"

# 43. wait --all is scoped to the caller's project or workspace by default.
P_WA="$TMP/project-wait-a"
P_WB="$TMP/project-wait-b"
make_project "$P_WA"
make_project "$P_WB"
WST="$TMP/wait-scope-state"
mkdir -p "$WST/applies"
jq -n --arg p "$P_WA" '{change:"wait-a",project:$p,workspace_id:"ws-a",agent:null,pane_id:null,waiter_pid:null,parked:true}' \
  >"$WST/applies/$(run_lib sha1_hex "$P_WA")-wait-a.json"
jq -n --arg p "$P_WB" '{change:"wait-b",project:$p,workspace_id:"ws-b",agent:null,pane_id:null,waiter_pid:null,parked:true}' \
  >"$WST/applies/$(run_lib sha1_hex "$P_WB")-wait-b.json"
out="$(BOSS_TEST_WORKSPACE=ws-a run_boss_state "$WST" wait --all --all-projects)"
check_eq "wait scope: all count" "2" "$(printf '%s' "$out" | jq 'length')"
out="$(BOSS_TEST_WORKSPACE=ws-a run_boss_state "$WST" wait --all --project "$P_WA")"
check_eq "wait scope: explicit project" "1" "$(printf '%s' "$out" | jq 'length')"
check_eq "wait scope: project change" "wait-a" "$(printf '%s' "$out" | jq -r '.[0].change')"
mkdir -p "$TMP/no-project"
out="$(cd "$TMP/no-project" && BOSS_TEST_WORKSPACE=ws-a run_boss_state "$WST" wait --all)"
check_eq "wait scope: workspace" "1" "$(printf '%s' "$out" | jq 'length')"
check_eq "wait scope: workspace change" "wait-a" "$(printf '%s' "$out" | jq -r '.[0].change')"
out="$(cd "$TMP/no-project" && BOSS_TEST_WORKSPACE=ws-a run_boss_state "$WST" wait --all --all-projects)"
check_eq "wait scope: all projects" "2" "$(printf '%s' "$out" | jq 'length')"
err="$(cd "$TMP/no-project" && BOSS_TEST_WORKSPACE=ws-a run_boss_fail_state "$WST" wait --all --project "$P_WA" --all-projects)"
check_contains "wait scope: conflict" "either --project or --all-projects" "$err"

# 44. Waiter checks the pane before reporting lost.
P_A7="$TMP/project-agent-liveness"
make_project "$P_A7"
A7ST="$TMP/agent-liveness-state"
mkdir -p "$A7ST/applies"
jq -n --arg p "$P_A7" '{change:"lost-check",project:$p,pane_id:"p-live",tab_id:"t",workspace_id:"ws-1",
  boss:"boss-ws-1",boss_pane:"p-boss",boss_pane:"p-boss",waiter_pid:null}' \
  >"$A7ST/applies/$(run_lib sha1_hex "$P_A7")-lost-check.json"
A7EV="$A7ST/cycles/$(run_lib sha1_hex "$P_A7")-lost-check.events.jsonl"
mkdir -p "$A7ST/cycles"
env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$A7ST" \
BOSS_LOG_FILE="$TMP/boss.log" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
  HERDR_ENV=1 HERDR_PANE_ID=p-live HERDR_WORKSPACE_ID=ws-1 HERDR_LIVE_PANES=p-live \
  HERDR_AGENTS_JSON='[{"name":"apply-lost-check","pane_id":"p-live","workspace_id":"ws-1"}]' \
  HERDR_AGENT_WAIT_FAIL=1 "$BIN/deadline" 2 bash "$ROOT/runtime/bin/boss-waiter" \
  "$A7ST/applies/$(run_lib sha1_hex "$P_A7")-lost-check.json" >/dev/null 2>&1 || true
check_not_contains "liveness: alive no lost" '"event":"lost"' "$(cat "$A7EV" 2>/dev/null)"
env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$A7ST" \
BOSS_LOG_FILE="$TMP/boss.log" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
  HERDR_ENV=1 HERDR_PANE_ID=p-live HERDR_WORKSPACE_ID=ws-1 HERDR_LIVE_PANES= \
  HERDR_AGENTS_JSON='[]' HERDR_AGENT_WAIT_FAIL=1 "$BIN/deadline" 2 bash "$ROOT/runtime/bin/boss-waiter" \
  "$A7ST/applies/$(run_lib sha1_hex "$P_A7")-lost-check.json" >/dev/null 2>&1 || true
check_contains "liveness: gone reports lost" '"event":"lost"' "$(cat "$A7EV" 2>/dev/null)"

# 45. JSON commands keep stdout clean; diagnostics go to stderr.
P_A8="$TMP/project-output-contract"
make_project "$P_A8"
make_change "$P_A8" output-check '- [ ] 1.1 [Nutzer] Human step.'
make_mission "$P_A8" v1 "- output-check"
A8OUT="$TMP/a8-park.out"
A8ERR="$TMP/a8-park.err"
run_boss park output-check --project "$P_A8" >"$A8OUT" 2>"$A8ERR"
jq -e . "$A8OUT" >/dev/null && ok || bad "output: park stdout is not JSON"
check_not_contains "output: stderr keeps no JSON" '"status":' "$(cat "$A8ERR")"
A8OUT2="$TMP/a8-dry.out"
A8ERR2="$TMP/a8-dry.err"
run_boss mission next v1 --project "$P_A8" --dry-run >"$A8OUT2" 2>"$A8ERR2"
jq -e . "$A8OUT2" >/dev/null && ok || bad "output: dry-run stdout is not JSON"
A8OUT3="$TMP/a8-rec.out"
A8ERR3="$TMP/a8-rec.err"
run_boss reconcile v1 --project "$P_A8" --json >"$A8OUT3" 2>"$A8ERR3"
jq -e . "$A8OUT3" >/dev/null && ok || bad "output: reconcile stdout is not JSON"
check_not_contains "output: no timestamp in stdout" "2026-" "$(cat "$A8OUT")"

# 46. Interrupt sends runner keys, marks the state and makes the next settle
# interrupted; retrigger clears it.
P_INT="$TMP/project-interrupt"
make_project "$P_INT"
make_change "$P_INT" interrupt-me '- [ ] 1.1 Work.'
IST="$TMP/interrupt-state"
mkdir -p "$IST/applies"
jq -n --arg p "$P_INT" '{change:"interrupt-me",project:$p,workspace_id:"ws-1",
  runner:"opencode",kind:"opencode",agent:"apply-interrupt-me",pane_id:"p-int",
  tab_id:"t-int",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",
  apply_cmd:"/opsx-apply interrupt-me",yield:"y",lessons:"",waiter_pid:null}' \
  >"$IST/applies/$(run_lib sha1_hex "$P_INT")-interrupt-me.json"
ISTATE="$IST/applies/$(run_lib sha1_hex "$P_INT")-interrupt-me.json"
IKEYS="$TMP/interrupt-keys.log"
out="$(HERDR_LIVE_PANES=p-int HERDR_SEND_KEYS_LOG="$IKEYS" \
  run_boss_state "$IST" interrupt interrupt-me --project "$P_INT")"
check_eq "interrupt: status" "interrupted" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "interrupt: keys" '["esc","esc"]' "$(printf '%s' "$out" | jq -c '.keys')"
check_contains "interrupt: sent esc twice" "esc esc" "$(cat "$IKEYS")"
check_eq "interrupt: state flag" "true" "$(jq -r '.interrupted' "$ISTATE")"
check_contains "interrupt: event" '"event":"interrupt"' \
  "$(cat "$IST/cycles/$(run_lib sha1_hex "$P_INT")-interrupt-me.events.jsonl")"
check_contains "interrupt: journal" "interrupt" "$(cat "$P_INT/openspec/journal.md")"
out="$(HERDR_LIVE_PANES=p-int run_boss_state "$IST" retrigger interrupt-me --project "$P_INT")"
check_eq "interrupt: retrigger clears" "false" \
  "$(jq -r '.interrupted // false' "$ISTATE")"

# A waiter that sees the interrupted flag reports 'interrupted', not 'idle'.
jq '.interrupted = true | .interrupted_at = "2026-01-01T00:00:00+0000"' "$ISTATE" >"$ISTATE.tmp" && mv "$ISTATE.tmp" "$ISTATE"
env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$IST" \
BOSS_LOG_FILE="$TMP/boss.log" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
  HERDR_ENV=1 HERDR_PANE_ID=p-int HERDR_WORKSPACE_ID=ws-1 HERDR_LIVE_PANES=p-int \
  HERDR_AGENTS_JSON='[{"name":"apply-interrupt-me","pane_id":"p-int","workspace_id":"ws-1"}]' \
  "$BIN/deadline" 2 bash "$ROOT/runtime/bin/boss-waiter" "$ISTATE" >/dev/null 2>&1 || true
check_contains "interrupt: wake state" '"state":"interrupted"' \
  "$(cat "$IST/cycles/$(run_lib sha1_hex "$P_INT")-interrupt-me.events.jsonl")"

# 47. External review pass template and documentation.
EXT_REF="$ROOT/vision/references/external-review.md"
if [ -f "$EXT_REF" ]; then ok; else bad "external review: template missing"; fi
for needle in "git pull" "build" "test" "osv-scanner" "reset --hard" "Report"; do
  check_contains "external review: $needle" "$needle" "$(cat "$EXT_REF")"
done
skill="$(cat "$ROOT/vision/SKILL.md")"
readme="$(cat "$ROOT/README.md")"
for doc in "$skill" "$readme"; do
  check_contains "external review: tag" "external-pass" "$doc"
  check_contains "external review: status" "external_open" "$doc"
done

# 48. start_after stops a later mission until the prerequisite is done or
# waiting_human.
P_B3="$TMP/project-parallel"
make_project "$P_B3"
make_change "$P_B3" v1-change '- [x] 1.1 Done.'
make_change "$P_B3" v2-change '- [ ] 1.1 Next.'
make_mission "$P_B3" v1 "- v1-change"
# Give v1 a finish event so it is done.
run_lib append_event "$(run_lib events_file_for "$P_B3" v1-change)" finish '{}' >/dev/null
make_mission "$P_B3" v2 $'- v2-change'
# Add start_after to v2's Plan section.
python3 - "$P_B3/openspec/missions/v2.md" <<'PY'
import sys
p=sys.argv[1]; s=open(p).read(); s=s.replace('planning: planned','planning: planned\nstart_after: v1 (waiting_human)',1); open(p,'w').write(s)
PY
out="$(run_boss mission next v2 --project "$P_B3" --dry-run)"
check_eq "start_after: done allows" "dry_run" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "start_after: v2 change" "v2-change" "$(printf '%s' "$out" | jq -r '.change')"
status="$(run_boss mission status v2 --project "$P_B3")"
check_eq "start_after: status setting" "v1 (waiting_human)" "$(printf '%s' "$status" | jq -r '.start_after')"
check_eq "start_after: status state" "done" "$(printf '%s' "$status" | jq -r '.start_after_state')"

P_B3B="$TMP/project-parallel-blocked"
make_project "$P_B3B"
make_change "$P_B3B" v1-open '- [ ] 1.1 Open.'
make_change "$P_B3B" v2-open '- [ ] 1.1 Next.'
make_mission "$P_B3B" v1 "- v1-open"
make_mission "$P_B3B" v2 "- v2-open"
python3 - "$P_B3B/openspec/missions/v2.md" <<'PY'
import sys
p=sys.argv[1]; s=open(p).read(); s=s.replace('planning: planned','planning: planned\nstart_after: v1 (waiting_human)',1); open(p,'w').write(s)
PY
out="$(run_boss mission next v2 --project "$P_B3B" --dry-run)"
check_eq "start_after: in progress blocks" "mission_waiting" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "start_after: prerequisite state" "in_progress" "$(printf '%s' "$out" | jq -r '.prerequisite_state')"
check_eq "start_after: no apply" "0" \
  "$(find "$STATE/applies" -name '*v2-open.json' 2>/dev/null | wc -l | tr -d ' ')"

# 49. Reconcile shows approved, not-yet-adopted recommendations for the next
# change.
P_B4="$TMP/project-recommendations"
make_project "$P_B4"
make_change "$P_B4" target-change '- [ ] 1.1 Work.'
make_mission "$P_B4" v1 "- target-change"
cat >"$P_B4/openspec/recommendations.md" <<'EOF'
| ID | Target | Decision | Note |
| --- | --- | --- | --- |
| R1 | target-change | approved | adopt the threshold |
| R2 | target-change | rejected | no |
| R3 | other-change | approved | other target |
| R4 | target-change | approved | already adopted |
EOF
run_boss journal --project "$P_B4" --tag recommendation-adopted --change target-change "R4 adopted" >/dev/null
out="$(run_boss reconcile v1 --project "$P_B4" --json)"
check_eq "recommendations: next change" "target-change" "$(printf '%s' "$out" | jq -r '.next_change')"
check_eq "recommendations: pending count" "1" "$(printf '%s' "$out" | jq '.recommendations | length')"
check_eq "recommendations: pending id" "R1" "$(printf '%s' "$out" | jq -r '.recommendations[0].id')"
check_eq "recommendations: target" "target-change" "$(printf '%s' "$out" | jq -r '.recommendations[0].target')"
txt="$(run_boss reconcile v1 --project "$P_B4")"
check_contains "recommendations: text" "pending recommendations" "$txt"
check_contains "recommendations: text id" "R1" "$txt"

# 50. Spec-delta placement rule is documented.
skill="$(cat "$ROOT/vision/SKILL.md")"
check_contains "spec delta: insertion rule" "after the last scenario" "$skill"
check_contains "spec delta: 500 chars" "under 500 characters" "$skill"
check_contains "spec delta: design ranges" "value ranges" "$skill"

# 51. Mission skeleton carries the operational charter fields.
P_CT="$TMP/project-charter-template"
make_project "$P_CT"
run_boss mission start v1 --project "$P_CT" >/dev/null
for section in "## Build Environment" "## External Review" "## Marker Policy" "## Commit Policy" "## Runner Policy" "## Start"; do
  check_contains "charter template: $section" "$section" "$(cat "$P_CT/openspec/missions/v1.md")"
done
skill="$(cat "$ROOT/vision/SKILL.md")"
for field in "Build Environment" "External Review" "Marker Policy" "Commit Policy" "Runner Policy" "start_after"; do
  check_contains "charter skill: $field" "$field" "$skill"
done

# 52. doctor --fix removes only dead registry entries.
P_C3="$TMP/project-doctor-fix"
make_project "$P_C3"
C3ST="$TMP/doctor-fix-state"
mkdir -p "$C3ST/bosses"
printf '%s\n' '{"workspace_id":"dead","pane_id":"p-dead","agent":"boss-dead"}' >"$C3ST/bosses/dead.json"
printf '%s\n' '{"workspace_id":"ws-1","pane_id":"p-live","agent":"boss-live"}' >"$C3ST/bosses/live.json"
out="$(HERDR_AGENTS_JSON='[{"name":"boss-live","pane_id":"p-live","workspace_id":"ws-2"}]' \
  run_boss_state "$C3ST" doctor --project "$P_C3" --json 2>/dev/null)"
check_eq "doctor fix: read-only warns" "warn" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="boss_registry") | .status')"
[ -f "$C3ST/bosses/dead.json" ] && ok || bad "doctor fix: read-only removed dead"
out="$(HERDR_AGENTS_JSON='[{"name":"boss-live","pane_id":"p-live","workspace_id":"ws-2"}]' \
  run_boss_state "$C3ST" doctor --project "$P_C3" --json --fix 2>/dev/null)"
[ ! -f "$C3ST/bosses/dead.json" ] && ok || bad "doctor fix: dead entry remains"
[ -f "$C3ST/bosses/live.json" ] && ok || bad "doctor fix: moved entry removed"
check_contains "doctor fix: removal hint" "removed dead registry" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="boss_registry") | .hint')"

# 53. Installer leaves a running waiter untouched and reports it.
# A real script named boss-waiter, not 'exec -a' - bash 3.2 (macOS /bin/bash)
# has no -a, and the installer looks for the process by that name.
IWH="$TMP/install-waiter-home"
IWD="$TMP/dummy-waiter"
mkdir -p "$IWH" "$IWD"
printf '#!/bin/sh\nsleep 30\n' >"$IWD/boss-waiter"
chmod +x "$IWD/boss-waiter"
"$IWD/boss-waiter" &
DUMMY_WAITER=$!
sleep 0.2
out="$(HOME="$IWH" PATH="$BIN:$PATH" bash "$ROOT/install.sh" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ]; then ok; else bad "installer waiter: install failed"; fi
if kill -0 "$DUMMY_WAITER" 2>/dev/null; then ok; else bad "installer waiter: dummy waiter was killed"; fi
check_contains "installer waiter: reports untouched" "running waiter(s) untouched" "$out"
kill "$DUMMY_WAITER" 2>/dev/null || true

# 48b. start_after mirrors mission next when the prerequisite has only parked
# changes and dependency-blocked changes.
P_B3C="$TMP/project-parallel-parked"
make_project "$P_B3C"
make_change "$P_B3C" v1-parked '- [ ] 1.1 [Nutzer] Human.'
make_change "$P_B3C" v1-blocked $'- [ ] 1.1 Blocked.'
make_change "$P_B3C" v2-parked '- [ ] 1.1 Next.'
make_mission "$P_B3C" v1 $'- v1-parked\n- v1-blocked (after: v1-parked)'
make_mission "$P_B3C" v2 "- v2-parked"
run_lib append_event "$(run_lib events_file_for "$P_B3C" v1-parked)" park '{}' >/dev/null
python3 - "$P_B3C/openspec/missions/v2.md" <<'PY'
import sys
p=sys.argv[1]; s=open(p).read(); s=s.replace('planning: planned','planning: planned\nstart_after: v1 (waiting_human)',1); open(p,'w').write(s)
PY
v1out="$(run_boss mission next v1 --project "$P_B3C" --dry-run)"
check_eq "start_after: v1 next is waiting_human" "waiting_human" "$(printf '%s' "$v1out" | jq -r '.status')"
out="$(run_boss mission next v2 --project "$P_B3C" --dry-run)"
check_eq "start_after: parked prerequisite allows" "dry_run" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "start_after: parked prerequisite state" "waiting_human" \
  "$(run_boss mission status v2 --project "$P_B3C" | jq -r '.start_after_state')"

P_B3D="$TMP/project-parallel-blocked-only"
make_project "$P_B3D"
make_change "$P_B3D" blocked-only '- [ ] 1.1 Blocked.'
make_change "$P_B3D" v2-only '- [ ] 1.1 Next.'
make_mission "$P_B3D" v1 "- blocked-only (after: missing-change)"
make_mission "$P_B3D" v2 "- v2-only"
python3 - "$P_B3D/openspec/missions/v2.md" <<'PY'
import sys
p=sys.argv[1]; s=open(p).read(); s=s.replace('planning: planned','planning: planned\nstart_after: v1 (waiting_human)',1); open(p,'w').write(s)
PY
out="$(run_boss mission next v2 --project "$P_B3D" --dry-run)"
check_eq "start_after: blocked prerequisite" "mission_waiting" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "start_after: blocked state" "blocked" "$(printf '%s' "$out" | jq -r '.prerequisite_state')"

# 54. answer --as sends keys to the apply pane under a stale environment and
# records the answer event.
P_ANS="$TMP/project-answer-as"
make_project "$P_ANS"
make_change "$P_ANS" answer-change '- [ ] 1.1 Work.'
ANST="$TMP/answer-as-state"
mkdir -p "$ANST/applies"
jq -n --arg p "$P_ANS" '{change:"answer-change",project:$p,workspace_id:"ws-1",
  agent:"apply-answer-change",pane_id:"apply-pane",tab_id:"t-answer",
  boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",waiter_pid:null}' \
  >"$ANST/applies/$(run_lib sha1_hex "$P_ANS")-answer-change.json"
AKEYS="$TMP/answer-as-keys.log"
PANES_ANS="$(jq -nc '[{pane_id:"p-wrong",workspace_id:"ws-wrong",cwd:"/wrong"},{pane_id:"p-boss",workspace_id:"ws-1",cwd:"/right"}]')"
out="$(BOSS_TEST_PANE=p-wrong BOSS_TEST_WORKSPACE=ws-wrong HERDR_PANES_JSON="$PANES_ANS" \
  HERDR_SEND_KEYS_LOG="$AKEYS" run_boss_state "$ANST" answer answer-change enter --as p-boss)"
check_eq "answer as: status" "sent" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "answer as: apply pane" "apply-pane enter" "$(cat "$AKEYS")"
check_not_contains "answer as: wrong pane" "p-wrong" "$(cat "$AKEYS")"
check_contains "answer as: event" '"event":"answer"' \
  "$(cat "$ANST/cycles/$(run_lib sha1_hex "$P_ANS")-answer-change.events.jsonl")"

# 55. Review reports explorer commits as policy violations; finish warns on a
# dirty explorer tree.
ANS_STATE="$STATE/applies/$(run_lib sha1_hex "$P_GIT")-review-git.json"
jq '.commit_policy = "explorer"' "$ANS_STATE" >"$ANS_STATE.tmp" && mv "$ANS_STATE.tmp" "$ANS_STATE"
out="$(run_boss review review-git --project "$P_GIT" --json)"
check_eq "commit policy: review field" "explorer" "$(printf '%s' "$out" | jq -r '.quality.git.commit_policy')"
check_eq "commit policy: violation count" "1" \
  "$(printf '%s' "$out" | jq '.friction.commit_policy_violations | length')"
jq '.commit_policy = "agent"' "$ANS_STATE" >"$ANS_STATE.tmp" && mv "$ANS_STATE.tmp" "$ANS_STATE"
out="$(run_boss review review-git --project "$P_GIT" --json)"
check_eq "commit policy: agent no violation" "0" \
  "$(printf '%s' "$out" | jq '.friction.commit_policy_violations | length')"

P_FIN="$TMP/project-finish-warning"
make_project "$P_FIN"
make_change "$P_FIN" finish-warning '- [ ] 1.1 Work.'
git -C "$P_FIN" init -q
git -C "$P_FIN" config user.name "Explorer"
git -C "$P_FIN" config user.email "explorer@example.com"
git -C "$P_FIN" add -A
git -C "$P_FIN" commit -qm initial
printf 'dirty\n' >"$P_FIN/dirty.txt"
FINST="$TMP/finish-warning-state"
mkdir -p "$FINST/applies"
jq -n --arg p "$P_FIN" '{change:"finish-warning",project:$p,workspace_id:"ws-1",
  agent:"apply-finish-warning",pane_id:"p-fin",tab_id:"t-fin",boss:"boss-ws-1",
  boss_pane:"p-boss",boss_workspace:"ws-1",commit_policy:"explorer",waiter_pid:null}' \
  >"$FINST/applies/$(run_lib sha1_hex "$P_FIN")-finish-warning.json"
out="$(HERDR_LIVE_PANES=p-fin run_boss_state "$FINST" finish finish-warning --project "$P_FIN")"
check_eq "finish warning: field" "true" "$(printf '%s' "$out" | jq -r '.working_tree_warning')"
check_eq "finish warning: path listed" "dirty.txt" \
  "$(printf '%s' "$out" | jq -r '.changed_files[0] | split(" ")[-1]')"

# 56. The vision and boss skills share one run-procedure block byte for byte.
# A change to only one copy is drift and fails with the sync command.
shared_run_block() {
  awk '/<!-- shared:run:begin -->/{f=1;next} /<!-- shared:run:end -->/{f=0} f' "$1"
}
for f in "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  name="$(basename "$(dirname "$f")")"
  check_eq "shared run: one begin marker in $name" "1" \
    "$(grep -c '<!-- shared:run:begin -->' "$f")"
  check_eq "shared run: one end marker in $name" "1" \
    "$(grep -c '<!-- shared:run:end -->' "$f")"
done
if [ ! -f "$ROOT/boss/SKILL.md" ]; then
  bad "shared run: boss/SKILL.md is missing"
elif diff -u <(shared_run_block "$ROOT/vision/SKILL.md") \
  <(shared_run_block "$ROOT/boss/SKILL.md") >"$TMP/shared-run.diff"; then
  ok
else
  bad "shared run: vision and boss blocks drifted (fix with the command below):
$(cat "$TMP/shared-run.diff")
  awk 'FNR==NR { if (\$0==\"<!-- shared:run:begin -->\") {inb=1; next} if (\$0==\"<!-- shared:run:end -->\") {inb=0; next} if (inb) block=block \$0 \"\\n\"; next } \$0==\"<!-- shared:run:begin -->\" {print; printf \"%s\", block; skip=1; next} \$0==\"<!-- shared:run:end -->\" {skip=0} !skip' vision/SKILL.md boss/SKILL.md > boss/SKILL.md.new && mv boss/SKILL.md.new boss/SKILL.md"
fi

# 57a. The independent review before deploy is in the shared block, both skills
# and the README: another vendor's model, a review file that is not a verdict,
# the applying agent as the fixer, the open session and the reply.
readme="$(cat "$ROOT/README.md")"
for f in "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  name="$(basename "$(dirname "$f")")"
  doc="$(cat "$f")"
  check_contains "independent review ($name): heading" "Independent review before deploy" "$doc"
  check_contains "independent review ($name): file" "reviews/<sha>-independent.md" "$doc"
  check_contains "independent review ($name): not a verdict" "# Independent review by <model> - not a verdict" "$doc"
  check_contains "independent review ($name): other vendor" '`openai/gpt-6.2-sol` against a DeepSeek apply' "$doc"
  check_contains "independent review ($name): applying agent fixes" "boss retrigger" "$doc"
  check_contains "independent review ($name): task list" "tasks.md" "$doc"
  check_contains "independent review ($name): same session" "same session again" "$doc"
  check_contains "independent review ($name): reply" "in your reply" "$doc"
  check_contains "independent review ($name): review file committed" "Explorer commits" "$doc"
done
check_contains "independent review (readme): heading" "Independent review before deploy" "$readme"
check_contains "independent review (readme): file" "reviews/<sha>-independent.md" "$readme"
check_contains "independent review (readme): not a verdict" "# Independent review by <model> - not a verdict" "$readme"
check_contains "independent review (readme): other vendor" '`openai/gpt-6.2-sol` against a DeepSeek apply' "$readme"
check_contains "independent review (readme): reply" "is named in the reply to the operator" "$readme"
check_contains "independent review (readme): review file committed" "Explorer commits the file" "$readme"

# 57b. The plan role is GPT-6.2 Sol at xhigh and the provider triangle is
# documented in the README and both skill copies.
readme="$(cat "$ROOT/README.md")"
for f in "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  name="$(basename "$(dirname "$f")")"
  doc="$(cat "$f")"
  check_contains "model triangle ($name): heading" "Model triangle" "$doc"
  check_contains "model triangle ($name): plan model" "openai/gpt-6.2-sol#xhigh" "$doc"
  check_contains "model triangle ($name): review vendor" "claude-agent/claude-opus-5#xhigh" "$doc"
  check_contains "model triangle ($name): gap" "same vendor are a gap" "$doc"
done
check_contains "plan role (vision): jobs table" "[jobs.plan]" "$(cat "$ROOT/vision/SKILL.md")"
check_contains "plan role (vision): model role" 'plan = "plan-gpt"' "$(cat "$ROOT/vision/SKILL.md")"
check_contains "plan role (readme): jobs table" "[jobs.plan]" "$readme"
check_contains "plan role (readme): selector" 'selector = "openai/gpt-6.2-sol#xhigh"' "$readme"
check_contains "plan role (readme): agent" 'agent = "boss-plan"' "$readme"
check_contains "plan role (readme): runner" "[runners.plan-gpt]" "$readme"
check_contains "plan role (readme): effort" 'effort = "xhigh"' "$readme"
check_contains "plan role (readme): model role" 'plan = "plan-gpt"' "$readme"
# Mutation: removing the selector line from a copy makes the same assertion fail.
grep -vF 'selector = "openai/gpt-6.2-sol#xhigh"' "$ROOT/README.md" >"$TMP/readme-plan-mut.md" 2>/dev/null || true
if grep -Fq 'selector = "openai/gpt-6.2-sol#xhigh"' "$TMP/readme-plan-mut.md"; then
  bad "plan role mutation: selector survived removal"
else
  ok
fi

# 57c. The artifact-writing rules and review questions are in the shared block,
# both skill copies and the README, and each rule's assertion dies when its
# paragraph is removed from a copy.
mutate_remove_paragraph() {
  local src="$1" dest="$2" key="$3"
  python3 - "$src" "$dest" "$key" <<'PY'
import sys
src, dest, key = sys.argv[1:4]
lines = open(src, encoding="utf-8").read().splitlines(True)
out, skip = [], False
for line in lines:
    if not skip and key in line:
        skip = True
        continue
    if skip:
        if line.strip() == "":
            skip = False
        continue
    out.append(line)
open(dest, "w", encoding="utf-8").writelines(out)
PY
}
readme="$(cat "$ROOT/README.md")"
artifact_phrases="Promise only what the code can deliver.|Write the unhappy paths.|Say where the change lives.|One statement, one file.|Accept at the level the driver sees.|200 clean 2.9 m|without an athlete row|invisible because no page|without login|planner's absence|Follow every link and button|A delta that only adds is a trap|For every new assertion, name the mutation"
for f in "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  name="$(basename "$(dirname "$f")")"
  doc="$(cat "$f")"
  IFS='|' read -r -a artifact_list <<<"$artifact_phrases"
  for needle in "${artifact_list[@]}"; do
    check_contains "artifact rules ($name): $needle" "$needle" "$doc"
  done
done
IFS='|' read -r -a artifact_list <<<"$artifact_phrases"
for needle in "${artifact_list[@]}"; do
  check_contains "artifact rules (readme): $needle" "$needle" "$readme"
done
check_contains "artifact rules (readme): heading" "Writing the artifacts" "$readme"
# Mutation: each rule/question paragraph removed from a copy makes the same
# assertion fail. The key is the phrase the assertion checks.
for key in "Promise only what the code can deliver." "Write the unhappy paths." \
  "Say where the change lives." "One statement, one file." \
  "Accept at the level the driver sees." "Follow every link and button" \
  "A delta that only adds is a trap" "For every new assertion, name the mutation"; do
  mutate_remove_paragraph "$ROOT/vision/SKILL.md" "$TMP/artifact-mut.md" "$key"
  if grep -Fq "$key" "$TMP/artifact-mut.md"; then
    bad "artifact mutation: '$key' survived removal"
  else
    ok
  fi
done

# 57d. The boss skill hands a larger change to the plan subagent; the shared
# Clarify step covers execution details only.
boss_doc="$(cat "$ROOT/boss/SKILL.md")"
vision_doc="$(cat "$ROOT/vision/SKILL.md")"
plan_agent="$(cat "$ROOT/config/opencode/agents/boss-plan.md")"
for needle in "## Planning a change" "boss plan start" "/opsx-explore" \
  "MUST BEGIN" "/opsx-propose" "each with a recommendation" \
  "more than one module" "user or rider sees" "more than one defensible answer" \
  "small, fully" "why nothing is open" "Exploration is not committed"; do
  check_contains "boss plan rule: $needle" "$needle" "$boss_doc"
done
for needle in "/opsx-apply" "/opsx-archive" "/opsx-sync" "/opsx-update" "/opsx:apply"; do
  check_contains "boss real command: $needle" "$needle" "$boss_doc"
done
check_not_contains "boss: no direct-CLI-only rule" "direct CLI only" "$boss_doc"
apply_agent="$(cat "$ROOT/config/opencode/agents/boss-apply.md")"
check_contains "apply agent: real apply command" "/opsx-apply" "$apply_agent"
check_not_contains "apply agent: no prose recipe" "openspec instructions apply" "$apply_agent"
check_not_contains "boss plan rule: not in vision" "## Planning a change" "$vision_doc"
for f in "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  name="$(basename "$(dirname "$f")")"
  check_contains "shared plan prompt ($name): must begin" "MUST BEGIN" "$(cat "$f")"
  check_contains "shared plan prompt ($name): plain context" '--prompt "<the question and' "$(cat "$f")"
  check_contains "shared plan prompt ($name): opencode spelling" "/opsx-explore" "$(cat "$f")"
  check_contains "shared plan prompt ($name): claude spelling" "/opsx:explore" "$(cat "$f")"
done
for needle in "execution questions" "execution details" "never the Explorer's own seat"; do
  check_contains "shared clarify ($needle): boss" "$needle" "$boss_doc"
  check_contains "shared clarify ($needle): vision" "$needle" "$vision_doc"
done
check_contains "plan agent: explore" "/opsx-explore" "$plan_agent"
check_contains "plan agent: propose" "/opsx-propose" "$plan_agent"
check_contains "plan agent: not committed" "not committed" "$plan_agent"
# Mutation: removing the not-committed paragraph makes the same assertion fail.
mutate_remove_paragraph "$ROOT/boss/SKILL.md" "$TMP/plan-rule-mut.md" "Exploration is not committed"
if grep -Fq "Exploration is not committed" "$TMP/plan-rule-mut.md"; then
  bad "boss plan mutation: not-committed sentence survived removal"
else
  ok
fi

# 58. Plan commit commits only the plan paths; clean and dirty-code cases.
P_WT="$TMP/project-worktree"
make_git_project "$P_WT"
make_change "$P_WT" wt-change '- [ ] 1.1 Code.'
printf 'code\n' >"$P_WT/code.txt"
git -C "$P_WT" add code.txt
git -C "$P_WT" commit -qm "code"
_base_before="$(git -C "$P_WT" rev-parse HEAD)"
out="$(plan_commit "$P_WT" wt-change)"
check_eq "plan commit: status" "committed" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "plan commit: names plan path" "openspec/changes/wt-change/tasks.md" \
  "$(printf '%s' "$out" | jq -r '.paths | join(" ")')"
check_eq "plan commit: commit id" "$(git -C "$P_WT" rev-parse HEAD)" \
  "$(printf '%s' "$out" | jq -r '.commit')"
plan_files="$(git -C "$P_WT" show --name-only --format= HEAD)"
check_contains "plan commit: includes change" "openspec/changes/wt-change/tasks.md" "$plan_files"
check_not_contains "plan commit: no code" "code.txt" "$plan_files"
# A journal-only dirty base is committed too; it must not block the next
# dispatch with plan_uncommitted.
printf -- '- journal line for the plan\n' >>"$P_WT/openspec/journal.md"
out="$(plan_commit "$P_WT" wt-change)"
check_eq "plan commit: journal status" "committed" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "plan commit: journal path" "openspec/journal.md" \
  "$(printf '%s' "$out" | jq -r '.paths | join(" ")')"
check_eq "plan commit: journal clean" "" \
  "$(git -C "$P_WT" status --porcelain -- openspec/journal.md)"
head_after="$(git -C "$P_WT" rev-parse HEAD)"
out="$(plan_commit "$P_WT" wt-change)"
check_eq "plan commit: clean no-op" "clean" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "plan commit: clean keeps head" "$head_after" "$(git -C "$P_WT" rev-parse HEAD)"
printf 'dirty\n' >"$P_WT/dirty.txt"
out="$(plan_commit "$P_WT" wt-change)"
check_eq "plan commit: dirty code ignored" "clean" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "plan commit: dirty code stays" "dirty" "$(cat "$P_WT/dirty.txt")"
check_not_contains "plan commit: dirty code not committed" "dirty.txt" \
  "$(git -C "$P_WT" show --name-only --format= HEAD)"
rm -f "$P_WT/dirty.txt"

# 59. Worktree dispatch requires a committed plan and a clean base.
P_WTP="$TMP/project-worktree-plan"
make_git_project "$P_WTP"
make_change "$P_WTP" plan-dirty '- [ ] 1.1 Code.'
WTST_P="$TMP/worktree-plan-state"
mkdir -p "$WTST_P"
err="$(run_boss_fail_state "$WTST_P" dispatch plan-dirty --project "$P_WTP" --worktree)"
check_contains "worktree dispatch: plan_uncommitted" "plan_uncommitted" "$err"
check_eq "worktree dispatch: plan_uncommitted no state" "0" \
  "$(find "$WTST_P/applies" -name '*plan-dirty.json' 2>/dev/null | wc -l | tr -d ' ')"
plan_commit "$P_WTP" plan-dirty >/dev/null
printf 'dirty\n' >"$P_WTP/dirty.txt"
VTAB_P="$TMP/worktree-plan-tab.log"
err="$(HERDR_TAB_CREATE_LOG="$VTAB_P" run_boss_fail_state "$WTST_P" dispatch plan-dirty --project "$P_WTP" --worktree)"
check_contains "worktree dispatch: base_dirty" "base_dirty" "$err"
check_contains "worktree dispatch: names dirty path" "dirty.txt" "$err"
check_eq "worktree dispatch: base_dirty no tab" "" "$(cat "$VTAB_P" 2>/dev/null)"
check_eq "worktree dispatch: base_dirty no state" "0" \
  "$(find "$WTST_P/applies" -name '*plan-dirty.json' 2>/dev/null | wc -l | tr -d ' ')"
rm -f "$P_WTP/dirty.txt"

# A failed create leaves no tab, state, branch or worktree behind.
P_WTF="$TMP/project-worktree-fail"
make_git_project "$P_WTF"
make_change "$P_WTF" fail-create '- [ ] 1.1 Code.'
plan_commit "$P_WTF" fail-create >/dev/null
WTST_F="$TMP/worktree-fail-state"
mkdir -p "$WTST_F"
VTAB_F="$TMP/worktree-fail-tab.log"
err="$(HERDR_WORKTREE_CREATE_FAIL=after HERDR_TAB_CREATE_LOG="$VTAB_F" \
  run_boss_fail_state "$WTST_F" dispatch fail-create --project "$P_WTF" --worktree)"
check_contains "worktree create fail: error" "worktree_create_failed" "$err"
check_eq "worktree create fail: no tab" "" "$(cat "$VTAB_F" 2>/dev/null)"
check_eq "worktree create fail: no state" "0" \
  "$(find "$WTST_F/applies" -name '*fail-create.json' 2>/dev/null | wc -l | tr -d ' ')"
check_eq "worktree create fail: no branch" "0" \
  "$(git -C "$P_WTF" branch --list 'boss/fail-create' | wc -l | tr -d ' ')"
check_eq "worktree create fail: no worktree" "0" \
  "$(git -C "$P_WTF" worktree list --porcelain | grep -c 'worktrees/.*/fail-create' || true)"

# 60. Worktree dispatch, state, status and the base staying unchanged.
WTST="$TMP/worktree-state"
mkdir -p "$WTST"
WT_BASE_BRANCH="$(git -C "$P_WT" rev-parse --abbrev-ref HEAD)"
VTAB="$TMP/worktree-tab.log"
out="$(HERDR_TAB_CREATE_LOG="$VTAB" run_boss_state "$WTST" \
  dispatch wt-change --project "$P_WT" --worktree)"
check_eq "worktree dispatch: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
WT="$(printf '%s' "$out" | jq -r '.worktree')"
if [ -z "$WT" ] || [ ! -d "$WT" ]; then bad "worktree dispatch produced no worktree"; WT="$TMP/missing-worktree"; fi
WT_EXPECTED="$WTST/worktrees/$(run_lib sha1_hex "$P_WT")/wt-change"
check_eq "worktree dispatch: path" "$WT_EXPECTED" "$WT"
check_eq "worktree dispatch: branch" "boss/wt-change" "$(printf '%s' "$out" | jq -r '.branch')"
WTSF="$WTST/applies/$(run_lib sha1_hex "$P_WT")-wt-change.json"
check_eq "worktree state: worktree" "$WT" "$(jq -r '.worktree' "$WTSF")"
check_eq "worktree state: branch" "boss/wt-change" "$(jq -r '.branch' "$WTSF")"
check_eq "worktree state: workspace" "ws-wt-wt-change" "$(jq -r '.worktree_workspace' "$WTSF")"
check_eq "worktree state: merge_state" "none" "$(jq -r '.merge_state' "$WTSF")"
check_eq "worktree state: merged" "false" "$(jq -r '.merged' "$WTSF")"
check_eq "worktree state: merge_test" "not_run" "$(jq -r '.merge_test' "$WTSF")"
check_eq "worktree state: kept" "false" "$(jq -r '.kept' "$WTSF")"
check_eq "worktree state: base commit" "$(git -C "$P_WT" rev-parse HEAD)" "$(jq -r '.base_head' "$WTSF")"
check_contains "worktree tab: uses worktree cwd" "--cwd $WT" "$(cat "$VTAB")"
check_contains "worktree tab: uses worktree workspace" "--workspace ws-wt-wt-change" "$(cat "$VTAB")"
check_eq "worktree dispatch: base clean" "" "$(git -C "$P_WT" status --porcelain)"
check_eq "worktree dispatch: base branch unchanged" "$WT_BASE_BRANCH" \
  "$(git -C "$P_WT" rev-parse --abbrev-ref HEAD)"
status="$(HERDR_LIVE_PANES=pane-wt-change run_boss_state "$WTST" \
  status wt-change --project "$P_WT" --json)"
check_eq "worktree status: worktree" "$WT" "$(printf '%s' "$status" | jq -r '.worktree')"
check_eq "worktree status: branch" "boss/wt-change" "$(printf '%s' "$status" | jq -r '.branch')"
check_eq "worktree status: merge state" "none" "$(printf '%s' "$status" | jq -r '.merge_state')"

# A create result without path/branch falls back to 'herdr worktree list'.
P_WTM="$TMP/project-worktree-minimal"
make_git_project "$P_WTM"
make_change "$P_WTM" wt-min '- [ ] 1.1 Code.'
plan_commit "$P_WTM" wt-min >/dev/null
WTST_M="$TMP/worktree-minimal-state"
mkdir -p "$WTST_M"
out="$(HERDR_WORKTREE_CREATE_MINIMAL=1 run_boss_state "$WTST_M" \
  dispatch wt-min --project "$P_WTM" --worktree)"
check_eq "worktree minimal: fallback path" \
  "$WTST_M/worktrees/$(run_lib sha1_hex "$P_WTM")/wt-min" \
  "$(printf '%s' "$out" | jq -r '.worktree')"
check_eq "worktree minimal: fallback branch" "boss/wt-min" \
  "$(printf '%s' "$out" | jq -r '.branch')"
check_eq "worktree minimal: fallback workspace" "ws-wt-wt-min" \
  "$(printf '%s' "$out" | jq -r '.workspace_id')"
WTM="$(jq -r '.worktree' "$WTST_M/applies/$(run_lib sha1_hex "$P_WTM")-wt-min.json")"
REMOVE_MIN="$TMP/worktree-minimal-remove.log"
HERDR_WORKTREE_REMOVE_LOG="$REMOVE_MIN" \
  run_lib herdr_worktree_remove "$P_WTM" "$WTM" >/dev/null
check_contains "worktree minimal: path lookup finds workspace" \
  "--workspace ws-wt-wt-min" "$(cat "$REMOVE_MIN" 2>/dev/null)"
check_eq "worktree minimal: path lookup removes" "0" \
  "$([ -e "$WTM" ] && printf 1 || printf 0)"

# 61. Review reads tasks, validation, tests and git from the worktree.
printf 'worktree\n' >"$WT/new.txt"
printf -- '- [x] 1.1 Code.\n' >"$WT/openspec/changes/wt-change/tasks.md"
base_status_before="$(git -C "$P_WT" status --porcelain)"
out="$(run_boss_state "$WTST" review wt-change --project "$P_WT" --json)"
check_eq "worktree review: worktree field" "$WT" "$(printf '%s' "$out" | jq -r '.worktree')"
check_eq "worktree review: project stays base" "$P_WT" "$(printf '%s' "$out" | jq -r '.project')"
check_eq "worktree review: tasks from worktree" "0" "$(printf '%s' "$out" | jq -r '.quality.tasks.open')"
check_contains "worktree review: worktree diff" "new.txt" \
  "$(printf '%s' "$out" | jq -r '.quality.git.changed_files | join(" ")')"
check_eq "worktree review: base untouched" "$base_status_before" "$(git -C "$P_WT" status --porcelain)"

# 62. Clean finish merges, tests the base and cleans up.
git -C "$WT" add -A
git -C "$WT" commit -qm "apply wt-change"
REMOVE_FIN="$TMP/worktree-finish-remove.log"
FIN_CLOSE="$TMP/worktree-finish-close.log"; : >"$FIN_CLOSE"
mkdir -p "$WTST/reviews"
jq -n --arg p "$P_WT" '{change:"wt-change",project:$p,workspace_id:"ws-wt-wt-change",pane_id:"p-rev-wt",tab_id:"tab-rev-wt",agent:"review-wt-change"}' >"$WTST/reviews/$(run_lib sha1_hex "$P_WT")-wt-change.json"
out="$(HERDR_LIVE_PANES=pane-wt-change HERDR_WORKTREE_REMOVE_LOG="$REMOVE_FIN" \
  HERDR_TAB_CLOSE_LOG="$FIN_CLOSE" \
  HERDR_AGENTS_JSON="[{\"name\":\"review-wt-change\",\"pane_id\":\"p-rev-wt\",\"tab_id\":\"tab-rev-wt\",\"workspace_id\":\"ws-wt-wt-change\",\"cwd\":\"$WT\"}]" \
  run_boss_state "$WTST" finish wt-change --project "$P_WT")"
check_eq "worktree finish: status" "finished" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "worktree finish: closes review tab" "tab-rev-wt" "$(cat "$FIN_CLOSE")"
check_contains "worktree finish: herdr removes by workspace" \
  "--workspace ws-wt-wt-change" "$(cat "$REMOVE_FIN" 2>/dev/null)"
check_not_contains "worktree finish: no --cwd" "--cwd" "$(cat "$REMOVE_FIN" 2>/dev/null)"
check_not_contains "worktree finish: no --path" "--path" "$(cat "$REMOVE_FIN" 2>/dev/null)"
check_eq "worktree finish: merged" "true" "$(printf '%s' "$out" | jq -r '.merged')"
check_eq "worktree finish: base has change" "worktree" "$(cat "$P_WT/new.txt")"
check_eq "worktree finish: worktree removed" "0" "$([ -e "$WT" ] && printf 1 || printf 0)"
check_eq "worktree finish: branch removed" "0" \
  "$(git -C "$P_WT" branch --list 'boss/wt-change' | wc -l | tr -d ' ')"
check_eq "worktree finish: state removed" "0" "$([ -f "$WTSF" ] && printf 1 || printf 0)"
check_eq "worktree finish: base clean" "" "$(git -C "$P_WT" status --porcelain)"
check_contains "worktree finish: event" '"event":"finish"' \
  "$(cat "$WTST/cycles/$(run_lib sha1_hex "$P_WT")-wt-change.events.jsonl")"

# 63. --no-merge and --keep-worktree preserve the worktree; a later finish cleans.
P_WTK="$TMP/project-worktree-keep"
make_git_project "$P_WTK"
make_change "$P_WTK" wt-keep '- [ ] 1.1 Code.'
printf 'code\n' >"$P_WTK/code.txt"
git -C "$P_WTK" add code.txt; git -C "$P_WTK" commit -qm code
plan_commit "$P_WTK" wt-keep >/dev/null
WTST_K="$TMP/worktree-keep-state"
mkdir -p "$WTST_K"
out="$(run_boss_state "$WTST_K" dispatch wt-keep --project "$P_WTK" --worktree)"
WTK="$(printf '%s' "$out" | jq -r '.worktree')"
if [ -z "$WTK" ] || [ ! -d "$WTK" ]; then bad "worktree keep: no worktree"; WTK="$TMP/missing-worktree"; fi
KSF="$WTST_K/applies/$(run_lib sha1_hex "$P_WTK")-wt-keep.json"
printf 'kept\n' >"$WTK/kept.txt"
git -C "$WTK" add -A; git -C "$WTK" commit -qm "kept work"
# A recorded tab plus a stale extra tab in the worktree workspace and an
# unrelated tab in the base workspace; only the worktree tabs may close.
WTWS_K="$(jq -r '.worktree_workspace // "ws-wt-wt-keep"' "$KSF")"
TAB_REC_K="$(jq -r '.tab_id // "tab-wt-keep"' "$KSF")"
K_TABS="$TMP/worktree-keep-tabs.json"
K_PANES="$TMP/worktree-keep-panes.json"
K_WS="$TMP/worktree-keep-ws.json"
jq -n --arg w "$WTWS_K" --arg t "$TAB_REC_K" '[
  {tab_id:$t,label:"wt-keep",workspace_id:$w},
  {tab_id:"t-stale",label:"wt-keep",workspace_id:$w},
  {tab_id:"t-base",label:"wt-keep",workspace_id:"ws-1"}
]' >"$K_TABS"
jq -n --arg w "$WTWS_K" --arg wt "$WTK" --arg base "$P_WTK" --arg t "$TAB_REC_K" --arg cwd "$PWD" '[
  {pane_id:"p-apply",tab_id:$t,workspace_id:$w,cwd:$wt},
  {pane_id:"p-stale",tab_id:"t-stale",workspace_id:$w,cwd:$wt},
  {pane_id:"p-base",tab_id:"t-base",workspace_id:"ws-1",cwd:$base},
  {pane_id:"p-boss",tab_id:"t-boss",workspace_id:"ws-1",cwd:$cwd}
]' >"$K_PANES"
jq -n --arg p "$P_WTK" '[{workspace_id:"ws-1",worktree:{checkout_path:$p}}]' >"$K_WS"
CLOSE_K1="$TMP/worktree-keep-close1.log"
out="$(HERDR_LIVE_PANES=pane-wt-keep HERDR_TABS_JSON="$K_TABS" \
  HERDR_PANES_JSON="$K_PANES" HERDR_WORKSPACES_JSON="$K_WS" \
  HERDR_TAB_CLOSE_LOG="$CLOSE_K1" run_boss_state "$WTST_K" \
  finish wt-keep --project "$P_WTK" --no-merge)"
check_eq "no-merge: status" "kept" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "no-merge: worktree kept" "1" "$([ -d "$WTK" ] && printf 1 || printf 0)"
check_eq "no-merge: branch kept" "1" \
  "$(git -C "$P_WTK" branch --list 'boss/wt-keep' | wc -l | tr -d ' ')"
check_eq "no-merge: state kept" "1" "$([ -f "$KSF" ] && printf 1 || printf 0)"
check_eq "no-merge: no finish event" "0" \
  "$(run_lib event_count "$WTST_K/cycles/$(run_lib sha1_hex "$P_WTK")-wt-keep.events.jsonl" finish)"
check_contains "no-merge: recorded tab closed" "$TAB_REC_K" "$(cat "$CLOSE_K1")"
check_contains "no-merge: stale tab closed" "t-stale" "$(cat "$CLOSE_K1")"
check_not_contains "no-merge: base tab untouched" "t-base" "$(cat "$CLOSE_K1")"
check_eq "no-merge: closed tab id cleared" "null" "$(jq -r '.tab_id // "null"' "$KSF")"
jq --arg t "$TAB_REC_K" --arg p "p-apply" '.tab_id=$t | .pane_id=$p' "$KSF" >"$KSF.tmp" && mv "$KSF.tmp" "$KSF"
CLOSE_K2="$TMP/worktree-keep-close2.log"
out="$(HERDR_LIVE_PANES=p-apply HERDR_TABS_JSON="$K_TABS" \
  HERDR_PANES_JSON="$K_PANES" HERDR_WORKSPACES_JSON="$K_WS" \
  HERDR_TAB_CLOSE_LOG="$CLOSE_K2" run_boss_state "$WTST_K" \
  finish wt-keep --project "$P_WTK" --keep-worktree)"
check_eq "keep-worktree: status" "kept" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "keep-worktree: state kept" "true" "$(jq -r '.kept' "$KSF")"
check_eq "keep-worktree: merge done" "done" "$(jq -r '.merge_state' "$KSF")"
check_eq "keep-worktree: worktree kept" "1" "$([ -d "$WTK" ] && printf 1 || printf 0)"
check_eq "keep-worktree: base has change" "kept" "$(cat "$P_WTK/kept.txt")"
check_eq "keep-worktree: all worktree tabs closed" "2" \
  "$(grep -c -E "$TAB_REC_K|t-stale" "$CLOSE_K2" 2>/dev/null || true)"
check_not_contains "keep-worktree: base tab untouched" "t-base" "$(cat "$CLOSE_K2")"
jq --arg t "$TAB_REC_K" --arg p "p-apply" '.tab_id=$t | .pane_id=$p' "$KSF" >"$KSF.tmp" && mv "$KSF.tmp" "$KSF"
CLOSE_K3="$TMP/worktree-keep-close3.log"
out="$(HERDR_LIVE_PANES=p-apply HERDR_TABS_JSON="$K_TABS" \
  HERDR_PANES_JSON="$K_PANES" HERDR_WORKSPACES_JSON="$K_WS" \
  HERDR_TAB_CLOSE_LOG="$CLOSE_K3" run_boss_state "$WTST_K" \
  finish wt-keep --project "$P_WTK")"
check_eq "keep-worktree: second finish" "finished" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "keep-worktree: removed" "0" "$([ -e "$WTK" ] && printf 1 || printf 0)"
check_eq "keep-worktree: state removed" "0" "$([ -f "$KSF" ] && printf 1 || printf 0)"
check_contains "keep-worktree: final close recorded" "$TAB_REC_K" "$(cat "$CLOSE_K3")"
check_contains "keep-worktree: final close stale" "t-stale" "$(cat "$CLOSE_K3")"
check_not_contains "keep-worktree: final base untouched" "t-base" "$(cat "$CLOSE_K3")"

# 63a. --discard secures the branch under park/ and then removes worktree,
# branch and state, so a later dispatch starts clean.
P_WTDI="$TMP/project-worktree-discard"
make_git_project "$P_WTDI"
make_change "$P_WTDI" wt-discard '- [ ] 1.1 Code.'
plan_commit "$P_WTDI" wt-discard >/dev/null
WTST_DI="$TMP/worktree-discard-state"
mkdir -p "$WTST_DI"
out="$(run_boss_state "$WTST_DI" dispatch wt-discard --project "$P_WTDI" --worktree)"
WTDI="$(printf '%s' "$out" | jq -r '.worktree')"
DISF="$WTST_DI/applies/$(run_lib sha1_hex "$P_WTDI")-wt-discard.json"
printf 'discarded\n' >"$WTDI/discarded.txt"
git -C "$WTDI" add -A; git -C "$WTDI" commit -qm "work to preserve"
HEAD_DI="$(git -C "$WTDI" rev-parse HEAD)"
out="$(run_boss_state "$WTST_DI" finish wt-discard --project "$P_WTDI" --discard)"
check_eq "discard: status" "discarded" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "discard: worktree removed" "0" "$([ -e "$WTDI" ] && printf 1 || printf 0)"
check_eq "discard: boss branch removed" "0" \
  "$(git -C "$P_WTDI" branch --list 'boss/wt-discard' | wc -l | tr -d ' ')"
check_eq "discard: state removed" "0" "$([ -f "$DISF" ] && printf 1 || printf 0)"
BACKUP_DI="$(printf '%s' "$out" | jq -r '.backup_branch')"
check_contains "discard: backup branch named" "park/wt-discard-" "$BACKUP_DI"
check_eq "discard: backup keeps the commit" "$HEAD_DI" \
  "$(git -C "$P_WTDI" rev-parse --verify --quiet "$BACKUP_DI" 2>/dev/null)"
check_eq "discard: backup file readable" "discarded" \
  "$(git -C "$P_WTDI" show "$BACKUP_DI:discarded.txt" 2>/dev/null)"

# 63b. A new dispatch in an existing worktree closes stale tabs and leaves at
# most one apply tab for the change.
P_WTR="$TMP/project-worktree-retry"
make_git_project "$P_WTR"
make_change "$P_WTR" wt-retry '- [ ] 1.1 Code.'
plan_commit "$P_WTR" wt-retry >/dev/null
WTST_R="$TMP/worktree-retry-state"
mkdir -p "$WTST_R"
TAB_R1="$TMP/worktree-retry-tab1.log"
out="$(HERDR_TAB_CREATE_LOG="$TAB_R1" run_boss_state "$WTST_R" \
  dispatch wt-retry --project "$P_WTR" --worktree)"
WTR="$(printf '%s' "$out" | jq -r '.worktree')"
if [ -z "$WTR" ] || [ ! -d "$WTR" ]; then bad "worktree retry: no worktree"; WTR="$TMP/missing-worktree"; fi
RSF="$WTST_R/applies/$(run_lib sha1_hex "$P_WTR")-wt-retry.json"
RWSS="$(jq -r '.worktree_workspace' "$RSF")"
RTAB="$(jq -r '.tab_id' "$RSF")"
R_TABS="$TMP/worktree-retry-tabs.json"
R_PANES="$TMP/worktree-retry-panes.json"
R_WS="$TMP/worktree-retry-ws.json"
jq -n --arg w "$RWSS" --arg t "$RTAB" '[
  {tab_id:$t,label:"wt-retry",workspace_id:$w},
  {tab_id:"t-retry-stale",label:"wt-retry",workspace_id:$w},
  {tab_id:"t-retry-base",label:"wt-retry",workspace_id:"ws-1"}
]' >"$R_TABS"
jq -n --arg w "$RWSS" --arg wt "$WTR" --arg base "$P_WTR" --arg t "$RTAB" --arg cwd "$PWD" '[
  {pane_id:"p-retry",tab_id:$t,workspace_id:$w,cwd:$wt},
  {pane_id:"p-retry-stale",tab_id:"t-retry-stale",workspace_id:$w,cwd:$wt},
  {pane_id:"p-retry-base",tab_id:"t-retry-base",workspace_id:"ws-1",cwd:$base},
  {pane_id:"p-boss",tab_id:"t-boss",workspace_id:"ws-1",cwd:$cwd}
]' >"$R_PANES"
jq -n --arg p "$P_WTR" '[{workspace_id:"ws-1",worktree:{checkout_path:$p}}]' >"$R_WS"
TAB_R2="$TMP/worktree-retry-tab2.log"
CLOSE_R="$TMP/worktree-retry-close.log"
out="$(HERDR_TABS_JSON="$R_TABS" HERDR_PANES_JSON="$R_PANES" \
  HERDR_WORKSPACES_JSON="$R_WS" HERDR_TAB_CLOSE_LOG="$CLOSE_R" \
  HERDR_TAB_CREATE_LOG="$TAB_R2" run_boss_state "$WTST_R" \
  dispatch wt-retry --project "$P_WTR" --worktree)"
check_eq "dispatch retry: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "dispatch retry: recorded tab closed" "$RTAB" "$(cat "$CLOSE_R")"
check_contains "dispatch retry: stale tab closed" "t-retry-stale" "$(cat "$CLOSE_R")"
check_not_contains "dispatch retry: base tab untouched" "t-retry-base" "$(cat "$CLOSE_R")"
check_eq "dispatch retry: one new tab" "1" "$(wc -l <"$TAB_R2" | tr -d ' ')"
check_eq "dispatch retry: one worktree" "1" \
  "$(git -C "$P_WTR" worktree list --porcelain | grep -c 'worktrees/.*/wt-retry' || true)"
check_eq "dispatch retry: state records current tab" "true" \
  "$(jq -r '.tab_id != null' "$RSF")"

# 63c. A fresh worktree dispatch must not close the root tab of the workspace
# it just created: closing the last tab removes the workspace, and the
# following tab create fails with workspace_not_found.
P_WTF="$TMP/project-worktree-fresh"
make_git_project "$P_WTF"
make_change "$P_WTF" wt-fresh '- [ ] 1.1 Code.'
plan_commit "$P_WTF" wt-fresh >/dev/null
WTST_F="$TMP/worktree-fresh-state"
mkdir -p "$WTST_F"
F_TABS="$TMP/worktree-fresh-tabs.json"
F_PANES="$TMP/worktree-fresh-panes.json"
F_CLOSE="$TMP/worktree-fresh-close.log"
jq -n '[{tab_id:"t-fresh-root",label:"wt-fresh",workspace_id:"ws-wt-wt-fresh"}]' >"$F_TABS"
jq -n --arg cwd "$PWD" '[{pane_id:"p-fresh-root",tab_id:"t-fresh-root",workspace_id:"ws-wt-wt-fresh",cwd:"/nonexistent"},
  {pane_id:"p-boss",tab_id:"t-boss",workspace_id:"ws-1",cwd:$cwd}]' >"$F_PANES"
out="$(HERDR_TABS_JSON="$F_TABS" HERDR_PANES_JSON="$F_PANES" \
  HERDR_TAB_CLOSE_LOG="$F_CLOSE" run_boss_state "$WTST_F" \
  dispatch wt-fresh --project "$P_WTF" --worktree)"
check_eq "fresh dispatch: started" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "fresh dispatch: no tab closed" "0" \
  "$([ -f "$F_CLOSE" ] && wc -l <"$F_CLOSE" | tr -d ' ' || printf 0)"

# 64. A merge conflict aborts, keeps the worktree and names the path.
P_WTC="$TMP/project-worktree-conflict"
make_git_project "$P_WTC"
make_change "$P_WTC" wt-conflict '- [ ] 1.1 Code.'
plan_commit "$P_WTC" wt-conflict >/dev/null
WTST_C="$TMP/worktree-conflict-state"
mkdir -p "$WTST_C"
out="$(run_boss_state "$WTST_C" dispatch wt-conflict --project "$P_WTC" --worktree)"
WTC="$(printf '%s' "$out" | jq -r '.worktree')"
if [ -z "$WTC" ] || [ ! -d "$WTC" ]; then bad "worktree conflict: no worktree"; WTC="$TMP/missing-worktree"; fi
printf 'worktree\n' >"$WTC/README.md"
git -C "$WTC" add README.md; git -C "$WTC" commit -qm worktree
printf 'base-edit\n' >"$P_WTC/README.md"
git -C "$P_WTC" add README.md; git -C "$P_WTC" commit -qm base
CSF="$WTST_C/applies/$(run_lib sha1_hex "$P_WTC")-wt-conflict.json"
err="$(HERDR_LIVE_PANES=pane-wt-conflict run_boss_fail_state "$WTST_C" \
  finish wt-conflict --project "$P_WTC")"
check_contains "merge conflict: code" "merge_conflict" "$err"
check_contains "merge conflict: path" "README.md" "$err"
check_eq "merge conflict: state kept" "conflict" "$(jq -r '.merge_state' "$CSF")"
check_eq "merge conflict: worktree kept" "1" "$([ -d "$WTC" ] && printf 1 || printf 0)"
check_eq "merge conflict: branch kept" "1" \
  "$(git -C "$P_WTC" branch --list 'boss/wt-conflict' | wc -l | tr -d ' ')"
check_eq "merge conflict: base clean" "" "$(git -C "$P_WTC" status --porcelain)"
check_eq "merge conflict: base content" "base-edit" "$(cat "$P_WTC/README.md")"

# 65. A red integration test keeps the state; a second finish retries.
P_WTT="$TMP/project-worktree-test"
make_git_project "$P_WTT"
make_change "$P_WTT" wt-test '- [ ] 1.1 Code.'
printf 'code\n' >"$P_WTT/code.txt"
git -C "$P_WTT" add code.txt; git -C "$P_WTT" commit -qm code
plan_commit "$P_WTT" wt-test >/dev/null
WTCONF="$TMP/worktree-test.toml"
printf 'default = "opencode"\n[projects]\nwt-test = "%s"\n[tests]\nwt-test = "test ! -f \\"$FAIL_MARKER\\""\n[runners.opencode]\nkind = "opencode"\nargs = []\napply = "/opsx-apply {change}"\n[missions]\nworktrees = "auto"\n' "$P_WTT" >"$WTCONF"
WTST_T="$TMP/worktree-test-state"
mkdir -p "$WTST_T"
out="$(BOSS_CONFIG="$WTCONF" run_boss_state "$WTST_T" dispatch wt-test --project "$P_WTT" --worktree)"
WTT="$(printf '%s' "$out" | jq -r '.worktree')"
if [ -z "$WTT" ] || [ ! -d "$WTT" ]; then bad "worktree test: no worktree"; WTT="$TMP/missing-worktree"; fi
printf 'tested\n' >"$WTT/tested.txt"
git -C "$WTT" add -A; git -C "$WTT" commit -qm "tested work"
TSF="$WTST_T/applies/$(run_lib sha1_hex "$P_WTT")-wt-test.json"
FAIL_MARKER="$TMP/worktree-test-fail-marker"
touch "$FAIL_MARKER"
err="$(BOSS_CONFIG="$WTCONF" HERDR_LIVE_PANES=pane-wt-test run_boss_fail_state "$WTST_T" \
  finish wt-test --project "$P_WTT")"
check_contains "merge test: red code" "merge_test_failed" "$err"
check_eq "merge test: merged" "true" "$(jq -r '.merged' "$TSF")"
check_eq "merge test: state" "test_failed" "$(jq -r '.merge_state' "$TSF")"
check_eq "merge test: result" "fail" "$(jq -r '.merge_test' "$TSF")"
check_eq "merge test: base has change" "tested" "$(cat "$P_WTT/tested.txt")"
rm -f "$FAIL_MARKER"
out="$(BOSS_CONFIG="$WTCONF" run_boss_state "$WTST_T" finish wt-test --project "$P_WTT")"
check_eq "merge test: retry finishes" "finished" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "merge test: retry removed worktree" "0" "$([ -e "$WTT" ] && printf 1 || printf 0)"
check_eq "merge test: retry removed state" "0" "$([ -f "$TSF" ] && printf 1 || printf 0)"

# 65a. The test gate configuration forms, precedence and invalid values are
# read by review. One project is registered under one name per fixture, so the
# path lookup is unambiguous.
P_TG="$TMP/project-test-gate"
make_git_project "$P_TG"
printf 'test:\n\t@printf "detected\\n"\n' >"$P_TG/Makefile"
git -C "$P_TG" add Makefile; git -C "$P_TG" commit -qm makefile
for tg_change in tg-legacy tg-table tg-detected tg-env tg-default tg-fail tg-missing tg-invalid \
  tg-count tg-zero tg-nocount; do
  make_change "$P_TG" "$tg_change" '- [ ] 1.1 Code.'
done
TG_CONF="$TMP/test-gate.toml"
TGST="$TMP/test-gate-state"
for tg_change in tg-legacy tg-table tg-detected tg-env tg-default tg-fail tg-missing tg-invalid \
  tg-count tg-zero tg-nocount; do
  make_review_state "$TGST" "$P_TG" "$tg_change"
done
tg_config() {
  {
    printf 'default = "opencode"\n[projects]\ntg = "%s"\n' "$P_TG"
    printf '%s\n' "$1"
    printf '[runners.opencode]\nkind = "opencode"\nargs = []\napply = "/opsx-apply {change}"\n'
  } >"$TG_CONF"
}
tg_review() {
  local change="$1"
  BOSS_CONFIG="$TG_CONF" run_boss_state "$TGST" review "$change" --project "$P_TG" --json
}

tg_config '[tests]
tg = "printf legacy"'
out="$(tg_review tg-legacy)"
check_eq "test gate: legacy command" "printf legacy" "$(printf '%s' "$out" | jq -r '.quality.tests.command')"
check_eq "test gate: legacy passes" "pass" "$(printf '%s' "$out" | jq -r '.quality.tests.result')"
check_eq "test gate: legacy default budget" "300" "$(printf '%s' "$out" | jq -r '.quality.tests.timeout_s')"

tg_config '[tests.tg]
command = "printf start; sleep 2"
timeout_s = 1'
out="$(tg_review tg-table)"
check_eq "test gate: table command" "printf start; sleep 2" "$(printf '%s' "$out" | jq -r '.quality.tests.command')"
check_eq "test gate: table timeout result" "timeout" "$(printf '%s' "$out" | jq -r '.quality.tests.result')"
check_eq "test gate: table budget" "1" "$(printf '%s' "$out" | jq -r '.quality.tests.timeout_s')"
TG_LOG="$(printf '%s' "$out" | jq -r '.quality.tests.log')"
check_eq "test gate: timeout log exists" "1" "$([ -f "$TG_LOG" ] && printf 1 || printf 0)"
check_contains "test gate: timeout log has output" "start" "$(cat "$TG_LOG" 2>/dev/null)"

tg_config '[tests.tg]
timeout_s = 10'
out="$(tg_review tg-detected)"
check_eq "test gate: timeout-only uses detected command" "make test" "$(printf '%s' "$out" | jq -r '.quality.tests.command')"
check_eq "test gate: timeout-only budget" "10" "$(printf '%s' "$out" | jq -r '.quality.tests.timeout_s')"
check_eq "test gate: timeout-only passes" "pass" "$(printf '%s' "$out" | jq -r '.quality.tests.result')"

tg_config '[tests.tg]
command = "printf hi"
timeout_s = 1'
out="$(BOSS_CONFIG="$TG_CONF" BOSS_REVIEW_TEST_TIMEOUT_S=7 run_boss_state "$TGST" review tg-env --project "$P_TG" --json)"
check_eq "test gate: explicit env wins" "7" "$(printf '%s' "$out" | jq -r '.quality.tests.timeout_s')"

tg_config '[tests]
tg = "printf default"'
out="$(tg_review tg-default)"
check_eq "test gate: default budget" "300" "$(printf '%s' "$out" | jq -r '.quality.tests.timeout_s')"

# 65b. The executed test count is reported when the output carries one; zero is
# flagged as an empty gate instead of reading as green evidence.
tg_config '[tests.tg]
command = "printf \"42 passed in 1.2s\\n\""
timeout_s = 5'
out="$(tg_review tg-count)"
check_eq "test count: parsed" "42" "$(printf '%s' "$out" | jq -r '.quality.tests.executed')"
check_eq "test count: not zero" "false" "$(printf '%s' "$out" | jq -r '.quality.tests.zero')"
check_contains "test count: shown in text" "42 executed" \
  "$(BOSS_CONFIG="$TG_CONF" run_boss_state "$TGST" review tg-count --project "$P_TG" 2>/dev/null)"

tg_config '[tests.tg]
command = "printf \"Ran 0 tests in 0.001s\\n\""
timeout_s = 5'
out="$(tg_review tg-zero)"
check_eq "test count: zero parsed" "0" "$(printf '%s' "$out" | jq -r '.quality.tests.executed')"
check_eq "test count: zero flagged" "true" "$(printf '%s' "$out" | jq -r '.quality.tests.zero')"
check_contains "test count: zero flagged in text" "0 tests executed" \
  "$(BOSS_CONFIG="$TG_CONF" run_boss_state "$TGST" review tg-zero --project "$P_TG" 2>/dev/null)"

tg_config '[tests.tg]
command = "printf \"all good\\n\""
timeout_s = 5'
out="$(tg_review tg-nocount)"
check_eq "test count: absent is null" "null" "$(printf '%s' "$out" | jq -r '.quality.tests.executed')"
check_eq "test count: absent is not zero" "false" "$(printf '%s' "$out" | jq -r '.quality.tests.zero')"

tg_config '[tests.tg]
command = "exit 1"
timeout_s = 5'
out="$(tg_review tg-fail)"
check_eq "test gate: red result" "fail" "$(printf '%s' "$out" | jq -r '.quality.tests.result')"
check_eq "test gate: red budget" "5" "$(printf '%s' "$out" | jq -r '.quality.tests.timeout_s')"

tg_config '[tests.tg]
command = "no-such-boss-test-command"
timeout_s = 5'
out="$(tg_review tg-missing)"
check_eq "test gate: missing command is test_command_missing" "test_command_missing" "$(printf '%s' "$out" | jq -r '.quality.tests.result')"
check_eq "test gate: missing command reported as null" "null" "$(printf '%s' "$out" | jq -r '.quality.tests.command')"

for tg_bad in 0 -1 '"abc"'; do
  tg_config "[tests.tg]
timeout_s = $tg_bad"
  err="$(BOSS_CONFIG="$TG_CONF" run_boss_fail_state "$TGST" review tg-invalid --project "$P_TG" --json)"
  check_contains "test gate: invalid budget $tg_bad" "invalid_test_timeout" "$err"
  check_contains "test gate: invalid budget names project $tg_bad" "$P_TG" "$err"
done

# 65a.1 Detection knows the repository conventions, and the manifest checks keep
# precedence over them. Each case is its own project so nothing is added after a
# review has seen it.
td_detect() {
  local project="$1" change="$2" name="$3" state="$4"
  printf 'default = "opencode"\n[projects]\n%s = "%s"\n[tests.%s]\ntimeout_s = 30\n[runners.opencode]\nkind = "opencode"\nargs = []\napply = "/opsx-apply {change}"\n' \
    "$name" "$project" "$name" >"$TMP/test-detect-$name.toml"
  BOSS_CONFIG="$TMP/test-detect-$name.toml" run_boss_state "$state" review "$change" --project "$project" --json
}

TDST="$TMP/test-detect-state"
P_TDR="$TMP/project-test-detect-runsh"
make_git_project "$P_TDR"
mkdir -p "$P_TDR/tests"
printf '#!/bin/sh\nprintf "suite ok\\n"\n' >"$P_TDR/tests/run.sh"
chmod +x "$P_TDR/tests/run.sh"
git -C "$P_TDR" add tests/run.sh; git -C "$P_TDR" commit -qm "convention suite"
make_change "$P_TDR" td-runsh '- [ ] 1.1 Code.'
make_review_state "$TDST" "$P_TDR" td-runsh
out="$(td_detect "$P_TDR" td-runsh tdr "$TDST")"
check_eq "test detect: tests/run.sh" "./tests/run.sh" "$(printf '%s' "$out" | jq -r '.quality.tests.command')"
check_eq "test detect: tests/run.sh passes" "pass" "$(printf '%s' "$out" | jq -r '.quality.tests.result')"

P_TDM="$TMP/project-test-detect-manifest"
make_git_project "$P_TDM"
mkdir -p "$P_TDM/tests"
printf '#!/bin/sh\nprintf "convention suite\\n"\n' >"$P_TDM/tests/run.sh"
chmod +x "$P_TDM/tests/run.sh"
printf 'test:\n\t@printf "manifest suite\\n"\n' >"$P_TDM/Makefile"
git -C "$P_TDM" add tests/run.sh Makefile; git -C "$P_TDM" commit -qm "manifest and convention suite"
make_change "$P_TDM" td-manifest '- [ ] 1.1 Code.'
make_review_state "$TDST" "$P_TDM" td-manifest
out="$(td_detect "$P_TDM" td-manifest tdm "$TDST")"
check_eq "test detect: manifest wins over tests/run.sh" "make test" "$(printf '%s' "$out" | jq -r '.quality.tests.command')"

P_TDS="$TMP/project-test-detect-script"
make_git_project "$P_TDS"
mkdir -p "$P_TDS/scripts"
printf '#!/bin/sh\nprintf "script suite\\n"\n' >"$P_TDS/scripts/test.sh"
chmod +x "$P_TDS/scripts/test.sh"
git -C "$P_TDS" add scripts/test.sh; git -C "$P_TDS" commit -qm "script suite"
make_change "$P_TDS" td-script '- [ ] 1.1 Code.'
make_review_state "$TDST" "$P_TDS" td-script
out="$(td_detect "$P_TDS" td-script tds "$TDST")"
check_eq "test detect: scripts/test.sh" "./scripts/test.sh" "$(printf '%s' "$out" | jq -r '.quality.tests.command')"
check_eq "test detect: scripts/test.sh passes" "pass" "$(printf '%s' "$out" | jq -r '.quality.tests.result')"

P_TDN="$TMP/project-test-detect-nonexec"
make_git_project "$P_TDN"
mkdir -p "$P_TDN/tests"
printf '#!/bin/sh\nprintf "not a suite\\n"\n' >"$P_TDN/tests/run.sh"
chmod -x "$P_TDN/tests/run.sh"
git -C "$P_TDN" add tests/run.sh; git -C "$P_TDN" commit -qm "non-executable suite"
make_change "$P_TDN" td-nonexec '- [ ] 1.1 Code.'
make_review_state "$TDST" "$P_TDN" td-nonexec
out="$(td_detect "$P_TDN" td-nonexec tdn "$TDST")"
check_eq "test detect: non-executable tests/run.sh is not a suite" "null" \
  "$(printf '%s' "$out" | jq -r '.quality.tests.command')"
check_eq "test detect: non-executable suite is not_run" "not_run" "$(printf '%s' "$out" | jq -r '.quality.tests.result')"

# 65b. Output capture: a bounded tail and an empty-output command.
TG_TAIL_LOG="$TMP/test-gate-tail.log"
awk 'BEGIN { for (i = 1; i <= 100; i++) print i }' >"$TG_TAIL_LOG"
check_eq "test gate: tail is bounded to 40 lines" "40" "$(run_lib test_output_tail "$TG_TAIL_LOG" 40 | wc -l | tr -d ' ')"
TM_LOG="$TMP/test-gate-empty.log"
TM_RESULT="$(run_lib test_gate_run "$TMP" "true" 5 "$TM_LOG")"
check_eq "test gate: empty output passes" "pass" "$TM_RESULT"
check_eq "test gate: empty output still has a log" "1" "$([ -f "$TM_LOG" ] && printf 1 || printf 0)"
check_eq "test gate: empty output tail is empty" "" "$(run_lib test_output_tail "$TM_LOG" 40)"

# 65c. A finish timeout keeps the worktree and state, records the budget and
# output, and a retry with a larger budget reruns only the test and cleans up.
P_TGTO="$TMP/project-test-timeout"
make_git_project "$P_TGTO"
make_change "$P_TGTO" tg-slow '- [ ] 1.1 Code.'
plan_commit "$P_TGTO" tg-slow >/dev/null
TGTO_CONF="$TMP/test-timeout.toml"
printf 'default = "opencode"\n[projects]\ntg-slow = "%s"\n[tests.tg-slow]\ncommand = "printf started; sleep 2"\ntimeout_s = 1\n[runners.opencode]\nkind = "opencode"\nargs = []\napply = "/opsx-apply {change}"\n[missions]\nworktrees = "auto"\n' "$P_TGTO" >"$TGTO_CONF"
TGTO_ST="$TMP/test-timeout-state"
mkdir -p "$TGTO_ST"
out="$(BOSS_CONFIG="$TGTO_CONF" run_boss_state "$TGTO_ST" dispatch tg-slow --project "$P_TGTO" --worktree)"
TGTO_WT="$(printf '%s' "$out" | jq -r '.worktree')"
if [ -z "$TGTO_WT" ] || [ ! -d "$TGTO_WT" ]; then bad "test gate: no worktree"; TGTO_WT="$TMP/missing-worktree"; fi
printf 'tested\n' >"$TGTO_WT/tested.txt"
git -C "$TGTO_WT" add -A; git -C "$TGTO_WT" commit -qm "tested work"
TGTO_SF="$TGTO_ST/applies/$(run_lib sha1_hex "$P_TGTO")-tg-slow.json"
err="$(BOSS_CONFIG="$TGTO_CONF" HERDR_LIVE_PANES=pane-tg-slow run_boss_fail_state "$TGTO_ST" finish tg-slow --project "$P_TGTO")"
check_contains "test gate: timeout code" "merge_test_timeout" "$err"
check_contains "test gate: timeout names budget" "1s" "$err"
check_eq "test gate: timeout state" "test_timeout" "$(jq -r '.merge_state' "$TGTO_SF")"
check_eq "test gate: timeout test result" "timeout" "$(jq -r '.merge_test' "$TGTO_SF")"
check_eq "test gate: timeout merged" "true" "$(jq -r '.merged' "$TGTO_SF")"
check_eq "test gate: timeout timestamp recorded" "1" \
  "$([ -n "$(jq -r '.merge_test_at // empty' "$TGTO_SF")" ] && printf 1 || printf 0)"
TGTO_LOG="$(jq -r '.merge_test_output.path' "$TGTO_SF")"
check_eq "test gate: timeout log recorded" "1" "$([ -f "$TGTO_LOG" ] && printf 1 || printf 0)"
check_contains "test gate: timeout tail" "started" "$(jq -r '.merge_test_output.tail' "$TGTO_SF")"
check_eq "test gate: timeout keeps worktree" "1" "$([ -d "$TGTO_WT" ] && printf 1 || printf 0)"
check_eq "test gate: timeout base has change" "tested" "$(cat "$P_TGTO/tested.txt")"
TGTO_HEAD="$(git -C "$P_TGTO" rev-parse HEAD)"
out="$(BOSS_CONFIG="$TGTO_CONF" BOSS_REVIEW_TEST_TIMEOUT_S=10 run_boss_state "$TGTO_ST" finish tg-slow --project "$P_TGTO")"
check_eq "test gate: retry finishes" "finished" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "test gate: retry does not merge again" "$TGTO_HEAD" "$(git -C "$P_TGTO" rev-parse HEAD)"
check_eq "test gate: retry removes worktree" "0" "$([ -e "$TGTO_WT" ] && printf 1 || printf 0)"
check_eq "test gate: retry removes state" "0" "$([ -f "$TGTO_SF" ] && printf 1 || printf 0)"

# 65c2. The base-checkout finish path uses the same gate: a red test keeps
# test_failed, a timeout keeps test_timeout, and a larger budget finishes.
P_TGB="$TMP/project-test-base-timeout"
make_git_project "$P_TGB"
make_change "$P_TGB" tgb '- [ ] 1.1 Code.'
TGB_MARKER="$TMP/test-base-fail-marker"
TGB_CONF="$TMP/test-base-timeout.toml"
printf 'default = "opencode"\n[projects]\ntgb = "%s"\n[tests.tgb]\ncommand = "if [ -f '\''%s'\'' ]; then exit 1; else sleep 2; fi"\ntimeout_s = 1\n[runners.opencode]\nkind = "opencode"\nargs = []\napply = "/opsx-apply {change}"\n' "$P_TGB" "$TGB_MARKER" >"$TGB_CONF"
TGB_ST="$TMP/test-base-timeout-state"
mkdir -p "$TGB_ST"
out="$(BOSS_CONFIG="$TGB_CONF" run_boss_state "$TGB_ST" dispatch tgb --project "$P_TGB")"
check_eq "test gate base: dispatch is base checkout" "null" "$(printf '%s' "$out" | jq -r '.worktree')"
TGB_SF="$TGB_ST/applies/$(run_lib sha1_hex "$P_TGB")-tgb.json"
touch "$TGB_MARKER"
err="$(BOSS_CONFIG="$TGB_CONF" run_boss_fail_state "$TGB_ST" finish tgb --project "$P_TGB")"
check_contains "test gate base: red code" "merge_test_failed" "$err"
check_eq "test gate base: red state" "test_failed" "$(jq -r '.merge_state' "$TGB_SF")"
check_eq "test gate base: red result" "fail" "$(jq -r '.merge_test' "$TGB_SF")"
check_eq "test gate base: red log recorded" "1" \
  "$([ -f "$(jq -r '.merge_test_output.path' "$TGB_SF")" ] && printf 1 || printf 0)"
rm -f "$TGB_MARKER"
err="$(BOSS_CONFIG="$TGB_CONF" run_boss_fail_state "$TGB_ST" finish tgb --project "$P_TGB")"
check_contains "test gate base: timeout code" "merge_test_timeout" "$err"
check_eq "test gate base: timeout state" "test_timeout" "$(jq -r '.merge_state' "$TGB_SF")"
check_eq "test gate base: timeout result" "timeout" "$(jq -r '.merge_test' "$TGB_SF")"
out="$(BOSS_CONFIG="$TGB_CONF" BOSS_REVIEW_TEST_TIMEOUT_S=10 run_boss_state "$TGB_ST" finish tgb --project "$P_TGB")"
check_eq "test gate base: retry finishes" "finished" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "test gate base: retry removes state" "0" "$([ -f "$TGB_SF" ] && printf 1 || printf 0)"


# 65f. Shared suite lock core: flock, holder metadata, wait report, crash
# release, missing flock and opt-out.
SLK_HOLDER_SCRIPT="$TMP/suite-holder.sh"
cat >"$SLK_HOLDER_SCRIPT" <<'EOF'
#!/usr/bin/env bash
. "$1/runtime/bin/boss-lib.sh"
suite_lock_acquire "$2" "$3" "$4" || exit 1
printf '%s\n' "$$" >"$5"
if [ -n "${6:-}" ]; then sleep "$6"; exit 0; fi
exec sleep 60
EOF
SLK_TRY_SCRIPT="$TMP/suite-try.sh"
cat >"$SLK_TRY_SCRIPT" <<'EOF'
#!/usr/bin/env bash
. "$1/runtime/bin/boss-lib.sh"
suite_lock_acquire "$2" "$3" "$4" "${5:-1}"
EOF
slk_start_holder() {
  local st="$1" conf="$2" proj="$3" change="$4" cmd="$5" ready="$6" dur="${7:-}"
  rm -f "$ready"
  env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$conf" BOSS_STATE_DIR="$st" \
    BOSS_SUITE_LOCK=on BOSS_SUITE_LOCK_TIMEOUT_S=5 \
    bash "$SLK_HOLDER_SCRIPT" "$ROOT" "$proj" "$change" "$cmd" "$ready" "$dur" >/dev/null 2>&1 &
  SLK_HOLDER_PID=$!
  local i=0
  while [ ! -s "$ready" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
  if [ ! -s "$ready" ]; then bad "suite lock helper: holder did not start"; fi
}
slk_stop_holder() {
  local pid="${1:-${SLK_HOLDER_PID:-}}"
  [ -n "$pid" ] || return 0
  kill -9 "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}
slk_boss_nh() {
  local st="$1" conf="$2"; shift 2
  env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$conf" BOSS_STATE_DIR="$st" HERDR_ENV=0 \
    bash "$ROOT/runtime/bin/boss" "$@"
}

SLK_CORE_ST="$TMP/suite-lock-core-state"
SLK_CORE_CONF="$TMP/suite-lock-core.toml"
printf 'default = "opencode"\n[runners.opencode]\nkind = "opencode"\nargs = []\napply = "/opsx-apply {change}"\n' >"$SLK_CORE_CONF"
SLK_CORE_READY="$TMP/suite-lock-core.ready"
slk_start_holder "$SLK_CORE_ST" "$SLK_CORE_CONF" "proj-holder" "hold-change" "holder-command" "$SLK_CORE_READY"
SLK_HOLDER_JSON="$(cat "$SLK_CORE_ST/locks/suite.lock" 2>/dev/null || true)"
check_eq "suite lock: holder pid" "$SLK_HOLDER_PID" "$(printf '%s' "$SLK_HOLDER_JSON" | jq -r '.pid')"
check_eq "suite lock: holder project" "proj-holder" "$(printf '%s' "$SLK_HOLDER_JSON" | jq -r '.project')"
check_eq "suite lock: holder change" "hold-change" "$(printf '%s' "$SLK_HOLDER_JSON" | jq -r '.change')"
check_eq "suite lock: holder command" "holder-command" "$(printf '%s' "$SLK_HOLDER_JSON" | jq -r '.command')"
check_eq "suite lock: holder boot id present" "1" \
  "$(printf '%s' "$SLK_HOLDER_JSON" | jq -r '(.boot_id // "") != "" | if . then 1 else 0 end')"
check_eq "suite lock: holder started_at present" "1" \
  "$(printf '%s' "$SLK_HOLDER_JSON" | jq -r '(.started_at // "") != "" | if . then 1 else 0 end')"
SLK_TRY_ERR="$(env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$SLK_CORE_CONF" BOSS_STATE_DIR="$SLK_CORE_ST" \
  BOSS_SUITE_LOCK=on bash "$SLK_TRY_SCRIPT" "$ROOT" "proj-2" "change-2" "cmd-2" 1 2>&1)"; SLK_TRY_RC=$?
check_eq "suite lock: held lock refuses second holder" "1" "$SLK_TRY_RC"
check_contains "suite lock: busy code" "suite_busy" "$SLK_TRY_ERR"
check_contains "suite lock: waiting reports holder project" "project=proj-holder" "$SLK_TRY_ERR"
check_contains "suite lock: waiting reports holder change" "change=hold-change" "$SLK_TRY_ERR"
check_contains "suite lock: waiting reports holder pid" "pid=$SLK_HOLDER_PID" "$SLK_TRY_ERR"
check_contains "suite lock: waiting reports holder start" "started_at=" "$SLK_TRY_ERR"
check_contains "suite lock: waiting message" "waiting for suite lock held by" "$SLK_TRY_ERR"
slk_stop_holder
sleep 0.2
if env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$SLK_CORE_CONF" BOSS_STATE_DIR="$SLK_CORE_ST" \
    BOSS_SUITE_LOCK=on bash "$SLK_TRY_SCRIPT" "$ROOT" "proj-3" "change-3" "cmd-3" 1 >/dev/null 2>&1; then ok
else bad "suite lock: killed holder did not release the lock"; fi

# Missing flock while the lock is enabled fails before running tests; the
# opt-out needs neither flock nor the lock file.
SLK_HIDE="$TMP/suite-no-flock-path"; mkdir -p "$SLK_HIDE"
for slk_tool in env bash dirname tr jq python3 tee mktemp mkdir cat sed grep cut date timeout rm; do
  slk_where="$(command -v "$slk_tool" 2>/dev/null || true)"
  [ -n "$slk_where" ] && ln -sf "$slk_where" "$SLK_HIDE/$slk_tool"
done
P_SLKFLOCK="$TMP/project-suite-flock"
make_project "$P_SLKFLOCK"
SLK_FLOCK_MARK="$TMP/suite-flock-ran"
SLK_FLOCK_CONF="$TMP/suite-flock.toml"
cat >"$SLK_FLOCK_CONF" <<EOF
default = "opencode"
[projects]
slkflock = "$P_SLKFLOCK"
[tests.slkflock]
command = "printf ran > '$SLK_FLOCK_MARK'; printf suite-ok"
timeout_s = 5
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_FLOCK_ST="$TMP/suite-flock-state"
SLK_FLOCK_ERR="$(env PATH="$SLK_HIDE" HOME="$TMP" BOSS_CONFIG="$SLK_FLOCK_CONF" BOSS_STATE_DIR="$SLK_FLOCK_ST" \
  HERDR_ENV=0 "$SLK_HIDE/bash" "$ROOT/runtime/bin/boss" test slkflock --project slkflock --json 2>&1)"; SLK_FLOCK_RC=$?
check_eq "suite lock: missing flock exit code" "1" "$SLK_FLOCK_RC"
check_contains "suite lock: missing flock code" "suite_lock_unavailable" "$SLK_FLOCK_ERR"
check_eq "suite lock: missing flock runs no test" "0" "$([ -e "$SLK_FLOCK_MARK" ] && printf 1 || printf 0)"
SLK_FLOCK_OFF_ERR="$TMP/suite-flock-off.err"
SLK_FLOCK_OUT="$(env PATH="$SLK_HIDE" HOME="$TMP" BOSS_CONFIG="$SLK_FLOCK_CONF" BOSS_STATE_DIR="$SLK_FLOCK_ST" \
  BOSS_SUITE_LOCK=off HERDR_ENV=0 "$SLK_HIDE/bash" "$ROOT/runtime/bin/boss" test slkflock --project slkflock --json 2>"$SLK_FLOCK_OFF_ERR")"; SLK_FLOCK_OFF_RC=$?
check_eq "suite lock: off without flock runs" "0" "$SLK_FLOCK_OFF_RC"
check_eq "suite lock: off without flock result" "pass" "$(printf '%s' "$SLK_FLOCK_OUT" | jq -r '.result')"
check_eq "suite lock: off reports disabled" "false" "$(printf '%s' "$SLK_FLOCK_OUT" | jq -r '.lock.enabled')"
check_eq "suite lock: off ran test" "1" "$([ -e "$SLK_FLOCK_MARK" ] && printf 1 || printf 0)"

# 65g. Doctor and status show the lock state and holder; opt-out is not a
# warning; env overrides config; the README snippet parses with [tests.<p>].
P_SLKDOC="$TMP/project-suite-doc"
make_project "$P_SLKDOC"
make_change "$P_SLKDOC" doc-chg '- [ ] 1.1 Code.'
SLK_DOC_CONF_OFF="$TMP/suite-doc-off.toml"
cat >"$SLK_DOC_CONF_OFF" <<EOF
default = "opencode"
[projects]
slkdoc = "$P_SLKDOC"
[tests]
suite_lock = false
[tests.slkdoc]
command = "printf doc-off"
timeout_s = 5
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_DOC_CONF_ON="$TMP/suite-doc-on.toml"
cat >"$SLK_DOC_CONF_ON" <<EOF
default = "opencode"
[projects]
slkdoc = "$P_SLKDOC"
[tests.slkdoc]
command = "printf doc-on"
timeout_s = 5
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_DOC_ST="$TMP/suite-doc-state"
slk_doc_doctor() {
  BOSS_CONFIG="$1" HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_DOC_ST" doctor --project slkdoc --json 2>/dev/null
}
slk_doc="$(slk_doc_doctor "$SLK_DOC_CONF_OFF")"
check_eq "suite lock doctor: off check ok" "ok" \
  "$(printf '%s' "$slk_doc" | jq -r '.checks[] | select(.id=="suite_lock") | .status')"
check_eq "suite lock doctor: off hint" "off" \
  "$(printf '%s' "$slk_doc" | jq -r '.checks[] | select(.id=="suite_lock") | .hint')"
slk_doc_text="$(BOSS_CONFIG="$SLK_DOC_CONF_OFF" HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_DOC_ST" doctor --project slkdoc 2>/dev/null)"
check_contains "suite lock doctor: text off" "suite_lock: off" "$slk_doc_text"
slk_status_json="$(BOSS_CONFIG="$SLK_DOC_CONF_OFF" HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_DOC_ST" status --json 2>/dev/null)"
check_eq "suite lock status: off enabled" "false" "$(printf '%s' "$slk_status_json" | jq -r '.suite_lock.enabled')"
check_eq "suite lock status: off holder null" "true" "$(printf '%s' "$slk_status_json" | jq -r '.suite_lock.holder == null')"
slk_status_text="$(BOSS_CONFIG="$SLK_DOC_CONF_OFF" HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_DOC_ST" status 2>/dev/null)"
check_contains "suite lock status: text off" "suite_lock: off" "$slk_status_text"
slk_doc="$(BOSS_CONFIG="$SLK_DOC_CONF_OFF" BOSS_SUITE_LOCK=on HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_DOC_ST" doctor --project slkdoc --json 2>/dev/null)"
check_contains "suite lock env: on overrides config off" "on" \
  "$(printf '%s' "$slk_doc" | jq -r '.checks[] | select(.id=="suite_lock") | .hint')"
slk_doc="$(BOSS_CONFIG="$SLK_DOC_CONF_ON" BOSS_SUITE_LOCK=off HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_DOC_ST" doctor --project slkdoc --json 2>/dev/null)"
check_eq "suite lock env: off overrides config on" "off" \
  "$(printf '%s' "$slk_doc" | jq -r '.checks[] | select(.id=="suite_lock") | .hint')"
slk_doc="$(BOSS_CONFIG="$SLK_DOC_CONF_OFF" BOSS_SUITE_LOCK=1 HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_DOC_ST" doctor --project slkdoc --json 2>/dev/null)"
check_contains "suite lock env: 1 enables" "on" \
  "$(printf '%s' "$slk_doc" | jq -r '.checks[] | select(.id=="suite_lock") | .hint')"
slk_doc="$(BOSS_CONFIG="$SLK_DOC_CONF_ON" BOSS_SUITE_LOCK=0 HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_DOC_ST" doctor --project slkdoc --json 2>/dev/null)"
check_eq "suite lock env: 0 disables" "off" \
  "$(printf '%s' "$slk_doc" | jq -r '.checks[] | select(.id=="suite_lock") | .hint')"
SLK_DOC_READY="$TMP/suite-doc-holder.ready"
slk_start_holder "$SLK_DOC_ST" "$SLK_DOC_CONF_ON" "proj-holder" "hold-change" "hold-command" "$SLK_DOC_READY"
slk_doc="$(slk_doc_doctor "$SLK_DOC_CONF_ON")"
check_eq "suite lock doctor: held status ok" "ok" \
  "$(printf '%s' "$slk_doc" | jq -r '.checks[] | select(.id=="suite_lock") | .status')"
slk_doc_hint="$(printf '%s' "$slk_doc" | jq -r '.checks[] | select(.id=="suite_lock") | .hint')"
check_contains "suite lock doctor: held shows on" "on (holder:" "$slk_doc_hint"
check_contains "suite lock doctor: held project" "project=proj-holder" "$slk_doc_hint"
check_contains "suite lock doctor: held change" "change=hold-change" "$slk_doc_hint"
check_contains "suite lock doctor: held pid" "pid=$SLK_HOLDER_PID" "$slk_doc_hint"
check_contains "suite lock doctor: held start" "started_at=" "$slk_doc_hint"
slk_status_json="$(BOSS_CONFIG="$SLK_DOC_CONF_ON" HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_DOC_ST" status --json 2>/dev/null)"
check_eq "suite lock status: held enabled" "true" "$(printf '%s' "$slk_status_json" | jq -r '.suite_lock.enabled')"
check_eq "suite lock status: held project" "proj-holder" "$(printf '%s' "$slk_status_json" | jq -r '.suite_lock.holder.project')"
check_eq "suite lock status: held change" "hold-change" "$(printf '%s' "$slk_status_json" | jq -r '.suite_lock.holder.change')"
check_eq "suite lock status: held pid" "$SLK_HOLDER_PID" "$(printf '%s' "$slk_status_json" | jq -r '.suite_lock.holder.pid')"
slk_status_text="$(BOSS_CONFIG="$SLK_DOC_CONF_ON" HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_DOC_ST" status 2>/dev/null)"
check_contains "suite lock status: text held" "suite_lock: on (holder:" "$slk_status_text"
check_contains "suite lock status: text holder change" "change=hold-change" "$slk_status_text"
slk_stop_holder
slk_status_json="$(BOSS_CONFIG="$SLK_DOC_CONF_ON" HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_DOC_ST" status --json 2>/dev/null)"
check_eq "suite lock status: crash holder is null" "true" \
  "$(printf '%s' "$slk_status_json" | jq -r '.suite_lock.holder == null')"

# The README snippet parses together with existing [tests.<project>] tables.
SLK_README_SNIPPET="$(awk '/^### Shared suite lock/{f=1} f && /^```toml$/{inb=1; next} inb && /^```$/{exit} inb{print}' "$ROOT/README.md")"
check_contains "suite lock README: key" "suite_lock = false" "$SLK_README_SNIPPET"
check_contains "suite lock README: project table" "[tests.shop]" "$SLK_README_SNIPPET"
check_contains "suite lock README: env opt-out" "BOSS_SUITE_LOCK=off" "$(cat "$ROOT/README.md")"
check_contains "suite lock README: fast server" "fast server" "$(cat "$ROOT/README.md")"
SLK_README_CONF="$TMP/suite-lock-readme.toml"
{
  printf 'default = "opencode"\n[projects]\ntg = "%s"\n' "$P_TG"
  printf '%s\n' "$SLK_README_SNIPPET"
  printf '[runners.opencode]\nkind = "opencode"\nargs = []\napply = "/opsx-apply {change}"\n'
} >"$SLK_README_CONF"
slk_cfg_out="$(BOSS_CONFIG="$SLK_README_CONF" run_boss config-json 2>/dev/null)"
check_eq "suite lock README: suite_lock parses" "false" "$(printf '%s' "$slk_cfg_out" | jq -r '.tests.suite_lock')"
check_eq "suite lock README: project table coexists" "npx vitest run" \
  "$(printf '%s' "$slk_cfg_out" | jq -r '.tests.shop.command')"

# 65h. boss test: worktree vs checkout, JSON/lock fields, no Herdr claim,
# streaming, exit codes and test_command_missing.
P_SLKWT="$TMP/project-suite-test-base"
make_project "$P_SLKWT"
make_change "$P_SLKWT" wt-chg '- [ ] 1.1 Code.'
SLK_TEST_WT="$TMP/suite-test-worktree"
mkdir -p "$SLK_TEST_WT/tests" "$SLK_TEST_WT/openspec/changes"
printf '#!/bin/sh\nprintf "worktree-ran\\n"\n' >"$SLK_TEST_WT/tests/run.sh"
chmod +x "$SLK_TEST_WT/tests/run.sh"
SLK_TEST_CONF="$TMP/suite-test.toml"
cat >"$SLK_TEST_CONF" <<EOF
default = "opencode"
[projects]
slktest = "$P_SLKWT"
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_TEST_ST="$TMP/suite-test-state"
mkdir -p "$SLK_TEST_ST/applies"
jq -n --arg p "$P_SLKWT" --arg w "$SLK_TEST_WT" --arg c "wt-chg" \
  '{change:$c,project:$p,worktree:$w,agent:"apply-wt-chg",pane_id:null,tab_id:null,workspace_id:"ws-1",waiter_pid:null,merge_state:"none",merged:false,merge_test:"not_run"}' \
  >"$SLK_TEST_ST/applies/$(run_lib sha1_hex "$P_SLKWT")-wt-chg.json"
SLK_TEST_ERR="$TMP/suite-test.err"
SLK_TEST_OUT="$(slk_boss_nh "$SLK_TEST_ST" "$SLK_TEST_CONF" test wt-chg --project slktest --json 2>"$SLK_TEST_ERR")"; SLK_TEST_RC=$?
check_eq "boss test: worktree exit code" "0" "$SLK_TEST_RC"
check_eq "boss test: worktree result" "pass" "$(printf '%s' "$SLK_TEST_OUT" | jq -r '.result')"
check_eq "boss test: worktree command" "./tests/run.sh" "$(printf '%s' "$SLK_TEST_OUT" | jq -r '.command')"
check_eq "boss test: worktree root" "$(run_lib canonical_path "$SLK_TEST_WT")" \
  "$(printf '%s' "$SLK_TEST_OUT" | jq -r '.root')"
check_eq "boss test: worktree timeout" "300" "$(printf '%s' "$SLK_TEST_OUT" | jq -r '.timeout_s')"
check_eq "boss test: worktree exit_code" "0" "$(printf '%s' "$SLK_TEST_OUT" | jq -r '.exit_code')"
check_eq "boss test: worktree log exists" "1" \
  "$([ -f "$(printf '%s' "$SLK_TEST_OUT" | jq -r '.log')" ] && printf 1 || printf 0)"
check_contains "boss test: worktree streamed output" "worktree-ran" "$(cat "$SLK_TEST_ERR")"
check_eq "boss test: lock enabled" "true" "$(printf '%s' "$SLK_TEST_OUT" | jq -r '.lock.enabled')"
check_eq "boss test: lock acquired" "true" "$(printf '%s' "$SLK_TEST_OUT" | jq -r '.lock.acquired')"
check_eq "boss test: lock path" "$SLK_TEST_ST/locks/suite.lock" "$(printf '%s' "$SLK_TEST_OUT" | jq -r '.lock.path')"
check_eq "boss test: lock wait default" "3600" "$(printf '%s' "$SLK_TEST_OUT" | jq -r '.lock.wait_timeout_s')"
check_eq "boss test: no Herdr claim" "0" "$([ -e "$SLK_TEST_ST/bosses" ] && printf 1 || printf 0)"
SLK_TEST_OUT="$(cd "$SLK_TEST_WT" && env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$SLK_TEST_CONF" \
  BOSS_STATE_DIR="$SLK_TEST_ST" HERDR_ENV=0 bash "$ROOT/runtime/bin/boss" test wt-chg --json 2>/dev/null)"
check_eq "boss test: from worktree maps base" "$(run_lib canonical_path "$SLK_TEST_WT")" \
  "$(printf '%s' "$SLK_TEST_OUT" | jq -r '.root')"
check_eq "boss test: from worktree result" "pass" "$(printf '%s' "$SLK_TEST_OUT" | jq -r '.result')"

P_SLKMISS="$TMP/project-suite-missing"
make_project "$P_SLKMISS"
SLK_MISS_CONF="$TMP/suite-missing.toml"
cat >"$SLK_MISS_CONF" <<EOF
default = "opencode"
[projects]
slkmiss = "$P_SLKMISS"
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_MISS_ST="$TMP/suite-missing-state"
SLK_MISS_ERR="$(slk_boss_nh "$SLK_MISS_ST" "$SLK_MISS_CONF" test --project slkmiss --json 2>&1)"; SLK_MISS_RC=$?
check_eq "boss test: missing command exit code" "1" "$SLK_MISS_RC"
check_contains "boss test: missing command code" "test_command_missing" "$SLK_MISS_ERR"
check_eq "boss test: missing command opens no lock" "0" \
  "$([ -e "$SLK_MISS_ST/locks/suite.lock" ] && printf 1 || printf 0)"

P_SLKRUN="$TMP/project-suite-run"
make_project "$P_SLKRUN"
SLK_RUN_CONF="$TMP/suite-run.toml"
cat >"$SLK_RUN_CONF" <<EOF
default = "opencode"
[projects]
slkrun = "$P_SLKRUN"
[tests.slkrun]
command = "printf out; printf err >&2"
timeout_s = 5
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_RUN_ST="$TMP/suite-run-state"
SLK_RUN_ERR="$TMP/suite-run.err"
SLK_RUN_OUT="$(BOSS_SUITE_LOCK_TIMEOUT_S=5 slk_boss_nh "$SLK_RUN_ST" "$SLK_RUN_CONF" test --project slkrun --json 2>"$SLK_RUN_ERR")"; SLK_RUN_RC=$?
check_eq "boss test: base checkout exit code" "0" "$SLK_RUN_RC"
check_eq "boss test: base checkout result" "pass" "$(printf '%s' "$SLK_RUN_OUT" | jq -r '.result')"
check_eq "boss test: base checkout root" "$(run_lib canonical_path "$P_SLKRUN")" \
  "$(printf '%s' "$SLK_RUN_OUT" | jq -r '.root')"
check_eq "boss test: base checkout command" "printf out; printf err >&2" \
  "$(printf '%s' "$SLK_RUN_OUT" | jq -r '.command')"
check_eq "boss test: base checkout timeout_s" "5" "$(printf '%s' "$SLK_RUN_OUT" | jq -r '.timeout_s')"
check_eq "boss test: env lock wait timeout" "5" "$(printf '%s' "$SLK_RUN_OUT" | jq -r '.lock.wait_timeout_s')"
check_contains "boss test: streamed stdout json" "out" "$(cat "$SLK_RUN_ERR")"
check_contains "boss test: streamed stderr json" "err" "$(cat "$SLK_RUN_ERR")"
SLK_RUN_STREAM="$(slk_boss_nh "$SLK_RUN_ST" "$SLK_RUN_CONF" test --project slkrun 2>/dev/null)"
check_contains "boss test: non-json streamed output" "outerr" "$SLK_RUN_STREAM"
sed -i 's/command = "printf out; printf err >&2"/command = "exit 1"/' "$SLK_RUN_CONF" 2>/dev/null \
  || python3 - "$SLK_RUN_CONF" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read().replace('command = "printf out; printf err >&2"', 'command = "exit 1"')
open(p, "w").write(s)
PY
SLK_RUN_OUT="$(slk_boss_nh "$SLK_RUN_ST" "$SLK_RUN_CONF" test --project slkrun --json 2>/dev/null)"; SLK_RUN_RC=$?
check_eq "boss test: fail exit code" "1" "$SLK_RUN_RC"
check_eq "boss test: fail result" "fail" "$(printf '%s' "$SLK_RUN_OUT" | jq -r '.result')"
check_eq "boss test: fail json exit_code" "1" "$(printf '%s' "$SLK_RUN_OUT" | jq -r '.exit_code')"
cat >"$SLK_RUN_CONF" <<EOF
default = "opencode"
[projects]
slkrun = "$P_SLKRUN"
[tests.slkrun]
command = "printf start; sleep 2"
timeout_s = 1
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_RUN_OUT="$(slk_boss_nh "$SLK_RUN_ST" "$SLK_RUN_CONF" test --project slkrun --json 2>/dev/null)"; SLK_RUN_RC=$?
check_eq "boss test: timeout exit code" "124" "$SLK_RUN_RC"
check_eq "boss test: timeout result" "timeout" "$(printf '%s' "$SLK_RUN_OUT" | jq -r '.result')"
check_eq "boss test: timeout json exit_code" "124" "$(printf '%s' "$SLK_RUN_OUT" | jq -r '.exit_code')"
check_contains "boss test: timeout log" "start" "$(cat "$(printf '%s' "$SLK_RUN_OUT" | jq -r '.log')" 2>/dev/null)"
if env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$SLK_RUN_CONF" BOSS_STATE_DIR="$SLK_RUN_ST" \
    BOSS_SUITE_LOCK=on bash "$SLK_TRY_SCRIPT" "$ROOT" "p" "c" "cmd" 0 >/dev/null 2>&1; then ok
else bad "boss test: lock not released after timeout"; fi

# 65i. boss test lock semantics: two concurrent runs serialize; busy waits and
# fails with suite_busy; disabled lock runs unlocked; env wins over config.
P_SLKSER="$TMP/project-suite-serialize"
make_project "$P_SLKSER"
SLK_SER_ORDER="$TMP/suite-serialize-order"
mkdir -p "$P_SLKSER/tests"
cat >"$P_SLKSER/tests/run.sh" <<EOF
#!/bin/sh
printf 'start %s\n' "\$\$" >> "$SLK_SER_ORDER"
sleep 1
printf 'end %s\n' "\$\$" >> "$SLK_SER_ORDER"
EOF
chmod +x "$P_SLKSER/tests/run.sh"
SLK_SER_CONF="$TMP/suite-serialize.toml"
cat >"$SLK_SER_CONF" <<EOF
default = "opencode"
[projects]
slkser = "$P_SLKSER"
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_SER_ST="$TMP/suite-serialize-state"
(slk_boss_nh "$SLK_SER_ST" "$SLK_SER_CONF" test --project slkser --json >"$TMP/slk-ser1.out" 2>"$TMP/slk-ser1.err"; printf '%s' "$?" >"$TMP/slk-ser1.rc") &
SLK_SER_P1=$!
(slk_boss_nh "$SLK_SER_ST" "$SLK_SER_CONF" test --project slkser --json >"$TMP/slk-ser2.out" 2>"$TMP/slk-ser2.err"; printf '%s' "$?" >"$TMP/slk-ser2.rc") &
SLK_SER_P2=$!
wait "$SLK_SER_P1" "$SLK_SER_P2"
check_eq "suite lock serialize: first rc" "0" "$(cat "$TMP/slk-ser1.rc" 2>/dev/null)"
check_eq "suite lock serialize: second rc" "0" "$(cat "$TMP/slk-ser2.rc" 2>/dev/null)"
check_eq "suite lock serialize: first result" "pass" "$(jq -r '.result' "$TMP/slk-ser1.out" 2>/dev/null)"
check_eq "suite lock serialize: second result" "pass" "$(jq -r '.result' "$TMP/slk-ser2.out" 2>/dev/null)"
check_eq "suite lock serialize: order lines" "4" "$(wc -l <"$SLK_SER_ORDER" 2>/dev/null | tr -d ' ')"
check_eq "suite lock serialize: start,end,start,end" "start end start end" \
  "$(awk '{printf "%s%s", $1, (NR==4 ? "" : " ")}' "$SLK_SER_ORDER" 2>/dev/null)"

P_SLKBUSY="$TMP/project-suite-busy"
make_project "$P_SLKBUSY"
SLK_BUSY_MARK="$TMP/suite-busy-ran"
SLK_BUSY_CONF="$TMP/suite-busy.toml"
cat >"$SLK_BUSY_CONF" <<EOF
default = "opencode"
[projects]
slkbusy = "$P_SLKBUSY"
[tests.slkbusy]
command = "printf ran > '$SLK_BUSY_MARK'; printf busy-ok"
timeout_s = 5
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_BUSY_OFF_CONF="$TMP/suite-busy-off.toml"
cat >"$SLK_BUSY_OFF_CONF" <<EOF
default = "opencode"
[projects]
slkbusy = "$P_SLKBUSY"
[tests]
suite_lock = false
[tests.slkbusy]
command = "printf ran > '$SLK_BUSY_MARK'; printf busy-ok"
timeout_s = 5
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_BUSY_ST="$TMP/suite-busy-state"
SLK_BUSY_READY="$TMP/suite-busy-holder.ready"
slk_start_holder "$SLK_BUSY_ST" "$SLK_BUSY_CONF" "proj-busy" "hold-busy" "apply-suite" "$SLK_BUSY_READY"
rm -f "$SLK_BUSY_MARK"
SLK_BUSY_ERR="$TMP/suite-busy.err"
SLK_BUSY_OUT="$(BOSS_CONFIG="$SLK_BUSY_CONF" BOSS_SUITE_LOCK_TIMEOUT_S=1 \
  slk_boss_nh "$SLK_BUSY_ST" "$SLK_BUSY_CONF" test slkbusy --project slkbusy --json 2>"$SLK_BUSY_ERR")"; SLK_BUSY_RC=$?
check_eq "boss test busy: exit code" "1" "$SLK_BUSY_RC"
check_contains "boss test busy: code" "suite_busy" "$(cat "$SLK_BUSY_ERR")"
check_contains "boss test busy: waiting message" "waiting for suite lock held by" "$(cat "$SLK_BUSY_ERR")"
check_contains "boss test busy: holder project" "project=proj-busy" "$(cat "$SLK_BUSY_ERR")"
check_contains "boss test busy: holder change" "change=hold-busy" "$(cat "$SLK_BUSY_ERR")"
check_contains "boss test busy: holder pid" "pid=$SLK_HOLDER_PID" "$(cat "$SLK_BUSY_ERR")"
check_eq "boss test busy: ran no test" "0" "$([ -e "$SLK_BUSY_MARK" ] && printf 1 || printf 0)"
SLK_BUSY_OUT="$(BOSS_CONFIG="$SLK_BUSY_OFF_CONF" BOSS_SUITE_LOCK_TIMEOUT_S=0 \
  slk_boss_nh "$SLK_BUSY_ST" "$SLK_BUSY_OFF_CONF" test slkbusy --project slkbusy --json 2>"$SLK_BUSY_ERR")"; SLK_BUSY_RC=$?
check_eq "boss test disabled: runs unlocked" "0" "$SLK_BUSY_RC"
check_eq "boss test disabled: result" "pass" "$(printf '%s' "$SLK_BUSY_OUT" | jq -r '.result')"
check_eq "boss test disabled: lock false" "false" "$(printf '%s' "$SLK_BUSY_OUT" | jq -r '.lock.enabled')"
check_eq "boss test disabled: no lock path" "null" "$(printf '%s' "$SLK_BUSY_OUT" | jq -r '.lock.path')"
check_eq "boss test disabled: not acquired" "false" "$(printf '%s' "$SLK_BUSY_OUT" | jq -r '.lock.acquired')"
check_eq "boss test disabled: ran test" "1" "$([ -e "$SLK_BUSY_MARK" ] && printf 1 || printf 0)"
check_not_contains "boss test disabled: no wait" "waiting for suite lock" "$(cat "$SLK_BUSY_ERR")"
rm -f "$SLK_BUSY_MARK"
SLK_BUSY_ON_ERR="$(BOSS_CONFIG="$SLK_BUSY_OFF_CONF" BOSS_SUITE_LOCK=on BOSS_SUITE_LOCK_TIMEOUT_S=1 \
  slk_boss_nh "$SLK_BUSY_ST" "$SLK_BUSY_OFF_CONF" test slkbusy --project slkbusy --json 2>&1)"; SLK_BUSY_RC=$?
check_eq "boss test env: on wins over config off" "1" "$SLK_BUSY_RC"
check_contains "boss test env: on suites busy" "suite_busy" "$SLK_BUSY_ON_ERR"
check_eq "boss test env: on ran no test" "0" "$([ -e "$SLK_BUSY_MARK" ] && printf 1 || printf 0)"
SLK_BUSY_OUT="$(BOSS_CONFIG="$SLK_BUSY_CONF" BOSS_SUITE_LOCK=off BOSS_SUITE_LOCK_TIMEOUT_S=0 \
  slk_boss_nh "$SLK_BUSY_ST" "$SLK_BUSY_CONF" test slkbusy --project slkbusy --json 2>"$SLK_BUSY_ERR")"; SLK_BUSY_RC=$?
check_eq "boss test env: off wins over config on" "0" "$SLK_BUSY_RC"
check_eq "boss test env: off result" "pass" "$(printf '%s' "$SLK_BUSY_OUT" | jq -r '.result')"
check_eq "boss test env: off lock false" "false" "$(printf '%s' "$SLK_BUSY_OUT" | jq -r '.lock.enabled')"
slk_stop_holder

# 65j. boss finish holds the suite lock across the merge and the base test;
# suite_busy stops before merging; normal pass/fail/timeout release it; lock
# wait is not counted against the test timeout; opt-out skips the lock.
P_SLKFIN="$TMP/project-suite-finish"
make_git_project "$P_SLKFIN"
make_change "$P_SLKFIN" slk-fin '- [ ] 1.1 Code.'
plan_commit "$P_SLKFIN" slk-fin >/dev/null
SLK_FIN_CONF="$TMP/suite-fin.toml"
cat >"$SLK_FIN_CONF" <<EOF
default = "opencode"
[projects]
slkfin = "$P_SLKFIN"
[tests.slkfin]
command = "printf finish-passed"
timeout_s = 5
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
[missions]
worktrees = "auto"
EOF
SLK_FIN_ST="$TMP/suite-fin-state"; mkdir -p "$SLK_FIN_ST"
SLK_FIN_OUT="$(BOSS_CONFIG="$SLK_FIN_CONF" run_boss_state "$SLK_FIN_ST" dispatch slk-fin --project slkfin --worktree)"
SLK_FIN_WT="$(printf '%s' "$SLK_FIN_OUT" | jq -r '.worktree')"
if [ -z "$SLK_FIN_WT" ] || [ ! -d "$SLK_FIN_WT" ]; then bad "suite finish: no worktree"; SLK_FIN_WT="$TMP/missing-suite-fin-wt"; fi
printf 'fin\n' >"$SLK_FIN_WT/fin.txt"
git -C "$SLK_FIN_WT" add -A 2>/dev/null; git -C "$SLK_FIN_WT" commit -qm "finish work" 2>/dev/null
SLK_FIN_SF="$SLK_FIN_ST/applies/$(run_lib sha1_hex "$P_SLKFIN")-slk-fin.json"
SLK_FIN_HEAD="$(git -C "$P_SLKFIN" rev-parse HEAD)"
SLK_FIN_READY="$TMP/suite-fin-holder.ready"
slk_start_holder "$SLK_FIN_ST" "$SLK_FIN_CONF" "$P_SLKFIN" "slk-fin" "finish-suite" "$SLK_FIN_READY"
SLK_FIN_ERR="$(BOSS_CONFIG="$SLK_FIN_CONF" BOSS_SUITE_LOCK_TIMEOUT_S=1 \
  HERDR_LIVE_PANES=pane-slk-fin run_boss_fail_state "$SLK_FIN_ST" finish slk-fin --project "$P_SLKFIN")"; SLK_FIN_RC=$?
check_eq "suite finish busy: exit code" "1" "$SLK_FIN_RC"
check_contains "suite finish busy: code" "suite_busy" "$SLK_FIN_ERR"
check_eq "suite finish busy: base not merged" "$SLK_FIN_HEAD" "$(git -C "$P_SLKFIN" rev-parse HEAD)"
check_eq "suite finish busy: base has no change file" "0" "$([ -e "$P_SLKFIN/fin.txt" ] && printf 1 || printf 0)"
check_eq "suite finish busy: state untouched merge_state" "none" "$(jq -r '.merge_state' "$SLK_FIN_SF" 2>/dev/null)"
check_eq "suite finish busy: state untouched merged" "false" "$(jq -r '.merged' "$SLK_FIN_SF" 2>/dev/null)"
check_eq "suite finish busy: worktree kept" "1" "$([ -d "$SLK_FIN_WT" ] && printf 1 || printf 0)"
slk_stop_holder
sleep 0.2
SLK_FIN_OUT="$(BOSS_CONFIG="$SLK_FIN_CONF" run_boss_state "$SLK_FIN_ST" finish slk-fin --project "$P_SLKFIN")"
check_eq "suite finish: pass finishes" "finished" "$(printf '%s' "$SLK_FIN_OUT" | jq -r '.status')"
check_eq "suite finish: pass merged base" "1" "$([ -e "$P_SLKFIN/fin.txt" ] && printf 1 || printf 0)"
check_eq "suite finish: pass removes worktree" "0" "$([ -e "$SLK_FIN_WT" ] && printf 1 || printf 0)"
check_eq "suite finish: pass removes state" "0" "$([ -f "$SLK_FIN_SF" ] && printf 1 || printf 0)"
if env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$SLK_FIN_CONF" BOSS_STATE_DIR="$SLK_FIN_ST" \
    BOSS_SUITE_LOCK=on bash "$SLK_TRY_SCRIPT" "$ROOT" "p" "c" "cmd" 0 >/dev/null 2>&1; then ok
else bad "suite finish: lock not released after pass"; fi

# Finish fail and timeout leave the state and release the lock.
P_SLKFINB="$TMP/project-suite-finish-base"
make_project "$P_SLKFINB"
make_change "$P_SLKFINB" slk-finb '- [ ] 1.1 Code.'
SLK_FINB_CONF="$TMP/suite-fin-base.toml"
cat >"$SLK_FINB_CONF" <<EOF
default = "opencode"
[projects]
slkfinb = "$P_SLKFINB"
[tests.slkfinb]
command = "exit 1"
timeout_s = 5
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_FINB_ST="$TMP/suite-fin-base-state"; mkdir -p "$SLK_FINB_ST"
SLK_FINB_OUT="$(BOSS_CONFIG="$SLK_FINB_CONF" run_boss_state "$SLK_FINB_ST" dispatch slk-finb --project "$P_SLKFINB")"
check_eq "suite finish base: dispatch base checkout" "null" "$(printf '%s' "$SLK_FINB_OUT" | jq -r '.worktree')"
SLK_FINB_SF="$SLK_FINB_ST/applies/$(run_lib sha1_hex "$P_SLKFINB")-slk-finb.json"
SLK_FINB_ERR="$(BOSS_CONFIG="$SLK_FINB_CONF" run_boss_fail_state "$SLK_FINB_ST" finish slk-finb --project "$P_SLKFINB")"
check_contains "suite finish fail: code" "merge_test_failed" "$SLK_FINB_ERR"
if env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$SLK_FINB_CONF" BOSS_STATE_DIR="$SLK_FINB_ST" \
    BOSS_SUITE_LOCK=on bash "$SLK_TRY_SCRIPT" "$ROOT" "p" "c" "cmd" 0 >/dev/null 2>&1; then ok
else bad "suite finish: lock not released after fail"; fi
cat >"$SLK_FINB_CONF" <<EOF
default = "opencode"
[projects]
slkfinb = "$P_SLKFINB"
[tests.slkfinb]
command = "printf start; sleep 2"
timeout_s = 1
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_FINB_ERR="$(BOSS_CONFIG="$SLK_FINB_CONF" run_boss_fail_state "$SLK_FINB_ST" finish slk-finb --project "$P_SLKFINB")"
check_contains "suite finish timeout: code" "merge_test_timeout" "$SLK_FINB_ERR"
if env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$SLK_FINB_CONF" BOSS_STATE_DIR="$SLK_FINB_ST" \
    BOSS_SUITE_LOCK=on bash "$SLK_TRY_SCRIPT" "$ROOT" "p" "c" "cmd" 0 >/dev/null 2>&1; then ok
else bad "suite finish: lock not released after timeout"; fi

# Lock wait does not count against the test timeout.
P_SLKFINW="$TMP/project-suite-finish-wait"
make_git_project "$P_SLKFINW"
make_change "$P_SLKFINW" slk-finw '- [ ] 1.1 Code.'
plan_commit "$P_SLKFINW" slk-finw >/dev/null
SLK_FINW_CONF="$TMP/suite-fin-wait.toml"
cat >"$SLK_FINW_CONF" <<EOF
default = "opencode"
[projects]
slkfinw = "$P_SLKFINW"
[tests.slkfinw]
command = "sleep 1; printf waited-then-passed"
timeout_s = 2
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
[missions]
worktrees = "auto"
EOF
SLK_FINW_ST="$TMP/suite-fin-wait-state"; mkdir -p "$SLK_FINW_ST"
SLK_FINW_OUT="$(BOSS_CONFIG="$SLK_FINW_CONF" run_boss_state "$SLK_FINW_ST" dispatch slk-finw --project slkfinw --worktree)"
SLK_FINW_WT="$(printf '%s' "$SLK_FINW_OUT" | jq -r '.worktree')"
if [ -z "$SLK_FINW_WT" ] || [ ! -d "$SLK_FINW_WT" ]; then bad "suite finish wait: no worktree"; SLK_FINW_WT="$TMP/missing-suite-finw-wt"; fi
printf 'wait\n' >"$SLK_FINW_WT/wait.txt"
git -C "$SLK_FINW_WT" add -A 2>/dev/null; git -C "$SLK_FINW_WT" commit -qm "wait work" 2>/dev/null
SLK_FINW_READY="$TMP/suite-finw-holder.ready"
slk_start_holder "$SLK_FINW_ST" "$SLK_FINW_CONF" "$P_SLKFINW" "slk-finw" "waiter-suite" "$SLK_FINW_READY" 2
SLK_FINW_ERR="$TMP/suite-finw.err"
SLK_FINW_OUT="$(BOSS_CONFIG="$SLK_FINW_CONF" BOSS_SUITE_LOCK_TIMEOUT_S=10 \
  run_boss_state "$SLK_FINW_ST" finish slk-finw --project "$P_SLKFINW" 2>"$SLK_FINW_ERR")"
SLK_FINW_RC=$?
check_contains "suite finish wait: reports holder" "waiting for suite lock held by" "$(cat "$SLK_FINW_ERR")"
check_eq "suite finish wait: lock wait does not count as test timeout" "finished" \
  "$(printf '%s' "$SLK_FINW_OUT" | jq -r '.status')"
wait "$SLK_HOLDER_PID" 2>/dev/null || true

# Finish opt-out with config suite_lock = false while another suite holds the
# lock.
P_SLKFINOFF="$TMP/project-suite-finish-off"
make_project "$P_SLKFINOFF"
make_change "$P_SLKFINOFF" slk-finoff '- [ ] 1.1 Code.'
SLK_FINOFF_CONF="$TMP/suite-fin-off.toml"
cat >"$SLK_FINOFF_CONF" <<EOF
default = "opencode"
[projects]
slkfinoff = "$P_SLKFINOFF"
[tests]
suite_lock = false
[tests.slkfinoff]
command = "printf off-ok"
timeout_s = 5
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_FINOFF_ST="$TMP/suite-fin-off-state"; mkdir -p "$SLK_FINOFF_ST"
BOSS_CONFIG="$SLK_FINOFF_CONF" run_boss_state "$SLK_FINOFF_ST" dispatch slk-finoff --project "$P_SLKFINOFF" >/dev/null
SLK_FINOFF_READY="$TMP/suite-finoff-holder.ready"
slk_start_holder "$SLK_FINOFF_ST" "$SLK_FINOFF_CONF" "other" "other-change" "other-suite" "$SLK_FINOFF_READY"
SLK_FINOFF_OUT="$(BOSS_CONFIG="$SLK_FINOFF_CONF" BOSS_SUITE_LOCK_TIMEOUT_S=0 \
  run_boss_state "$SLK_FINOFF_ST" finish slk-finoff --project "$P_SLKFINOFF" 2>/dev/null)"
check_eq "suite finish opt-out: finishes unlocked" "finished" \
  "$(printf '%s' "$SLK_FINOFF_OUT" | jq -r '.status')"
slk_stop_holder

# 65k. boss review holds the suite lock around its test run: waits for an
# apply test, reports suite_busy without a test failure, releases on failure,
# and skips the lock when disabled.
P_SLKREV="$TMP/project-suite-review"
make_project "$P_SLKREV"
make_change "$P_SLKREV" slk-rev '- [ ] 1.1 Code.'
SLK_REV_MARK="$TMP/suite-review-ran"
SLK_REV_CONF="$TMP/suite-review.toml"
cat >"$SLK_REV_CONF" <<EOF
default = "opencode"
[projects]
slkrev = "$P_SLKREV"
[tests.slkrev]
command = "printf review-ran > '$SLK_REV_MARK'; sleep 1; printf review-passed"
timeout_s = 5
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_REV_ST="$TMP/suite-review-state"
make_review_state "$SLK_REV_ST" "$P_SLKREV" slk-rev
SLK_REV_SF="$SLK_REV_ST/applies/$(run_lib sha1_hex "$P_SLKREV")-slk-rev.json"
SLK_REV_READY="$TMP/suite-rev-holder.ready"
slk_start_holder "$SLK_REV_ST" "$SLK_REV_CONF" "$P_SLKREV" "slk-rev" "apply-test" "$SLK_REV_READY" 1.5
SLK_REV_ERR="$TMP/suite-review.err"
SLK_REV_OUT="$(BOSS_CONFIG="$SLK_REV_CONF" BOSS_SUITE_LOCK_TIMEOUT_S=10 \
  HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_REV_ST" review slk-rev --project "$P_SLKREV" --json 2>"$SLK_REV_ERR")"
check_eq "suite review wait: tests pass" "pass" "$(printf '%s' "$SLK_REV_OUT" | jq -r '.quality.tests.result')"
check_contains "suite review wait: waited for holder" "waiting for suite lock held by" "$(cat "$SLK_REV_ERR")"
check_contains "suite review wait: holder named" "change=slk-rev" "$(cat "$SLK_REV_ERR")"
check_eq "suite review wait: test ran after release" "review-ran" "$(cat "$SLK_REV_MARK" 2>/dev/null)"
wait "$SLK_HOLDER_PID" 2>/dev/null || true
if env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$SLK_REV_CONF" BOSS_STATE_DIR="$SLK_REV_ST" \
    BOSS_SUITE_LOCK=on bash "$SLK_TRY_SCRIPT" "$ROOT" "p" "c" "cmd" 0 >/dev/null 2>&1; then ok
else bad "suite review: lock not released after pass"; fi

rm -f "$SLK_REV_MARK"
SLK_REV_READY="$TMP/suite-rev-busy.ready"
slk_start_holder "$SLK_REV_ST" "$SLK_REV_CONF" "$P_SLKREV" "slk-rev" "apply-test" "$SLK_REV_READY"
cp "$SLK_REV_SF" "$TMP/suite-rev-state.before"
SLK_REV_ERR="$(BOSS_CONFIG="$SLK_REV_CONF" BOSS_SUITE_LOCK_TIMEOUT_S=1 \
  HERDR_AGENTS_JSON='[]' run_boss_fail_state "$SLK_REV_ST" review slk-rev --project "$P_SLKREV" --json 2>&1)"
check_contains "suite review busy: code" "suite_busy" "$SLK_REV_ERR"
check_eq "suite review busy: test not run" "0" "$([ -e "$SLK_REV_MARK" ] && printf 1 || printf 0)"
if cmp -s "$SLK_REV_SF" "$TMP/suite-rev-state.before"; then ok; else bad "suite review busy: state changed"; fi
slk_stop_holder

cat >"$SLK_REV_CONF" <<EOF
default = "opencode"
[projects]
slkrev = "$P_SLKREV"
[tests.slkrev]
command = "exit 1"
timeout_s = 5
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_REV_OUT="$(BOSS_CONFIG="$SLK_REV_CONF" BOSS_SUITE_LOCK_TIMEOUT_S=1 \
  HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_REV_ST" review slk-rev --project "$P_SLKREV" --json 2>/dev/null)"
check_eq "suite review fail: tests fail" "fail" "$(printf '%s' "$SLK_REV_OUT" | jq -r '.quality.tests.result')"
if env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$SLK_REV_CONF" BOSS_STATE_DIR="$SLK_REV_ST" \
    BOSS_SUITE_LOCK=on bash "$SLK_TRY_SCRIPT" "$ROOT" "p" "c" "cmd" 0 >/dev/null 2>&1; then ok
else bad "suite review: lock not released after failure"; fi

rm -f "$SLK_REV_MARK"
SLK_REV_OFF_CONF="$TMP/suite-review-off.toml"
cat >"$SLK_REV_OFF_CONF" <<EOF
default = "opencode"
[projects]
slkrev = "$P_SLKREV"
[tests]
suite_lock = false
[tests.slkrev]
command = "printf review-off > '$SLK_REV_MARK'; printf review-off-passed"
timeout_s = 5
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_REV_READY="$TMP/suite-rev-off.ready"
slk_start_holder "$SLK_REV_ST" "$SLK_REV_OFF_CONF" "other" "other-change" "other-suite" "$SLK_REV_READY"
SLK_REV_OUT="$(BOSS_CONFIG="$SLK_REV_OFF_CONF" BOSS_SUITE_LOCK_TIMEOUT_S=0 \
  HERDR_AGENTS_JSON='[]' run_boss_state "$SLK_REV_ST" review slk-rev --project "$P_SLKREV" --json 2>/dev/null)"
check_eq "suite review opt-out: tests pass unlocked" "pass" "$(printf '%s' "$SLK_REV_OUT" | jq -r '.quality.tests.result')"
check_eq "suite review opt-out: test ran" "review-off" "$(cat "$SLK_REV_MARK" 2>/dev/null)"
slk_stop_holder

# 65l. SIGKILL of a live review or finish during its test releases the suite
# lock immediately; no surviving command-substitution shell holds the flock.
slk_crash_boss_exec() {
  local st="$1" conf="$2"; shift 2
  exec env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$conf" BOSS_STATE_DIR="$st" \
    BOSS_LOG_FILE="$TMP/boss.log" \
    HERDR_ENV=1 HERDR_PANE_ID=p-boss HERDR_WORKSPACE_ID=ws-1 \
    HERDR_SOCKET_PATH="$SOCKET" HERDR_LIVE_PANES="" \
    HERDR_AGENTS_JSON='[]' HERDR_TABS_JSON="" HERDR_DEAD_TABS="" \
    HERDR_WORKTREE_MAP="$TMP/herdr-worktrees.jsonl" \
    bash "$ROOT/runtime/bin/boss" "$@"
}
slk_wait_marker() {
  local file="$1" i=0
  while [ ! -s "$file" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
  [ -s "$file" ]
}

P_SLKCR="$TMP/project-suite-crash-review"
make_project "$P_SLKCR"
make_change "$P_SLKCR" slk-crash '- [ ] 1.1 Code.'
SLK_CR_MARK="$TMP/suite-crash-review.started"
SLK_CR_TPID="$TMP/suite-crash-review.testpid"
SLK_CR_CONF="$TMP/suite-crash-review.toml"
cat >"$SLK_CR_CONF" <<EOF
default = "opencode"
[projects]
slkcr = "$P_SLKCR"
[tests.slkcr]
command = "printf '%s' \"\$\$\" > '$SLK_CR_TPID'; printf started > '$SLK_CR_MARK'; exec sleep 8"
timeout_s = 30
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_CR_ST="$TMP/suite-crash-review-state"
make_review_state "$SLK_CR_ST" "$P_SLKCR" slk-crash
rm -f "$SLK_CR_MARK" "$SLK_CR_TPID"
slk_crash_boss_exec "$SLK_CR_ST" "$SLK_CR_CONF" review slk-crash --project "$P_SLKCR" --json \
  >"$TMP/suite-crash-review.out" 2>"$TMP/suite-crash-review.err" &
SLK_CR_PID=$!
if slk_wait_marker "$SLK_CR_MARK"; then ok; else bad "suite crash review: test did not start"; fi
SLK_CR_TESTPID="$(cat "$SLK_CR_TPID" 2>/dev/null || true)"
kill -9 "$SLK_CR_PID" 2>/dev/null || true
wait "$SLK_CR_PID" 2>/dev/null || true
if [ -n "$SLK_CR_TESTPID" ] && kill -0 "$SLK_CR_TESTPID" 2>/dev/null; then ok
else bad "suite crash review: test process was not alive at kill"; fi
if flock -n "$SLK_CR_ST/locks/suite.lock" -c : >/dev/null 2>&1; then ok
else bad "suite crash review: lock still held after SIGKILL"; fi
[ -n "$SLK_CR_TESTPID" ] && kill -TERM "$SLK_CR_TESTPID" 2>/dev/null || true

P_SLKCRF="$TMP/project-suite-crash-finish"
make_project "$P_SLKCRF"
make_change "$P_SLKCRF" slk-crashf '- [ ] 1.1 Code.'
SLK_CRF_MARK="$TMP/suite-crash-finish.started"
SLK_CRF_TPID="$TMP/suite-crash-finish.testpid"
SLK_CRF_CONF="$TMP/suite-crash-finish.toml"
cat >"$SLK_CRF_CONF" <<EOF
default = "opencode"
[projects]
slkcrf = "$P_SLKCRF"
[tests.slkcrf]
command = "printf '%s' \"\$\$\" > '$SLK_CRF_TPID'; printf started > '$SLK_CRF_MARK'; exec sleep 8"
timeout_s = 30
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SLK_CRF_ST="$TMP/suite-crash-finish-state"
mkdir -p "$SLK_CRF_ST"
BOSS_CONFIG="$SLK_CRF_CONF" run_boss_state "$SLK_CRF_ST" dispatch slk-crashf --project "$P_SLKCRF" >/dev/null
rm -f "$SLK_CRF_MARK" "$SLK_CRF_TPID"
slk_crash_boss_exec "$SLK_CRF_ST" "$SLK_CRF_CONF" finish slk-crashf --project "$P_SLKCRF" \
  >"$TMP/suite-crash-finish.out" 2>"$TMP/suite-crash-finish.err" &
SLK_CRF_PID=$!
if slk_wait_marker "$SLK_CRF_MARK"; then ok; else bad "suite crash finish: test did not start"; fi
SLK_CRF_TESTPID="$(cat "$SLK_CRF_TPID" 2>/dev/null || true)"
kill -9 "$SLK_CRF_PID" 2>/dev/null || true
wait "$SLK_CRF_PID" 2>/dev/null || true
if [ -n "$SLK_CRF_TESTPID" ] && kill -0 "$SLK_CRF_TESTPID" 2>/dev/null; then ok
else bad "suite crash finish: test process was not alive at kill"; fi
if flock -n "$SLK_CRF_ST/locks/suite.lock" -c : >/dev/null 2>&1; then ok
else bad "suite crash finish: lock still held after SIGKILL"; fi
[ -n "$SLK_CRF_TESTPID" ] && kill -TERM "$SLK_CRF_TESTPID" 2>/dev/null || true

# 65d. A timed-out apply consumes a slot and status names it separately.
TGC_ST="$TMP/test-timeout-count-state"
mkdir -p "$TGC_ST/applies"
jq -n --arg p "$P_TGTO" '{change:"tg-slow",project:$p,pane_id:null,merge_state:"test_timeout",merged:true,merge_test:"timeout"}' \
  >"$TGC_ST/applies/tg-slow.json"
check_eq "test gate: timeout consumes a slot" "1" \
  "$(HERDR_AGENTS_JSON='[]' run_lib_state "$TGC_ST" open_apply_count)"
TGS_ST="$TMP/test-timeout-status-state"
mkdir -p "$TGS_ST/applies"
TGS_SF="$TGS_ST/applies/$(run_lib sha1_hex "$P_TGTO")-tg-slow.json"
jq -n --arg p "$P_TGTO" '{change:"tg-slow",project:$p,agent:"apply-tg-slow",pane_id:null,tab_id:null,workspace_id:"ws-1",waiter_pid:null,merge_state:"test_timeout",merged:true,merge_test:"timeout"}' \
  >"$TGS_SF"
out="$(HERDR_AGENTS_JSON='[]' run_boss_state "$TGS_ST" status tg-slow --project "$P_TGTO")"
check_contains "test gate: status names timeout" "merge: test_timeout (merged: true, test: timeout)" "$out"

# 65e. The deadline helper keeps a non-zero early exit distinct and enforces
# the fallback with a process-group kill when no timeout(1) is on PATH.
run_lib run_with_deadline 1 sleep 3; TG_RC=$?
check_eq "deadline: GNU path returns 124" "124" "$TG_RC"
run_lib run_with_deadline 5 bash -c 'exit 1'; TG_RC=$?
check_eq "deadline: early failure stays distinct" "1" "$TG_RC"
TG_HIDE="$TMP/no-timeout-path"; mkdir -p "$TG_HIDE"
for tg_tool in bash python3 sleep ps; do
  tg_where="$(command -v "$tg_tool" 2>/dev/null || true)"
  [ -n "$tg_where" ] && ln -sf "$tg_where" "$TG_HIDE/$tg_tool"
done
cat >"$TMP/wd-fallback.sh" <<EOF
#!/usr/bin/env bash
. "$ROOT/runtime/bin/boss-lib.sh"
run_with_deadline 1 bash -c 'sleep 30 & printf "%s" "\$!" >"$TMP/wd-child.pid"; wait'
printf 'rc=%s\n' "\$?"
EOF
chmod +x "$TMP/wd-fallback.sh"
tg_out="$(env PATH="$TG_HIDE" "$TMP/wd-fallback.sh" 2>&1)"
check_eq "deadline: fallback returns 124" "rc=124" "$tg_out"
TG_CHILD="$(cat "$TMP/wd-child.pid" 2>/dev/null || true)"
TG_CHILD_STATE=""
[ -n "$TG_CHILD" ] && TG_CHILD_STATE="$(ps -p "$TG_CHILD" -o stat= 2>/dev/null | tr -d ' ')"
case "$TG_CHILD_STATE" in
  ""|Z*) ok ;;
  *) bad "deadline: fallback left a child behind (state $TG_CHILD_STATE)" ;;
esac


# 66. Park keeps the worktree; resume and retrigger reuse it.
P_WTPARK="$TMP/project-worktree-park"
make_git_project "$P_WTPARK"
make_change "$P_WTPARK" wt-park '- [ ] 1.1 [Nutzer] Konto verknüpfen.'
plan_commit "$P_WTPARK" wt-park >/dev/null
WTST_PA="$TMP/worktree-park-state"
mkdir -p "$WTST_PA"
TAB_PA="$TMP/worktree-park-tab.log"
PROMPT_PA="$TMP/worktree-park-prompt.log"
out="$(HERDR_TAB_CREATE_LOG="$TAB_PA" run_boss_state "$WTST_PA" \
  dispatch wt-park --project "$P_WTPARK" --worktree)"
WTPA="$(printf '%s' "$out" | jq -r '.worktree')"
if [ -z "$WTPA" ] || [ ! -d "$WTPA" ]; then bad "worktree park: no worktree"; WTPA="$TMP/missing-worktree"; fi
PSF="$WTST_PA/applies/$(run_lib sha1_hex "$P_WTPARK")-wt-park.json"
run_boss_state "$WTST_PA" park wt-park --project "$P_WTPARK" >/dev/null
check_eq "worktree park: parked" "true" "$(jq -r '.parked' "$PSF")"
check_eq "worktree park: worktree kept" "1" "$([ -d "$WTPA" ] && printf 1 || printf 0)"
out="$(HERDR_TAB_CREATE_LOG="$TAB_PA" run_boss_state "$WTST_PA" \
  resume wt-park --project "$P_WTPARK" --note "account linked")"
check_eq "worktree resume: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "worktree resume: same worktree" "$WTPA" "$(jq -r '.worktree' "$PSF")"
check_eq "worktree resume: same branch" "boss/wt-park" "$(jq -r '.branch' "$PSF")"
check_eq "worktree resume: one worktree" "1" \
  "$(git -C "$P_WTPARK" worktree list --porcelain | grep -c 'worktrees/.*/wt-park' || true)"
tabs_before="$(wc -l <"$TAB_PA" | tr -d ' ')"
out="$(HERDR_PROMPT_LOG="$PROMPT_PA" HERDR_LIVE_PANES=pane-wt-park \
  run_boss_state "$WTST_PA" retrigger wt-park --project "$P_WTPARK")"
check_eq "worktree retrigger: same agent" "retriggered" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "worktree retrigger: prompt sent" "account linked" "$(cat "$PROMPT_PA")"
check_eq "worktree retrigger: no new tab" "$tabs_before" "$(wc -l <"$TAB_PA" | tr -d ' ')"

# A missing worktree fails instead of falling back to the base checkout.
P_WTMISS="$TMP/project-worktree-missing"
make_git_project "$P_WTMISS"
make_change "$P_WTMISS" wt-miss '- [ ] 1.1 Code.'
MST="$TMP/worktree-missing-state"
mkdir -p "$MST/applies"
jq -n --arg p "$P_WTMISS" --arg w "$TMP/does-not-exist-worktree" \
  '{change:"wt-miss",project:$p,runner:"opencode",agent:"apply-wt-miss",pane_id:null,
    tab_id:null,workspace_id:"ws-1",worktree:$w,branch:"boss/wt-miss",
    worktree_workspace:"ws-wt-wt-miss",base_head:null,waiter_pid:null,parked:true}' \
  >"$MST/applies/$(run_lib sha1_hex "$P_WTMISS")-wt-miss.json"
err="$(run_boss_fail_state "$MST" resume wt-miss --project "$P_WTMISS")"
check_contains "worktree missing: resume" "worktree_missing" "$err"
err="$(run_boss_fail_state "$MST" retrigger wt-miss --project "$P_WTMISS")"
check_contains "worktree missing: retrigger" "worktree_missing" "$err"

# 67. Worktree mode resolution and the mission path.
P_WTALWAYS="$TMP/project-worktree-always"
make_git_project "$P_WTALWAYS"
make_change "$P_WTALWAYS" wt-always '- [ ] 1.1 Code.'
plan_commit "$P_WTALWAYS" wt-always >/dev/null
ACONF2="$TMP/worktree-always.toml"
printf 'default = "opencode"\n[projects]\nwt-always = "%s"\n[runners.opencode]\nkind = "opencode"\nargs = []\napply = "/opsx-apply {change}"\n[missions]\nworktrees = "always"\n' "$P_WTALWAYS" >"$ACONF2"
WTST_A="$TMP/worktree-always-state"
mkdir -p "$WTST_A"
out="$(BOSS_CONFIG="$ACONF2" run_boss_state "$WTST_A" dispatch wt-always --project "$P_WTALWAYS")"
check_contains "worktree mode always: creates" "worktrees/" "$(printf '%s' "$out" | jq -r '.worktree')"
B_WTCHANGE="$TMP/project-worktree-never"
make_git_project "$B_WTCHANGE"
make_change "$B_WTCHANGE" wt-never '- [ ] 1.1 Code.'
plan_commit "$B_WTCHANGE" wt-never >/dev/null
out="$(BOSS_CONFIG="$ACONF2" run_boss_state "$WTST_A" dispatch wt-never --project "$B_WTCHANGE" --no-worktree)"
check_eq "worktree mode always: no-worktree flag wins" "null" "$(printf '%s' "$out" | jq -r '.worktree')"
ICONF2="$TMP/worktree-invalid.toml"
printf 'default = "opencode"\n[runners.opencode]\nkind = "opencode"\nargs = []\napply = "/opsx-apply {change}"\n[missions]\nworktrees = "sometimes"\n' >"$ICONF2"
err="$(BOSS_CONFIG="$ICONF2" run_boss_fail_state "$WTST_A" dispatch wt-never --project "$B_WTCHANGE")"
check_contains "worktree mode invalid" "invalid_worktrees" "$err"

P_WTMISSION="$TMP/project-worktree-mission"
make_git_project "$P_WTMISSION"
make_change "$P_WTMISSION" wt-mission '- [ ] 1.1 Code.'
make_mission "$P_WTMISSION" v1 "- wt-mission"
plan_commit "$P_WTMISSION" wt-mission >/dev/null
WTST_MI="$TMP/worktree-mission-state"
mkdir -p "$WTST_MI"
out="$(run_boss_state "$WTST_MI" mission next v1 --project "$P_WTMISSION" --worktree)"
check_eq "mission next worktree: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "mission next worktree: path" "worktrees/" "$(printf '%s' "$out" | jq -r '.worktree')"

# 68. Doctor reports worktree states, orphans, a dirty base and fixes only
# merged kept worktrees.
P_WTDOC="$TMP/project-worktree-doctor"
make_git_project "$P_WTDOC"
make_change "$P_WTDOC" wt-doc '- [ ] 1.1 Code.'
plan_commit "$P_WTDOC" wt-doc >/dev/null
WTST_D="$TMP/worktree-doctor-state"
mkdir -p "$WTST_D/applies" "$WTST_D/worktrees/$(run_lib sha1_hex "$P_WTDOC")/orphan"
jq -n --arg p "$P_WTDOC" --arg w "$TMP/doctor-missing-worktree" \
  '{change:"wt-doc",project:$p,runner:"opencode",agent:"apply-wt-doc",pane_id:"p-wt-doc",
    tab_id:"t-wt-doc",workspace_id:"ws-wt-wt-doc",worktree:$w,branch:"boss/wt-doc",
    worktree_workspace:"ws-wt-wt-doc",base_head:null,merge_state:"none",merged:false,
    merge_test:"not_run",kept:false,waiter_pid:null}' \
  >"$WTST_D/applies/$(run_lib sha1_hex "$P_WTDOC")-wt-doc.json"
printf 'dirty\n' >"$P_WTDOC/dirty.txt"
doctor="$(run_boss_state "$WTST_D" doctor --project "$P_WTDOC" --json 2>/dev/null)"
check_eq "doctor worktree: missing path" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="worktree_state") | .status')"
check_contains "doctor worktree: names path" "path missing" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="worktree_state") | .hint')"
check_eq "doctor worktree: orphan" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="worktree_orphans") | .status')"
check_eq "doctor worktree: dirty base" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="worktree_base") | .status')"
check_contains "doctor worktree: dirty path" "dirty.txt" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="worktree_base") | .hint')"
rm -f "$P_WTDOC/dirty.txt"
rm -rf "$WTST_D/worktrees/$(run_lib sha1_hex "$P_WTDOC")/orphan"

# --fix removes a merged, kept worktree but leaves an unmerged one.
WT_DOC="$WTST_D/worktrees/$(run_lib sha1_hex "$P_WTDOC")/wt-doc"
git -C "$P_WTDOC" worktree add -q -b boss/wt-doc "$WT_DOC" HEAD
DSF="$WTST_D/applies/$(run_lib sha1_hex "$P_WTDOC")-wt-doc.json"
jq --arg w "$WT_DOC" '.worktree=$w | .merged=true | .kept=true | .merge_state="done"' \
  "$DSF" >"$DSF.tmp" && mv "$DSF.tmp" "$DSF"
printf '{"workspace":"ws-wt-wt-doc","path":"%s","base":"%s"}\n' "$WT_DOC" "$P_WTDOC" \
  >>"$TMP/herdr-worktrees.jsonl"
DOC_TABS="$TMP/worktree-doctor-tabs.json"
DOC_PANES="$TMP/worktree-doctor-panes.json"
DOC_WS="$TMP/worktree-doctor-ws.json"
jq -n '[
  {tab_id:"t-wt-doc",label:"wt-doc",workspace_id:"ws-wt-wt-doc"},
  {tab_id:"t-wt-doc-extra",label:"wt-doc",workspace_id:"ws-wt-wt-doc"},
  {tab_id:"t-base-doc",label:"wt-doc",workspace_id:"ws-1"}
]' >"$DOC_TABS"
jq -n --arg wt "$WT_DOC" --arg base "$P_WTDOC" --arg cwd "$PWD" '[
  {pane_id:"p-wt-doc",tab_id:"t-wt-doc",workspace_id:"ws-wt-wt-doc",cwd:$wt},
  {pane_id:"p-wt-doc-extra",tab_id:"t-wt-doc-extra",workspace_id:"ws-wt-wt-doc",cwd:$wt},
  {pane_id:"p-base-doc",tab_id:"t-base-doc",workspace_id:"ws-1",cwd:$base},
  {pane_id:"p-boss",tab_id:"t-boss",workspace_id:"ws-1",cwd:$cwd}
]' >"$DOC_PANES"
jq -n --arg p "$P_WTDOC" '[{workspace_id:"ws-1",worktree:{checkout_path:$p}}]' >"$DOC_WS"
REMOVE_DOC="$TMP/worktree-doctor-remove.log"
CLOSE_DOC="$TMP/worktree-doctor-tab-close.log"
DOC_FIX="$(HERDR_TABS_JSON="$DOC_TABS" HERDR_PANES_JSON="$DOC_PANES" \
  HERDR_WORKSPACES_JSON="$DOC_WS" HERDR_TAB_CLOSE_LOG="$CLOSE_DOC" \
  HERDR_WORKTREE_REMOVE_LOG="$REMOVE_DOC" \
  run_boss_state "$WTST_D" doctor --project "$P_WTDOC" --json --fix 2>/dev/null)"
check_eq "doctor fix: merged worktree removed" "0" "$([ -e "$WT_DOC" ] && printf 1 || printf 0)"
check_contains "doctor fix: closed recorded tab" "t-wt-doc" "$(cat "$CLOSE_DOC" 2>/dev/null)"
check_contains "doctor fix: closed stale tab" "t-wt-doc-extra" "$(cat "$CLOSE_DOC" 2>/dev/null)"
check_not_contains "doctor fix: base tab untouched" "t-base-doc" "$(cat "$CLOSE_DOC" 2>/dev/null)"
check_contains "doctor fix: reports closed tabs" "closed apply tabs" \
  "$(printf '%s' "$DOC_FIX" | jq -r '.checks[] | select(.id=="worktree_state") | .hint')"
check_contains "doctor fix: herdr removes by workspace" \
  "--workspace ws-wt-wt-doc" "$(cat "$REMOVE_DOC" 2>/dev/null)"
check_not_contains "doctor fix: no --cwd" "--cwd" "$(cat "$REMOVE_DOC" 2>/dev/null)"
check_not_contains "doctor fix: no --path" "--path" "$(cat "$REMOVE_DOC" 2>/dev/null)"
check_eq "doctor fix: merged state removed" "0" "$([ -f "$DSF" ] && printf 1 || printf 0)"
check_eq "doctor fix: branch removed" "0" \
  "$(git -C "$P_WTDOC" branch --list 'boss/wt-doc' | wc -l | tr -d ' ')"
WT_DOC2="$WTST_D/worktrees/$(run_lib sha1_hex "$P_WTDOC")/wt-unmerged"
mkdir -p "$(dirname "$WT_DOC2")"
git -C "$P_WTDOC" worktree add -q -b boss/wt-unmerged "$WT_DOC2" HEAD
jq -n --arg p "$P_WTDOC" --arg w "$WT_DOC2" \
  '{change:"wt-unmerged",project:$p,runner:"opencode",agent:"apply-wt-unmerged",
    pane_id:"p-wt-unmerged",tab_id:"t-wt-unmerged",workspace_id:"ws-1",worktree:$w,
    branch:"boss/wt-unmerged",worktree_workspace:"ws-1",base_head:null,
    merge_state:"none",merged:false,merge_test:"not_run",kept:true,waiter_pid:null}' \
  >"$WTST_D/applies/$(run_lib sha1_hex "$P_WTDOC")-wt-unmerged.json"
run_boss_state "$WTST_D" doctor --project "$P_WTDOC" --json --fix >/dev/null 2>&1
check_eq "doctor fix: unmerged worktree kept" "1" "$([ -d "$WT_DOC2" ] && printf 1 || printf 0)"

# A state whose worktree and branch are both gone is stale and safely removed.
jq -n --arg p "$P_WTDOC" --arg w "$TMP/doctor-stale-gone" \
  '{change:"wt-stale",project:$p,runner:"opencode",agent:"apply-wt-stale",
    pane_id:null,tab_id:null,workspace_id:null,worktree:$w,branch:"boss/wt-stale",
    worktree_workspace:null,base_head:null,merge_state:"none",merged:false,
    merge_test:"not_run",kept:false,waiter_pid:null}' \
  >"$WTST_D/applies/$(run_lib sha1_hex "$P_WTDOC")-wt-stale.json"
STALE_F="$WTST_D/applies/$(run_lib sha1_hex "$P_WTDOC")-wt-stale.json"
DOC_STALE="$(run_boss_state "$WTST_D" doctor --project "$P_WTDOC" --json --fix 2>/dev/null)"
check_eq "doctor fix: stale state removed" "0" "$([ -f "$STALE_F" ] && printf 1 || printf 0)"
check_contains "doctor fix: names removed state" "removed stale apply states" \
  "$(printf '%s' "$DOC_STALE" | jq -r '.checks[] | select(.id=="worktree_state") | .hint')"
check_contains "doctor fix: never runs init" "boss doctor never runs it" \
  "$(printf '%s' "$DOC_STALE" | jq -r '.checks[] | select(.id=="project_init") | .hint')"
check_eq "doctor fix: writes no init files" "0" \
  "$(if [ -e "$P_WTDOC/.claude" ] || [ -e "$P_WTDOC/.opencode" ]; then printf 1; else printf 0; fi)"

# 69. The documentation and both skills describe the worktree lifecycle.
readme="$(cat "$ROOT/README.md")"
skill="$(cat "$ROOT/vision/SKILL.md")"
for needle in "boss plan commit" "worktrees" "worktree" "merge_conflict" "merge_test_failed"; do
  check_contains "worktree readme: $needle" "$needle" "$readme"
done
for needle in "boss plan commit" "worktree" "merge" "resume"; do
  check_contains "worktree skill: $needle" "$needle" "$skill"
done

# 70. Parallel mission bullets parse touches; none is declared-empty and a
# missing annotation stays undeclared.
P_PAR="$TMP/project-parallel-parse"
make_project "$P_PAR"
make_change "$P_PAR" feat-a '- [ ] 1.1 Code.'
make_change "$P_PAR" feat-b '- [ ] 1.1 Code.'
make_change "$P_PAR" feat-c '- [ ] 1.1 Code.'
make_mission "$P_PAR" v1 $'- feat-a (touches: src/auth, deps)\n- feat-b (touches: none)\n- feat-c'
status="$(run_boss mission status v1 --project "$P_PAR")"
check_eq "touches: list" '["src/auth","deps"]' \
  "$(printf '%s' "$status" | jq -c '.changes[] | select(.change=="feat-a") | .touches')"
check_eq "touches: list declared" "true" \
  "$(printf '%s' "$status" | jq -r '.changes[] | select(.change=="feat-a") | .declared')"
check_eq "touches: none is empty" '[]' \
  "$(printf '%s' "$status" | jq -c '.changes[] | select(.change=="feat-b") | .touches')"
check_eq "touches: none declared" "true" \
  "$(printf '%s' "$status" | jq -r '.changes[] | select(.change=="feat-b") | .declared')"
check_eq "touches: missing undeclared" "false" \
  "$(printf '%s' "$status" | jq -r '.changes[] | select(.change=="feat-c") | .declared')"
check_eq "touches: dependency mirror" '["src/auth","deps"]' \
  "$(printf '%s' "$status" | jq -c '.dependencies[] | select(.name=="feat-a") | .touches')"
check_eq "touches: status still serial" "1" "$(printf '%s' "$status" | jq -r '.max_parallel')"

# 71. max_parallel resolution: config, env override, invalid input and the
# doctor checks for the limit and for missing lock declarations.
PCONF="$TMP/parallel.toml"
printf 'default = "opencode"\n[projects]\npar = "%s"\n[runners.opencode]\nkind = "opencode"\nargs = []\napply = "/opsx-apply {change}"\n[missions]\nmax_parallel = 2\n' "$P_PAR" >"$PCONF"
DST_PAR="$TMP/parallel-doctor-state"
doctor="$(BOSS_CONFIG="$PCONF" run_boss_state "$DST_PAR" doctor --project "$P_PAR" --json 2>/dev/null)"
check_eq "max_parallel: doctor ok" "ok" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_parallel") | .status')"
check_contains "max_parallel: config value" "max_parallel = 2" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_parallel") | .hint')"
doctor="$(BOSS_CONFIG="$PCONF" BOSS_MAX_PARALLEL=4 run_boss_state "$DST_PAR" doctor --project "$P_PAR" --json 2>/dev/null)"
check_contains "max_parallel: env override" "max_parallel = 4" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_parallel") | .hint')"
check_contains "max_parallel: env named" "BOSS_MAX_PARALLEL" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_parallel") | .hint')"
doctor="$(BOSS_CONFIG="$PCONF" run_boss_state "$DST_PAR" doctor --project "$P_PAR" --json 2>/dev/null)"
check_eq "parallel locks: missing warn" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_parallel_locks") | .status')"
check_contains "parallel locks: names change" "feat-c" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_parallel_locks") | .hint')"
make_mission "$P_PAR" v1 $'- feat-a (touches: src/auth, deps)\n- feat-b (touches: none)\n- feat-c (touches: none)'
doctor="$(BOSS_CONFIG="$PCONF" run_boss_state "$DST_PAR" doctor --project "$P_PAR" --json 2>/dev/null)"
check_eq "parallel locks: complete ok" "ok" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_parallel_locks") | .status')"
ICONF_PAR="$TMP/parallel-invalid.toml"
printf 'default = "opencode"\n[projects]\npar = "%s"\n[runners.opencode]\nkind = "opencode"\nargs = []\napply = "/opsx-apply {change}"\n[missions]\nmax_parallel = 0\n' "$P_PAR" >"$ICONF_PAR"
doctor="$(BOSS_CONFIG="$ICONF_PAR" run_boss_state "$DST_PAR" doctor --project "$P_PAR" --json 2>/dev/null)"
check_eq "max_parallel: invalid fails" "fail" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="mission_parallel") | .status')"
err="$(BOSS_CONFIG="$ICONF_PAR" run_boss_fail_state "$DST_PAR" dispatch feat-a --project "$P_PAR")"
check_contains "max_parallel: invalid dispatch" "invalid_max_parallel" "$err"

# 72. open_apply_count excludes parked, merged/kept and stale states but keeps
# test-failed and conflict states.
CST="$TMP/parallel-count-state"
mkdir -p "$CST/applies"
jq -n --arg p "$P_PAR" '{change:"run",project:$p,pane_id:"p-run",parked:false,merge_state:"none"}' \
  >"$CST/applies/run.json"
jq -n --arg p "$P_PAR" '{change:"parked",project:$p,pane_id:"p-park",parked:true,merge_state:"none"}' \
  >"$CST/applies/parked.json"
jq -n --arg p "$P_PAR" '{change:"kept",project:$p,pane_id:"p-kept",parked:false,merge_state:"done",kept:true,merged:true}' \
  >"$CST/applies/kept.json"
jq -n --arg p "$P_PAR" '{change:"failed",project:$p,pane_id:null,merge_state:"test_failed",merged:true}' \
  >"$CST/applies/failed.json"
jq -n --arg p "$P_PAR" '{change:"conflict",project:$p,pane_id:null,merge_state:"conflict"}' \
  >"$CST/applies/conflict.json"
jq -n --arg p "$P_PAR" '{change:"stale",project:$p,pane_id:"p-stale",parked:false,merge_state:"none"}' \
  >"$CST/applies/stale.json"
AGENTS_COUNT='[{"name":"apply-run","pane_id":"p-run","workspace_id":"ws-1"},{"name":"apply-parked","pane_id":"p-park","workspace_id":"ws-1"},{"name":"apply-kept","pane_id":"p-kept","workspace_id":"ws-1"}]'
count="$(HERDR_AGENTS_JSON="$AGENTS_COUNT" run_lib_state "$CST" open_apply_count)"
check_eq "count: running + failed + conflict" "3" "$count"
count="$(HERDR_AGENTS_JSON="$AGENTS_COUNT" run_lib_state "$CST" open_apply_count "$CST/applies/run.json")"
check_eq "count: own state excluded" "2" "$count"
count="$(HERDR_AGENTS_JSON='[]' run_lib_state "$CST" open_apply_count)"
check_eq "count: dead panes do not hold slots" "2" "$count"

# 73. The hard limit starts two disjoint worktree applies, refuses the third,
# and a base-checkout dispatch is refused in parallel mode.
P_LIM="$TMP/project-parallel-limit"
make_git_project "$P_LIM"
make_change "$P_LIM" lim-a '- [ ] 1.1 Code.'
make_change "$P_LIM" lim-b '- [ ] 1.1 Code.'
make_change "$P_LIM" lim-c '- [ ] 1.1 Code.'
plan_commit "$P_LIM" lim-a >/dev/null
LST="$TMP/parallel-limit-state"
mkdir -p "$LST"
out="$(BOSS_MAX_PARALLEL=2 run_boss_state "$LST" dispatch lim-a --project "$P_LIM" --touches none)"
check_eq "limit: first started" "started" "$(printf '%s' "$out" | jq -r '.status')"
LIM_A_WT="$(printf '%s' "$out" | jq -r '.worktree')"
check_contains "limit: first worktree" "worktrees/" "$LIM_A_WT"
AG_A="$(jq -nc --arg p "pane-lim-a" --arg w "ws-wt-lim-a" '[{name:"apply-lim-a",pane_id:$p,workspace_id:$w}]')"
out="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$AG_A" run_boss_state "$LST" dispatch lim-b --project "$P_LIM" --touches none)"
check_eq "limit: second started" "started" "$(printf '%s' "$out" | jq -r '.status')"
AG_AB="$(jq -nc --arg a "pane-lim-a" --arg b "pane-lim-b" '[{name:"apply-lim-a",pane_id:$a,workspace_id:"ws-wt-lim-a"},{name:"apply-lim-b",pane_id:$b,workspace_id:"ws-wt-lim-b"}]')"
err="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$AG_AB" run_boss_fail_state "$LST" dispatch lim-c --project "$P_LIM" --touches none)"
check_contains "limit: third refused" "parallel_limit" "$err"
check_eq "limit: current" "2" "$(printf '%s' "$err" | tail -n 1 | jq -r '.current')"
check_eq "limit: max" "2" "$(printf '%s' "$err" | tail -n 1 | jq -r '.max')"
check_eq "limit: third no state" "0" \
  "$( [ -f "$LST/applies/$(run_lib sha1_hex "$P_LIM")-lim-c.json" ] && printf 1 || printf 0)"
check_eq "limit: base clean" "" "$(git -C "$P_LIM" status --porcelain)"
status="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$AG_A" run_boss_state "$LST" status lim-a --project "$P_LIM" --json)"
check_eq "limit: status declared" "true" "$(printf '%s' "$status" | jq -r '.declared')"
check_eq "limit: status touches" "[]" "$(printf '%s' "$status" | jq -c '.touches')"
LST_REQ="$TMP/parallel-limit-required-state"
mkdir -p "$LST_REQ"
err="$(BOSS_MAX_PARALLEL=2 run_boss_fail_state "$LST_REQ" dispatch lim-a --project "$P_LIM" --no-worktree --touches none)"
check_contains "limit: no-worktree refused" "worktree_required" "$err"
check_eq "limit: refused base clean" "" "$(git -C "$P_LIM" status --porcelain)"
P_SER="$TMP/project-parallel-serial"
make_project "$P_SER"
make_change "$P_SER" ser '- [ ] 1.1 Code.'
out="$(BOSS_MAX_PARALLEL=1 run_boss_state "$LST_REQ" dispatch ser --project "$P_SER")"
check_eq "limit: serial still base" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "limit: serial no worktree" "null" "$(printf '%s' "$out" | jq -r '.worktree')"

# 74. Lock comparison: exact key, path prefix, disjoint, none and a parked
# holder. The helper cases run without dispatch first.
if run_lib touches_overlap '["deps"]' '["deps"]'; then ok; else bad "locks: exact key did not overlap"; fi
if run_lib touches_overlap '["src/auth"]' '["src/auth/login"]'; then ok; else bad "locks: path prefix did not overlap"; fi
if run_lib touches_overlap '["src/auth/"]' '["src/auth"]'; then ok; else bad "locks: trailing slash not ignored"; fi
if run_lib touches_overlap '["deps"]' '["src/auth"]'; then bad "locks: unrelated keys overlapped"; else ok; fi
if run_lib touches_overlap '["deps"]' '["src/deps"]'; then bad "locks: key without slash prefix-matched"; else ok; fi
if run_lib touches_overlap '[]' '["deps"]'; then bad "locks: empty overlap"; else ok; fi

P_LCK="$TMP/project-parallel-locks"
make_git_project "$P_LCK"
make_change "$P_LCK" lock-a '- [ ] 1.1 Code.'
make_change "$P_LCK" lock-b '- [ ] 1.1 Code.'
make_change "$P_LCK" lock-c '- [ ] 1.1 Code.'
plan_commit "$P_LCK" lock-a >/dev/null
LCKST="$TMP/parallel-lock-state"
mkdir -p "$LCKST"
out="$(BOSS_MAX_PARALLEL=2 run_boss_state "$LCKST" dispatch lock-a --project "$P_LCK" --touches deps)"
check_eq "locks: holder started" "started" "$(printf '%s' "$out" | jq -r '.status')"
LCK_A="$(jq -nc '[{name:"apply-lock-a",pane_id:"pane-lock-a",workspace_id:"ws-wt-lock-a"}]')"
err="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$LCK_A" run_boss_fail_state "$LCKST" dispatch lock-b --project "$P_LCK" --touches deps)"
check_contains "locks: exact conflict" "lock_conflict" "$err"
check_contains "locks: names holder" "lock-a" "$err"
check_eq "locks: conflict no state" "0" \
  "$( [ -f "$LCKST/applies/$(run_lib sha1_hex "$P_LCK")-lock-b.json" ] && printf 1 || printf 0)"
err="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$LCK_A" run_boss_fail_state "$LCKST" dispatch lock-b --project "$P_LCK")"
check_contains "locks: undeclared candidate waits" "lock_conflict" "$err"
out="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$LCK_A" run_boss_state "$LCKST" dispatch lock-c --project "$P_LCK" --touches "src/ui, cache")"
check_eq "locks: disjoint starts" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "locks: comma list parsed" '["src/ui","cache"]' \
  "$(jq -c '.touches' "$LCKST/applies/$(run_lib sha1_hex "$P_LCK")-lock-c.json")"

P_LCP="$TMP/project-parallel-lock-prefix"
make_git_project "$P_LCP"
make_change "$P_LCP" pfx-a '- [ ] 1.1 Code.'
make_change "$P_LCP" pfx-b '- [ ] 1.1 Code.'
plan_commit "$P_LCP" pfx-a >/dev/null
LCPST="$TMP/parallel-lock-prefix-state"
mkdir -p "$LCPST"
run_boss_state "$LCPST" dispatch pfx-a --project "$P_LCP" --touches src/auth --worktree >/dev/null
LCP_A="$(jq -nc '[{name:"apply-pfx-a",pane_id:"pane-pfx-a",workspace_id:"ws-wt-pfx-a"}]')"
err="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$LCP_A" run_boss_fail_state "$LCPST" dispatch pfx-b --project "$P_LCP" --touches src/auth/login)"
check_contains "locks: path prefix conflict" "lock_conflict" "$err"

P_LPN="$TMP/project-parallel-lock-none"
make_git_project "$P_LPN"
make_change "$P_LPN" none-a '- [ ] 1.1 Code.'
make_change "$P_LPN" none-b '- [ ] 1.1 Code.'
plan_commit "$P_LPN" none-a >/dev/null
LPNST="$TMP/parallel-lock-none-state"
mkdir -p "$LPNST"
run_boss_state "$LPNST" dispatch none-a --project "$P_LPN" --touches none --worktree >/dev/null
LPN_A="$(jq -nc '[{name:"apply-none-a",pane_id:"pane-none-a",workspace_id:"ws-wt-none-a"}]')"
out="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$LPN_A" run_boss_state "$LPNST" dispatch none-b --project "$P_LPN" --touches none)"
check_eq "locks: none is disjoint" "started" "$(printf '%s' "$out" | jq -r '.status')"

P_LPK="$TMP/project-parallel-lock-parked"
make_git_project "$P_LPK"
make_change "$P_LPK" park-a '- [ ] 1.1 [Nutzer] Konto verknüpfen.'
make_change "$P_LPK" park-b '- [ ] 1.1 Code.'
plan_commit "$P_LPK" park-a >/dev/null
LPKST="$TMP/parallel-lock-parked-state"
mkdir -p "$LPKST"
out="$(BOSS_MAX_PARALLEL=2 run_boss_state "$LPKST" dispatch park-a --project "$P_LPK" --touches auth)"
check_eq "locks: parked holder started" "started" "$(printf '%s' "$out" | jq -r '.status')"
run_boss_state "$LPKST" park park-a --project "$P_LPK" >/dev/null
err="$(BOSS_MAX_PARALLEL=2 run_boss_fail_state "$LPKST" dispatch park-b --project "$P_LPK" --touches auth)"
check_contains "locks: parked holder blocks" "lock_conflict" "$err"
check_contains "locks: parked holder named" "park-a" "$err"

# 75. Mission fill: two disjoint slots start, the third hits the limit, and
# status exposes the slots.
P_FILL="$TMP/project-parallel-fill"
make_git_project "$P_FILL"
make_change "$P_FILL" fill-a '- [ ] 1.1 Code.'
make_change "$P_FILL" fill-b '- [ ] 1.1 Code.'
make_change "$P_FILL" fill-c '- [ ] 1.1 Code.'
make_mission "$P_FILL" v1 $'- fill-a (touches: none)\n- fill-b (touches: none)\n- fill-c (touches: none)'
plan_commit "$P_FILL" fill-a >/dev/null
FST="$TMP/parallel-fill-state"
mkdir -p "$FST"
out="$(BOSS_MAX_PARALLEL=2 run_boss_state "$FST" mission next v1 --project "$P_FILL")"
check_eq "fill: first" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "fill: first change" "fill-a" "$(printf '%s' "$out" | jq -r '.change')"
AG_FA="$(jq -nc '[{name:"apply-fill-a",pane_id:"pane-fill-a",workspace_id:"ws-wt-fill-a"}]')"
out="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$AG_FA" run_boss_state "$FST" mission next v1 --project "$P_FILL")"
check_eq "fill: second" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "fill: second change" "fill-b" "$(printf '%s' "$out" | jq -r '.change')"
AG_FAB="$(jq -nc '[{name:"apply-fill-a",pane_id:"pane-fill-a",workspace_id:"ws-wt-fill-a"},{name:"apply-fill-b",pane_id:"pane-fill-b",workspace_id:"ws-wt-fill-b"}]')"
out="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$AG_FAB" run_boss_state "$FST" mission next v1 --project "$P_FILL")"
check_eq "fill: third limited" "parallel_limit" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "fill: third no state" "0" \
  "$( [ -f "$FST/applies/$(run_lib sha1_hex "$P_FILL")-fill-c.json" ] && printf 1 || printf 0)"
status="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$AG_FAB" run_boss_state "$FST" mission status v1 --project "$P_FILL")"
check_eq "fill: status max" "2" "$(printf '%s' "$status" | jq -r '.max_parallel')"
check_eq "fill: status running" "2" "$(printf '%s' "$status" | jq -r '.running')"
check_eq "fill: status slots used" "2" "$(printf '%s' "$status" | jq -r '.slots_used')"
check_eq "fill: status slots free" "0" "$(printf '%s' "$status" | jq -r '.slots_free')"
check_eq "fill: status per-change running" "true" \
  "$(printf '%s' "$status" | jq -r '.changes[] | select(.change=="fill-a") | .running')"
check_eq "fill: status per-change none" "true" \
  "$(printf '%s' "$status" | jq -r '.changes[] | select(.change=="fill-b") | .declared')"

# A single slot still dispatches once on the base checkout.
P_SINGLE="$TMP/project-parallel-single"
make_project "$P_SINGLE"
make_change "$P_SINGLE" single '- [ ] 1.1 Code.'
make_mission "$P_SINGLE" v1 "- single"
SST="$TMP/parallel-single-state"
mkdir -p "$SST"
out="$(BOSS_MAX_PARALLEL=1 run_boss_state "$SST" mission next v1 --project "$P_SINGLE")"
check_eq "fill: single started" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "fill: single no worktree" "null" "$(printf '%s' "$out" | jq -r '.worktree')"

# 76. A lock conflict during selection is no_startable and names the holder.
P_NS="$TMP/project-parallel-no-startable"
make_git_project "$P_NS"
make_change "$P_NS" ns-a '- [ ] 1.1 Code.'
make_change "$P_NS" ns-b '- [ ] 1.1 Code.'
make_mission "$P_NS" v1 "- ns-b (touches: deps)"
plan_commit "$P_NS" ns-a >/dev/null
NSST="$TMP/parallel-no-startable-state"
mkdir -p "$NSST"
run_boss_state "$NSST" dispatch ns-a --project "$P_NS" --touches deps >/dev/null
NS_A="$(jq -nc '[{name:"apply-ns-a",pane_id:"pane-ns-a",workspace_id:"ws-wt-ns-a"}]')"
out="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$NS_A" run_boss_state "$NSST" mission next v1 --project "$P_NS")"
check_eq "no_startable: status" "no_startable" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "no_startable: holder" "ns-a" "$(printf '%s' "$out" | jq -r '.holders[0].change')"
check_eq "no_startable: reason" "lock_conflict" "$(printf '%s' "$out" | jq -r '.skipped[0].reason')"

# 77. Review reports overlapping changed files and stays silent for a disjoint
# pair.
P_OV="$TMP/project-parallel-overlap"
make_git_project "$P_OV"
make_change "$P_OV" ov-a '- [ ] 1.1 Code.'
make_change "$P_OV" ov-b '- [ ] 1.1 Code.'
plan_commit "$P_OV" ov-a >/dev/null
OVST="$TMP/parallel-overlap-state"
mkdir -p "$OVST"
out="$(BOSS_MAX_PARALLEL=2 run_boss_state "$OVST" dispatch ov-a --project "$P_OV" --touches none)"
OV_A="$(printf '%s' "$out" | jq -r '.worktree')"
OV_AG="$(jq -nc '[{name:"apply-ov-a",pane_id:"pane-ov-a",workspace_id:"ws-wt-ov-a"}]')"
out="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$OV_AG" run_boss_state "$OVST" dispatch ov-b --project "$P_OV" --touches none)"
OV_B="$(printf '%s' "$out" | jq -r '.worktree')"
if [ -z "$OV_A" ] || [ ! -d "$OV_A" ] || [ -z "$OV_B" ] || [ ! -d "$OV_B" ]; then
  bad "overlap: dispatch produced no worktrees"
else
  printf 'shared\n' >"$OV_A/shared.txt"
  git -C "$OV_A" add shared.txt; git -C "$OV_A" commit -qm "a shared"
  printf 'shared b\n' >"$OV_B/shared.txt"
  git -C "$OV_B" add shared.txt; git -C "$OV_B" commit -qm "b shared"
  out="$(run_boss_state "$OVST" review ov-a --project "$P_OV" --json)"
  check_eq "overlap: file" "shared.txt" "$(printf '%s' "$out" | jq -r '.overlaps[0].file')"
  check_contains "overlap: both changes" "ov-b" \
    "$(printf '%s' "$out" | jq -r '.overlaps[0].changes | join(",")')"
fi
P_OD="$TMP/project-parallel-overlap-disjoint"
make_git_project "$P_OD"
make_change "$P_OD" od-a '- [ ] 1.1 Code.'
make_change "$P_OD" od-b '- [ ] 1.1 Code.'
plan_commit "$P_OD" od-a >/dev/null
ODST="$TMP/parallel-overlap-disjoint-state"
mkdir -p "$ODST"
out="$(BOSS_MAX_PARALLEL=2 run_boss_state "$ODST" dispatch od-a --project "$P_OD" --touches none)"
OD_A="$(printf '%s' "$out" | jq -r '.worktree')"
OD_AG="$(jq -nc '[{name:"apply-od-a",pane_id:"pane-od-a",workspace_id:"ws-wt-od-a"}]')"
out="$(BOSS_MAX_PARALLEL=2 HERDR_AGENTS_JSON="$OD_AG" run_boss_state "$ODST" dispatch od-b --project "$P_OD" --touches none)"
OD_B="$(printf '%s' "$out" | jq -r '.worktree')"
if [ -z "$OD_A" ] || [ ! -d "$OD_A" ] || [ -z "$OD_B" ] || [ ! -d "$OD_B" ]; then
  bad "overlap disjoint: dispatch produced no worktrees"
else
  printf 'a\n' >"$OD_A/a.txt"; git -C "$OD_A" add a.txt; git -C "$OD_A" commit -qm a
  printf 'b\n' >"$OD_B/b.txt"; git -C "$OD_B" add b.txt; git -C "$OD_B" commit -qm b
  out="$(run_boss_state "$ODST" review od-a --project "$P_OD" --json)"
  check_eq "overlap disjoint: none" "0" "$(printf '%s' "$out" | jq '.overlaps | length')"
fi

# 78. Resource warnings are returned by dispatch and do not stop or interrupt
# an apply; the fill loop's soft stop is part of the skill contract.
MEM_LOW="$TMP/parallel-meminfo"
LOAD_HIGH="$TMP/parallel-loadavg"
printf 'MemAvailable: 100000 kB\n' >"$MEM_LOW"
printf '100.0 1.0 1.0 1/1 1\n' >"$LOAD_HIGH"
P_RES="$TMP/project-parallel-resource"
make_project "$P_RES"
make_change "$P_RES" res-a '- [ ] 1.1 Code.'
make_change "$P_RES" res-b '- [ ] 1.1 Code.'
RST_RES="$TMP/parallel-resource-state"
mkdir -p "$RST_RES"
out="$(BOSS_MEMINFO_FILE="$MEM_LOW" BOSS_LOADAVG_FILE="$LOAD_HIGH" BOSS_DISPATCH_MIN_FREE_MB=1024 BOSS_DISPATCH_MAX_LOAD=1 \
  run_boss_state "$RST_RES" dispatch res-a --project "$P_RES" --touches none)"
check_eq "resource: first starts" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "resource: warning names memory" "free memory" "$(printf '%s' "$out" | jq -r '.resource_warning')"
check_contains "resource: warning names load" "1-min load" "$(printf '%s' "$out" | jq -r '.resource_warning')"
out="$(BOSS_MEMINFO_FILE="$MEM_LOW" BOSS_LOADAVG_FILE="$LOAD_HIGH" BOSS_DISPATCH_MIN_FREE_MB=1024 BOSS_DISPATCH_MAX_LOAD=1 \
  run_boss_state "$RST_RES" dispatch res-b --project "$P_RES" --touches none)"
check_eq "resource: second starts" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "resource: first still recorded" "1" \
  "$( [ -f "$RST_RES/applies/$(run_lib sha1_hex "$P_RES")-res-a.json" ] && printf 1 || printf 0)"
out="$(run_boss_state "$RST_RES" status res-a --project "$P_RES" --json)"
check_eq "resource: first still running" "res-a" "$(printf '%s' "$out" | jq -r '.change')"
check_eq "resource: first merge state" "none" "$(printf '%s' "$out" | jq -r '.merge_state')"

# 79. Documentation and both skills describe the parallel rules.
readme="$(cat "$ROOT/README.md")"
skill="$(cat "$ROOT/vision/SKILL.md")"
boss_skill="$(cat "$ROOT/boss/SKILL.md")"
for needle in "max_parallel" "BOSS_MAX_PARALLEL" "touches:" "touches: none" "worktree_required" "parallel_limit" "no_startable" "overlaps"; do
  check_contains "parallel readme: $needle" "$needle" "$readme"
done
for doc in "$skill" "$boss_skill"; do
  for needle in "BOSS_MAX_PARALLEL" "touches:" "touches: none" "parallel_limit" "no_startable"; do
    check_contains "parallel skill: $needle" "$needle" "$doc"
  done
done

# 57. The installer bundles the boss skill, keeps foreign directories and
# removes only what it owns.
check_regular_file() {
  local name="$1" path="$2"
  if [ -f "$path" ] && [ ! -L "$path" ]; then ok; else bad "$name: $path is not a regular file"; fi
}
install_in() {
  local home="$1"
  shift
  HOME="$home" PATH="$BIN:$PATH" bash "$ROOT/install.sh" "$@" 2>&1
}

IB="$TMP/install-boss-home"
mkdir -p "$IB"
if out="$(install_in "$IB")"; then ok; else bad "installer boss: default run failed: $out"; fi
for tool in opencode claude; do
  if [ "$tool" = opencode ]; then dir="$IB/.config/opencode/skills/boss"; else dir="$IB/.claude/skills/boss"; fi
  check_regular_file "installer boss: $tool SKILL.md" "$dir/SKILL.md"
  check_contains "installer boss: $tool skill name" "name: boss" "$(cat "$dir/SKILL.md" 2>/dev/null)"
  check_regular_file "installer boss: $tool marker" "$dir/.vision-managed"
  check_regular_file "installer boss: $tool vision SKILL.md" \
    "$(dirname "$dir")/vision/SKILL.md"
done
check_regular_file "installer boss: apply agent" "$IB/.config/opencode/agents/boss-apply.md"
check_regular_file "installer boss: review agent" "$IB/.config/opencode/agents/boss-review.md"
check_regular_file "installer boss: plan agent" "$IB/.config/opencode/agents/boss-plan.md"
check_contains "installer boss: model triangle" "Model triangle" \
  "$(cat "$IB/.config/opencode/skills/boss/SKILL.md" 2>/dev/null)"
check_contains "installer vision: plan role" "[jobs.plan]" \
  "$(cat "$IB/.config/opencode/skills/vision/SKILL.md" 2>/dev/null)"
check_contains "installer boss: artifact rules" "Writing the artifacts" \
  "$(cat "$IB/.config/opencode/skills/boss/SKILL.md" 2>/dev/null)"
check_contains "installer boss: promise rule" "Promise only what the code can deliver." \
  "$(cat "$IB/.config/opencode/skills/boss/SKILL.md" 2>/dev/null)"
check_contains "installer vision: review questions" "For every new assertion, name the mutation" \
  "$(cat "$IB/.config/opencode/skills/vision/SKILL.md" 2>/dev/null)"
check_contains "installer boss: plan rule" "## Planning a change" \
  "$(cat "$IB/.config/opencode/skills/boss/SKILL.md" 2>/dev/null)"
check_contains "installer boss: plan runner flag" "--runner <name>" \
  "$(cat "$IB/.config/opencode/skills/boss/SKILL.md" 2>/dev/null)"
check_contains "installer boss: plan agent explore" "/opsx-explore" \
  "$(cat "$IB/.config/opencode/agents/boss-plan.md" 2>/dev/null)"
check_contains "installer boss: apply command" "/opsx-apply" \
  "$(cat "$IB/.config/opencode/skills/boss/SKILL.md" 2>/dev/null)"
check_contains "installer boss: apply agent" "/opsx-apply" \
  "$(cat "$IB/.config/opencode/agents/boss-apply.md" 2>/dev/null)"
check_contains "installer vision: shared clarify" "execution questions" \
  "$(cat "$IB/.config/opencode/skills/vision/SKILL.md" 2>/dev/null)"
before="$(cat "$IB/.config/opencode/skills/boss/SKILL.md")"
if out="$(install_in "$IB")"; then ok; else bad "installer boss: second run failed: $out"; fi
check_eq "installer boss: idempotent" "$before" "$(cat "$IB/.config/opencode/skills/boss/SKILL.md")"
check_contains "installer boss: second run keeps marker" "vision-skill installer" \
  "$(cat "$IB/.config/opencode/skills/boss/.vision-managed")"

# --no-boss-skill: vision only, an existing boss directory is untouched.
IN="$TMP/install-noboss-home"
mkdir -p "$IN/.config/opencode/skills/boss"
printf 'foreign\n' >"$IN/.config/opencode/skills/boss/SKILL.md"
if out="$(install_in "$IN" --no-boss-skill)"; then ok; else bad "installer noboss: run failed: $out"; fi
check_regular_file "installer noboss: vision installed" \
  "$IN/.config/opencode/skills/vision/SKILL.md"
check_eq "installer noboss: foreign boss untouched" "foreign" \
  "$(cat "$IN/.config/opencode/skills/boss/SKILL.md")"
if [ ! -f "$IN/.config/opencode/skills/boss/.vision-managed" ]; then ok; else bad "installer noboss: wrote marker"; fi
IN2="$TMP/install-noboss-fresh-home"
mkdir -p "$IN2"
if out="$(install_in "$IN2" --no-boss-skill)"; then ok; else bad "installer noboss fresh: run failed: $out"; fi
if [ ! -e "$IN2/.config/opencode/skills/boss" ] && [ ! -e "$IN2/.claude/skills/boss" ]; then ok; else
  bad "installer noboss fresh: created a boss directory"
fi

# Both flags together are rejected.
out="$(install_in "$IN" --no-boss-skill --force-boss-skill)"; rc=$?
if [ "$rc" -ne 0 ]; then ok; else bad "installer flags: accepted --no-boss-skill --force-boss-skill"; fi
check_contains "installer flags: combined error" "cannot be combined" "$out"
out="$(bash "$ROOT/install.sh" --help 2>&1)"; rc=$?
check_eq "installer help: exit" "0" "$rc"
check_contains "installer help: no-boss flag" "--no-boss-skill" "$out"
check_contains "installer help: force flag" "--force-boss-skill" "$out"

# A foreign real directory is kept and reported; --force-boss-skill replaces it.
IF="$TMP/install-foreign-home"
mkdir -p "$IF/.config/opencode/skills/boss"
printf 'hand copied\n' >"$IF/.config/opencode/skills/boss/SKILL.md"
if out="$(install_in "$IF")"; then ok; else bad "installer foreign: run failed: $out"; fi
check_contains "installer foreign: warned" "left foreign boss skill directory in place" "$out"
check_eq "installer foreign: content kept" "hand copied" \
  "$(cat "$IF/.config/opencode/skills/boss/SKILL.md")"
if [ ! -f "$IF/.config/opencode/skills/boss/.vision-managed" ]; then ok; else bad "installer foreign: wrote marker"; fi
if out="$(install_in "$IF" --force-boss-skill)"; then ok; else bad "installer force: run failed: $out"; fi
check_contains "installer force: bundled skill installed" "name: boss" \
  "$(cat "$IF/.config/opencode/skills/boss/SKILL.md")"
check_regular_file "installer force: marker" "$IF/.config/opencode/skills/boss/.vision-managed"

# An old boss skill symlink is replaced by the bundled copy.
IL="$TMP/install-link-home"
OLD="$TMP/old-boss-skill"
mkdir -p "$IL/.config/opencode/skills" "$OLD"
printf 'old boss skill\n' >"$OLD/SKILL.md"
ln -s "$OLD" "$IL/.config/opencode/skills/boss"
if out="$(install_in "$IL")"; then ok; else bad "installer link: run failed: $out"; fi
check_contains "installer link: symlink reported" "removed old boss skill symlink" "$out"
if [ ! -L "$IL/.config/opencode/skills/boss" ]; then ok; else bad "installer link: symlink survived"; fi
check_contains "installer link: bundled skill installed" "name: boss" \
  "$(cat "$IL/.config/opencode/skills/boss/SKILL.md" 2>/dev/null)"

# verify_install fails when a boss SKILL.md is missing (foreign dir kept).
IV="$TMP/install-verify-home"
mkdir -p "$IV/.config/opencode/skills/boss"
printf 'notes\n' >"$IV/.config/opencode/skills/boss/notes.txt"
out="$(install_in "$IV")"; rc=$?
if [ "$rc" -ne 0 ]; then ok; else bad "installer verify: missing boss SKILL.md did not fail"; fi
check_contains "installer verify: names boss SKILL.md" "verification failed" "$out"
check_contains "installer verify: names path" "skills/boss/SKILL.md" "$out"

# --uninstall removes owned skills, keeps a foreign boss directory and data.
IU="$TMP/install-uninstall-home"
mkdir -p "$IU/.config/openspec-boss" "$IU/.local/state/openspec-boss"
if out="$(install_in "$IU")"; then ok; else bad "installer uninstall: install failed: $out"; fi
rm -rf "$IU/.claude/skills/boss"
mkdir -p "$IU/.claude/skills/boss"
printf 'foreign\n' >"$IU/.claude/skills/boss/SKILL.md"
if out="$(install_in "$IU" --uninstall)"; then ok; else bad "installer uninstall: run failed: $out"; fi
if [ ! -e "$IU/.config/opencode/skills/vision" ] && [ ! -e "$IU/.claude/skills/vision" ]; then ok; else
  bad "installer uninstall: vision skill remains"
fi
if [ ! -e "$IU/.config/opencode/skills/boss" ]; then ok; else bad "installer uninstall: owned boss skill remains"; fi
check_eq "installer uninstall: foreign boss kept" "foreign" \
  "$(cat "$IU/.claude/skills/boss/SKILL.md")"
check_contains "installer uninstall: foreign reported" "left foreign boss skill directory in place" "$out"
if [ ! -e "$IU/.local/bin/boss" ]; then ok; else bad "installer uninstall: runtime remains"; fi
if [ -d "$IU/.config/openspec-boss" ] && [ -d "$IU/.local/state/openspec-boss" ]; then ok; else
  bad "installer uninstall: removed config or state"
fi

# The installer stamps where the runtime copy came from: every module is
# installed, 'boss --version' of the installed copy names that stamp, and the
# origin marker lets the older boss-mode installer refuse to overwrite it.
IR="$TMP/install-runtime-home"
mkdir -p "$IR"
if out="$(install_in "$IR")"; then ok; else bad "installer runtime: run failed: $out"; fi
check_contains "installer runtime: install reported" "installed the boss runtime into" "$out"
for name in boss boss-lib.sh boss-waiter boss-apply.sh boss-status.sh \
  boss-review.sh boss-run.sh boss-doctor.sh boss-mission.sh boss-test.sh; do
  if [ -x "$IR/.local/bin/$name" ] && [ ! -L "$IR/.local/bin/$name" ]; then ok; else
    bad "installer runtime: $name is missing, not executable or a symlink"
  fi
done
check_eq "installer runtime: origin marker" "vision-skill" \
  "$(cat "$IR/.local/bin/.boss-runtime-origin" 2>/dev/null)"
stamp="$(cat "$IR/.local/bin/.boss-runtime-commit" 2>/dev/null || true)"
if printf '%s' "$stamp" | grep -Eq '^[0-9a-f]{7,}(-dirty)?$'; then ok; else
  bad "installer runtime: commit stamp is unexpected: '$stamp'"
fi
out="$("$IR/.local/bin/boss" --version 2>/dev/null | tr -d '\r')"
check_contains "installer runtime: --version names the stamp" "($stamp)" "$out"

# A runtime left by another installer is reported, never silently replaced.
IP="$TMP/install-prev-home"
mkdir -p "$IP/.local/bin"
printf '#!/bin/sh\n' >"$IP/.local/bin/boss"
chmod +x "$IP/.local/bin/boss"
if out="$(install_in "$IP")"; then ok; else bad "installer previous runtime: run failed: $out"; fi
check_contains "installer previous runtime: unmarked copy reported" \
  "an installer that left no origin marker" "$out"
printf 'openspec-boss\n' >"$IP/.local/bin/.boss-runtime-origin"
if out="$(install_in "$IP")"; then ok; else bad "installer previous runtime: rerun failed: $out"; fi
check_contains "installer previous runtime: foreign origin reported" \
  "previous origin: openspec-boss" "$out"
if out="$(install_in "$IP" --uninstall)"; then ok; else bad "installer previous runtime: uninstall failed: $out"; fi
if [ ! -e "$IP/.local/bin/.boss-runtime-commit" ] && [ ! -e "$IP/.local/bin/.boss-runtime-origin" ]; then
  ok
else
  bad "installer previous runtime: uninstall left the runtime markers"
fi

# ------------------------------------------------------------- ACP runner ---
# The ACP transport is exercised against the fake agent above; no model or
# network is involved. Each scenario uses its own state root so a forgotten
# supervisor cannot consume another scenario's slot.

# An OpenCode ACP runner uses the user's global OpenCode configuration. Both
# XDG roots are pinned here so the suite never reads the real user profile and
# can prove that no Goose profile or permission file is created.
export XDG_CONFIG_HOME="$TMP/.config"
export XDG_DATA_HOME="$TMP/.local/share"
mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME"

AP="$TMP/acp-project"
make_project "$AP"
ACP_CONF="$TMP/acp-boss.toml"
acp_config "$ACP_CONF" "$AP"
cat >>"$ACP_CONF" <<'EOF'

[runners.opencode-ask]
start = "acp"
command = "fake-opencode"
model = "model-a"
mode = ""
policy = "ask"
EOF
ACP_AGENTS='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]'

acp_boss() {
  local st="$1"; shift
  HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$ACP_CONF" run_boss_state "$st" "$@"
}

acp_boss_fail() {
  local st="$1"; shift
  HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$ACP_CONF" run_boss_fail_state "$st" "$@"
}

# 59a. Reader regression: the real AcpClient must read 1 KiB, 60 KiB, 70 KiB and
# 300 KiB protocol lines, skip one above the configured limit with its size, and
# still receive the prompt response. The child only writes; no model or network
# is involved. On the old 64 KiB stream limit the 70 KiB line kills the reader.
cat >"$TMP/acp_line_child.py" <<'PYEOF'
#!/usr/bin/env python3
import json
import sys

sizes = [int(value) for value in sys.argv[1:]]
request = json.loads(sys.stdin.readline())
request_id = request["id"]


def out(obj):
    sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
    sys.stdout.flush()


for size in sizes:
    padding = "x" * max(1, size - 220)
    out({"jsonrpc": "2.0", "method": "session/update",
         "params": {"sessionId": "s", "update": {
             "sessionUpdate": "agent_message_chunk",
             "content": {"type": "text", "text": padding}}}})
out({"jsonrpc": "2.0", "id": request_id, "result": {"stopReason": "end_turn"}})
PYEOF

READER_LOG="$TMP/acp-reader.log"; : >"$READER_LOG"
if BOSS_ACP_LINE_LIMIT=400000 BOSS_LOG_FILE="$READER_LOG" \
  python3 - "$ROOT" "$TMP/acp_line_child.py" <<'PYEOF'
import asyncio
import importlib.util
import os
import sys

root, child = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location(
    "boss_acp", os.path.join(root, "runtime/lib/boss_acp.py"))
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


async def main():
    argv = [sys.executable, child, "1024", "61440", "71680", "307200", "500000"]
    spawn = getattr(mod, "spawn_agent_process", None)
    if spawn is not None:
        proc = await spawn(*argv)
    else:
        proc = await asyncio.create_subprocess_exec(
            *argv, stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    seen = []
    client = mod.AcpClient(proc)

    async def on_notification(message):
        seen.append(message)

    client.on_notification = on_notification
    reader = asyncio.create_task(client.reader_loop())
    try:
        result = await client.request("session/prompt", {}, timeout=20)
    finally:
        reader.cancel()
        try:
            await reader
        except BaseException:
            pass
        if proc.returncode is None:
            proc.terminate()
            try:
                await asyncio.wait_for(proc.wait(), 5)
            except asyncio.TimeoutError:
                proc.kill()
                await proc.wait()

    assert result.get("stopReason") == "end_turn", result
    assert len(seen) == 4, "expected 4 notifications under the limit, saw %d" % len(seen)
    print("ok")


asyncio.run(main())
PYEOF
then ok; else bad "acp reader: lines up to 300 KiB must be readable"; fi
check_contains "acp reader: oversized line reported" "skipped a line of" "$(cat "$READER_LOG")"
if grep -Eq 'skipped a line of [0-9]{6,} bytes' "$READER_LOG" \
  && [ "$(sed -n 's/.*skipped a line of \([0-9][0-9]*\) bytes.*/\1/p' "$READER_LOG" | head -n 1)" -gt 400000 ]; then
  ok
else
  bad "acp reader: oversized line does not report its size above the limit"
fi

# 59b. An error injected into the reader fails the open request with
# transport_lost and runs the close handler exactly once.
if python3 - "$ROOT" <<'PYEOF'
import asyncio
import importlib.util
import os
import sys

root = sys.argv[1]
spec = importlib.util.spec_from_file_location(
    "boss_acp", os.path.join(root, "runtime/lib/boss_acp.py"))
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


class BrokenStream:
    async def read(self, size):
        raise RuntimeError("injected reader failure")


class FakeProc:
    stdin = None
    stdout = BrokenStream()
    returncode = None


async def main():
    client = mod.AcpClient(FakeProc())
    future = asyncio.get_running_loop().create_future()
    client.pending[1] = future
    closed = []

    async def on_closed():
        closed.append(1)

    client.on_closed = on_closed
    await client.reader_loop()
    assert client.closed, "the reader did not set closed"
    try:
        await future
        raise AssertionError("the pending request did not fail")
    except mod.AcpError as exc:
        assert exc.code == "transport_lost", exc.code
    assert len(closed) == 1, "the close handler ran %d times" % len(closed)
    print("ok")


asyncio.run(main())
PYEOF
then ok; else bad "acp reader: a reader error must fail the request as transport_lost"; fi

# 60. ACP dispatch: session, model/mode, prompt, transcript, native start not used.
make_change "$AP" acp-allow '- [ ] 1.1 Do the work.'
AS1="$TMP/acp-state-1"; mkdir -p "$AS1"
S1="$(acp_state "$AS1" "$AP" acp-allow)"
START_LOG="$TMP/acp-agent-start.log"; : >"$START_LOG"
KEYS_LOG="$TMP/acp-keys.log"; : >"$KEYS_LOG"
PANE_RUN_LOG="$TMP/acp-pane-run.log"; : >"$PANE_RUN_LOG"
ACP_INIT_LOG="$TMP/acp-init.log"; : >"$ACP_INIT_LOG"
ACP_ENV_LOG="$TMP/acp-env.log"; rm -f "$ACP_ENV_LOG"
out="$(FAKE_ACP_MODE=allow FAKE_ACP_INIT_LOG="$ACP_INIT_LOG" FAKE_ACP_ENV_LOG="$ACP_ENV_LOG" \
  HERDR_AGENT_START_LOG="$START_LOG" HERDR_SEND_KEYS_LOG="$KEYS_LOG" HERDR_PANE_RUN_LOG="$PANE_RUN_LOG" \
  acp_boss "$AS1" dispatch acp-allow --project acp-test --runner opencode-acp)"
check_eq "acp dispatch: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "acp dispatch: result transport" "acp" "$(printf '%s' "$out" | jq -r '.transport')"
check_eq "acp dispatch: state transport" "acp" "$(jq -r '.transport' "$S1")"
check_eq "acp dispatch: no herdr agent start" "" "$(cat "$START_LOG")"
acp_wait_stop "$S1" || bad "acp dispatch: no stop reason recorded"
check_eq "acp dispatch: session" "sess-fake" "$(jq -r '.acp.session_id' "$S1")"
check_eq "acp dispatch: model" "model-a" "$(jq -r '.acp.model' "$S1")"
check_eq "acp dispatch: no session mode" "null" "$(jq -r '.acp.mode // "null"' "$S1")"
check_eq "acp dispatch: stop reason" "end_turn" "$(jq -r '.acp.last_stop_reason' "$S1")"
check_eq "acp dispatch: usage recorded" "2" "$(jq -r '.acp.usage.inputTokens' "$S1")"
check_eq "acp dispatch: heartbeat" "true" "$(jq -r '.acp.heartbeat != null' "$S1")"
check_eq "acp dispatch: heartbeat file" "true" \
  "$([ -f "$(jq -r '.acp.heartbeat_file' "$S1")" ] && echo true || echo false)"
acp_prompt="$(jq -r '.acp.prompt' "$S1")"
check_contains "acp prompt: change name" "acp-allow" "$acp_prompt"
check_contains "acp prompt: CLI workflow" "openspec instructions apply" "$acp_prompt"
check_not_contains "acp prompt: no slash command" "/opsx" "$acp_prompt"
check_contains "acp prompt: commit policy" "do not commit" "$acp_prompt"
TR1="$(jq -r '.acp.transcript' "$S1")"
check_contains "acp transcript: message update" "Hello from fake" "$(cat "$TR1")"
check_contains "acp transcript: tool update" '"type":"tool_call"' "$(cat "$TR1")"
check_contains "acp transcript: usage update" '"type":"usage"' "$(cat "$TR1")"
check_contains "acp transcript: stop reason" '"stop_reason":"end_turn"' "$(cat "$TR1")"
check_eq "acp transcript: private mode" "600" "$(file_mode "$TR1")"
printf 'DEBUG-LOGS: %s\n' "$(ls -la "$AS1" "$AS1/logs" 2>&1 | tr '\n' '|')" >&2
check_eq "acp supervisor log: private mode" "600" "$(file_mode "$AS1/logs/acp-allow-acp.log")"
EV1="$(acp_events_file "$AS1" "$AP" acp-allow)"
acp_wait_event "$EV1" wake || bad "acp dispatch: no wake event"
check_eq "acp dispatch: acp_started event" "1" "$(acp_count "$EV1" acp_started)"
check_eq "acp dispatch: exactly one wake" "1" "$(acp_count "$EV1" wake)"
check_eq "acp permission: allowed" "1" \
  "$(jq -Rrc 'select(length > 0) | (fromjson? | select(type=="object")) | select(.event=="acp_permission" and .decision=="allow")' "$EV1" | wc -l | tr -d ' ')"
check_contains "acp tab: transcript tail" "tail -n +1 -f" "$(cat "$PANE_RUN_LOG")"
check_eq "acp init: no fs capability" "none" "$(jq -r '.clientCapabilities.fs // "none"' "$ACP_INIT_LOG")"
check_eq "acp init: no terminal capability" "none" "$(jq -r '.clientCapabilities.terminal // "none"' "$ACP_INIT_LOG")"

# An OpenCode ACP apply uses the global OpenCode configuration: no per-apply
# profile, no Goose profile and no permission file are created.
check_eq "acp profile: no profile root" "null" "$(jq -r '.acp.profile_root // "null"' "$S1")"
check_eq "acp profile: no state profile dir" "0" \
  "$(find "$AS1/acp" -maxdepth 1 -name 'profile-*' 2>/dev/null | wc -l | tr -d ' ')"
check_eq "acp profile: global config home" "true" \
  "$([ "$(jq -r '.XDG_CONFIG_HOME' "$ACP_ENV_LOG")" = "$XDG_CONFIG_HOME" ] && echo true || echo false)"
check_eq "acp profile: global data home" "true" \
  "$([ "$(jq -r '.XDG_DATA_HOME' "$ACP_ENV_LOG")" = "$XDG_DATA_HOME" ] && echo true || echo false)"
check_eq "acp profile: no goose config" "true" \
  "$([ ! -e "$XDG_CONFIG_HOME/goose" ] && echo true || echo false)"
check_eq "acp profile: no goose data" "true" \
  "$([ ! -e "$XDG_DATA_HOME/goose" ] && echo true || echo false)"
check_eq "acp profile: no goose permission file" "true" \
  "$([ ! -e "$XDG_CONFIG_HOME/goose/permission.yaml" ] && echo true || echo false)"
acp_boss "$AS1" finish acp-allow --project acp-test >/dev/null 2>&1
if [ -f "$S1" ]; then bad "acp finish: state file left behind"; else ok; fi
if [ -d "$AS1/acp" ] && [ -n "$(find "$AS1/acp" -maxdepth 1 -name 'profile-*' 2>/dev/null)" ]; then
  bad "acp finish: profile left behind"
else
  ok
fi

# 60b. A retrigger sends a second prompt through the control socket.
make_change "$AP" acp-retrigger '- [ ] 1.1 Do the work.'
ASR="$TMP/acp-state-retrigger"; mkdir -p "$ASR"
SR="$(acp_state "$ASR" "$AP" acp-retrigger)"
EVR="$(acp_events_file "$ASR" "$AP" acp-retrigger)"
FAKE_ACP_MODE=allow acp_boss "$ASR" dispatch acp-retrigger --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$SR" || bad "acp retrigger: first turn did not finish"
TRR="$(jq -r '.acp.transcript' "$SR")"
chmod 666 "$TRR"
out="$(acp_boss "$ASR" retrigger acp-retrigger --project acp-test --note "Do another pass.")"
check_eq "acp retrigger: status" "retriggered" "$(printf '%s' "$out" | jq -r '.status')"
i=0
while [ "$i" -lt 100 ]; do
  [ "$(acp_count "$EVR" acp_prompt)" -ge 2 ] && [ "$(acp_count "$EVR" acp_stop)" -ge 2 ] && break
  sleep 0.1
  i=$((i + 1))
done
check_eq "acp retrigger: second prompt" "2" "$(acp_count "$EVR" acp_prompt)"
check_eq "acp retrigger: second stop" "2" "$(acp_count "$EVR" acp_stop)"
check_eq "acp transcript: world-readable file is corrected" "600" "$(file_mode "$TRR")"
acp_boss "$ASR" finish acp-retrigger --project acp-test >/dev/null 2>&1

# 61. Config validation and a failed handshake leave no apply behind.
cat >>"$ACP_CONF" <<'EOF'

[runners.badmodel]
start = "acp"
command = "fake-opencode"
model = "model-x"
mode = "smart_approve"

[runners.missingcommand]
start = "acp"
command = "definitely-not-an-agent"

[runners.badstart]
start = "bogus"
kind = "opencode"

[runners.badmode]
start = "acp"
command = "fake-opencode"
mode = "nonsense"

[runners.noconfig]
start = "acp"
command = "fake-opencode"
model = "model-a"

[runners.nomodes]
start = "acp"
command = "fake-opencode"
mode = "smart_approve"

[runners.isolated]
start = "acp"
command = "opencode"
isolate = true

[runners.opencode-mode]
start = "acp"
command = "opencode"
isolate = false
mode = "auto"
EOF
AS2="$TMP/acp-state-2"; mkdir -p "$AS2"
make_change "$AP" acp-badmodel '- [ ] 1.1 Do the work.'
err="$(acp_boss_fail "$AS2" dispatch acp-badmodel --project acp-test --runner badmodel)"
check_contains "acp bad model: rejected" "model_not_offered" "$err"
check_contains "acp bad model: names offered" "model-a, model-b" "$err"
if [ -f "$(acp_state "$AS2" "$AP" acp-badmodel)" ]; then bad "acp bad model: state left behind"; else ok; fi
err="$(acp_boss_fail "$AS2" dispatch acp-badmodel --project acp-test --runner missingcommand)"
check_contains "acp missing command: rejected" "acp_command_missing" "$err"
if [ -f "$(acp_state "$AS2" "$AP" acp-badmodel)" ]; then bad "acp missing command: state left behind"; else ok; fi
err="$(acp_boss_fail "$AS2" dispatch acp-badmodel --project acp-test --runner badstart)"
check_contains "acp unknown start: rejected" "invalid_runner_start" "$err"
err="$(acp_boss_fail "$AS2" dispatch acp-badmodel --project acp-test --runner badmode)"
check_contains "acp bad mode: rejected" "mode_not_offered" "$err"
check_contains "acp bad mode: names offered" "auto, approve, smart_approve, chat" "$err"
err="$(FAKE_ACP_MODE=no_config acp_boss_fail "$AS2" dispatch acp-badmodel --project acp-test --runner noconfig)"
check_contains "acp no config option: rejected" "does not advertise a model config option" "$err"
err="$(FAKE_ACP_MODE=no_modes acp_boss_fail "$AS2" dispatch acp-badmodel --project acp-test --runner nomodes)"
check_contains "acp no modes: rejected" "mode_not_offered" "$err"
err="$(acp_boss_fail "$AS2" dispatch acp-badmodel --project acp-test --runner isolated)"
check_contains "acp isolate: rejected" "acp_isolate_unsupported" "$err"
err="$(acp_boss_fail "$AS2" dispatch acp-badmodel --project acp-test --runner opencode-mode)"
check_contains "acp opencode mode: rejected" "invalid_runner_mode" "$err"
check_contains "acp opencode mode: names the field" "mode" "$err"
if [ -f "$(acp_state "$AS2" "$AP" acp-badmodel)" ]; then bad "acp option failures: state left behind"; else ok; fi

# 62. Old state files stay readable; the transport defaults to herdr.
LGS="$TMP/acp-legacy"; mkdir -p "$LGS/applies"
LSF="$(acp_state "$LGS" "$AP" legacy)"
jq -n --arg c legacy --arg p "$AP" \
  '{change:$c, project:$p, agent:"apply-legacy", pane_id:"p-legacy", tab_id:"tab-legacy",
    workspace_id:"ws-1", boss:"boss-ws-1", boss_pane:"p-boss", waiter_pid:null}' >"$LSF"
out="$(acp_boss "$LGS" status legacy --project acp-test --json 2>/dev/null)"
check_eq "acp legacy state: transport" "herdr" "$(printf '%s' "$out" | jq -r '.transport')"
check_eq "acp legacy state: no acp object" "null" "$(printf '%s' "$out" | jq -r '.acp')"
LGS_LIB="$LGS"
run_lib_state "$LGS_LIB" write_state_field "$LSF" note "round-trip" >/dev/null 2>&1
check_eq "acp legacy state: round-trip write" "round-trip" "$(jq -r '.note' "$LSF")"

# 63. A native runner keeps the Herdr start and writes transport=herdr.
PN="$TMP/acp-native"; make_project "$PN"; make_change "$PN" native-one '- [ ] 1.1 Code.'
NCONF="$TMP/acp-native.toml"; base_config "$NCONF" "$PN"
NS="$TMP/acp-native-state"; mkdir -p "$NS"
NSTART="$TMP/acp-native-start.log"; : >"$NSTART"
out="$(HERDR_AGENT_START_LOG="$NSTART" BOSS_CONFIG="$NCONF" run_boss_state "$NS" dispatch native-one --project "$PN")"
NSF="$(acp_state "$NS" "$PN" native-one)"
check_eq "acp native: transport" "herdr" "$(printf '%s' "$out" | jq -r '.transport')"
check_eq "acp native: state transport" "herdr" "$(jq -r '.transport' "$NSF")"
check_eq "acp native: no acp object" "null" "$(jq -r '.acp' "$NSF")"
check_contains "acp native: herdr agent start" "agent start" "$(cat "$NSTART")"

# 64. Permission policy: deny, ask with an answer, and an interrupt of a
# pending request.
make_change "$AP" acp-deny '- [ ] 1.1 Do the work.'
AS3="$TMP/acp-state-3"; mkdir -p "$AS3"
S3="$(acp_state "$AS3" "$AP" acp-deny)"
FAKE_ACP_MODE=deny acp_boss "$AS3" dispatch acp-deny --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$S3" || bad "acp deny: no stop reason"
EV3="$(acp_events_file "$AS3" "$AP" acp-deny)"
check_eq "acp deny: stop reason" "end_turn" "$(jq -r '.acp.last_stop_reason' "$S3")"
check_eq "acp deny: decision reject" "1" \
  "$(jq -Rrc 'select(length > 0) | (fromjson? | select(type=="object")) | select(.event=="acp_permission" and .decision=="reject")' "$EV3" | wc -l | tr -d ' ')"
check_contains "acp deny: command did not run" "denied" "$(cat "$(jq -r '.acp.transcript' "$S3")")"
acp_boss "$AS3" finish acp-deny --project acp-test >/dev/null 2>&1

make_change "$AP" acp-ask '- [ ] 1.1 Do the work.'
AS4="$TMP/acp-state-4"; mkdir -p "$AS4"
S4="$(acp_state "$AS4" "$AP" acp-ask)"
FAKE_ACP_MODE=ask acp_boss "$AS4" dispatch acp-ask --project acp-test --runner opencode-ask >/dev/null
if acp_wait_phase "$S4" blocked; then ok; else bad "acp ask: never blocked"; fi
out="$(acp_boss "$AS4" status acp-ask --project acp-test --json 2>/dev/null)"
check_eq "acp ask: status blocked" "blocked" "$(printf '%s' "$out" | jq -r '.agent_state')"
check_eq "acp ask: pending title" "deploy" "$(printf '%s' "$out" | jq -r '.pending_permission.title')"
check_contains "acp ask: offered options" "allow_once" "$(printf '%s' "$out" | jq -r '.pending_permission.options | map(.optionId) | join(",")')"
check_contains "acp ask: status dialog" "deploy production" "$(printf '%s' "$out" | jq -r '.blocked_dialog')"
err="$(acp_boss_fail "$AS4" answer acp-ask reject_nope --project acp-test)"
check_contains "acp ask: unknown option" "answer_failed" "$err"
check_contains "acp ask: unknown option names offered" "allow_once" "$err"
out="$(acp_boss "$AS4" answer acp-ask allow_once --project acp-test)"
check_eq "acp ask: answer accepted" "answered" "$(printf '%s' "$out" | jq -r '.status')"
acp_wait_phase "$S4" idle || bad "acp ask: did not return to idle"
check_eq "acp ask: stop reason" "end_turn" "$(jq -r '.acp.last_stop_reason' "$S4")"
check_eq "acp ask: answered event" "1" "$(acp_count "$(acp_events_file "$AS4" "$AP" acp-ask)" acp_permission_answered)"
acp_boss "$AS4" finish acp-ask --project acp-test >/dev/null 2>&1

make_change "$AP" acp-blocked-interrupt '- [ ] 1.1 Do the work.'
AS5="$TMP/acp-state-5"; mkdir -p "$AS5"
S5="$(acp_state "$AS5" "$AP" acp-blocked-interrupt)"
FAKE_ACP_MODE=ask acp_boss "$AS5" dispatch acp-blocked-interrupt --project acp-test --runner opencode-ask >/dev/null
if acp_wait_phase "$S5" blocked; then ok; else bad "acp blocked interrupt: never blocked"; fi
out="$(acp_boss "$AS5" interrupt acp-blocked-interrupt --project acp-test)"
check_eq "acp blocked interrupt: status" "cancelled" "$(printf '%s' "$out" | jq -r '.status')"
EV5="$(acp_events_file "$AS5" "$AP" acp-blocked-interrupt)"
check_eq "acp blocked interrupt: answered cancelled" "1" \
  "$(jq -Rrc 'select(length > 0) | (fromjson? | select(type=="object")) | select(.event=="acp_permission_answered" and .decision=="cancelled")' "$EV5" | wc -l | tr -d ' ')"
acp_wait_phase "$S5" idle || true
acp_boss "$AS5" finish acp-blocked-interrupt --project acp-test >/dev/null 2>&1

# 64a. Concurrent permission requests: both are pending, the answer names one
# tool call, and an ambiguous answer is refused with the pending ids.
make_change "$AP" acp-queue '- [ ] 1.1 Do the work.'
ASQ="$TMP/acp-state-queue"; mkdir -p "$ASQ"
SQ="$(acp_state "$ASQ" "$AP" acp-queue)"
EVQ="$(acp_events_file "$ASQ" "$AP" acp-queue)"
FAKE_ACP_MODE=ask_two acp_boss "$ASQ" dispatch acp-queue --project acp-test --runner opencode-ask >/dev/null
if acp_wait_phase "$SQ" blocked; then ok; else bad "acp queue: never blocked"; fi
out="$(acp_boss "$ASQ" status acp-queue --project acp-test --json 2>/dev/null)"
check_eq "acp queue: two pending" "2" "$(printf '%s' "$out" | jq -r '.pending_permissions | length')"
check_eq "acp queue: first id" "tc-a" "$(printf '%s' "$out" | jq -r '.pending_permissions[0].tool_call_id')"
check_eq "acp queue: second id" "tc-b" "$(printf '%s' "$out" | jq -r '.pending_permissions[1].tool_call_id')"
check_eq "acp queue: alias is first" "tc-a" "$(printf '%s' "$out" | jq -r '.pending_permission.tool_call_id')"
check_contains "acp queue: dialog lists both" "tc-b" "$(printf '%s' "$out" | jq -r '.blocked_dialog')"
check_contains "acp queue: dialog names command" "beta" "$(printf '%s' "$out" | jq -r '.blocked_dialog')"
check_contains "acp queue: dialog names options" "allow_once" "$(printf '%s' "$out" | jq -r '.blocked_dialog')"
err="$(acp_boss_fail "$ASQ" answer acp-queue allow_once --project acp-test)"
check_contains "acp queue: ambiguous refused" "ambiguous_pending" "$err"
check_contains "acp queue: ambiguous names ids" "tc-a" "$err"
check_contains "acp queue: ambiguous names second" "tc-b" "$err"
out="$(acp_boss "$ASQ" answer acp-queue allow_once --tool-call tc-b --project acp-test)"
check_eq "acp queue: answer by id" "tc-b" "$(printf '%s' "$out" | jq -r '.tool_call_id')"
i=0
while [ "$i" -lt 50 ]; do
  [ "$(jq -r '.acp.pending_permissions | length' "$SQ")" = "1" ] && break
  sleep 0.1
  i=$((i + 1))
done
check_eq "acp queue: one remains" "1" "$(jq -r '.acp.pending_permissions | length' "$SQ")"
check_eq "acp queue: remaining id" "tc-a" "$(jq -r '.acp.pending_permissions[0].tool_call_id' "$SQ")"
check_eq "acp queue: still blocked" "blocked" "$(jq -r '.acp.phase' "$SQ")"
out="$(acp_boss "$ASQ" answer acp-queue allow_once tc-a --project acp-test)"
check_eq "acp queue: option and id positionally" "tc-a" "$(printf '%s' "$out" | jq -r '.tool_call_id')"
acp_wait_phase "$SQ" idle || bad "acp queue: did not return to idle"
check_eq "acp queue: queue empty" "0" "$(jq -r '.acp.pending_permissions | length' "$SQ")"
TRQ="$(jq -r '.acp.transcript' "$SQ")"
check_contains "acp transcript: permission ids" '"tool_call_id":"tc-a"' "$(cat "$TRQ")"
check_contains "acp transcript: permission request id" '"request_id":9100' "$(cat "$TRQ")"
check_contains "acp transcript: answered ids" '"type":"permission_answered"' "$(cat "$TRQ")"
check_contains "acp event: permission request id" '"request_id":9100' "$(cat "$EVQ")"
check_contains "acp event: answered request id" '"event":"acp_permission_answered"' "$(cat "$EVQ")"
acp_boss "$ASQ" finish acp-queue --project acp-test >/dev/null 2>&1

# 64b. Interrupt cancels every queued request.
make_change "$AP" acp-cancel-all '- [ ] 1.1 Do the work.'
ASC="$TMP/acp-state-cancel-all"; mkdir -p "$ASC"
SC="$(acp_state "$ASC" "$AP" acp-cancel-all)"
EVC="$(acp_events_file "$ASC" "$AP" acp-cancel-all)"
FAKE_ACP_MODE=ask_two acp_boss "$ASC" dispatch acp-cancel-all --project acp-test --runner opencode-ask >/dev/null
if acp_wait_phase "$SC" blocked; then ok; else bad "acp cancel-all: never blocked"; fi
out="$(acp_boss "$ASC" interrupt acp-cancel-all --project acp-test)"
check_eq "acp cancel-all: status" "cancelled" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "acp cancel-all: both cancelled" "2" \
  "$(jq -Rrc 'select(length > 0) | (fromjson? | select(type=="object")) | select(.event=="acp_permission_answered" and .decision=="cancelled")' "$EVC" | wc -l | tr -d ' ')"
check_eq "acp cancel-all: queue empty" "0" "$(jq -r '.acp.pending_permissions | length' "$SC")"
acp_wait_phase "$SC" idle || true
acp_boss "$ASC" finish acp-cancel-all --project acp-test >/dev/null 2>&1

# 64c. Finish with queued requests closes the supervisor and leaves nothing
# unresolved.
make_change "$AP" acp-shutdown-pending '- [ ] 1.1 Do the work.'
ASS="$TMP/acp-state-shutdown-pending"; mkdir -p "$ASS"
SS="$(acp_state "$ASS" "$AP" acp-shutdown-pending)"
FAKE_ACP_MODE=ask_two acp_boss "$ASS" dispatch acp-shutdown-pending --project acp-test --runner opencode-ask >/dev/null
if acp_wait_phase "$SS" blocked; then ok; else bad "acp shutdown: never blocked"; fi
SPID="$(jq -r '.acp.supervisor_pid // empty' "$SS")"
out="$(acp_boss "$ASS" finish acp-shutdown-pending --project acp-test --force)"
check_eq "acp shutdown: finish with pending" "finished" "$(printf '%s' "$out" | jq -r '.status')"
if [ -f "$SS" ]; then bad "acp shutdown: state left behind"; else ok; fi
if [ -n "$SPID" ] && kill -0 "$SPID" 2>/dev/null; then
  bad "acp shutdown: supervisor still alive"
else
  ok
fi

# 64d. Automatic allow always selects allow_once; allow-always stays inside
# the apply and is sent to the agent as allow_once.
OPTLOG="$TMP/acp-options.log"; : >"$OPTLOG"
make_change "$AP" acp-allow-once '- [ ] 1.1 Do the work.'
ASO="$TMP/acp-state-allow-once"; mkdir -p "$ASO"
SO="$(acp_state "$ASO" "$AP" acp-allow-once)"
FAKE_ACP_MODE=allow FAKE_ACP_OPTION_LOG="$OPTLOG" \
  acp_boss "$ASO" dispatch acp-allow-once --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$SO" || bad "acp allow once: no stop reason"
check_eq "acp allow once: automatic option" "allow_once" \
  "$(jq -sr '[.[] | select(.id == 9000)][-1].response.result.outcome.optionId' "$OPTLOG")"
acp_boss "$ASO" finish acp-allow-once --project acp-test >/dev/null 2>&1

: >"$OPTLOG"
make_change "$AP" acp-apply-allow '- [ ] 1.1 Do the work.'
ASA="$TMP/acp-state-apply-allow"; mkdir -p "$ASA"
SA="$(acp_state "$ASA" "$AP" acp-apply-allow)"
EVA="$(acp_events_file "$ASA" "$AP" acp-apply-allow)"
FAKE_ACP_MODE=ask FAKE_ACP_OPTION_LOG="$OPTLOG" \
  acp_boss "$ASA" dispatch acp-apply-allow --project acp-test --runner opencode-ask >/dev/null
if acp_wait_phase "$SA" blocked; then ok; else bad "acp apply allow: never blocked"; fi
out="$(acp_boss "$ASA" answer acp-apply-allow allow_always --project acp-test)"
check_eq "acp apply allow: grant recorded" "true" "$(printf '%s' "$out" | jq -r '.grant')"
check_eq "acp apply allow: stored" "1" "$(jq -r '.acp.apply_allows | length' "$SA")"
check_eq "acp apply allow: sent once" "allow_once" \
  "$(jq -sr '[.[] | select(.id == 9000)][-1].response.result.outcome.optionId' "$OPTLOG")"
check_eq "acp apply allow: no global grant file" "true" \
  "$([ ! -e "$XDG_CONFIG_HOME/goose/permission.yaml" ] && echo true || echo false)"
acp_wait_phase "$SA" idle || bad "acp apply allow: did not finish the turn"
out="$(acp_boss "$ASA" retrigger acp-apply-allow --project acp-test)"
check_eq "acp apply allow: retrigger" "retriggered" "$(printf '%s' "$out" | jq -r '.status')"
i=0
while [ "$i" -lt 100 ]; do
  [ "$(acp_count "$EVA" acp_stop)" -ge 2 ] && break
  sleep 0.1
  i=$((i + 1))
done
check_eq "acp apply allow: grant persists" "1" "$(jq -r '.acp.apply_allows | length' "$SA")"
check_eq "acp apply allow: auto allow event" "1" \
  "$(jq -Rrc 'select(length > 0) | (fromjson? | select(type=="object")) | select(.event=="acp_permission" and .decision=="allow" and .apply_allow==true)' "$EVA" | wc -l | tr -d ' ')"
out="$(acp_boss "$ASA" retrigger acp-apply-allow --project acp-test)"
check_eq "acp apply allow: second retrigger" "retriggered" "$(printf '%s' "$out" | jq -r '.status')"
i=0
while [ "$i" -lt 100 ]; do
  [ "$(acp_count "$EVA" acp_stop)" -ge 3 ] && break
  sleep 0.1
  i=$((i + 1))
done
check_eq "acp apply allow: grant still persists" "1" "$(jq -r '.acp.apply_allows | length' "$SA")"
check_eq "acp apply allow: second auto allow event" "2" \
  "$(jq -Rrc 'select(length > 0) | (fromjson? | select(type=="object")) | select(.event=="acp_permission" and .decision=="allow" and .apply_allow==true)' "$EVA" | wc -l | tr -d ' ')"
check_eq "acp apply allow: second sent once" "allow_once" \
  "$(jq -sr '[.[] | select(.id == 9000)][-1].response.result.outcome.optionId' "$OPTLOG")"
acp_boss "$ASA" finish acp-apply-allow --project acp-test >/dev/null 2>&1

# 64e. Without an allow-once option an automatic allow fails closed; an
# Explorer allow-always is refused for an OpenCode ACP runner.
make_change "$AP" acp-no-once '- [ ] 1.1 Do the work.'
ASN="$TMP/acp-state-no-once"; mkdir -p "$ASN"
SN="$(acp_state "$ASN" "$AP" acp-no-once)"
FAKE_ACP_MODE=ask_no_once acp_boss "$ASN" dispatch acp-no-once --project acp-test --runner opencode-acp >/dev/null
if acp_wait_phase "$SN" blocked; then ok; else bad "acp no once: did not fail closed"; fi
err="$(acp_boss_fail "$ASN" answer acp-no-once allow_always --project acp-test)"
check_contains "acp no once: allow-always refused" "no_allow_once" "$err"
acp_boss "$ASN" interrupt acp-no-once --project acp-test >/dev/null 2>&1
acp_boss "$ASN" finish acp-no-once --project acp-test --force >/dev/null 2>&1

# 64f. The doctor reports the effective OpenCode permission configuration and
# creates no profile; the probe leaves no session behind.
DAS="$TMP/acp-doctor-state"; mkdir -p "$DAS"
DTMP="$TMP/acp-doctor-tmp"; mkdir -p "$DTMP"
out="$(TMPDIR="$DTMP" HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$ACP_CONF" \
  run_boss_state "$DAS" doctor --project acp-test --json 2>/dev/null)"
check_eq "acp doctor: runner ok" "ok" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_runner:opencode-acp") | .status')"
check_eq "acp doctor: policy warns without deny" "warn" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_policy:opencode-acp") | .status')"
check_contains "acp doctor: names OpenCode permissions" "OpenCode permissions" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_policy:opencode-acp") | .hint')"
check_contains "acp doctor: names the broad allow" "broad allow" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_policy:opencode-acp") | .hint')"
check_eq "acp doctor: no session left" "ok" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_probe_session:opencode-acp") | .status')"
if [ -z "$(ls -A "$DTMP" 2>/dev/null)" ]; then ok; else bad "acp doctor: probe left temporary state"; fi

# 64f.1 A known memory plugin in the effective OpenCode config is a warning
# that names the plugin and the way to leave it out; without one there is no
# warning, and the doctor changes no file.
PLUGIN_CONF="$TMP/acp-doctor-plugin.toml"
cat >"$PLUGIN_CONF" <<EOF
default = "native"

[projects]
acp-test = "$AP"

[runners.native]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"

[missions]
EOF
PLUGIN_BASE='{"type":"document","path":"/stub/opencode.jsonc","info":{"permissions":[{"action":"*","resource":"*","effect":"allow"}]}}'
PLUGIN_ON='[{"type":"document","path":"/stub/opencode.jsonc","info":{"permissions":[{"action":"*","resource":"*","effect":"allow"}],"plugins":["opencode-supermemory"]}}]'
out="$(OPENCODE_STUB_DEBUG_CONFIG="$PLUGIN_ON" BOSS_CONFIG="$PLUGIN_CONF" \
  run_boss_state "$DAS" doctor --project acp-test --json 2>/dev/null)"
check_eq "acp doctor: memory plugin warns" "warn" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="opencode_memory_plugins") | .status')"
check_contains "acp doctor: names the plugin" "opencode-supermemory" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="opencode_memory_plugins") | .hint')"
check_contains "acp doctor: names the exclusion" "OPENCODE_CONFIG_CONTENT" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="opencode_memory_plugins") | .hint')"
out="$(OPENCODE_STUB_DEBUG_CONFIG="[$PLUGIN_BASE]" BOSS_CONFIG="$PLUGIN_CONF" \
  run_boss_state "$DAS" doctor --project acp-test --json 2>/dev/null)"
check_eq "acp doctor: no memory plugin is quiet" "ok" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="opencode_memory_plugins") | .status')"

# 64g. The policy check reads the effective OpenCode rules, never a permission
# store: a broad allow is reported as the boundary, an explicit deny verifies.
WCONF="$TMP/acp-weakened.toml"
cat >"$WCONF" <<EOF
default = "opencode-acp"

[projects]
acp-test = "$AP"

[runners.opencode-acp]
start = "acp"
command = "fake-opencode"
model = "model-a"
mode = ""
policy = "allow"

[missions]
EOF
allow_cfg='[{"type":"document","info":{"permissions":[{"action":"*","resource":"*","effect":"allow"}]}}]'
deny_cfg='[{"type":"document","info":{"permissions":[{"action":"*","resource":"*","effect":"deny"}]}}]'
out="$(OPENCODE_STUB_DEBUG_CONFIG="$allow_cfg" run_lib policy_check \
  '{"name":"opencode-acp","kind":"acp","deny":["git push --force*"]}' "$AP")"
check_eq "acp policy: broad allow is missing" "missing" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "acp policy: broad allow boundary" "broad allow" "$(printf '%s' "$out" | jq -r '.boundary')"
check_contains "acp policy: names the missing pattern" "git push --force*" "$(printf '%s' "$out" | jq -r '.missing | join(",")')"
out="$(TMPDIR="$DTMP" OPENCODE_STUB_DEBUG_CONFIG="$allow_cfg" HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$WCONF" \
  run_boss_state "$DAS" doctor --project acp-test --json 2>/dev/null)"
check_eq "acp doctor: policy warn" "warn" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="policy") | .status')"
check_eq "acp doctor: runner policy warn" "warn" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_policy:opencode-acp") | .status')"
check_contains "acp doctor: runner policy names OpenCode" "OpenCode permissions" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_policy:opencode-acp") | .hint')"
out="$(OPENCODE_STUB_DEBUG_CONFIG="$deny_cfg" run_lib policy_check \
  '{"name":"opencode-acp","kind":"acp","deny":["git push --force*"]}' "$AP")"
check_eq "acp policy: explicit deny verified" "verified" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "acp policy: explicit deny boundary" "effective rules" "$(printf '%s' "$out" | jq -r '.boundary')"
out="$(TMPDIR="$DTMP" OPENCODE_STUB_DEBUG_CONFIG="$deny_cfg" HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$WCONF" \
  run_boss_state "$DAS" doctor --project acp-test --json 2>/dev/null)"
check_eq "acp doctor: verified policy ok" "ok" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_policy:opencode-acp") | .status')"

# 65. Cancel during generation, during a tool call, and a timeout.
make_change "$AP" acp-cancel '- [ ] 1.1 Do the work.'
AS6="$TMP/acp-state-6"; mkdir -p "$AS6"
S6="$(acp_state "$AS6" "$AP" acp-cancel)"
FAKE_ACP_MODE=cancel acp_boss "$AS6" dispatch acp-cancel --project acp-test --runner opencode-acp >/dev/null
sleep 0.3
T6="$(jq -r '.tab_id // empty' "$S6")"
CLOSE6="$TMP/acp-interrupt-tab-close.log"
out="$(HERDR_TAB_CLOSE_LOG="$CLOSE6" acp_boss "$AS6" interrupt acp-cancel --project acp-test)"
check_eq "acp cancel: generation status" "cancelled" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "acp cancel: stop reason" "cancelled" "$(jq -r '.acp.last_stop_reason' "$S6")"
check_eq "acp cancel: tab closed" "true" "$(printf '%s' "$out" | jq -r '.tab_closed')"
check_eq "acp cancel: closed recorded tab" "$T6" "$(cat "$CLOSE6" 2>/dev/null)"
check_eq "acp cancel: tab id cleared" "null" "$(jq -r '.tab_id // "null"' "$S6")"
RTAB6="$TMP/acp-retrigger-tab.log"
out="$(HERDR_TAB_CREATE_LOG="$RTAB6" acp_boss "$AS6" retrigger acp-cancel --project acp-test)"
check_eq "acp cancel: retrigger status" "retriggered" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "acp cancel: retrigger recreates tab" "--label acp-cancel" "$(cat "$RTAB6" 2>/dev/null)"
check_eq "acp cancel: retrigger records tab" "true" \
  "$(jq -r '.tab_id != null' "$S6")"
acp_boss "$AS6" finish acp-cancel --project acp-test >/dev/null 2>&1

make_change "$AP" acp-cancel-tool '- [ ] 1.1 Do the work.'
AS7="$TMP/acp-state-7"; mkdir -p "$AS7"
S7="$(acp_state "$AS7" "$AP" acp-cancel-tool)"
FAKE_ACP_MODE=cancel_tool acp_boss "$AS7" dispatch acp-cancel-tool --project acp-test --runner opencode-acp >/dev/null
sleep 0.6
T7="$(jq -r '.tab_id // empty' "$S7")"
CLOSE7="$TMP/acp-keep-tab-close.log"
out="$(HERDR_TAB_CLOSE_LOG="$CLOSE7" acp_boss "$AS7" interrupt acp-cancel-tool --project acp-test --keep-tab)"
check_eq "acp cancel tool: status" "cancelled" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "acp cancel tool: stop reason" "cancelled" "$(jq -r '.acp.last_stop_reason' "$S7")"
check_eq "acp keep tab: kept" "true" "$(printf '%s' "$out" | jq -r '.tab_kept')"
check_eq "acp keep tab: not closed" "false" "$(printf '%s' "$out" | jq -r '.tab_closed')"
check_eq "acp keep tab: state flag" "true" "$(jq -r '.tab_kept // false' "$S7")"
check_eq "acp keep tab: tab id kept" "$T7" "$(jq -r '.tab_id' "$S7")"
check_eq "acp keep tab: close log empty" "" "$(cat "$CLOSE7" 2>/dev/null)"
acp_boss "$AS7" finish acp-cancel-tool --project acp-test >/dev/null 2>&1

make_change "$AP" acp-cancel-unconfirmed '- [ ] 1.1 Do the work.'
AS8="$TMP/acp-state-8"; mkdir -p "$AS8"
S8="$(acp_state "$AS8" "$AP" acp-cancel-unconfirmed)"
FAKE_ACP_MODE=slow BOSS_ACP_CANCEL_TIMEOUT_S=1 acp_boss "$AS8" dispatch acp-cancel-unconfirmed --project acp-test --runner opencode-acp >/dev/null
sleep 0.3
out="$(BOSS_ACP_CANCEL_TIMEOUT_S=1 acp_boss "$AS8" interrupt acp-cancel-unconfirmed --project acp-test)"
check_eq "acp cancel unconfirmed: status" "cancel_unconfirmed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "acp cancel unconfirmed: state" "cancel_unconfirmed" "$(jq -r '.acp.last_stop_reason' "$S8")"
BOSS_ACP_CANCEL_TIMEOUT_S=1 acp_boss "$AS8" finish acp-cancel-unconfirmed --project acp-test --force >/dev/null 2>&1

# 66. Resume loads the session and deduplicates the replay.
make_change "$AP" acp-resume '- [ ] 1.1 Do the work.'
AS9="$TMP/acp-state-9"; mkdir -p "$AS9"
S9="$(acp_state "$AS9" "$AP" acp-resume)"
FAKE_ACP_MODE=allow acp_boss "$AS9" dispatch acp-resume --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$S9" || bad "acp resume: first turn did not finish"
kill_acp_supervisor "$S9"
sleep 0.3
out="$(FAKE_ACP_MODE=load acp_boss "$AS9" resume acp-resume --project acp-test)"
check_eq "acp resume: status" "resumed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "acp resume: still no profile" "null" "$(jq -r '.acp.profile_root // "null"' "$S9")"
check_eq "acp resume: load event" "1" "$(acp_count "$(acp_events_file "$AS9" "$AP" acp-resume)" acp_load)"
TR9="$(jq -r '.acp.transcript' "$S9")"
check_contains "acp resume: boundary" '"reason":"session_load"' "$(cat "$TR9")"
check_contains "acp resume: replayed message" "after reload" "$(cat "$TR9")"
check_eq "acp resume: replay deduplicated" "1" "$(grep -c '"message_id":"m1"' "$TR9" || true)"
acp_boss "$AS9" finish acp-resume --project acp-test >/dev/null 2>&1

make_change "$AP" acp-no-load '- [ ] 1.1 Do the work.'
AS10="$TMP/acp-state-10"; mkdir -p "$AS10"
S10="$(acp_state "$AS10" "$AP" acp-no-load)"
FAKE_ACP_MODE=no_load acp_boss "$AS10" dispatch acp-no-load --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$S10" || true
kill_acp_supervisor "$S10"
sleep 0.2
err="$(FAKE_ACP_MODE=load acp_boss_fail "$AS10" resume acp-no-load --project acp-test)"
check_contains "acp no load: unresumable" "unresumable" "$err"
check_contains "acp no load: offers retrigger" "boss retrigger" "$err"
rm -f "$S10"

# 67. Slots follow the supervisor: a live one consumes a slot, a dead one frees
# it and wakes the boss exactly once.
make_change "$AP" acp-slot-a '- [ ] 1.1 Do the work.'
make_change "$AP" acp-slot-b '- [ ] 1.1 Do the work.'
AS11="$TMP/acp-state-11"; mkdir -p "$AS11"
S11A="$(acp_state "$AS11" "$AP" acp-slot-a)"
FAKE_ACP_MODE=allow acp_boss "$AS11" dispatch acp-slot-a --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$S11A" || bad "acp slots: first apply did not start"
check_eq "acp slots: live supervisor counts" "1" \
  "$(HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$ACP_CONF" run_lib_state "$AS11" open_apply_count)"
err="$(acp_boss_fail "$AS11" dispatch acp-slot-b --project acp-test --runner opencode-acp)"
check_contains "acp slots: limit refuses" "parallel_limit" "$err"
check_contains "acp slots: current and max" '"current":1' "$err"
kill_acp_supervisor "$S11A"
# Wait until the supervisor has really exited; a fixed sleep races the
# graceful shutdown on a loaded host and turns this into a false failure.
S11A_PID="$(jq -r '.acp.supervisor_pid // empty' "$S11A" 2>/dev/null || true)"
i=0
while [ "$i" -lt 100 ] && [ -n "$S11A_PID" ] && kill -0 "$S11A_PID" 2>/dev/null; do
  sleep 0.1
  i=$((i + 1))
done
check_eq "acp slots: dead supervisor frees the slot" "0" \
  "$(HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$ACP_CONF" run_lib_state "$AS11" open_apply_count)"
acp_wait_event "$(acp_events_file "$AS11" "$AP" acp-slot-a)" lost \
  || bad "acp slots: no crash wake"
# The dead apply still holds its (exclusive) lock until it is finished; the
# crash wake is what tells the Explorer to do that.
acp_boss "$AS11" finish acp-slot-a --project acp-test --force >/dev/null 2>&1 || true
out="$(acp_boss "$AS11" dispatch acp-slot-b --project acp-test --runner opencode-acp)"
check_eq "acp slots: dispatch after the crash" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "acp slots: crash wake" "1" "$(acp_count "$(acp_events_file "$AS11" "$AP" acp-slot-a)" lost)"
S11B="$(acp_state "$AS11" "$AP" acp-slot-b)"
if [ -f "$S11B" ]; then ok; else bad "acp slots: second apply state missing"; fi
acp_boss "$AS11" finish acp-slot-b --project acp-test >/dev/null 2>&1

# A timed-out ACP merge test still holds a slot without a live supervisor.
ATS="$TMP/acp-timeout-slot-state"; mkdir -p "$ATS/applies"
jq -n --arg p "$AP" '{change:"acp-timeout",project:$p,transport:"acp",merge_state:"test_timeout",merged:true,merge_test:"timeout",acp:{supervisor_pid:null}}' \
  >"$ATS/applies/acp-timeout.json"
check_eq "acp test_timeout: consumes a slot" "1" \
  "$(HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$ACP_CONF" run_lib_state "$ATS" open_apply_count)"

# A long state root must not overflow the Unix socket path (macOS sun_path).
LS="$TMP/long-state-$(printf '%080d' 0)"
LSOCK="$(run_lib_state "$LS" acp_socket_for "$LS/state.json")"
check_eq "acp socket: long state dir stays short" "1" \
  "$([ "${#LSOCK}" -le 90 ] && printf 1 || printf 0)"

# 68. Locks remain transport-neutral: an ACP apply holds its declared lock.
WL="$TMP/acp-lock-project"
make_git_project "$WL"
make_change "$WL" lock-a '- [ ] 1.1 Code.'
make_change "$WL" lock-b '- [ ] 1.1 Code.'
plan_commit "$WL" lock-a >/dev/null 2>&1
plan_commit "$WL" lock-b >/dev/null 2>&1
LCONF="$TMP/acp-lock.toml"
acp_config "$LCONF" "$WL" allow "max_parallel = 2"
LS="$TMP/acp-lock-state"; mkdir -p "$LS"
FAKE_ACP_MODE=allow HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$LCONF" \
  run_boss_state "$LS" dispatch lock-a --project acp-test --runner opencode-acp --worktree --touches src/a >/dev/null
LSFA="$(acp_state "$LS" "$WL" lock-a)"
acp_wait_stop "$LSFA" || true
err="$(FAKE_ACP_MODE=allow HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$LCONF" \
  run_boss_fail_state "$LS" dispatch lock-b --project acp-test --runner opencode-acp --worktree --touches src/a)"
check_contains "acp locks: conflict refused" "lock_conflict" "$err"
check_contains "acp locks: names the holder" "lock-a" "$err"
HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$LCONF" run_boss_state "$LS" finish lock-a --project acp-test >/dev/null 2>&1 || true

# 69. Doctor validates an ACP runner only when configured.
doc_acp() {
  local conf="$1" state="$2"
  HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$conf" run_boss_state "$state" doctor --project acp-test --json 2>/dev/null
}
DAS="$TMP/acp-doctor-state"; mkdir -p "$DAS"
out="$(doc_acp "$ACP_CONF" "$DAS")"
check_eq "acp doctor: healthy runner" "ok" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_runner:opencode-acp") | .status')"
DCONF="$TMP/acp-doctor-missing.toml"
acp_config "$DCONF" "$AP"
printf '\n[runners.missing]\nstart = "acp"\ncommand = "definitely-not-an-agent"\n' >>"$DCONF"
out="$(doc_acp "$DCONF" "$DAS")"
check_eq "acp doctor: missing command fails" "fail" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_runner:missing") | .status')"
check_contains "acp doctor: names the binary" "definitely-not-an-agent" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_runner:missing") | .hint')"
out="$(FAKE_ACP_MODE=no_handshake doc_acp "$ACP_CONF" "$DAS")"
check_eq "acp doctor: handshake failure" "fail" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_runner:opencode-acp") | .status')"
check_contains "acp doctor: handshake message" "fake handshake failure" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_runner:opencode-acp") | .hint')"
MCONF="$TMP/acp-doctor-model.toml"
acp_config "$MCONF" "$AP"
printf '\n[runners.wrongmodel]\nstart = "acp"\ncommand = "fake-opencode"\nmodel = "model-x"\n' >>"$MCONF"
out="$(doc_acp "$MCONF" "$DAS")"
check_eq "acp doctor: unknown model fails" "fail" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_runner:wrongmodel") | .status')"
check_contains "acp doctor: names offered models" "model-a, model-b" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="acp_runner:wrongmodel") | .hint')"

# 70. boss acp-event writes one wake; a parked apply records but stays quiet.
make_change "$AP" event-change '- [ ] 1.1 Code.'
EVS="$TMP/acp-event-state"; mkdir -p "$EVS/applies"
ESF="$EVS/applies/$(run_lib sha1_hex "$AP")-event-change.json"
jq -n --arg c event-change --arg p "$AP" \
  '{change:$c, project:$p, agent:"apply-event-change", pane_id:"p-ev", tab_id:"tab-ev",
    workspace_id:"ws-1", boss:"boss-ws-1", boss_pane:"p-boss", boss_workspace:"ws-1",
    boss_cwd:$p, waiter_pid:null}' >"$ESF"
out="$(acp_boss "$EVS" acp-event "$ESF" blocked blocked 'Apply event-change: blocked.')"
check_eq "acp-event: wake sent" "true" "$(printf '%s' "$out" | jq -r '.wake')"
EEV="$(acp_events_file "$EVS" "$AP" event-change)"
check_eq "acp-event: blocked event" "1" "$(acp_count "$EEV" blocked)"
check_eq "acp-event: one wake" "1" "$(acp_count "$EEV" wake)"
jq '.parked = true' "$ESF" >"$ESF.tmp" && mv "$ESF.tmp" "$ESF"
out="$(acp_boss "$EVS" acp-event "$ESF" settled idle 'Apply event-change: idle.')"
check_eq "acp-event: parked quiet" "true" "$(printf '%s' "$out" | jq -r '.parked')"
check_eq "acp-event: parked no wake" "false" "$(printf '%s' "$out" | jq -r '.wake')"
check_eq "acp-event: still one wake" "1" "$(acp_count "$EEV" wake)"
check_eq "acp-event: settled recorded" "1" "$(acp_count "$EEV" settled)"
rm -f "$ESF"

# 71. The ACP prompt is CLI-based and never assumes a slash command.
pprompt="$(run_apply_lib compose_acp_apply_prompt "$AP" prompt-change "" "" "" \
  "Commit policy: do not commit." "End your turn." "")"
check_contains "acp prompt unit: change" "prompt-change" "$pprompt"
check_contains "acp prompt unit: CLI apply" "openspec instructions apply" "$pprompt"
check_not_contains "acp prompt unit: no slash" "/opsx" "$pprompt"
pprompt="$(run_apply_lib compose_acp_apply_prompt "$AP" prompt-change "" "" "" "" "" "/opsx-apply prompt-change")"
check_not_contains "acp prompt unit: slash template ignored" "/opsx" "$pprompt"

# 72. End-to-end: dispatch -> blocked -> answer -> end_turn -> status -> finish.
make_change "$AP" acp-e2e '- [ ] 1.1 Do the work.'
AS12="$TMP/acp-state-12"; mkdir -p "$AS12"
S12="$(acp_state "$AS12" "$AP" acp-e2e)"
FAKE_ACP_MODE=ask HERDR_SEND_KEYS_LOG="$KEYS_LOG" acp_boss "$AS12" dispatch acp-e2e --project acp-test --runner opencode-ask >/dev/null
if acp_wait_phase "$S12" blocked; then ok; else bad "acp e2e: never blocked"; fi
acp_boss "$AS12" answer acp-e2e allow_once --project acp-test >/dev/null
acp_wait_phase "$S12" idle || bad "acp e2e: did not finish the turn"
out="$(acp_boss "$AS12" status acp-e2e --project acp-test --json 2>/dev/null)"
check_eq "acp e2e: status idle" "idle" "$(printf '%s' "$out" | jq -r '.agent_state')"
check_eq "acp e2e: stop reason" "end_turn" "$(printf '%s' "$out" | jq -r '.last_stop_reason')"
check_eq "acp e2e: usage" "2" "$(printf '%s' "$out" | jq -r '.acp_usage.inputTokens')"
check_eq "acp e2e: transcript path" "$(jq -r '.acp.transcript' "$S12")" "$(printf '%s' "$out" | jq -r '.acp_transcript')"
E2E_SOCKET="$(jq -r '.acp.control_socket // empty' "$S12")"
out="$(acp_boss "$AS12" finish acp-e2e --project acp-test)"
check_eq "acp e2e: finished" "finished" "$(printf '%s' "$out" | jq -r '.status')"
if [ -f "$S12" ]; then bad "acp e2e: state after finish"; else ok; fi
if [ -n "$E2E_SOCKET" ] && [ -S "$E2E_SOCKET" ]; then bad "acp e2e: socket after finish"; else ok; fi
# No ACP interrupt may send keystrokes: only the display tail is ever typed.
check_not_contains "acp e2e: no interrupt keystrokes" "esc" "$(cat "$KEYS_LOG")"


# 73. Status names the runner and the aggregate view uses the same liveness
# rule as the per-apply view: a live supervisor is never reported dead.
make_change "$AP" acp-observability '- [ ] 1.1 Do the work.'
AS13="$TMP/acp-state-13"; mkdir -p "$AS13"
S13="$(acp_state "$AS13" "$AP" acp-observability)"
FAKE_ACP_MODE=allow acp_boss "$AS13" dispatch acp-observability --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$S13" || bad "acp observability: no stop reason"
out="$(acp_boss "$AS13" status acp-observability --project acp-test --json 2>/dev/null)"
check_eq "acp status: runner" "opencode-acp" "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "acp status: model" "model-a" "$(printf '%s' "$out" | jq -r '.acp.model')"
check_eq "acp status: no mode" "null" "$(printf '%s' "$out" | jq -r '.acp.mode // "null"')"
check_eq "acp status: no pending list" "0" "$(printf '%s' "$out" | jq -r '.pending_permissions | length')"
check_eq "acp status: no pending alias" "null" "$(printf '%s' "$out" | jq -r '.pending_permission')"
check_eq "acp status: not stalled" "false" "$(printf '%s' "$out" | jq -r '.acp_stalled')"
agg="$(acp_boss "$AS13" status --json 2>/dev/null)"
check_eq "acp aggregate: waiter alive" "true" \
  "$(printf '%s' "$agg" | jq -r '.applies[] | select(.change=="acp-observability") | .waiter_alive')"
check_eq "acp aggregate: waiter pid is the supervisor" "$(jq -r '.acp.supervisor_pid' "$S13")" \
  "$(printf '%s' "$agg" | jq -r '.applies[] | select(.change=="acp-observability") | .waiter_pid')"
check_eq "acp aggregate: runner" "opencode-acp" \
  "$(printf '%s' "$agg" | jq -r '.applies[] | select(.change=="acp-observability") | .runner')"
agg_text="$(acp_boss "$AS13" status 2>/dev/null)"
check_contains "acp aggregate: alive in text" "waiter: alive (pid $(jq -r '.acp.supervisor_pid' "$S13"))" "$agg_text"
check_contains "acp aggregate: names the runner" "opencode-acp" "$agg_text"
check_not_contains "acp aggregate: never reports a live supervisor as dead" "waiter: DEAD" "$agg_text"
acp_boss "$AS13" finish acp-observability --project acp-test >/dev/null 2>&1

# 74. last_update describes the last message, not its final token: streamed
# chunks are joined, a whitespace-only chunk and a usage update are ignored.
make_change "$AP" acp-stream '- [ ] 1.1 Do the work.'
AS14="$TMP/acp-state-14"; mkdir -p "$AS14"
S14="$(acp_state "$AS14" "$AP" acp-stream)"
FAKE_ACP_MODE=stream acp_boss "$AS14" dispatch acp-stream --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$S14" || bad "acp stream: no stop reason"
out="$(acp_boss "$AS14" status acp-stream --project acp-test --json 2>/dev/null)"
check_eq "acp last update: joined message" "Refactor the status JSON now." \
  "$(printf '%s' "$out" | jq -r '.acp_last_update')"
check_eq "acp last update: state field" "Refactor the status JSON now." \
  "$(printf '%s' "$out" | jq -r '.acp.last_update')"
check_contains "acp last update: text view" "last update: Refactor the status JSON now." \
  "$(acp_boss "$AS14" status acp-stream --project acp-test 2>/dev/null)"
acp_boss "$AS14" finish acp-stream --project acp-test >/dev/null 2>&1

# 75. The turn timeout is bounded by default and records turn_timeout.
defaults="$(bash -c '. "$1/runtime/bin/boss-lib.sh"; printf "%s %s" "$BOSS_ACP_TURN_TIMEOUT_S" "$BOSS_ACP_STALL_S"' _ "$ROOT")"
check_eq "acp defaults: turn timeout and stall" "7200 1800" "$defaults"
make_change "$AP" acp-turn-timeout '- [ ] 1.1 Do the work.'
AS15="$TMP/acp-state-15"; mkdir -p "$AS15"
S15="$(acp_state "$AS15" "$AP" acp-turn-timeout)"
EV15="$(acp_events_file "$AS15" "$AP" acp-turn-timeout)"
FAKE_ACP_MODE=slow BOSS_ACP_TURN_TIMEOUT_S=1 BOSS_ACP_STALL_S=0 \
  acp_boss "$AS15" dispatch acp-turn-timeout --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$S15" 200 || bad "acp turn timeout: no stop reason"
check_eq "acp turn timeout: stop reason" "turn_timeout" "$(jq -r '.acp.last_stop_reason' "$S15")"
check_eq "acp turn timeout: phase idle" "idle" "$(jq -r '.acp.phase' "$S15")"
acp_wait_event "$EV15" settled || bad "acp turn timeout: no settled wake"
check_eq "acp turn timeout: wake names it" "1" \
  "$(jq -Rrc 'select(length > 0) | (fromjson? | select(type=="object")) | select(.event=="settled" and .state=="turn_timeout")' "$EV15" | wc -l | tr -d ' ')"
check_eq "acp turn timeout: no stall" "0" "$(acp_count "$EV15" stalled)"
acp_boss "$AS15" finish acp-turn-timeout --project acp-test --force >/dev/null 2>&1

# 76. A silent working turn wakes once with 'stalled'; the phase stays
# working and the state carries the flag.
make_change "$AP" acp-stall '- [ ] 1.1 Do the work.'
AS16="$TMP/acp-state-16"; mkdir -p "$AS16"
S16="$(acp_state "$AS16" "$AP" acp-stall)"
EV16="$(acp_events_file "$AS16" "$AP" acp-stall)"
FAKE_ACP_MODE=slow BOSS_ACP_STALL_S=1 BOSS_ACP_TURN_TIMEOUT_S=0 \
  acp_boss "$AS16" dispatch acp-stall --project acp-test --runner opencode-acp >/dev/null
if acp_wait_event "$EV16" stalled 100; then ok; else bad "acp stall: no stalled wake"; fi
check_eq "acp stall: one wake" "1" "$(acp_count "$EV16" stalled)"
check_eq "acp stall: wake state" "stalled" \
  "$(jq -r 'select(.event=="stalled") | .state' "$EV16" | head -n 1)"
check_contains "acp stall: names the last activity" "tool shell" \
  "$(jq -r 'select(.event=="stalled") | .text' "$EV16" | head -n 1)"
check_contains "acp stall: child and reader alive" "child: alive, reader: alive" \
  "$(jq -r 'select(.event=="stalled") | .text' "$EV16" | head -n 1)"
check_contains "acp stall: reports the age" "age " \
  "$(jq -r 'select(.event=="stalled") | .text' "$EV16" | head -n 1)"
check_eq "acp stall: last activity time recorded" "true" \
  "$(jq -r '.acp.last_activity_at != null' "$S16")"
check_eq "acp stall: state flag" "true" "$(jq -r '.acp.stalled' "$S16")"
check_eq "acp stall: phase stays working" "working" "$(jq -r '.acp.phase' "$S16")"
stall_text="$(acp_boss "$AS16" status acp-stall --project acp-test 2>/dev/null)"
check_contains "acp stall: status shows it" "acp stalled: yes" "$stall_text"
check_contains "acp stall: status names child and reader" "acp child: true, reader: true" "$stall_text"
check_contains "acp stall: status names the last activity" "acp last activity:" "$stall_text"
out="$(acp_boss "$AS16" status acp-stall --project acp-test --json 2>/dev/null)"
check_eq "acp stall: json flag" "true" "$(printf '%s' "$out" | jq -r '.acp_stalled')"
check_eq "acp stall: json child" "true" "$(printf '%s' "$out" | jq -r '.acp_child_alive')"
check_eq "acp stall: json reader" "true" "$(printf '%s' "$out" | jq -r '.acp_reader_alive')"
sleep 1.5
check_eq "acp stall: still one wake" "1" "$(acp_count "$EV16" stalled)"
acp_boss "$AS16" finish acp-stall --project acp-test --force >/dev/null 2>&1

# 76a. A long-running tool call that keeps emitting updates is not a stall.
make_change "$AP" acp-progress '- [ ] 1.1 Do the work.'
AS17="$TMP/acp-state-17"; mkdir -p "$AS17"
S17="$(acp_state "$AS17" "$AP" acp-progress)"
EV17="$(acp_events_file "$AS17" "$AP" acp-progress)"
FAKE_ACP_MODE=progress BOSS_ACP_STALL_S=1 BOSS_ACP_TURN_TIMEOUT_S=0 \
  acp_boss "$AS17" dispatch acp-progress --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$S17" 200 || bad "acp progress: no stop reason"
check_eq "acp progress: long command is not a stall" "0" "$(acp_count "$EV17" stalled)"
check_eq "acp progress: stop reason" "end_turn" "$(jq -r '.acp.last_stop_reason' "$S17")"
check_eq "acp progress: not stalled" "false" "$(jq -r '.acp.stalled' "$S17")"
acp_boss "$AS17" finish acp-progress --project acp-test >/dev/null 2>&1

# 76b. New activity clears a reported stall and restarts the timer.
make_change "$AP" acp-stall-resume '- [ ] 1.1 Do the work.'
AS18="$TMP/acp-state-18"; mkdir -p "$AS18"
S18="$(acp_state "$AS18" "$AP" acp-stall-resume)"
EV18="$(acp_events_file "$AS18" "$AP" acp-stall-resume)"
FAKE_ACP_MODE=stall_resume BOSS_ACP_STALL_S=1 BOSS_ACP_TURN_TIMEOUT_S=0 \
  acp_boss "$AS18" dispatch acp-stall-resume --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$S18" 200 || bad "acp stall resume: no stop reason"
check_eq "acp stall resume: one stall" "1" "$(acp_count "$EV18" stalled)"
check_eq "acp stall resume: cleared by activity" "false" "$(jq -r '.acp.stalled' "$S18")"
check_eq "acp stall resume: stop reason" "end_turn" "$(jq -r '.acp.last_stop_reason' "$S18")"
acp_boss "$AS18" finish acp-stall-resume --project acp-test >/dev/null 2>&1

# 76c. A blocked turn waits for the Explorer and is not a stall.
make_change "$AP" acp-stall-blocked '- [ ] 1.1 Do the work.'
AS19="$TMP/acp-state-19"; mkdir -p "$AS19"
S19="$(acp_state "$AS19" "$AP" acp-stall-blocked)"
EV19="$(acp_events_file "$AS19" "$AP" acp-stall-blocked)"
FAKE_ACP_MODE=ask BOSS_ACP_STALL_S=1 BOSS_ACP_TURN_TIMEOUT_S=0 \
  acp_boss "$AS19" dispatch acp-stall-blocked --project acp-test --runner opencode-ask >/dev/null
if acp_wait_phase "$S19" blocked; then ok; else bad "acp stall blocked: never blocked"; fi
sleep 2
check_eq "acp stall blocked: blocked phase excluded" "0" "$(acp_count "$EV19" stalled)"
acp_boss "$AS19" answer acp-stall-blocked allow_once --project acp-test >/dev/null
acp_wait_phase "$S19" idle || bad "acp stall blocked: did not finish the turn"
check_eq "acp stall blocked: still no stall" "0" "$(acp_count "$EV19" stalled)"
acp_boss "$AS19" finish acp-stall-blocked --project acp-test >/dev/null 2>&1

# 76d. A reader that stops while the child still runs ends the turn as
# transport_lost, wakes once, reports child/reader/last activity in status, and
# a retrigger resumes the session without losing uncommitted files.
make_change "$AP" acp-transport-lost '- [ ] 1.1 Do the work.'
AS21="$TMP/acp-state-21"; mkdir -p "$AS21"
S21="$(acp_state "$AS21" "$AP" acp-transport-lost)"
EV21="$(acp_events_file "$AS21" "$AP" acp-transport-lost)"
MODE21="$TMP/acp-mode-21"; printf 'close_stdout\n' >"$MODE21"
FAKE_ACP_MODE_FILE="$MODE21" BOSS_ACP_STALL_S=0 BOSS_ACP_TURN_TIMEOUT_S=0 \
  acp_boss "$AS21" dispatch acp-transport-lost --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$S21" 200 || bad "acp transport lost: no stop reason"
check_eq "acp transport lost: stop reason" "transport_lost" "$(jq -r '.acp.last_stop_reason' "$S21")"
check_eq "acp transport lost: phase idle" "idle" "$(jq -r '.acp.phase' "$S21")"
check_contains "acp transport lost: reason recorded" "output stream closed" \
  "$(jq -r '.acp.transport_lost_reason' "$S21")"
check_eq "acp transport lost: child alive" "true" "$(jq -r '.acp.child_alive' "$S21")"
check_eq "acp transport lost: reader gone" "false" "$(jq -r '.acp.reader_alive' "$S21")"
check_contains "acp transport lost: transcript reason" '"stop_reason":"transport_lost"' \
  "$(cat "$(jq -r '.acp.transcript' "$S21")")"
acp_wait_event "$EV21" settled || bad "acp transport lost: no wake"
acp_wait_event "$EV21" wake || bad "acp transport lost: no delivered wake"
check_eq "acp transport lost: one transport_lost wake" "1" \
  "$(jq -Rrc 'select(length > 0) | (fromjson? | select(type=="object")) | select(.event=="settled" and .state=="transport_lost")' "$EV21" | wc -l | tr -d ' ')"
check_contains "acp transport lost: wake says may still work" "may still be working" \
  "$(jq -r 'select(.event=="settled" and .state=="transport_lost") | .text' "$EV21" | head -n 1)"
check_contains "acp transport lost: wake names the dead reader" "reader: gone" \
  "$(jq -r 'select(.event=="settled" and .state=="transport_lost") | .text' "$EV21" | head -n 1)"
check_contains "acp transport lost: wake names retrigger" "boss retrigger acp-transport-lost" \
  "$(jq -r 'select(.event=="settled" and .state=="transport_lost") | .text' "$EV21" | head -n 1)"
check_eq "acp transport lost: one wake event" "1" "$(acp_count "$EV21" wake)"
out="$(acp_boss "$AS21" status acp-transport-lost --project acp-test --json 2>/dev/null)"
check_eq "acp transport lost: status stop" "transport_lost" "$(printf '%s' "$out" | jq -r '.last_stop_reason')"
check_eq "acp transport lost: status child" "true" "$(printf '%s' "$out" | jq -r '.acp_child_alive')"
check_eq "acp transport lost: status reader" "false" "$(printf '%s' "$out" | jq -r '.acp_reader_alive')"
check_contains "acp transport lost: status reason" "output stream closed" \
  "$(printf '%s' "$out" | jq -r '.acp_transport_lost_reason')"
transport_text="$(acp_boss "$AS21" status acp-transport-lost --project acp-test 2>/dev/null)"
check_contains "acp transport lost: status names last stop" "last stop: transport_lost" "$transport_text"
check_contains "acp transport lost: status shows child and reader" "acp child: true, reader: false" "$transport_text"
OLDPID21="$(jq -r '.acp.child_pid // empty' "$S21")"
printf 'uncommitted work\n' >"$AP/keep-me.txt"
printf 'allow\n' >"$MODE21"
out="$(acp_boss "$AS21" retrigger acp-transport-lost --project acp-test --note "Continue.")"
check_eq "acp transport lost: retrigger accepted" "retriggered" "$(printf '%s' "$out" | jq -r '.status')"
i=0
while [ "$i" -lt 200 ]; do
  [ "$(jq -r '.acp.last_stop_reason // empty' "$S21" 2>/dev/null || true)" = "end_turn" ] && break
  sleep 0.1
  i=$((i + 1))
done
check_eq "acp transport lost: resumed turn ends" "end_turn" "$(jq -r '.acp.last_stop_reason' "$S21")"
check_eq "acp transport lost: session resumed" "1" "$(acp_count "$EV21" acp_load)"
check_contains "acp transport lost: replay marker" "after reload" \
  "$(cat "$(jq -r '.acp.transcript' "$S21")")"
check_eq "acp transport lost: uncommitted file kept" "uncommitted work" "$(cat "$AP/keep-me.txt")"
if [ -n "$OLDPID21" ] && kill -0 "$OLDPID21" 2>/dev/null; then
  bad "acp transport lost: the old child still runs after the retrigger"
else
  ok
fi
rm -f "$AP/keep-me.txt"
acp_boss "$AS21" finish acp-transport-lost --project acp-test >/dev/null 2>&1

# 76e. An agent that cannot resume gets a new session in the same worktree.
make_change "$AP" acp-transport-new '- [ ] 1.1 Do the work.'
AS22="$TMP/acp-state-22"; mkdir -p "$AS22"
S22="$(acp_state "$AS22" "$AP" acp-transport-new)"
EV22="$(acp_events_file "$AS22" "$AP" acp-transport-new)"
MODE22="$TMP/acp-mode-22"; printf 'no_load_close_stdout\n' >"$MODE22"
FAKE_ACP_MODE_FILE="$MODE22" BOSS_ACP_STALL_S=0 BOSS_ACP_TURN_TIMEOUT_S=0 \
  acp_boss "$AS22" dispatch acp-transport-new --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$S22" 200 || bad "acp transport new: no stop reason"
check_eq "acp transport new: stop reason" "transport_lost" "$(jq -r '.acp.last_stop_reason' "$S22")"
printf 'no_load\n' >"$MODE22"
out="$(acp_boss "$AS22" retrigger acp-transport-new --project acp-test --note "Start over.")"
check_eq "acp transport new: retrigger accepted" "retriggered" "$(printf '%s' "$out" | jq -r '.status')"
i=0
while [ "$i" -lt 200 ]; do
  [ "$(jq -r '.acp.last_stop_reason // empty' "$S22" 2>/dev/null || true)" = "end_turn" ] && break
  sleep 0.1
  i=$((i + 1))
done
check_eq "acp transport new: new turn ends" "end_turn" "$(jq -r '.acp.last_stop_reason' "$S22")"
check_eq "acp transport new: no session/load" "0" "$(acp_count "$EV22" acp_load)"
i=0
while [ "$i" -lt 100 ]; do
  [ "$(acp_count "$EV22" acp_session)" -ge 2 ] && break
  sleep 0.1
  i=$((i + 1))
done
check_eq "acp transport new: new session opened" "2" "$(acp_count "$EV22" acp_session)"
check_not_contains "acp transport new: no replay marker" "after reload" \
  "$(cat "$(jq -r '.acp.transcript' "$S22")")"
acp_boss "$AS22" finish acp-transport-new --project acp-test >/dev/null 2>&1

# 76f. Finishing an apply whose prompt is unanswered cancels the turn and ends
# the supervisor within the shared shutdown budget, leaving no socket or
# heartbeat file and no traceback in the log.
make_change "$AP" acp-shutdown-live '- [ ] 1.1 Do the work.'
AS23="$TMP/acp-state-23"; mkdir -p "$AS23"
S23="$(acp_state "$AS23" "$AP" acp-shutdown-live)"
FAKE_ACP_MODE=slow BOSS_ACP_STALL_S=0 BOSS_ACP_TURN_TIMEOUT_S=0 \
  acp_boss "$AS23" dispatch acp-shutdown-live --project acp-test --runner opencode-acp >/dev/null
i=0
while [ "$i" -lt 100 ]; do
  [ "$(jq -r '.acp.phase // empty' "$S23" 2>/dev/null || true)" = "working" ] && \
    [ -n "$(jq -r '.acp.supervisor_pid // empty' "$S23" 2>/dev/null || true)" ] && break
  sleep 0.1
  i=$((i + 1))
done
check_eq "acp shutdown live: working" "working" "$(jq -r '.acp.phase' "$S23")"
LIVEPID="$(jq -r '.acp.supervisor_pid // empty' "$S23")"
LIVESOCK="$(jq -r '.acp.control_socket // empty' "$S23")"
LIVEHB="$(jq -r '.acp.heartbeat_file // empty' "$S23")"
LIVELOG="$AS23/logs/acp-shutdown-live-acp.log"
out="$(BOSS_ACP_SHUTDOWN_BUDGET_S=5 acp_boss "$AS23" finish acp-shutdown-live --project acp-test --force)"
check_eq "acp shutdown live: finished" "finished" "$(printf '%s' "$out" | jq -r '.status')"
if [ -f "$S23" ]; then bad "acp shutdown live: state left behind"; else ok; fi
if [ -n "$LIVEPID" ] && kill -0 "$LIVEPID" 2>/dev/null; then
  bad "acp shutdown live: supervisor still alive"
else
  ok
fi
if [ -n "$LIVESOCK" ] && [ -S "$LIVESOCK" ]; then bad "acp shutdown live: socket left behind"; else ok; fi
if [ -n "$LIVEHB" ] && [ -f "$LIVEHB" ]; then bad "acp shutdown live: heartbeat left behind"; else ok; fi
check_not_contains "acp shutdown live: no traceback" "Traceback" "$(cat "$LIVELOG" 2>/dev/null)"
check_not_contains "acp shutdown live: no missing state crash" "FileNotFoundError" "$(cat "$LIVELOG" 2>/dev/null)"

# 76g. A child that exits before the turn timeout ends the supervisor without a
# crash and without waiting for the timeout.
make_change "$AP" acp-child-exit '- [ ] 1.1 Do the work.'
AS24="$TMP/acp-state-24"; mkdir -p "$AS24"
S24="$(acp_state "$AS24" "$AP" acp-child-exit)"
FAKE_ACP_MODE=exit_on_prompt BOSS_ACP_STALL_S=0 BOSS_ACP_TURN_TIMEOUT_S=3 \
  acp_boss "$AS24" dispatch acp-child-exit --project acp-test --runner opencode-acp >/dev/null
i=0
while [ "$i" -lt 100 ]; do
  pid="$(jq -r '.acp.supervisor_pid // empty' "$S24" 2>/dev/null || true)"
  [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null && break
  sleep 0.1
  i=$((i + 1))
done
EXITPID="$(jq -r '.acp.supervisor_pid // empty' "$S24" 2>/dev/null || true)"
if [ -n "$EXITPID" ] && kill -0 "$EXITPID" 2>/dev/null; then
  bad "acp child exit: supervisor still alive"
else
  ok
fi
check_not_contains "acp child exit: no timeout" "turn_timeout" "$(jq -r '.acp.last_stop_reason // ""' "$S24")"
check_not_contains "acp child exit: no traceback" "Traceback" "$(cat "$AS24/logs/acp-child-exit-acp.log" 2>/dev/null)"
rm -f "$S24"

# 77. Two concurrent permission requests produce one blocked wake that names
# the count; status lists both and the aggregate shows the count and the ids.
make_change "$AP" acp-wake-dedupe '- [ ] 1.1 Do the work.'
AS20="$TMP/acp-state-20"; mkdir -p "$AS20"
S20="$(acp_state "$AS20" "$AP" acp-wake-dedupe)"
EV20="$(acp_events_file "$AS20" "$AP" acp-wake-dedupe)"
FAKE_ACP_MODE=ask_two acp_boss "$AS20" dispatch acp-wake-dedupe --project acp-test --runner opencode-ask >/dev/null
i=0
while [ "$i" -lt 100 ]; do
  [ "$(jq -r '.acp.pending_permissions | length' "$S20" 2>/dev/null || printf 0)" = "2" ] && break
  sleep 0.1
  i=$((i + 1))
done
acp_wait_event "$EV20" wake || bad "acp wake dedupe: no wake"
sleep 0.3
check_eq "acp wake dedupe: two pending" "2" "$(jq -r '.acp.pending_permissions | length' "$S20")"
check_eq "acp wake dedupe: one blocked event" "1" "$(acp_count "$EV20" blocked)"
check_eq "acp wake dedupe: one wake" "1" "$(acp_count "$EV20" wake)"
check_contains "acp wake dedupe: names the count" "2 ACP permission requests" \
  "$(jq -r 'select(.event=="blocked") | .text' "$EV20" | head -n 1)"
out="$(acp_boss "$AS20" status acp-wake-dedupe --project acp-test --json 2>/dev/null)"
check_eq "acp wake dedupe: pending list" "2" "$(printf '%s' "$out" | jq -r '.pending_permissions | length')"
check_eq "acp wake dedupe: alias is the first" "tc-a" "$(printf '%s' "$out" | jq -r '.pending_permission.tool_call_id')"
dedupe_text="$(acp_boss "$AS20" status acp-wake-dedupe --project acp-test 2>/dev/null)"
check_contains "acp wake dedupe: blocked view names the count" "pending permissions (2):" "$dedupe_text"
check_contains "acp wake dedupe: blocked view lists the ids" "tc-b" "$dedupe_text"
agg="$(acp_boss "$AS20" status --json 2>/dev/null)"
check_eq "acp wake dedupe: aggregate count" "2" \
  "$(printf '%s' "$agg" | jq -r '.applies[] | select(.change=="acp-wake-dedupe") | .pending_count')"
check_eq "acp wake dedupe: aggregate ids" "tc-a,tc-b" \
  "$(printf '%s' "$agg" | jq -r '.applies[] | select(.change=="acp-wake-dedupe") | .pending_ids | join(",")')"
check_contains "acp wake dedupe: aggregate row" "pending: 2 permission requests (tc-a, tc-b)" \
  "$(acp_boss "$AS20" status 2>/dev/null)"
acp_boss "$AS20" answer acp-wake-dedupe allow_once --tool-call tc-a --project acp-test >/dev/null
acp_boss "$AS20" answer acp-wake-dedupe allow_once tc-b --project acp-test >/dev/null
acp_wait_phase "$S20" idle || bad "acp wake dedupe: did not finish the turn"
acp_wait_event "$EV20" settled || bad "acp wake dedupe: no settled wake"
check_eq "acp wake dedupe: settled wake after the answers" "1" \
  "$(jq -Rrc 'select(length > 0) | (fromjson? | select(type=="object")) | select(.event=="settled")' "$EV20" | wc -l | tr -d ' ')"
acp_boss "$AS20" finish acp-wake-dedupe --project acp-test >/dev/null 2>&1

# ------------------------------------------------------- runtime hygiene ---
# The version is part of the contract: an installed copy must name its source.
out="$(run_boss --version 2>/dev/null)"
check_contains "runtime: --version names the version" "boss " "$out"
check_contains "runtime: --version names 1.13.0" "1.13.0" "$out"

# A usage error must stay valid JSON even when the argument carries a quote.
out="$(run_boss status '--x"oops' 2>&1 >/dev/null)"
if printf '%s' "$out" | jq -e . >/dev/null 2>&1; then ok; else bad "usage error is not valid JSON: $out"; fi
check_eq "usage error: code survives quoting" "usage" "$(printf '%s' "$out" | jq -r '.error')"

# The vendored runtime still matches its recorded hashes.
if "$ROOT/scripts/runtime-manifest.sh" >/dev/null 2>&1; then ok; else bad "runtime differs from runtime/MANIFEST.sha256"; fi

# The 34 command wrappers are generated from commands/commands.tsv.
if "$ROOT/scripts/gen-commands.sh" --check >/dev/null 2>&1; then ok; else bad "command wrappers are stale"; fi

# Locking: a lock held by a living process is not taken, and a released lock is.
LD="$TMP/locktest"; mkdir -p "$LD"
bash -c '. "$1"; lock_acquire "$2" 1000; sleep 3' _ "$ROOT/runtime/bin/boss-lib.sh" "$LD/x" &
locker=$!
sleep 0.5
if bash -c '. "$1"; lock_acquire "$2" 200' _ "$ROOT/runtime/bin/boss-lib.sh" "$LD/x" 2>/dev/null; then
  bad "lock: a held lock was taken"
else
  ok
fi
kill "$locker" 2>/dev/null; wait "$locker" 2>/dev/null
if bash -c '. "$1"; lock_acquire "$2" 1000 && lock_release "$2"' _ "$ROOT/runtime/bin/boss-lib.sh" "$LD/x" 2>/dev/null; then
  ok
else
  bad "lock: a released lock could not be taken"
fi

# A config that cannot be written must fail loudly instead of reporting success.
if [ "$(id -u)" -ne 0 ]; then
  RO="$TMP/readonly"; mkdir -p "$RO"; chmod 500 "$RO"
  out="$(BOSS_CONFIG="$RO/sub/boss.toml" run_boss review demo 2>&1)"
  check_contains "config: unwritable path is reported" "config_write" "$out"
  chmod 700 "$RO"
fi

# The deny policy: a claude runner carries --disallowedTools, and the check
# reports it as enforced.
args_out="$(. "$ROOT/runtime/bin/boss-lib.sh"; runner_args_of '{"name":"c","kind":"claude","args":["--permission-mode","bypassPermissions"],"apply":"x"}')"
check_contains "policy: --disallowedTools is passed" "--disallowedTools" "$args_out"
check_contains "policy: force push is denied" "Bash(git push --force:*)" "$args_out"
policy_out="$(. "$ROOT/runtime/bin/boss-lib.sh"; policy_check '{"name":"c","kind":"claude","args":[],"apply":"x"}' "$TMP")"
check_eq "policy: claude runner is enforced" "enforced" "$(printf '%s' "$policy_out" | jq -r .status)"
policy_out="$(. "$ROOT/runtime/bin/boss-lib.sh"; policy_check '{"name":"c","kind":"claude","args":[],"apply":"x","deny":[]}' "$TMP")"
check_eq "policy: empty deny list is off" "off" "$(printf '%s' "$policy_out" | jq -r .status)"

# The doctor reports the policy of the default runner.
PH="$TMP/hygiene"; mkdir -p "$PH/project/openspec/changes" "$PH/state"
printf 'default = "c"\n\n[runners.c]\nkind = "claude"\nargs = []\napply = "/opsx:apply {change}"\n' >"$PH/boss.toml"
out="$(BOSS_CONFIG="$PH/boss.toml" run_boss_state "$PH/state" doctor --project "$PH/project" --json 2>/dev/null)"
check_eq "doctor: policy check runs" "ok" "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="policy") | .status')"

# ------------------------------------------------- model selection -------

# 70. Configuration validation and the dispatch gate.
MP="$TMP/model-project"
make_project "$MP"
make_change "$MP" model-ok '- [ ] 1.1 Do the work.'
MSTATE="$TMP/model-state"; mkdir -p "$MSTATE"
MCONF="$TMP/model-boss.toml"
cat >"$MCONF" <<EOF
default = "opencode-acp"

[projects]
model-test = "$MP"

[runners.opencode-acp]
start = "acp"
command = "fake-opencode"
model = "model-a"
effort = "high"
mode = ""
policy = "allow"
apply = "Follow the tasks."

[runners.native]
kind = "opencode"
args = []

[models."model-a"]
provider = "fake"
billing = "quota"

[model_policy]
unpinned = "warn"

[model_providers]
model-test = ["fake"]
EOF
model_boss() { BOSS_CONFIG="$MCONF" HERDR_AGENTS_JSON="$ACP_AGENTS" run_boss_state "$1" "${@:2}"; }
model_fail() { BOSS_CONFIG="$MCONF" HERDR_AGENTS_JSON="$ACP_AGENTS" run_boss_fail_state "$1" "${@:2}"; }

out="$(model_boss "$MSTATE" dispatch model-ok --project model-test --runner opencode-acp)"
check_eq "model dispatch: started" "started" "$(printf '%s' "$out" | jq -r '.status')"
MSF="$(acp_state "$MSTATE" "$MP" model-ok)"
acp_wait_stop "$MSF" || bad "model dispatch: no stop recorded"
check_eq "model dispatch: declared" "model-a" "$(jq -r '.model.declared' "$MSF")"
check_eq "model dispatch: confirmed" "model-a" "$(jq -r '.model.confirmed' "$MSF")"
check_eq "model dispatch: effort confirmed" "high" "$(jq -r '.model.effort_confirmed' "$MSF")"
check_eq "model dispatch: source" "acp_config" "$(jq -r '.model.source' "$MSF")"
check_eq "model dispatch: billing" "quota" "$(jq -r '.model.billing' "$MSF")"
check_eq "acp effort declared" "high" "$(jq -r '.acp.effort' "$MSF")"
out="$(model_boss "$MSTATE" status model-ok --project model-test --json)"
check_eq "model status json: confirmed" "confirmed" "$(printf '%s' "$out" | jq -r '.model.status')"
check_contains "model status text: confirmed line" "confirmed: model-a" \
  "$(model_boss "$MSTATE" status model-ok --project model-test | grep -A2 '^model:')"

# 71. Strict gates refuse and leave nothing behind.
STRICT="$TMP/model-strict.toml"
sed 's/unpinned = "warn"/unpinned = "strict"/' "$MCONF" >"$STRICT"
strict_fail() { BOSS_CONFIG="$STRICT" HERDR_AGENTS_JSON="$ACP_AGENTS" run_boss_fail_state "$1" "${@:2}"; }
GSTATE="$TMP/model-gate-state"; mkdir -p "$GSTATE"
make_change "$MP" gate-unpinned '- [ ] 1.1 Do.'
err="$(strict_fail "$GSTATE" dispatch gate-unpinned --project model-test --runner native)"
check_contains "gate: unpinned refused" "model_unpinned" "$err"
if [ -f "$(acp_state "$GSTATE" "$MP" gate-unpinned)" ]; then bad "gate: unpinned left state"; else ok; fi
# unpinned under warn starts and is marked unpinned
NSTATE="$TMP/model-native-state"; mkdir -p "$NSTATE"
out="$(model_boss "$NSTATE" dispatch gate-unpinned --project model-test --runner native)"
check_eq "gate: unpinned warn starts" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "gate: unpinned status" "unpinned" "$(printf '%s' "$out" | jq -r '.model.status')"
NSF="$(acp_state "$NSTATE" "$MP" gate-unpinned)"
check_eq "gate: unpinned state" "unpinned" "$(jq -r '.model.status' "$NSF")"

UNCAT="$TMP/model-uncat.toml"
sed 's/model = "model-a"/model = "model-z"/' "$STRICT" >"$UNCAT"
make_change "$MP" gate-uncat '- [ ] 1.1 Do.'
USTATE="$TMP/model-uncat-state"; mkdir -p "$USTATE"
err="$(BOSS_CONFIG="$UNCAT" HERDR_AGENTS_JSON="$ACP_AGENTS" run_boss_fail_state "$USTATE" dispatch gate-uncat --project model-test --runner opencode-acp)"
check_contains "gate: uncataloged refused" "model_uncataloged" "$err"

LIMIT="$TMP/model-limit.toml"
sed -e 's/billing = "quota"/billing = "metered"/' "$MCONF" >"$LIMIT"
make_change "$MP" gate-limit '- [ ] 1.1 Do.'
LIMSTATE="$TMP/model-limit-state"; mkdir -p "$LIMSTATE"
err="$(BOSS_CONFIG="$LIMIT" HERDR_AGENTS_JSON="$ACP_AGENTS" run_boss_fail_state "$LIMSTATE" dispatch gate-limit --project model-test --runner opencode-acp)"
check_contains "gate: limit missing refused" "model_limit_missing" "$err"

NOPROV="$TMP/model-noprov.toml"
awk 'BEGIN{mp=0} /^\[model_providers\]/{mp=1; print; next} /^\[/ {mp=0} !(mp && $0 ~ /^model-test = /){print}' "$STRICT" >"$NOPROV"
make_change "$MP" gate-provider '- [ ] 1.1 Do.'
PSTATE="$TMP/model-provider-state"; mkdir -p "$PSTATE"
err="$(BOSS_CONFIG="$NOPROV" HERDR_AGENTS_JSON="$ACP_AGENTS" run_boss_fail_state "$PSTATE" dispatch gate-provider --project model-test --runner opencode-acp)"
check_contains "gate: provider refused" "provider_not_allowed" "$err"

BADBILL="$TMP/model-badbill.toml"
sed 's/billing = "quota"/billing = "paid"/' "$MCONF" >"$BADBILL"
err="$(BOSS_CONFIG="$BADBILL" run_boss_fail_state "$LIMSTATE" dispatch gate-limit --project model-test --runner opencode-acp)"
check_contains "config: invalid billing" "invalid_model_billing" "$err"
BADROLE="$TMP/model-badrole.toml"
{ cat "$MCONF"; printf '\n[model_roles]\ncode = "nope"\n'; } >"$BADROLE"
err="$(BOSS_CONFIG="$BADROLE" run_boss_fail_state "$LIMSTATE" dispatch gate-limit --project model-test --runner opencode-acp)"
check_contains "config: invalid role" "invalid_model_role" "$err"

# 72. ACP accepts and reports another value, and an effort that resets.
MSTATE2="$TMP/model-state-2"; mkdir -p "$MSTATE2"
make_change "$MP" model-mismatch '- [ ] 1.1 Do.'
err="$(FAKE_ACP_MODE=reports_other model_fail "$MSTATE2" dispatch model-mismatch --project model-test --runner opencode-acp)"
check_contains "acp mismatch: refused" "model_mismatch" "$err"
check_contains "acp mismatch: names both" "model-b" "$err"
if [ -f "$(acp_state "$MSTATE2" "$MP" model-mismatch)" ]; then bad "acp mismatch: state left"; else ok; fi
err="$(FAKE_ACP_MODE=effort_default model_fail "$MSTATE2" dispatch model-mismatch --project model-test --runner opencode-acp)"
check_contains "acp effort mismatch: refused" "model_mismatch" "$err"

# 73. A loaded session with no config options is a mismatch and sends no prompt.
make_change "$MP" model-load '- [ ] 1.1 Do.'
LSTATE="$TMP/model-load-state"; mkdir -p "$LSTATE"
model_boss "$LSTATE" dispatch model-load --project model-test --runner opencode-acp >/dev/null
LSF="$(acp_state "$LSTATE" "$MP" model-load)"
acp_wait_stop "$LSF" || true
LPID="$(jq -r '.acp.supervisor_pid // empty' "$LSF" 2>/dev/null || true)"
[ -n "$LPID" ] && kill "$LPID" 2>/dev/null || true
sleep 0.5
PROMPTS_BEFORE="$(grep -c '"type":"prompt"' "$(jq -r '.acp.transcript' "$LSF")" 2>/dev/null || printf 0)"
err="$(FAKE_ACP_MODE=load_no_config model_fail "$LSTATE" resume model-load --project model-test)"
check_contains "acp load: mismatch" "model_mismatch" "$err"
check_eq "acp load: status mismatch" "mismatch" "$(jq -r '.model.status' "$LSF")"
check_eq "acp load: no extra prompt" "$PROMPTS_BEFORE" \
  "$(grep -c '"type":"prompt"' "$(jq -r '.acp.transcript' "$LSF")" 2>/dev/null || printf 0)"

# 74. A later config_option_update that deviates is a mismatch, declared kept.
make_change "$MP" model-deviation '- [ ] 1.1 Do.'
DSTATE="$TMP/model-dev-state"; mkdir -p "$DSTATE"
DEVP="$(HERDR_PROMPT_LOG="$TMP/model-dev-prompts.log" FAKE_ACP_MODE=deviation model_boss "$DSTATE" dispatch model-deviation --project model-test --runner opencode-acp)"
check_eq "acp deviation: dispatch starts" "started" "$(printf '%s' "$DEVP" | jq -r '.status')"
DSF="$(acp_state "$DSTATE" "$MP" model-deviation)"
acp_wait_stop "$DSF" || true
sleep 0.8
check_eq "acp deviation: mismatch" "mismatch" "$(jq -r '.model.status' "$DSF")"
check_eq "acp deviation: actual" "model-b" "$(jq -r '.model.actual' "$DSF")"
check_eq "acp deviation: declared kept" "model-a" "$(jq -r '.acp.model' "$DSF")"
check_eq "acp deviation: one wake" "1" "$(acp_count "$(acp_events_file "$DSTATE" "$MP" model-deviation)" wake)"

# 75. Cost limit: 80 percent warning, then cost_limit with one wake.
COSTCONF="$TMP/model-cost.toml"
awk '/^\[model_policy\]/{print "limit_usd = 0.40"} {print}' "$MCONF" | sed 's/billing = "quota"/billing = "metered"/' >"$COSTCONF"
CSTATE="$TMP/model-cost-state"; mkdir -p "$CSTATE"
CREC="$(run_lib_state "$CSTATE" model_trial_record_for model-a)"; mkdir -p "$(dirname "$CREC")"
jq -n '{model:"model-a",runner:"opencode-acp",command:"fake-opencode",effort:"high",status:"ok",confirmed:"model-a",cost_usd:null,tokens:1,limit_usd:0.4,agent_version:"1",date:"2026-11-24T00:00:00+0100",stop_reason:"end_turn"}' >"$CREC"
make_change "$MP" model-cost '- [ ] 1.1 Do.'
cost_boss() { BOSS_CONFIG="$COSTCONF" HERDR_AGENTS_JSON="$ACP_AGENTS" run_boss_state "$1" "${@:2}"; }
FAKE_ACP_USAGE_COST=0.5 cost_boss "$CSTATE" dispatch model-cost --project model-test --runner opencode-acp >/dev/null
CSF="$(acp_state "$CSTATE" "$MP" model-cost)"
acp_wait_stop "$CSF" || true; sleep 0.8
check_eq "cost: stop reason" "cost_limit" "$(jq -r '.acp.last_stop_reason' "$CSF")"
check_eq "cost: recorded" "0.5" "$(jq -r '.model.cost_usd' "$CSF")"
check_eq "cost: limit" "0.4" "$(jq -r '.model.limit_usd' "$CSF")"
check_eq "cost: warning" "true" "$(jq -r '.model.warning_80' "$CSF")"
check_eq "cost: one wake" "1" "$(acp_count "$(acp_events_file "$CSTATE" "$MP" model-cost)" wake)"
# A second turn in the same apply counts against the same limit: retrigger is
# refused before a new prompt once the limit is reached (no extra wake).
cost_boss "$CSTATE" retrigger model-cost --project model-test >/dev/null 2>&1 || true
sleep 0.5
check_eq "cost: still one live wake" "1" "$(acp_count "$(acp_events_file "$CSTATE" "$MP" model-cost)" wake)"

# 76. Trial: refusal, success, record and staleness.
TSTATE="$TMP/model-trial-state"; mkdir -p "$TSTATE"
trial_boss() { BOSS_CONFIG="$COSTCONF" HERDR_AGENTS_JSON="$ACP_AGENTS" run_boss_state "$1" "${@:2}"; }
err="$(trial_boss "$TSTATE" model trial opencode-acp --project model-test 2>&1)"
check_contains "trial: authorization refused" "trial_not_authorized" "$err"
out="$(trial_boss "$TSTATE" model trial opencode-acp --project model-test --confirm-spend 0.4 --json 2>/dev/null)"
check_eq "trial: ok" "ok" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "trial: confirmed model" "model-a" "$(printf '%s' "$out" | jq -r '.confirmed')"
TREC="$(run_lib_state "$TSTATE" model_trial_record_for model-a)"
check_eq "trial: record status" "ok" "$(jq -r '.status' "$TREC")"
check_eq "trial: record effort" "high" "$(jq -r '.effort' "$TREC")"
out="$(trial_boss "$TSTATE" model list --project model-test --json)"
check_eq "model list: trial valid" "valid" "$(printf '%s' "$out" | jq -r '.runners[] | select(.runner=="opencode-acp") | .trial.status')"
check_eq "model check: no prompt field" "ok" "$(trial_boss "$TSTATE" model check opencode-acp --project model-test --json | jq -r .status)"
# A changed effort makes the record stale.
STALECONF="$TMP/model-stale.toml"
sed 's/effort = "high"/effort = "xhigh"/' "$COSTCONF" >"$STALECONF"
out="$(BOSS_CONFIG="$STALECONF" HERDR_AGENTS_JSON="$ACP_AGENTS" run_boss_state "$TSTATE" model list --project model-test --json)"
check_eq "trial: changed effort is stale" "stale" "$(printf '%s' "$out" | jq -r '.runners[] | select(.runner=="opencode-acp") | .trial.status')"
err="$(make_change "$MP" model-untried '- [ ] 1.1 Do.'; BOSS_CONFIG="$STALECONF" HERDR_AGENTS_JSON="$ACP_AGENTS" run_boss_fail_state "$TSTATE" dispatch model-untried --project model-test --runner opencode-acp)"
check_contains "gate: untried refused" "model_untried" "$err"

# 76b. The ACP handshake reports a bare version while '<command> --version'
# often prefixes it; the trial record must stay valid.
jq '.agent_version = "2.4.1"' "$TREC" >"$TREC.tmp" && mv "$TREC.tmp" "$TREC"
out="$(BOSS_MODEL_AGENT_VERSION='opencode v2.4.1' trial_boss "$TSTATE" model list --project model-test --json)"
check_eq "trial: prefixed agent version stays valid" "valid" \
  "$(printf '%s' "$out" | jq -r '.runners[] | select(.runner=="opencode-acp") | .trial.status')"

# 77. Native session-record adapter: confirmed, mismatch, helper listing and an
# unknown format.
NPROJ="$TMP/model-claude-projects"; mkdir -p "$NPROJ/-p-demo"
cat >"$NPROJ/-p-demo/s1.jsonl" <<'EOF'
{"type":"assistant","message":{"model":"claude-opus-4-1","content":[{"type":"text","text":"one"}],"usage":{"input_tokens":10,"output_tokens":5}}}
{"type":"assistant","message":{"model":"claude-haiku-4","content":[{"type":"text","text":"helper"}],"usage":{"input_tokens":2,"output_tokens":1}}}
{"type":"assistant","message":{"model":"<synthetic>"}}
{"type":"assistant","message":{"model":"claude-opus-4-1","usage":{"input_tokens":3,"output_tokens":2}}}
EOF
NSTATE_FILE="$TMP/model-native-state.json"
jq -n '{model:{declared:"claude-opus-4-1",status:"pending"}}' >"$NSTATE_FILE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm --runner-json '{"kind":"claude","model":"claude-opus-4-1"}' --state "$NSTATE_FILE" --claude-dir "$NPROJ")"
check_eq "native adapter: confirmed" "confirmed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "native adapter: tokens" "23" "$(printf '%s' "$out" | jq -r '.tokens')"
check_eq "native adapter: helper seen" "claude-haiku-4" "$(printf '%s' "$out" | jq -r '.seen[1]')"
jq -n '{model:{declared:"claude-sonnet-4",status:"pending"}}' >"$NSTATE_FILE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm --runner-json '{"kind":"claude","model":"claude-sonnet-4"}' --state "$NSTATE_FILE" --claude-dir "$NPROJ")"
check_eq "native adapter: mismatch" "mismatch" "$(printf '%s' "$out" | jq -r '.status')"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm --runner-json '{"kind":"gemini"}' --state "$NSTATE_FILE" --claude-dir "$NPROJ")"
check_eq "native adapter: unknown kind" "unverifiable" "$(printf '%s' "$out" | jq -r '.status')"

# 78. The native waiter confirms after the first answer and wakes once on a
# mismatch (the apply is interrupted, work kept).
WSTATE="$TMP/model-waiter-state"; mkdir -p "$WSTATE/applies" "$WSTATE/cycles"
WP="$TMP/model-waiter-project"; make_project "$WP"
WSF="$WSTATE/applies/$(run_lib sha1_hex "$WP")-native-confirm.json"
jq -n --arg p "$WP" '{change:"native-confirm",project:$p,agent:"apply-native-confirm",
  pane_id:"p-apply",tab_id:"tab-apply",workspace_id:"ws-1",transport:"herdr",kind:"claude",
  runner:"native",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",parked:false,
  started_at:(now|strftime("%Y-%m-%dT%H:%M:%S%z")),
  model:{declared:"claude-opus-4-1",effort_declared:null,status:"pending",source:null,
    confirmed:null,seen:[],cost_usd:null,tokens:null,billing:"quota",provider:"anthropic"}}' >"$WSF"
mkdir -p "$TMP/.claude/projects/x"
cat >"$TMP/.claude/projects/x/s1.jsonl" <<'EOF'
{"type":"assistant","message":{"model":"claude-opus-4-1","usage":{"input_tokens":4,"output_tokens":2}}}
EOF
env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$WSTATE" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
  HERDR_ENV=1 HERDR_PANE_ID=p-apply HERDR_WORKSPACE_ID=ws-1 HERDR_LIVE_PANES="p-apply p-boss" \
  HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
  BOSS_WAITER_SETTLE_GRACE_MS=0 BOSS_MODEL_CONFIRM_TIMEOUT_S=2 \
  "$BIN/deadline" 3 bash "$ROOT/runtime/bin/boss-waiter" "$WSF" >/dev/null 2>&1 || true
check_eq "native waiter: confirmed" "confirmed" "$(jq -r '.model.status' "$WSF" 2>/dev/null)"
check_eq "native waiter: confirmed value" "claude-opus-4-1" "$(jq -r '.model.confirmed' "$WSF" 2>/dev/null)"
check_eq "native waiter: tokens" "6" "$(jq -r '.model.tokens' "$WSF" 2>/dev/null)"

WSF2="$WSTATE/applies/$(run_lib sha1_hex "$WP")-native-mismatch.json"
WEV2="$WSTATE/cycles/$(run_lib sha1_hex "$WP")-native-mismatch.events.jsonl"
jq -n --arg p "$WP" '{change:"native-mismatch",project:$p,agent:"apply-native-mismatch",
  pane_id:"p-apply",tab_id:"tab-apply",workspace_id:"ws-1",transport:"herdr",kind:"claude",
  runner:"native",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",parked:false,
  started_at:(now|strftime("%Y-%m-%dT%H:%M:%S%z")),
  model:{declared:"claude-sonnet-4",effort_declared:null,status:"pending",source:null,
    confirmed:null,seen:[],cost_usd:null,tokens:null,billing:"quota",provider:"anthropic"}}' >"$WSF2"
SKLOG="$TMP/model-send-keys.log"; : >"$SKLOG"
env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$WSTATE" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
  HERDR_ENV=1 HERDR_PANE_ID=p-apply HERDR_WORKSPACE_ID=ws-1 HERDR_LIVE_PANES="p-apply p-boss" \
  HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
  HERDR_SEND_KEYS_LOG="$SKLOG" \
  BOSS_WAITER_SETTLE_GRACE_MS=0 BOSS_MODEL_CONFIRM_TIMEOUT_S=2 \
  "$BIN/deadline" 3 bash "$ROOT/runtime/bin/boss-waiter" "$WSF2" >/dev/null 2>&1 || true
check_eq "native waiter: mismatch" "mismatch" "$(jq -r '.model.status' "$WSF2" 2>/dev/null)"
check_eq "native waiter: declared kept" "claude-sonnet-4" "$(jq -r '.model.declared' "$WSF2" 2>/dev/null)"
check_eq "native waiter: interrupted" "1" "$(grep -c 'esc' "$SKLOG" 2>/dev/null || printf 0)"
check_eq "native waiter: one wake" "1" "$(acp_count "$WEV2" wake)"

# 79. Status shows all six model statuses; an old state is unknown.
SIX="$TMP/model-six"; mkdir -p "$SIX/applies"
for st in pending confirmed mismatch unpinned unverifiable; do
  jq -n --arg p "$WP" --arg c "six-$st" --arg s "$st" \
    '{change:$c,project:$p,agent:"apply",pane_id:null,tab_id:null,workspace_id:"ws-1",
      transport:"herdr",last_state:"idle",model:{declared:"m",status:$s}}' \
    >"$SIX/applies/$(run_lib sha1_hex "$WP")-six-$st.json"
done
jq -n --arg p "$WP" '{change:"six-unknown",project:$p,agent:"apply",pane_id:null,tab_id:null,
  workspace_id:"ws-1",transport:"herdr",last_state:"idle"}' \
  >"$SIX/applies/$(run_lib sha1_hex "$WP")-six-unknown.json"
for st in pending confirmed mismatch unpinned unverifiable unknown; do
  out="$(BOSS_CONFIG="$MCONF" run_boss_state "$SIX" status "six-$st" --project "$WP" --json 2>/dev/null)"
  case "$st" in
    unknown) check_eq "status six: old is unknown" "unknown" "$(printf '%s' "$out" | jq -r '.model.status')" ;;
    *) check_eq "status six: $st" "$st" "$(printf '%s' "$out" | jq -r '.model.status')" ;;
  esac
done

# 80. The charter gate stays closed for a metered runner without an amount and
# a legacy charter without the table stays open.
CHP="$TMP/model-charter"; make_project "$CHP"; mkdir -p "$CHP/openspec/missions"
run_mission_lib() {
  env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$STATE" \
    BOSS_PROFILE="${BOSS_TEST_PROFILE-}" \
    bash -c '. "$1/runtime/bin/boss-lib.sh"; . "$1/runtime/bin/boss-mission.sh"; shift; "$@"' \
    _ "$ROOT" "$@"
}
cat >"$CHP/openspec/missions/v1.md" <<'EOF'
# Mission: v1

## Runner Policy

| Runner | Model | Effort | Provider | Billing | Per-apply limit | Data classes |
| --- | --- | --- | --- | --- | --- | --- |
| opencode-acp | model-a | high | fake | metered | 0.40 USD | code |

## Authorization

| Category | Decision | Bound |
| --- | --- | --- |
| Remote push | denied | - |
| Spending / API cost |  |  |

## Open Questions
EOF
out="$(run_mission_lib mission_charter_state "$CHP/openspec/missions/v1.md")"
check_eq "charter: metered without amount closed" "charter_open" "$(printf '%s' "$out" | jq -r '.gate')"
check_eq "charter: metered counted" "1" "$(printf '%s' "$out" | jq -r '.runner_policy_metered')"
sed -i.bak 's/| Spending \/ API cost |  |  |/| Spending \/ API cost | bounded 0.40 USD | per apply |/' "$CHP/openspec/missions/v1.md"
out="$(run_mission_lib mission_charter_state "$CHP/openspec/missions/v1.md")"
check_eq "charter: metered with amount opens" "open" "$(printf '%s' "$out" | jq -r '.gate')"
cat >"$CHP/openspec/missions/v2.md" <<'EOF'
# Mission: v2

## Authorization

| Category | Decision | Bound |
| --- | --- | --- |
| Remote push | denied | - |

## Open Questions
EOF
out="$(run_mission_lib mission_charter_state "$CHP/openspec/missions/v2.md")"
check_eq "charter: legacy charter opens" "open" "$(printf '%s' "$out" | jq -r '.gate')"

# 81. A mission does not swap the runner when the model is not offered.
MISCONF="$TMP/model-mission.toml"
cp "$COSTCONF" "$MISCONF"
cat >>"$MISCONF" <<EOF

[runners.opencode-bad]
start = "acp"
command = "fake-opencode"
model = "model-z"

[models."model-z"]
provider = "fake"
billing = "quota"
EOF
MIP="$TMP/model-mission-project"; make_project "$MIP"; mkdir -p "$MIP/openspec/missions"
make_change "$MIP" mission-model '- [ ] 1.1 Do.'
cat >"$MIP/openspec/missions/v1.md" <<'EOF'
# Mission: v1

## Goal

Test.

## Authorization

| Category | Decision | Bound |
| --- | --- | --- |
| Remote push | denied | - |

## Open Questions

## Plan

planning: planned
reconcile: explore

## Changes

- mission-model (runner: opencode-bad)
EOF
MSTATE2="$TMP/model-mission-state"; mkdir -p "$MSTATE2"
out="$(BOSS_CONFIG="$MISCONF" HERDR_AGENTS_JSON="$ACP_AGENTS" run_boss_state "$MSTATE2" mission next v1 --project "$MIP" --skip-reconcile 2>&1)"
check_contains "mission: model error reported" "model_not_offered" "$out"
check_eq "mission: no fallback state" "no" "$([ -f "$(acp_state "$MSTATE2" "$MIP" mission-model)" ] && echo yes || echo no)"

# 79. OpenCode jobs: state, start, waiter/wake, result, review, cancel,
# plan start, fail-closed start and concurrent state writes.
P_JOB="$TMP/project-job"
make_git_project "$P_JOB"
make_change "$P_JOB" job-apply '- [ ] 1.1 Code.'
plan_commit "$P_JOB" job-apply >/dev/null
JCONF="$TMP/jobs.toml"
cat >"$JCONF" <<'EOF'
[jobs]
apply = "deepseek/deepseek-flash"
review = { selector = "openai/gpt-6.2-sol#max", agent = "boss-review" }
review-gpt = { selector = "openai/gpt-6.2-sol#xhigh", agent = "boss-review" }
plan = { selector = "openai/gpt-6.2-sol#max", agent = "boss-plan" }
EOF
JSTATE="$TMP/job-state"; mkdir -p "$JSTATE"
JLOG="$TMP/job-run.log"; : >"$JLOG"
job_boss() {
  BOSS_CONFIG="$JCONF" OPENCODE_RUN_LOG="$JLOG" \
  OPENCODE_STUB_SESSION_ID="ses_job_1" OPENCODE_SESSION_ID="ses_boss_1" \
    run_boss_state "$@"
}
job_fail() {
  BOSS_CONFIG="$JCONF" OPENCODE_RUN_LOG="$JLOG" \
  OPENCODE_STUB_SESSION_ID="ses_job_1" OPENCODE_SESSION_ID="ses_boss_1" \
    run_boss_fail_state "$@"
}
JHASH="$(run_lib sha1_hex "$P_JOB")"
JSF="$JSTATE/jobs/$JHASH-job-apply-apply.json"
out="$(OPENCODE_STUB_JOB_SLEEP=1 job_boss "$JSTATE" job start job-apply --role apply --project "$P_JOB" --prompt "Apply it.")"
check_eq "job apply: started" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "job apply: selector" "deepseek/deepseek-flash" "$(printf '%s' "$out" | jq -r '.selector')"
check_eq "job apply: session" "ses_job_1" "$(printf '%s' "$out" | jq -r '.session_id')"
JWT="$(printf '%s' "$out" | jq -r '.worktree')"
check_eq "job apply: worktree exists" "1" "$([ -d "$JWT" ] && printf 1 || printf 0)"
check_eq "job apply: branch exists" "1" \
  "$(git -C "$P_JOB" branch --list 'boss/job-apply' | wc -l | tr -d ' ')"
check_contains "job apply: argv has model" "--model deepseek/deepseek-flash" "$(cat "$JLOG")"
check_contains "job apply: real apply command" "/opsx-apply" "$(cat "$JLOG")"
sleep 4
out="$(job_boss "$JSTATE" job status job-apply --role apply --project "$P_JOB" --json)"
check_eq "job apply: settled" "settled" "$(printf '%s' "$out" | jq -r '.phase')"
check_eq "job apply: end_turn" "end_turn" "$(printf '%s' "$out" | jq -r '.result.status')"
check_eq "job apply: session kept" "ses_job_1" "$(printf '%s' "$out" | jq -r '.session_id')"
check_eq "job apply: wake attempted" "1" "$(printf '%s' "$out" | jq -r '.wake.attempts')"
check_contains "job apply: wake continues boss" "--session ses_boss_1" "$(cat "$JLOG")"
out="$(job_boss "$JSTATE" job collect job-apply --role apply --project "$P_JOB")"
check_eq "job apply: collect" "end_turn" "$(printf '%s' "$out" | jq -r '.status')"

# Review: another vendor, boss-review agent, structured verdict.
out="$(OPENCODE_STUB_JOB_SLEEP=1 OPENCODE_STUB_VERDICT_REL="reviews/verdict.json" \
  job_boss "$JSTATE" job start job-apply --role review --project "$P_JOB" \
  --prompt "Review it." --review-file reviews/verdict.json)"
check_eq "job review: selector" "openai/gpt-6.2-sol#max" "$(printf '%s' "$out" | jq -r '.selector')"
check_eq "job review: agent" "boss-review" "$(printf '%s' "$out" | jq -r '.agent')"
check_eq "job review: independent" "true" "$(printf '%s' "$out" | jq -r '.independent')"
sleep 4
out="$(job_boss "$JSTATE" job status job-apply --role review --project "$P_JOB" --json)"
check_eq "job review: verdict" "clean" "$(printf '%s' "$out" | jq -r '.result.verdict')"
check_eq "job review: review file" "reviews/verdict.json" "$(printf '%s' "$out" | jq -r '.result.review_file')"
out="$(job_boss "$JSTATE" job collect job-apply --role review --project "$P_JOB")"
check_eq "job review: collect verdict" "clean" "$(printf '%s' "$out" | jq -r '.verdict')"

# A second review role keeps its own state and selector.
out="$(OPENCODE_STUB_JOB_SLEEP=1 OPENCODE_STUB_VERDICT_REL="reviews/verdict-gpt.json" \
  job_boss "$JSTATE" job start job-apply --role review-gpt --project "$P_JOB" \
  --prompt "Review with GPT." --review-file reviews/verdict-gpt.json)"
check_eq "job review-gpt: selector" "openai/gpt-6.2-sol#xhigh" "$(printf '%s' "$out" | jq -r '.selector')"
check_eq "job review-gpt: agent" "boss-review" "$(printf '%s' "$out" | jq -r '.agent')"
check_eq "job review-gpt: independent" "true" "$(printf '%s' "$out" | jq -r '.independent')"
sleep 4
out="$(job_boss "$JSTATE" job collect job-apply --role review-gpt --project "$P_JOB")"
check_eq "job review-gpt: collect verdict" "clean" "$(printf '%s' "$out" | jq -r '.verdict')"
check_eq "job review-gpt: selector kept" "openai/gpt-6.2-sol#xhigh" "$(printf '%s' "$out" | jq -r '.selector')"

# Cancel keeps the session, worktree and state.
out="$(OPENCODE_STUB_JOB_SLEEP=20 job_boss "$JSTATE" job start job-apply --role apply --project "$P_JOB" --prompt "Slow.")"
check_eq "job cancel: started" "started" "$(printf '%s' "$out" | jq -r '.status')"
out="$(job_boss "$JSTATE" job cancel job-apply --role apply --project "$P_JOB")"
check_eq "job cancel: status" "cancelled" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "job cancel: phase" "cancelled" "$(jq -r '.phase' "$JSF")"
check_eq "job cancel: state kept" "1" "$([ -f "$JSF" ] && printf 1 || printf 0)"
check_eq "job cancel: worktree kept" "1" "$([ -d "$JWT" ] && printf 1 || printf 0)"

# Role runners select a plan tab. No headless 'opencode run' and no subagent.
P_ROLE="$TMP/project-role"
make_git_project "$P_ROLE"
for rc in role-a role-b role-c role-d role-e role-f; do
  make_change "$P_ROLE" "$rc" '- [ ] 1.1 Code.'
  plan_commit "$P_ROLE" "$rc" >/dev/null
done
TCONF="$TMP/tab-roles.toml"
cat >"$TCONF" <<EOF
default = "legacy-default"

[projects]
tab-test = "$P_ROLE"

[roles]
plan = "plan-gpt"
apply = "apply-deepseek"
review = "review-gpt"
boss = "native-boss"

[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"

[runners.legacy-default]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"

[runners.plan-codex]
kind = "codex"
model = "gpt-6.3-astra"
effort = "high"
profile = "work"

[runners.plan-gpt]
kind = "opencode"
model = "openai/gpt-6.2-sol"
variant = "xhigh"
agent = "boss-plan"

[runners.plan-dialog]
kind = "opencode"
model = "openai/gpt-6.2-sol"
variant = "xhigh"
agent = "boss-plan"
dialog_match = "Trust this folder?"
dialog_keys = ["enter"]

[runners.plan-acp]
start = "acp"
command = "opencode"
model = "openai/gpt-6.2-sol"
mode = ""

[runners.plan-claude]
kind = "claude"
model = "opus"
effort = "xhigh"
permission_mode = "bypassPermissions"

[runners.apply-deepseek]
kind = "opencode"
model = "deepseek/deepseek-flash"
variant = "max"
agent = "boss-apply"

[runners.review-acp]
start = "acp"
command = "opencode"
model = "openai/gpt-6.2-sol"
mode = ""

[runners.review-gpt]
kind = "opencode"
model = "openai/gpt-6.2-sol"
variant = "xhigh"
agent = "boss-review"

[runners.review-claude]
kind = "claude"
model = "claude-opus-5"
effort = "xhigh"

[runners.review-gpt-alt]
kind = "opencode"
model = "openai/gpt-6.2-sol-alt"
variant = "high"
agent = "boss-review"

[models."deepseek/deepseek-flash"]
provider = "deepseek"
vendor = "deepseek"
billing = "free"

[models."openai/gpt-6.2-sol"]
provider = "azure"
vendor = "openai"
billing = "free"

[models."openai/gpt-6.2-sol-alt"]
provider = "openai"
vendor = "openai"
billing = "free"

[runners.native-boss]
kind = "opencode"
args = []
EOF
TCONF_NOROLE="$TMP/tab-roles-norole.toml"
# A copy without [roles].apply, keeping the other role defaults.
python3 - "$TCONF" "$TCONF_NOROLE" <<'PY'
import sys
src, dest = sys.argv[1:3]
lines = open(src).read().splitlines(True)
out, in_roles = [], False
for line in lines:
    if line.strip() == "[roles]":
        in_roles = True
        out.append(line)
        continue
    if in_roles and line.startswith("[") and line.strip() != "[roles]":
        in_roles = False
    if in_roles and line.startswith("apply = "):
        continue
    out.append(line)
open(dest, "w").writelines(out)
PY
RSTATE_A="$TMP/role-state-a"; mkdir -p "$RSTATE_A"
# Explicit --runner wins over the apply role default.
out="$(BOSS_CONFIG="$TCONF" run_boss_state "$RSTATE_A" dispatch role-a --project "$P_ROLE" --runner opencode --worktree)"
check_eq "roles: explicit --runner wins" "opencode" "$(printf '%s' "$out" | jq -r '.runner')"
# The [roles.apply] default wins over the global default.
RSTATE_B="$TMP/role-state-b"; mkdir -p "$RSTATE_B"
out="$(BOSS_CONFIG="$TCONF" run_boss_state "$RSTATE_B" dispatch role-b --project "$P_ROLE" --worktree)"
check_eq "roles: role default wins" "apply-deepseek" "$(printf '%s' "$out" | jq -r '.runner')"
# Without [roles.apply] the global default is used.
RSTATE_C="$TMP/role-state-c"; mkdir -p "$RSTATE_C"
out="$(BOSS_CONFIG="$TCONF_NOROLE" run_boss_state "$RSTATE_C" dispatch role-c --project "$P_ROLE" --worktree)"
check_eq "roles: global default fallback" "legacy-default" "$(printf '%s' "$out" | jq -r '.runner')"
# A mission bullet wins over the role default.
make_mission "$P_ROLE" role-mission '- role-d (runner: opencode)'
plan_commit "$P_ROLE" role-d >/dev/null
RSTATE_M="$TMP/role-state-m"; mkdir -p "$RSTATE_M"
out="$(BOSS_CONFIG="$TCONF" run_boss_state "$RSTATE_M" mission next role-mission --project "$P_ROLE" --skip-reconcile 2>&1)"
check_contains "roles: mission bullet wins" '"runner": "opencode"' "$out"
# Manual dispatch reads the same mission bullet when no --runner is given.
RSTATE_D="$TMP/role-state-d"; mkdir -p "$RSTATE_D"
out="$(BOSS_CONFIG="$TCONF" run_boss_state "$RSTATE_D" dispatch role-d --project "$P_ROLE" --worktree)"
check_eq "roles: manual dispatch reads bullet" "opencode" "$(printf '%s' "$out" | jq -r '.runner')"
# The configured [missions].dir is used and conflicting bullets fail.
MISSION_CUSTOM="$TMP/missions-custom"; mkdir -p "$MISSION_CUSTOM"
cp "$P_ROLE/openspec/missions/role-mission.md" "$MISSION_CUSTOM/role-custom.md"
sed -i 's/role-d/role-f/' "$MISSION_CUSTOM/role-custom.md"
TCONF_MDIR="$TMP/tab-roles-mdir.toml"
{ cat "$TCONF"; printf '\n[missions]\ndir = "%s"\n' "$MISSION_CUSTOM"; } >"$TCONF_MDIR"
RSTATE_D2="$TMP/role-state-d2"; mkdir -p "$RSTATE_D2"
out="$(BOSS_CONFIG="$TCONF_MDIR" run_boss_state "$RSTATE_D2" dispatch role-f --project "$P_ROLE" --worktree 2>&1)"
check_eq "roles: configured mission dir" "opencode" "$(printf '%s' "$out" | jq -r '.runner')"
printf '# Mission: conflict\n\n## Goal\n\nTest.\n\n## Authorization\n\n| Category | Decision | Bound |\n| --- | --- | --- |\n\n## Open Questions\n\n## Plan\n\nplanning: planned\nreconcile: explore\n\n## Changes\n\n- role-f (runner: apply-deepseek)\n' >"$MISSION_CUSTOM/conflict.md"
RSTATE_D3="$TMP/role-state-d3"; mkdir -p "$RSTATE_D3"
err="$(BOSS_CONFIG="$TCONF_MDIR" run_boss_fail_state "$RSTATE_D3" dispatch role-f --project "$P_ROLE" --worktree 2>&1)"
check_contains "roles: conflicting bullets fail" "runner_conflict" "$err"
# Explicit is distinct from bullet/role/global in the same fixture.
RSTATE_E="$TMP/role-state-e"; mkdir -p "$RSTATE_E"
out="$(BOSS_CONFIG="$TCONF" run_boss_state "$RSTATE_E" dispatch role-e --project "$P_ROLE" --runner native-boss --worktree 2>&1)"
check_eq "roles: explicit native-boss distinct" "native-boss" "$(printf '%s' "$out" | jq -r '.runner')"
# An unknown role runner fails config validation before anything starts.
TCONF_BAD="$TMP/tab-roles-bad.toml"
sed 's/^apply = "apply-deepseek"/apply = "missing-runner"/' "$TCONF" >"$TCONF_BAD"
err="$(BOSS_CONFIG="$TCONF_BAD" run_boss_fail_state "$RSTATE_A" dispatch role-a --project "$P_ROLE" 2>&1)"
check_contains "roles: unknown runner rejected" "invalid_role_runner" "$err"

# Engine adapters: argv shape and the per-engine command spelling.
OPEN_RUNNER='{"name":"plan-gpt","kind":"opencode","model":"openai/gpt-6.2-sol","variant":"xhigh","agent":"boss-plan"}'
CLAUDE_RUNNER='{"name":"plan-claude","kind":"claude","model":"opus","effort":"xhigh","permission_mode":"bypassPermissions","settings":"/tmp/settings.json"}'
argv="$(run_lib engine_start_args plan "$OPEN_RUNNER")"
check_eq "engine: opencode argv" "mini
--model
openai/gpt-6.2-sol#xhigh
--agent
boss-plan" "$argv"
argv="$(run_lib engine_start_args plan "$CLAUDE_RUNNER")"
check_eq "engine: claude argv" "--model
opus
--effort
xhigh
--permission-mode
bypassPermissions
--settings
/tmp/settings.json" "$argv"
check_eq "engine: opencode spelling" "/opsx-explore" "$(run_lib engine_command opencode explore)"
check_eq "engine: claude spelling" "/opsx:explore" "$(run_lib engine_command claude explore)"
check_eq "engine: codex explore spelling" '$openspec-explore' "$(run_lib engine_command codex explore)"
check_eq "engine: codex propose spelling" '$openspec-propose' "$(run_lib engine_command codex propose)"
err="$(run_lib engine_command codex apply 2>&1)"
check_contains "engine: unknown codex command fails" "unknown_engine_command" "$err"
CODEX_RUNNER='{"name":"plan-codex","kind":"codex","model":"gpt-6.3-astra","effort":"high","profile":"work"}'
check_eq "engine: codex argv" "--model
gpt-6.3-astra
--config
model_reasoning_effort=high
--profile
work
--dangerously-bypass-approvals-and-sandbox" "$(run_lib engine_start_args plan "$CODEX_RUNNER")"
err="$(run_lib engine_start_args plan '{"kind":"mystery"}' 2>&1)"
check_contains "engine: unknown adapter fails" "unknown_engine" "$err"
VENDOR_CFG='{"models":{"openai/gpt-6.2-sol":{"provider":"azure","vendor":"openai","billing":"free"}}}'
check_eq "engine: vendor strips variant" "openai" \
  "$(run_lib runner_vendor_of '{"kind":"opencode","model":"openai/gpt-6.2-sol#xhigh"}' "$VENDOR_CFG")"
long_name="$(run_lib review_agent_name "this-is-a-very-long-change-name-that-exceeds-herdr")"
check_eq "roles: long review name fits Herdr" "1" \
  "$([ "${#long_name}" -le 32 ] && printf 1 || printf 0)"
long_name="$(run_lib plan_agent_name "this-is-a-very-long-plan-scope-that-exceeds-herdr")"
check_eq "roles: long plan name fits Herdr" "1" \
  "$([ "${#long_name}" -le 32 ] && printf 1 || printf 0)"

# Plan start: own tab in the Explorer workspace, plan runner, no headless run.
PTAB="$TMP/plan-tab.log"; PSTART="$TMP/plan-start.log"; PRUN="$TMP/plan-run.log"
PPROMPT="$TMP/plan-prompt.log"
: >"$PTAB"; : >"$PSTART"; : >"$PRUN"; : >"$PPROMPT"
out="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$PTAB" \
  HERDR_AGENT_START_LOG="$PSTART" HERDR_PROMPT_LOG="$PPROMPT" OPENCODE_RUN_LOG="$PRUN" \
  run_boss_state "$RSTATE_A" plan start "vision job" --project "$P_ROLE" --json)"
check_eq "plan tab: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "plan tab: runner" "plan-gpt" "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "plan tab: agent" "plan-vision-job" "$(printf '%s' "$out" | jq -r '.agent')"
check_eq "plan tab: workspace" "ws-1" "$(printf '%s' "$out" | jq -r '.workspace_id')"
check_contains "plan tab: cwd is project" "--cwd $P_ROLE" "$(cat "$PTAB")"
check_contains "plan tab: Explorer workspace" "--workspace ws-1" "$(cat "$PTAB")"
check_contains "plan tab: opencode mini" "mini --model openai/gpt-6.2-sol#xhigh --agent boss-plan" "$(cat "$PSTART")"
check_eq "plan tab: no prompt in startup" "0" "$(grep -c 'opsx-explore' "$PSTART" || true)"
check_contains "plan tab: explore first" "/opsx-explore vision job" "$(cat "$PPROMPT")"
check_contains "plan tab: settle instruction" "settle the open questions" "$(cat "$PPROMPT")"
check_contains "plan tab: propose after" "/opsx-propose vision job" "$(cat "$PPROMPT")"
check_order "plan tab: explore before propose" "/opsx-explore" "/opsx-propose" "$(cat "$PPROMPT")"
check_eq "plan tab: no opencode run" "" "$(cat "$PRUN")"
check_not_contains "plan tab: no headless run" "run --format" "$(cat "$PSTART")"

# A Claude planner uses the colon spelling and its adapter argv.
: >"$PTAB"; : >"$PSTART"; : >"$PPROMPT"
out="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$PTAB" HERDR_AGENT_START_LOG="$PSTART" HERDR_PROMPT_LOG="$PPROMPT" \
  run_boss_state "$RSTATE_A" plan start "claude plan" --project "$P_ROLE" --runner plan-claude --json 2>&1)"
check_eq "plan claude: runner" "plan-claude" "$(printf '%s' "$out" | jq -r '.runner')"
check_contains "plan claude: model" "--model opus --effort xhigh --permission-mode bypassPermissions" "$(cat "$PSTART")"
check_contains "plan claude: explore" "/opsx:explore claude plan" "$(cat "$PPROMPT")"
check_contains "plan claude: propose" "/opsx:propose claude plan" "$(cat "$PPROMPT")"
check_order "plan claude: explore before propose" "/opsx:explore" "/opsx:propose" "$(cat "$PPROMPT")"

# Outside Herdr nothing is created.
: >"$PTAB"
err="$(BOSS_CONFIG="$TCONF" HERDR_ENV=0 HERDR_TAB_CREATE_LOG="$PTAB" \
  run_boss_noherdr plan start "no herdr" --project "$P_ROLE" --json 2>&1)"
check_contains "plan tab: outside Herdr fails" "not_in_herdr" "$err"
check_eq "plan tab: outside Herdr creates nothing" "" "$(cat "$PTAB")"
# Readiness comes before the first prompt: a boot dialog is answered first.
: >"$PTAB"; : >"$PSTART"; : >"$PPROMPT"; PEVENT="$TMP/plan-event.log"; : >"$PEVENT"
out="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$PTAB" HERDR_AGENT_START_LOG="$PSTART" \
  HERDR_PROMPT_LOG="$PPROMPT" HERDR_EVENT_LOG="$PEVENT" \
  HERDR_PANE_READ_TEXT="Trust this folder?" \
  run_boss_state "$RSTATE_A" plan start "dialog plan" --project "$P_ROLE" --runner plan-dialog --json)"
check_eq "plan readiness: dialog start" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "plan readiness: dialog answered before prompt" "start" "$(sed -n '1p' "$PEVENT")"
check_eq "plan readiness: prompt is last" "prompt" "$(sed -n '$p' "$PEVENT")"
check_contains "plan readiness: keys sent" "keys" "$(cat "$PEVENT")"
check_contains "plan readiness: command expanded" "/opsx-explore dialog plan" "$(cat "$PPROMPT")"
# A readiness failure sends no prompt.
: >"$PTAB"; : >"$PSTART"; : >"$PPROMPT"; : >"$PEVENT"
err="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$PTAB" HERDR_AGENT_START_LOG="$PSTART" \
  HERDR_PROMPT_LOG="$PPROMPT" HERDR_EVENT_LOG="$PEVENT" HERDR_AGENT_WAIT_FAIL=1 \
  run_boss_fail_state "$RSTATE_A" plan start "not ready" --project "$P_ROLE" --json 2>&1)"
check_contains "plan readiness: failure reported" "agent_not_ready" "$err"
check_eq "plan readiness: no prompt before ready" "" "$(cat "$PPROMPT")"
check_contains "plan readiness: no prompt event" "start" "$(cat "$PEVENT")"
check_eq "plan readiness: no prompt in event" "0" "$(grep -c '^prompt$' "$PEVENT" || true)"
help="$(BOSS_CONFIG="$TCONF" run_boss_fail_state "$RSTATE_A" plan start --help 2>&1)"
check_contains "plan help: --runner" "--runner" "$help"
plan_help_line="$(printf '%s\n' "$help" | grep 'boss plan start')"
check_not_contains "plan help: no --selector" "--selector" "$plan_help_line"
check_not_contains "plan help: no --agent" "--agent" "$plan_help_line"

# A Codex planner uses the shared start builder and skill spellings, and
# creates a native tab with --kind codex.
: >"$PTAB"; : >"$PSTART"; : >"$PPROMPT"
out="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$PTAB" \
  HERDR_AGENT_START_LOG="$PSTART" HERDR_PROMPT_LOG="$PPROMPT" \
  run_boss_state "$RSTATE_A" plan start "codex plan" --project "$P_ROLE" --runner plan-codex --json 2>&1)"
check_eq "plan codex: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "plan codex: runner" "plan-codex" "$(printf '%s' "$out" | jq -r '.runner')"
check_contains "plan codex: kind" "--kind codex" "$(cat "$PSTART")"
check_contains "plan codex: model flag" "--model gpt-6.3-astra" "$(cat "$PSTART")"
check_contains "plan codex: effort flag" "--config model_reasoning_effort=high" "$(cat "$PSTART")"
check_contains "plan codex: profile flag" "--profile work" "$(cat "$PSTART")"
check_contains "plan codex: bypass default" "--dangerously-bypass-approvals-and-sandbox" "$(cat "$PSTART")"
check_eq "plan codex: no prompt in startup" "0" "$(grep -c 'openspec-explore' "$PSTART" || true)"
check_contains "plan codex: explore first" '$openspec-explore codex plan' "$(cat "$PPROMPT")"
check_contains "plan codex: propose after" '$openspec-propose codex plan' "$(cat "$PPROMPT")"
check_order "plan codex: explore before propose" '$openspec-explore' '$openspec-propose' "$(cat "$PPROMPT")"

# 8.1/8.7: validation failures happen before a tab exists.
: >"$PTAB"
err="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$PTAB" \
  run_boss_fail_state "$RSTATE_A" plan start "codex wrong" --project "$P_ROLE" \
  --runner plan-codex --prompt "/opsx-explore codex wrong" --json 2>&1)"
check_contains "plan codex wrong dash explore: error" "plan_prompt_engine" "$err"
check_eq "plan codex wrong dash explore: no tab" "" "$(cat "$PTAB")"
for bad_prompt in "/opsx:explore codex wrong" "/opsx-propose codex wrong" "/opsx:propose codex wrong"; do
  : >"$PTAB"
  err="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$PTAB" \
    run_boss_fail_state "$RSTATE_A" plan start "codex wrong" --project "$P_ROLE" \
    --runner plan-codex --prompt "$bad_prompt" --json 2>&1)"
  check_contains "plan codex wrong spelling ($bad_prompt): error" "plan_prompt_engine" "$err"
  check_eq "plan codex wrong spelling ($bad_prompt): no tab" "" "$(cat "$PTAB")"
done
: >"$PTAB"
err="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$PTAB" \
  run_boss_fail_state "$RSTATE_A" plan start "acp plan" --project "$P_ROLE" --runner plan-acp --json 2>&1)"
check_contains "plan ACP transport: error" "role_tab_acp_unsupported" "$err"
check_eq "plan ACP transport: no tab" "" "$(cat "$PTAB")"
: >"$PTAB"
err="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$PTAB" \
  run_boss_fail_state "$RSTATE_A" plan start "wrong prefix" --project "$P_ROLE" --runner plan-claude \
  --prompt "/opsx-explore wrong engine" --json 2>&1)"
check_contains "plan wrong engine prefix: error" "plan_prompt_engine" "$err"
check_eq "plan wrong engine prefix: no tab" "" "$(cat "$PTAB")"
: >"$PTAB"
err="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$PTAB" \
  run_boss_fail_state "$RSTATE_A" plan start "propose first" --project "$P_ROLE" \
  --prompt "/opsx-propose propose first" --json 2>&1)"
check_contains "plan propose first: error" "plan_prompt_propose" "$err"
check_eq "plan propose first: no tab" "" "$(cat "$PTAB")"
: >"$PTAB"
err="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$PTAB" \
  run_boss_fail_state "$RSTATE_A" plan start "leading propose" --project "$P_ROLE" \
  --prompt "   /opsx-propose leading propose" --json 2>&1)"
check_contains "plan leading-space propose: error" "plan_prompt_propose" "$err"
check_eq "plan leading-space propose: no tab" "" "$(cat "$PTAB")"
: >"$PTAB"
err="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$PTAB" \
  run_boss_fail_state "$RSTATE_A" plan start "embedded propose" --project "$P_ROLE" \
  --prompt "Consider /opsx-propose embedded propose first" --json 2>&1)"
check_contains "plan embedded propose: error" "plan_prompt_propose" "$err"
check_eq "plan embedded propose: no tab" "" "$(cat "$PTAB")"
# A token that only starts like explore is operator context, not a command.
: >"$PSTART"; : >"$PPROMPT"
out="$(BOSS_CONFIG="$TCONF" HERDR_AGENT_START_LOG="$PSTART" HERDR_PROMPT_LOG="$PPROMPT" \
  run_boss_state "$RSTATE_A" plan start "malformed prefix" --project "$P_ROLE" \
  --prompt "/opsx-explorer example context" --json 2>&1)"
check_contains "plan malformed prefix: accepted as context" "/opsx-explorer example context" "$(cat "$PPROMPT")"
check_contains "plan malformed prefix: runtime explore first" "/opsx-explore malformed prefix" "$(cat "$PPROMPT")"
# A custom prompt gets the runtime-owned envelope on both engines.
: >"$PSTART"; : >"$PPROMPT"
out="$(BOSS_CONFIG="$TCONF" HERDR_AGENT_START_LOG="$PSTART" HERDR_PROMPT_LOG="$PPROMPT" \
  run_boss_state "$RSTATE_A" plan start "custom opencode" --project "$P_ROLE" --prompt "Design the export flow" --json)"
check_contains "plan custom opencode: explore first" "/opsx-explore custom opencode" "$(cat "$PPROMPT")"
check_contains "plan custom opencode: settle instruction" "settle the open questions with the operator" "$(cat "$PPROMPT")"
check_contains "plan custom opencode: gated propose" "Then run /opsx-propose custom opencode" "$(cat "$PPROMPT")"
check_order "plan custom opencode: explore before propose" "/opsx-explore" "/opsx-propose" "$(cat "$PPROMPT")"
: >"$PSTART"; : >"$PPROMPT"
out="$(BOSS_CONFIG="$TCONF" HERDR_AGENT_START_LOG="$PSTART" HERDR_PROMPT_LOG="$PPROMPT" \
  run_boss_state "$RSTATE_A" plan start "custom claude" --project "$P_ROLE" --runner plan-claude --prompt "Design the export flow" --json 2>&1)"
check_contains "plan custom claude: explore first" "/opsx:explore custom claude" "$(cat "$PPROMPT")"
check_contains "plan custom claude: gated propose" "Then run /opsx:propose custom claude" "$(cat "$PPROMPT")"
check_not_contains "plan custom claude: no dash spelling" "/opsx-explore" "$(cat "$PPROMPT")"
check_order "plan custom claude: explore before propose" "/opsx:explore" "/opsx:propose" "$(cat "$PPROMPT")"

# Review start: own tab in the apply workspace, create and reuse, no job.
mkdir -p "$TMP/.config/openspec-boss"
RSTATE_R="$TMP/review-tab-state"; mkdir -p "$RSTATE_R"
make_review_state "$RSTATE_R" "$P_ROLE" job-apply
RAPPLY="$RSTATE_R/applies/$(run_lib sha1_hex "$P_ROLE")-job-apply.json"
jq '. + {model:{status:"confirmed",declared:"deepseek/deepseek-flash",confirmed:"deepseek/deepseek-flash",provider:"deepseek"}}' "$RAPPLY" >"$RAPPLY.tmp" && mv "$RAPPLY.tmp" "$RAPPLY"
RTAB="$TMP/review-tab-create.log"; RSTART="$TMP/review-tab-start.log"
RPROMPT="$TMP/review-tab-prompt.log"; RRUN="$TMP/review-tab-run.log"
: >"$RTAB"; : >"$RSTART"; : >"$RPROMPT"; : >"$RRUN"
out="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$RTAB" HERDR_AGENT_START_LOG="$RSTART" \
  HERDR_PROMPT_LOG="$RPROMPT" HERDR_AGENT_SESSION_ID=ses-review-1 HERDR_LIVE_PANES=pane-review-job-apply OPENCODE_RUN_LOG="$RRUN" \
  run_boss_state "$RSTATE_R" review start job-apply --project "$P_ROLE" --json)"
check_eq "review tab: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "review tab: runner" "review-gpt" "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "review tab: agent" "review-job-apply" "$(printf '%s' "$out" | jq -r '.agent')"
check_eq "review tab: independent" "true" "$(printf '%s' "$out" | jq -r '.independent')"
check_eq "review tab: review vendor" "openai" "$(printf '%s' "$out" | jq -r '.review_vendor')"
check_eq "review tab: apply vendor" "deepseek" "$(printf '%s' "$out" | jq -r '.apply_vendor')"
check_contains "review tab: workspace" "--workspace ws-1" "$(cat "$RTAB")"
check_contains "review tab: cwd is apply root" "--cwd $P_ROLE" "$(cat "$RTAB")"
check_contains "review tab: opencode mini review agent" \
  "mini --model openai/gpt-6.2-sol#xhigh --agent boss-review" "$(cat "$RSTART")"
check_contains "review tab: prompt names review file" "reviews/" "$(cat "$RPROMPT")"
check_eq "review tab: no headless run" "" "$(cat "$RRUN")"
check_eq "review tab: no job state" "0" \
  "$( [ -d "$RSTATE_R/jobs" ] && find "$RSTATE_R/jobs" -type f | wc -l | tr -d ' ' || printf 0)"
RSIDE="$RSTATE_R/reviews/$(run_lib sha1_hex "$P_ROLE")-job-apply.json"
check_eq "review state: runner recorded" "review-gpt" "$(jq -r '.runner' "$RSIDE")"
check_eq "review state: engine recorded" "opencode" "$(jq -r '.engine' "$RSIDE")"
check_eq "review state: model recorded" "openai/gpt-6.2-sol" "$(jq -r '.review_model' "$RSIDE")"
check_eq "review state: apply vendor recorded" "deepseek" "$(jq -r '.apply_vendor' "$RSIDE")"
check_eq "review state: session recorded" "ses-review-1" "$(jq -r '.session_id' "$RSIDE")"

# A living review agent is prompted again instead of a second tab.
: >"$RTAB"; : >"$RSTART"; : >"$RPROMPT"
REV_AGENTS="[{\"name\":\"review-job-apply\",\"pane_id\":\"pane-review-job-apply\",\"tab_id\":\"tab-review-job-apply\",\"workspace_id\":\"ws-1\",\"cwd\":\"$P_ROLE\",\"agent_session\":{\"value\":\"ses-review-1\"}}]"
out="$(BOSS_CONFIG="$TCONF" HERDR_AGENTS_JSON="$REV_AGENTS" HERDR_LIVE_PANES=pane-review-job-apply \
  HERDR_TAB_CREATE_LOG="$RTAB" HERDR_AGENT_START_LOG="$RSTART" HERDR_PROMPT_LOG="$RPROMPT" \
  run_boss_state "$RSTATE_R" review start job-apply --project "$P_ROLE" --json)"
check_eq "review reuse: status" "reused" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "review reuse: pane" "pane-review-job-apply" "$(printf '%s' "$out" | jq -r '.pane_id')"
check_eq "review reuse: live runner" "review-gpt" "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "review reuse: live vendor" "openai" "$(printf '%s' "$out" | jq -r '.review_vendor')"
check_eq "review reuse: no new tab" "" "$(cat "$RTAB")"
check_eq "review reuse: no new agent" "" "$(cat "$RSTART")"
check_contains "review reuse: matched pane prompted" "pane-review-job-apply" "$(cat "$RPROMPT")"
# The model stored at start certifies a reused session; a changed model wins
# over the stale cached vendor.
jq '.review_model="deepseek/deepseek-flash"' "$RSIDE" >"$RSIDE.tmp" && mv "$RSIDE.tmp" "$RSIDE"
: >"$RPROMPT"
out="$(BOSS_CONFIG="$TCONF" HERDR_AGENTS_JSON="$REV_AGENTS" HERDR_LIVE_PANES=pane-review-job-apply \
  HERDR_PROMPT_LOG="$RPROMPT" run_boss_state "$RSTATE_R" review start job-apply --project "$P_ROLE" --json)"
check_eq "review reuse changed model: vendor" "deepseek" "$(printf '%s' "$out" | jq -r '.review_vendor')"
check_eq "review reuse changed model: gap" "same_vendor" "$(printf '%s' "$out" | jq -r '.gap')"
check_eq "review reuse changed model: independent" "false" "$(printf '%s' "$out" | jq -r '.independent')"
# A conflicting --runner is refused instead of mislabelling the live session.
# An explicit --runner uses the runner name as its tag, so the live reviewer
# with that tag is the one that conflicts.
REV_CONFLICT_AGENTS="[{\"name\":\"review-review-claude--job-apply\",\"pane_id\":\"pane-review-claude\",\"tab_id\":\"tab-review-claude\",\"workspace_id\":\"ws-1\",\"cwd\":\"$P_ROLE\",\"agent_session\":{\"value\":\"ses-review-claude\"}}]"
err="$(BOSS_CONFIG="$TCONF" HERDR_AGENTS_JSON="$REV_CONFLICT_AGENTS" HERDR_LIVE_PANES=pane-review-claude \
  HERDR_AGENT_STATUS=working \
  run_boss_fail_state "$RSTATE_R" review start job-apply --project "$P_ROLE" --runner review-claude --json 2>&1)"
check_contains "review reuse: conflicting runner refused" "review_runner_conflict" "$err"
# A replacement pane with the same name is not certified by the old sidecar.
: >"$RPROMPT"
REV_REPLACED="[{\"name\":\"review-job-apply\",\"pane_id\":\"pane-review-job-apply\",\"tab_id\":\"tab-review-job-apply\",\"workspace_id\":\"ws-1\",\"cwd\":\"$P_ROLE\",\"agent_session\":{\"value\":\"ses-review-other\"}}]"
out="$(BOSS_CONFIG="$TCONF" HERDR_AGENTS_JSON="$REV_REPLACED" HERDR_LIVE_PANES=p-new \
  run_boss_state "$RSTATE_R" review start job-apply --project "$P_ROLE" --json)"
check_eq "review reuse replaced: runner unknown" "null" "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "review reuse replaced: independent" "null" "$(printf '%s' "$out" | jq -r '.independent')"
check_eq "review reuse replaced: gap" "replaced_reviewer" "$(printf '%s' "$out" | jq -r '.gap')"
check_eq "review reuse replaced: status" "unverified" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "review reuse replaced: no prompt" "" "$(cat "$RPROMPT")"
# A different pane/tab is a replaced reviewer even when the session matches.
REV_NEWPANE="[{\"name\":\"review-job-apply\",\"pane_id\":\"pane-review-new\",\"tab_id\":\"tab-review-new\",\"workspace_id\":\"ws-1\",\"cwd\":\"$P_ROLE\",\"agent_session\":{\"value\":\"ses-review-1\"}}]"
: >"$RPROMPT"
out="$(BOSS_CONFIG="$TCONF" HERDR_AGENTS_JSON="$REV_NEWPANE" HERDR_LIVE_PANES=pane-review-new \
  HERDR_PROMPT_LOG="$RPROMPT" run_boss_state "$RSTATE_R" review start job-apply --project "$P_ROLE" --json)"
check_eq "review reuse new pane: status" "unverified" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "review reuse new pane: gap" "replaced_reviewer" "$(printf '%s' "$out" | jq -r '.gap')"
check_eq "review reuse new pane: no prompt" "" "$(cat "$RPROMPT")"
# A missing live session is a visible gap and sends no prompt.
REV_NOSESSION="[{\"name\":\"review-job-apply\",\"pane_id\":\"pane-review-job-apply\",\"tab_id\":\"tab-review-job-apply\",\"workspace_id\":\"ws-1\",\"cwd\":\"$P_ROLE\"}]"
: >"$RPROMPT"
out="$(BOSS_CONFIG="$TCONF" HERDR_AGENTS_JSON="$REV_NOSESSION" HERDR_LIVE_PANES=pane-review-job-apply \
  HERDR_PROMPT_LOG="$RPROMPT" run_boss_state "$RSTATE_R" review start job-apply --project "$P_ROLE" --json)"
check_eq "review reuse missing session: status" "unverified" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "review reuse missing session: gap" "unverified_session" "$(printf '%s' "$out" | jq -r '.gap')"
check_eq "review reuse missing session: no prompt" "" "$(cat "$RPROMPT")"
# Without a sidecar the live session cannot be labelled independent.
rm -f "$RSIDE"
out="$(BOSS_CONFIG="$TCONF" HERDR_AGENTS_JSON="$REV_AGENTS" HERDR_LIVE_PANES=pane-review-job-apply \
  run_boss_state "$RSTATE_R" review start job-apply --project "$P_ROLE" --json)"
check_eq "review reuse unverified: runner" "null" "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "review reuse unverified: independent" "null" "$(printf '%s' "$out" | jq -r '.independent')"
check_eq "review reuse unverified: gap" "unverified_reused_session" "$(printf '%s' "$out" | jq -r '.gap')"

# A same-vendor review is a gap, not an independent review.
RSTATE_S="$TMP/review-same-state"; mkdir -p "$RSTATE_S"
make_review_state "$RSTATE_S" "$P_ROLE" same-review
SSIDE="$RSTATE_S/applies/$(run_lib sha1_hex "$P_ROLE")-same-review.json"
jq '. + {model:{status:"confirmed",declared:"openai/gpt-6.2-sol",confirmed:"openai/gpt-6.2-sol",provider:"openai"}}' "$SSIDE" >"$SSIDE.tmp" && mv "$SSIDE.tmp" "$SSIDE"
TCONF_S="$TMP/tab-roles-same.toml"
sed 's/^apply = "apply-deepseek"/apply = "review-gpt"/' "$TCONF" >"$TCONF_S"
out="$(BOSS_CONFIG="$TCONF_S" run_boss_state "$RSTATE_S" review start same-review --project "$P_ROLE" --json)"
check_eq "review same vendor: not independent" "false" "$(printf '%s' "$out" | jq -r '.independent')"
check_eq "review same vendor: gap" "same_vendor" "$(printf '%s' "$out" | jq -r '.gap')"
check_eq "review same vendor: recorded apply vendor" "openai" "$(printf '%s' "$out" | jq -r '.apply_vendor')"
# The same vendor behind two distinct providers is still a gap.
RSTATE_SP="$TMP/review-provider-state"; mkdir -p "$RSTATE_SP"
make_review_state "$RSTATE_SP" "$P_ROLE" same-review
SPSIDE="$RSTATE_SP/applies/$(run_lib sha1_hex "$P_ROLE")-same-review.json"
jq '. + {model:{status:"confirmed",declared:"openai/gpt-6.2-sol",confirmed:"openai/gpt-6.2-sol",provider:"azure",vendor:"openai"}}' "$SPSIDE" >"$SPSIDE.tmp" && mv "$SPSIDE.tmp" "$SPSIDE"
TCONF_S_PROVIDERS="$TMP/tab-roles-providers.toml"
sed 's/^review = "review-gpt"/review = "review-gpt-alt"/' "$TCONF" >"$TCONF_S_PROVIDERS"
out="$(BOSS_CONFIG="$TCONF_S_PROVIDERS" run_boss_state "$RSTATE_SP" review start same-review --project "$P_ROLE" --json)"
check_eq "review provider gap: independent" "false" "$(printf '%s' "$out" | jq -r '.independent')"
check_eq "review provider gap: gap" "same_vendor" "$(printf '%s' "$out" | jq -r '.gap')"
check_eq "review provider gap: review vendor" "openai" "$(printf '%s' "$out" | jq -r '.review_vendor')"
# A mismatch uses the ACP actual model, not the stale confirmed value.
RSTATE_MM="$TMP/review-mismatch-state"; mkdir -p "$RSTATE_MM"
make_review_state "$RSTATE_MM" "$P_ROLE" mismatch-apply
MMSIDE="$RSTATE_MM/applies/$(run_lib sha1_hex "$P_ROLE")-mismatch-apply.json"
jq '. + {model:{status:"mismatch",declared:"deepseek/deepseek-flash",confirmed:"deepseek/deepseek-flash",actual:"openai/gpt-6.2-sol",provider:"deepseek"}}' "$MMSIDE" >"$MMSIDE.tmp" && mv "$MMSIDE.tmp" "$MMSIDE"
out="$(BOSS_CONFIG="$TCONF" run_boss_state "$RSTATE_MM" review start mismatch-apply --project "$P_ROLE" --json)"
check_eq "review mismatch apply: actual vendor" "openai" "$(printf '%s' "$out" | jq -r '.apply_vendor')"
check_eq "review mismatch apply: same vendor gap" "same_vendor" "$(printf '%s' "$out" | jq -r '.gap')"
check_eq "review mismatch apply: independent" "false" "$(printf '%s' "$out" | jq -r '.independent')"
# An unpinned state keeps a stale confirmed value, but it is not authoritative.
RSTATE_UP="$TMP/review-unpinned-state"; mkdir -p "$RSTATE_UP"
make_review_state "$RSTATE_UP" "$P_ROLE" unpinned-apply
UPSIDE="$RSTATE_UP/applies/$(run_lib sha1_hex "$P_ROLE")-unpinned-apply.json"
jq '. + {model:{status:"unpinned",declared:"deepseek/deepseek-flash",confirmed:"deepseek/deepseek-flash",provider:"deepseek"}}' "$UPSIDE" >"$UPSIDE.tmp" && mv "$UPSIDE.tmp" "$UPSIDE"
out="$(BOSS_CONFIG="$TCONF" run_boss_state "$RSTATE_UP" review start unpinned-apply --project "$P_ROLE" --json)"
check_eq "review unpinned apply: independent" "null" "$(printf '%s' "$out" | jq -r '.independent')"
check_eq "review unpinned apply: apply vendor" "null" "$(printf '%s' "$out" | jq -r '.apply_vendor')"
check_eq "review unpinned apply: gap" "unknown_vendor" "$(printf '%s' "$out" | jq -r '.gap')"
# The recorded confirmed model decides, not today's apply role.
RSTATE_AC="$TMP/review-changed-config-state"; mkdir -p "$RSTATE_AC"
make_review_state "$RSTATE_AC" "$P_ROLE" changed-config
ACSIDE="$RSTATE_AC/applies/$(run_lib sha1_hex "$P_ROLE")-changed-config.json"
jq '. + {model:{status:"confirmed",declared:"openai/gpt-6.2-sol",confirmed:"openai/gpt-6.2-sol",provider:"openai"}}' "$ACSIDE" >"$ACSIDE.tmp" && mv "$ACSIDE.tmp" "$ACSIDE"
out="$(BOSS_CONFIG="$TCONF" run_boss_state "$RSTATE_AC" review start changed-config --project "$P_ROLE" --json)"
check_eq "review changed config: recorded vendor" "openai" "$(printf '%s' "$out" | jq -r '.apply_vendor')"
check_eq "review changed config: same vendor gap" "same_vendor" "$(printf '%s' "$out" | jq -r '.gap')"

# A Claude review uses the configured permission mode.
: >"$RSTART"
out="$(BOSS_CONFIG="$TCONF" HERDR_AGENT_START_LOG="$RSTART" \
  run_boss_state "$RSTATE_R" review start job-apply --project "$P_ROLE" --runner review-claude --json)"
check_eq "review claude: runner" "review-claude" "$(printf '%s' "$out" | jq -r '.runner')"
check_contains "review claude: default permission mode" "--permission-mode bypassPermissions" "$(cat "$RSTART")"

# A review still uses the review profile; an unrelated explicit agent is
# refused before a tab is created.
: >"$RTAB"; : >"$RSTART"
err="$(run_lib engine_start_args review '{"kind":"opencode","model":"openai/gpt-6.2-sol","agent":"boss-apply"}' 2>&1)"
check_contains "review custom opencode agent refused" "review_agent_invalid" "$err"
: >"$RTAB"; : >"$RSTART"
out="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$RTAB" HERDR_AGENT_START_LOG="$RSTART" \
  run_boss_state "$RSTATE_R" review start job-apply --project "$P_ROLE" --runner plan-codex --json 2>&1)"
check_eq "review codex: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "review codex: runner" "plan-codex" "$(printf '%s' "$out" | jq -r '.runner')"
check_contains "review codex: kind" "--kind codex" "$(cat "$RSTART")"
check_contains "review codex: model flag" "--model gpt-6.3-astra" "$(cat "$RSTART")"
check_contains "review codex: effort flag" "--config model_reasoning_effort=high" "$(cat "$RSTART")"
check_contains "review codex: profile flag" "--profile work" "$(cat "$RSTART")"
check_contains "review codex: bypass default" "--dangerously-bypass-approvals-and-sandbox" "$(cat "$RSTART")"
: >"$RTAB"
err="$(BOSS_CONFIG="$TCONF" HERDR_TAB_CREATE_LOG="$RTAB" \
  run_boss_fail_state "$RSTATE_R" review start job-apply --project "$P_ROLE" --runner review-acp --json 2>&1)"
check_contains "review ACP transport: error" "role_tab_acp_unsupported" "$err"
check_eq "review ACP transport: no tab" "" "$(cat "$RTAB")"

# Send prompt: delivery needs a new occurrence of the prompt marker. Only the
# documented agent_blocked rejection is retried; stall/timeout without evidence
# is prompt_delivery_unknown and must not resend or close the tab.
SP_LOG="$TMP/send-prompt.log"; SP_STALL="$TMP/send-prompt.stalls"
SP_BLOCKED="$TMP/send-prompt.blocked"
SP_PANE="$TMP/send-prompt.pane"; SP_SEQ="$TMP/send-prompt.seq"
: >"$SP_LOG"; rm -f "$SP_STALL"; : >"$SP_PANE"; printf '1\n' >"$SP_SEQ"
HERDR_LIVE_PANES=p-send HERDR_AGENT_STATUS=idle HERDR_PROMPT_LOG="$SP_LOG" \
  HERDR_PROMPT_STALL_COUNT=1 HERDR_PROMPT_STALL_FILE="$SP_STALL" \
  HERDR_PANE_READ_FILE="$SP_PANE" HERDR_PANE_APPEND_FILE="$SP_PANE" \
  HERDR_AGENT_STATE_SEQ=1 HERDR_AGENT_SEQ_FILE="$SP_SEQ" HERDR_AGENT_SEQ_BUMP=1 \
  BOSS_AGENT_PROMPT_RETRY_S=0 run_apply_lib send_prompt p-send "Apply add-auth now"
check_eq "send prompt fast: delivered once" "1" "$(grep -c '^agent prompt ' "$SP_LOG" || true)"
# A fast turn that answered before an echo and is idle again is unverifiable.
: >"$SP_LOG"; rm -f "$SP_STALL"; : >"$SP_PANE"
err="$(HERDR_LIVE_PANES=p-send HERDR_AGENT_STATUS=idle HERDR_PROMPT_LOG="$SP_LOG" \
  HERDR_PROMPT_STALL_COUNT=1 HERDR_PROMPT_STALL_FILE="$SP_STALL" \
  HERDR_PANE_READ_FILE="$SP_PANE" BOSS_AGENT_PROMPT_RETRY_S=0 \
  run_apply_lib send_prompt p-send "fast accepted turn" 2>&1)"
check_contains "send prompt fast no echo: unknown" "prompt_delivery_unknown" "$err"
check_eq "send prompt fast no echo: no resend" "1" "$(grep -c '^agent prompt ' "$SP_LOG" || true)"
# A dropped prompt to an agent that was already working is also ambiguous.
: >"$SP_LOG"; rm -f "$SP_STALL"; : >"$SP_PANE"
err="$(HERDR_LIVE_PANES=p-send HERDR_AGENT_STATUS=working HERDR_PROMPT_LOG="$SP_LOG" \
  HERDR_PROMPT_STALL_COUNT=1 HERDR_PROMPT_STALL_FILE="$SP_STALL" \
  HERDR_PANE_READ_FILE="$SP_PANE" BOSS_AGENT_PROMPT_RETRY_S=0 \
  run_apply_lib send_prompt p-send "dropped to working" 2>&1)"
check_contains "send prompt predating working: unknown" "prompt_delivery_unknown" "$err"
check_eq "send prompt predating working: no resend" "1" "$(grep -c '^agent prompt ' "$SP_LOG" || true)"
# Unrelated new output with an old marker is ambiguous: no blind resend.
: >"$SP_LOG"; rm -f "$SP_STALL"; : >"$SP_PANE"
err="$(HERDR_LIVE_PANES=p-send HERDR_AGENT_STATUS=idle HERDR_PROMPT_LOG="$SP_LOG" \
  HERDR_PROMPT_STALL_COUNT=1 HERDR_PROMPT_STALL_FILE="$SP_STALL" \
  HERDR_PANE_READ_FILE="$SP_PANE" HERDR_PANE_APPEND_OTHER="old marker output" \
  BOSS_AGENT_PROMPT_RETRY_S=0 run_apply_lib send_prompt p-send "old marker output" 2>&1)"
check_contains "send prompt ambiguous output: error" "prompt_delivery_unknown" "$err"
check_eq "send prompt ambiguous output: one RPC" "1" "$(grep -c '^agent prompt ' "$SP_LOG" || true)"
# A sequence increment without new pane text is not delivery.
: >"$SP_LOG"; rm -f "$SP_STALL"; : >"$SP_PANE"; printf '1\n' >"$SP_SEQ"
err="$(HERDR_LIVE_PANES=p-send HERDR_AGENT_STATUS=idle HERDR_PROMPT_LOG="$SP_LOG" \
  HERDR_PROMPT_STALL_COUNT=1 HERDR_PROMPT_STALL_FILE="$SP_STALL" \
  HERDR_PANE_READ_FILE="$SP_PANE" HERDR_AGENT_STATE_SEQ=1 \
  HERDR_AGENT_SEQ_FILE="$SP_SEQ" HERDR_AGENT_SEQ_BUMP=1 \
  BOSS_AGENT_PROMPT_RETRY_S=0 run_apply_lib send_prompt p-send "sequence only" 2>&1)"
check_contains "send prompt sequence only: unknown" "prompt_delivery_unknown" "$err"
check_eq "send prompt sequence only: no resend" "1" "$(grep -c '^agent prompt ' "$SP_LOG" || true)"
# The same review SHA is already in the pane: a new occurrence is required.
: >"$SP_LOG"; rm -f "$SP_STALL"; printf 'sha-abc review\n' >"$SP_PANE"
err="$(HERDR_LIVE_PANES=p-send HERDR_AGENT_STATUS=idle HERDR_PROMPT_LOG="$SP_LOG" \
  HERDR_PROMPT_STALL_COUNT=1 HERDR_PROMPT_STALL_FILE="$SP_STALL" \
  HERDR_PANE_READ_FILE="$SP_PANE" BOSS_AGENT_PROMPT_RETRY_S=0 \
  run_apply_lib send_prompt p-send "sha-abc review" 2>&1)"
check_contains "send prompt stale SHA: unknown" "prompt_delivery_unknown" "$err"
check_eq "send prompt stale SHA: no resend" "1" "$(grep -c '^agent prompt ' "$SP_LOG" || true)"
# An ambiguous stall keeps the tab open for the operator.
: >"$SP_LOG"; rm -f "$SP_STALL"; : >"$SP_PANE"
SP_CLOSE="$TMP/send-prompt-close.log"; : >"$SP_CLOSE"
err="$(HERDR_LIVE_PANES=p-send HERDR_AGENT_STATUS=idle HERDR_PROMPT_LOG="$SP_LOG" \
  HERDR_PROMPT_STALL_COUNT=1 HERDR_PROMPT_STALL_FILE="$SP_STALL" \
  HERDR_PANE_READ_FILE="$SP_PANE" BOSS_FAILED_TAB=tab-send BOSS_FAILED_PANE=p-send \
  HERDR_TAB_CLOSE_LOG="$SP_CLOSE" BOSS_AGENT_PROMPT_RETRY_S=0 \
  run_apply_lib send_prompt p-send "keep the tab" 2>&1)"
check_contains "send prompt keep tab: unknown" "prompt_delivery_unknown" "$err"
check_eq "send prompt keep tab: not closed" "" "$(cat "$SP_CLOSE")"
# A timeout with an echo is delivered; without one it is ambiguous.
: >"$SP_LOG"; : >"$TMP/send-prompt.timeouts"; : >"$SP_PANE"
HERDR_LIVE_PANES=p-send HERDR_AGENT_STATUS=idle HERDR_PROMPT_LOG="$SP_LOG" \
  HERDR_PROMPT_TIMEOUT_COUNT=1 HERDR_PROMPT_TIMEOUT_FILE="$TMP/send-prompt.timeouts" \
  HERDR_PANE_READ_FILE="$SP_PANE" HERDR_PANE_APPEND_FILE="$SP_PANE" \
  BOSS_AGENT_PROMPT_RETRY_S=0 run_apply_lib send_prompt p-send "round-2 review"
check_eq "send prompt timeout echo: delivered once" "1" "$(grep -c '^agent prompt ' "$SP_LOG" || true)"
: >"$SP_LOG"; : >"$TMP/send-prompt.ambiguous-timeouts"; : >"$SP_PANE"
err="$(HERDR_LIVE_PANES=p-send HERDR_AGENT_STATUS=idle HERDR_PROMPT_LOG="$SP_LOG" \
  HERDR_PROMPT_TIMEOUT_COUNT=1 HERDR_PROMPT_TIMEOUT_FILE="$TMP/send-prompt.ambiguous-timeouts" \
  HERDR_PANE_READ_FILE="$SP_PANE" BOSS_AGENT_PROMPT_RETRY_S=0 \
  run_apply_lib send_prompt p-send "ambiguous timeout" 2>&1)"
check_contains "send prompt ambiguous timeout: unknown" "prompt_delivery_unknown" "$err"
check_eq "send prompt ambiguous timeout: no resend" "1" "$(grep -c '^agent prompt ' "$SP_LOG" || true)"
# agent_blocked is rejected before input and is the only retried error.
: >"$SP_LOG"; rm -f "$SP_BLOCKED"; : >"$SP_PANE"
HERDR_LIVE_PANES=p-send HERDR_AGENT_STATUS=idle HERDR_PROMPT_LOG="$SP_LOG" \
  HERDR_PROMPT_BLOCKED_COUNT=1 HERDR_PROMPT_BLOCKED_FILE="$SP_BLOCKED" \
  HERDR_PANE_READ_FILE="$SP_PANE" BOSS_AGENT_PROMPT_RETRY_S=0 \
  run_apply_lib send_prompt p-send "blocked once"
check_eq "send prompt blocked: retried after rejection" "2" "$(grep -c '^agent prompt ' "$SP_LOG" || true)"
# Repeated rejection exhausts the budget without ambiguity.
: >"$SP_LOG"; rm -f "$SP_BLOCKED"; : >"$SP_PANE"
err="$(HERDR_LIVE_PANES=p-send HERDR_AGENT_STATUS=idle HERDR_PROMPT_LOG="$SP_LOG" \
  HERDR_PROMPT_BLOCKED_COUNT=1000 HERDR_PROMPT_BLOCKED_FILE="$SP_BLOCKED" \
  HERDR_PANE_READ_FILE="$SP_PANE" BOSS_AGENT_PROMPT_TIMEOUT_MS=500 BOSS_AGENT_PROMPT_RETRY_S=0 \
  run_apply_lib send_prompt p-send "budget exhaustion" 2>&1)"
check_contains "send prompt budget: fails" "prompt_failed" "$err"
check_eq "send prompt budget: at least one RPC" "1" "$([ "$(grep -c '^agent prompt ' "$SP_LOG" || true)" -ge 1 ] && printf 1 || printf 0)"
# A slow preflight is bounded and leaves no time for the RPC.
: >"$SP_LOG"; rm -f "$SP_STALL"; : >"$SP_PANE"
err="$(HERDR_LIVE_PANES=p-send HERDR_AGENT_GET_SLEEP=0.08 HERDR_PROMPT_LOG="$SP_LOG" \
  HERDR_PROMPT_STALL_COUNT=1000 HERDR_PROMPT_STALL_FILE="$SP_STALL" \
  HERDR_PANE_READ_FILE="$SP_PANE" BOSS_AGENT_PROMPT_TIMEOUT_MS=50 BOSS_AGENT_PROMPT_RETRY_S=0 \
  run_apply_lib send_prompt p-send "slow preflight" 2>&1)"
check_contains "send prompt slow preflight: fails" "prompt_failed" "$err"
check_eq "send prompt slow preflight: no RPC" "0" "$(grep -c '^agent prompt ' "$SP_LOG" || true)"

# Finish closes the review tab beside the apply tab in a base-checkout run.
FINST="$TMP/finish-review-state"; mkdir -p "$FINST/applies"
jq -n --arg p "$P_ROLE" \
  '{change:"finish-review",project:$p,workspace_id:"ws-1",
    agent:"apply-finish-review",pane_id:"p-gone",tab_id:"t-apply-fin",
    waiter_pid:null,commit_policy:"explorer",merge_state:"none",merged:false,
    merge_test:"not_run"}' \
  >"$FINST/applies/$(run_lib sha1_hex "$P_ROLE")-finish-review.json"
FCLOSE="$TMP/finish-review-close.log"; : >"$FCLOSE"
mkdir -p "$FINST/reviews"
jq -n --arg p "$P_ROLE" '{change:"finish-review",project:$p,workspace_id:"ws-1",pane_id:"p-rev-fin",tab_id:"tab-rev-fin",agent:"review-finish-review"}' >"$FINST/reviews/$(run_lib sha1_hex "$P_ROLE")-finish-review.json"
P_OTHER="$TMP/project-other"; make_git_project "$P_OTHER"
FIN_AGENTS="[{\"name\":\"review-finish-review\",\"pane_id\":\"p-rev-fin\",\"tab_id\":\"tab-rev-fin\",\"workspace_id\":\"ws-1\",\"cwd\":\"$P_ROLE\"},{\"name\":\"review-finish-review\",\"pane_id\":\"p-rev-other\",\"tab_id\":\"tab-rev-other\",\"workspace_id\":\"ws-b\",\"cwd\":\"$P_OTHER\"}]"
out="$(HERDR_AGENTS_JSON="$FIN_AGENTS" HERDR_TAB_CLOSE_LOG="$FCLOSE" \
  run_boss_state "$FINST" finish finish-review --project "$P_ROLE")"
check_eq "finish review tab: status" "finished" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "finish review tab: apply tab closed" "t-apply-fin" "$(cat "$FCLOSE")"
check_contains "finish review tab: review tab closed" "tab-rev-fin" "$(cat "$FCLOSE")"
check_not_contains "finish review tab: other project stays open" "tab-rev-other" "$(cat "$FCLOSE")"

# 10.4: cleanup closes only the tab recorded for this project/change and
# handles every reviewer sidecar independently.
CLEAN_STATE="$STATE/reviews"; mkdir -p "$CLEAN_STATE"
CLEAN_HASH="$(run_lib sha1_hex "$P_ROLE")"
CLEAN_SIDE="$CLEAN_STATE/$CLEAN_HASH-cleanup-slug.json"
make_cleanup_sidecar() {
  jq -n --arg p "$P_ROLE" --arg tab "${1:-tab-a}" --arg agent "${2:-review-cleanup-slug}" \
    '{change:"cleanup-slug",project:$p,workspace_id:"ws-a",pane_id:"p-a",tab_id:$tab,agent:$agent}' \
    >"$CLEAN_SIDE"
}
make_cleanup_sidecar
CLOSE_DIRECT="$TMP/review-direct-close.log"; : >"$CLOSE_DIRECT"
closed="$(HERDR_PANE_ID='' HERDR_TAB_CLOSE_LOG="$CLOSE_DIRECT" run_lib herdr_close_review_tab "$P_ROLE" cleanup-slug)"
check_eq "review cleanup: recorded tab" "tab-a" "$closed"
check_contains "review cleanup: recorded close logged" "tab-a" "$(cat "$CLOSE_DIRECT")"
check_eq "review cleanup: closed sidecar removed" "0" "$([ -f "$CLEAN_SIDE" ] && printf 1 || printf 0)"
# A same-label tab from a nested checkout is not recorded and stays open.
make_cleanup_sidecar
NESTED_TABS="[{\"tab_id\":\"tab-a\",\"label\":\"review-cleanup-slug\",\"workspace_id\":\"ws-a\"},{\"tab_id\":\"tab-nested\",\"label\":\"review-cleanup-slug\",\"workspace_id\":\"ws-a\"}]"
CLOSE_NESTED="$TMP/review-nested-close.log"; : >"$CLOSE_NESTED"
closed="$(HERDR_PANE_ID='' HERDR_TABS_JSON="$NESTED_TABS" HERDR_TAB_CLOSE_LOG="$CLOSE_NESTED" \
  run_lib herdr_close_review_tab "$P_ROLE" cleanup-slug)"
check_not_contains "review cleanup: nested checkout untouched" "tab-nested" "$(cat "$CLOSE_NESTED")"
# The whole caller tab is excluded, even when the caller is in a later pane.
make_cleanup_sidecar
CALLER_PANES="[{\"pane_id\":\"p-boss\",\"tab_id\":\"tab-other\",\"workspace_id\":\"ws-a\"},{\"pane_id\":\"p-other\",\"tab_id\":\"tab-a\",\"workspace_id\":\"ws-a\"}]"
CLOSE_CALLER="$TMP/review-caller-close.log"; : >"$CLOSE_CALLER"
closed="$(BOSS_CALLER_PANE=p-other HERDR_PANE_ID=p-boss HERDR_PANES_JSON="$CALLER_PANES" HERDR_TAB_CLOSE_LOG="$CLOSE_CALLER" \
  run_lib herdr_close_review_tab "$P_ROLE" cleanup-slug)"
check_eq "review cleanup: caller tab excluded" "" "$closed"
check_eq "review cleanup: caller tab not closed" "" "$(cat "$CLOSE_CALLER")"
check_eq "review cleanup: caller tab sidecar cleared" "0" "$([ -f "$CLEAN_SIDE" ] && printf 1 || printf 0)"
# A failed close of a tab that still exists is not reported and keeps its sidecar.
make_cleanup_sidecar
FAIL_CLOSE="$TMP/review-fail-close.log"; : >"$FAIL_CLOSE"
EXIST_TAB='[{"tab_id":"tab-a","label":"review-cleanup-slug","workspace_id":"ws-a"}]'
rc=0
closed="$(HERDR_PANE_ID='' HERDR_TABS_JSON="$EXIST_TAB" HERDR_CLOSE_FAIL_TABS=tab-a \
  HERDR_TAB_CLOSE_LOG="$FAIL_CLOSE" run_lib herdr_close_review_tab "$P_ROLE" cleanup-slug)" || rc=$?
check_eq "review cleanup: failed close rc" "1" "$rc"
check_eq "review cleanup: failed close not reported" "" "$closed"
check_eq "review cleanup: failed close keeps sidecar" "1" "$([ -f "$CLEAN_SIDE" ] && printf 1 || printf 0)"
# A tab that is verifiably gone is permanent tab-gone: its dead sidecar drops.
make_cleanup_sidecar
DEAD_CLOSE="$TMP/review-dead-close.log"; : >"$DEAD_CLOSE"
rc=0
closed="$(HERDR_PANE_ID='' HERDR_TABS_JSON='[]' HERDR_DEAD_TABS=tab-a HERDR_TAB_CLOSE_LOG="$DEAD_CLOSE" \
  run_lib herdr_close_review_tab "$P_ROLE" cleanup-slug)" || rc=$?
check_eq "review cleanup: dead tab rc" "0" "$rc"
check_eq "review cleanup: dead tab not reported" "" "$closed"
check_eq "review cleanup: dead tab sidecar removed" "0" "$([ -f "$CLEAN_SIDE" ] && printf 1 || printf 0)"
# A failed pane listing is not an empty list: no close, keep the record.
make_cleanup_sidecar
FAIL_RCLOSE="$TMP/review-failed-list-close.log"; : >"$FAIL_RCLOSE"
rc=0
closed="$(HERDR_PANE_LIST_FAIL=1 BOSS_CALLER_PANE=p-caller HERDR_TAB_CLOSE_LOG="$FAIL_RCLOSE" \
  run_lib herdr_close_review_tab "$P_ROLE" cleanup-slug)" || rc=$?
check_eq "review cleanup failed list: rc" "1" "$rc"
check_eq "review cleanup failed list: not closed" "" "$(cat "$FAIL_RCLOSE")"
check_eq "review cleanup failed list: keeps sidecar" "1" "$([ -f "$CLEAN_SIDE" ] && printf 1 || printf 0)"
# 11.3: the apply sweep excludes the whole caller tab, also in a second split.
SPLIT_TABS="[{\"tab_id\":\"tab-split\",\"label\":\"apply-split\",\"workspace_id\":\"ws-wt\"},{\"tab_id\":\"tab-other\",\"label\":\"apply-split\",\"workspace_id\":\"ws-wt\"}]"
SPLIT_PANES="[{\"pane_id\":\"p-first\",\"tab_id\":\"tab-split\",\"workspace_id\":\"ws-wt\",\"cwd\":\"/wt\"},{\"pane_id\":\"p-caller\",\"tab_id\":\"tab-split\",\"workspace_id\":\"ws-wt\",\"cwd\":\"/wt\"},{\"pane_id\":\"p-other\",\"tab_id\":\"tab-other\",\"workspace_id\":\"ws-wt\",\"cwd\":\"/wt\"}]"
SPLIT_CLOSE="$TMP/apply-split-close.log"; : >"$SPLIT_CLOSE"
closed="$(BOSS_CALLER_PANE=p-caller HERDR_PANES_JSON="$SPLIT_PANES" HERDR_TABS_JSON="$SPLIT_TABS" \
  HERDR_TAB_CLOSE_LOG="$SPLIT_CLOSE" run_lib herdr_close_apply_tabs /wt apply-split ws-wt "" "")"
check_not_contains "apply sweep: caller second split untouched" "tab-split" "$(cat "$SPLIT_CLOSE")"
check_contains "apply sweep: other tab closed" "tab-other" "$(cat "$SPLIT_CLOSE")"
# A failed pane listing closes nothing and reports that it could not verify.
FAIL_ACLOSE="$TMP/apply-failed-list-close.log"; : >"$FAIL_ACLOSE"
rc=0
closed="$(HERDR_PANE_LIST_FAIL=1 BOSS_CALLER_PANE=p-caller HERDR_TABS_JSON="$SPLIT_TABS" \
  HERDR_TAB_CLOSE_LOG="$FAIL_ACLOSE" run_lib herdr_close_apply_tabs /wt apply-split ws-wt "" "")" || rc=$?
check_eq "apply sweep failed list: rc" "1" "$rc"
check_eq "apply sweep failed list: no close" "" "$(cat "$FAIL_ACLOSE")"
# A removing finish refuses a worktree workspace that hosts the caller tab.
P_CW="$TMP/project-caller-ws"; make_git_project "$P_CW"
make_change "$P_CW" caller-ws '- [ ] 1.1 Code.'
plan_commit "$P_CW" caller-ws >/dev/null
CWST="$TMP/caller-ws-state"; mkdir -p "$CWST/applies"
CWWT="$TMP/caller-ws-worktree"; mkdir -p "$CWWT"
jq -n --arg p "$P_CW" --arg wt "$CWWT" \
  '{change:"caller-ws",project:$p,worktree:$wt,branch:"boss/caller-ws",
    worktree_workspace:"ws-1",pane_id:"p-gone",tab_id:"tab-cw",
    waiter_pid:null,commit_policy:"explorer",merge_state:"none",merged:false,
    merge_test:"not_run"}' \
  >"$CWST/applies/$(run_lib sha1_hex "$P_CW")-caller-ws.json"
CW_REMOVE="$TMP/caller-ws-remove.log"; : >"$CW_REMOVE"
err="$(HERDR_WORKTREE_REMOVE_LOG="$CW_REMOVE" \
  run_boss_fail_state "$CWST" finish caller-ws --project "$P_CW" 2>&1)"
check_contains "finish caller workspace: refused" "caller_in_workspace" "$err"
check_eq "finish caller workspace: no removal" "" "$(cat "$CW_REMOVE")"
check_eq "finish caller workspace: state kept" "1" "$([ -f "$CWST/applies/$(run_lib sha1_hex "$P_CW")-caller-ws.json" ] && printf 1 || printf 0)"
# 12.2: the caller tab is resolved once and used for the recorded fallback.
# The caller may be the recorded apply tab itself; --no-merge and
# --keep-worktree must preserve it.
P_CT="$TMP/project-caller-tab"; make_git_project "$P_CT"
make_change "$P_CT" caller-nomerge '- [ ] 1.1 Code.'
make_change "$P_CT" caller-keep '- [ ] 1.1 Code.'
plan_commit "$P_CT" caller-nomerge >/dev/null
plan_commit "$P_CT" caller-keep >/dev/null
CTST="$TMP/caller-tab-state"; mkdir -p "$CTST/applies"
WT_NM="$TMP/caller-tab-nomerge"; WT_KEEP="$TMP/caller-tab-keep"
git -C "$P_CT" worktree add -q -b boss/caller-nomerge "$WT_NM" HEAD
git -C "$P_CT" worktree add -q -b boss/caller-keep "$WT_KEEP" HEAD
jq -n --arg p "$P_CT" --arg wt "$WT_NM" \
  '{change:"caller-nomerge",project:$p,worktree:$wt,branch:"boss/caller-nomerge",
    worktree_workspace:"ws-wt",pane_id:"p-boss",tab_id:"tab-boss",
    waiter_pid:null,commit_policy:"explorer",merge_state:"none",merged:false,
    merge_test:"not_run"}' \
  >"$CTST/applies/$(run_lib sha1_hex "$P_CT")-caller-nomerge.json"
jq -n --arg p "$P_CT" --arg wt "$WT_KEEP" \
  '{change:"caller-keep",project:$p,worktree:$wt,branch:"boss/caller-keep",
    worktree_workspace:"ws-wt",pane_id:"p-boss",tab_id:"tab-boss",
    waiter_pid:null,commit_policy:"explorer",merge_state:"none",merged:false,
    merge_test:"not_run"}' \
  >"$CTST/applies/$(run_lib sha1_hex "$P_CT")-caller-keep.json"
CT_CLOSE="$TMP/caller-tab-close.log"; : >"$CT_CLOSE"
out="$(HERDR_LIVE_PANES=p-boss HERDR_AGENT_STATUS=idle HERDR_TAB_CLOSE_LOG="$CT_CLOSE" \
  run_boss_state "$CTST" finish caller-nomerge --project "$P_CT" --no-merge)"
check_eq "caller tab no-merge: status" "kept" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "caller tab no-merge: not closed" "" "$(cat "$CT_CLOSE")"
check_eq "caller tab no-merge: state kept" "1" \
  "$([ -f "$CTST/applies/$(run_lib sha1_hex "$P_CT")-caller-nomerge.json" ] && printf 1 || printf 0)"
check_eq "caller tab no-merge: tab cleared" "null" \
  "$(jq -r '.tab_id' "$CTST/applies/$(run_lib sha1_hex "$P_CT")-caller-nomerge.json")"
: >"$CT_CLOSE"
out="$(HERDR_LIVE_PANES=p-boss HERDR_AGENT_STATUS=idle HERDR_TAB_CLOSE_LOG="$CT_CLOSE" \
  run_boss_state "$CTST" finish caller-keep --project "$P_CT" --keep-worktree)"
check_eq "caller tab keep: status" "kept" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "caller tab keep: not closed" "" "$(cat "$CT_CLOSE")"
check_eq "caller tab keep: worktree kept" "1" "$([ -d "$WT_KEEP" ] && printf 1 || printf 0)"
check_eq "caller tab keep: state kept" "1" \
  "$([ -f "$CTST/applies/$(run_lib sha1_hex "$P_CT")-caller-keep.json" ] && printf 1 || printf 0)"
# A transient failure of the first caller-tab lookup refuses before any close;
# the outer fallback must not use a later successful list to close the tab.
P_CTF="$TMP/project-caller-tab-fail"; make_git_project "$P_CTF"
make_change "$P_CTF" caller-fail '- [ ] 1.1 Code.'
plan_commit "$P_CTF" caller-fail >/dev/null
CTFST="$TMP/caller-tab-fail-state"; mkdir -p "$CTFST/applies"
jq -n --arg p "$P_CTF" \
  '{change:"caller-fail",project:$p,pane_id:"p-boss",tab_id:"tab-boss",
    waiter_pid:null,commit_policy:"explorer",merge_state:"none",merged:false,
    merge_test:"not_run"}' \
  >"$CTFST/applies/$(run_lib sha1_hex "$P_CTF")-caller-fail.json"
CTF_CLOSE="$TMP/caller-tab-fail-close.log"; : >"$CTF_CLOSE"
CTF_COUNT="$TMP/caller-tab-pane-list-count"; rm -f "$CTF_COUNT"
err="$(HERDR_PANE_LIST_FAIL_AT=2 HERDR_PANE_LIST_COUNT_FILE="$CTF_COUNT" \
  HERDR_TAB_CLOSE_LOG="$CTF_CLOSE" run_boss_fail_state "$CTFST" finish caller-fail --project "$P_CTF" 2>&1)"
check_contains "caller tab transient lookup: refused" "caller_tab_unverified" "$err"
check_eq "caller tab transient lookup: not closed" "" "$(cat "$CTF_CLOSE")"
check_eq "caller tab transient lookup: state kept" "1" \
  "$([ -f "$CTFST/applies/$(run_lib sha1_hex "$P_CTF")-caller-fail.json" ] && printf 1 || printf 0)"
# 12.1: an ambiguous native worktree dispatch keeps its tab, worktree, branch
# and state; no rollback and no state deletion may run.
P_WK="$TMP/project-keep-wt"; make_git_project "$P_WK"
make_change "$P_WK" keep-wt '- [ ] 1.1 Code.'
plan_commit "$P_WK" keep-wt >/dev/null
WKCONF="$TMP/keep-wt.toml"; base_config "$WKCONF"
WKST="$TMP/keep-wt-state"; mkdir -p "$WKST"
WK_TAB="$TMP/keep-wt-tab.log"; WK_CLOSE="$TMP/keep-wt-close.log"
WK_REMOVE="$TMP/keep-wt-remove.log"; WK_PROMPT="$TMP/keep-wt-prompt.log"
WK_PANE="$TMP/keep-wt-pane"; : >"$WK_TAB"; : >"$WK_CLOSE"; : >"$WK_REMOVE"; : >"$WK_PROMPT"; : >"$WK_PANE"
rm -f "$TMP/keep-wt-stalls"
err="$(HERDR_LIVE_PANES=pane-keep-wt HERDR_AGENT_STATUS=idle \
  HERDR_PROMPT_STALL_COUNT=1 HERDR_PROMPT_STALL_FILE="$TMP/keep-wt-stalls" \
  HERDR_PROMPT_LOG="$WK_PROMPT" HERDR_PANE_READ_FILE="$WK_PANE" \
  HERDR_TAB_CREATE_LOG="$WK_TAB" HERDR_TAB_CLOSE_LOG="$WK_CLOSE" \
  HERDR_WORKTREE_REMOVE_LOG="$WK_REMOVE" BOSS_CONFIG="$WKCONF" \
  run_boss_fail_state "$WKST" dispatch keep-wt --project "$P_WK" --worktree 2>&1)"
check_contains "keep ambiguous: error" "prompt_delivery_unknown" "$err"
check_eq "keep ambiguous: one submission" "1" "$(grep -c '^agent prompt ' "$WK_PROMPT" || true)"
check_eq "keep ambiguous: tab kept" "" "$(cat "$WK_CLOSE")"
check_eq "keep ambiguous: no worktree remove" "" "$(cat "$WK_REMOVE")"
WKSTATE="$WKST/applies/$(run_lib sha1_hex "$P_WK")-keep-wt.json"
check_eq "keep ambiguous: state kept" "1" "$([ -f "$WKSTATE" ] && printf 1 || printf 0)"
WKWT="$(jq -r '.worktree // empty' "$WKSTATE" 2>/dev/null || true)"
check_eq "keep ambiguous: worktree kept" "1" "$([ -n "$WKWT" ] && [ -d "$WKWT" ] && printf 1 || printf 0)"
check_eq "keep ambiguous: branch kept" "1" \
  "$([ -n "$WKWT" ] && [ -n "$(git -C "$P_WK" branch --list 'boss/keep-wt' 2>/dev/null)" ] && printf 1 || printf 0)"
# A failed close of a tab that still exists keeps the ownership record for a
# later retry.
FINST2="$TMP/finish-review-state2"; mkdir -p "$FINST2/applies"
jq -n --arg p "$P_ROLE" '{change:"finish-review2",project:$p,workspace_id:"ws-1",
  agent:"apply-finish-review2",pane_id:"p-gone2",tab_id:"t-apply-fin2",
  waiter_pid:null,commit_policy:"explorer",merge_state:"none",merged:false,merge_test:"not_run"}' \
  >"$FINST2/applies/$(run_lib sha1_hex "$P_ROLE")-finish-review2.json"
FINSIDE="$FINST2/reviews/$(run_lib sha1_hex "$P_ROLE")-finish-review2.json"
mkdir -p "$(dirname "$FINSIDE")"
jq -n --arg p "$P_ROLE" '{change:"finish-review2",project:$p,agent:"review-finish-review2",pane_id:"p-rev-fin2",tab_id:"tab-rev-fin2",workspace_id:"ws-1",runner:"review-gpt"}' >"$FINSIDE"
FIN2_TABS='[{"tab_id":"tab-rev-fin2","label":"review-finish-review2","workspace_id":"ws-1"}]'
: >"$FCLOSE"
out="$(HERDR_AGENTS_JSON='[{"name":"review-finish-review2","pane_id":"p-rev-fin2","tab_id":"tab-rev-fin2","workspace_id":"ws-1","cwd":"'"$P_ROLE"'"}]' HERDR_TABS_JSON="$FIN2_TABS" HERDR_CLOSE_FAIL_TABS=tab-rev-fin2 HERDR_TAB_CLOSE_LOG="$FCLOSE" \
  run_boss_state "$FINST2" finish finish-review2 --project "$P_ROLE")"
check_eq "finish review tab: failed close keeps sidecar" "1" "$([ -f "$FINSIDE" ] && printf 1 || printf 0)"
# review_locate honors an explicit --project even for a single state.
err="$(BOSS_CONFIG="$TCONF" run_boss_fail_state "$RSTATE_R" review start job-apply --project "$P_OTHER" --json 2>&1)"
check_contains "review locate: project mismatch rejected" "no_apply" "$err"
EVONLY="$(run_lib events_file_for "$P_ROLE" event-only)"
mkdir -p "$(dirname "$EVONLY")"
printf '{"event":"dispatch","project":"%s"}\n' "$P_ROLE" >"$EVONLY"
err="$(BOSS_CONFIG="$TCONF" run_boss_fail_state "$RSTATE_R" review start event-only --project "$P_OTHER" --json 2>&1)"
check_contains "review locate: event-log project mismatch" "no_apply" "$err"

# boss session uses [roles.boss] by default and still refuses an ACP runner.
SSTATE="$TMP/session-role-state"; mkdir -p "$SSTATE"
out="$(BOSS_CONFIG="$TCONF" run_boss_state "$SSTATE" session --project "$P_ROLE")"
check_eq "session roles: boss runner" "native-boss" "$(printf '%s' "$out" | jq -r '.runner')"
TCONF_ACP="$TMP/tab-roles-acp-boss.toml"
sed -e 's/^boss = "native-boss"/boss = "acp-boss"/' "$TCONF" >"$TCONF_ACP"
cat >>"$TCONF_ACP" <<'EOF'

[runners.acp-boss]
start = "acp"
command = "opencode"
model = "openai/gpt-6.2-sol"
mode = ""
EOF
err="$(BOSS_CONFIG="$TCONF_ACP" run_boss_fail_state "$SSTATE" session --project "$P_ROLE" 2>&1)"
check_contains "session roles: ACP refused" "acp_session_unsupported" "$err"

# An unavailable variant fails closed and leaves no running job.
err="$(job_fail "$JSTATE" job start job-apply --role apply --project "$P_JOB" --selector openai/gpt-6.2-sol#nope 2>&1)"
check_contains "job start: unknown variant" "job_start_failed" "$err"
check_eq "job start: no running job" "failed" "$(jq -r '.phase' "$JSF")"

# Two concurrent state writers leave a valid, counted document.
JCONC="$JSTATE/jobs/concurrent.json"; mkdir -p "$(dirname "$JCONC")"
jq -n '{n:0}' >"$JCONC"
( BOSS_STATE_DIR="$JSTATE" BOSS_CONFIG="$JCONF" BOSS_PROFILE="${BOSS_TEST_PROFILE-}" bash -c \
  '. "$1/runtime/bin/boss-lib.sh"; . "$1/runtime/bin/boss-jobs.sh"; job_state_update "$2" ".n += 1"' \
  _ "$ROOT" "$JCONC" ) &
JOB_P1=$!
( BOSS_STATE_DIR="$JSTATE" BOSS_CONFIG="$JCONF" BOSS_PROFILE="${BOSS_TEST_PROFILE-}" bash -c \
  '. "$1/runtime/bin/boss-lib.sh"; . "$1/runtime/bin/boss-jobs.sh"; job_state_update "$2" ".n += 1"' \
  _ "$ROOT" "$JCONC" ) &
JOB_P2=$!
wait "$JOB_P1" "$JOB_P2"
check_eq "job state: concurrent count" "2" "$(jq -r '.n' "$JCONC")"
check_eq "job state: concurrent valid" "0" "$(jq -e . "$JCONC" >/dev/null 2>&1; echo $?)"

# 80. The role runners, tab adapters and quota caveat are documented with the
# exact snippet and the resolution order.
readme="$(cat "$ROOT/README.md")"
roles_snippet='[roles]
plan = "plan-gpt"           # opencode mini, GPT-6.2 Sol #xhigh
apply = "opencode-deepseek" # ACP, DeepSeek #max
review = "review-gpt"       # opencode mini, boss-review
boss = "opencode"           # native, cheap model for `boss session`'
check_contains "roles doc: exact snippet" "$roles_snippet" "$readme"
check_contains "roles doc: resolution order" \
  "Resolution order is the explicit" "$readme"
check_contains "roles doc: apply bullet" \
  "apply role additionally reads a \`runner:\` bullet" "$readme"
check_contains "roles doc: plan review ignore bullet" \
  "plan, review and boss ignore it" "$readme"
check_contains "roles doc: global default last" \
  "then the global \`default\`" "$readme"
check_contains "roles doc: plan tab workspace" "plan-<scope>\` tab in the Explorer's workspace" "$readme"
check_contains "roles doc: review workspace" "review-<change>\` in the apply or worktree workspace" "$readme"
check_contains "roles doc: V2 ignores config" "shared daemon ignores \`OPENCODE_CONFIG*\`" "$readme"
check_contains "roles doc: standalone" "only \`--standalone\` honours it" "$readme"
check_contains "roles doc: spike mini" "\`opencode mini\` is an interactive Herdr agent" "$readme"
check_contains "roles doc: opus quota" "weekly quota" "$readme"
check_contains "roles doc: quota no start" "starts nothing" "$readme"
check_contains "roles doc: dialog no auto-confirm" "never confirmed automatically" "$readme"
check_contains "roles doc: bypass remedy" "skipDangerousModePermissionPrompt" "$readme"
check_contains "roles doc: trust remedy" "hasTrustDialogAccepted" "$readme"
check_contains "roles doc: delivery check" "A delivered prompt is never sent twice" "$readme"
check_contains "roles doc: tab variant" '`variant` (or a `model#variant` value)' "$readme"
check_contains "roles doc: native args ignored" "ignored by the tab adapters" "$readme"
check_contains "roles doc: quota wording" "runtime does not detect quota itself" "$readme"
check_contains "roles doc: configured mission dir" "[missions] dir" "$readme"
check_contains "roles doc: bullet scope" "do not read it" "$readme"
check_contains "roles doc: bullet conflict" "runner_conflict" "$readme"
# The copyable plan recipe uses [roles] and a native tab runner, not ACP.
check_contains "roles recipe: roles table" "[roles]" "$readme"
check_contains "roles recipe: plan role" 'plan = "plan-gpt"' "$readme"
plan_recipe="$(printf '%s' "$readme" | sed -n '/^\[runners.plan-gpt\]$/,/^$/p')"
check_contains "roles recipe: native kind" 'kind = "opencode"' "$plan_recipe"
check_not_contains "roles recipe: no ACP" 'start = "acp"' "$plan_recipe"
check_not_contains "roles recipe: no model_roles plan" "[model_roles]
plan =" "$readme"
# The published instruction appends to a generated config without a second [roles].
RECIPE="$TMP/recipe-boss.toml"
python3 - "$GEN" "$RECIPE" <<'PY2'
import sys
src, dest = sys.argv[1:3]
lines = open(src).read().splitlines(True)
out, done = [], False
for line in lines:
    out.append(line)
    if not done and line.strip() == "[roles]":
        out.append('plan = "plan-gpt"\n')
        done = True
out.append('\n[runners.plan-gpt]\nkind = "opencode"\nmodel = "openai/gpt-6.2-sol"\nvariant = "xhigh"\nagent = "boss-plan"\ncommit = "explorer"\n')
open(dest, "w").writelines(out)
PY2
out="$(BOSS_CONFIG="$RECIPE" run_boss_state "$TMP/recipe-state" plan start "recipe plan" --project "$P_ROLE" --json)"
check_eq "roles recipe: config parses" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "roles recipe: plan runner" "plan-gpt" "$(printf '%s' "$out" | jq -r '.runner')"
# The snippet order is the documented resolution order: plan, apply, review, boss.
roles_block="$(printf '%s' "$readme" | sed -n '/^\[roles\]$/,/^$/p')"
check_order "roles doc: plan first" 'plan = "plan-gpt"' 'apply = "opencode-deepseek"' "$roles_block"
check_order "roles doc: apply before review" 'apply = "opencode-deepseek"' 'review = "review-gpt"' "$roles_block"
check_order "roles doc: review before boss" 'review = "review-gpt"' 'boss = "opencode"' "$roles_block"
for f in "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  name="$(basename "$(dirname "$f")")"
  doc="$(cat "$f")"
  check_contains "roles skill ($name): review tab" "boss review start <change>" "$doc"
  check_contains "roles skill ($name): review role" "[roles.review]" "$doc"
done
boss_doc="$(cat "$ROOT/boss/SKILL.md")"
check_contains "roles skill (boss): cheap explorer" 'cheap `[roles.boss]` runner' "$boss_doc"
check_contains "roles skill (boss): plan tab" "plan tab" "$boss_doc"
check_contains "roles skill (boss): own review tab" "independent review each get their own Herdr" "$boss_doc"
check_contains "roles skill (boss): quota caveat" "weekly quota" "$boss_doc"
check_contains "roles skill (boss): quota wording" "runtime does not detect quota itself" "$boss_doc"
check_contains "roles skill (boss): plan tab workspace" "plan-<change>\` tab in the" "$boss_doc"
check_contains "roles skill (boss): plan runner flag" "--runner <name>" "$boss_doc"
check_contains "roles skill (boss): install from merged base" "unmerged change worktree: it replaces the live runtime" "$boss_doc"
design="$(cat "$(change_artifact_path "$ROOT" boss-tab-roles design.md)")"
check_contains "roles design: plan runner" 'plan = "plan-gpt"' "$design"
check_contains "roles design: apply runner" 'apply = "opencode-deepseek"' "$design"
check_contains "roles design: review runner" 'review = "review-gpt"' "$design"
check_contains "roles design: boss runner" 'boss = "opencode"' "$design"
check_contains "roles design: plan workspace" "Plan tabs go to the Explorer's workspace" "$design"
check_contains "roles design: quota" "Claude weekly quota" "$design"
check_contains "roles design: quota wording" "does not detect quota itself" "$design"
# 8.9: the charter and pending specs name [roles], not the old selectors.
vision_doc="$(cat "$ROOT/vision/SKILL.md")"
check_contains "roles charter: plan role" "[roles]" "$vision_doc"
check_contains "roles charter: plan role name" 'plan = "plan-gpt"' "$vision_doc"
check_not_contains "roles charter: no second_review" "second_review" "$vision_doc"
check_contains "roles charter: review role" "review" "$vision_doc"
main_spec="$(cat "$ROOT/openspec/specs/vision-skill/spec.md")"
check_contains "roles main spec: review role" '`review` role in `[roles]`' "$main_spec"
check_not_contains "roles main spec: no second_review" "second_review" "$main_spec"
job_spec="$(cat "$(change_artifact_path "$ROOT" opencode-job-substrate specs/boss-jobs/spec.md)")"
check_contains "roles job spec: plan tab" "Planning runs in the plan tab" "$job_spec"
check_contains "roles job spec: roles.plan" "[roles.plan]" "$job_spec"
check_not_contains "roles job spec: no plan selector" "plan selector" "$job_spec"
tri_design="$(cat "$(change_artifact_path "$ROOT" plan-model-triangle design.md)")"
check_contains "roles triangle: roles.plan" "[roles.plan]" "$tri_design"
tri_vision_spec="$(cat "$(change_artifact_path "$ROOT" plan-model-triangle specs/vision-skill/spec.md)")"
check_contains "roles triangle spec: roles mapping" '[roles] plan = "plan-gpt"' "$tri_vision_spec"
check_not_contains "roles triangle spec: no second_review" "second_review" "$tri_vision_spec"
tri_boss_spec="$(cat "$(change_artifact_path "$ROOT" plan-model-triangle specs/boss-skill/spec.md)")"
check_contains "roles triangle boss: review vs apply" "review and the apply" "$tri_boss_spec"
job_design="$(cat "$(change_artifact_path "$ROOT" opencode-job-substrate design.md)")"
check_contains "roles job design: plan tab" "plan-<scope>" "$job_design"
check_not_contains "roles job design: no plan session id" "prints the session id" "$job_design"
# Archive simulation: the locator finds the archived design when the active
# directory is gone, so archiving does not empty the assertions.
ARCH_ROOT="$TMP/archive-root"
mkdir -p "$ARCH_ROOT/openspec/changes/archive/2026-12-13-boss-tab-roles"
printf 'archived design\n' >"$ARCH_ROOT/openspec/changes/archive/2026-12-13-boss-tab-roles/design.md"
check_eq "roles design: archived locator" "archived design" \
  "$(cat "$(change_artifact_path "$ARCH_ROOT" boss-tab-roles design.md)")"
mkdir -p "$ARCH_ROOT/openspec/changes/archive/2026-12-13-opencode-job-substrate/specs/boss-jobs"
printf 'archived job spec\n' >"$ARCH_ROOT/openspec/changes/archive/2026-12-13-opencode-job-substrate/specs/boss-jobs/spec.md"
mkdir -p "$ARCH_ROOT/openspec/changes/archive/2026-12-13-plan-model-triangle"
printf 'archived triangle\n' >"$ARCH_ROOT/openspec/changes/archive/2026-12-13-plan-model-triangle/design.md"
check_eq "roles job spec: archived locator" "archived job spec" \
  "$(cat "$(change_artifact_path "$ARCH_ROOT" opencode-job-substrate specs/boss-jobs/spec.md)")"
check_eq "roles triangle: archived locator" "archived triangle" \
  "$(cat "$(change_artifact_path "$ARCH_ROOT" plan-model-triangle design.md)")"

# 10.1/10.2/10.7: scope change and surviving wording.
check_eq "scope: settings file removed" "0" "$([ -e "$ROOT/config/claude/review-settings.json" ] && printf 1 || printf 0)"
check_not_contains "scope: installer settings step" "claude-review.settings" "$(cat "$ROOT/install.sh")"
agent_spec="$(cat "$ROOT/openspec/changes/boss-tab-roles/specs/boss-agent-tabs/spec.md")"
check_not_contains "scope: no read-only requirement" "Review tab is read-only" "$agent_spec"
check_contains "scope: apply bullet only" "apply role additionally" "$agent_spec"
design_doc="$(cat "$(change_artifact_path "$ROOT" boss-tab-roles design.md)")"
check_not_contains "scope: design no read-only goal" "read-only boundary" "$design_doc"
profile_doc="$(cat "$ROOT/config/opencode/agents/boss-review.md")"
check_not_contains "scope: review profile no permissions" "permissions:" "$profile_doc"
ci_doc="$(cat "$ROOT/.github/workflows/ci.yml")"
check_contains "ci: linux suite" "ubuntu-latest" "$ci_doc"
check_not_contains "ci: no macOS runner" "macos-latest" "$ci_doc"
triangle_spec="$(cat "$(change_artifact_path "$ROOT" plan-model-triangle specs/vision-skill/spec.md)")"
check_contains "triangle: review vs apply" "different model vendor than the apply" "$triangle_spec"
check_contains "triangle: plan is a choice" "planning choice" "$triangle_spec"
main_boss_spec="$(cat "$ROOT/openspec/specs/boss-skill/spec.md")"
check_contains "main boss spec: roles review" "[roles.review]" "$main_boss_spec"
check_not_contains "main boss spec: no second_review" "second_review" "$main_boss_spec"
readme_doc="$(cat "$ROOT/README.md")"
check_not_contains "scope: readme no review deny" "denies code edits" "$readme_doc"
check_not_contains "scope: readme no third vendor" "third vendor" "$readme_doc"
skill_doc="$(cat "$ROOT/boss/SKILL.md")"
check_not_contains "scope: skill no review deny" "denies code" "$skill_doc"
check_not_contains "scope: skill no third vendor" "third vendor" "$skill_doc"
triangle_proposal="$(cat "$(change_artifact_path "$ROOT" plan-model-triangle proposal.md)")"
check_not_contains "triangle: proposal no third vendor" "third vendor" "$triangle_proposal"
triangle_boss_spec="$(cat "$(change_artifact_path "$ROOT" plan-model-triangle specs/boss-skill/spec.md)")"
check_contains "triangle boss spec: review vs apply" "another vendor than the" "$triangle_boss_spec"
check_not_contains "triangle boss spec: no third vendor" "third vendor" "$triangle_boss_spec"

# Role agents and session profiles (boss-role-agents change).
# Config parsing, validation, resolution order, status, session profile, and
# tagged plan/review identities with untagged compatibility.
P_PROF="$TMP/project-profile"
make_git_project "$P_PROF"
for pc in prof-a prof-b prof-c prof-d prof-bullet; do
  make_change "$P_PROF" "$pc" '- [ ] 1.1 Code.'
done
make_mission "$P_PROF" prof-mission '- prof-bullet (runner: legacy-default)'
plan_commit "$P_PROF" prof-bullet >/dev/null
PCONF="$TMP/role-agents.toml"
{
  cat "$TCONF"
  cat <<'EOF'

[agents.plan.deepseek]
runner = "plan-gpt"

[agents.plan.gpt]
runner = "plan-gpt"
tag = "gpt-agent"
agent = "custom-plan"

[agents.plan.claude]
runner = "plan-claude"
tag = "opus"

[agents.apply.deepseek]
runner = "apply-deepseek"

[agents.apply.native]
runner = "opencode"

[agents.review.claude]
runner = "review-claude"

[agents.review.deepseek]
runner = "review-gpt"

[agents.review.alt]
runner = "review-gpt-alt"
tag = "second"

[profiles.deepseek]
plan = "deepseek"
apply = "deepseek"
review = "deepseek"

[profiles.claude]
plan = "claude"
apply = "native"
review = "claude"

[profiles.gpt]
plan = "gpt"
apply = "deepseek"
review = "alt"
EOF
} >"$PCONF"
PCONF_HASH="$(sha1sum "$PCONF" | cut -d' ' -f1)"

# Unknown role/agent/profile/runner are clear config errors before any tab.
PATTAB="$TMP/profile-attempt-tab.log"; : >"$PATTAB"
PCONF_BADROLE="$TMP/role-agents-badrole.toml"
{ cat "$PCONF"; printf '\n[agents.bogus.x]\nrunner = "opencode"\n'; } >"$PCONF_BADROLE"
err="$(BOSS_CONFIG="$PCONF_BADROLE" HERDR_TAB_CREATE_LOG="$PATTAB" \
  run_boss_fail_state "$TMP/prof-badrole-state" plan start "bad role" --project "$P_PROF" --json 2>&1)"
check_contains "agents: unknown role rejected" "invalid_agent_role" "$err"
check_eq "agents: unknown role creates no tab" "" "$(cat "$PATTAB")"
PCONF_BADAGENT="$TMP/role-agents-badagent.toml"
{ cat "$PCONF"; printf '\n[profiles.broken]\nplan = "missing"\n'; } >"$PCONF_BADAGENT"
err="$(BOSS_CONFIG="$PCONF_BADAGENT" HERDR_TAB_CREATE_LOG="$PATTAB" \
  run_boss_fail_state "$TMP/prof-badagent-state" plan start "bad agent" --project "$P_PROF" --profile broken --json 2>&1)"
check_contains "agents: unknown profile agent rejected" "unknown_profile_agent" "$err"
check_contains "agents: unknown profile agent names the name" "missing" "$err"
check_eq "agents: unknown profile agent creates no tab" "" "$(cat "$PATTAB")"
err="$(BOSS_CONFIG="$PCONF" HERDR_TAB_CREATE_LOG="$PATTAB" \
  run_boss_fail_state "$TMP/prof-badprofile-state" plan start "bad profile" --project "$P_PROF" --profile nope --json 2>&1)"
check_contains "agents: unknown profile rejected" "unknown_profile" "$err"
check_eq "agents: unknown profile creates no tab" "" "$(cat "$PATTAB")"
PCONF_BADRUNNER="$TMP/role-agents-badrunner.toml"
{ cat "$PCONF"; printf '\n[agents.plan.bad]\nrunner = "missing-runner"\n'; } >"$PCONF_BADRUNNER"
err="$(BOSS_CONFIG="$PCONF_BADRUNNER" HERDR_TAB_CREATE_LOG="$PATTAB" \
  run_boss_fail_state "$TMP/prof-badrunner-state" dispatch prof-bullet --project "$P_PROF" 2>&1)"
check_contains "agents: unknown agent runner rejected" "invalid_agent_runner" "$err"
check_eq "agents: unknown agent runner creates no tab" "" "$(cat "$PATTAB")"

# Resolution order: explicit --runner > bullet > profile agent > [roles] > default.
PRSTATE_A="$TMP/prof-res-a"; mkdir -p "$PRSTATE_A"
out="$(BOSS_CONFIG="$PCONF" run_boss_state "$PRSTATE_A" dispatch prof-a --project "$P_PROF" --profile claude --runner native-boss --worktree)"
check_eq "profile: explicit --runner wins over profile" "native-boss" "$(printf '%s' "$out" | jq -r '.runner')"
PRSTATE_B="$TMP/prof-res-b"; mkdir -p "$PRSTATE_B"
out="$(BOSS_CONFIG="$PCONF" run_boss_state "$PRSTATE_B" dispatch prof-b --project "$P_PROF" --profile claude --worktree)"
check_eq "profile: profile agent wins over [roles]" "opencode" "$(printf '%s' "$out" | jq -r '.runner')"
PRSTATE_C="$TMP/prof-res-c"; mkdir -p "$PRSTATE_C"
out="$(BOSS_CONFIG="$PCONF" run_boss_state "$PRSTATE_C" dispatch prof-c --project "$P_PROF" --worktree)"
check_eq "profile: [roles] without profile" "apply-deepseek" "$(printf '%s' "$out" | jq -r '.runner')"
PRSTATE_D="$TMP/prof-res-d"; mkdir -p "$PRSTATE_D"
out="$(BOSS_CONFIG="$PCONF" run_boss_state "$PRSTATE_D" mission next prof-mission --project "$P_PROF" --profile deepseek --skip-reconcile --worktree)"
check_eq "profile: bullet wins over profile" "legacy-default" "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "profile: config stays unmodified" "$PCONF_HASH" "$(sha1sum "$PCONF" | cut -d' ' -f1)"

# Status reports the active profile and resolved agent per role.
PSTATUS="$TMP/prof-status-state"; mkdir -p "$PSTATUS"
make_review_state "$PSTATUS" "$P_PROF" prof-status
out="$(BOSS_CONFIG="$PCONF" run_boss_state "$PSTATUS" status prof-status --project "$P_PROF" --profile deepseek --json)"
check_eq "profile status: profile" "deepseek" "$(printf '%s' "$out" | jq -r '.profile')"
check_eq "profile status: plan agent name" "deepseek" "$(printf '%s' "$out" | jq -r '.agents.plan.name')"
check_eq "profile status: plan runner" "plan-gpt" "$(printf '%s' "$out" | jq -r '.agents.plan.runner')"
check_eq "profile status: plan tag" "deepseek" "$(printf '%s' "$out" | jq -r '.agents.plan.tag')"
check_eq "profile status: apply runner" "apply-deepseek" "$(printf '%s' "$out" | jq -r '.agents.apply.runner')"
check_eq "profile status: review runner" "review-gpt" "$(printf '%s' "$out" | jq -r '.agents.review.runner')"
check_eq "profile status: roles map" "plan-gpt" "$(printf '%s' "$out" | jq -r '.roles.plan')"
check_eq "profile status: resolved_agents alias" "deepseek" "$(printf '%s' "$out" | jq -r '.resolved_agents.review.name')"
out="$(BOSS_CONFIG="$PCONF" run_boss_state "$PSTATUS" status prof-status --project "$P_PROF" --json)"
check_eq "profile status: no profile is null" "null" "$(printf '%s' "$out" | jq -r '.profile')"
check_eq "profile status: no profile agent is null" "null" "$(printf '%s' "$out" | jq -r '.agents.plan.name')"
check_eq "profile status: no profile uses [roles]" "plan-gpt" "$(printf '%s' "$out" | jq -r '.roles.plan')"
out="$(BOSS_CONFIG="$PCONF" run_boss_state "$PSTATUS" status prof-status --project "$P_PROF" --profile claude --json)"
check_eq "profile status claude: apply runner" "opencode" "$(printf '%s' "$out" | jq -r '.agents.apply.runner')"
check_eq "profile status claude: plan tag" "opus" "$(printf '%s' "$out" | jq -r '.agents.plan.tag')"
out="$(BOSS_CONFIG="$PCONF" run_boss_state "$PSTATUS" status --project "$P_PROF" --profile claude --json)"
check_eq "profile status aggregate: profile" "claude" "$(printf '%s' "$out" | jq -r '.profile')"
check_eq "profile status aggregate: plan runner" "plan-claude" "$(printf '%s' "$out" | jq -r '.agents.plan.runner')"
check_eq "profile status aggregate: apply entry" "plan-claude" "$(printf '%s' "$out" | jq -r '.applies[0].agents.plan.runner')"

# boss session --profile exports BOSS_PROFILE to the new tab.
PSLOG="$TMP/profile-session-tab.log"; : >"$PSLOG"
PSSTATE="$TMP/prof-session-state"; mkdir -p "$PSSTATE"
out="$(BOSS_CONFIG="$PCONF" HERDR_TAB_CREATE_LOG="$PSLOG" \
  run_boss_state "$PSSTATE" session --project "$P_PROF" --profile deepseek)"
check_eq "profile session: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "profile session: profile recorded" "deepseek" "$(printf '%s' "$out" | jq -r '.profile')"
check_eq "profile session: boss role unchanged" "native-boss" "$(printf '%s' "$out" | jq -r '.runner')"
check_contains "profile session: env exported" "--env BOSS_PROFILE=deepseek" "$(cat "$PSLOG")"

# Tagged plan identities: two planners on one scope get distinct tabs, agents
# and sidecars; explicit --runner uses the runner name as tag.
PLAB="$TMP/profile-plan-tab.log"; PLSTART="$TMP/profile-plan-start.log"
PLPROMPT="$TMP/profile-plan-prompt.log"; : >"$PLAB"; : >"$PLSTART"; : >"$PLPROMPT"
out="$(BOSS_CONFIG="$PCONF" HERDR_TAB_CREATE_LOG="$PLAB" HERDR_AGENT_START_LOG="$PLSTART" \
  HERDR_PROMPT_LOG="$PLPROMPT" \
  run_boss_state "$TMP/prof-plan-state" plan start "shared scope" --project "$P_PROF" --profile deepseek --json)"
check_eq "tagged plan: tag" "deepseek" "$(printf '%s' "$out" | jq -r '.tag')"
check_eq "tagged plan: agent" "plan-deepseek--shared-scope" "$(printf '%s' "$out" | jq -r '.agent')"
check_eq "tagged plan: tab label" "plan-deepseek--shared-scope" "$(printf '%s' "$out" | jq -r '.tab_label')"
PLAN_SIDE_1="$(printf '%s' "$out" | jq -r '.sidecar')"
check_eq "tagged plan: sidecar exists" "1" "$([ -f "$PLAN_SIDE_1" ] && printf 1 || printf 0)"
check_eq "tagged plan: sidecar tag" "deepseek" "$(jq -r '.tag' "$PLAN_SIDE_1")"
check_contains "tagged plan: tab create label" "--label plan-deepseek--shared-scope" "$(cat "$PLAB")"
: >"$PLAB"; : >"$PLSTART"; : >"$PLPROMPT"
out="$(BOSS_CONFIG="$PCONF" HERDR_TAB_CREATE_LOG="$PLAB" HERDR_AGENT_START_LOG="$PLSTART" \
  HERDR_PROMPT_LOG="$PLPROMPT" \
  run_boss_state "$TMP/prof-plan-state" plan start "shared scope" --project "$P_PROF" --profile gpt --json)"
check_eq "tagged plan second: tag" "gpt-agent" "$(printf '%s' "$out" | jq -r '.tag')"
check_eq "tagged plan second: agent" "plan-gpt-agent--shared-scope" "$(printf '%s' "$out" | jq -r '.agent')"
check_eq "tagged plan second: tab label" "plan-gpt-agent--shared-scope" "$(printf '%s' "$out" | jq -r '.tab_label')"
check_contains "tagged plan second: agent override" "--agent custom-plan" "$(cat "$PLSTART")"
PLAN_SIDE_2="$(printf '%s' "$out" | jq -r '.sidecar')"
check_eq "tagged plan second: distinct sidecar" "1" "$([ "$PLAN_SIDE_1" != "$PLAN_SIDE_2" ] && [ -f "$PLAN_SIDE_2" ] && printf 1 || printf 0)"
: >"$PLAB"; : >"$PLSTART"; : >"$PLPROMPT"
out="$(BOSS_CONFIG="$PCONF" HERDR_TAB_CREATE_LOG="$PLAB" HERDR_AGENT_START_LOG="$PLSTART" \
  HERDR_PROMPT_LOG="$PLPROMPT" \
  run_boss_state "$TMP/prof-plan-state" plan start "shared scope" --project "$P_PROF" --runner plan-claude --json)"
check_eq "tagged plan explicit: tag is runner name" "plan-claude" "$(printf '%s' "$out" | jq -r '.tag')"
check_contains "tagged plan explicit: distinct label" "--label plan-plan-claude--shared-scope" "$(cat "$PLAB")"
: >"$PLAB"; : >"$PLSTART"
out="$(BOSS_CONFIG="$PCONF" HERDR_TAB_CREATE_LOG="$PLAB" HERDR_AGENT_START_LOG="$PLSTART" \
  run_boss_state "$TMP/prof-plan-state" plan start "plain scope" --project "$P_PROF" --json)"
check_eq "untagged plan: tag null" "null" "$(printf '%s' "$out" | jq -r '.tag')"
check_eq "untagged plan: old agent name" "plan-plain-scope" "$(printf '%s' "$out" | jq -r '.agent')"
check_eq "untagged plan: old tab label" "plan-plain-scope" "$(printf '%s' "$out" | jq -r '.tab_label')"
check_contains "untagged plan: old label used" "--label plan-plain-scope" "$(cat "$PLAB")"

# Tagged review identities: two reviewers of one change keep separate tabs,
# sidecars, wakes and report files; untagged starts keep the old paths.
PRTAG="$TMP/prof-review-state"; mkdir -p "$PRTAG"
make_review_state "$PRTAG" "$P_PROF" tag-change
PRAPPLY="$PRTAG/applies/$(run_lib sha1_hex "$P_PROF")-tag-change.json"
jq '. + {model:{status:"confirmed",declared:"deepseek/deepseek-flash",confirmed:"deepseek/deepseek-flash",provider:"deepseek"}}' "$PRAPPLY" >"$PRAPPLY.tmp" && mv "$PRAPPLY.tmp" "$PRAPPLY"
PRSHA="$(git -C "$P_PROF" rev-parse HEAD)"
RTAB1="$TMP/prof-review-tab1.log"; RSTART1="$TMP/prof-review-start1.log"; RPROMPT1="$TMP/prof-review-prompt1.log"
: >"$RTAB1"; : >"$RSTART1"; : >"$RPROMPT1"
out="$(BOSS_CONFIG="$PCONF" HERDR_TAB_CREATE_LOG="$RTAB1" HERDR_AGENT_START_LOG="$RSTART1" \
  HERDR_PROMPT_LOG="$RPROMPT1" HERDR_AGENT_SESSION_ID=ses-prof-claude \
  HERDR_LIVE_PANES=pane-review-claude--tag-change \
  run_boss_state "$PRTAG" review start tag-change --project "$P_PROF" --profile claude --json)"
check_eq "tagged review claude: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "tagged review claude: tag" "claude" "$(printf '%s' "$out" | jq -r '.tag')"
check_eq "tagged review claude: runner" "review-claude" "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "tagged review claude: agent" "review-claude--tag-change" "$(printf '%s' "$out" | jq -r '.agent')"
check_eq "tagged review claude: tab label" "review-claude--tag-change" "$(printf '%s' "$out" | jq -r '.tab_label')"
check_eq "tagged review claude: report file" "reviews/${PRSHA}-independent-claude.json" "$(printf '%s' "$out" | jq -r '.review_file')"
check_eq "tagged review claude: report md" "reviews/${PRSHA}-independent-claude.md" "$(printf '%s' "$out" | jq -r '.review_md')"
RSIDE_CLAUDE="$(printf '%s' "$out" | jq -r '.sidecar')"
check_eq "tagged review claude: sidecar tag" "claude" "$(jq -r '.tag' "$RSIDE_CLAUDE")"
check_contains "tagged review claude: prompt names tagged files" "reviews/${PRSHA}-independent-claude.md" "$(cat "$RPROMPT1")"
check_contains "tagged review claude: tab label" "--label review-claude--tag-change" "$(cat "$RTAB1")"
RTAB2="$TMP/prof-review-tab2.log"; RSTART2="$TMP/prof-review-start2.log"; RPROMPT2="$TMP/prof-review-prompt2.log"
: >"$RTAB2"; : >"$RSTART2"; : >"$RPROMPT2"
out="$(BOSS_CONFIG="$PCONF" HERDR_TAB_CREATE_LOG="$RTAB2" HERDR_AGENT_START_LOG="$RSTART2" \
  HERDR_PROMPT_LOG="$RPROMPT2" HERDR_AGENT_SESSION_ID=ses-prof-deepseek \
  HERDR_LIVE_PANES=pane-review-deepseek--tag-change \
  run_boss_state "$PRTAG" review start tag-change --project "$P_PROF" --profile deepseek --json)"
check_eq "tagged review deepseek: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "tagged review deepseek: tag" "deepseek" "$(printf '%s' "$out" | jq -r '.tag')"
check_eq "tagged review deepseek: runner" "review-gpt" "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "tagged review deepseek: agent" "review-deepseek--tag-change" "$(printf '%s' "$out" | jq -r '.agent')"
check_eq "tagged review deepseek: distinct report file" "reviews/${PRSHA}-independent-deepseek.json" "$(printf '%s' "$out" | jq -r '.review_file')"
RSIDE_DEEPSEEK="$(printf '%s' "$out" | jq -r '.sidecar')"
check_eq "tagged review deepseek: distinct sidecar" "1" "$([ "$RSIDE_CLAUDE" != "$RSIDE_DEEPSEEK" ] && [ -f "$RSIDE_DEEPSEEK" ] && printf 1 || printf 0)"
check_contains "tagged review deepseek: prompt names tagged files" "reviews/${PRSHA}-independent-deepseek.json" "$(cat "$RPROMPT2")"
check_contains "tagged review deepseek: tab label" "--label review-deepseek--tag-change" "$(cat "$RTAB2")"
# Each reviewer wakes only its own pane on reuse.
PRBOTH="[{\"name\":\"review-claude--tag-change\",\"pane_id\":\"pane-review-claude--tag-change\",\"tab_id\":\"tab-review-claude--tag-change\",\"workspace_id\":\"ws-1\",\"cwd\":\"$P_PROF\",\"agent_session\":{\"value\":\"ses-prof-claude\"}},{\"name\":\"review-deepseek--tag-change\",\"pane_id\":\"pane-review-deepseek--tag-change\",\"tab_id\":\"tab-review-deepseek--tag-change\",\"workspace_id\":\"ws-1\",\"cwd\":\"$P_PROF\",\"agent_session\":{\"value\":\"ses-prof-deepseek\"}}]"
: >"$RPROMPT1"
out="$(BOSS_CONFIG="$PCONF" HERDR_AGENTS_JSON="$PRBOTH" HERDR_LIVE_PANES="pane-review-claude--tag-change pane-review-deepseek--tag-change" \
  HERDR_PROMPT_LOG="$RPROMPT1" run_boss_state "$PRTAG" review start tag-change --project "$P_PROF" --profile claude --json)"
check_eq "tagged review reuse claude: status" "reused" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "tagged review reuse claude: pane" "pane-review-claude--tag-change" "$(printf '%s' "$out" | jq -r '.pane_id')"
check_contains "tagged review reuse claude: wakes claude pane" "pane-review-claude--tag-change" "$(cat "$RPROMPT1")"
check_not_contains "tagged review reuse claude: not deepseek pane" "pane-review-deepseek--tag-change" "$(cat "$RPROMPT1")"
: >"$RPROMPT2"
out="$(BOSS_CONFIG="$PCONF" HERDR_AGENTS_JSON="$PRBOTH" HERDR_LIVE_PANES="pane-review-claude--tag-change pane-review-deepseek--tag-change" \
  HERDR_PROMPT_LOG="$RPROMPT2" run_boss_state "$PRTAG" review start tag-change --project "$P_PROF" --profile deepseek --json)"
check_eq "tagged review reuse deepseek: status" "reused" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "tagged review reuse deepseek: pane" "pane-review-deepseek--tag-change" "$(printf '%s' "$out" | jq -r '.pane_id')"
check_contains "tagged review reuse deepseek: wakes deepseek pane" "pane-review-deepseek--tag-change" "$(cat "$RPROMPT2")"
check_not_contains "tagged review reuse deepseek: not claude pane" "pane-review-claude--tag-change" "$(cat "$RPROMPT2")"
# Untagged review keeps the old agent name, tab label, sidecar and report path.
PRUN="$TMP/prof-review-untagged-state"; mkdir -p "$PRUN"
make_review_state "$PRUN" "$P_PROF" plain-review
PRUNAPPLY="$PRUN/applies/$(run_lib sha1_hex "$P_PROF")-plain-review.json"
jq '. + {model:{status:"confirmed",declared:"deepseek/deepseek-flash",confirmed:"deepseek/deepseek-flash",provider:"deepseek"}}' "$PRUNAPPLY" >"$PRUNAPPLY.tmp" && mv "$PRUNAPPLY.tmp" "$PRUNAPPLY"
RUTAB="$TMP/prof-review-untagged-tab.log"; RUPROMPT="$TMP/prof-review-untagged-prompt.log"
: >"$RUTAB"; : >"$RUPROMPT"
out="$(BOSS_CONFIG="$PCONF" HERDR_TAB_CREATE_LOG="$RUTAB" HERDR_PROMPT_LOG="$RUPROMPT" \
  HERDR_AGENT_SESSION_ID=ses-prof-plain HERDR_LIVE_PANES=pane-review-plain-review \
  run_boss_state "$PRUN" review start plain-review --project "$P_PROF" --json)"
check_eq "untagged review: tag null" "null" "$(printf '%s' "$out" | jq -r '.tag')"
check_eq "untagged review: old agent name" "review-plain-review" "$(printf '%s' "$out" | jq -r '.agent')"
check_eq "untagged review: old report file" "reviews/${PRSHA}-independent.json" "$(printf '%s' "$out" | jq -r '.review_file')"
check_eq "untagged review: old report md" "reviews/${PRSHA}-independent.md" "$(printf '%s' "$out" | jq -r '.review_md')"
check_eq "untagged review: old sidecar path" "$PRUN/reviews/$(run_lib sha1_hex "$P_PROF")-plain-review.json" "$(printf '%s' "$out" | jq -r '.sidecar')"
check_eq "untagged review: old sidecar exists" "1" "$([ -f "$(printf '%s' "$out" | jq -r '.sidecar')" ] && printf 1 || printf 0)"
check_contains "untagged review: prompt names old file" "reviews/${PRSHA}-independent.md" "$(cat "$RUPROMPT")"
# Cleanup handles each tagged and untagged reviewer sidecar independently; a
# partial close failure removes only the closed sidecar and keeps the unclosed
# one, and a retry finishes the remaining one.
CLOSE_ALL="$TMP/prof-close-all.log"; : >"$CLOSE_ALL"
CLOSE_ST="$TMP/prof-close-state"; mkdir -p "$CLOSE_ST/reviews"
MR_HASH="$(run_lib sha1_hex "$P_PROF")"
MR_UNTAGGED="$CLOSE_ST/reviews/$MR_HASH-multi-review.json"
MR_TAGGED="$CLOSE_ST/reviews/$MR_HASH-multi-review--deepseek.json"
jq -n --arg p "$P_PROF" '{change:"multi-review",project:$p,tab_id:"tab-r1",agent:"review-multi-review"}' \
  >"$MR_UNTAGGED"
jq -n --arg p "$P_PROF" '{change:"multi-review",project:$p,tab_id:"tab-r2",agent:"review-deepseek--multi-review",tag:"deepseek"}' \
  >"$MR_TAGGED"
MR_TABS='[{"tab_id":"tab-r1","label":"review-multi-review","workspace_id":"ws-1"},{"tab_id":"tab-r2","label":"review-deepseek--multi-review","workspace_id":"ws-1"}]'
rc=0
closed="$(HERDR_PANE_ID='' HERDR_TABS_JSON="$MR_TABS" HERDR_CLOSE_FAIL_TABS=tab-r2 \
  HERDR_TAB_CLOSE_LOG="$CLOSE_ALL" BOSS_CONFIG="$PCONF" \
  run_lib_state "$CLOSE_ST" herdr_close_review_tab "$P_PROF" multi-review 2>/dev/null)" || rc=$?
check_eq "5.2 partial close: rc" "1" "$rc"
check_eq "5.2 partial close: only closed tab reported" "tab-r1" "$closed"
check_contains "5.2 partial close: closed tab attempted" "tab-r1" "$(cat "$CLOSE_ALL")"
check_eq "5.2 partial close: closed sidecar removed" "0" "$([ -f "$MR_UNTAGGED" ] && printf 1 || printf 0)"
check_eq "5.2 partial close: unclosed sidecar kept" "1" "$([ -f "$MR_TAGGED" ] && printf 1 || printf 0)"
CLOSE_RETRY="$TMP/prof-close-retry.log"; : >"$CLOSE_RETRY"
closed="$(HERDR_PANE_ID='' HERDR_TABS_JSON="$MR_TABS" HERDR_TAB_CLOSE_LOG="$CLOSE_RETRY" BOSS_CONFIG="$PCONF" \
  run_lib_state "$CLOSE_ST" herdr_close_review_tab "$P_PROF" multi-review 2>/dev/null)"
check_eq "5.2 partial close retry: remaining tab closed" "tab-r2" "$closed"
check_eq "5.2 partial close retry: all sidecars removed" "0" "$(find "$CLOSE_ST/reviews" -name '*.json' | wc -l | tr -d ' ')"

# Documentation: README and both skills describe named agents, profiles and the
# self-contained DeepSeek-only example; the published TOML blocks pass
# model_config_validate, not only tomllib.
readme_prof="$(cat "$ROOT/README.md")"
check_contains "profiles doc: README example" "[profiles.deepseek]" "$readme_prof"
check_contains "profiles doc: README named agents" "[agents.plan.deepseek]" "$readme_prof"
check_contains "profiles doc: README session profile" "boss session --profile" "$readme_prof"
check_contains "profiles doc: README BOSS_PROFILE" "BOSS_PROFILE" "$readme_prof"
check_contains "profiles doc: README shared config" "never edit global" "$readme_prof"
check_contains "profiles doc: README plan separator" "plan-<tag>--<scope>" "$readme_prof"
check_contains "profiles doc: README review separator" "review-<tag>--<change>" "$readme_prof"
check_contains "profiles doc: README review rule" "OpenCode review must use the \`boss-review\` profile" "$readme_prof"
check_contains "profiles doc: README review error" "review_agent_invalid" "$readme_prof"
check_contains "profiles doc: README profile conflict" "profile_runner_conflict" "$readme_prof"
check_contains "profiles doc: README aggregate object" "top-level object" "$readme_prof"
for f in "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  name="$(basename "$(dirname "$f")")"
  doc="$(cat "$f")"
  check_contains "profiles doc ($name): named agents" "Named agents and session profiles" "$doc"
  check_contains "profiles doc ($name): profile flag" "--profile <name>" "$doc"
  check_contains "profiles doc ($name): BOSS_PROFILE" "BOSS_PROFILE" "$doc"
  check_contains "profiles doc ($name): shared config not edited" "must not be edited" "$doc"
  check_contains "profiles doc ($name): multiple reviewers" "Several planners or reviewers" "$doc"
  check_contains "profiles doc ($name): tagged report" "reviews/<sha>-independent-<tag>.json" "$doc"
  check_contains "profiles doc ($name): deepseek profile" "[profiles.deepseek]" "$doc"
  check_contains "profiles doc ($name): plan separator" "plan-<tag>--<scope>" "$doc"
  check_contains "profiles doc ($name): review separator" "review-<tag>--<change>" "$doc"
  check_contains "profiles doc ($name): review rule" "OpenCode review must use the" "$doc"
  check_contains "profiles doc ($name): review error" "review_agent_invalid" "$doc"
  check_contains "profiles doc ($name): profile conflict" "profile_runner_conflict" "$doc"
done
for src in "$ROOT/README.md" "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  case "$src" in
    "$ROOT/README.md") name="README" ;;
    *) name="$(basename "$(dirname "$src")")" ;;
  esac
  DOCBLOCK="$TMP/profile-doc-$name.toml"
  if python3 - "$src" "$DOCBLOCK" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
blocks = re.findall(r"```toml\n(.*?)```", text, re.S)
match = [b for b in blocks if "[profiles.deepseek]" in b]
if not match:
    sys.exit("no profile toml block")
open(sys.argv[2], "w", encoding="utf-8").write(match[0])
PY
  then ok; else bad "profiles doc ($name): no profile toml block"; continue; fi
  if python3 - "$DOCBLOCK" <<'PY'
import sys, tomllib
data = tomllib.load(open(sys.argv[1], "rb"))
assert data["profiles"]["deepseek"]["plan"] == "deepseek"
assert data["profiles"]["deepseek"]["review"] == "deepseek"
assert data["profiles"]["deepseek"]["apply"] == "deepseek"
assert data["agents"]["plan"]["deepseek"]["runner"]
PY
  then ok; else bad "profiles doc ($name): snippet does not parse"; fi
  cfg_json="$(BOSS_CONFIG="$DOCBLOCK" run_boss config-json 2>/dev/null)"
  err="$(BOSS_CONFIG="$DOCBLOCK" run_lib model_config_validate "$cfg_json" 2>&1)"
  check_eq "profiles doc ($name): block passes model_config_validate" "" "$err"
done

# 4.1 Profile/config validation before claims, journals, state or early returns.
P_R41="$TMP/project-role-41"
make_git_project "$P_R41"
for rc in p41-disp p41-disp2 p41-ret p41-res p41-next p41-next2 \
          p41-plan p41-rev p41-rev2 p41-over-plan p41-over-rev \
          p42-open-apply p42-claude-apply p42-plan p42-review p42-review-bad; do
  make_change "$P_R41" "$rc" '- [ ] 1.1 Code.'
  plan_commit "$P_R41" "$rc" >/dev/null
done
make_mission "$P_R41" m41-next "- p41-next"
make_mission "$P_R41" m41-next2 "- p41-next2"
make_change "$P_R41" p41-done '- [x] 1.1 Code.'
make_mission "$P_R41" m41-done "- p41-done"
plan_commit "$P_R41" p41-done >/dev/null

R41_DISP="$TMP/r41-dispatch-state"; mkdir -p "$R41_DISP"
R41_RENAME="$TMP/r41-rename.log"; R41_TAB="$TMP/r41-tab.log"
: >"$R41_RENAME"; : >"$R41_TAB"
err="$(BOSS_CONFIG="$PCONF" HERDR_RENAME_LOG="$R41_RENAME" HERDR_TAB_CREATE_LOG="$R41_TAB" \
  run_boss_fail_state "$R41_DISP" dispatch p41-disp --project "$P_R41" --profile nope --worktree 2>&1)"
check_contains "4.1 dispatch unknown profile" "unknown_profile" "$err"
check_eq "4.1 dispatch unknown profile no claim" "0" \
  "$([ -e "$R41_DISP/bosses/ws-1.json" ] && printf 1 || printf 0)"
check_eq "4.1 dispatch unknown profile no rename" "" "$(cat "$R41_RENAME")"
check_eq "4.1 dispatch unknown profile no tab" "" "$(cat "$R41_TAB")"
err="$(BOSS_CONFIG="$PCONF" BOSS_TEST_PROFILE=nope HERDR_RENAME_LOG="$R41_RENAME" \
  HERDR_TAB_CREATE_LOG="$R41_TAB" \
  run_boss_fail_state "$R41_DISP" dispatch p41-disp --project "$P_R41" --worktree 2>&1)"
check_contains "4.1 dispatch env unknown profile" "unknown_profile" "$err"
check_eq "4.1 dispatch env unknown profile no claim" "0" \
  "$([ -e "$R41_DISP/bosses/ws-1.json" ] && printf 1 || printf 0)"
err="$(BOSS_CONFIG="$PCONF_BADRUNNER" HERDR_RENAME_LOG="$R41_RENAME" \
  HERDR_TAB_CREATE_LOG="$R41_TAB" \
  run_boss_fail_state "$R41_DISP" dispatch p41-disp --project "$P_R41" --worktree 2>&1)"
check_contains "4.1 config invalid runner before claim" "invalid_agent_runner" "$err"
check_eq "4.1 config invalid runner no claim" "0" \
  "$([ -e "$R41_DISP/bosses/ws-1.json" ] && printf 1 || printf 0)"

R41_RET="$TMP/r41-retrigger-state"; mkdir -p "$R41_RET/applies"
R41_RET_FILE="$R41_RET/applies/$(run_lib sha1_hex "$P_R41")-p41-ret.json"
jq -n --arg p "$P_R41" '{change:"p41-ret",project:$p,workspace_id:"ws-1",
  runner:"apply-deepseek",kind:"opencode",agent:"apply-p41-ret",pane_id:"p-r41-ret",
  tab_id:"t-r41-ret",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",
  waiter_pid:null,apply_cmd:"/opsx-apply p41-ret",yield:"y",lessons:"",
  interrupted:true,interrupted_at:"2026-01-01T00:00:00+0000"}' >"$R41_RET_FILE"
R41_RET_HASH="$(sha1sum "$R41_RET_FILE" | cut -d' ' -f1)"
R41_RET_EV="$R41_RET/cycles/$(run_lib sha1_hex "$P_R41")-p41-ret.events.jsonl"
: >"$R41_RENAME"
err="$(BOSS_CONFIG="$PCONF" HERDR_RENAME_LOG="$R41_RENAME" \
  run_boss_fail_state "$R41_RET" retrigger p41-ret --project "$P_R41" --profile nope 2>&1)"
check_contains "4.1 retrigger unknown profile" "unknown_profile" "$err"
check_eq "4.1 retrigger unknown profile state unchanged" "$R41_RET_HASH" \
  "$(sha1sum "$R41_RET_FILE" | cut -d' ' -f1)"
check_eq "4.1 retrigger unknown profile no event" "0" \
  "$([ -e "$R41_RET_EV" ] && printf 1 || printf 0)"
check_eq "4.1 retrigger unknown profile no claim" "0" \
  "$([ -e "$R41_RET/bosses/ws-1.json" ] && printf 1 || printf 0)"
check_eq "4.1 retrigger unknown profile no rename" "" "$(cat "$R41_RENAME")"
err="$(BOSS_CONFIG="$PCONF" HERDR_RENAME_LOG="$R41_RENAME" \
  run_boss_fail_state "$R41_RET" retrigger p41-ret --project "$P_R41" --profile claude 2>&1)"
check_contains "4.1 retrigger profile conflict" "profile_runner_conflict" "$err"
check_contains "4.1 retrigger profile conflict names recorded runner" "apply-deepseek" "$err"
check_eq "4.1 retrigger profile conflict state unchanged" "$R41_RET_HASH" \
  "$(sha1sum "$R41_RET_FILE" | cut -d' ' -f1)"
check_eq "4.1 retrigger profile conflict no event" "0" \
  "$([ -e "$R41_RET_EV" ] && printf 1 || printf 0)"
check_eq "4.1 retrigger profile conflict no claim" "0" \
  "$([ -e "$R41_RET/bosses/ws-1.json" ] && printf 1 || printf 0)"
check_eq "4.1 retrigger profile conflict no rename" "" "$(cat "$R41_RENAME")"
R41_PROMPT="$TMP/r41-retrigger-prompt.log"; : >"$R41_PROMPT"
out="$(BOSS_CONFIG="$PCONF" HERDR_LIVE_PANES=p-r41-ret HERDR_PROMPT_LOG="$R41_PROMPT" \
  run_boss_state "$R41_RET" retrigger p41-ret --project "$P_R41" --profile deepseek)"
check_eq "4.1 retrigger same-runner profile accepted" "retriggered" \
  "$(printf '%s' "$out" | jq -r '.status')"
check_eq "4.1 retrigger same-runner clears interrupted" "false" \
  "$(jq -r '.interrupted // false' "$R41_RET_FILE")"
err="$(BOSS_CONFIG="$PCONF" run_boss_fail_state "$R41_RET" retrigger 2>&1)"
check_contains "4.1 retrigger usage names --profile" "--profile <name>" "$err"

R41_RES="$TMP/r41-resume-state"; mkdir -p "$R41_RES/applies"
R41_RES_FILE="$R41_RES/applies/$(run_lib sha1_hex "$P_R41")-p41-res.json"
jq -n --arg p "$P_R41" '{change:"p41-res",project:$p,workspace_id:"ws-1",
  runner:"apply-deepseek",kind:"opencode",agent:"apply-p41-res",pane_id:"p-r41-res",
  tab_id:"t-r41-res",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",
  waiter_pid:null,parked:true,parked_at:"2026-01-01T00:00:00+0000",
  apply_cmd:"/opsx:apply p41-res"}' >"$R41_RES_FILE"
R41_RES_HASH="$(sha1sum "$R41_RES_FILE" | cut -d' ' -f1)"
R41_RES_EV="$R41_RES/cycles/$(run_lib sha1_hex "$P_R41")-p41-res.events.jsonl"
R41_JOURNAL="$P_R41/openspec/journal.md"
: >"$R41_RENAME"
err="$(BOSS_CONFIG="$PCONF" HERDR_RENAME_LOG="$R41_RENAME" \
  run_boss_fail_state "$R41_RES" resume p41-res --project "$P_R41" --profile nope 2>&1)"
check_contains "4.1 resume unknown profile" "unknown_profile" "$err"
check_eq "4.1 resume unknown profile state unchanged" "$R41_RES_HASH" \
  "$(sha1sum "$R41_RES_FILE" | cut -d' ' -f1)"
check_eq "4.1 resume unknown profile no event" "0" \
  "$([ -e "$R41_RES_EV" ] && printf 1 || printf 0)"
check_eq "4.1 resume unknown profile no journal" "0" \
  "$([ -e "$R41_JOURNAL" ] && printf 1 || printf 0)"
check_eq "4.1 resume unknown profile no claim" "0" \
  "$([ -e "$R41_RES/bosses/ws-1.json" ] && printf 1 || printf 0)"
check_eq "4.1 resume unknown profile no rename" "" "$(cat "$R41_RENAME")"
err="$(BOSS_CONFIG="$PCONF" HERDR_RENAME_LOG="$R41_RENAME" \
  run_boss_fail_state "$R41_RES" resume p41-res --project "$P_R41" --profile claude 2>&1)"
check_contains "4.1 resume profile conflict" "profile_runner_conflict" "$err"
check_eq "4.1 resume profile conflict state unchanged" "$R41_RES_HASH" \
  "$(sha1sum "$R41_RES_FILE" | cut -d' ' -f1)"
check_eq "4.1 resume profile conflict no event" "0" \
  "$([ -e "$R41_RES_EV" ] && printf 1 || printf 0)"
check_eq "4.1 resume profile conflict no journal" "0" \
  "$([ -e "$R41_JOURNAL" ] && printf 1 || printf 0)"
check_eq "4.1 resume profile conflict no claim" "0" \
  "$([ -e "$R41_RES/bosses/ws-1.json" ] && printf 1 || printf 0)"
out="$(BOSS_CONFIG="$PCONF" HERDR_LIVE_PANES=p-r41-res \
  run_boss_state "$R41_RES" resume p41-res --project "$P_R41" --profile deepseek)"
check_eq "4.1 resume same-runner profile accepted" "resumed" \
  "$(printf '%s' "$out" | jq -r '.status')"
check_eq "4.1 resume same-runner live started false" "false" \
  "$(printf '%s' "$out" | jq -r '.started')"
# The successful resume wrote the project journal; clear it so later worktree
# dispatch fixtures in P_R41 start from a clean base checkout.
rm -f "$R41_JOURNAL"
err="$(BOSS_CONFIG="$PCONF" run_boss_fail_state "$R41_RES" resume 2>&1)"
check_contains "4.1 resume usage names --profile" "--profile <name>" "$err"

R41_MDONE="$TMP/r41-mission-done-state"; mkdir -p "$R41_MDONE/cycles"
P_R41_HASH="$(run_lib sha1_hex "$P_R41")"
printf '{"event":"finish","change":"p41-done"}\n' \
  >"$R41_MDONE/cycles/$P_R41_HASH-p41-done.events.jsonl"
: >"$R41_RENAME"
err="$(BOSS_CONFIG="$PCONF" HERDR_RENAME_LOG="$R41_RENAME" \
  run_boss_fail_state "$R41_MDONE" mission next m41-done --project "$P_R41" --profile nope 2>&1)"
check_contains "4.1 mission next unknown profile before early return" "unknown_profile" "$err"
check_not_contains "4.1 mission next unknown profile not mission_complete" "mission_complete" "$err"
check_eq "4.1 mission next unknown profile no claim" "0" \
  "$([ -e "$R41_MDONE/bosses/ws-1.json" ] && printf 1 || printf 0)"
R41_MNEXT="$TMP/r41-mission-next-state"; mkdir -p "$R41_MNEXT"
R41_MTAB="$TMP/r41-mission-tab.log"; : >"$R41_MTAB"
err="$(BOSS_CONFIG="$PCONF" HERDR_RENAME_LOG="$R41_RENAME" \
  HERDR_TAB_CREATE_LOG="$R41_MTAB" \
  run_boss_fail_state "$R41_MNEXT" mission next m41-next --project "$P_R41" \
  --profile nope --skip-reconcile --worktree 2>&1)"
check_contains "4.1 mission next unknown profile target" "unknown_profile" "$err"
check_eq "4.1 mission next unknown profile no claim" "0" \
  "$([ -e "$R41_MNEXT/bosses/ws-1.json" ] && printf 1 || printf 0)"
check_eq "4.1 mission next unknown profile no tab" "" "$(cat "$R41_MTAB")"
check_eq "4.1 mission next unknown profile no apply state" "0" \
  "$([ -d "$R41_MNEXT/applies" ] && find "$R41_MNEXT/applies" -name '*.json' | wc -l | tr -d ' ' || printf 0)"

R41_DISP_OV="$TMP/r41-dispatch-override-state"; mkdir -p "$R41_DISP_OV/applies"
R41_DISP_OV_FILE="$R41_DISP_OV/applies/$P_R41_HASH-p41-disp2.json"
jq -n --arg p "$P_R41" '{change:"p41-disp2",project:$p,workspace_id:"ws-1",
  runner:"apply-deepseek",agent:"apply-p41-disp2",pane_id:null,tab_id:null,
  waiter_pid:null,merge_state:"none",merged:false,merge_test:"not_run"}' \
  >"$R41_DISP_OV_FILE"
out="$(BOSS_CONFIG="$PCONF" run_boss_state "$R41_DISP_OV" dispatch p41-disp2 \
  --project "$P_R41" --profile claude --worktree)"
check_eq "4.1 dispatch profile overrides recorded runner" "opencode" \
  "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "4.1 dispatch state records profile runner" "opencode" \
  "$(jq -r '.runner' "$R41_DISP_OV_FILE")"

# 4.2 Agent overrides work for apply, Claude and review; the OpenCode review
# profile rule is explicit and still enforced.
P42CONF="$TMP/role-agent-overrides.toml"
{
  cat "$PCONF"
  cat <<'EOF'

[agents.apply.open-override]
runner = "opencode"
tag = "open-override"
agent = "custom-apply"

[agents.apply.claude-override]
runner = "plan-claude"
tag = "claude-apply"
agent = "custom-claude-apply"

[agents.plan.claude-override]
runner = "plan-claude"
tag = "claude-plan"
agent = "custom-claude-plan"

[agents.review.claude-override]
runner = "review-claude"
tag = "claude-review"
agent = "custom-claude-review"

[agents.review.open-bad]
runner = "review-gpt"
tag = "open-bad"
agent = "custom-review-bad"

[profiles.overrides-open]
plan = "claude-override"
apply = "open-override"
review = "claude-override"

[profiles.overrides-claude]
plan = "claude-override"
apply = "claude-override"
review = "claude-override"

[profiles.overrides-open-bad]
plan = "claude-override"
apply = "open-override"
review = "open-bad"
EOF
} >"$P42CONF"

P42_OPEN_ST="$TMP/p42-open-apply-state"; mkdir -p "$P42_OPEN_ST"
P42_OPEN_LOG="$TMP/p42-open-apply-start.log"; : >"$P42_OPEN_LOG"
out="$(BOSS_CONFIG="$P42CONF" HERDR_AGENT_START_LOG="$P42_OPEN_LOG" \
  run_boss_state "$P42_OPEN_ST" dispatch p42-open-apply --project "$P_R41" \
  --profile overrides-open --worktree)"
check_eq "4.2 apply opencode override runner" "opencode" "$(printf '%s' "$out" | jq -r '.runner')"
check_contains "4.2 apply opencode override --agent" "--agent custom-apply" "$(cat "$P42_OPEN_LOG")"

P42_CLAUDE_ST="$TMP/p42-claude-apply-state"; mkdir -p "$P42_CLAUDE_ST"
P42_CLAUDE_LOG="$TMP/p42-claude-apply-start.log"; : >"$P42_CLAUDE_LOG"
out="$(BOSS_CONFIG="$P42CONF" HERDR_AGENT_START_LOG="$P42_CLAUDE_LOG" \
  run_boss_state "$P42_CLAUDE_ST" dispatch p42-claude-apply --project "$P_R41" \
  --profile overrides-claude --worktree)"
check_eq "4.2 apply claude override runner" "plan-claude" "$(printf '%s' "$out" | jq -r '.runner')"
check_contains "4.2 apply claude override --agent" "--agent custom-claude-apply" "$(cat "$P42_CLAUDE_LOG")"
check_contains "4.2 apply claude override model" "--model opus" "$(cat "$P42_CLAUDE_LOG")"

P42_PLAN_ST="$TMP/p42-plan-state"; mkdir -p "$P42_PLAN_ST"
P42_PLAN_TAB="$TMP/p42-plan-tab.log"; P42_PLAN_LOG="$TMP/p42-plan-start.log"
P42_PLAN_PROMPT="$TMP/p42-plan-prompt.log"
: >"$P42_PLAN_TAB"; : >"$P42_PLAN_LOG"; : >"$P42_PLAN_PROMPT"
out="$(BOSS_CONFIG="$P42CONF" HERDR_TAB_CREATE_LOG="$P42_PLAN_TAB" \
  HERDR_AGENT_START_LOG="$P42_PLAN_LOG" HERDR_PROMPT_LOG="$P42_PLAN_PROMPT" \
  run_boss_state "$P42_PLAN_ST" plan start "ov" --project "$P_R41" \
  --profile overrides-claude --json)"
check_eq "4.2 plan claude override status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "4.2 plan claude override runner" "plan-claude" "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "4.2 plan claude override agent" "plan-claude-plan--ov" "$(printf '%s' "$out" | jq -r '.agent')"
check_contains "4.2 plan claude override --agent" "--agent custom-claude-plan" "$(cat "$P42_PLAN_LOG")"
check_contains "4.2 plan claude override colon spelling" "/opsx:explore ov" "$(cat "$P42_PLAN_PROMPT")"

P42_REV_ST="$TMP/p42-review-state"; mkdir -p "$P42_REV_ST"
make_review_state "$P42_REV_ST" "$P_R41" p42-review
P42_RAPPLY="$P42_REV_ST/applies/$P_R41_HASH-p42-review.json"
jq '. + {model:{status:"confirmed",declared:"deepseek/deepseek-flash",confirmed:"deepseek/deepseek-flash",provider:"deepseek"}}' \
  "$P42_RAPPLY" >"$P42_RAPPLY.tmp" && mv "$P42_RAPPLY.tmp" "$P42_RAPPLY"
P42_REV_TAB="$TMP/p42-review-tab.log"; P42_REV_LOG="$TMP/p42-review-start.log"
P42_REV_PROMPT="$TMP/p42-review-prompt.log"
: >"$P42_REV_TAB"; : >"$P42_REV_LOG"; : >"$P42_REV_PROMPT"
out="$(BOSS_CONFIG="$P42CONF" HERDR_TAB_CREATE_LOG="$P42_REV_TAB" \
  HERDR_AGENT_START_LOG="$P42_REV_LOG" HERDR_PROMPT_LOG="$P42_REV_PROMPT" \
  HERDR_AGENT_SESSION_ID=ses-p42-claude HERDR_LIVE_PANES=pane-review-claude-review--p42-review \
  run_boss_state "$P42_REV_ST" review start p42-review --project "$P_R41" \
  --profile overrides-claude --json)"
check_eq "4.2 review claude override status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "4.2 review claude override runner" "review-claude" "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "4.2 review claude override tag" "claude-review" "$(printf '%s' "$out" | jq -r '.tag')"
check_eq "4.2 review claude override agent" "review-claude-review--p42-review" "$(printf '%s' "$out" | jq -r '.agent')"
check_contains "4.2 review claude override --agent" "--agent custom-claude-review" "$(cat "$P42_REV_LOG")"
check_contains "4.2 review claude override permission mode" "--permission-mode bypassPermissions" "$(cat "$P42_REV_LOG")"

out="$(BOSS_CONFIG="$P42CONF" run_boss_state "$P42_REV_ST" status p42-review \
  --project "$P_R41" --profile overrides-claude --json)"
check_eq "4.2 status apply agent override" "custom-claude-apply" "$(printf '%s' "$out" | jq -r '.agents.apply.agent')"
check_eq "4.2 status plan agent override" "custom-claude-plan" "$(printf '%s' "$out" | jq -r '.agents.plan.agent')"
check_eq "4.2 status review agent override" "custom-claude-review" "$(printf '%s' "$out" | jq -r '.agents.review.agent')"

P42_BAD_ST="$TMP/p42-review-bad-state"; mkdir -p "$P42_BAD_ST"
make_review_state "$P42_BAD_ST" "$P_R41" p42-review-bad
P42_BAD_TAB="$TMP/p42-review-bad-tab.log"; : >"$P42_BAD_TAB"
err="$(BOSS_CONFIG="$P42CONF" HERDR_TAB_CREATE_LOG="$P42_BAD_TAB" \
  run_boss_fail_state "$P42_BAD_ST" review start p42-review-bad --project "$P_R41" \
  --profile overrides-open-bad --json 2>&1)"
check_contains "4.2 review opencode custom agent refused" "review_agent_invalid" "$err"
check_eq "4.2 review opencode custom agent no tab" "" "$(cat "$P42_BAD_TAB")"

# 4.3 Identity separator, canonical unique tags and long tagged names.
check_eq "4.3 plan agent untagged" "plan-foo-bar" "$(run_lib plan_agent_name foo-bar)"
check_eq "4.3 plan agent tagged separator" "plan-foo--bar" "$(run_lib plan_agent_name bar foo)"
check_eq "4.3 plan sidecar tagged distinct from untagged" "1" \
  "$([ "$(run_lib plan_state_file_for /proj foo-bar)" != "$(run_lib plan_state_file_for /proj bar foo)" ] && printf 1 || printf 0)"
check_eq "4.3 review agent untagged" "review-foo-bar" "$(run_lib review_agent_name foo-bar)"
check_eq "4.3 review agent tagged separator" "review-foo--bar" "$(run_lib review_agent_name bar foo)"
check_eq "4.3 review sidecar tagged distinct from untagged" "1" \
  "$([ "$(run_lib review_state_file_for /proj foo-bar)" != "$(run_lib review_state_file_for /proj bar foo)" ] && printf 1 || printf 0)"
P43_LONG_A="$(run_lib plan_agent_name "a-very-long-scope-name-exceeding" "tag-one-long-enough")"
P43_LONG_B="$(run_lib plan_agent_name "a-very-long-scope-name-exceeding" "tag-two-long-enough")"
check_eq "4.3 long tagged plan name fits Herdr" "1" \
  "$([ "${#P43_LONG_A}" -le 32 ] && printf 1 || printf 0)"
check_contains "4.3 long tagged plan name keeps separator" "--" "$P43_LONG_A"
check_eq "4.3 long tagged plan names distinct" "1" \
  "$([ "$P43_LONG_A" != "$P43_LONG_B" ] && printf 1 || printf 0)"

P43_TAB="$TMP/p43-tab.log"
p43_bad_tag() {
  local name="$1" body="$2" code="$3" needle="${4:-}"
  local conf="$TMP/p43-$name.toml" st="$TMP/p43-$name-state" err
  mkdir -p "$st"
  { cat "$PCONF"; printf '\n[agents.plan.%s]\nrunner = "opencode"\n%s\n' "$name" "$body"; } >"$conf"
  : >"$P43_TAB"
  err="$(BOSS_CONFIG="$conf" HERDR_TAB_CREATE_LOG="$P43_TAB" \
    run_boss_fail_state "$st" plan start "tag test" --project "$P_R41" --json 2>&1)"
  check_contains "4.3 tag $name rejected" "$code" "$err"
  if [ -n "$needle" ]; then
    check_contains "4.3 tag $name names $needle" "$needle" "$err"
  fi
  check_eq "4.3 tag $name creates no tab" "" "$(cat "$P43_TAB")"
}
p43_bad_tag case 'tag = "DeepSeek"' invalid_agent_tag
p43_bad_tag punct 'tag = "a.b"' invalid_agent_tag
p43_bad_tag bang 'tag = "!!!"' invalid_agent_tag "no usable characters"
p43_bad_tag double 'tag = "foo--bar"' invalid_agent_tag
P43_DUP="$TMP/p43-dup.toml"
{
  cat "$PCONF"
  printf '\n[agents.plan.dup1]\nrunner = "opencode"\ntag = "shared"\n'
  printf '\n[agents.plan.dup2]\nrunner = "opencode"\ntag = "shared"\n'
} >"$P43_DUP"
: >"$P43_TAB"
err="$(BOSS_CONFIG="$P43_DUP" HERDR_TAB_CREATE_LOG="$P43_TAB" \
  run_boss_fail_state "$TMP/p43-dup-state" plan start "dup test" --project "$P_R41" --json 2>&1)"
check_contains "4.3 duplicate tag rejected" "duplicate_agent_tag" "$err"
check_contains "4.3 duplicate tag names tag" "shared" "$err"
check_eq "4.3 duplicate tag creates no tab" "" "$(cat "$P43_TAB")"
P43_DEF="$TMP/p43-dup-default.toml"
{ cat "$PCONF"; printf '\n[agents.plan.gpt-agent]\nrunner = "opencode"\n'; } >"$P43_DEF"
err="$(BOSS_CONFIG="$P43_DEF" HERDR_TAB_CREATE_LOG="$P43_TAB" \
  run_boss_fail_state "$TMP/p43-dup-default-state" plan start "dup default" --project "$P_R41" --json 2>&1)"
check_contains "4.3 duplicate default tag rejected" "duplicate_agent_tag" "$err"

# 4.5 Aggregate status JSON keeps profile and resolved agents with no applies.
P45_EMPTY="$TMP/p45-empty-state"; mkdir -p "$P45_EMPTY"
out="$(BOSS_CONFIG="$PCONF" run_boss_state "$P45_EMPTY" status --project "$P_R41" \
  --profile deepseek --json)"
check_eq "4.5 empty aggregate profile" "deepseek" "$(printf '%s' "$out" | jq -r '.profile')"
check_eq "4.5 empty aggregate plan runner" "plan-gpt" "$(printf '%s' "$out" | jq -r '.agents.plan.runner')"
check_eq "4.5 empty aggregate apply runner" "apply-deepseek" "$(printf '%s' "$out" | jq -r '.agents.apply.runner')"
check_eq "4.5 empty aggregate review runner" "review-gpt" "$(printf '%s' "$out" | jq -r '.agents.review.runner')"
check_eq "4.5 empty aggregate applies empty" "0" "$(printf '%s' "$out" | jq -r '.applies | length')"
P45_TEXT="$(BOSS_CONFIG="$PCONF" run_boss_state "$P45_EMPTY" status --project "$P_R41" \
  --profile deepseek 2>/dev/null)"
check_contains "4.5 empty text profile" "profile: deepseek" "$P45_TEXT"
check_contains "4.5 empty text resolved agents" \
  "resolved agents: plan=deepseek(plan-gpt) apply=deepseek(apply-deepseek) review=deepseek(review-gpt)" "$P45_TEXT"

# 4.6 BOSS_PROFILE resolution, explicit-over-env precedence, unknown profiles,
# helper isolation and retrigger/resume/mission next coverage.
out="$(BOSS_CONFIG="$PCONF" BOSS_TEST_PROFILE=claude \
  run_boss_state "$PSTATUS" status prof-status --project "$P_PROF" --json)"
check_eq "4.6 BOSS_PROFILE status profile" "claude" "$(printf '%s' "$out" | jq -r '.profile')"
check_eq "4.6 BOSS_PROFILE status apply runner" "opencode" "$(printf '%s' "$out" | jq -r '.agents.apply.runner')"
out="$(BOSS_CONFIG="$PCONF" BOSS_TEST_PROFILE=claude \
  run_boss_state "$PSTATUS" status prof-status --project "$P_PROF" --profile deepseek --json)"
check_eq "4.6 explicit profile wins over env" "deepseek" "$(printf '%s' "$out" | jq -r '.profile')"
check_eq "4.6 explicit profile plan runner" "plan-gpt" "$(printf '%s' "$out" | jq -r '.agents.plan.runner')"
err="$(BOSS_CONFIG="$PCONF" BOSS_TEST_PROFILE=nope \
  run_boss_fail_state "$PSTATUS" status prof-status --project "$P_PROF" --json 2>&1)"
check_contains "4.6 BOSS_PROFILE unknown profile rejected" "unknown_profile" "$err"
out="$(BOSS_CONFIG="$PCONF" BOSS_PROFILE=claude \
  run_boss_state "$PSTATUS" status prof-status --project "$P_PROF" --json)"
check_eq "4.6 helper ignores ambient BOSS_PROFILE" "null" "$(printf '%s' "$out" | jq -r '.profile')"

R46_MENV="$TMP/r46-mission-env-state"; mkdir -p "$R46_MENV"
out="$(BOSS_CONFIG="$PCONF" BOSS_TEST_PROFILE=claude \
  run_boss_state "$R46_MENV" mission next m41-next --project "$P_R41" --skip-reconcile --worktree)"
check_eq "4.6 mission next BOSS_PROFILE profiles apply" "opencode" \
  "$(printf '%s' "$out" | jq -r '.runner')"
R46_MEX="$TMP/r46-mission-explicit-state"; mkdir -p "$R46_MEX"
out="$(BOSS_CONFIG="$PCONF" BOSS_TEST_PROFILE=claude \
  run_boss_state "$R46_MEX" mission next m41-next2 --project "$P_R41" \
  --profile deepseek --skip-reconcile --worktree)"
check_eq "4.6 mission next explicit profile wins over env" "apply-deepseek" \
  "$(printf '%s' "$out" | jq -r '.runner')"
R46_MUNK="$TMP/r46-mission-unknown-state"; mkdir -p "$R46_MUNK"
err="$(BOSS_CONFIG="$PCONF" BOSS_TEST_PROFILE=nope \
  run_boss_fail_state "$R46_MUNK" mission next m41-next --project "$P_R41" \
  --dry-run 2>&1)"
check_contains "4.6 mission next env unknown profile rejected" "unknown_profile" "$err"

R46_RET="$TMP/r46-retrigger-state"; mkdir -p "$R46_RET/applies"
R46_RET_FILE="$R46_RET/applies/$P_R41_HASH-p41-ret.json"
jq -n --arg p "$P_R41" '{change:"p41-ret",project:$p,workspace_id:"ws-1",
  runner:"apply-deepseek",kind:"opencode",agent:"apply-p41-ret",pane_id:"p-r46-ret",
  tab_id:"t-r46-ret",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",
  waiter_pid:null,apply_cmd:"/opsx-apply p41-ret",yield:"y",lessons:""}' \
  >"$R46_RET_FILE"
err="$(BOSS_CONFIG="$PCONF" BOSS_TEST_PROFILE=claude \
  run_boss_fail_state "$R46_RET" retrigger p41-ret --project "$P_R41" 2>&1)"
check_contains "4.6 retrigger env profile conflict" "profile_runner_conflict" "$err"
out="$(BOSS_CONFIG="$PCONF" BOSS_TEST_PROFILE=deepseek \
  HERDR_LIVE_PANES=p-r46-ret \
  run_boss_state "$R46_RET" retrigger p41-ret --project "$P_R41")"
check_eq "4.6 retrigger env profile accepted" "retriggered" "$(printf '%s' "$out" | jq -r '.status')"

P_R46="$TMP/project-role-46"
make_project "$P_R46"
make_change "$P_R46" p46-res '- [ ] 1.1 Code.'
R46_RES="$TMP/r46-resume-state"; mkdir -p "$R46_RES/applies"
R46_RES_FILE="$R46_RES/applies/$(run_lib sha1_hex "$P_R46")-p46-res.json"
jq -n --arg p "$P_R46" '{change:"p46-res",project:$p,workspace_id:"ws-1",
  runner:"apply-deepseek",kind:"opencode",agent:"apply-p46-res",pane_id:"p-r46-res",
  tab_id:"t-r46-res",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",
  waiter_pid:null,parked:true,parked_at:"2026-01-01T00:00:00+0000",
  apply_cmd:"/opsx:apply p46-res"}' >"$R46_RES_FILE"
R46_RES_HASH="$(sha1sum "$R46_RES_FILE" | cut -d' ' -f1)"
R46_RES_EV="$R46_RES/cycles/$(run_lib sha1_hex "$P_R46")-p46-res.events.jsonl"
err="$(BOSS_CONFIG="$PCONF" BOSS_TEST_PROFILE=claude \
  run_boss_fail_state "$R46_RES" resume p46-res --project "$P_R46" 2>&1)"
check_contains "4.6 resume env profile conflict" "profile_runner_conflict" "$err"
check_eq "4.6 resume env conflict state unchanged" "$R46_RES_HASH" \
  "$(sha1sum "$R46_RES_FILE" | cut -d' ' -f1)"
check_eq "4.6 resume env conflict no event" "0" \
  "$([ -e "$R46_RES_EV" ] && printf 1 || printf 0)"
check_eq "4.6 resume env conflict no journal" "0" \
  "$([ -e "$P_R46/openspec/journal.md" ] && printf 1 || printf 0)"
out="$(BOSS_CONFIG="$PCONF" BOSS_TEST_PROFILE=deepseek \
  HERDR_LIVE_PANES=p-r46-res \
  run_boss_state "$R46_RES" resume p46-res --project "$P_R46")"
check_eq "4.6 resume env profile accepted" "resumed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "4.6 resume env profile started false" "false" "$(printf '%s' "$out" | jq -r '.started')"

# 5.1 The published DeepSeek-only example uses an ACP apply runner that pins
# the model; dispatch it through the real path with the test ACP stub.
DOC_APPLY="$TMP/profile-doc-README.toml"
DOC_DISPATCH="$TMP/profile-doc-dispatch.toml"
sed -e 's/^command = "opencode"$/command = "fake-opencode"/' "$DOC_APPLY" >"$DOC_DISPATCH"
P51="$TMP/project-51"
make_git_project "$P51"
make_change "$P51" p51-doc '- [ ] 1.1 Code.'
plan_commit "$P51" p51-doc >/dev/null
P51_ST="$TMP/p51-doc-state"; mkdir -p "$P51_ST"
out="$(FAKE_ACP_MODE=allow FAKE_ACP_MODELS="model-a,model-b,deepseek/deepseek-flash" \
  FAKE_ACP_EFFORTS="low,medium,high,xhigh,max" HERDR_AGENTS_JSON="$ACP_AGENTS" \
  BOSS_CONFIG="$DOC_DISPATCH" \
  run_boss_state "$P51_ST" dispatch p51-doc --project "$P51" --profile deepseek)"
check_eq "5.1 doc apply runner" "deepseek-apply" "$(printf '%s' "$out" | jq -r '.runner')"
check_eq "5.1 doc apply transport" "acp" "$(printf '%s' "$out" | jq -r '.transport')"
P51_MODEL_STATUS="$(printf '%s' "$out" | jq -r '.model.status // "null"')"
check_eq "5.1 doc apply model not unpinned" "1" \
  "$([ "$P51_MODEL_STATUS" != "unpinned" ] && [ "$P51_MODEL_STATUS" != "null" ] && printf 1 || printf 0)"
check_eq "5.1 doc apply model declared" "deepseek/deepseek-flash" \
  "$(printf '%s' "$out" | jq -r '.model.declared')"
P51_LIST="$(BOSS_CONFIG="$DOC_DISPATCH" HERDR_AGENTS_JSON="$ACP_AGENTS" \
  run_boss_state "$P51_ST" model list --project "$P51" --json)"
check_eq "5.1 doc apply runner pinned" "true" \
  "$(printf '%s' "$P51_LIST" | jq -r '.runners[] | select(.runner=="deepseek-apply") | .pinned')"
P51_SF="$(acp_state "$P51_ST" "$P51" p51-doc)"
acp_wait_stop "$P51_SF" || bad "5.1 doc apply did not settle"
BOSS_CONFIG="$DOC_DISPATCH" HERDR_AGENTS_JSON="$ACP_AGENTS" \
  run_boss_state "$P51_ST" finish p51-doc --project "$P51" >/dev/null 2>&1 || true
kill_acp_supervisor "$P51_SF" 2>/dev/null || true

# 5.2 Finish handles a partial review-tab close failure per sidecar: the closed
# tab's sidecar is removed and only the unclosed tab keeps its ownership record.
P52="$TMP/project-52"
make_git_project "$P52"
make_change "$P52" p52-review '- [ ] 1.1 Code.'
plan_commit "$P52" p52-review >/dev/null
F52="$TMP/finish-52-state"; mkdir -p "$F52/applies" "$F52/reviews"
F52_HASH="$(run_lib sha1_hex "$P52")"
jq -n --arg p "$P52" '{change:"p52-review",project:$p,workspace_id:"ws-1",
  agent:"apply-p52-review",pane_id:null,tab_id:"tab-apply-52",waiter_pid:null,
  commit_policy:"explorer",merge_state:"none",merged:false,merge_test:"not_run"}' \
  >"$F52/applies/$F52_HASH-p52-review.json"
F52_UNTAGGED="$F52/reviews/$F52_HASH-p52-review.json"
F52_TAGGED="$F52/reviews/$F52_HASH-p52-review--deepseek.json"
jq -n --arg p "$P52" '{change:"p52-review",project:$p,workspace_id:"ws-1",
  pane_id:"p-r52-1",tab_id:"tab-r52-1",agent:"review-p52-review"}' >"$F52_UNTAGGED"
jq -n --arg p "$P52" '{change:"p52-review",project:$p,workspace_id:"ws-1",
  pane_id:"p-r52-2",tab_id:"tab-r52-2",agent:"review-deepseek--p52-review",tag:"deepseek"}' \
  >"$F52_TAGGED"
F52_TABS='[{"tab_id":"tab-r52-1","label":"review-p52-review","workspace_id":"ws-1"},{"tab_id":"tab-r52-2","label":"review-deepseek--p52-review","workspace_id":"ws-1"}]'
F52_CLOSE="$TMP/finish-52-close.log"; : >"$F52_CLOSE"
: >"$TMP/boss.log"
out="$(BOSS_CONFIG="$CONFIG" HERDR_TABS_JSON="$F52_TABS" HERDR_CLOSE_FAIL_TABS=tab-r52-2 \
  HERDR_TAB_CLOSE_LOG="$F52_CLOSE" \
  run_boss_state "$F52" finish p52-review --project "$P52")"
check_eq "5.2 finish partial: status" "finished" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "5.2 finish partial: closed sidecar removed" "0" \
  "$([ -f "$F52_UNTAGGED" ] && printf 1 || printf 0)"
check_eq "5.2 finish partial: unclosed sidecar kept" "1" \
  "$([ -f "$F52_TAGGED" ] && printf 1 || printf 0)"
check_contains "5.2 finish partial: warning logged" \
  "keeping the unclosed ownership record" "$(cat "$TMP/boss.log")"

# 5.3 Stale documentation paragraphs match the profile order, tags and
# multiple-reviewer identities.
check_contains "5.3 README mission profiles" \
  "selected profile's" "$readme_prof"
check_contains "5.3 README mission apply fallback" \
  "then \`[roles.apply]\`, then the global \`default\`" "$readme_prof"
check_not_contains "5.3 README no old mission fallback" \
  "apply uses \`[roles.apply]\`, then the global \`default\`" "$readme_prof"
check_contains "5.3 README explicit runner tag" \
  "explicit \`--runner\` uses the runner name as its tag" "$readme_prof"
check_not_contains "5.3 README no old explicit tag" \
  "without a profile uses the runner name" "$readme_prof"
check_contains "5.3 README multiple reviewers" \
  "Several reviewers can review" "$readme_prof"
check_contains "5.3 README tagged review files" \
  "reviews/<sha>-independent-<tag>.json" "$readme_prof"
DESIGN53="$(cat "$ROOT/openspec/changes/boss-role-agents/design.md")"
check_contains "5.3 design explicit runner tag" \
  "explicit \`--runner\` always uses the runner" "$DESIGN53"
check_not_contains "5.3 design no old explicit tag" \
  "without a profile uses the runner name" "$DESIGN53"
for f in "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  name="$(basename "$(dirname "$f")")"
  doc="$(cat "$f")"
  check_contains "5.3 skill ($name): named reviewer tag" \
    "tagged \`review-<tag>--<change>\`" "$doc"
  check_contains "5.3 skill ($name): multiple reviewers side by side" \
    "reviewers may review the same change side by side" "$doc"
done
BOSSDOC53="$(cat "$ROOT/boss/SKILL.md")"
check_contains "5.3 boss skill: new tab resolution order" \
  "change/mission \`runner:\` bullet (apply only), profile agent, \`[roles]\`, then" "$BOSSDOC53"
check_not_contains "5.3 boss skill: no old tab resolution order" \
  "with the order explicit \`--runner\`, role default, global \`default\`" "$BOSSDOC53"

# 5.4 --profile is rejected on non-next mission actions with a usage error.
mkdir -p "$TMP/p54-state"
for action in "status m41-next" "add m41-next p41-done" "start m41-next"; do
  err="$(BOSS_CONFIG="$PCONF" run_boss_fail_state "$TMP/p54-state" \
    mission $action --project "$P_R41" --profile nope 2>&1)"
  check_contains "5.4 mission $action rejects --profile" \
    "--profile applies only to 'boss mission next'" "$err"
done

# 5.5 Text status prints resolved name/tag and runner, not only the runner.
P55_TEXT="$(BOSS_CONFIG="$PCONF" run_boss_state "$PSTATUS" status prof-status \
  --project "$P_PROF" --profile claude 2>/dev/null)"
check_contains "5.5 text status plan name tag runner" \
  "plan=claude[opus](plan-claude)" "$P55_TEXT"
check_contains "5.5 text status apply name runner" \
  "apply=native(opencode)" "$P55_TEXT"
check_contains "5.5 text status review name runner" \
  "review=claude(review-claude)" "$P55_TEXT"

# 5.6 Explicit --runner tags are canonical and cannot collide with a role
# agent tag.
P56CONF="$TMP/p56-runner-tags.toml"
{
  cat "$PCONF"
  cat <<'EOF'

[runners."Plan.GPT"]
kind = "opencode"
args = []

[runners.deepseek]
kind = "opencode"
args = []
EOF
} >"$P56CONF"
P56_TAB="$TMP/p56-tab.log"; : >"$P56_TAB"; mkdir -p "$TMP/p56-state"
err="$(BOSS_CONFIG="$P56CONF" HERDR_TAB_CREATE_LOG="$P56_TAB" \
  run_boss_fail_state "$TMP/p56-state" plan start "runner tag" --project "$P_R41" \
  --runner Plan.GPT --json 2>&1)"
check_contains "5.6 noncanonical runner tag rejected" "invalid_runner_tag" "$err"
check_eq "5.6 noncanonical runner tag no tab" "" "$(cat "$P56_TAB")"
err="$(BOSS_CONFIG="$P56CONF" HERDR_TAB_CREATE_LOG="$P56_TAB" \
  run_boss_fail_state "$TMP/p56-state" plan start "runner tag" --project "$P_R41" \
  --runner deepseek --json 2>&1)"
check_contains "5.6 explicit runner tag collision rejected" "duplicate_runner_tag" "$err"
check_contains "5.6 explicit runner tag collision names agent" "deepseek" "$err"
check_eq "5.6 explicit runner tag collision no tab" "" "$(cat "$P56_TAB")"


# ------------------------------------------------- boss-waiter-mute ---

# 82. Model confirmation accepts expect globs, records the matched id, binds
# Claude transcripts to the Herdr agent session and keeps the fallback.
WM_EGPROJ="$TMP/wm-expect-claude"; mkdir -p "$WM_EGPROJ/x"
cat >"$WM_EGPROJ/x/r.jsonl" <<'EOF'
{"type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":2,"output_tokens":1}}}
EOF
WM_ESTATE="$TMP/wm-expect-state.json"
jq -n '{model:{declared:"opus",expect:["claude-opus-*"],status:"pending"}}' >"$WM_ESTATE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm --runner-json '{"kind":"claude","model":"opus"}' --state "$WM_ESTATE" --claude-dir "$WM_EGPROJ")"
check_eq "expect glob: alias confirms" "confirmed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "expect glob: matched id recorded" "claude-opus-5-5" "$(printf '%s' "$out" | jq -r '.model')"
check_contains "expect glob: message names matched id" "claude-opus-5-5" "$(printf '%s' "$out" | jq -r '.message')"
jq -n '{model:{declared:"sonnet",expect:["claude-sonnet-*"],status:"pending"}}' >"$WM_ESTATE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm --runner-json '{"kind":"claude","model":"sonnet"}' --state "$WM_ESTATE" --claude-dir "$WM_EGPROJ")"
check_eq "expect glob: unmatched still mismatches" "mismatch" "$(printf '%s' "$out" | jq -r '.status')"

WM_SBPROJ="$TMP/wm-session-claude"; mkdir -p "$WM_SBPROJ/x"
cat >"$WM_SBPROJ/x/sess-good.jsonl" <<'EOF'
{"sessionId":"sess-good","type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":2,"output_tokens":1}}}
EOF
cat >"$WM_SBPROJ/x/newer.jsonl" <<'EOF'
{"sessionId":"sess-other","type":"assistant","message":{"model":"claude-sonnet-4","usage":{"input_tokens":9,"output_tokens":9}}}
EOF
python3 - "$WM_SBPROJ/x/sess-good.jsonl" "$WM_SBPROJ/x/newer.jsonl" <<'PY'
import os, sys
os.utime(sys.argv[1], (1700000000, 1700000000))
os.utime(sys.argv[2], (1800000000, 1800000000))
PY
jq -n '{model:{declared:"opus",expect:["claude-opus-*"],status:"pending"}}' >"$WM_ESTATE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm --runner-json '{"kind":"claude","model":"opus"}' --state "$WM_ESTATE" --claude-dir "$WM_SBPROJ" --session-id sess-good)"
check_eq "session transcript: matching chosen" "confirmed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "session transcript: newer ignored" "claude-opus-5-5" "$(printf '%s' "$out" | jq -r '.model')"
jq -n '{model:{declared:"claude-sonnet-4",status:"pending"}}' >"$WM_ESTATE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm --runner-json '{"kind":"claude","model":"claude-sonnet-4"}' --state "$WM_ESTATE" --claude-dir "$WM_SBPROJ")"
check_eq "session transcript: no session fallback" "confirmed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "session transcript: fallback newest" "claude-sonnet-4" "$(printf '%s' "$out" | jq -r '.model')"

# Shared herdr wrapper: fixed herdr stub plus a scriptable status sequence and
# a blocking agent wait after N calls so the waiter stops cleanly at deadline.
WM_BIN="$TMP/wm-herdr-bin"; mkdir -p "$WM_BIN"
cat >"$WM_BIN/herdr" <<'EOF'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
  "agent get")
    n=0; [ -f "$WRAP_GET_COUNT" ] && n="$(cat "$WRAP_GET_COUNT" 2>/dev/null || printf 0)"
    n=$((n + 1)); printf '%s\n' "$n" >"$WRAP_GET_COUNT"
    status="${WRAP_AGENT_STATUS:-idle}"
    if [ -n "${WRAP_GET_STATUSES:-}" ]; then
      s="$(printf '%s' "$WRAP_GET_STATUSES" | cut -d, -f"$n")"
      [ -n "$s" ] && status="$s"
    fi
    session_json=""
    [ -n "${HERDR_AGENT_SESSION_ID:-}" ] && session_json=",\"agent_session\":{\"value\":\"$HERDR_AGENT_SESSION_ID\"}"
    printf '{"result":{"agent":{"pane_id":"%s","agent_status":"%s","state_change_seq":%s%s}}}\n' \
      "${3:-}" "$status" "$n" "$session_json"
    ;;
  "agent wait")
    n=0; [ -f "$WRAP_WAIT_COUNT" ] && n="$(cat "$WRAP_WAIT_COUNT" 2>/dev/null || printf 0)"
    n=$((n + 1)); printf '%s\n' "$n" >"$WRAP_WAIT_COUNT"
    if [ "${WRAP_WAIT_BLOCK_AFTER:-0}" -gt 0 ] && [ "$n" -gt "${WRAP_WAIT_BLOCK_AFTER:-0}" ]; then
      sleep 10
    fi
    printf '{"result":{}}\n'
    ;;
  *)
    exec "$REAL_HERDR" "$@" ;;
esac
EOF
chmod +x "$WM_BIN/herdr"

WM_P1="$TMP/wm-project-1"; make_project "$WM_P1"
make_change "$WM_P1" mute-activity '- [ ] 1.1 Code.'
make_change "$WM_P1" session-confirm '- [ ] 1.1 Code.'
WM_ST1="$TMP/wm-state-1"; mkdir -p "$WM_ST1/applies"
WM_SF1="$WM_ST1/applies/$(run_lib sha1_hex "$WM_P1")-mute-activity.json"
WM_MCLAUDE="$TMP/wm-mismatch-claude"; mkdir -p "$WM_MCLAUDE/x"
cat >"$WM_MCLAUDE/x/m.jsonl" <<'EOF'
{"type":"assistant","message":{"model":"claude-sonnet-4","usage":{"input_tokens":4,"output_tokens":2}}}
EOF
jq -n --arg p "$WM_P1" '{change:"mute-activity",project:$p,agent:"apply-mute-activity",
  pane_id:"p-mute",tab_id:"t-mute",workspace_id:"ws-1",transport:"herdr",kind:"claude",
  runner:"claude-opus",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",
  boss_cwd:$p,boss_cross_workspace:false,boss_cross_project:false,parked:false,
  model:{declared:"claude-opus-4-1",effort_declared:null,status:"pending",
    mismatch_reported:false,source:null,
    confirmed:null,seen:[],cost_usd:null,tokens:null,billing:"quota",provider:"anthropic"}}' >"$WM_SF1"
WM_EV1="$WM_ST1/cycles/$(run_lib sha1_hex "$WM_P1")-mute-activity.events.jsonl"
env PATH="$WM_BIN:$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$WM_ST1" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" REAL_HERDR="$BIN/herdr" \
  BOSS_CLAUDE_PROJECTS_DIR="$WM_MCLAUDE" \
  WRAP_GET_COUNT="$TMP/wm83-get" WRAP_WAIT_COUNT="$TMP/wm83-wait" \
  WRAP_GET_STATUSES="idle,idle,idle,idle,working,idle" WRAP_WAIT_BLOCK_AFTER=3 \
  HERDR_ENV=1 HERDR_PANE_ID=p-mute HERDR_WORKSPACE_ID=ws-1 HERDR_LIVE_PANES="p-mute p-boss" \
  HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
  BOSS_WAITER_SETTLE_GRACE_MS=0 BOSS_MODEL_CONFIRM_TIMEOUT_S=1 \
  "$BIN/deadline" 3 bash "$ROOT/runtime/bin/boss-waiter" "$WM_SF1" >/dev/null 2>&1 || true
check_eq "waiter mute: cleared on working phase" "false" "$(jq -r '.model.mismatch_reported // false' "$WM_SF1" 2>/dev/null)"
check_eq "waiter mute: second settle wakes (no duplicate same turn)" "$(printf 'mismatch\nidle')" \
  "$(jq -r 'select(.event=="wake") | .state' "$WM_EV1" 2>/dev/null)"
check_eq "waiter mute: two wakes total" "2" "$(acp_count "$WM_EV1" wake)"

# The waiter passes the Herdr agent session id into the Claude reader.
WM_SF1B="$WM_ST1/applies/$(run_lib sha1_hex "$WM_P1")-session-confirm.json"
jq -n --arg p "$WM_P1" '{change:"session-confirm",project:$p,agent:"apply-session-confirm",
  pane_id:"p-mute",tab_id:"t-sess",workspace_id:"ws-1",transport:"herdr",kind:"claude",
  runner:"claude-opus",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",
  boss_cwd:$p,boss_cross_workspace:false,boss_cross_project:false,parked:false,
  started_at:(now|strftime("%Y-%m-%dT%H:%M:%S%z")),
  model:{declared:"opus",effort_declared:null,expect:["claude-opus-*"],status:"pending",
    source:null,confirmed:null,seen:[],cost_usd:null,tokens:null,billing:"quota",provider:"anthropic"}}' >"$WM_SF1B"
env PATH="$WM_BIN:$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$WM_ST1" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" REAL_HERDR="$BIN/herdr" \
  BOSS_CLAUDE_PROJECTS_DIR="$WM_SBPROJ" \
  WRAP_GET_COUNT="$TMP/wm83-sess-get" WRAP_WAIT_COUNT="$TMP/wm83-sess-wait" \
  WRAP_AGENT_STATUS=idle WRAP_WAIT_BLOCK_AFTER=1 HERDR_AGENT_SESSION_ID=sess-good \
  HERDR_ENV=1 HERDR_PANE_ID=p-mute HERDR_WORKSPACE_ID=ws-1 HERDR_LIVE_PANES="p-mute p-boss" \
  HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
  BOSS_WAITER_SETTLE_GRACE_MS=0 BOSS_MODEL_CONFIRM_TIMEOUT_S=1 \
  "$BIN/deadline" 3 bash "$ROOT/runtime/bin/boss-waiter" "$WM_SF1B" >/dev/null 2>&1 || true
check_eq "waiter session: confirmed via matching transcript" "confirmed" \
  "$(jq -r '.model.status' "$WM_SF1B" 2>/dev/null)"
check_eq "waiter session: matched full id" "claude-opus-5-5" \
  "$(jq -r '.model.confirmed' "$WM_SF1B" 2>/dev/null)"

# 83. Muted status is read-only, boss wait clears it and the next settle wakes.
WM_P2="$TMP/wm-project-2"; make_project "$WM_P2"
make_change "$WM_P2" mute-status '- [ ] 1.1 Code.'
WM_ST2="$TMP/wm-state-2"; mkdir -p "$WM_ST2/applies"
WM_SF2="$WM_ST2/applies/$(run_lib sha1_hex "$WM_P2")-mute-status.json"
jq -n --arg p "$WM_P2" '{change:"mute-status",project:$p,agent:"apply-mute-status",
  pane_id:"p-mute2",tab_id:"t-mute2",workspace_id:"ws-1",transport:"herdr",kind:"claude",
  runner:"claude-opus",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",
  boss_cwd:$p,boss_cross_workspace:false,boss_cross_project:false,parked:false,
  started_at:(now|strftime("%Y-%m-%dT%H:%M:%S%z")),waiter_pid:null,
  model:{declared:"claude-opus-4-1",status:"mismatch",mismatch_reported:true,
    stop_reason:"model_mismatch",confirmed:"claude-opus-4-1",billing:"quota",provider:"anthropic"}}' >"$WM_SF2"
WM_BEFORE="$(sha1sum "$WM_SF2" | cut -d' ' -f1)"
out="$(HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
  run_boss_state "$WM_ST2" status mute-status --project "$WM_P2" --json 2>/dev/null)"
check_eq "muted status: muted true" "true" "$(printf '%s' "$out" | jq -r '.muted')"
check_eq "muted status: waiter muted" "muted" "$(printf '%s' "$out" | jq -r '.waiter')"
check_contains "muted status: text line" "waiter: muted" \
  "$(HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
    run_boss_state "$WM_ST2" status mute-status --project "$WM_P2" 2>/dev/null)"
check_eq "muted status: read-only" "$WM_BEFORE" "$(sha1sum "$WM_SF2" | cut -d' ' -f1)"

bash -c 'exec -a boss-waiter sleep 30' &
WM_DUMMY=$!
jq --argjson pid "$WM_DUMMY" '.waiter_pid = $pid' "$WM_SF2" >"$WM_SF2.tmp" && mv "$WM_SF2.tmp" "$WM_SF2"
out="$(HERDR_LIVE_PANES=p-mute2 HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
  BOSS_CONFIG="$CONFIG" run_boss_state "$WM_ST2" wait mute-status --project "$WM_P2")"
check_eq "muted wait: reports muted" "true" "$(printf '%s' "$out" | jq -r '.muted')"
check_eq "muted wait: reports waiter muted" "muted" "$(printf '%s' "$out" | jq -r '.waiter')"
check_eq "muted wait: status running" "running" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "muted wait: flag cleared" "false" "$(jq -r '.model.mismatch_reported // false' "$WM_SF2")"
kill "$WM_DUMMY" 2>/dev/null; wait "$WM_DUMMY" 2>/dev/null || true
jq '.waiter_pid = null' "$WM_SF2" >"$WM_SF2.tmp" && mv "$WM_SF2.tmp" "$WM_SF2"
WM_EV2="$WM_ST2/cycles/$(run_lib sha1_hex "$WM_P2")-mute-status.events.jsonl"
env PATH="$WM_BIN:$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$WM_ST2" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" REAL_HERDR="$BIN/herdr" \
  WRAP_GET_COUNT="$TMP/wm84-get" WRAP_WAIT_COUNT="$TMP/wm84-wait" \
  WRAP_AGENT_STATUS=idle WRAP_WAIT_BLOCK_AFTER=1 \
  HERDR_ENV=1 HERDR_PANE_ID=p-mute2 HERDR_WORKSPACE_ID=ws-1 HERDR_LIVE_PANES="p-mute2 p-boss" \
  HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
  BOSS_WAITER_SETTLE_GRACE_MS=0 BOSS_MODEL_CONFIRM_TIMEOUT_S=1 \
  "$BIN/deadline" 2 bash "$ROOT/runtime/bin/boss-waiter" "$WM_SF2" >/dev/null 2>&1 || true
check_eq "muted wait: next settle wakes" "idle" \
  "$(jq -r 'select(.event=="wake") | .state' "$WM_EV2" 2>/dev/null | head -n 1)"

# 84. Retrigger clears the model report, resets last_state and re-evaluates a
# changed runner model; an unchanged config keeps declared/expect.
WM_P3="$TMP/wm-project-3"; make_project "$WM_P3"
make_change "$WM_P3" retrigger-model '- [ ] 1.1 Code.'
make_change "$WM_P3" retrigger-same '- [ ] 1.1 Code.'
WM_CONF="$TMP/wm-boss.toml"
cat >"$WM_CONF" <<EOF
default = "opencode"

[projects]
wm-project = "$WM_P3"

[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"

[runners.claude-opus]
kind = "claude"
model = "opus"
effort = "high"
args = ["--permission-mode", "bypassPermissions"]
apply = "/opsx:apply {change}"

[runners.native]
kind = "opencode"
args = []

[models."opus"]
provider = "anthropic"
vendor = "anthropic"
billing = "quota"
expect = ["claude-opus-*"]

[model_policy]
unpinned = "warn"

[model_providers]
wm-project = ["anthropic"]
EOF
WM_ST3="$TMP/wm-state-3"; mkdir -p "$WM_ST3/applies"
WM_SF3="$WM_ST3/applies/$(run_lib sha1_hex "$WM_P3")-retrigger-model.json"
jq -n --arg p "$WM_P3" '{change:"retrigger-model",project:$p,agent:"apply-retrigger-model",
  pane_id:"p-retg",tab_id:"t-retg",workspace_id:"ws-1",transport:"herdr",kind:"claude",
  runner:"claude-opus",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",
  boss_cwd:$p,boss_cross_workspace:false,boss_cross_project:false,parked:false,
  apply_cmd:"/opsx:apply retrigger-model",yield:"y",lessons:"",
  started_at:(now|strftime("%Y-%m-%dT%H:%M:%S%z")),
  model:{declared:"claude-opus-4-1",effort_declared:null,expect:[],status:"mismatch",
    mismatch_reported:true,stop_reason:"model_mismatch",confirmed:"claude-opus-4-1",
    cost_usd:0.37,tokens:1234,seen:["claude-opus-4-1"],warning_80:true,
    warning:"cost 0.37 USD of 0.46 USD",usage_at:"2026-01-01T00:00:00+0000",
    stop_at:"2026-01-02T00:00:00+0000",billing:"quota",provider:"anthropic"}}' >"$WM_SF3"
bash -c 'exec -a boss-waiter sleep 30' &
WM_DUMMY3=$!
jq --argjson pid "$WM_DUMMY3" '.waiter_pid = $pid' "$WM_SF3" >"$WM_SF3.tmp" && mv "$WM_SF3.tmp" "$WM_SF3"
out="$(HERDR_LIVE_PANES="p-retg p-boss" \
  HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
  BOSS_CONFIG="$WM_CONF" run_boss_state "$WM_ST3" retrigger retrigger-model --project "$WM_P3")"
check_eq "retrigger model: status" "retriggered" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "retrigger model: last_state" "retriggered" "$(jq -r '.last_state' "$WM_SF3")"
check_eq "retrigger model: report cleared" "false" "$(jq -r '.model.mismatch_reported // false' "$WM_SF3")"
check_eq "retrigger model: stop_reason cleared" "" "$(jq -r '.model.stop_reason // ""' "$WM_SF3")"
check_eq "retrigger model: new declared" "opus" "$(jq -r '.model.declared' "$WM_SF3")"
check_eq "retrigger model: new expect" '["claude-opus-*"]' "$(jq -c '.model.expect' "$WM_SF3")"
check_eq "retrigger model: pending confirmation" "pending" "$(jq -r '.model.status' "$WM_SF3")"
check_eq "retrigger model: cost preserved" "0.37" "$(jq -r '.model.cost_usd' "$WM_SF3")"
check_eq "retrigger model: tokens preserved" "1234" "$(jq -r '.model.tokens' "$WM_SF3")"
check_eq "retrigger model: seen preserved" '["claude-opus-4-1"]' "$(jq -c '.model.seen' "$WM_SF3")"
check_eq "retrigger model: warning_80 preserved" "true" "$(jq -r '.model.warning_80' "$WM_SF3")"
check_eq "retrigger model: warning preserved" "cost 0.37 USD of 0.46 USD" "$(jq -r '.model.warning' "$WM_SF3")"
check_eq "retrigger model: usage timestamp preserved" "2026-01-01T00:00:00+0000" "$(jq -r '.model.usage_at' "$WM_SF3")"
check_eq "retrigger model: stop timestamp preserved" "2026-01-02T00:00:00+0000" "$(jq -r '.model.stop_at' "$WM_SF3")"
kill "$WM_DUMMY3" 2>/dev/null; wait "$WM_DUMMY3" 2>/dev/null || true
WM_RTPROJ="$TMP/wm-retrigger-claude"; mkdir -p "$WM_RTPROJ/x"
cat >"$WM_RTPROJ/x/r.jsonl" <<'EOF'
{"type":"assistant","message":{"model":"claude-opus-5-5","usage":{"input_tokens":2,"output_tokens":1}}}
EOF
out="$(BOSS_CLAUDE_PROJECTS_DIR="$WM_RTPROJ" run_lib_state "$WM_ST3" model_native_confirm "$WM_SF3" \
  '{"name":"claude-opus","kind":"claude","start":"herdr","model":"opus","effort":"high"}')"
check_eq "retrigger model: corrected runner confirms" "confirmed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "retrigger model: matched full id" "claude-opus-5-5" "$(printf '%s' "$out" | jq -r '.model')"

WM_SF3B="$WM_ST3/applies/$(run_lib sha1_hex "$WM_P3")-retrigger-same.json"
jq -n --arg p "$WM_P3" '{change:"retrigger-same",project:$p,agent:"apply-retrigger-same",
  pane_id:"p-retgs",tab_id:"t-retgs",workspace_id:"ws-1",transport:"herdr",kind:"claude",
  runner:"claude-opus",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",
  boss_cwd:$p,boss_cross_workspace:false,boss_cross_project:false,parked:false,
  apply_cmd:"/opsx:apply retrigger-same",yield:"y",lessons:"",
  started_at:(now|strftime("%Y-%m-%dT%H:%M:%S%z")),
  model:{declared:"opus",effort_declared:null,expect:["claude-opus-*"],status:"mismatch",
    mismatch_reported:true,stop_reason:"model_mismatch",confirmed:"claude-opus-5-5",
    billing:"quota",provider:"anthropic"}}' >"$WM_SF3B"
bash -c 'exec -a boss-waiter sleep 30' &
WM_DUMMY3B=$!
jq --argjson pid "$WM_DUMMY3B" '.waiter_pid = $pid' "$WM_SF3B" >"$WM_SF3B.tmp" && mv "$WM_SF3B.tmp" "$WM_SF3B"
out="$(HERDR_LIVE_PANES="p-retgs p-boss" \
  HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
  BOSS_CONFIG="$WM_CONF" run_boss_state "$WM_ST3" retrigger retrigger-same --project "$WM_P3")"
check_eq "retrigger same: status" "retriggered" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "retrigger same: declared kept" "opus" "$(jq -r '.model.declared' "$WM_SF3B")"
check_eq "retrigger same: expect kept" '["claude-opus-*"]' "$(jq -c '.model.expect' "$WM_SF3B")"
check_eq "retrigger same: report cleared" "false" "$(jq -r '.model.mismatch_reported // false' "$WM_SF3B")"
check_eq "retrigger same: stop_reason cleared" "" "$(jq -r '.model.stop_reason // ""' "$WM_SF3B")"
kill "$WM_DUMMY3B" 2>/dev/null; wait "$WM_DUMMY3B" 2>/dev/null || true

# 85. Nameless Explorer wake metadata, boss_wakeup_check pane fallback and the
# doctor warning.
WM_PN="$TMP/wm-project-nameless"; make_project "$WM_PN"
make_change "$WM_PN" nameless '- [ ] 1.1 Code.'
WM_STN="$TMP/wm-state-nameless"; mkdir -p "$WM_STN/applies" "$WM_STN/bosses" "$WM_STN/cycles"
jq -n '{workspace_id:"ws-1",pane_id:"p-boss",agent:"boss-ws-1"}' >"$WM_STN/bosses/ws-1.json"
WM_SFN="$WM_STN/applies/$(run_lib sha1_hex "$WM_PN")-nameless.json"
jq -n --arg p "$WM_PN" '{change:"nameless",project:$p,agent:"apply-nameless",
  pane_id:"p-apply",tab_id:"t-apply",workspace_id:"ws-1",transport:"herdr",
  boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",boss_cwd:$p,
  boss_cross_workspace:false,boss_cross_project:false,parked:false,waiter_pid:null}' >"$WM_SFN"
WM_NAG="$(jq -nc --arg p "$WM_PN" '[{pane_id:"p-boss",workspace_id:"ws-1",cwd:$p}]')"
out="$(HERDR_AGENTS_JSON="$WM_NAG" run_lib boss_target_meta p-boss)"
check_eq "nameless target meta: name null" "null" "$(printf '%s' "$out" | jq -r '.name')"
check_eq "nameless target meta: pane kept" "p-boss" "$(printf '%s' "$out" | jq -r '.pane_id')"
check_eq "nameless target meta: workspace kept" "ws-1" "$(printf '%s' "$out" | jq -r '.workspace_id')"
WM_EVN="$WM_STN/cycles/$(run_lib sha1_hex "$WM_PN")-nameless.events.jsonl"
HERDR_AGENTS_JSON="$WM_NAG" run_lib_state "$WM_STN" boss_record_wake_event \
  "$WM_EVN" nameless "$WM_PN" p-boss idle >/dev/null
if jq -e 'select(.event == "wake") | (.name == null and .pane == "p-boss")' \
    "$WM_EVN" >/dev/null 2>&1; then ok; else bad "nameless wake event: missing null name/pane"; fi
out="$(HERDR_AGENTS_JSON="$WM_NAG" run_lib_state "$WM_STN" boss_wakeup_check ws-1)"
check_eq "nameless wakeup check: reachable via pane" "true" "$(printf '%s' "$out" | jq -r '.boss_reachable')"
check_eq "nameless wakeup check: pane kept" "p-boss" "$(printf '%s' "$out" | jq -r '.boss_pane')"
doctor="$(HERDR_AGENTS_JSON="$WM_NAG" HERDR_PANES_JSON="$PANES_MATCH" BOSS_CONFIG="$WM_CONF" \
  run_boss_state "$WM_STN" doctor --project "$WM_PN" --json 2>/dev/null)"
check_eq "nameless doctor: registry warns" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_registry") | .status')"
check_contains "nameless doctor: registry hint" "nameless" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="boss_registry") | .hint')"
check_eq "nameless doctor: wake target warns" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="wake_target") | .status')"
check_contains "nameless doctor: wake hint" "nameless" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="wake_target") | .hint')"

# 86. The shared skill text, README docs and rollout note name the contract.
WM_SKILL="$(cat "$ROOT/vision/SKILL.md")"
WM_BOSS="$(cat "$ROOT/boss/SKILL.md")"
WM_README="$(cat "$ROOT/README.md")"
WM_CHANGELOG="$(cat "$ROOT/CHANGELOG.md")"
for docname in vision boss; do
  if [ "$docname" = "vision" ]; then WM_DOC="$WM_SKILL"; else WM_DOC="$WM_BOSS"; fi
  check_contains "waiter mute docs ($docname): wait proves process" \
    "proves the waiter process lives, not that a wake will arrive" "$WM_DOC"
  check_contains "waiter mute docs ($docname): mismatch flag" "model.mismatch_reported" "$WM_DOC"
  check_contains "waiter mute docs ($docname): one agent wait" "one \`herdr agent wait\`" "$WM_DOC"
  check_contains "waiter mute docs ($docname): config frozen" \
    "does not reach a running apply" "$WM_DOC"
  check_contains "waiter mute docs ($docname): frozen declaration" "frozen declaration" "$WM_DOC"
  check_contains "waiter mute docs ($docname): new dispatch" "new dispatch" "$WM_DOC"
done
check_contains "waiter mute docs (readme): rollout" "restart running native waiters" "$WM_README"
check_contains "waiter mute docs (readme): finish retrigger" "finish/retrigger" "$WM_README"
check_contains "waiter mute docs (readme): full-id rule" "Native Claude full-id rule" "$WM_README"
check_contains "waiter mute docs (readme): expect fnmatch" "fnmatch" "$WM_README"
check_contains "waiter mute docs (changelog): rollout" "restart running native waiters" "$WM_CHANGELOG"
check_contains "waiter mute docs (changelog): finish retrigger" "finish/retrigger" "$WM_CHANGELOG"

WM_DOC_TOML="$TMP/wm-readme-models.toml"
if python3 - "$ROOT/README.md" "$WM_DOC_TOML" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
blocks = re.findall(r"```toml\n(.*?)```", text, re.S)
match = [b for b in blocks if '[models."opus"]' in b]
if not match:
    sys.exit("no model toml block")
open(sys.argv[2], "w", encoding="utf-8").write(match[0])
PY
then ok; else bad "waiter mute docs: no model toml block"; fi
if python3 - "$WM_DOC_TOML" <<'PY'
import sys, tomllib
data = tomllib.load(open(sys.argv[1], "rb"))
assert data["models"]["opus"]["expect"] == ["claude-opus-*"]
assert data["models"]["opus"]["vendor"] == "anthropic"
assert data["models"]["deepseek/deepseek-flash"]["vendor"] == "deepseek"
PY
then ok; else bad "waiter mute docs: model snippet does not parse"; fi
WM_DOC_CFG="$(BOSS_CONFIG="$WM_DOC_TOML" run_boss config-json 2>/dev/null)"
check_eq "waiter mute docs: model snippet validates" "" \
  "$(BOSS_CONFIG="$WM_DOC_TOML" run_lib model_config_validate "$WM_DOC_CFG" 2>&1)"

# 87. P2 review fixes: changed-model usage merge, live ACP refusal with
# new-dispatch guidance, and the worktree nameless Explorer fallback.
WM_WTP="$TMP/wm-project-wt-nameless"; make_git_project "$WM_WTP"
make_change "$WM_WTP" wt-nameless '- [ ] 1.1 Code.'
WM_WTREE="$TMP/wm-wt-nameless"; mkdir -p "$WM_WTREE"
make_change "$WM_WTREE" wt-nameless '- [ ] 1.1 Code.'
WM_WTST="$TMP/wm-state-wt-nameless"; mkdir -p "$WM_WTST/applies" "$WM_WTST/bosses" "$WM_WTST/cycles"
jq -n '{workspace_id:"ws-base",pane_id:"p-boss",agent:"boss-base"}' >"$WM_WTST/bosses/ws-base.json"
WM_SFW="$WM_WTST/applies/$(run_lib sha1_hex "$WM_WTP")-wt-nameless.json"
jq -n --arg p "$WM_WTP" --arg wt "$WM_WTREE" '{change:"wt-nameless",project:$p,agent:"apply-wt-nameless",
  pane_id:"p-apply-wt",tab_id:"t-apply-wt",workspace_id:"ws-wt",
  worktree:$wt,branch:"boss/wt-nameless",
  worktree_workspace:"ws-wt",transport:"herdr",boss:"boss-base",
  boss_pane:"p-boss",boss_workspace:"ws-base",boss_cwd:$p,
  boss_cross_workspace:true,boss_cross_project:false,parked:false,waiter_pid:null}' >"$WM_SFW"
WM_WTAG="$(jq -nc --arg p "$WM_WTP" '[{pane_id:"p-boss",workspace_id:"ws-base",cwd:$p}]')"
out="$(HERDR_AGENTS_JSON="$WM_WTAG" run_lib_state "$WM_WTST" boss_wakeup_check ws-wt boss-base p-boss)"
check_eq "worktree nameless wakeup: reachable" "true" "$(printf '%s' "$out" | jq -r '.boss_reachable')"
check_eq "worktree nameless wakeup: pane" "p-boss" "$(printf '%s' "$out" | jq -r '.boss_pane')"
out="$(HERDR_AGENTS_JSON="$WM_WTAG" run_lib_state "$WM_WTST" boss_wakeup_check ws-wt boss-base)"
check_eq "worktree nameless wakeup: registry by dispatcher" "true" "$(printf '%s' "$out" | jq -r '.boss_reachable')"
out="$(HERDR_AGENTS_JSON="$WM_WTAG" HERDR_PANES_JSON="$PANES_MATCH" BOSS_CONFIG="$WM_CONF" \
  run_boss_state "$WM_WTST" status wt-nameless --project "$WM_WTP" --json 2>/dev/null)"
check_eq "worktree nameless status: reachable" "true" "$(printf '%s' "$out" | jq -r '.boss_reachable')"
check_eq "worktree nameless status: pane" "p-boss" "$(printf '%s' "$out" | jq -r '.boss_pane')"
out="$(HERDR_AGENTS_JSON="$WM_WTAG" HERDR_PANES_JSON="$PANES_MATCH" BOSS_CONFIG="$WM_CONF" \
  run_boss_state "$WM_WTST" review wt-nameless --project "$WM_WTP" --json 2>/dev/null)"
check_eq "worktree nameless review: reachable" "true" "$(printf '%s' "$out" | jq -r '.boss_reachable')"
check_eq "worktree nameless review: pane" "p-boss" "$(printf '%s' "$out" | jq -r '.boss_pane')"

# Doctor's legacy fallback without a recorded boss_pane must use the boss
# workspace (.boss_workspace), not the worktree .workspace_id.
WM_WTSTD="$TMP/wm-state-wt-nameless-doctor"; mkdir -p "$WM_WTSTD/applies" "$WM_WTSTD/bosses" "$WM_WTSTD/cycles"
jq -n '{workspace_id:"ws-base",pane_id:"p-boss",agent:"boss-base"}' >"$WM_WTSTD/bosses/ws-base.json"
jq -n --arg p "$WM_WTP" --arg wt "$WM_WTREE" '{change:"wt-nameless-doc",project:$p,agent:"apply-wt-nameless",
  pane_id:"p-apply-wt",tab_id:"t-apply-wt",workspace_id:"ws-wt",
  worktree:$wt,branch:"boss/wt-nameless",
  worktree_workspace:"ws-wt",transport:"herdr",boss:"boss-base",
  boss_pane:null,boss_workspace:"ws-base",boss_cwd:$p,
  boss_cross_workspace:true,boss_cross_project:false,parked:false,waiter_pid:null}' \
  >"$WM_WTSTD/applies/$(run_lib sha1_hex "$WM_WTP")-wt-nameless-doc.json"
doctor="$(HERDR_AGENTS_JSON="$WM_WTAG" HERDR_PANES_JSON="$PANES_MATCH" BOSS_CONFIG="$WM_CONF" \
  run_boss_state "$WM_WTSTD" doctor --project "$WM_WTP" --json 2>/dev/null)"
check_eq "worktree nameless doctor: wake target warns" "warn" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="wake_target") | .status')"
check_contains "worktree nameless doctor: hint names nameless" "nameless" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="wake_target") | .hint')"
check_not_contains "worktree nameless doctor: not called unreachable" "not unreachable" \
  "$(printf '%s' "$doctor" | jq -r '.checks[] | select(.id=="wake_target") | .hint')"

# Live ACP changed-model retrigger refuses with explicit new-dispatch
# guidance and leaves the running supervisor and state declaration untouched.
WM_APP="$TMP/wm-acp-model-project"; make_project "$WM_APP"
make_change "$WM_APP" acp-model-change '- [ ] 1.1 Code.'
WM_APCONF="$TMP/wm-acp-model.toml"; acp_config "$WM_APCONF" "$WM_APP"
WM_APCONF_B="$TMP/wm-acp-model-b.toml"
sed 's/model = "model-a"/model = "model-b"/' "$WM_APCONF" >"$WM_APCONF_B"
WM_APST="$TMP/wm-acp-model-state"; mkdir -p "$WM_APST"
FAKE_ACP_MODE=allow HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$WM_APCONF" \
  run_boss_state "$WM_APST" dispatch acp-model-change --project acp-test --runner opencode-acp >/dev/null
WM_APSF="$(acp_state "$WM_APST" "$WM_APP" acp-model-change)"
acp_wait_stop "$WM_APSF" || bad "acp changed model: dispatch did not settle"
acp_wait_phase "$WM_APSF" idle || true
WM_APEV="$(acp_events_file "$WM_APST" "$WM_APP" acp-model-change)"
WM_APPROMPTS="$(acp_count "$WM_APEV" acp_prompt)"
WM_AP_BEFORE="$(jq -c '{model:.model,acp_model:.acp.model,last_state:.last_state,status:.acp.phase}' "$WM_APSF")"
err="$(FAKE_ACP_MODE=allow HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$WM_APCONF_B" \
  run_boss_fail_state "$WM_APST" retrigger acp-model-change --project acp-test 2>&1)"
check_contains "acp changed model: refusal code" "model_change_requires_dispatch" "$err"
check_contains "acp changed model: new dispatch guidance" "new dispatch" "$err"
check_contains "acp changed model: dispatch command" "boss dispatch acp-model-change" "$err"
check_eq "acp changed model: state unchanged" "$WM_AP_BEFORE" \
  "$(jq -c '{model:.model,acp_model:.acp.model,last_state:.last_state,status:.acp.phase}' "$WM_APSF")"
sleep 0.3
check_eq "acp changed model: no extra prompt" "$WM_APPROMPTS" "$(acp_count "$WM_APEV" acp_prompt)"
HERDR_AGENTS_JSON="$ACP_AGENTS" BOSS_CONFIG="$WM_APCONF" \
  run_boss_state "$WM_APST" finish acp-model-change --project acp-test >/dev/null 2>&1 || true
kill_acp_supervisor "$WM_APSF" 2>/dev/null || true


# -------------------------------------------------- boss-review-wake ---
# 88. Review start arms a one-shot waiter with its sidecar, reports wake
# armed/none, wakes once with the verdict and review file, reuses while working
# without a prompt, starts the next round after idle, and uses the explicit
# model vendor map.
RW_PROJ="$TMP/review-wake-project"
make_git_project "$RW_PROJ"
make_change "$RW_PROJ" review-wake '- [ ] 1.1 Code.'
plan_commit "$RW_PROJ" review-wake >/dev/null
RW_SHA="$(git -C "$RW_PROJ" rev-parse HEAD)"
RW_CONF="$TMP/review-wake.toml"
cat >"$RW_CONF" <<EOF
default = "native-boss"

[projects]
rw = "$RW_PROJ"

[roles]
review = "review-deepseek-tab"

[runners.native-boss]
kind = "opencode"
args = []

[runners.review-deepseek-tab]
kind = "opencode"
model = "deepseek/deepseek-flash"
variant = "max"
agent = "boss-review"

[models."deepseek/deepseek-flash"]
provider = "deepseek"
vendor = "deepseek"
billing = "free"
EOF
rw_make_state() {
  local st="$1" sf
  mkdir -p "$st"
  make_review_state "$st" "$RW_PROJ" review-wake
  sf="$st/applies/$(run_lib sha1_hex "$RW_PROJ")-review-wake.json"
  jq --arg p "$RW_PROJ" '. + {
    model:{status:"confirmed",declared:"deepseek/deepseek-flash",confirmed:"deepseek/deepseek-flash",provider:"deepseek"},
    boss:"boss-rw",boss_pane:"p-boss-rw",boss_workspace:"ws-1",boss_cwd:$p,
    boss_cross_workspace:false,boss_cross_project:false}' "$sf" >"$sf.tmp" && mv "$sf.tmp" "$sf"
}

# Creation arms a real detached waiter (the test setsid stub runs it in the
# background), reports armed, and writes the full review sidecar.
RW_STATE_ARM="$TMP/review-wake-arm-state"; rw_make_state "$RW_STATE_ARM"
RW_TAB="$TMP/rw-arm-tab.log"; RW_START="$TMP/rw-arm-start.log"; RW_PROMPT="$TMP/rw-arm-prompt.log"
: >"$RW_TAB"; : >"$RW_START"; : >"$RW_PROMPT"
out="$(BOSS_TEST_SETSID_BACKGROUND=1 BOSS_CONFIG="$RW_CONF" HERDR_TAB_CREATE_LOG="$RW_TAB" \
  HERDR_AGENT_START_LOG="$RW_START" HERDR_PROMPT_LOG="$RW_PROMPT" \
  HERDR_AGENT_SESSION_ID=ses-rw-arm HERDR_AGENT_STATUS=working \
  HERDR_LIVE_PANES=pane-review-review-wake \
  run_boss_state "$RW_STATE_ARM" review start review-wake --project "$RW_PROJ" --json)"
check_eq "review wake arm: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "review wake arm: wake armed" "armed" "$(printf '%s' "$out" | jq -r '.wake')"
check_eq "review wake arm: no warning" "null" "$(printf '%s' "$out" | jq -r '.warning')"
check_eq "review wake arm: review vendor" "deepseek" "$(printf '%s' "$out" | jq -r '.review_vendor')"
check_eq "review wake arm: apply vendor" "deepseek" "$(printf '%s' "$out" | jq -r '.apply_vendor')"
check_eq "review wake arm: same vendor gap" "same_vendor" "$(printf '%s' "$out" | jq -r '.gap')"
check_eq "review wake arm: not independent" "false" "$(printf '%s' "$out" | jq -r '.independent')"
RW_SIDE_ARM="$(printf '%s' "$out" | jq -r '.sidecar')"
check_eq "review wake sidecar: role" "review" "$(jq -r '.role' "$RW_SIDE_ARM")"
check_eq "review wake sidecar: round" "1" "$(jq -r '.round' "$RW_SIDE_ARM")"
check_eq "review wake sidecar: reviewed sha" "$RW_SHA" "$(jq -r '.reviewed_sha' "$RW_SIDE_ARM")"
check_eq "review wake sidecar: review root" "$RW_PROJ" "$(jq -r '.review_root' "$RW_SIDE_ARM")"
check_eq "review wake sidecar: dispatcher" "boss-rw" "$(jq -r '.boss' "$RW_SIDE_ARM")"
check_eq "review wake sidecar: dispatcher pane" "p-boss-rw" "$(jq -r '.boss_pane' "$RW_SIDE_ARM")"
check_eq "review wake sidecar: dispatcher workspace" "ws-1" "$(jq -r '.boss_workspace' "$RW_SIDE_ARM")"
check_eq "review wake sidecar: dispatcher cwd" "$RW_PROJ" "$(jq -r '.boss_cwd' "$RW_SIDE_ARM")"
check_eq "review wake sidecar: cross workspace" "false" "$(jq -r '.boss_cross_workspace' "$RW_SIDE_ARM")"
RW_MD_REL="$(jq -r '.review_md' "$RW_SIDE_ARM")"
RW_JSON_REL="$(jq -r '.review_file' "$RW_SIDE_ARM")"
check_eq "review wake sidecar: json path" "reviews/${RW_SHA}-independent.json" "$RW_JSON_REL"
check_eq "review wake sidecar: md path" "reviews/${RW_SHA}-independent.md" "$RW_MD_REL"
# The prompt names the same verdict/file callback the handler reads.
check_contains "review prompt: callback" "callback" "$(cat "$RW_PROMPT")"
check_contains "review prompt: verdict callback json" "$RW_PROJ/$RW_JSON_REL" "$(cat "$RW_PROMPT")"
check_contains "review prompt: review file callback md" "$RW_PROJ/$RW_MD_REL" "$(cat "$RW_PROMPT")"
check_contains "review prompt: wake once wording" "wakes the Explorer once with the verdict from" "$(cat "$RW_PROMPT")"
RW_ARM_PID="$(jq -r '.waiter_pid // empty' "$RW_SIDE_ARM")"
check_eq "review wake arm: waiter pid recorded" "1" \
  "$([ -n "$RW_ARM_PID" ] && printf 1 || printf 0)"
check_eq "review wake arm: waiter alive" "1" \
  "$(kill -0 "$RW_ARM_PID" 2>/dev/null && printf 1 || printf 0)"
kill "$RW_ARM_PID" 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
  kill -0 "$RW_ARM_PID" 2>/dev/null || break
  sleep 0.05
done

# The real review waiter wakes once with the verdict and both report paths,
# exits, and a second run for the same round sends no wake.
mkdir -p "$RW_PROJ/reviews"
printf '{"verdict":"findings","findings":[{"severity":"P2","file":"x","line":1}],"reviewed_sha":"%s"}\n' \
  "$RW_SHA" >"$RW_PROJ/$RW_JSON_REL"
printf '# Independent review by deepseek - not a verdict\n' >"$RW_PROJ/$RW_MD_REL"
RW_BOSS_AGENTS="$(jq -nc --arg p "$RW_PROJ" \
  '[{name:"boss-rw",pane_id:"p-boss-rw",workspace_id:"ws-1",cwd:$p}]')"
RW_WAKE_LOG="$TMP/rw-wake-prompt.log"; : >"$RW_WAKE_LOG"
RW_EVENTS="$RW_STATE_ARM/cycles/$(run_lib sha1_hex "$RW_PROJ")-review-wake.events.jsonl"
rw_run_waiter() {
  env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$RW_CONF" BOSS_STATE_DIR="$RW_STATE_ARM" \
    HERDR_AGENT_STATUS=idle HERDR_LIVE_PANES=pane-review-review-wake \
    HERDR_AGENTS_JSON="$RW_BOSS_AGENTS" HERDR_PROMPT_LOG="$RW_WAKE_LOG" \
    "$BIN/deadline" 5 bash "$ROOT/runtime/bin/boss-waiter" "$RW_SIDE_ARM" >/dev/null 2>&1
}
rw_rc=0; rw_run_waiter || rw_rc=$?
check_eq "review waiter: single run exits ok" "0" "$rw_rc"
check_eq "review waiter: one wake event" "1" "$(acp_count "$RW_EVENTS" wake)"
check_eq "review waiter: wake state" "review" \
  "$(jq -r 'select(.event=="wake") | .state' "$RW_EVENTS" 2>/dev/null | head -n 1)"
check_contains "review waiter: wake names verdict" "Verdict: findings" "$(cat "$RW_WAKE_LOG")"
check_contains "review waiter: wake names verdict file" "$RW_JSON_REL" "$(cat "$RW_WAKE_LOG")"
check_contains "review waiter: wake names review file" "$RW_MD_REL" "$(cat "$RW_WAKE_LOG")"
check_contains "review waiter: wake targets dispatcher" "boss-rw" "$(cat "$RW_WAKE_LOG")"
check_eq "review waiter: wake round recorded" "1" "$(jq -r '.wake_round' "$RW_SIDE_ARM")"
: >"$RW_WAKE_LOG"
rw_rc=0; rw_run_waiter || rw_rc=$?
check_eq "review waiter: second run exits ok" "0" "$rw_rc"
check_eq "review waiter: no second wake event" "1" "$(acp_count "$RW_EVENTS" wake)"
check_eq "review waiter: no second wake prompt" "" "$(cat "$RW_WAKE_LOG")"

# When no waiter can be armed, review start reports wake none and a warning in
# JSON and text output.
RW_STATE_NONE="$TMP/review-wake-none-state"; rw_make_state "$RW_STATE_NONE"
RW_PROMPT_NONE="$TMP/rw-none-prompt.log"; : >"$RW_PROMPT_NONE"
out="$(BOSS_CONFIG="$RW_CONF" HERDR_PROMPT_LOG="$RW_PROMPT_NONE" \
  HERDR_AGENT_SESSION_ID=ses-rw-none HERDR_LIVE_PANES=pane-review-review-wake \
  run_boss_state "$RW_STATE_NONE" review start review-wake --project "$RW_PROJ" --json)"
check_eq "review wake none: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "review wake none: wake" "none" "$(printf '%s' "$out" | jq -r '.wake')"
check_contains "review wake none: warning field" "could not be armed" \
  "$(printf '%s' "$out" | jq -r '.warning // empty')"
RW_STATE_NONE_TXT="$TMP/review-wake-none-text-state"; rw_make_state "$RW_STATE_NONE_TXT"
: >"$RW_PROMPT_NONE"
outtxt="$(BOSS_CONFIG="$RW_CONF" HERDR_PROMPT_LOG="$RW_PROMPT_NONE" \
  HERDR_AGENT_SESSION_ID=ses-rw-none-txt HERDR_LIVE_PANES=pane-review-review-wake \
  run_boss_state "$RW_STATE_NONE_TXT" review start review-wake --project "$RW_PROJ")"
check_contains "review wake none text: wake line" "wake: none" "$outtxt"
check_contains "review wake none text: warning line" \
  "warning: the review wake waiter could not be armed" "$outtxt"

# Reuse while the reviewer is working: a second start sends no prompt and
# keeps the existing waiter; after the reviewer is idle the next round prompts
# the same session for the new SHA.
RW_STATE_REUSE="$TMP/review-wake-reuse-state"; rw_make_state "$RW_STATE_REUSE"
RW_REPROMPT="$TMP/rw-reuse-prompt.log"; : >"$RW_REPROMPT"
out="$(BOSS_CONFIG="$RW_CONF" HERDR_PROMPT_LOG="$RW_REPROMPT" \
  HERDR_TAB_CREATE_LOG="$TMP/rw-reuse-tab.log" HERDR_AGENT_START_LOG="$TMP/rw-reuse-start.log" \
  HERDR_AGENT_SESSION_ID=ses-rw-reuse HERDR_LIVE_PANES=pane-review-review-wake \
  run_boss_state "$RW_STATE_REUSE" review start review-wake --project "$RW_PROJ" --json)"
check_eq "review reuse setup: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "review reuse setup: one prompt" "1" "$(grep -c '^agent prompt ' "$RW_REPROMPT" || true)"
RW_SIDE_REUSE="$(printf '%s' "$out" | jq -r '.sidecar')"
RW_REUSE_AGENTS="$(jq -nc --arg p "$RW_PROJ" \
  '[{name:"review-review-wake",pane_id:"pane-review-review-wake",tab_id:"tab-review-review-wake",workspace_id:"ws-1",cwd:$p,agent_session:{value:"ses-rw-reuse"}}]')"
bash -c 'exec -a boss-waiter sleep 30' &
RW_DUMMY=$!
jq --argjson pid "$RW_DUMMY" '.waiter_pid = $pid' "$RW_SIDE_REUSE" >"$RW_SIDE_REUSE.tmp" \
  && mv "$RW_SIDE_REUSE.tmp" "$RW_SIDE_REUSE"
out="$(BOSS_CONFIG="$RW_CONF" HERDR_AGENTS_JSON="$RW_REUSE_AGENTS" \
  HERDR_LIVE_PANES=pane-review-review-wake HERDR_AGENT_STATUS=working \
  HERDR_PROMPT_LOG="$RW_REPROMPT" \
  run_boss_state "$RW_STATE_REUSE" review start review-wake --project "$RW_PROJ" --json)"
check_eq "review reuse working: status" "reused" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "review reuse working: still one prompt after double call" "1" \
  "$(grep -c '^agent prompt ' "$RW_REPROMPT" || true)"
check_eq "review reuse working: wake armed" "armed" "$(printf '%s' "$out" | jq -r '.wake')"
check_eq "review reuse working: waiter kept" "$RW_DUMMY" "$(jq -r '.waiter_pid' "$RW_SIDE_REUSE")"
check_eq "review reuse working: round kept" "1" "$(jq -r '.round' "$RW_SIDE_REUSE")"
check_eq "review reuse working: reviewed sha kept" "$RW_SHA" \
  "$(jq -r '.reviewed_sha' "$RW_SIDE_REUSE")"
check_eq "review reuse working: old waiter alive" "1" \
  "$(kill -0 "$RW_DUMMY" 2>/dev/null && printf 1 || printf 0)"
kill "$RW_DUMMY" 2>/dev/null || true
printf 'fix\n' >>"$RW_PROJ/README.md"
git -C "$RW_PROJ" add README.md
git -C "$RW_PROJ" commit -qm "fix after review"
RW_SHA2="$(git -C "$RW_PROJ" rev-parse HEAD)"
jq '.wake_round = 1' "$RW_SIDE_REUSE" >"$RW_SIDE_REUSE.tmp" && mv "$RW_SIDE_REUSE.tmp" "$RW_SIDE_REUSE"
: >"$RW_REPROMPT"
out="$(BOSS_CONFIG="$RW_CONF" HERDR_AGENTS_JSON="$RW_REUSE_AGENTS" \
  HERDR_LIVE_PANES=pane-review-review-wake HERDR_AGENT_STATUS=idle \
  HERDR_PROMPT_LOG="$RW_REPROMPT" \
  run_boss_state "$RW_STATE_REUSE" review start review-wake --project "$RW_PROJ" --json)"
check_eq "review next round: status" "reused" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "review next round: wake none" "none" "$(printf '%s' "$out" | jq -r '.wake')"
check_eq "review next round: one prompt" "1" "$(grep -c '^agent prompt ' "$RW_REPROMPT" || true)"
check_contains "review next round: prompts same pane" "pane-review-review-wake" "$(cat "$RW_REPROMPT")"
check_contains "review next round: prompts new sha file" "reviews/${RW_SHA2}-independent.md" "$(cat "$RW_REPROMPT")"
check_eq "review next round: sidecar round" "2" "$(jq -r '.round' "$RW_SIDE_REUSE")"
check_eq "review next round: sidecar reviewed sha" "$RW_SHA2" \
  "$(jq -r '.reviewed_sha' "$RW_SIDE_REUSE")"
check_eq "review next round: sidecar json path" "reviews/${RW_SHA2}-independent.json" \
  "$(jq -r '.review_file' "$RW_SIDE_REUSE")"
check_eq "review next round: sidecar md path" "reviews/${RW_SHA2}-independent.md" \
  "$(jq -r '.review_md' "$RW_SIDE_REUSE")"
check_eq "review next round: sidecar session kept" "ses-rw-reuse" \
  "$(jq -r '.session_id' "$RW_SIDE_REUSE")"
check_eq "review next round: old wake round kept" "1" \
  "$(jq -r '.wake_round' "$RW_SIDE_REUSE")"

# A same-SHA next round must not take the previous round's verdict file on
# the fast path; the waiter waits for activity and wakes with the new verdict.
RW_BASE_STATE="$TMP/review-wake-base-state"; rw_make_state "$RW_BASE_STATE"
RW_BASE_PROMPT="$TMP/rw-base-prompt.log"; : >"$RW_BASE_PROMPT"
out="$(BOSS_CONFIG="$RW_CONF" HERDR_PROMPT_LOG="$RW_BASE_PROMPT" \
  HERDR_TAB_CREATE_LOG="$TMP/rw-base-tab.log" HERDR_AGENT_START_LOG="$TMP/rw-base-start.log" \
  HERDR_AGENT_SESSION_ID=ses-rw-base HERDR_AGENT_STATUS=working \
  HERDR_LIVE_PANES=pane-review-review-wake \
  run_boss_state "$RW_BASE_STATE" review start review-wake --project "$RW_PROJ" --json)"
check_eq "round baseline setup: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
RW_BASE_SIDE="$(printf '%s' "$out" | jq -r '.sidecar')"
RW_BASE_SHA="$(git -C "$RW_PROJ" rev-parse HEAD)"
RW_BASE_JSON="reviews/${RW_BASE_SHA}-independent.json"
RW_BASE_MD="reviews/${RW_BASE_SHA}-independent.md"
mkdir -p "$RW_PROJ/reviews"
printf '{"verdict":"clean","findings":[],"reviewed_sha":"%s"}\n' "$RW_BASE_SHA" >"$RW_PROJ/$RW_BASE_JSON"
printf '# old review round\n' >"$RW_PROJ/$RW_BASE_MD"
RW_BASE_AGENTS="$(jq -nc --arg p "$RW_PROJ" '[
  {name:"review-review-wake",pane_id:"pane-review-review-wake",tab_id:"tab-review-review-wake",
   workspace_id:"ws-1",cwd:$p,agent_session:{value:"ses-rw-base"}},
  {name:"boss-rw",pane_id:"p-boss-rw",workspace_id:"ws-1",cwd:$p}
]')"
RW_BASE_STATUS="$TMP/rw-base-status"; printf 'idle\n' >"$RW_BASE_STATUS"
RW_BASE_WAKE="$TMP/rw-base-wake-prompt.log"; : >"$RW_BASE_WAKE"
RW_BASE_EVENTS="$RW_BASE_STATE/cycles/$(run_lib sha1_hex "$RW_PROJ")-review-wake.events.jsonl"
out="$(BOSS_TEST_SETSID_BACKGROUND=1 BOSS_CONFIG="$RW_CONF" \
  HERDR_AGENTS_JSON="$RW_BASE_AGENTS" HERDR_PROMPT_LOG="$RW_BASE_WAKE" \
  HERDR_AGENT_STATUS_FILE="$RW_BASE_STATUS" HERDR_LIVE_PANES=pane-review-review-wake \
  run_boss_state "$RW_BASE_STATE" review start review-wake --project "$RW_PROJ" --json)"
check_eq "round baseline next: status" "reused" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "round baseline next: round" "2" "$(jq -r '.round' "$RW_BASE_SIDE")"
check_eq "round baseline next: wake armed" "armed" "$(printf '%s' "$out" | jq -r '.wake')"
check_eq "round baseline next: baseline recorded" "true" \
  "$(jq -r '.review_baseline.exists' "$RW_BASE_SIDE")"
sleep 0.2
check_eq "round baseline next: no immediate stale wake" "0" \
  "$(acp_count "$RW_BASE_EVENTS" wake)"
printf 'working\n' >"$RW_BASE_STATUS"
RW_BASE_GATE=0
i=0
while [ "$i" -lt 100 ]; do
  if grep -qs "review gate: activity observed" "$RW_BASE_STATE"/logs/*.log 2>/dev/null; then
    RW_BASE_GATE=1; break
  fi
  sleep 0.05
  i=$((i + 1))
done
check_eq "round baseline next: waiter waited for activity" "1" "$RW_BASE_GATE"
printf '{"verdict":"findings","findings":[{"severity":"P2","file":"x","line":2}],"reviewed_sha":"%s"}\n' \
  "$RW_BASE_SHA" >"$RW_PROJ/$RW_BASE_JSON"
printf '# new review round\n' >"$RW_PROJ/$RW_BASE_MD"
printf 'idle\n' >"$RW_BASE_STATUS"
acp_wait_event "$RW_BASE_EVENTS" wake 100 || true
check_eq "round baseline next: one wake" "1" "$(acp_count "$RW_BASE_EVENTS" wake)"
check_contains "round baseline next: new verdict" "Verdict: findings" "$(cat "$RW_BASE_WAKE")"
check_not_contains "round baseline next: not old verdict" "Verdict: clean" "$(cat "$RW_BASE_WAKE")"
check_eq "round baseline next: wake round" "2" "$(jq -r '.wake_round' "$RW_BASE_SIDE")"
RW_BASE_PID="$(jq -r '.waiter_pid // empty' "$RW_BASE_SIDE")"
if [ -n "$RW_BASE_PID" ]; then kill "$RW_BASE_PID" 2>/dev/null || true; fi

# Concurrent starts for one working review round claim one waiter.
RW_CONC_STATE="$TMP/review-wake-conc-state"; rw_make_state "$RW_CONC_STATE"
RW_CONC_PROMPT="$TMP/rw-conc-prompt.log"; : >"$RW_CONC_PROMPT"
out="$(BOSS_CONFIG="$RW_CONF" HERDR_PROMPT_LOG="$RW_CONC_PROMPT" \
  HERDR_TAB_CREATE_LOG="$TMP/rw-conc-tab.log" HERDR_AGENT_START_LOG="$TMP/rw-conc-start.log" \
  HERDR_AGENT_SESSION_ID=ses-rw-conc HERDR_AGENT_STATUS=working \
  HERDR_LIVE_PANES=pane-review-review-wake \
  run_boss_state "$RW_CONC_STATE" review start review-wake --project "$RW_PROJ" --json)"
check_eq "concurrent start setup: status" "started" "$(printf '%s' "$out" | jq -r '.status')"
RW_CONC_SIDE="$(printf '%s' "$out" | jq -r '.sidecar')"
RW_CONC_AGENTS="$(jq -nc --arg p "$RW_PROJ" '[
  {name:"review-review-wake",pane_id:"pane-review-review-wake",tab_id:"tab-review-review-wake",
   workspace_id:"ws-1",cwd:$p,agent_session:{value:"ses-rw-conc"}},
  {name:"boss-rw",pane_id:"p-boss-rw",workspace_id:"ws-1",cwd:$p}
]')"
check_eq "concurrent start setup: no waiter pid" "null" "$(jq -r '.waiter_pid' "$RW_CONC_SIDE")"
RW_CONC_PROMPTS_BEFORE="$(grep -c '^agent prompt ' "$RW_CONC_PROMPT" || true)"
RW_CONC_SETLOG="$TMP/rw-conc-setsid.log"; : >"$RW_CONC_SETLOG"
RW_CONC_LOCK="$RW_CONC_STATE/locks/$(run_lib sha1_hex "$RW_CONC_SIDE").lock"
mkdir -p "$RW_CONC_LOCK"
printf '%s\n' "$$" >"$RW_CONC_LOCK/pid"
RW_CONC_OUT1="$TMP/rw-conc-out1"; RW_CONC_OUT2="$TMP/rw-conc-out2"
BOSS_TEST_SETSID_BACKGROUND=1 BOSS_TEST_SETSID_LOG="$RW_CONC_SETLOG" \
  BOSS_CONFIG="$RW_CONF" HERDR_AGENTS_JSON="$RW_CONC_AGENTS" \
  HERDR_PROMPT_LOG="$RW_CONC_PROMPT" HERDR_AGENT_STATUS=working \
  HERDR_LIVE_PANES=pane-review-review-wake \
  run_boss_state "$RW_CONC_STATE" review start review-wake --project "$RW_PROJ" --json \
  >"$RW_CONC_OUT1" 2>"$RW_CONC_OUT1.err" &
RW_CONC_P1=$!
BOSS_TEST_SETSID_BACKGROUND=1 BOSS_TEST_SETSID_LOG="$RW_CONC_SETLOG" \
  BOSS_CONFIG="$RW_CONF" HERDR_AGENTS_JSON="$RW_CONC_AGENTS" \
  HERDR_PROMPT_LOG="$RW_CONC_PROMPT" HERDR_AGENT_STATUS=working \
  HERDR_LIVE_PANES=pane-review-review-wake \
  run_boss_state "$RW_CONC_STATE" review start review-wake --project "$RW_PROJ" --json \
  >"$RW_CONC_OUT2" 2>"$RW_CONC_OUT2.err" &
RW_CONC_P2=$!
sleep 0.3
rm -rf "$RW_CONC_LOCK"
wait "$RW_CONC_P1" || true
wait "$RW_CONC_P2" || true
check_eq "concurrent start: first status" "reused" "$(jq -r '.status // empty' "$RW_CONC_OUT1")"
check_eq "concurrent start: second status" "reused" "$(jq -r '.status // empty' "$RW_CONC_OUT2")"
check_eq "concurrent start: first wake armed" "armed" "$(jq -r '.wake // empty' "$RW_CONC_OUT1")"
check_eq "concurrent start: second wake armed" "armed" "$(jq -r '.wake // empty' "$RW_CONC_OUT2")"
check_eq "concurrent start: one waiter spawned" "1" \
  "$(grep -c . "$RW_CONC_SETLOG" || true)"
check_eq "concurrent start: no prompt sent" "$RW_CONC_PROMPTS_BEFORE" \
  "$(grep -c '^agent prompt ' "$RW_CONC_PROMPT" || true)"
RW_CONC_PID="$(jq -r '.waiter_pid // empty' "$RW_CONC_SIDE")"
check_eq "concurrent start: waiter pid recorded" "1" \
  "$([ -n "$RW_CONC_PID" ] && printf 1 || printf 0)"
check_eq "concurrent start: waiter alive" "1" \
  "$(kill -0 "$RW_CONC_PID" 2>/dev/null && printf 1 || printf 0)"
check_eq "concurrent start: round kept" "1" "$(jq -r '.round' "$RW_CONC_SIDE")"
if [ -n "$RW_CONC_PID" ]; then kill "$RW_CONC_PID" 2>/dev/null || true; fi

# A slow waiter from an old round must not overwrite a newer round's waiter pid.
RW_STALE_STATE="$TMP/review-wake-stale-state"; mkdir -p "$RW_STALE_STATE"
RW_STALE_SIDE="$TMP/rw-stale-sidecar.json"
jq '.round = 1 | .waiter_pid = null | .waiter_round = null
    | .wake_round = null
    | .waiter_claim_round = null | .waiter_claim_at = null | .waiter_claim_token = null' \
  "$RW_CONC_SIDE" >"$RW_STALE_SIDE"
RW_STALE_LOCK="$RW_STALE_STATE/locks/$(run_lib sha1_hex "$RW_STALE_SIDE").lock"
mkdir -p "$RW_STALE_LOCK"
printf '%s\n' "$$" >"$RW_STALE_LOCK/pid"
RW_STALE_WAKE="$TMP/rw-stale-wake-prompt.log"; : >"$RW_STALE_WAKE"
env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$RW_CONF" BOSS_STATE_DIR="$RW_STALE_STATE" \
  HERDR_AGENT_STATUS=idle HERDR_LIVE_PANES=pane-review-review-wake \
  HERDR_AGENTS_JSON="$RW_BASE_AGENTS" HERDR_PROMPT_LOG="$RW_STALE_WAKE" \
  "$BIN/deadline" 10 bash "$ROOT/runtime/bin/boss-waiter" "$RW_STALE_SIDE" >/dev/null 2>&1 &
RW_STALE_PID=$!
RW_STALE_STARTED=0
i=0
while [ "$i" -lt 100 ]; do
  if grep -qs "review waiter start:" "$RW_STALE_STATE"/logs/*.log 2>/dev/null; then
    RW_STALE_STARTED=1; break
  fi
  sleep 0.05
  i=$((i + 1))
done
check_eq "stale round waiter: started round 1" "1" "$RW_STALE_STARTED"
jq '.round = 2 | .waiter_pid = 424242 | .waiter_round = 2' \
  "$RW_STALE_SIDE" >"$RW_STALE_SIDE.tmp" && mv "$RW_STALE_SIDE.tmp" "$RW_STALE_SIDE"
rm -rf "$RW_STALE_LOCK"
wait "$RW_STALE_PID" || true
check_eq "stale round waiter: newer waiter pid kept" "424242" \
  "$(jq -r '.waiter_pid' "$RW_STALE_SIDE")"
check_eq "stale round waiter: newer waiter round kept" "2" \
  "$(jq -r '.waiter_round' "$RW_STALE_SIDE")"
check_eq "stale round waiter: round 2 kept" "2" "$(jq -r '.round' "$RW_STALE_SIDE")"
check_eq "stale round waiter: no wake reserved" "null" \
  "$(jq -r '.wake_round // null' "$RW_STALE_SIDE")"
RW_STALE_EVENTS="$RW_STALE_STATE/cycles/$(run_lib sha1_hex "$RW_PROJ")-review-wake.events.jsonl"
check_eq "stale round waiter: no wake event" "0" "$(acp_count "$RW_STALE_EVENTS" wake)"
check_eq "stale round waiter: no wake prompt" "" "$(cat "$RW_STALE_WAKE")"

# Two concurrent waiters for one round reserve the single wake atomically.
RW_ONE_STATE="$TMP/review-wake-one-state"; mkdir -p "$RW_ONE_STATE"
RW_ONE_SIDE="$TMP/rw-one-sidecar.json"
jq --arg rj "$RW_BASE_JSON" --arg rmd "$RW_BASE_MD" \
  '.round = 3 | .waiter_pid = null | .waiter_round = null | .wake_round = null
   | .waiter_claim_round = null | .waiter_claim_at = null | .waiter_claim_token = null
   | .review_file = $rj | .review_md = $rmd
   | .review_baseline = {exists: false, mtime_ns: null}' \
  "$RW_CONC_SIDE" >"$RW_ONE_SIDE"
RW_ONE_WAKE="$TMP/rw-one-wake-prompt.log"; : >"$RW_ONE_WAKE"
RW_ONE_EVENTS="$RW_ONE_STATE/cycles/$(run_lib sha1_hex "$RW_PROJ")-review-wake.events.jsonl"
env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$RW_CONF" BOSS_STATE_DIR="$RW_ONE_STATE" \
  HERDR_AGENT_STATUS=idle HERDR_LIVE_PANES=pane-review-review-wake \
  HERDR_AGENTS_JSON="$RW_BASE_AGENTS" HERDR_PROMPT_LOG="$RW_ONE_WAKE" \
  HERDR_PROMPT_SLEEP=0.3 \
  "$BIN/deadline" 5 bash "$ROOT/runtime/bin/boss-waiter" "$RW_ONE_SIDE" >/dev/null 2>&1 &
RW_ONE_P1=$!
env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$RW_CONF" BOSS_STATE_DIR="$RW_ONE_STATE" \
  HERDR_AGENT_STATUS=idle HERDR_LIVE_PANES=pane-review-review-wake \
  HERDR_AGENTS_JSON="$RW_BASE_AGENTS" HERDR_PROMPT_LOG="$RW_ONE_WAKE" \
  HERDR_PROMPT_SLEEP=0.3 \
  "$BIN/deadline" 5 bash "$ROOT/runtime/bin/boss-waiter" "$RW_ONE_SIDE" >/dev/null 2>&1 &
RW_ONE_P2=$!
wait "$RW_ONE_P1" || true
wait "$RW_ONE_P2" || true
check_eq "one wake: single wake event" "1" "$(acp_count "$RW_ONE_EVENTS" wake)"
check_eq "one wake: single wake prompt" "1" \
  "$(grep -c '^agent prompt ' "$RW_ONE_WAKE" || true)"
check_eq "one wake: wake round recorded" "3" "$(jq -r '.wake_round' "$RW_ONE_SIDE")"

# Vendor lookup stays strict: a missing vendor is unknown_vendor, and an
# explicit vendor = "deepseek" against a DeepSeek apply is a same-vendor gap.
RW_PV="$TMP/review-vendor-project"
make_git_project "$RW_PV"
make_change "$RW_PV" vendor-review '- [ ] 1.1 Code.'
plan_commit "$RW_PV" vendor-review >/dev/null
rw_vendor_state() {
  local st="$1" sf
  mkdir -p "$st"
  make_review_state "$st" "$RW_PV" vendor-review
  sf="$st/applies/$(run_lib sha1_hex "$RW_PV")-vendor-review.json"
  jq --arg p "$RW_PV" '. + {
    model:{status:"confirmed",declared:"deepseek/deepseek-apply",confirmed:"deepseek/deepseek-apply",provider:"deepseek"},
    boss:"boss-v",boss_pane:"p-boss-v",boss_workspace:"ws-1",boss_cwd:$p,
    boss_cross_workspace:false,boss_cross_project:false}' "$sf" >"$sf.tmp" && mv "$sf.tmp" "$sf"
}
RW_VCONF_MISS="$TMP/review-vendor-missing.toml"
cat >"$RW_VCONF_MISS" <<EOF
default = "native-boss"
[projects]
rv = "$RW_PV"
[roles]
review = "review-deepseek-tab"
[runners.native-boss]
kind = "opencode"
args = []
[runners.review-deepseek-tab]
kind = "opencode"
model = "deepseek/deepseek-flash"
variant = "max"
agent = "boss-review"
[models."deepseek/deepseek-flash"]
provider = "deepseek"
billing = "free"
[models."deepseek/deepseek-apply"]
provider = "deepseek"
vendor = "deepseek"
billing = "free"
EOF
RW_VCONF_OK="$TMP/review-vendor-ok.toml"
cat >"$RW_VCONF_OK" <<EOF
default = "native-boss"
[projects]
rv = "$RW_PV"
[roles]
review = "review-deepseek-tab"
[runners.native-boss]
kind = "opencode"
args = []
[runners.review-deepseek-tab]
kind = "opencode"
model = "deepseek/deepseek-flash"
variant = "max"
agent = "boss-review"
[models."deepseek/deepseek-flash"]
provider = "deepseek"
vendor = "deepseek"
billing = "free"
[models."deepseek/deepseek-apply"]
provider = "deepseek"
vendor = "deepseek"
billing = "free"
EOF
RW_VSTATE_MISS="$TMP/review-vendor-missing-state"; rw_vendor_state "$RW_VSTATE_MISS"
out="$(BOSS_CONFIG="$RW_VCONF_MISS" HERDR_PROMPT_LOG="$TMP/rw-v-miss-prompt.log" \
  HERDR_AGENT_SESSION_ID=ses-rw-vmiss HERDR_LIVE_PANES=pane-review-vendor-review \
  run_boss_state "$RW_VSTATE_MISS" review start vendor-review --project "$RW_PV" --json)"
check_eq "review vendor missing: review vendor null" "null" "$(printf '%s' "$out" | jq -r '.review_vendor')"
check_eq "review vendor missing: apply vendor" "deepseek" "$(printf '%s' "$out" | jq -r '.apply_vendor')"
check_eq "review vendor missing: gap" "unknown_vendor" "$(printf '%s' "$out" | jq -r '.gap')"
check_eq "review vendor missing: independent null" "null" "$(printf '%s' "$out" | jq -r '.independent')"
RW_VSTATE_OK="$TMP/review-vendor-ok-state"; rw_vendor_state "$RW_VSTATE_OK"
out="$(BOSS_CONFIG="$RW_VCONF_OK" HERDR_PROMPT_LOG="$TMP/rw-v-ok-prompt.log" \
  HERDR_AGENT_SESSION_ID=ses-rw-vok HERDR_LIVE_PANES=pane-review-vendor-review \
  run_boss_state "$RW_VSTATE_OK" review start vendor-review --project "$RW_PV" --json)"
check_eq "review vendor deepseek: review vendor" "deepseek" "$(printf '%s' "$out" | jq -r '.review_vendor')"
check_eq "review vendor deepseek: apply vendor" "deepseek" "$(printf '%s' "$out" | jq -r '.apply_vendor')"
check_eq "review vendor deepseek: gap" "same_vendor" "$(printf '%s' "$out" | jq -r '.gap')"
check_eq "review vendor deepseek: not independent" "false" "$(printf '%s' "$out" | jq -r '.independent')"
RW_VCFG_MISS="$(BOSS_CONFIG="$RW_VCONF_MISS" run_boss config-json 2>/dev/null)"
check_eq "vendor strict: missing empty" "" \
  "$(BOSS_CONFIG="$RW_VCONF_MISS" run_lib vendor_for_model deepseek/deepseek-flash "$RW_VCFG_MISS")"
RW_VCFG_OK="$(BOSS_CONFIG="$RW_VCONF_OK" run_boss config-json 2>/dev/null)"
check_eq "vendor strict: explicit deepseek" "deepseek" \
  "$(BOSS_CONFIG="$RW_VCONF_OK" run_lib vendor_for_model deepseek/deepseek-flash "$RW_VCFG_OK")"

# The published review-deepseek-tab example parses, carries the exact keys,
# the vendor entry and the same-vendor gap note in README and both skills.
for src in "$ROOT/README.md" "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  case "$src" in
    "$ROOT/README.md") name="README" ;;
    *) name="$(basename "$(dirname "$src")")" ;;
  esac
  RW_DOC_BLOCK="$TMP/review-doc-$name.toml"
  if python3 - "$src" "$RW_DOC_BLOCK" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
blocks = re.findall(r"```toml\n(.*?)```", text, re.S)
match = [b for b in blocks if 'review = "review-deepseek-tab"' in b and 'vendor = "deepseek"' in b]
if not match:
    sys.exit("no review-deepseek-tab toml block")
open(sys.argv[2], "w", encoding="utf-8").write(match[0])
PY
  then ok; else bad "review docs ($name): no review-deepseek-tab snippet"; continue; fi
  if python3 - "$RW_DOC_BLOCK" <<'PY'
import sys, tomllib
data = tomllib.load(open(sys.argv[1], "rb"))
assert data["roles"]["review"] == "review-deepseek-tab"
runner = data["runners"]["review-deepseek-tab"]
assert runner["kind"] == "opencode"
assert runner["model"] == "deepseek/deepseek-flash"
assert runner["variant"] == "max"
assert runner["agent"] == "boss-review"
assert data["models"]["deepseek/deepseek-flash"]["vendor"] == "deepseek"
PY
  then ok; else bad "review docs ($name): review-deepseek-tab keys wrong"; fi
  RW_DOC_CFG="$(BOSS_CONFIG="$RW_DOC_BLOCK" run_boss config-json 2>/dev/null)"
  check_eq "review docs ($name): snippet validates" "" \
    "$(BOSS_CONFIG="$RW_DOC_BLOCK" run_lib model_config_validate "$RW_DOC_CFG" 2>&1)"
  doc="$(cat "$src")"
  check_contains "review docs ($name): same-vendor gap note" "same_vendor" "$doc"
  check_contains "review docs ($name): unknown vendor note" "unknown_vendor" "$doc"
  check_contains "review docs ($name): no live boss.toml edit" "runtime never edits it" "$doc"
done
for f in "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  name="$(basename "$(dirname "$f")")"
  doc="$(cat "$f")"
  check_contains "review wake skill ($name): one-shot wake" "one-shot wake" "$doc"
  check_contains "review wake skill ($name): once per round" \
    'call `boss review start <change>` once per' "$doc"
  check_contains "review wake skill ($name): wait for wake" "wait for its wake" "$doc"
  check_contains "review wake skill ($name): wake armed" 'wake: "armed"' "$doc"
  check_contains "review wake skill ($name): wake none" 'wake: "none"' "$doc"
  check_contains "review wake skill ($name): read verdict and review file" \
    "read the verdict and the review file" "$doc"
  check_contains "review wake skill ($name): review file after wake" \
    "reviews/<sha>-independent.md" "$doc"
  check_contains "review wake skill ($name): plan start arms no waiter" \
    '`boss plan start` still arms no waiter' "$doc"
  check_not_contains "review wake skill ($name): no stale review no-waiter" \
    "review start arms no waiter" "$doc"
done
diff -u <(awk '/<!-- shared:run:begin -->/{f=1;next} /<!-- shared:run:end -->/{f=0} f' "$ROOT/vision/SKILL.md") \
  <(awk '/<!-- shared:run:begin -->/{f=1;next} /<!-- shared:run:end -->/{f=0} f' "$ROOT/boss/SKILL.md") \
  >/dev/null && ok || bad "review wake skill: shared run blocks drifted"

# 81. Start diagnostics: pane evidence, raw Herdr error, dialog remedies,
# doctor read-only warnings and the optional native start probe.
SD_P="$TMP/project-start-diag"
make_git_project "$SD_P"
make_change "$SD_P" sd-start '- [ ] 1.1 Do.'
SD_CONF="$TMP/start-diag.toml"
cat >"$SD_CONF" <<EOF
default = "native"

[projects]
sd-diag = "$SD_P"

[runners.native]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOF
SD_ST="$TMP/start-diag-state"; mkdir -p "$SD_ST"
SD_EV="$TMP/sd-event.log"; : >"$SD_EV"
SD_CLOSE="$TMP/sd-close.log"; : >"$SD_CLOSE"
SD_KEYS="$TMP/sd-keys.log"; : >"$SD_KEYS"
SD_PANE="$TMP/sd-pane-bypass.txt"
printf '%s\n' 'Claude Code running in Bypass Permissions mode' 'Press Enter to continue' >"$SD_PANE"
err="$(BOSS_CONFIG="$SD_CONF" HERDR_AGENT_START_FAIL=1 HERDR_PANE_READ_FILE="$SD_PANE" \
  HERDR_EVENT_LOG="$SD_EV" HERDR_TAB_CLOSE_LOG="$SD_CLOSE" HERDR_SEND_KEYS_LOG="$SD_KEYS" \
  run_boss_fail_state "$SD_ST" dispatch sd-start --project sd-diag 2>&1)"
check_eq "start diag: bypass error" "agent_not_ready" "$(printf '%s' "$err" | jq -r '.error')"
check_eq "start diag: raw herdr code" "agent_not_ready" "$(printf '%s' "$err" | jq -r '.herdr_error.code')"
check_eq "start diag: raw herdr message" "stub start blocked" "$(printf '%s' "$err" | jq -r '.herdr_error.message')"
check_contains "start diag: bypass pane tail" "Bypass Permissions mode" "$(printf '%s' "$err" | jq -r '.pane_tail')"
check_eq "start diag: bypass dialog" "bypass_permissions" "$(printf '%s' "$err" | jq -r '.dialog')"
check_contains "start diag: bypass remedy key" "skipDangerousModePermissionPrompt" "$(printf '%s' "$err" | jq -r '.remedy')"
check_contains "start diag: bypass remedy path" "~/.claude/settings.json" "$(printf '%s' "$err" | jq -r '.remedy')"
check_contains "start diag: remedy in message" "skipDangerousModePermissionPrompt" "$(printf '%s' "$err" | jq -r '.message')"
check_contains "start diag: tab closed after failure" "tab-sd-start" "$(cat "$SD_CLOSE")"
check_eq "start diag: no keys on bypass" "" "$(cat "$SD_KEYS")"
SD_READ_LINE="$(grep -n '^read$' "$SD_EV" | head -n 1 | cut -d: -f1)"
SD_CLOSE_LINE="$(grep -n '^close$' "$SD_EV" | head -n 1 | cut -d: -f1)"
check_eq "start diag: pane read before close" "1" \
  "$([ -n "$SD_READ_LINE" ] && [ -n "$SD_CLOSE_LINE" ] && [ "$SD_READ_LINE" -lt "$SD_CLOSE_LINE" ] && printf 1 || printf 0)"

SD_EV2="$TMP/sd-event-trust.log"; : >"$SD_EV2"
SD_CLOSE2="$TMP/sd-close-trust.log"; : >"$SD_CLOSE2"
SD_KEYS2="$TMP/sd-keys-trust.log"; : >"$SD_KEYS2"
SD_TRUST_PANE="$TMP/sd-pane-trust.txt"
printf '%s\n' 'Do you trust the files in this folder?' '1. Yes, proceed' >"$SD_TRUST_PANE"
err="$(BOSS_CONFIG="$SD_CONF" HERDR_AGENT_START_FAIL=1 HERDR_PANE_READ_FILE="$SD_TRUST_PANE" \
  HERDR_EVENT_LOG="$SD_EV2" HERDR_TAB_CLOSE_LOG="$SD_CLOSE2" HERDR_SEND_KEYS_LOG="$SD_KEYS2" \
  run_boss_fail_state "$SD_ST" dispatch sd-start --project sd-diag 2>&1)"
check_eq "start diag: trust dialog" "trust_folder" "$(printf '%s' "$err" | jq -r '.dialog')"
check_contains "start diag: trust remedy key" "hasTrustDialogAccepted" "$(printf '%s' "$err" | jq -r '.remedy')"
check_contains "start diag: trust remedy path" "~/.claude.json" "$(printf '%s' "$err" | jq -r '.remedy')"
check_contains "start diag: trust pane tail" "Do you trust the files in this folder?" "$(printf '%s' "$err" | jq -r '.pane_tail')"
check_eq "start diag: no keys on trust" "" "$(cat "$SD_KEYS2")"
check_contains "start diag: trust tab closed" "tab-sd-start" "$(cat "$SD_CLOSE2")"

SD_EMPTY="$TMP/sd-pane-empty.txt"; : >"$SD_EMPTY"
SD_CLOSE3="$TMP/sd-close-empty.log"; : >"$SD_CLOSE3"
err="$(BOSS_CONFIG="$SD_CONF" HERDR_AGENT_START_FAIL=1 HERDR_PANE_READ_FILE="$SD_EMPTY" \
  HERDR_TAB_CLOSE_LOG="$SD_CLOSE3" run_boss_fail_state "$SD_ST" dispatch sd-start --project sd-diag 2>&1)"
check_eq "start diag: empty pane tail" "" "$(printf '%s' "$err" | jq -r '.pane_tail')"
check_eq "start diag: empty pane raw error" "stub start blocked" "$(printf '%s' "$err" | jq -r '.herdr_error.message')"
check_eq "start diag: empty pane explanation" "1" \
  "$([ -n "$(printf '%s' "$err" | jq -r '.message')" ] && printf 1 || printf 0)"

# Even a configured dialog_match must never confirm a known Claude dialog.
SD_DCONF="$TMP/start-diag-dialog.toml"
cat >"$SD_DCONF" <<EOF
default = "native"

[projects]
sd-diag = "$SD_P"

[runners.native]
kind = "opencode"
args = []
dialog_match = "Bypass Permissions mode"
dialog_keys = ["enter"]
apply = "/opsx-apply {change}"
EOF
SD_KEYS4="$TMP/sd-keys-generic.log"; : >"$SD_KEYS4"
SD_EV4="$TMP/sd-event-generic.log"; : >"$SD_EV4"
SD_CLOSE4="$TMP/sd-close-generic.log"; : >"$SD_CLOSE4"
err="$(BOSS_CONFIG="$SD_DCONF" HERDR_PANE_READ_TEXT="Claude Code running in Bypass Permissions mode" \
  HERDR_SEND_KEYS_LOG="$SD_KEYS4" HERDR_EVENT_LOG="$SD_EV4" HERDR_TAB_CLOSE_LOG="$SD_CLOSE4" \
  run_boss_fail_state "$SD_ST" dispatch sd-start --project sd-diag 2>&1)"
check_contains "start diag: generic known dialog fails" "agent_not_ready" "$err"
check_eq "start diag: generic known dialog remedy" "bypass_permissions" "$(printf '%s' "$err" | jq -r '.dialog')"
check_eq "start diag: generic known dialog no keys" "" "$(cat "$SD_KEYS4")"
check_eq "start diag: generic known dialog no key event" "0" "$(grep -c '^keys$' "$SD_EV4" || true)"
check_contains "start diag: generic known dialog tab closed" "tab-sd-start" "$(cat "$SD_CLOSE4")"

# Doctor: read-only warnings for native Claude bypass settings and trust.
SD_DOC_P="$TMP/project-claude-doctor"
make_git_project "$SD_DOC_P"
make_change "$SD_DOC_P" sd-doc '- [ ] 1.1 Do.'
if [ ! -x "$BIN/claude" ]; then
  cat >"$BIN/claude" <<'EOF'
#!/usr/bin/env bash
printf 'claude stub\n'
EOF
  chmod +x "$BIN/claude"
fi
SD_DOC_CONF="$TMP/sd-doctor.toml"
cat >"$SD_DOC_CONF" <<EOF
default = "claude-bypass"

[projects]
sd-doc = "$SD_DOC_P"

[runners.claude-bypass]
kind = "claude"
model = "opus"
permission_mode = "bypassPermissions"
args = []
apply = "/opsx:apply {change}"

[runners.claude-args]
kind = "claude"
model = "opus"
permission_mode = "dontAsk"
args = ["--permission-mode", "bypassPermissions"]
apply = "/opsx:apply {change}"

[runners.claude-default]
kind = "claude"
model = "opus"
args = []
apply = "/opsx:apply {change}"

[runners.claude-plain]
kind = "claude"
model = "opus"
permission_mode = "dontAsk"
args = ["--permission-mode", "dontAsk"]
apply = "/opsx:apply {change}"
EOF
SD_DOC_ST="$TMP/sd-doctor-state"; mkdir -p "$SD_DOC_ST"
SD_DOC_CANON="$(run_lib canonical_path "$SD_DOC_P")"
SD_DOC_HASH="$(run_lib sha1_hex "$SD_DOC_P")"
SD_WT="$SD_DOC_ST/worktrees/$SD_DOC_HASH/sd-wt"
mkdir -p "$SD_WT"
SD_WT_CANON="$(run_lib canonical_path "$SD_WT")"
rm -f "$TMP/.claude/settings.json" "$TMP/.claude.json"
doc="$(BOSS_CONFIG="$SD_DOC_CONF" run_boss_state "$SD_DOC_ST" doctor --project sd-doc --json 2>/dev/null)"
check_eq "doctor claude: settings missing warns" "warn" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="claude_bypass_settings:claude-bypass") | .status')"
check_contains "doctor claude: settings names key" "skipDangerousModePermissionPrompt" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="claude_bypass_settings:claude-bypass") | .hint')"
check_contains "doctor claude: settings names path" "~/.claude/settings.json" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="claude_bypass_settings:claude-bypass") | .hint')"
check_eq "doctor claude: args runner warns" "warn" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="claude_bypass_settings:claude-args") | .status')"
check_eq "doctor claude: inherited bypass warns" "warn" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="claude_bypass_settings:claude-default") | .status')"
check_eq "doctor claude: inherited project trust warns" "warn" \
  "$(printf '%s' "$doc" | jq -r --arg id "claude_trust:claude-default:$SD_DOC_CANON" '.checks[] | select(.id==$id) | .status')"
check_eq "doctor claude: plain runner skipped" "0" \
  "$(printf '%s' "$doc" | jq '[.checks[] | select(.id | startswith("claude_bypass_settings:claude-plain"))] | length')"
check_eq "doctor claude: project trust warns" "warn" \
  "$(printf '%s' "$doc" | jq -r --arg id "claude_trust:claude-bypass:$SD_DOC_CANON" '.checks[] | select(.id==$id) | .status')"
check_contains "doctor claude: trust names entry" "hasTrustDialogAccepted" \
  "$(printf '%s' "$doc" | jq -r --arg id "claude_trust:claude-bypass:$SD_DOC_CANON" '.checks[] | select(.id==$id) | .hint')"
check_contains "doctor claude: trust names file" "~/.claude.json" \
  "$(printf '%s' "$doc" | jq -r --arg id "claude_trust:claude-bypass:$SD_DOC_CANON" '.checks[] | select(.id==$id) | .hint')"
check_eq "doctor claude: worktree trust warns" "warn" \
  "$(printf '%s' "$doc" | jq -r --arg id "claude_trust:claude-bypass:$SD_WT_CANON" '.checks[] | select(.id==$id) | .status')"
check_contains "doctor claude: worktree trust names path" "$SD_WT_CANON" \
  "$(printf '%s' "$doc" | jq -r --arg id "claude_trust:claude-bypass:$SD_WT_CANON" '.checks[] | select(.id==$id) | .hint')"
check_eq "doctor claude: settings file untouched" "0" \
  "$([ -e "$TMP/.claude/settings.json" ] && printf 1 || printf 0)"
check_eq "doctor claude: claude.json untouched" "0" \
  "$([ -e "$TMP/.claude.json" ] && printf 1 || printf 0)"
mkdir -p "$TMP/.claude"
printf '%s\n' '{"skipDangerousModePermissionPrompt": true}' >"$TMP/.claude/settings.json"
jq -n --arg p "$SD_DOC_CANON" '{projects: {($p): {hasTrustDialogAccepted: true}}}' >"$TMP/.claude.json"
SD_BEFORE_SETTINGS="$(cat "$TMP/.claude/settings.json")"
SD_BEFORE_CLAUDE="$(cat "$TMP/.claude.json")"
doc="$(BOSS_CONFIG="$SD_DOC_CONF" run_boss_state "$SD_DOC_ST" doctor --project sd-doc --json 2>/dev/null)"
check_eq "doctor claude: settings true ok" "ok" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="claude_bypass_settings:claude-bypass") | .status')"
check_eq "doctor claude: inherited settings true ok" "ok" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="claude_bypass_settings:claude-default") | .status')"
check_eq "doctor claude: project trust ok" "ok" \
  "$(printf '%s' "$doc" | jq -r --arg id "claude_trust:claude-bypass:$SD_DOC_CANON" '.checks[] | select(.id==$id) | .status')"
check_eq "doctor claude: worktree trust still warns" "warn" \
  "$(printf '%s' "$doc" | jq -r --arg id "claude_trust:claude-bypass:$SD_WT_CANON" '.checks[] | select(.id==$id) | .status')"
jq --arg p "$SD_DOC_CANON" --arg w "$SD_WT_CANON" \
  '.projects[$p] = {hasTrustDialogAccepted: true} | .projects[$w] = {hasTrustDialogAccepted: true}' \
  "$TMP/.claude.json" >"$TMP/.claude.json.new" && mv "$TMP/.claude.json.new" "$TMP/.claude.json"
SD_BEFORE_CLAUDE="$(cat "$TMP/.claude.json")"
doc="$(BOSS_CONFIG="$SD_DOC_CONF" run_boss_state "$SD_DOC_ST" doctor --project sd-doc --json 2>/dev/null)"
check_eq "doctor claude: worktree trust ok" "ok" \
  "$(printf '%s' "$doc" | jq -r --arg id "claude_trust:claude-bypass:$SD_WT_CANON" '.checks[] | select(.id==$id) | .status')"
check_eq "doctor claude: settings not modified" "$SD_BEFORE_SETTINGS" "$(cat "$TMP/.claude/settings.json")"
check_eq "doctor claude: claude.json not modified" "$SD_BEFORE_CLAUDE" "$(cat "$TMP/.claude.json")"
rm -f "$TMP/.claude/settings.json" "$TMP/.claude.json"

# model check --start: throwaway tab, real native start, no prompt, tab closed.
SD_MCONF="$TMP/sd-model-probe.toml"
cat >"$SD_MCONF" <<EOF
default = "claude-probe"

[projects]
sd-doc = "$SD_DOC_P"

[runners.claude-probe]
kind = "claude"
model = "opus"
effort = "xhigh"
permission_mode = "bypassPermissions"
args = []
apply = "/opsx:apply {change}"
EOF
SD_MSTATE="$TMP/sd-model-state"; mkdir -p "$SD_MSTATE"
SD_MTAB="$TMP/sd-model-tab.log"; : >"$SD_MTAB"
SD_MSTART="$TMP/sd-model-start.log"; : >"$SD_MSTART"
SD_MCLOSE="$TMP/sd-model-close.log"; : >"$SD_MCLOSE"
SD_MPROMPT="$TMP/sd-model-prompt.log"; : >"$SD_MPROMPT"
SD_MEV="$TMP/sd-model-event.log"; : >"$SD_MEV"
out="$(BOSS_CONFIG="$SD_MCONF" HERDR_TAB_CREATE_LOG="$SD_MTAB" HERDR_AGENT_START_LOG="$SD_MSTART" \
  HERDR_TAB_CLOSE_LOG="$SD_MCLOSE" HERDR_PROMPT_LOG="$SD_MPROMPT" HERDR_EVENT_LOG="$SD_MEV" \
  HERDR_LIVE_PANES="model-check-claude-probe" \
  HERDR_PANE_READ_TEXT="Claude Code is ready" \
  run_boss_state "$SD_MSTATE" model check claude-probe --project sd-doc --start --json)"
check_eq "model check --start: ready status" "ok" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "model check --start: argv has permission mode" "true" \
  "$(printf '%s' "$out" | jq -r '(.argv | index("--permission-mode")) != null')"
check_contains "model check --start: argv value" "bypassPermissions" "$(printf '%s' "$out" | jq -c '.argv')"
check_contains "model check --start: pane tail" "Claude Code is ready" "$(printf '%s' "$out" | jq -r '.pane_tail')"
check_eq "model check --start: no dialog" "null" "$(printf '%s' "$out" | jq -r '.dialog')"
check_contains "model check --start: workspace" "--workspace ws-1" "$(cat "$SD_MTAB")"
check_contains "model check --start: kind logged" "--kind claude" "$(cat "$SD_MSTART")"
check_contains "model check --start: argv logged" "--model opus --effort xhigh" "$(cat "$SD_MSTART")"
check_contains "model check --start: permission logged" "--permission-mode bypassPermissions" "$(cat "$SD_MSTART")"
SD_MCWD="$(sed -n 's/.*--cwd \([^ ]*\).*/\1/p' "$SD_MTAB" | head -n 1)"
check_eq "model check --start: cwd is project root" "$SD_DOC_P" "$SD_MCWD"
check_eq "model check --start: tab closed" "tab-model-check-claude-probe" "$(cat "$SD_MCLOSE")"
check_eq "model check --start: no prompt file" "0" \
  "$([ -s "$SD_MPROMPT" ] && printf 1 || printf 0)"
check_eq "model check --start: no prompt event" "0" "$(grep -c '^prompt$' "$SD_MEV" || true)"

SD_MCLOSE2="$TMP/sd-model-close-blocked.log"; : >"$SD_MCLOSE2"
SD_MPROMPT2="$TMP/sd-model-prompt-blocked.log"; : >"$SD_MPROMPT2"
out="$(BOSS_CONFIG="$SD_MCONF" HERDR_TAB_CREATE_LOG="$TMP/sd-model-tab-blocked.log" \
  HERDR_TAB_CLOSE_LOG="$SD_MCLOSE2" HERDR_PROMPT_LOG="$SD_MPROMPT2" \
  HERDR_PANE_READ_TEXT="Claude Code running in Bypass Permissions mode" \
  run_boss_state "$SD_MSTATE" model check claude-probe --project sd-doc --start --json)"
check_eq "model check --start: blocked status" "blocked" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "model check --start: blocked dialog" "bypass_permissions" "$(printf '%s' "$out" | jq -r '.dialog')"
check_contains "model check --start: blocked remedy" "skipDangerousModePermissionPrompt" \
  "$(printf '%s' "$out" | jq -r '.remedy')"
check_contains "model check --start: blocked pane tail" "Bypass Permissions mode" \
  "$(printf '%s' "$out" | jq -r '.pane_tail')"
check_eq "model check --start: blocked tab closed" "tab-model-check-claude-probe" "$(cat "$SD_MCLOSE2")"
check_eq "model check --start: blocked no prompt" "0" \
  "$([ -s "$SD_MPROMPT2" ] && printf 1 || printf 0)"

# A runner that reaches blocked with no recognised Claude dialog must still be
# reported blocked, never ok, with the pane tail and no prompt.
SD_MSTATUS="$TMP/sd-model-blocked-status"; printf '%s\n' 'blocked' >"$SD_MSTATUS"
SD_MCLOSE_BD="$TMP/sd-model-close-blocked-nodialog.log"; : >"$SD_MCLOSE_BD"
SD_MPROMPT_BD="$TMP/sd-model-prompt-blocked-nodialog.log"; : >"$SD_MPROMPT_BD"
out="$(BOSS_CONFIG="$SD_MCONF" HERDR_TAB_CREATE_LOG="$TMP/sd-model-tab-blocked-nodialog.log" \
  HERDR_TAB_CLOSE_LOG="$SD_MCLOSE_BD" HERDR_PROMPT_LOG="$SD_MPROMPT_BD" \
  HERDR_AGENT_STATUS_FILE="$SD_MSTATUS" HERDR_LIVE_PANES="model-check-claude-probe" \
  HERDR_PANE_READ_TEXT="Authentication required: please sign in" \
  run_boss_state "$SD_MSTATE" model check claude-probe --project sd-doc --start --json)"
check_eq "model check --start: blocked without dialog status" "blocked" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "model check --start: blocked without dialog dialog" "null" "$(printf '%s' "$out" | jq -r '.dialog')"
check_contains "model check --start: blocked without dialog tail" "Authentication required" \
  "$(printf '%s' "$out" | jq -r '.pane_tail')"
check_contains "model check --start: blocked without dialog message" "blocked" \
  "$(printf '%s' "$out" | jq -r '.message')"
check_eq "model check --start: blocked without dialog tab closed" "tab-model-check-claude-probe" "$(cat "$SD_MCLOSE_BD")"
check_eq "model check --start: blocked without dialog no prompt" "0" \
  "$([ -s "$SD_MPROMPT_BD" ] && printf 1 || printf 0)"

# A freshly created pane can briefly report agent_pane_busy; the probe retries
# like start_herdr_agent and reaches ready on the next attempt.
SD_MBUSY="$TMP/sd-model-busy.log"; rm -f "$SD_MBUSY"
SD_MSTART_B="$TMP/sd-model-start-busy.log"; : >"$SD_MSTART_B"
SD_MCLOSE_B="$TMP/sd-model-close-busy.log"; : >"$SD_MCLOSE_B"
SD_MPROMPT_B="$TMP/sd-model-prompt-busy.log"; : >"$SD_MPROMPT_B"
out="$(BOSS_CONFIG="$SD_MCONF" HERDR_TAB_CREATE_LOG="$TMP/sd-model-tab-busy.log" \
  HERDR_AGENT_START_LOG="$SD_MSTART_B" HERDR_TAB_CLOSE_LOG="$SD_MCLOSE_B" \
  HERDR_PROMPT_LOG="$SD_MPROMPT_B" HERDR_LIVE_PANES="model-check-claude-probe" \
  HERDR_AGENT_START_BUSY_COUNT=1 HERDR_AGENT_START_BUSY_FILE="$SD_MBUSY" \
  HERDR_PANE_READ_TEXT="Claude Code is ready" \
  run_boss_state "$SD_MSTATE" model check claude-probe --project sd-doc --start --json)"
check_eq "model check --start: busy-then-ready status" "ok" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "model check --start: busy retried" "2" "$(grep -c '^agent start ' "$SD_MSTART_B" || true)"
check_eq "model check --start: busy tab closed" "tab-model-check-claude-probe" "$(cat "$SD_MCLOSE_B")"
check_eq "model check --start: busy no prompt" "0" \
  "$([ -s "$SD_MPROMPT_B" ] && printf 1 || printf 0)"

SD_MCLOSE3="$TMP/sd-model-close-fail.log"; : >"$SD_MCLOSE3"
SD_MPROMPT3="$TMP/sd-model-prompt-fail.log"; : >"$SD_MPROMPT3"
out="$(BOSS_CONFIG="$SD_MCONF" HERDR_TAB_CREATE_LOG="$TMP/sd-model-tab-fail.log" \
  HERDR_TAB_CLOSE_LOG="$SD_MCLOSE3" HERDR_PROMPT_LOG="$SD_MPROMPT3" \
  HERDR_AGENT_WAIT_FAIL=1 HERDR_PANE_READ_FILE="$SD_EMPTY" \
  run_boss_state "$SD_MSTATE" model check claude-probe --project sd-doc --start --json)"
check_eq "model check --start: fail status" "fail" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "model check --start: fail raw error" "agent_not_found" "$(printf '%s' "$out" | jq -r '.herdr_error.code')"
check_eq "model check --start: fail argv present" "true" \
  "$(printf '%s' "$out" | jq -r '(.argv | length) > 0')"
check_eq "model check --start: fail tab closed" "tab-model-check-claude-probe" "$(cat "$SD_MCLOSE3")"
check_eq "model check --start: fail no prompt" "0" \
  "$([ -s "$SD_MPROMPT3" ] && printf 1 || printf 0)"

SD_MTAB4="$TMP/sd-model-tab-no-start.log"; : >"$SD_MTAB4"
out="$(BOSS_CONFIG="$SD_MCONF" HERDR_TAB_CREATE_LOG="$SD_MTAB4" \
  run_boss_state "$SD_MSTATE" model check claude-probe --project sd-doc --json)"
check_eq "model check: no --start keeps PATH check" "ok" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "model check: no --start creates no tab" "" "$(cat "$SD_MTAB4")"

# Documentation: shared skill cause list/remedies and README keys/paths.
for f in "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  name="$(basename "$(dirname "$f")")"
  doc="$(cat "$f")"
  check_contains "start diag doc ($name): heading" "### Start failures" "$doc"
  check_contains "start diag doc ($name): causes" "exhausted weekly quota" "$doc"
  check_contains "start diag doc ($name): pane first" "read the" "$doc"
  check_contains "start diag doc ($name): bypass dialog" "Bypass Permissions mode" "$doc"
  check_contains "start diag doc ($name): bypass key" "skipDangerousModePermissionPrompt" "$doc"
  check_contains "start diag doc ($name): bypass path" "~/.claude/settings.json" "$doc"
  check_contains "start diag doc ($name): trust dialog" "Do you trust the files in this folder?" "$doc"
  check_contains "start diag doc ($name): trust key" "hasTrustDialogAccepted" "$doc"
  check_contains "start diag doc ($name): trust path" "~/.claude.json" "$doc"
  check_contains "start diag doc ($name): no auto-confirm" "never confirmed automatically" "$doc"
  check_contains "start diag doc ($name): doctor" "boss doctor" "$doc"
  check_contains "start diag doc ($name): start probe" "boss model check <runner> --start" "$doc"
done
readme_sd="$(cat "$ROOT/README.md")"
check_contains "start diag readme: bypass key" "skipDangerousModePermissionPrompt" "$readme_sd"
check_contains "start diag readme: bypass path" "~/.claude/settings.json" "$readme_sd"
check_contains "start diag readme: trust key" "hasTrustDialogAccepted" "$readme_sd"
check_contains "start diag readme: trust path" "~/.claude.json" "$readme_sd"
check_contains "start diag readme: probe flag" "boss model check <runner> --start" "$readme_sd"
check_contains "start diag readme: doctor read-only" "without editing or creating either file" "$readme_sd"
check_contains "start diag readme: no prompt" "sends no prompt" "$readme_sd"

# ------------------------------------------------- boss-orphan-reaping ---

# 90a. Ownership marker: stable across retrigger/resume, new on a new dispatch,
# exported to the native tab and to the ACP supervisor child environment.
P_OWN="$TMP/project-owner"
make_project "$P_OWN"
make_change "$P_OWN" own-one '- [ ] 1.1 Code.'
make_change "$P_OWN" own-two '- [ ] 1.1 Code.'
OWN_CONF="$TMP/owner.toml"; base_config "$OWN_CONF" "$P_OWN"
OWN_ST="$TMP/owner-state"; mkdir -p "$OWN_ST"
OWN_TAB="$TMP/owner-tab.log"; : >"$OWN_TAB"
out="$(BOSS_CONFIG="$OWN_CONF" HERDR_LIVE_PANES=pane-own-one HERDR_AGENT_STATUS=idle \
  HERDR_AGENT_SESSION_ID=ses-native-own HERDR_TAB_CREATE_LOG="$OWN_TAB" \
  run_boss_state "$OWN_ST" dispatch own-one --project "$P_OWN")"
OWN_SF="$OWN_ST/applies/$(run_lib sha1_hex "$P_OWN")-own-one.json"
OWN_TOKEN="$(jq -r '.ownership.token // empty' "$OWN_SF")"
check_eq "owner: native token recorded" "1" "$([ -n "$OWN_TOKEN" ] && printf 1 || printf 0)"
check_contains "owner: native tab exports token" "--env BOSS_APPLY_TOKEN=$OWN_TOKEN" "$(cat "$OWN_TAB")"
check_eq "owner: native session recorded" "ses-native-own" \
  "$(jq -r '.ownership.sessions[]? | select(.role=="apply") | .id' "$OWN_SF" | head -n 1)"
out="$(BOSS_CONFIG="$OWN_CONF" HERDR_LIVE_PANES=pane-own-one HERDR_AGENT_STATUS=idle \
  HERDR_AGENT_SESSION_ID=ses-native-own HERDR_PROMPT_LOG="$TMP/own-prompt.log" \
  run_boss_state "$OWN_ST" retrigger own-one --project "$P_OWN")"
check_eq "owner: retrigger keeps token" "$OWN_TOKEN" "$(jq -r '.ownership.token' "$OWN_SF")"
OWN_ST2="$TMP/owner-state2"; mkdir -p "$OWN_ST2"
out2="$(BOSS_CONFIG="$OWN_CONF" HERDR_LIVE_PANES=pane-own-two HERDR_AGENT_STATUS=idle \
  run_boss_state "$OWN_ST2" dispatch own-two --project "$P_OWN")"
OWN2_SF="$OWN_ST2/applies/$(run_lib sha1_hex "$P_OWN")-own-two.json"
check_eq "owner: new dispatch gets a new token" "1" \
  "$([ "$(jq -r '.ownership.token' "$OWN2_SF")" != "$OWN_TOKEN" ] && printf 1 || printf 0)"

make_change "$AP" own-acp '- [ ] 1.1 Do the work.'
OWN_AS="$TMP/owner-acp-state"; mkdir -p "$OWN_AS"
OWN_SACP="$(acp_state "$OWN_AS" "$AP" own-acp)"
OWN_ENV="$TMP/owner-acp-env.json"; rm -f "$OWN_ENV"
FAKE_ACP_MODE=allow FAKE_ACP_ENV_LOG="$OWN_ENV" \
  acp_boss "$OWN_AS" dispatch own-acp --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$OWN_SACP" || bad "owner: acp turn did not finish"
OWN_ACP_TOKEN="$(jq -r '.ownership.token // empty' "$OWN_SACP")"
check_eq "owner: acp token recorded" "1" "$([ -n "$OWN_ACP_TOKEN" ] && printf 1 || printf 0)"
check_eq "owner: acp child sees marker" "$OWN_ACP_TOKEN" "$(jq -r '.BOSS_APPLY_TOKEN' "$OWN_ENV")"
check_contains "owner: acp session history" "sess-fake" \
  "$(jq -r '.ownership.sessions[]?.id' "$OWN_SACP")"
ACP_SUP_PID="$(jq -r '.acp.supervisor_pid // empty' "$OWN_SACP")"
check_eq "owner: acp supervisor has own session" "1" \
  "$([ -n "$ACP_SUP_PID" ] && [ "$(ps -o sid= -p "$ACP_SUP_PID" 2>/dev/null | tr -d ' ')" != "$(ps -o sid= -p $$ 2>/dev/null | tr -d ' ')" ] && printf 1 || printf 0)"
out="$(acp_boss "$OWN_AS" retrigger own-acp --project acp-test)"
check_eq "owner: acp retrigger keeps token" "$OWN_ACP_TOKEN" "$(jq -r '.ownership.token' "$OWN_SACP")"
acp_boss "$OWN_AS" finish own-acp --project acp-test >/dev/null 2>&1

# 90b. Shared process reaper: detached setsid child, shared daemon, unkillable
# survivor, group/session protection and an unrelated project process.
REAP_TOKEN="boss-reap-test-$$-$(date +%s)"
REAP_DIR="$TMP/reap-procs"; mkdir -p "$REAP_DIR"
REAP_PIDS=""
spawn_detached() {
  local token="$1" out="$2" extra="$3"
  python3 - "$token" "$out" "$extra" <<'PY'
import os, subprocess, sys, time
token, out, extra = sys.argv[1], sys.argv[2], sys.argv[3]
env = dict(os.environ)
if token:
    env["BOSS_APPLY_TOKEN"] = token
else:
    env.pop("BOSS_APPLY_TOKEN", None)
if extra == "shared":
    # A fresh session with one owned and one unowned child, both in the same
    # process group, plus the unowned session leader.
    subprocess.Popen(
        [sys.executable, "-c", """
import os, signal, subprocess, sys, time
signal.signal(signal.SIGCHLD, signal.SIG_IGN)
token, out = sys.argv[1], sys.argv[2]
env_a = dict(os.environ)
env_a["BOSS_APPLY_TOKEN"] = token
env_b = dict(os.environ)
env_b.pop("BOSS_APPLY_TOKEN", None)
a = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(90)"], env=env_a,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
b = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(90)"], env=env_b,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
open(out, "w").write(f"{a.pid} {b.pid} {os.getpid()}\\n")
time.sleep(90)
""", token, out],
        start_new_session=True,
    )
else:
    p = subprocess.Popen(
        [sys.executable, "-c", "import time; time.sleep(90)"],
        start_new_session=True, env=env,
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    open(out, "w").write(str(p.pid))
PY
}
spawn_detached "$REAP_TOKEN" "$REAP_DIR/detached.pid" normal
sleep 0.2
RPID="$(cat "$REAP_DIR/detached.pid")"
out="$(RUN_TOKEN="$REAP_TOKEN" run_lib boss_process_reap_raw --token "$REAP_TOKEN" --grace 0.4)"
check_eq "reaper: detached child stopped" "0" "$(kill -0 "$RPID" 2>/dev/null && printf 1 || printf 0)"
check_eq "reaper: detached result survivors" "0" "$(printf '%s' "$out" | jq -r '.survivors | length')"
check_contains "reaper: detached pid in stopped" "$RPID" \
  "$(printf '%s' "$out" | jq -r '.stopped | join(",")')"

# Shared group: owned child dies, unowned daemon/leader survives.
REAP_TOKEN2="boss-reap-test2-$$-$(date +%s)"
spawn_detached "$REAP_TOKEN2" "$REAP_DIR/shared" shared
sleep 0.3
read -r SH_OWNED SH_UNOWNED SH_LEADER <"$REAP_DIR/shared"
REAP_PIDS="$REAP_PIDS $SH_OWNED $SH_UNOWNED $SH_LEADER"
out="$(run_lib boss_process_reap_raw --token "$REAP_TOKEN2" --grace 0.4)"
check_eq "reaper: shared owned child stopped" "0" "$(process_running "$SH_OWNED" && printf 1 || printf 0)"
check_eq "reaper: shared unowned daemon alive" "1" "$(process_running "$SH_UNOWNED" && printf 1 || printf 0)"
check_eq "reaper: shared leader alive" "1" "$(process_running "$SH_LEADER" && printf 1 || printf 0)"

# Simulated unkillable survivor via the protected-pid test hook.
REAP_TOKEN3="boss-reap-test3-$$-$(date +%s)"
spawn_detached "$REAP_TOKEN3" "$REAP_DIR/survivor.pid" normal
sleep 0.2
SURV_PID="$(cat "$REAP_DIR/survivor.pid")"
REAP_PIDS="$REAP_PIDS $SURV_PID"
out="$(BOSS_REAP_PROTECT_PIDS="$SURV_PID" run_lib boss_process_reap_raw --token "$REAP_TOKEN3" --grace 0.3)"
check_eq "reaper: survivor reported" "$SURV_PID" \
  "$(printf '%s' "$out" | jq -r '.survivors[]?.pid' | tr '\n' ' ' | sed 's/ $//')"
check_eq "reaper: survivor alive" "1" "$(kill -0 "$SURV_PID" 2>/dev/null && printf 1 || printf 0)"

# Unrelated project token survives our reap.
REAP_OTHER="boss-otherproject-$$-$(date +%s)"
spawn_detached "$REAP_OTHER" "$REAP_DIR/other.pid" normal
sleep 0.2
OTHER_PID="$(cat "$REAP_DIR/other.pid")"
REAP_PIDS="$REAP_PIDS $OTHER_PID"
out="$(run_lib boss_process_reap_raw --token "$REAP_TOKEN" --grace 0.2)"
check_eq "reaper: unrelated project process alive" "1" "$(kill -0 "$OTHER_PID" 2>/dev/null && printf 1 || printf 0)"
for p in $REAP_PIDS; do kill -9 "$p" 2>/dev/null || true; done

# 90c. ACP integration: detached descendant cleanup on failed/cancelled turns
# and supervisor shutdown, and failed-dispatch rollback.
make_change "$AP" acp-detach-fin '- [ ] 1.1 Do the work.'
ADF_ST="$TMP/acp-detach-fin-state"; mkdir -p "$ADF_ST"
ADF_SF="$(acp_state "$ADF_ST" "$AP" acp-detach-fin)"
ADF_PIDF="$TMP/acp-detach-fin.pid"; rm -f "$ADF_PIDF"
FAKE_ACP_MODE=allow FAKE_ACP_DETACHED_PID_FILE="$ADF_PIDF" \
  BOSS_REAP_GRACE_S=0.5 BOSS_ACP_SHUTDOWN_BUDGET_S=4 \
  acp_boss "$ADF_ST" dispatch acp-detach-fin --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$ADF_SF" || bad "acp detach finish: turn did not settle"
i=0; while [ "$i" -lt 50 ] && [ ! -s "$ADF_PIDF" ]; do sleep 0.05; i=$((i + 1)); done
ADF_CHILD="$(head -n 1 "$ADF_PIDF" 2>/dev/null || true)"
check_eq "acp detach finish: child spawned" "1" "$([ -n "$ADF_CHILD" ] && kill -0 "$ADF_CHILD" 2>/dev/null && printf 1 || printf 0)"
out="$(BOSS_REAP_GRACE_S=0.5 BOSS_ACP_SHUTDOWN_BUDGET_S=4 \
  acp_boss "$ADF_ST" finish acp-detach-fin --project acp-test)"
check_eq "acp detach finish: status" "finished" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "acp detach finish: detached descendant dead" "0" \
  "$(process_running "$ADF_CHILD" && printf 1 || printf 0)"
check_contains "acp detach finish: survivors empty" "0" \
  "$(jq -r '(.acp.survivors // []) | length' "$ADF_SF" 2>/dev/null || printf 0)"

make_change "$AP" acp-detach-cancel '- [ ] 1.1 Do the work.'
ADC_ST="$TMP/acp-detach-cancel-state"; mkdir -p "$ADC_ST"
ADC_SF="$(acp_state "$ADC_ST" "$AP" acp-detach-cancel)"
ADC_PIDF="$TMP/acp-detach-cancel.pid"; rm -f "$ADC_PIDF"
FAKE_ACP_MODE=cancel FAKE_ACP_DETACHED_PID_FILE="$ADC_PIDF" \
  acp_boss "$ADC_ST" dispatch acp-detach-cancel --project acp-test --runner opencode-acp >/dev/null
i=0; while [ "$i" -lt 80 ] && [ ! -s "$ADC_PIDF" ]; do sleep 0.05; i=$((i + 1)); done
ADC_CHILD="$(head -n 1 "$ADC_PIDF" 2>/dev/null || true)"
check_eq "acp cancelled turn: child spawned" "1" "$([ -n "$ADC_CHILD" ] && kill -0 "$ADC_CHILD" 2>/dev/null && printf 1 || printf 0)"
out="$(BOSS_REAP_GRACE_S=0.5 acp_boss "$ADC_ST" interrupt acp-detach-cancel --project acp-test)"
i=0; while [ "$i" -lt 60 ] && process_running "$ADC_CHILD"; do sleep 0.05; i=$((i + 1)); done
check_eq "acp cancelled turn: detached test reaped" "0" \
  "$(process_running "$ADC_CHILD" && printf 1 || printf 0)"
acp_boss "$ADC_ST" finish acp-detach-cancel --project acp-test --force >/dev/null 2>&1

make_change "$AP" acp-fail-detach '- [ ] 1.1 Do the work.'
AFD_ST="$TMP/acp-fail-detach-state"; mkdir -p "$AFD_ST"
AFD_PIDF="$TMP/acp-fail-detach.pid"; rm -f "$AFD_PIDF"
err="$(FAKE_ACP_MODE=no_handshake FAKE_ACP_DETACHED_ON_INIT="$AFD_PIDF" \
  BOSS_REAP_GRACE_S=0.5 acp_boss_fail "$AFD_ST" dispatch acp-fail-detach --project acp-test --runner opencode-acp 2>&1)"
check_contains "acp failed dispatch: error kept" "acp_start_failed" "$err"
check_eq "acp failed dispatch: state removed" "0" \
  "$([ -f "$(acp_state "$AFD_ST" "$AP" acp-fail-detach)" ] && printf 1 || printf 0)"
i=0; while [ "$i" -lt 50 ] && [ ! -s "$AFD_PIDF" ]; do sleep 0.05; i=$((i + 1)); done
AFD_CHILD="$(head -n 1 "$AFD_PIDF" 2>/dev/null || true)"
check_eq "acp failed dispatch: detached child recorded" "1" \
  "$([ -n "$AFD_CHILD" ] && printf 1 || printf 0)"
check_eq "acp failed dispatch: owned child rolled back" "0" \
  "$(process_running "$AFD_CHILD" && printf 1 || printf 0)"

# 90d. Verified finish/discard cleanup: backup safety, worktree/branch removal
# failures keep state, retry converges, and merged green cleanup verifies.
P_VF="$TMP/project-verify-finish"
make_git_project "$P_VF"
make_change "$P_VF" vf-discard '- [ ] 1.1 Code.'
plan_commit "$P_VF" vf-discard >/dev/null
VF_ST="$TMP/verify-finish-state"; mkdir -p "$VF_ST"
out="$(run_boss_state "$VF_ST" dispatch vf-discard --project "$P_VF" --worktree)"
VF_WT="$(printf '%s' "$out" | jq -r '.worktree // empty')"
if [ -z "$VF_WT" ] || [ ! -d "$VF_WT" ]; then bad "vf discard: no worktree: $out"; VF_WT="$TMP/missing-vf-wt"; fi
VF_SF="$VF_ST/applies/$(run_lib sha1_hex "$P_VF")-vf-discard.json"
printf 'verify discard\n' >"$VF_WT/file.txt"
git -C "$VF_WT" add -A; git -C "$VF_WT" commit -qm "verify work"
: >"$TMP/boss.log"
err="$(BOSS_TEST_GIT_FAIL='branch park/' run_boss_fail_state "$VF_ST" \
  finish vf-discard --project "$P_VF" --discard 2>&1)"
check_contains "discard backup failure: cleanup_failed" "cleanup_failed" "$err"
check_eq "discard backup failure: state kept" "1" "$([ -f "$VF_SF" ] && printf 1 || printf 0)"
check_eq "discard backup failure: worktree kept" "1" "$([ -d "$VF_WT" ] && printf 1 || printf 0)"
check_eq "discard backup failure: branch kept" "1" \
  "$(git -C "$P_VF" branch --list 'boss/vf-discard' | wc -l | tr -d ' ')"
check_not_contains "discard backup failure: no removed log" "discarded worktree=" "$(cat "$TMP/boss.log" 2>/dev/null)"
out="$(run_boss_state "$VF_ST" finish vf-discard --project "$P_VF" --discard)"
check_eq "discard retry: status" "discarded" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "discard retry: state removed" "0" "$([ -f "$VF_SF" ] && printf 1 || printf 0)"
check_eq "discard retry: backup exists" "1" \
  "$(git -C "$P_VF" rev-parse --verify --quiet "refs/heads/$(printf '%s' "$out" | jq -r '.backup_branch')" >/dev/null 2>&1 && printf 1 || printf 0)"

P_VR="$TMP/project-verify-remove"
make_git_project "$P_VR"
make_change "$P_VR" vf-remove '- [ ] 1.1 Code.'
plan_commit "$P_VR" vf-remove >/dev/null
VR_ST="$TMP/verify-remove-state"; mkdir -p "$VR_ST"
out="$(run_boss_state "$VR_ST" dispatch vf-remove --project "$P_VR" --worktree)"
VR_WT="$(printf '%s' "$out" | jq -r '.worktree // empty')"
if [ -z "$VR_WT" ] || [ ! -d "$VR_WT" ]; then bad "vf remove: no worktree: $out"; VR_WT="$TMP/missing-vr-wt"; fi
VR_SF="$VR_ST/applies/$(run_lib sha1_hex "$P_VR")-vf-remove.json"
printf 'remove fail\n' >"$VR_WT/file.txt"
git -C "$VR_WT" add -A; git -C "$VR_WT" commit -qm "remove fail work"
err="$(BOSS_TEST_GIT_FAIL='worktree remove' run_boss_fail_state "$VR_ST" \
  finish vf-remove --project "$P_VR" --discard 2>&1)"
check_contains "worktree removal failure: cleanup_failed" "cleanup_failed" "$err"
check_eq "worktree removal failure: state kept" "1" "$([ -f "$VR_SF" ] && printf 1 || printf 0)"
check_eq "worktree removal failure: cleanup marked incomplete" "incomplete" \
  "$(jq -r '.cleanup.state // empty' "$VR_SF")"
check_eq "worktree removal failure: residual worktree" "true" \
  "$(jq -r '.cleanup.residuals.worktree_present' "$VR_SF")"
check_eq "worktree removal failure: worktree still present" "1" "$([ -d "$VR_WT" ] && printf 1 || printf 0)"
check_not_contains "worktree removal failure: no removed true" '"removed":true' "$(printf '%s' "$err")"
out="$(run_boss_state "$VR_ST" finish vf-remove --project "$P_VR" --discard)"
check_eq "worktree removal retry: status" "discarded" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "worktree removal retry: worktree gone" "0" "$([ -e "$VR_WT" ] && printf 1 || printf 0)"
check_eq "worktree removal retry: state gone" "0" "$([ -f "$VR_SF" ] && printf 1 || printf 0)"

P_VB="$TMP/project-verify-branch"
make_git_project "$P_VB"
make_change "$P_VB" vf-branch '- [ ] 1.1 Code.'
plan_commit "$P_VB" vf-branch >/dev/null
VB_ST="$TMP/verify-branch-state"; mkdir -p "$VB_ST"
out="$(run_boss_state "$VB_ST" dispatch vf-branch --project "$P_VB" --worktree)"
VB_WT="$(printf '%s' "$out" | jq -r '.worktree // empty')"
if [ -z "$VB_WT" ] || [ ! -d "$VB_WT" ]; then bad "vf branch: no worktree: $out"; VB_WT="$TMP/missing-vb-wt"; fi
VB_SF="$VB_ST/applies/$(run_lib sha1_hex "$P_VB")-vf-branch.json"
printf 'branch fail\n' >"$VB_WT/file.txt"
git -C "$VB_WT" add -A; git -C "$VB_WT" commit -qm "branch fail work"
err="$(BOSS_TEST_GIT_FAIL='branch -D' run_boss_fail_state "$VB_ST" \
  finish vf-branch --project "$P_VB" --discard 2>&1)"
check_contains "branch removal failure: cleanup_failed" "cleanup_failed" "$err"
check_eq "branch removal failure: residual branch" "true" \
  "$(jq -r '.cleanup.residuals.branch_present' "$VB_SF" 2>/dev/null || printf false)"
check_eq "branch removal failure: state kept" "1" "$([ -f "$VB_SF" ] && printf 1 || printf 0)"
out="$(run_boss_state "$VB_ST" finish vf-branch --project "$P_VB" --discard)"
check_eq "branch removal retry: status" "discarded" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "branch removal retry: branch gone" "0" \
  "$(git -C "$P_VB" branch --list 'boss/vf-branch' | wc -l | tr -d ' ')"

P_VG="$TMP/project-verify-green"
make_git_project "$P_VG"
make_change "$P_VG" vf-green '- [ ] 1.1 Code.'
plan_commit "$P_VG" vf-green >/dev/null
VG_ST="$TMP/verify-green-state"; mkdir -p "$VG_ST"
out="$(run_boss_state "$VG_ST" dispatch vf-green --project "$P_VG" --worktree)"
VG_WT="$(printf '%s' "$out" | jq -r '.worktree // empty')"
if [ -z "$VG_WT" ] || [ ! -d "$VG_WT" ]; then bad "vf green: no worktree: $out"; VG_WT="$TMP/missing-vg-wt"; fi
VG_SF="$VG_ST/applies/$(run_lib sha1_hex "$P_VG")-vf-green.json"
printf 'green fail\n' >"$VG_WT/file.txt"
git -C "$VG_WT" add -A; git -C "$VG_WT" commit -qm "green fail work"
err="$(BOSS_TEST_GIT_FAIL='branch -D' run_boss_fail_state "$VG_ST" \
  finish vf-green --project "$P_VG" 2>&1)"
check_contains "green cleanup failure: cleanup_failed" "cleanup_failed" "$err"
check_eq "green cleanup failure: merged recorded" "true" "$(jq -r '.merged' "$VG_SF")"
check_eq "green cleanup failure: state kept" "1" "$([ -f "$VG_SF" ] && printf 1 || printf 0)"
out="$(run_boss_state "$VG_ST" finish vf-green --project "$P_VG")"
check_eq "green cleanup retry: status" "finished" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "green cleanup retry: removed true" "true" "$(printf '%s' "$out" | jq -r '.removed')"
check_eq "green cleanup retry: state gone" "0" "$([ -f "$VG_SF" ] && printf 1 || printf 0)"

# Failed dispatch rollback uses worktree_cleanup_failed, keeps state/residuals
# and is retryable by doctor --fix.
P_FD="$TMP/project-failed-dispatch"; make_git_project "$P_FD"
make_change "$P_FD" fd-fail '- [ ] 1.1 Code.'
plan_commit "$P_FD" fd-fail >/dev/null
FD_ST="$TMP/failed-dispatch-state"; mkdir -p "$FD_ST"
FD_SF="$FD_ST/applies/$(run_lib sha1_hex "$P_FD")-fd-fail.json"
err="$(HERDR_AGENT_START_FAIL=1 HERDR_WORKTREE_REMOVE_FAIL=1 \
  BOSS_TEST_GIT_FAIL='worktree remove' \
  run_boss_fail_state "$FD_ST" dispatch fd-fail --project "$P_FD" --worktree 2>&1)"
check_contains "failed dispatch: rollback error" "worktree_cleanup_failed" "$err"
check_eq "failed dispatch: state kept for retry" "1" "$([ -f "$FD_SF" ] && printf 1 || printf 0)"
check_eq "failed dispatch: cleanup incomplete" "incomplete" \
  "$(jq -r '.cleanup.state // empty' "$FD_SF" 2>/dev/null || true)"
check_eq "failed dispatch: residual worktree" "true" \
  "$(jq -r '.cleanup.residuals.worktree_present' "$FD_SF" 2>/dev/null || printf false)"
out="$(run_boss_state "$FD_ST" status fd-fail --project "$P_FD" --json 2>/dev/null)"
check_eq "status cleanup: reports incomplete cleanup" "incomplete" \
  "$(printf '%s' "$out" | jq -r '.cleanup.state // empty')"
doc="$(BOSS_REAP_GRACE_S=0.5 run_boss_state "$FD_ST" doctor --project "$P_FD" --json --fix 2>/dev/null)"
check_eq "failed dispatch doctor retry: state removed" "0" "$([ -f "$FD_SF" ] && printf 1 || printf 0)"
check_eq "failed dispatch doctor retry: branch gone" "0" \
  "$(git -C "$P_FD" branch --list 'boss/fd-fail' | wc -l | tr -d ' ')"
check_eq "failed dispatch doctor retry: worktree gone" "0" \
  "$(git -C "$P_FD" worktree list --porcelain | grep -c 'fd-fail' || true)"

# 90e. Status shows a live apply's owned processes without doctor classifying
# them as orphans; an orphan process with a dead state is reported and reaped.
P_DOC="$TMP/project-orphan-doc"; make_git_project "$P_DOC"
DOC_ST="$TMP/orphan-doc-state"; mkdir -p "$DOC_ST/applies"
DOC_HASH="$(run_lib sha1_hex "$P_DOC")"
DOC_TOKEN="boss-$(printf '%s' "$DOC_HASH" | cut -c1-12)-live-test"
jq -n --arg p "$P_DOC" --arg t "$DOC_TOKEN" \
  '{change:"live-doc",project:$p,runner:"opencode",kind:"opencode",transport:"herdr",
    agent:"apply-live-doc",pane_id:null,tab_id:null,workspace_id:"ws-1",
    waiter_pid:null,last_state:"idle",merge_state:"none",merged:false,kept:false,
    ownership:{token:$t,sessions:[]}}' \
  >"$DOC_ST/applies/$DOC_HASH-live-doc.json"
DOC_LIVE_PID="$(python3 - "$DOC_TOKEN" "$TMP/doc-live.pid" <<'PY'
import os, subprocess, sys
token, out = sys.argv[1], sys.argv[2]
env = dict(os.environ); env["BOSS_APPLY_TOKEN"] = token
p = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(90)"],
                     start_new_session=True, env=env,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
open(out, "w").write(str(p.pid))
print(p.pid)
PY
)"
sleep 0.2
out="$(run_boss_state "$DOC_ST" status live-doc --project "$P_DOC" --json)"
check_eq "status live: owned process count" "true" \
  "$(printf '%s' "$out" | jq -r '.processes_owned_count >= 1')"
check_contains "status live: owns lingering command" "sleep" "$(printf '%s' "$out" | jq -c '.processes_owned')"
doc="$(run_boss_state "$DOC_ST" doctor --project "$P_DOC" --json 2>/dev/null)"
check_eq "doctor live: not flagged as orphan" "ok" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="apply_leftovers") | .status')"
check_eq "doctor live: process kept" "1" "$(process_running "$DOC_LIVE_PID" && printf 1 || printf 0)"
kill -9 "$DOC_LIVE_PID" 2>/dev/null || true
rm -f "$DOC_ST/applies/$DOC_HASH-live-doc.json"
DOC_ORPHAN_TOKEN="boss-$(printf '%s' "$DOC_HASH" | cut -c1-12)-orphan-test"
DOC_ORPHAN_PID="$(python3 - "$DOC_ORPHAN_TOKEN" <<'PY'
import os, subprocess, sys
env = dict(os.environ); env["BOSS_APPLY_TOKEN"] = sys.argv[1]
p = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(90)"],
                     start_new_session=True, env=env,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
print(p.pid)
PY
)"
sleep 0.2
doc="$(run_boss_state "$DOC_ST" doctor --project "$P_DOC" --json 2>/dev/null)"
check_eq "doctor orphan process: warn" "warn" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="apply_leftovers") | .status')"
check_contains "doctor orphan process: pid" "$DOC_ORPHAN_PID" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="apply_leftovers") | .hint')"
check_contains "doctor orphan process: evidence" "marker_prefix" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="apply_leftovers") | .hint')"
doc="$(BOSS_REAP_GRACE_S=0.5 run_boss_state "$DOC_ST" doctor --project "$P_DOC" --json --fix 2>/dev/null)"
check_eq "doctor fix orphan process: killed" "0" "$(process_running "$DOC_ORPHAN_PID" && printf 1 || printf 0)"
doc="$(run_boss_state "$DOC_ST" doctor --project "$P_DOC" --json 2>/dev/null)"
check_eq "doctor fix orphan process: idempotent" "ok" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="apply_leftovers") | .status')"

# Orphan worktree/branch with dirty WIP is backed up before reaping; another
# project's worktree and branch stay untouched.
P_RP="$TMP/project-reap-orphan"; make_git_project "$P_RP"
P_RP_OTHER="$TMP/project-reap-other"; make_git_project "$P_RP_OTHER"
RP_ST="$TMP/reap-orphan-state"; mkdir -p "$RP_ST/worktrees"
RP_HASH="$(run_lib sha1_hex "$P_RP")"
RP_WT="$RP_ST/worktrees/$RP_HASH/orphan-wip"
mkdir -p "$(dirname "$RP_WT")"
git -C "$P_RP" worktree add -q -b boss/orphan-wip "$RP_WT" HEAD
printf 'dirty wip\n' >"$RP_WT/wip.txt"
printf 'untracked\n' >"$RP_WT/untracked.txt"
git -C "$P_RP" branch boss/orphan-branch HEAD
RP_OTHER_HASH="$(run_lib sha1_hex "$P_RP_OTHER")"
RP_OTHER_WT="$RP_ST/worktrees/$RP_OTHER_HASH/other-change"
mkdir -p "$(dirname "$RP_OTHER_WT")"
git -C "$P_RP_OTHER" worktree add -q -b boss/other-change "$RP_OTHER_WT" HEAD
doc="$(run_boss_state "$RP_ST" doctor --project "$P_RP" --json 2>/dev/null)"
check_eq "doctor orphan worktree: warn" "warn" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="apply_leftovers") | .status')"
check_contains "doctor orphan worktree: names worktree" "orphan-wip" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="apply_leftovers") | .hint')"
doc="$(run_boss_state "$RP_ST" doctor --project "$P_RP" --json --fix 2>/dev/null)"
check_eq "doctor fix orphan worktree: removed" "0" "$([ -d "$RP_WT" ] && printf 1 || printf 0)"
check_eq "doctor fix orphan worktree: branch removed" "0" \
  "$(git -C "$P_RP" branch --list 'boss/orphan-wip' | wc -l | tr -d ' ')"
RP_BACKUP="$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="apply_leftovers") | .hint' | grep -o 'park/orphan-wip-reaped-[0-9A-Za-z-]*' | head -n 1)"
check_eq "doctor fix orphan worktree: backup branch exists" "1" \
  "$([ -n "$RP_BACKUP" ] && git -C "$P_RP" rev-parse --verify --quiet "refs/heads/$RP_BACKUP" >/dev/null 2>&1 && printf 1 || printf 0)"
check_eq "doctor fix orphan worktree: dirty WIP preserved" "dirty wip" \
  "$(git -C "$P_RP" show "$RP_BACKUP:wip.txt" 2>/dev/null || true)"
check_eq "doctor fix orphan worktree: untracked preserved" "untracked" \
  "$(git -C "$P_RP" show "$RP_BACKUP:untracked.txt" 2>/dev/null || true)"
check_eq "doctor fix orphan branch: removed" "0" \
  "$(git -C "$P_RP" branch --list 'boss/orphan-branch' | wc -l | tr -d ' ')"
check_eq "doctor fix orphan branch: backup exists" "1" \
  "$(git -C "$P_RP" for-each-ref --format='%(refname:short)' refs/heads | grep -c '^park/orphan-branch-reaped-' || true)"
check_eq "doctor fix orphan: other project worktree untouched" "1" "$([ -d "$RP_OTHER_WT" ] && printf 1 || printf 0)"
check_eq "doctor fix orphan: other project branch untouched" "1" \
  "$(git -C "$P_RP_OTHER" branch --list 'boss/other-change' | wc -l | tr -d ' ')"
run_boss_state "$RP_ST" doctor --project "$P_RP" --json --fix >/dev/null 2>&1
backup_count_before="$(git -C "$P_RP" for-each-ref --format='%(refname:short)' refs/heads | grep -c '^park/orphan-wip-reaped-' || true)"
doc3="$(run_boss_state "$RP_ST" doctor --project "$P_RP" --json --fix 2>/dev/null)"
backup_count_after="$(git -C "$P_RP" for-each-ref --format='%(refname:short)' refs/heads | grep -c '^park/orphan-wip-reaped-' || true)"
check_eq "doctor fix orphan: second fix idempotent" "$backup_count_before" "$backup_count_after"

# Kept unmerged worktrees are untouched; stale git worktree registrations are
# removed narrowly; zero-byte acp temp files remain delegated to hygiene.
mkdir -p "$RP_ST/applies"
RP_KEPT_WT="$RP_ST/worktrees/$RP_HASH/kept-one"
mkdir -p "$(dirname "$RP_KEPT_WT")"
git -C "$P_RP" worktree add -q -b boss/kept-one "$RP_KEPT_WT" HEAD
jq -n --arg p "$P_RP" --arg w "$RP_KEPT_WT" \
  '{change:"kept-one",project:$p,runner:"opencode",kind:"opencode",transport:"herdr",
    pane_id:null,tab_id:null,waiter_pid:null,worktree:$w,branch:"boss/kept-one",
    merge_state:"none",merged:false,kept:true,last_state:"detached",
    ownership:{token:"boss-kept-one",sessions:[]}}' \
  >"$RP_ST/applies/$RP_HASH-kept-one.json"
RP_STALE_WT="$RP_ST/worktrees/$RP_HASH/stale-reg"
mkdir -p "$(dirname "$RP_STALE_WT")"
git -C "$P_RP" worktree add -q -b boss/stale-reg "$RP_STALE_WT" HEAD
rm -rf "$RP_STALE_WT"
RP_TMPFILE="$RP_ST/applies/keep-me.acp.1234.tmp"
: >"$RP_TMPFILE"
run_boss_state "$RP_ST" doctor --project "$P_RP" --json --fix >/dev/null 2>&1
check_eq "doctor fix kept: unmerged kept worktree untouched" "1" \
  "$([ -d "$RP_KEPT_WT" ] && printf 1 || printf 0)"
check_eq "doctor fix kept: kept branch untouched" "1" \
  "$(git -C "$P_RP" branch --list 'boss/kept-one' | wc -l | tr -d ' ')"
check_eq "doctor fix stale registration: removed from list" "0" \
  "$(git -C "$P_RP" worktree list --porcelain | grep -c 'stale-reg' || true)"
check_eq "doctor fix stale registration: kept admin untouched" "1" \
  "$([ -d "$RP_KEPT_WT" ] && git -C "$P_RP" worktree list --porcelain | grep -q 'kept-one' && printf 1 || printf 0)"
check_eq "doctor fix hygiene: temp file left in place" "1" \
  "$([ -f "$RP_TMPFILE" ] && printf 1 || printf 0)"

# Ghost OpenCode sessions: missing worktree ghost detected and deleted; live,
# base-project and other-project sessions preserved; delete failure stays.
P_GH="$TMP/project-ghost"; make_git_project "$P_GH"
GH_ST="$TMP/ghost-state"; mkdir -p "$GH_ST"
GH_HASH="$(run_lib sha1_hex "$P_GH")"
GH_LIVE_WT="$GH_ST/worktrees/$GH_HASH/live-change"
mkdir -p "$GH_LIVE_WT" "$GH_ST/applies"
jq -n --arg p "$P_GH" \
  '{change:"live-change",project:$p,runner:"opencode",kind:"opencode",transport:"herdr",
    pane_id:null,tab_id:null,waiter_pid:null,last_state:"idle",merge_state:"none",
    merged:false,kept:false,acp:{session_id:"ses-live"},
    ownership:{token:"boss-live-ghost",sessions:[{id:"ses-live",role:"apply"}]}}' \
  >"$GH_ST/applies/$GH_HASH-live-change.json"
GH_STORE="$TMP/ghost-sessions.json"
GH_MISSING_DIR="$GH_ST/worktrees/$GH_HASH/ghost-change"
GH_OTHER_DIR="$GH_ST/worktrees/0000000000000000/other-change"
jq -n --arg miss "$GH_MISSING_DIR" --arg live "$GH_LIVE_WT" --arg base "$P_GH" --arg other "$GH_OTHER_DIR" '[
  {id:"ses-ghost",title:"ghost change",directory:$miss,projectId:"p1"},
  {id:"ses-live",title:"live change",directory:$live,projectId:"p1"},
  {id:"ses-base",title:"my user session",directory:$base,projectId:"p1"},
  {id:"ses-other",title:"other project",directory:$other,projectId:"p2"}
]' >"$GH_STORE"
doc="$(OPENCODE_STUB_SESSION_STORE="$GH_STORE" run_boss_state "$GH_ST" doctor --project "$P_GH" --json 2>/dev/null)"
check_eq "doctor ghost: warn" "warn" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="ghost_sessions") | .status')"
check_contains "doctor ghost: reports missing worktree" "ses-ghost" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="ghost_sessions") | .hint')"
check_contains "doctor ghost: reason missing" "missing_worktree" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="ghost_sessions") | .hint')"
doc="$(OPENCODE_STUB_SESSION_STORE="$GH_STORE" run_boss_state "$GH_ST" doctor --project "$P_GH" --json --fix 2>/dev/null)"
check_eq "doctor fix ghost: deleted" "0" \
  "$(jq -r --arg id ses-ghost '[.[] | select(.id==$id)] | length' "$GH_STORE")"
check_eq "doctor fix ghost: live preserved" "1" \
  "$(jq -r --arg id ses-live '[.[] | select(.id==$id)] | length' "$GH_STORE")"
check_eq "doctor fix ghost: base session preserved" "1" \
  "$(jq -r --arg id ses-base '[.[] | select(.id==$id)] | length' "$GH_STORE")"
check_eq "doctor fix ghost: other project preserved" "1" \
  "$(jq -r --arg id ses-other '[.[] | select(.id==$id)] | length' "$GH_STORE")"

# Delete failure stays visible across doctor runs.
jq -n --arg miss "$GH_ST/worktrees/$GH_HASH/ghost-fail" '[
  {id:"ses-fail",title:"fail delete",directory:$miss,projectId:"p1"},
  {id:"ses-base",title:"my user session",directory:"'"$P_GH"'",projectId:"p1"}
]' >"$GH_STORE"
doc="$(OPENCODE_STUB_SESSION_STORE="$GH_STORE" OPENCODE_STUB_SESSION_DELETE_FAIL_IDS=ses-fail \
  run_boss_state "$GH_ST" doctor --project "$P_GH" --json --fix 2>/dev/null)"
check_eq "doctor fix ghost failure: warn" "warn" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="ghost_sessions") | .status')"
check_contains "doctor fix ghost failure: names session" "ses-fail" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="ghost_sessions") | .hint')"
check_eq "doctor fix ghost failure: still stored" "1" \
  "$(jq -r --arg id ses-fail '[.[] | select(.id==$id)] | length' "$GH_STORE")"
doc="$(OPENCODE_STUB_SESSION_STORE="$GH_STORE" run_boss_state "$GH_ST" doctor --project "$P_GH" --json --fix 2>/dev/null)"
check_eq "doctor fix ghost retry: deleted" "0" \
  "$(jq -r --arg id ses-fail '[.[] | select(.id==$id)] | length' "$GH_STORE")"

# Finish/discard deletes recorded sessions and keeps state on deletion failure.
P_FS="$TMP/project-finish-session"; make_git_project "$P_FS"
FS_ST="$TMP/finish-session-state"; mkdir -p "$FS_ST/applies"
FS_HASH="$(run_lib sha1_hex "$P_FS")"
FS_SF="$FS_ST/applies/$FS_HASH-finish-sess.json"
jq -n --arg p "$P_FS" \
  '{change:"finish-sess",project:$p,runner:"opencode",kind:"opencode",transport:"herdr",
    pane_id:null,tab_id:null,workspace_id:"ws-1",waiter_pid:null,last_state:"idle",
    merge_state:"none",merged:false,kept:false,
    ownership:{token:"boss-finalsess",sessions:[{id:"ses-fin",role:"apply"}]}}' >"$FS_SF"
FS_STORE="$TMP/finish-sess-sessions.json"
printf '[{"id":"ses-fin","title":"fin","directory":"%s","projectId":"p1"}]\n' "$P_FS" >"$FS_STORE"
FS_LOG="$TMP/finish-sess-log.txt"; : >"$FS_LOG"
out="$(BOSS_TEST_GIT_FAIL='' OPENCODE_STUB_SESSION_STORE="$FS_STORE" OPENCODE_STUB_SESSION_LOG="$FS_LOG" \
  run_boss_state "$FS_ST" finish finish-sess --project "$P_FS")"
check_eq "finish session: status" "finished" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "finish session: deleted" "0" "$(jq 'length' "$FS_STORE")"
check_contains "finish session: abort called" "abort /api/session/ses-fin/abort" "$(cat "$FS_LOG")"
check_contains "finish session: delete called" "delete ses-fin" "$(cat "$FS_LOG")"

FS_FAIL_SF="$FS_ST/applies/$FS_HASH-finish-sess-fail.json"
jq -n --arg p "$P_FS" \
  '{change:"finish-sess-fail",project:$p,runner:"opencode",kind:"opencode",transport:"herdr",
    pane_id:null,tab_id:null,workspace_id:"ws-1",waiter_pid:null,last_state:"idle",
    merge_state:"none",merged:false,kept:false,
    ownership:{token:"boss-finalsess2",sessions:[{id:"ses-fin-fail",role:"apply"}]}}' >"$FS_FAIL_SF"
printf '[{"id":"ses-fin-fail","title":"fin fail","directory":"%s","projectId":"p1"}]\n' "$P_FS" >"$FS_STORE"
err="$(OPENCODE_STUB_SESSION_STORE="$FS_STORE" OPENCODE_STUB_SESSION_DELETE_FAIL_IDS=ses-fin-fail \
  run_boss_fail_state "$FS_ST" finish finish-sess-fail --project "$P_FS" 2>&1)"
check_contains "finish session failure: cleanup_failed" "cleanup_failed" "$err"
check_eq "finish session failure: state kept" "1" "$([ -f "$FS_FAIL_SF" ] && printf 1 || printf 0)"
check_eq "finish session failure: session still stored" "1" \
  "$(jq -r --arg id ses-fin-fail '[.[] | select(.id==$id)] | length' "$FS_STORE")"
out="$(OPENCODE_STUB_SESSION_STORE="$FS_STORE" run_boss_state "$FS_ST" finish finish-sess-fail --project "$P_FS")"
check_eq "finish session retry: finished" "finished" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "finish session retry: deleted" "0" "$(jq 'length' "$FS_STORE")"

# Review sidecar removal deletes its session; failure keeps the sidecar.
P_RS="$TMP/project-review-session"; make_project "$P_RS"
RS_ST="$TMP/review-session-state"; mkdir -p "$RS_ST/reviews"
RS_SIDE="$RS_ST/reviews/$(run_lib sha1_hex "$P_RS")-review-sess.json"
jq -n --arg p "$P_RS" \
  '{role:"review",change:"review-sess",project:$p,agent:"review-review-sess",
    pane_id:"p-rev-rs",tab_id:"tab-rev-rs",workspace_id:"ws-a",
    runner:"opencode-review",engine:"opencode",session_id:"ses-review-1"}' >"$RS_SIDE"
RS_STORE="$TMP/review-sess-sessions.json"
printf '[{"id":"ses-review-1","title":"review","directory":"%s","projectId":"p1"}]\n' "$P_RS" >"$RS_STORE"
HERDR_PANE_ID='' HERDR_DEAD_TABS=tab-rev-rs HERDR_TABS_JSON='[]' OPENCODE_STUB_SESSION_STORE="$RS_STORE" \
  run_lib_state "$RS_ST" herdr_close_review_tab "$P_RS" review-sess >/dev/null 2>&1
check_eq "review cleanup session: deleted" "0" "$(jq 'length' "$RS_STORE")"
check_eq "review cleanup session: sidecar removed" "0" "$([ -f "$RS_SIDE" ] && printf 1 || printf 0)"

jq -n --arg p "$P_RS" \
  '{role:"review",change:"review-sess",project:$p,agent:"review-review-sess",
    pane_id:"p-rev-rs2",tab_id:"tab-rev-rs2",workspace_id:"ws-a",
    runner:"opencode-review",engine:"opencode",session_id:"ses-review-2"}' >"$RS_SIDE"
printf '[{"id":"ses-review-2","title":"review","directory":"%s","projectId":"p1"}]\n' "$P_RS" >"$RS_STORE"
rc=0
HERDR_PANE_ID='' HERDR_DEAD_TABS=tab-rev-rs2 HERDR_TABS_JSON='[]' OPENCODE_STUB_SESSION_STORE="$RS_STORE" \
  OPENCODE_STUB_SESSION_DELETE_FAIL_IDS=ses-review-2 \
  run_lib_state "$RS_ST" herdr_close_review_tab "$P_RS" review-sess >/dev/null 2>&1 || rc=$?
check_eq "review cleanup session failure: rc" "1" "$rc"
check_eq "review cleanup session failure: sidecar kept" "1" "$([ -f "$RS_SIDE" ] && printf 1 || printf 0)"
check_eq "review cleanup session failure: session kept" "1" \
  "$(jq -r --arg id ses-review-2 '[.[] | select(.id==$id)] | length' "$RS_STORE")"

# Plan sidecar removal through doctor --fix deletes its session.
P_PL="$TMP/project-plan-session"; make_project "$P_PL"
PL_ST="$TMP/plan-session-state"; mkdir -p "$PL_ST/plans"
PL_SIDE="$PL_ST/plans/$(run_lib sha1_hex "$P_PL")-plan-deepseek--scope.json"
jq -n --arg p "$P_PL" \
  '{project:$p,scope:"scope",agent:"plan-plan-deepseek--scope",engine:"opencode",
    runner:"plan-deepseek",session_id:"ses-plan-1",pane_id:"p-plan-pl",
    tab_id:"tab-plan-pl",workspace_id:"ws-a"}' >"$PL_SIDE"
PL_STORE="$TMP/plan-sess-sessions.json"
printf '[{"id":"ses-plan-1","title":"plan","directory":"%s","projectId":"p1"}]\n' "$P_PL" >"$PL_STORE"
doc="$(HERDR_DEAD_TABS=tab-plan-pl HERDR_TABS_JSON='[]' OPENCODE_STUB_SESSION_STORE="$PL_STORE" \
  run_boss_state "$PL_ST" doctor --project "$P_PL" --json --fix 2>/dev/null)"
check_eq "plan cleanup session: deleted" "0" "$(jq 'length' "$PL_STORE")"
check_eq "plan cleanup session: sidecar removed" "0" "$([ -f "$PL_SIDE" ] && printf 1 || printf 0)"
check_contains "plan cleanup session: reported" "ses-plan-1" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="ghost_sessions") | .hint')"

# Live apply/review/plan sessions are never deleted by doctor --fix.
printf '[{"id":"ses-live","title":"live","directory":"%s","projectId":"p1"}]\n' "$GH_LIVE_WT" >"$GH_STORE"
jq -n --arg p "$P_PL" \
  '{project:$p,scope:"scope",agent:"plan-plan-deepseek--scope",engine:"opencode",
    runner:"plan-deepseek",session_id:"ses-plan-live",pane_id:"p-plan-live",
    tab_id:"tab-plan-live",workspace_id:"ws-a"}' >"$PL_SIDE"
printf '[{"id":"ses-plan-live","title":"live plan","directory":"%s","projectId":"p1"}]\n' "$P_PL" >"$PL_STORE"
doc="$(OPENCODE_STUB_SESSION_STORE="$PL_STORE" run_boss_state "$PL_ST" doctor --project "$P_PL" --json --fix 2>/dev/null)"
check_eq "doctor fix live plan session: preserved" "1" \
  "$(jq -r --arg id ses-plan-live '[.[] | select(.id==$id)] | length' "$PL_STORE")"
check_eq "doctor fix live plan sidecar: preserved" "1" "$([ -f "$PL_SIDE" ] && printf 1 || printf 0)"

# 90f. Prompt and shared-skill wording: synchronous tests, no background test
# processes, and no duplicate suite-lock wording.
PTEST="$(run_apply_lib apply_test_prompt_block p c)"
check_contains "prompt: synchronous tests" "synchronously" "$PTEST"
check_contains "prompt: no background process" "do not leave background test processes" "$PTEST"
for f in "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md" "$ROOT/README.md"; do
  nm="$(basename "$f")"
  check_contains "doc ($nm): synchronous sentence" "Run tests synchronously and do not leave background test processes" "$(cat "$f")"
done
check_contains "docs: acp hygiene owner" "remains the owner of test fixtures" "$(cat "$ROOT/README.md")"
check_contains "docs: suite lock owner" "remains the owner of the shared suite lock" "$(cat "$ROOT/README.md")"

# 90g. P2 fixes: idempotent session cleanup, non-/proc reaper fallback and
# fail-closed discovery, failed-dispatch stop rollback, rm-fallback common-dir
# check, Herdr-unknown ghost handling and doctor cleanup-incomplete records.

# 5.1 Session cleanup is idempotent for unknown ids, 404 responses and retries.
P_OC1="$TMP/project-session-idem"; make_project "$P_OC1"
OC1_ST="$TMP/session-idem-state"; mkdir -p "$OC1_ST/applies"
OC1_HASH="$(run_lib sha1_hex "$P_OC1")"
OC1_SF="$OC1_ST/applies/$OC1_HASH-session-idem.json"
jq -n --arg p "$P_OC1" \
  '{change:"session-idem",project:$p,runner:"opencode",kind:"opencode",transport:"herdr",
    ownership:{token:"boss-oc1",sessions:[{id:"ses-unknown-1",role:"apply"}]}}' >"$OC1_SF"
OC1_STORE="$TMP/session-idem-store.json"
printf '[{"id":"ses-other","title":"other","directory":"%s","projectId":"p1"}]\n' "$P_OC1" >"$OC1_STORE"
OC1_OUT="$(OPENCODE_STUB_SESSION_STORE="$OC1_STORE" run_lib_state "$OC1_ST" opencode_apply_sessions_cleanup "$OC1_SF")"
check_eq "session cleanup unknown id: ok" "true" "$(printf '%s' "$OC1_OUT" | jq -r '.ok')"
check_eq "session cleanup unknown id: failed empty" "0" "$(printf '%s' "$OC1_OUT" | jq '.failed | length')"
check_eq "session cleanup unknown id: unrelated kept" "1" "$(jq 'length' "$OC1_STORE")"
jq -n --arg p "$P_OC1" \
  '{change:"session-nf",project:$p,runner:"opencode",kind:"opencode",transport:"herdr",
    ownership:{token:"boss-oc1b",sessions:[{id:"ses-nf-abort",role:"apply"},{id:"ses-nf-delete",role:"apply"}]}}' >"$OC1_SF"
printf '[{"id":"ses-nf-abort","directory":"%s"},{"id":"ses-nf-delete","directory":"%s"}]\n' "$P_OC1" "$P_OC1" >"$OC1_STORE"
OC1_OUT="$(OPENCODE_STUB_SESSION_STORE="$OC1_STORE" OPENCODE_STUB_SESSION_ABORT_NOT_FOUND_IDS=ses-nf-abort \
  OPENCODE_STUB_SESSION_DELETE_NOT_FOUND_IDS=ses-nf-delete \
  run_lib_state "$OC1_ST" opencode_apply_sessions_cleanup "$OC1_SF")"
check_eq "session cleanup 404: ok" "true" "$(printf '%s' "$OC1_OUT" | jq -r '.ok')"
check_eq "session cleanup 404: store empty" "0" "$(jq 'length' "$OC1_STORE")"

P_SR="$TMP/project-session-retry"; make_git_project "$P_SR"
make_change "$P_SR" session-retry '- [ ] 1.1 Code.'
plan_commit "$P_SR" session-retry >/dev/null
SR_ST="$TMP/session-retry-state"; mkdir -p "$SR_ST"
out="$(run_boss_state "$SR_ST" dispatch session-retry --project "$P_SR" --worktree)"
SR_SF="$SR_ST/applies/$(run_lib sha1_hex "$P_SR")-session-retry.json"
if [ ! -f "$SR_SF" ]; then bad "session cleanup retry: dispatch produced no state: $out"; fi
tmp_sr="$(mktemp)"
if jq '.ownership.sessions = [{id:"ses-retry-1",role:"apply"}]' "$SR_SF" >"$tmp_sr" 2>/dev/null; then
  mv "$tmp_sr" "$SR_SF"
else
  rm -f "$tmp_sr"
fi
SR_STORE="$TMP/session-retry-store.json"
printf '[{"id":"ses-retry-1","title":"retry","directory":"%s","projectId":"p1"}]\n' "$P_SR" >"$SR_STORE"
err="$(BOSS_TEST_GIT_FAIL='branch -D' OPENCODE_STUB_SESSION_STORE="$SR_STORE" \
  run_boss_fail_state "$SR_ST" finish session-retry --project "$P_SR" --discard 2>&1)"
check_contains "session cleanup retry: first failure" "cleanup_failed" "$err"
check_eq "session cleanup retry: session deleted first" "0" "$(jq 'length' "$SR_STORE")"
check_eq "session cleanup retry: state kept" "1" "$([ -f "$SR_SF" ] && printf 1 || printf 0)"
out="$(OPENCODE_STUB_SESSION_STORE="$SR_STORE" \
  run_boss_state "$SR_ST" finish session-retry --project "$P_SR" --discard)"
check_eq "session cleanup retry: retry status" "discarded" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "session cleanup retry: state removed" "0" "$([ -f "$SR_SF" ] && printf 1 || printf 0)"

# 5.2 Reaper ps fallback lists and stops owned processes; unavailable discovery
# fails closed instead of reporting success.
REAP_PS_TOKEN="boss-reap-ps-$$-$(date +%s)"
spawn_detached "$REAP_PS_TOKEN" "$REAP_DIR/ps.pid" normal
sleep 0.2
REAP_PS_PID="$(cat "$REAP_DIR/ps.pid")"
REAP_PIDS="$REAP_PIDS $REAP_PS_PID"
out="$(BOSS_PROC_ROOT=/nonexistent/none run_lib boss_process_list_raw --token "$REAP_PS_TOKEN")"
check_eq "reaper ps fallback: lists owned" "1" \
  "$(printf '%s' "$out" | jq --argjson p "$REAP_PS_PID" '[.owned[]? | select(.pid == $p)] | length')"
check_eq "reaper ps fallback: marker evidence" "marker" \
  "$(printf '%s' "$out" | jq -r --argjson p "$REAP_PS_PID" '.owned[]? | select(.pid == $p) | .evidence')"
out="$(BOSS_PROC_ROOT=/nonexistent/none run_lib boss_process_reap_raw --token "$REAP_PS_TOKEN" --grace 0.4)"
check_eq "reaper ps fallback: stopped" "0" "$(process_running "$REAP_PS_PID" && printf 1 || printf 0)"
check_eq "reaper ps fallback: survivors empty" "0" "$(printf '%s' "$out" | jq '.survivors | length')"
rc=0
out="$(BOSS_PROC_ROOT=/nonexistent/none BOSS_PS_BIN=/bin/false \
  run_lib boss_process_list_raw --token "$REAP_PS_TOKEN" 2>/dev/null)" || rc=$?
check_eq "reaper discovery failure: list rc" "1" "$rc"
check_eq "reaper discovery failure: list ok false" "false" "$(printf '%s' "$out" | jq -r '.ok')"
rc=0
out="$(BOSS_PROC_ROOT=/nonexistent/none BOSS_PS_BIN=/bin/false \
  run_lib boss_process_reap_raw --token "$REAP_PS_TOKEN" --grace 0.1 2>/dev/null)" || rc=$?
check_eq "reaper discovery failure: reap rc" "1" "$rc"
check_eq "reaper discovery failure: survivor reported" "true" \
  "$(printf '%s' "$out" | jq '(.survivors // []) | length >= 1')"
check_contains "reaper discovery failure: evidence" "discovery" \
  "$(printf '%s' "$out" | jq -r '.survivors[0].evidence // ""')"

# 5.3 Failed dispatch keeps state and reports cleanup_failed when owned
# processes survive, for base-checkout and existing-worktree dispatches.
for fst_kind in base existing; do
  FST_TOK="boss-failstop-$fst_kind-$$-$(date +%s)"
  FST_STATE="$TMP/failstop-$fst_kind.json"
  FST_WT=""
  if [ "$fst_kind" = "existing" ]; then
    FST_WT="$TMP/failstop-existing-wt"; mkdir -p "$FST_WT"
  fi
  jq -n --arg p "$TMP/failstop-project" --arg t "$FST_TOK" --arg w "$FST_WT" --arg k "$fst_kind" \
    '{change:("failstop-" + $k), project:$p,
      worktree:(if $w == "" then null else $w end),
      ownership:{token:$t,sessions:[]}}' >"$FST_STATE"
  spawn_detached "$FST_TOK" "$TMP/failstop-$fst_kind.pid" normal
  sleep 0.2
  FST_CHILD="$(cat "$TMP/failstop-$fst_kind.pid")"
  REAP_PIDS="$REAP_PIDS $FST_CHILD"
  rc=0
  err="$(BOSS_FAILED_STATE="$FST_STATE" BOSS_FAILED_ACP_PID=999999 \
    BOSS_REAP_PROTECT_PIDS="$FST_CHILD" BOSS_REAP_GRACE_S=0.2 \
    run_lib die_json dispatch_failed "boom" 2>&1)" || rc=$?
  check_eq "failed dispatch $fst_kind stop: rc" "1" "$rc"
  check_contains "failed dispatch $fst_kind stop: cleanup_failed" "cleanup_failed" "$err"
  check_eq "failed dispatch $fst_kind stop: state kept" "1" \
    "$([ -f "$FST_STATE" ] && printf 1 || printf 0)"
  check_eq "failed dispatch $fst_kind stop: cleanup incomplete" "incomplete" \
    "$(jq -r '.cleanup.state // empty' "$FST_STATE" 2>/dev/null || true)"
  check_eq "failed dispatch $fst_kind stop: survivor residual" "$FST_CHILD" \
    "$(jq -r '.cleanup.residuals.survivors[0].pid // empty' "$FST_STATE" 2>/dev/null || true)"
  if [ "$fst_kind" = "existing" ]; then
    check_eq "failed dispatch existing worktree: kept" "1" \
      "$([ -d "$FST_WT" ] && printf 1 || printf 0)"
  fi
done

# 5.4 The rm -rf fallback requires non-empty equal project and worktree git
# common dirs; empty or mismatched values keep the directory.
P_RM1="$TMP/project-rm-nogit"; make_project "$P_RM1"
RM1_HASH="$(run_lib sha1_hex "$P_RM1")"
RM1_ST="$TMP/rm-nogit-state"
RM1_WT="$RM1_ST/worktrees/$RM1_HASH/rm-wt"
mkdir -p "$RM1_WT"; git -C "$RM1_WT" init -q
printf 'keep\n' >"$RM1_WT/keep.txt"
rc=0
out="$(BOSS_TEST_GIT_SKIP='worktree remove' \
  run_lib_state "$RM1_ST" boss_worktree_remove_verified "$P_RM1" "$RM1_WT" boss/rm-wt "" "" 2>/dev/null)" || rc=$?
check_eq "rm fallback project common empty: rc" "1" "$rc"
check_contains "rm fallback project common empty: mismatch" "worktree_common_dir_mismatch" \
  "$(printf '%s' "$out" | jq -r '.detail // ""')"
check_eq "rm fallback project common empty: dir kept" "1" \
  "$([ -d "$RM1_WT" ] && printf 1 || printf 0)"
P_RM2="$TMP/project-rm-git"; make_git_project "$P_RM2"
RM2_HASH="$(run_lib sha1_hex "$P_RM2")"
RM2_ST="$TMP/rm-git-state"
RM2_WT="$RM2_ST/worktrees/$RM2_HASH/rm-wt2"
mkdir -p "$RM2_WT"
printf 'keep\n' >"$RM2_WT/keep.txt"
rc=0
out="$(BOSS_TEST_GIT_SKIP='worktree remove' \
  run_lib_state "$RM2_ST" boss_worktree_remove_verified "$P_RM2" "$RM2_WT" boss/rm-wt2 "" "" 2>/dev/null)" || rc=$?
check_eq "rm fallback worktree common empty: rc" "1" "$rc"
check_contains "rm fallback worktree common empty: mismatch" "worktree_common_dir_mismatch" \
  "$(printf '%s' "$out" | jq -r '.detail // ""')"
check_eq "rm fallback worktree common empty: dir kept" "1" \
  "$([ -d "$RM2_WT" ] && printf 1 || printf 0)"

# 5.5 Unavailable Herdr makes sidecar tab liveness unknown: keep the session,
# the sidecar and its processes instead of reaping on a transient failure.
P_GH2="$TMP/project-ghost-unknown"; make_git_project "$P_GH2"
GH2_ST="$TMP/ghost-unknown-state"; mkdir -p "$GH2_ST/plans"
GH2_SIDE="$GH2_ST/plans/$(run_lib sha1_hex "$P_GH2")-plan-ghost--scope.json"
jq -n --arg p "$P_GH2" \
  '{project:$p,scope:"scope",agent:"plan-ghost",engine:"opencode",
    runner:"plan-opencode",session_id:"ses-transient",pane_id:"p-transient",
    tab_id:"tab-transient",workspace_id:"ws-a"}' >"$GH2_SIDE"
GH2_STORE="$TMP/ghost-unknown-store.json"
printf '[{"id":"ses-transient","title":"live plan","directory":"%s","projectId":"p1"}]\n' "$P_GH2" >"$GH2_STORE"
GH2_PID="$(python3 - "$TMP/ghost-unknown.pid" <<'PY'
import os, subprocess, sys
env = dict(os.environ)
env["OPENCODE_SESSION_ID"] = "ses-transient"
env.pop("BOSS_APPLY_TOKEN", None)
p = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(90)"],
                     start_new_session=True, env=env,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
open(sys.argv[1], "w").write(str(p.pid))
print(p.pid)
PY
)"
sleep 0.2
doc="$(HERDR_TAB_LIST_FAIL=1 HERDR_TAB_GET_FAIL=1 OPENCODE_STUB_SESSION_STORE="$GH2_STORE" \
  run_boss_state "$GH2_ST" doctor --project "$P_GH2" --json --fix 2>/dev/null)"
check_eq "ghost transient herdr: session preserved" "1" \
  "$(jq -r --arg id ses-transient '[.[] | select(.id==$id)] | length' "$GH2_STORE")"
check_eq "ghost transient herdr: sidecar kept" "1" \
  "$([ -f "$GH2_SIDE" ] && printf 1 || printf 0)"
check_eq "ghost transient herdr: process alive" "1" \
  "$(process_running "$GH2_PID" && printf 1 || printf 0)"
check_contains "ghost transient herdr: reported unverified" "unavailable" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="ghost_sessions") | .hint // ""')"
kill -9 "$GH2_PID" 2>/dev/null || true

# 5.7 Doctor --fix records cleanup.state=incomplete with residuals when stop or
# session cleanup fails, status reports it and a retry converges.
P_DI="$TMP/project-doctor-incomplete"; make_git_project "$P_DI"
DI_ST="$TMP/doctor-incomplete-state"; mkdir -p "$DI_ST/applies"
DI_HASH="$(run_lib sha1_hex "$P_DI")"
DI_SF="$DI_ST/applies/$DI_HASH-di-stale.json"
DI_WT="$DI_ST/worktrees/$DI_HASH/di-stale"
jq -n --arg p "$P_DI" --arg w "$DI_WT" \
  '{change:"di-stale",project:$p,runner:"opencode",kind:"opencode",transport:"herdr",
    pane_id:null,tab_id:null,waiter_pid:null,worktree:$w,branch:"boss/di-stale",
    merge_state:"none",merged:false,kept:false,last_state:"idle",
    ownership:{token:"boss-di-stale",sessions:[{id:"ses-di-stale",role:"apply"}]}}' >"$DI_SF"
DI_STORE="$TMP/doctor-incomplete-store.json"
printf '[{"id":"ses-di-stale","title":"di","directory":"%s","projectId":"p1"}]\n' "$P_DI" >"$DI_STORE"
doc="$(OPENCODE_STUB_SESSION_STORE="$DI_STORE" OPENCODE_STUB_SESSION_DELETE_FAIL_IDS=ses-di-stale \
  run_boss_state "$DI_ST" doctor --project "$P_DI" --json --fix 2>/dev/null)"
check_eq "doctor fix stale session failure: state kept" "1" \
  "$([ -f "$DI_SF" ] && printf 1 || printf 0)"
check_eq "doctor fix stale session failure: cleanup incomplete" "incomplete" \
  "$(jq -r '.cleanup.state // empty' "$DI_SF")"
check_contains "doctor fix stale session failure: error recorded" "session cleanup failed" \
  "$(jq -r '.cleanup.last_error // ""' "$DI_SF")"
check_eq "doctor fix stale session failure: session residual" "false" \
  "$(jq -r '.cleanup.residuals.sessions.ok' "$DI_SF")"
st="$(run_boss_state "$DI_ST" status di-stale --project "$P_DI" --json 2>/dev/null)"
check_eq "status after stale cleanup failure: incomplete" "incomplete" \
  "$(printf '%s' "$st" | jq -r '.cleanup.state // empty')"
out="$(OPENCODE_STUB_SESSION_STORE="$DI_STORE" \
  run_boss_state "$DI_ST" doctor --project "$P_DI" --json --fix 2>/dev/null)"
check_eq "doctor fix stale session retry: session deleted" "0" "$(jq 'length' "$DI_STORE")"
check_eq "doctor fix stale session retry: state removed" "0" \
  "$([ -f "$DI_SF" ] && printf 1 || printf 0)"

P_DM="$TMP/project-doctor-merged-stop"; make_git_project "$P_DM"
DM_ST="$TMP/doctor-merged-stop-state"; mkdir -p "$DM_ST/applies"
DM_HASH="$(run_lib sha1_hex "$P_DM")"
DM_WT="$DM_ST/worktrees/$DM_HASH/dm-stop"
mkdir -p "$(dirname "$DM_WT")"
git -C "$P_DM" worktree add -q -b boss/dm-stop "$DM_WT" HEAD
DM_SF="$DM_ST/applies/$DM_HASH-dm-stop.json"
DM_TOK="boss-dm-stop-$$"
jq -n --arg p "$P_DM" --arg w "$DM_WT" --arg t "$DM_TOK" \
  '{change:"dm-stop",project:$p,runner:"opencode",kind:"opencode",transport:"herdr",
    pane_id:null,tab_id:null,workspace_id:"ws-wt-dm-stop",waiter_pid:null,
    worktree:$w,branch:"boss/dm-stop",worktree_workspace:"ws-wt-dm-stop",
    merge_state:"done",merged:true,merge_test:"pass",kept:false,last_state:"idle",
    ownership:{token:$t,sessions:[]}}' >"$DM_SF"
spawn_detached "$DM_TOK" "$TMP/doctor-merged-stop.pid" normal
sleep 0.2
DM_CHILD="$(cat "$TMP/doctor-merged-stop.pid")"
REAP_PIDS="$REAP_PIDS $DM_CHILD"
doc="$(BOSS_REAP_PROTECT_PIDS="$DM_CHILD" BOSS_REAP_GRACE_S=0.2 \
  run_boss_state "$DM_ST" doctor --project "$P_DM" --json --fix 2>/dev/null)"
check_eq "doctor fix merged stop failure: state kept" "1" \
  "$([ -f "$DM_SF" ] && printf 1 || printf 0)"
check_eq "doctor fix merged stop failure: cleanup incomplete" "incomplete" \
  "$(jq -r '.cleanup.state // empty' "$DM_SF")"
check_contains "doctor fix merged stop failure: error recorded" "processes" \
  "$(jq -r '.cleanup.last_error // ""' "$DM_SF")"
check_eq "doctor fix merged stop failure: survivor residual" "$DM_CHILD" \
  "$(jq -r '.cleanup.residuals.survivors[0].pid // empty' "$DM_SF")"
st="$(run_boss_state "$DM_ST" status dm-stop --project "$P_DM" --json 2>/dev/null)"
check_eq "status after merged stop failure: incomplete" "incomplete" \
  "$(printf '%s' "$st" | jq -r '.cleanup.state // empty')"
doc="$(BOSS_REAP_GRACE_S=0.2 run_boss_state "$DM_ST" doctor --project "$P_DM" --json --fix 2>/dev/null)"
check_eq "doctor fix merged stop retry: state removed" "0" \
  "$([ -f "$DM_SF" ] && printf 1 || printf 0)"
check_eq "doctor fix merged stop retry: worktree gone" "0" \
  "$([ -d "$DM_WT" ] && printf 1 || printf 0)"
check_eq "doctor fix merged stop retry: branch gone" "0" \
  "$(git -C "$P_DM" branch --list 'boss/dm-stop' | wc -l | tr -d ' ')"
check_eq "doctor fix merged stop retry: process dead" "0" \
  "$(process_running "$DM_CHILD" && printf 1 || printf 0)"

for p in $REAP_PIDS; do kill -9 "$p" 2>/dev/null || true; done
REAP_PIDS=""


# ---------------------------------------------------------- 91. w4a hardening ---
# 16-point w4a follow-up: restart recovery, heavy-run lock hardening, cost and
# provider stops, wake correctness, project profiles and journal dirty gates.

# A1: stale apply/sidecar workspace ids are healed from a live Herdr workspace.
W1_P="$TMP/w4a-ws-project"; make_git_project "$W1_P"
make_change "$W1_P" stale-ws '- [ ] 1.1 Do it.'
plan_commit "$W1_P" stale-ws >/dev/null
W1_ST="$TMP/w4a-ws-state"; mkdir -p "$W1_ST/applies" "$W1_ST/reviews"
W1_WS="$TMP/w4a-ws-list.json"
printf '[{"workspace_id":"w-new","worktree":{"checkout_path":"%s"}}]\n' "$W1_P" >"$W1_WS"
W1_SF="$W1_ST/applies/$(run_lib sha1_hex "$W1_P")-stale-ws.json"
jq -n --arg p "$W1_P" \
  '{change:"stale-ws",project:$p,workspace_id:"w-old",worktree_workspace:"w-old",
    worktree:$p,agent:"apply-stale-ws",pane_id:"p-apply-w1",tab_id:"tab-apply-w1",
    waiter_pid:null,merge_state:"none",merged:false,merge_test:"not_run",
    transport:"herdr",last_state:"idle"}' >"$W1_SF"
W1_SIDE="$W1_ST/reviews/$(run_lib sha1_hex "$W1_P")-stale-ws.json"
jq -n --arg p "$W1_P" \
  '{role:"review",change:"stale-ws",project:$p,workspace_id:"w-old",review_root:$p,
    agent:"review-stale-ws",pane_id:"p-review-w1",tab_id:"tab-review-w1",round:1,
    review_file:"reviews/x.json",review_md:"reviews/x.md"}' >"$W1_SIDE"
doc="$(HERDR_WORKSPACES_JSON="$W1_WS" HERDR_AGENTS_JSON='[]' \
  run_boss_state "$W1_ST" doctor --project "$W1_P" --json 2>/dev/null)"
check_eq "A1 doctor stale workspace warns" "warn" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="workspace_ids") | .status')"
doc="$(HERDR_WORKSPACES_JSON="$W1_WS" HERDR_AGENTS_JSON='[]' \
  run_boss_state "$W1_ST" doctor --project "$W1_P" --json --fix 2>/dev/null)"
check_eq "A1 doctor fix workspace ok" "ok" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="workspace_ids") | .status')"
check_eq "A1 state workspace healed" "w-new" "$(jq -r '.workspace_id' "$W1_SF")"
check_eq "A1 state worktree workspace healed" "w-new" "$(jq -r '.worktree_workspace' "$W1_SF")"
check_eq "A1 sidecar workspace healed" "w-new" "$(jq -r '.workspace_id' "$W1_SIDE")"

# A2: boot-id change is detected; recover heals workspaces, marks dead ACP
# supervisors and names retrigger with uncommitted-work note; no auto-retrigger.
W2_P="$TMP/w4a-recover-project"; make_git_project "$W2_P"
make_change "$W2_P" rec-change '- [ ] 1.1 Do it.'
plan_commit "$W2_P" rec-change >/dev/null
W2_WT="$TMP/w4a-recover-wt"; make_git_project "$W2_WT"; printf 'dirty\n' >"$W2_WT/dirty.txt"
W2_ST="$TMP/w4a-recover-state"; mkdir -p "$W2_ST/applies"
W2_WS="$TMP/w4a-recover-ws.json"
printf '[{"workspace_id":"w-rec","worktree":{"checkout_path":"%s"}}]\n' "$W2_WT" >"$W2_WS"
W2_SF="$W2_ST/applies/$(run_lib sha1_hex "$W2_P")-rec-change.json"
jq -n --arg p "$W2_P" --arg w "$W2_WT" \
  '{change:"rec-change",project:$p,worktree:$w,workspace_id:"w-old",
    worktree_workspace:"w-old",branch:"boss/rec-change",transport:"acp",
    boot_id:"old-boot-id",last_state:"idle",acp:{phase:"idle",supervisor_pid:null}}' >"$W2_SF"
doc="$(HERDR_WORKSPACES_JSON="$W2_WS" HERDR_AGENTS_JSON='[]' \
  run_boss_state "$W2_ST" doctor --project "$W2_P" --json 2>/dev/null)"
check_eq "A2 doctor boot mismatch warns" "warn" \
  "$(printf '%s' "$doc" | jq -r '.checks[] | select(.id=="boot_recovery") | .status')"
rec="$(HERDR_WORKSPACES_JSON="$W2_WS" HERDR_AGENTS_JSON='[]' \
  run_boss_state "$W2_ST" recover --project "$W2_P" --json 2>/dev/null)"
check_eq "A2 recover boot changed" "true" "$(printf '%s' "$rec" | jq -r '.applies[0].boot_changed')"
check_eq "A2 recover action retrigger" "retrigger" "$(printf '%s' "$rec" | jq -r '.applies[0].action')"
check_eq "A2 recover worktree dirty" "true" "$(printf '%s' "$rec" | jq -r '.applies[0].worktree_dirty')"
check_eq "A2 recover uncommitted count" "1" "$(printf '%s' "$rec" | jq -r '.applies[0].uncommitted_count')"
check_contains "A2 recover next command retrigger" "boss retrigger rec-change" \
  "$(printf '%s' "$rec" | jq -r '.applies[0].next_command // ""')"
check_contains "A2 recover next note worktree" "uncommitted worktree" \
  "$(printf '%s' "$rec" | jq -r '.applies[0].next_command // ""')"
check_eq "A2 recover state boot updated" "$(run_lib host_boot_id)" "$(jq -r '.boot_id' "$W2_SF")"
check_eq "A2 recover state workspace healed" "w-rec" "$(jq -r '.workspace_id' "$W2_SF")"
check_eq "A2 recover acp marked dead" "true" "$(jq -r '.acp.dead_reported' "$W2_SF")"
check_eq "A2 recover no auto retrigger state" "failed" "$(jq -r '.last_state' "$W2_SF")"

# A3: a nameless Explorer pane is auto-healed by the first read-only command.
A3_P="$TMP/w4a-heal-project"; make_project "$A3_P"
A3_ST="$TMP/w4a-heal-state"; mkdir -p "$A3_ST"
A3_REN="$TMP/w4a-rename.log"; : >"$A3_REN"
A3_AGENTS='[{"pane_id":"p-nameless","workspace_id":"ws-n"}]'
out="$(BOSS_TEST_PANE=p-nameless BOSS_TEST_WORKSPACE=ws-n \
  HERDR_LIVE_PANES=p-nameless HERDR_AGENTS_JSON="$A3_AGENTS" HERDR_RENAME_LOG="$A3_REN" \
  run_boss_state "$A3_ST" status --json 2>/dev/null)"
check_eq "A3 read-only status succeeds" "0" "$?"
check_contains "A3 nameless pane renamed" "p-nameless boss-ws-n" "$(cat "$A3_REN")"
check_eq "A3 registry written" "p-nameless" \
  "$(jq -r '.pane_id' "$A3_ST/bosses/ws-n.json" 2>/dev/null)"

# C8/C9: boss test --json keeps stdout pure JSON while waiting; same change+SHA
# adopts a running result instead of running twice.
S9_P="$TMP/w4a-lock-project"; make_git_project "$S9_P"
make_change "$S9_P" slk-coalesce '- [ ] 1.1 Do it.'
plan_commit "$S9_P" slk-coalesce >/dev/null
S9_MARK="$TMP/w4a-lock-mark"; : >"$S9_MARK"
S9_ST="$TMP/w4a-lock-state"; mkdir -p "$S9_ST/applies"
jq -n --arg p "$S9_P" \
  '{change:"slk-coalesce",project:$p,workspace_id:"ws-1",worktree:null,
    agent:"apply-slk-coalesce",pane_id:null,tab_id:null,waiter_pid:null,
    merge_state:"none",merged:false,merge_test:"not_run"}' \
  >"$S9_ST/applies/$(run_lib sha1_hex "$S9_P")-slk-coalesce.json"
S9_CONF="$TMP/w4a-lock.toml"
cat >"$S9_CONF" <<EOC
default = "opencode"
[projects]
slkp = "$S9_P"
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
[tests.slkp]
command = "printf x >> '$S9_MARK'; sleep 1; echo ok"
timeout_s = 10
EOC
BOSS_CONFIG="$S9_CONF" BOSS_STATE_DIR="$S9_ST" HERDR_ENV=0 BOSS_SUITE_LOCK_TIMEOUT_S=5 \
  bash "$ROOT/runtime/bin/boss" test slk-coalesce --project "$S9_P" --json >"$TMP/w4a-o1" 2>"$TMP/w4a-e1" &
S9_P1=$!
sleep 0.5
BOSS_CONFIG="$S9_CONF" BOSS_STATE_DIR="$S9_ST" HERDR_ENV=0 BOSS_SUITE_LOCK_TIMEOUT_S=5 \
  bash "$ROOT/runtime/bin/boss" test slk-coalesce --project "$S9_P" --json >"$TMP/w4a-o2" 2>"$TMP/w4a-e2" &
S9_P2=$!
wait "$S9_P1"; S9_R1=$?
wait "$S9_P2"; S9_R2=$?
check_eq "C9 first test rc" "0" "$S9_R1"
check_eq "C9 second test rc" "0" "$S9_R2"
check_eq "C9 first json pure" "pass" "$(jq -r '.result' "$TMP/w4a-o1" 2>/dev/null)"
check_eq "C9 second json pure" "pass" "$(jq -r '.result' "$TMP/w4a-o2" 2>/dev/null)"
check_eq "C9 first not adopted" "false" "$(jq -r '.adopted' "$TMP/w4a-o1" 2>/dev/null)"
check_eq "C9 second adopted" "true" "$(jq -r '.adopted' "$TMP/w4a-o2" 2>/dev/null)"
check_eq "C9 one test execution" "1" "$(wc -c <"$S9_MARK" | tr -d ' ')"
# C8 lock-wait notice stays on stderr and stdout remains valid JSON.
S8_ST="$TMP/w4a-lock-json-state"; mkdir -p "$S8_ST/locks"
( exec 9<>"$S8_ST/locks/suite.lock"; flock -n 9
  printf '{"pid":%s,"project":"holder","change":"c","command":"sleep","started_at":"now"}\n' "$$" >&9
  sleep 1 ) &
S8_HOLD=$!
sleep 0.2
BOSS_CONFIG="$S9_CONF" BOSS_STATE_DIR="$S8_ST" HERDR_ENV=0 BOSS_SUITE_LOCK_TIMEOUT_S=5 \
  bash "$ROOT/runtime/bin/boss" test slk-coalesce --project "$S9_P" --json >"$TMP/w4a-o8" 2>"$TMP/w4a-e8"
S8_RC=$?
wait "$S8_HOLD" 2>/dev/null || true
check_eq "C8 lock wait rc" "0" "$S8_RC"
check_eq "C8 stdout pure json" "pass" "$(jq -r '.result' "$TMP/w4a-o8" 2>/dev/null)"
check_not_contains "C8 stdout no wait notice" "waiting for suite lock" "$(cat "$TMP/w4a-o8")"
check_contains "C8 stderr wait notice" "waiting for suite lock" "$(cat "$TMP/w4a-e8")"

# C10: boss run-locked serializes with FIFO positions; max_heavy_runners allows
# two slots and status reports both holders.
S10_CONF="$TMP/w4a-run-locked.toml"
cat >"$S10_CONF" <<EOC
default = "opencode"
[projects]
slkp = "$S9_P"
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
EOC
S10_ST="$TMP/w4a-run-locked-state"; S10_ORDER="$TMP/w4a-run-order"; : >"$S10_ORDER"
BOSS_CONFIG="$S10_CONF" BOSS_STATE_DIR="$S10_ST" HERDR_ENV=0 BOSS_SUITE_LOCK_TIMEOUT_S=5 \
  bash "$ROOT/runtime/bin/boss" run-locked --project "$S9_P" -- sh -c "echo H >> '$S10_ORDER'; sleep 0.8" >/dev/null 2>"$TMP/w4a-rl-h.err" &
S10_H=$!
i=0; while [ "$i" -lt 50 ] && [ ! -s "$S10_ST/locks/suite.lock" ]; do sleep 0.05; i=$((i + 1)); done
BOSS_CONFIG="$S10_CONF" BOSS_STATE_DIR="$S10_ST" HERDR_ENV=0 BOSS_SUITE_LOCK_TIMEOUT_S=5 \
  bash "$ROOT/runtime/bin/boss" run-locked --project "$S9_P" -- sh -c "echo 1 >> '$S10_ORDER'" >/dev/null 2>"$TMP/w4a-rl-1.err" &
S10_1=$!
sleep 0.2
BOSS_CONFIG="$S10_CONF" BOSS_STATE_DIR="$S10_ST" HERDR_ENV=0 BOSS_SUITE_LOCK_TIMEOUT_S=5 \
  bash "$ROOT/runtime/bin/boss" run-locked --project "$S9_P" -- sh -c "echo 2 >> '$S10_ORDER'" >/dev/null 2>"$TMP/w4a-rl-2.err" &
S10_2=$!
wait "$S10_H"; wait "$S10_1"; wait "$S10_2"
check_eq "C10 FIFO order" "H 1 2" "$(paste -sd ' ' "$S10_ORDER")"
check_contains "C10 queue position shown" "queue position" "$(cat "$TMP/w4a-rl-1.err" "$TMP/w4a-rl-2.err")"
S10B_CONF="$TMP/w4a-heavy.toml"
cat >"$S10B_CONF" <<EOC
default = "opencode"
[projects]
slkp = "$S9_P"
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
[tests]
max_heavy_runners = 2
EOC
S10B_ST="$TMP/w4a-heavy-state"
BOSS_CONFIG="$S10B_CONF" BOSS_STATE_DIR="$S10B_ST" HERDR_ENV=0 BOSS_SUITE_LOCK_TIMEOUT_S=5 \
  bash "$ROOT/runtime/bin/boss" run-locked --project "$S9_P" -- sleep 0.8 >/dev/null 2>&1 &
S10_A=$!
BOSS_CONFIG="$S10B_CONF" BOSS_STATE_DIR="$S10B_ST" HERDR_ENV=0 BOSS_SUITE_LOCK_TIMEOUT_S=5 \
  bash "$ROOT/runtime/bin/boss" run-locked --project "$S9_P" -- sleep 0.8 >/dev/null 2>&1 &
S10_B=$!
i=0
while [ "$i" -lt 40 ]; do
  [ -s "$S10B_ST/locks/suite.lock" ] && [ -s "$S10B_ST/locks/suite.lock.2" ] && break
  sleep 0.05; i=$((i + 1))
done
st10="$(BOSS_CONFIG="$S10B_CONF" BOSS_STATE_DIR="$S10B_ST" HERDR_ENV=0 \
  run_lib_state "$S10B_ST" suite_lock_state_json 2>/dev/null)"
check_eq "C10 two heavy slots held" "2" "$(printf '%s' "$st10" | jq -r '.holders | length')"
wait "$S10_A"; wait "$S10_B"

# E16: a missing relative script behind nice is test_command_missing, not timeout.
MISS_CONF="$TMP/w4a-miss.toml"
cat >"$MISS_CONF" <<EOC
default = "opencode"
[projects]
missp = "$W1_P"
[runners.opencode]
kind = "opencode"
args = []
apply = "/opsx-apply {change}"
[tests.missp]
command = "nice -n 10 tools/absent-test.sh"
timeout_s = 30
EOC
rc=0
out="$(BOSS_CONFIG="$MISS_CONF" BOSS_STATE_DIR="$TMP/w4a-miss-state" HERDR_ENV=0 \
  bash "$ROOT/runtime/bin/boss" test --project "$W1_P" --json 2>"$TMP/w4a-miss-err")" || rc=$?
check_eq "E16 missing relative script rc" "1" "$rc"
check_contains "E16 missing relative script code" "test_command_missing" "$(cat "$TMP/w4a-miss-err")"
check_eq "E16 missing relative script stdout empty" "" "$out"
check_eq "E16 relative wrapper detected" "1" \
  "$(run_lib test_command_available "$W1_P" "nice -n 10 tools/absent-test.sh" >/dev/null 2>&1; printf '%d' "$?")"

# D11/D12/D13: OpenCode session cost limit, provider_credit_exhausted guard and
# retrigger --fresh-session.
P_AC3="$TMP/w4a-acp-project"; make_project "$P_AC3"
make_change "$P_AC3" acp-cost '- [ ] 1.1 Do it.'
AC3_CONF="$TMP/w4a-acp.toml"
cat >"$AC3_CONF" <<EOC
default = "opencode-cost"
[projects]
acp-test = "$P_AC3"
[models."model-a"]
provider = "stub"
vendor = "stub"
billing = "free"
limit_usd = 1.0
limit_tokens = 100000
[runners.opencode-cost]
start = "acp"
command = "opencode"
model = "model-a"
mode = ""
policy = "allow"
apply = "Follow the returned tasks."
[missions]
EOC
AC3_ST="$TMP/w4a-acp-state"; mkdir -p "$AC3_ST"
AC3_SF="$(acp_state "$AC3_ST" "$P_AC3" acp-cost)"
AC3_EV="$(acp_events_file "$AC3_ST" "$P_AC3" acp-cost)"
out="$(OPENCODE_STUB_SESSION_EXPORT_COST=2.5 OPENCODE_STUB_SESSION_EXPORT_INPUT=100 \
  BOSS_CONFIG="$AC3_CONF" HERDR_AGENTS_JSON="$ACP_AGENTS" \
  run_boss_state "$AC3_ST" dispatch acp-cost --project acp-test --runner opencode-cost)"
check_eq "D11 dispatch status" "started" "$(printf '%s' "$out" | jq -r '.status')"
acp_wait_stop "$AC3_SF" 200 || true
check_eq "D11 cost limit stop" "cost_limit" "$(jq -r '.acp.last_stop_reason' "$AC3_SF")"
check_eq "D11 state cost from session export" "2.5" "$(jq -r '.model.cost_usd' "$AC3_SF")"
check_contains "D11 wake names cost and limit" "cost 2.50 USD" "$(cat "$AC3_EV")"
check_contains "D11 wake names limit" "limit 1.00 USD" "$(cat "$AC3_EV")"
kill_acp_supervisor "$AC3_SF" 2>/dev/null || true

make_change "$AP" acp-credit '- [ ] 1.1 Do it.'
AC4_ST="$TMP/w4a-acp-credit-state"; mkdir -p "$AC4_ST"
AC4_SF="$(acp_state "$AC4_ST" "$AP" acp-credit)"
AC4_EV="$(acp_events_file "$AC4_ST" "$AP" acp-credit)"
FAKE_ACP_MODE=credit acp_boss "$AC4_ST" dispatch acp-credit --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$AC4_SF" 150 || true
acp_wait_event "$AC4_EV" wake || true
check_eq "D12 provider credit stop" "provider_credit_exhausted" "$(jq -r '.acp.last_stop_reason' "$AC4_SF")"
check_eq "D12 model stop recorded" "provider_credit_exhausted" "$(jq -r '.model.stop_reason' "$AC4_SF")"
check_contains "D12 wake names credit stop" "provider_credit_exhausted" "$(cat "$AC4_EV")"
check_contains "D12 wake no auto retrigger" "no automatic retrigger" "$(cat "$AC4_EV")"
err="$(acp_boss_fail "$AC4_ST" retrigger acp-credit --project acp-test --note "retry" 2>&1)"
check_contains "D12 retrigger blocked without confirmation" "provider_credit_exhausted" "$err"
kill_acp_supervisor "$AC4_SF" 2>/dev/null || true

make_change "$AP" acp-fresh '- [ ] 1.1 Do it.'
AC5_ST="$TMP/w4a-acp-fresh-state"; mkdir -p "$AC5_ST"
AC5_SF="$(acp_state "$AC5_ST" "$AP" acp-fresh)"
AC5_SEQ="$TMP/w4a-acp-session-seq"; rm -f "$AC5_SEQ"
FAKE_ACP_MODE=allow FAKE_ACP_SESSION_SEQ_FILE="$AC5_SEQ" \
  acp_boss "$AC5_ST" dispatch acp-fresh --project acp-test --runner opencode-acp >/dev/null
acp_wait_stop "$AC5_SF" 150 || true
OLD_SESSION="$(jq -r '.acp.session_id' "$AC5_SF")"
out="$(FAKE_ACP_MODE=allow FAKE_ACP_SESSION_SEQ_FILE="$AC5_SEQ" \
  acp_boss "$AC5_ST" retrigger acp-fresh --project acp-test --fresh-session --note "round 2")"
check_eq "D13 fresh session status" "retriggered" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "D13 fresh session flag" "true" "$(printf '%s' "$out" | jq -r '.fresh_session')"
NEW_SESSION="$(printf '%s' "$out" | jq -r '.session_id // empty')"
check_eq "D13 fresh session id changed" "1" \
  "$([ -n "$NEW_SESSION" ] && [ "$NEW_SESSION" != "$OLD_SESSION" ] && printf 1 || printf 0)"
check_eq "D13 previous session in list" "$OLD_SESSION" \
  "$(jq -r --arg old "$OLD_SESSION" '.acp.previous_sessions[] | select(. == $old)' "$AC5_SF" 2>/dev/null | head -1)"
check_eq "D13 state session is new" "$NEW_SESSION" "$(jq -r '.acp.session_id' "$AC5_SF")"
check_eq "D13 same state file and apply root" "$AP" "$(jq -r '.project' "$AC5_SF")"
check_eq "D13 state still present" "1" "$([ -f "$AC5_SF" ] && printf 1 || printf 0)"
kill_acp_supervisor "$AC5_SF" 2>/dev/null || true

# B4: settled apply with a background shell footer is waiting_background, no wake.
B4_P="$TMP/w4a-bg-project"; make_project "$B4_P"
B4_ST="$TMP/w4a-bg-state"; mkdir -p "$B4_ST/applies" "$B4_ST/cycles"
B4_SF="$B4_ST/applies/$(run_lib sha1_hex "$B4_P")-bg-wait.json"
jq -n --arg p "$B4_P" \
  '{change:"bg-wait",project:$p,agent:"apply-bg-wait",pane_id:"p-bg",tab_id:"tab-bg",
    workspace_id:"ws-1",transport:"herdr",kind:"opencode",runner:"native",
    boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",parked:false,
    last_state:"working",model:{declared:"m",status:"confirmed",billing:"free",provider:"x"}}' >"$B4_SF"
B4_PANE="$TMP/w4a-bg-pane"; printf '1 shell still running\n' >"$B4_PANE"
B4_EV="$B4_ST/cycles/$(run_lib sha1_hex "$B4_P")-bg-wait.events.jsonl"
env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$B4_ST" \
  HERDR_AGENT_STATUS=idle HERDR_LIVE_PANES="p-bg p-boss" \
  HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
  HERDR_PANE_READ_FILE="$B4_PANE" BOSS_WAITER_SETTLE_GRACE_MS=0 \
  BOSS_WAITER_BACKGROUND_POLL_S=0.1 "$BIN/deadline" 1 bash "$ROOT/runtime/bin/boss-waiter" "$B4_SF" >/dev/null 2>&1 || true
check_eq "B4 background state recorded" "waiting_background" "$(jq -r '.last_state' "$B4_SF")"
check_eq "B4 background event" "1" "$(acp_count "$B4_EV" waiting_background)"
check_eq "B4 no false wake" "0" "$(acp_count "$B4_EV" wake)"

# B5: review waiter does not wake while background shells run and no verdict exists.
B5_SIDE="$B4_ST/reviews/$(run_lib sha1_hex "$B4_P")-bg-review.json"
mkdir -p "$B4_ST/reviews"
jq -n --arg p "$B4_P" \
  '{role:"review",change:"bg-review",project:$p,workspace_id:"ws-1",
    review_root:$p,agent:"review-bg",pane_id:"p-rev-bg",round:1,
    review_file:"reviews/none.json",review_md:"reviews/none.md",
    boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1"}' >"$B5_SIDE"
B5_PANE="$TMP/w4a-rev-bg-pane"; printf '1 monitor still running\n' >"$B5_PANE"
B5_EV="$B4_ST/cycles/$(run_lib sha1_hex "$B4_P")-bg-review.events.jsonl"
env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CONFIG" BOSS_STATE_DIR="$B4_ST" \
  HERDR_AGENT_STATUS=idle HERDR_LIVE_PANES="p-rev-bg p-boss" \
  HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
  HERDR_PANE_READ_FILE="$B5_PANE" BOSS_WAITER_SETTLE_GRACE_MS=0 \
  BOSS_WAITER_BACKGROUND_POLL_S=0.1 bash "$ROOT/runtime/bin/boss-waiter" "$B5_SIDE" >/dev/null 2>&1 &
B5_PID=$!
sleep 0.6
check_eq "B5 review background no wake" "0" "$(acp_count "$B5_EV" wake)"
printf 'idle\n' >"$B5_PANE"
i=0; while [ "$i" -lt 40 ] && [ "$(acp_count "$B5_EV" wake)" -eq 0 ]; do sleep 0.1; i=$((i + 1)); done
check_eq "B5 review wakes after background ends" "1" "$(acp_count "$B5_EV" wake)"
kill "$B5_PID" 2>/dev/null || true

# B6: paste placeholder is submitted with Enter and accepted; waiter/sidecar
# setup is covered by review start arming before prompt.
B6_PANE="$TMP/w4a-paste.pane"; B6_LOG="$TMP/w4a-paste.log"; B6_KEYS="$TMP/w4a-paste.keys"
printf '[Pasted text #1 +6 lines]\n' >"$B6_PANE"; : >"$B6_LOG"; : >"$B6_KEYS"
rm -f "$TMP/w4a-paste.stalls"
HERDR_LIVE_PANES=p-send HERDR_AGENT_STATUS=idle HERDR_PROMPT_LOG="$B6_LOG" \
  HERDR_PROMPT_STALL_COUNT=1 HERDR_PROMPT_STALL_FILE="$TMP/w4a-paste.stalls" \
  HERDR_PANE_READ_FILE="$B6_PANE" HERDR_SEND_KEYS_LOG="$B6_KEYS" \
  HERDR_SEND_KEYS_CLEAR_PANE=1 BOSS_AGENT_PROMPT_RETRY_S=0 \
  run_apply_lib send_prompt p-send "long pasted prompt" >/dev/null 2>&1
check_eq "B6 paste send rc" "0" "$?"
check_eq "B6 one prompt" "1" "$(grep -c '^agent prompt ' "$B6_LOG" || true)"
check_contains "B6 enter sent" "enter" "$(cat "$B6_KEYS")"

# B7: a finished review tab is auto-replaced by --runner; a working one still
# needs --replace.
B7_P="$TMP/w4a-review-replace"; make_git_project "$B7_P"
make_change "$B7_P" rev-b7 '- [ ] 1.1 Do it.'
plan_commit "$B7_P" rev-b7 >/dev/null
B7_ST="$TMP/w4a-review-state"; mkdir -p "$B7_ST/applies" "$B7_ST/reviews"
jq -n --arg p "$B7_P" \
  '{change:"rev-b7",project:$p,workspace_id:"ws-1",agent:"apply-rev-b7",
    pane_id:null,tab_id:null,waiter_pid:null,merge_state:"none",merged:false,
    merge_test:"not_run"}' >"$B7_ST/applies/$(run_lib sha1_hex "$B7_P")-rev-b7.json"
B7_AGENTS="$(jq -nc --arg p "$B7_P" \
  '[{name:"review-review-claude--rev-b7",pane_id:"p-old",tab_id:"tab-old",workspace_id:"ws-1",cwd:$p,agent_session:{value:"ses-old"}}]')"
B7_CLOSE="$TMP/w4a-review-close.log"; : >"$B7_CLOSE"
out="$(BOSS_CONFIG="$TCONF" HERDR_AGENTS_JSON="$B7_AGENTS" HERDR_AGENT_STATUS=idle \
  HERDR_LIVE_PANES=p-old HERDR_TAB_CLOSE_LOG="$B7_CLOSE" \
  HERDR_TAB_CREATE_LOG="$TMP/w4a-b7-tab.log" HERDR_PROMPT_LOG="$TMP/w4a-b7-prompt.log" \
  HERDR_AGENT_SESSION_ID=ses-new HERDR_AGENT_START_LOG="$TMP/w4a-b7-start.log" \
  run_boss_state "$B7_ST" review start rev-b7 --project "$B7_P" --runner review-claude --json 2>"$TMP/w4a-b7.err")"
check_eq "B7 finished review auto-replaced" "started" "$(printf '%s' "$out" | jq -r '.status // empty')"
check_contains "B7 old tab closed" "tab-old" "$(cat "$B7_CLOSE")"
err="$(BOSS_CONFIG="$TCONF" HERDR_AGENTS_JSON="$B7_AGENTS" HERDR_AGENT_STATUS=working \
  HERDR_LIVE_PANES=p-old run_boss_fail_state "$B7_ST" review start rev-b7 --project "$B7_P" --runner review-claude --json 2>&1)"
check_contains "B7 working review conflict without replace" "review_runner_conflict" "$err"
out="$(BOSS_CONFIG="$TCONF" HERDR_AGENTS_JSON="$B7_AGENTS" HERDR_AGENT_STATUS=working \
  HERDR_LIVE_PANES=p-old HERDR_TAB_CLOSE_LOG="$B7_CLOSE" \
  HERDR_TAB_CREATE_LOG="$TMP/w4a-b7-tab2.log" HERDR_PROMPT_LOG="$TMP/w4a-b7-prompt.log" \
  HERDR_AGENT_SESSION_ID=ses-new2 HERDR_AGENT_START_LOG="$TMP/w4a-b7-start.log" \
  run_boss_state "$B7_ST" review start rev-b7 --project "$B7_P" --runner review-claude --replace --json 2>/dev/null)"
check_eq "B7 working review replaced with --replace" "started" "$(printf '%s' "$out" | jq -r '.status // empty')"

# E14: project profile table applies before [roles], explicit profile overrides.
E14_P="$TMP/w4a-profile-project"; make_project "$E14_P"
E14_CONF="$TMP/w4a-profile.toml"
cat >"$E14_CONF" <<EOC
default = "r-default"
[roles]
apply = "r-role"
[runners.r-default]
kind = "opencode"
[runners.r-role]
kind = "opencode"
[runners.r-prof]
kind = "opencode"
[runners.r-prof2]
kind = "opencode"
[agents.apply.a1]
runner = "r-prof"
[agents.apply.a2]
runner = "r-prof2"
[profiles.p1]
apply = "a1"
[profiles.p2]
apply = "a2"
[projects.p]
path = "$E14_P"
profile = "p1"
EOC
out="$(BOSS_CONFIG="$E14_CONF" HERDR_AGENTS_JSON='[]' \
  run_boss_state "$TMP/w4a-profile-state" status --project "$E14_P" --json 2>/dev/null)"
check_eq "E14 project profile selected" "p1" "$(printf '%s' "$out" | jq -r '.profile')"
check_eq "E14 project profile beats roles" "r-prof" "$(printf '%s' "$out" | jq -r '.roles.apply')"
out="$(BOSS_CONFIG="$E14_CONF" HERDR_AGENTS_JSON='[]' \
  run_boss_state "$TMP/w4a-profile-state" status --project "$E14_P" --profile p2 --json 2>/dev/null)"
check_eq "E14 explicit profile overrides project profile" "p2" "$(printf '%s' "$out" | jq -r '.profile')"
check_eq "E14 explicit profile runner" "r-prof2" "$(printf '%s' "$out" | jq -r '.roles.apply')"
E14_LEGACY="$TMP/w4a-profile-legacy.toml"
cat >"$E14_LEGACY" <<EOC
default = "r-default"
[roles]
apply = "r-role"
[runners.r-default]
kind = "opencode"
[runners.r-role]
kind = "opencode"
[projects]
p = "$E14_P"
EOC
out="$(BOSS_CONFIG="$E14_LEGACY" HERDR_AGENTS_JSON='[]' \
  run_boss_state "$TMP/w4a-profile-state" status --project "$E14_P" --json 2>/dev/null)"
check_eq "E14 legacy string project still roles" "r-role" "$(printf '%s' "$out" | jq -r '.roles.apply')"

# E15: journal and lessons are boss-owned and do not block plan/base gates.
E15_P="$TMP/w4a-journal-project"; make_git_project "$E15_P"
make_change "$E15_P" jg-change '- [ ] 1.1 Do it.'
plan_commit "$E15_P" jg-change >/dev/null
run_boss journal --project "$E15_P" --change jg-change "journal gate entry" >/dev/null
check_eq "E15 journal written dirty" "1" \
  "$([ -n "$(git -C "$E15_P" status --porcelain -- openspec/journal.md)" ] && printf 1 || printf 0)"
check_eq "E15 plan gate ignores journal" "" "$(run_apply_lib git_dirty_paths "$E15_P" plan)"
check_eq "E15 base gate ignores journal" "" "$(run_apply_lib git_dirty_paths "$E15_P" base)"
check_contains "E15 all gate still sees journal" "openspec/journal.md" "$(run_apply_lib git_dirty_paths "$E15_P" all)"
printf 'other\n' >"$E15_P/openspec/extra.md"
check_contains "E15 plan gate still sees other openspec" "openspec/extra.md" \
  "$(run_apply_lib git_dirty_paths "$E15_P" plan)"
rm -f "$E15_P/openspec/extra.md"

# ---------------------------------------------------- codex native runner ---
# Native Codex parity: runner validation, the shared start builder, apply and
# session starts, plan/review tabs, engine spellings, model pinning/billing,
# session-record verification, policy, doctor, docs and installer.
CX_P="$TMP/codex-project"; make_project "$CX_P"
make_change "$CX_P" codex-change '- [ ] 1.1 Code.'
CX_BASE="$TMP/codex-base.toml"
cat >"$CX_BASE" <<EOF
[projects]
codex-test = "$CX_P"

[models."gpt-6.3-astra"]
provider = "openai"
vendor = "openai"
billing = "quota"
limit_usd = 5.00

[model_providers]
codex-test = ["openai"]

[model_policy]
unpinned = "strict"
EOF
CX_CONF="$TMP/codex-clean.toml"
{
  printf 'default = "codex"\n'
  cat "$CX_BASE"
  cat <<'EOF'

[runners.codex]
kind = "codex"
model = "gpt-6.3-astra"
effort = "high"
profile = "work"
apply = "$openspec-apply-change {change}"
EOF
} >"$CX_CONF"

# 91.1 Runner validation refuses duplicate model/effort/profile flags before
# any tab or state is created; a clean Codex runner resolves.
cx_bad_runner() {
  local label="$1" body="$2" conf st tab err
  conf="$TMP/cx-bad-$label.toml"
  st="$TMP/cx-bad-$label-state"
  tab="$TMP/cx-bad-$label-tab.log"
  mkdir -p "$st"; : >"$tab"
  { cat "$CX_BASE"; printf '\n[runners.bad]\n%s\n' "$body"; } >"$conf"
  err="$(BOSS_CONFIG="$conf" HERDR_TAB_CREATE_LOG="$tab" \
    run_boss_fail_state "$st" dispatch codex-change --project "$CX_P" --runner bad 2>&1)"
  check_contains "codex validation $label: rejected" "invalid_runner_model" "$err"
  check_eq "codex validation $label: no tab" "" "$(cat "$tab")"
}
cx_bad_runner model-long 'kind = "codex"
model = "gpt-6.3-astra"
args = ["--model", "gpt-6.3-astra"]'
cx_bad_runner model-short 'kind = "codex"
model = "gpt-6.3-astra"
args = ["-m", "gpt-6.3-astra"]'
cx_bad_runner effort-config 'kind = "codex"
effort = "high"
args = ["--config", "model_reasoning_effort=low"]'
cx_bad_runner effort-short-config 'kind = "codex"
effort = "high"
args = ["-c", "model_reasoning_effort=low"]'
cx_bad_runner effort-config-equals 'kind = "codex"
effort = "high"
args = ["--config=model_reasoning_effort=low"]'
cx_bad_runner profile-long 'kind = "codex"
model = "gpt-6.3-astra"
profile = "work"
args = ["--profile", "other"]'
cx_bad_runner profile-short 'kind = "codex"
model = "gpt-6.3-astra"
profile = "work"
args = ["-p", "other"]'
cx_bad_runner model-attached 'kind = "codex"
model = "gpt-6.3-astra"
args = ["-mgpt-6.3-astra"]'
cx_bad_runner effort-attached-config 'kind = "codex"
effort = "high"
args = ["-cmodel_reasoning_effort=low"]'
cx_bad_runner profile-attached 'kind = "codex"
model = "gpt-6.3-astra"
profile = "work"
args = ["-pwork"]'

# 91.2 One shared builder: mapped model/effort/profile, explicit precedence and
# no duplicated bypass flag.
CX_BUILDER='{"kind":"codex","model":"gpt-6.3-astra","effort":"high","profile":"work","args":[]}'
check_eq "codex builder: mapped fields and bypass" "--model
gpt-6.3-astra
--config
model_reasoning_effort=high
--profile
work
--dangerously-bypass-approvals-and-sandbox" "$(run_lib runner_args_of "$CX_BUILDER")"
check_eq "codex builder: role tab uses shared builder" \
  "$(run_lib runner_args_of "$CX_BUILDER")" "$(run_lib engine_start_args plan "$CX_BUILDER")"
check_eq "codex builder: explicit sandbox wins" "--sandbox
workspace-write" "$(run_lib runner_args_of '{"kind":"codex","args":["--sandbox","workspace-write"]}')"
out="$(run_lib runner_args_of '{"kind":"codex","args":["--sandbox","workspace-write"]}')"
check_not_contains "codex builder: no default bypass with sandbox" \
  "--dangerously-bypass-approvals-and-sandbox" "$out"
out="$(run_lib runner_args_of '{"kind":"codex","args":["-s","read-only"]}')"
check_not_contains "codex builder: no default bypass with short sandbox" \
  "--dangerously-bypass-approvals-and-sandbox" "$out"
check_eq "codex builder: attached short sandbox kept" "-sread-only" \
  "$(run_lib runner_args_of '{"kind":"codex","args":["-sread-only"]}')"
check_eq "codex builder: attached short approval kept" "-anever" \
  "$(run_lib runner_args_of '{"kind":"codex","args":["-anever"]}')"
out="$(run_lib runner_args_of '{"kind":"codex","args":["-sread-only"]}')"
check_not_contains "codex builder: no default bypass with attached short sandbox" \
  "--dangerously-bypass-approvals-and-sandbox" "$out"
out="$(run_lib runner_args_of '{"kind":"codex","args":["-anever"]}')"
check_not_contains "codex builder: no default bypass with attached short approval" \
  "--dangerously-bypass-approvals-and-sandbox" "$out"
out="$(run_lib runner_args_of '{"kind":"codex","args":["--ask-for-approval","never"]}')"
check_not_contains "codex builder: no default bypass with approval" \
  "--dangerously-bypass-approvals-and-sandbox" "$out"
out="$(run_lib runner_args_of '{"kind":"codex","args":["--approve-for-me"]}')"
check_not_contains "codex builder: no default bypass with approve-for-me" \
  "--dangerously-bypass-approvals-and-sandbox" "$out"
out="$(run_lib runner_args_of '{"kind":"codex","args":["--dangerously-bypass-approvals-and-sandbox"]}')"
check_eq "codex builder: bypass not duplicated" "1" \
  "$(printf '%s\n' "$out" | grep -c -- '--dangerously-bypass-approvals-and-sandbox')"

# 91.3 Apply and session starts use the shared builder and Herdr kind codex.
CX_DSTART="$TMP/cx-dispatch-start.log"; CX_DTAB="$TMP/cx-dispatch-tab.log"
: >"$CX_DSTART"; : >"$CX_DTAB"
CX_ST="$TMP/cx-dispatch-state"; mkdir -p "$CX_ST"
out="$(BOSS_CONFIG="$CX_CONF" HERDR_AGENT_START_LOG="$CX_DSTART" HERDR_TAB_CREATE_LOG="$CX_DTAB" \
  run_boss_state "$CX_ST" dispatch codex-change --project "$CX_P" --runner codex 2>&1)"
check_eq "codex dispatch: started" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "codex dispatch: kind" "--kind codex" "$(cat "$CX_DSTART")"
check_contains "codex dispatch: model flag" "--model gpt-6.3-astra" "$(cat "$CX_DSTART")"
check_contains "codex dispatch: effort flag" "--config model_reasoning_effort=high" "$(cat "$CX_DSTART")"
check_contains "codex dispatch: profile flag" "--profile work" "$(cat "$CX_DSTART")"
check_contains "codex dispatch: bypass default" \
  "--dangerously-bypass-approvals-and-sandbox" "$(cat "$CX_DSTART")"
check_eq "codex dispatch: model pinned not unpinned" "pending" \
  "$(printf '%s' "$out" | jq -r '.model.status')"
check_eq "codex dispatch: quota billing" "quota" "$(printf '%s' "$out" | jq -r '.model.billing')"
check_eq "codex dispatch: policy unavailable" "unavailable" \
  "$(printf '%s' "$out" | jq -r '.policy.status')"
if run_lib model_runner_pinned '{"kind":"codex","model":"gpt-6.3-astra"}' >/dev/null; then ok; else
  bad "codex pinned: model_runner_pinned rejects a Codex model"
fi
check_contains "codex pinned: model_pinned_runners lists codex" "codex" \
  "$(run_lib model_pinned_runners "$(BOSS_CONFIG="$CX_CONF" run_boss config-json 2>/dev/null)")"
out="$(BOSS_CONFIG="$CX_CONF" run_boss_state "$CX_ST" model list --project "$CX_P" --json 2>/dev/null)"
check_eq "codex model list: pinned" "true" \
  "$(printf '%s' "$out" | jq -r '.runners[] | select(.runner=="codex") | .pinned')"

CX_SSTART="$TMP/cx-session-start.log"; CX_STAB="$TMP/cx-session-tab.log"
: >"$CX_SSTART"; : >"$CX_STAB"
CX_SST="$TMP/cx-session-state"; mkdir -p "$CX_SST"
out="$(BOSS_CONFIG="$CX_CONF" HERDR_AGENT_START_LOG="$CX_SSTART" HERDR_TAB_CREATE_LOG="$CX_STAB" \
  run_boss_state "$CX_SST" session --project "$CX_P" --runner codex 2>&1)"
check_eq "codex session: started" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "codex session: kind" "--kind codex" "$(cat "$CX_SSTART")"
check_contains "codex session: model flag" "--model gpt-6.3-astra" "$(cat "$CX_SSTART")"
check_contains "codex session: effort flag" "--config model_reasoning_effort=high" "$(cat "$CX_SSTART")"
check_contains "codex session: profile flag" "--profile work" "$(cat "$CX_SSTART")"
check_contains "codex session: bypass default" \
  "--dangerously-bypass-approvals-and-sandbox" "$(cat "$CX_SSTART")"

# 91.4 Provider/vendor gate still applies to a native Codex model.
CX_NOPROV="$TMP/cx-noprov.toml"
sed 's/^codex-test = \["openai"\]/codex-test = ["other"]/' "$CX_CONF" >"$CX_NOPROV"
CX_NPST="$TMP/cx-noprov-state"; mkdir -p "$CX_NPST"
err="$(BOSS_CONFIG="$CX_NOPROV" run_boss_fail_state "$CX_NPST" \
  dispatch codex-change --project "$CX_P" --runner codex 2>&1)"
check_contains "codex provider gate: refused" "provider_not_allowed" "$err"
CX_NOVENDOR="$TMP/cx-novendor.toml"
sed 's/^vendor = "openai"/vendor = "othervendor"/' "$CX_CONF" >"$CX_NOVENDOR"
err="$(BOSS_CONFIG="$CX_NOVENDOR" run_boss_fail_state "$CX_NPST" \
  dispatch codex-change --project "$CX_P" --runner codex 2>&1)"
check_contains "codex vendor gate: refused" "provider_not_allowed" "$err"

# 91.5 Quota Codex dispatches without pre-prompt confirmation; metered native
# Codex stays refused with model_confirmation_late.
make_change "$CX_P" codex-quota '- [ ] 1.1 Code.'
CX_QST="$TMP/cx-quota-state"; mkdir -p "$CX_QST"
out="$(BOSS_CONFIG="$CX_CONF" run_boss_state "$CX_QST" \
  dispatch codex-quota --project "$CX_P" --runner codex 2>&1)"
check_eq "codex quota: dispatches" "started" "$(printf '%s' "$out" | jq -r '.status')"
check_not_contains "codex quota: no late confirmation" "model_confirmation_late" "$out"
CX_METERED="$TMP/cx-metered.toml"
sed 's/^billing = "quota"/billing = "metered"/' "$CX_CONF" >"$CX_METERED"
CX_MST="$TMP/cx-metered-state"; mkdir -p "$CX_MST"
CX_MTAB="$TMP/cx-metered-tab.log"; : >"$CX_MTAB"
err="$(BOSS_CONFIG="$CX_METERED" HERDR_TAB_CREATE_LOG="$CX_MTAB" run_boss_fail_state "$CX_MST" \
  dispatch codex-change --project "$CX_P" --runner codex 2>&1)"
check_contains "codex metered: refused late" "model_confirmation_late" "$err"
check_eq "codex metered: no tab" "" "$(cat "$CX_MTAB")"

# 91.6 Read-only Codex session-record adapter: confirmed, mismatch, session
# binding, missing/unknown record and the sqlite thread fallback.
CX_SESS="$TMP/codex-sessions"; mkdir -p "$CX_SESS/2026/12/17"
cat >"$CX_SESS/2026/12/17/rollout-thr-codex-1.jsonl" <<'EOF'
{"timestamp":"2026-12-17T08:00:00Z","type":"session_meta","payload":{"id":"thr-codex-1","cwd":"/tmp","model_provider":"openai"}}
{"timestamp":"2026-12-17T08:00:01Z","type":"turn_context","payload":{"cwd":"/tmp","model":"gpt-6.3-astra","reasoning_effort":"high"}}
{"timestamp":"2026-12-17T08:00:02Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"output_tokens":5}}}}
EOF
cat >"$CX_SESS/2026/12/17/rollout-thr-other.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"thr-other","model_provider":"openai"}}
{"type":"turn_context","payload":{"model":"gpt-other","reasoning_effort":"low"}}
EOF
python3 - "$CX_SESS/2026/12/17/rollout-thr-codex-1.jsonl" "$CX_SESS/2026/12/17/rollout-thr-other.jsonl" <<'PY'
import os, sys
os.utime(sys.argv[1], (1700000000, 1700000000))
os.utime(sys.argv[2], (1800000000, 1800000000))
PY
CX_MSTATE="$TMP/cx-model-state.json"
jq -n '{model:{declared:"gpt-6.3-astra",effort_declared:"high",status:"pending"}}' >"$CX_MSTATE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm \
  --runner-json '{"kind":"codex","model":"gpt-6.3-astra","effort":"high"}' \
  --state "$CX_MSTATE" --codex-dir "$CX_SESS" --session-id thr-codex-1)"
check_eq "codex adapter: confirmed" "confirmed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "codex adapter: source" "codex_session" "$(printf '%s' "$out" | jq -r '.source')"
check_eq "codex adapter: model" "gpt-6.3-astra" "$(printf '%s' "$out" | jq -r '.model')"
check_eq "codex adapter: effort" "high" "$(printf '%s' "$out" | jq -r '.effort')"
check_eq "codex adapter: tokens" "15" "$(printf '%s' "$out" | jq -r '.tokens')"
jq -n '{model:{declared:"gpt-6.3-astra",effort_declared:"low",status:"pending"}}' >"$CX_MSTATE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm \
  --runner-json '{"kind":"codex","model":"gpt-6.3-astra","effort":"low"}' \
  --state "$CX_MSTATE" --codex-dir "$CX_SESS" --session-id thr-codex-1)"
check_eq "codex adapter: effort mismatch" "mismatch" "$(printf '%s' "$out" | jq -r '.status')"
jq -n '{model:{declared:"gpt-wrong",status:"pending"}}' >"$CX_MSTATE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm \
  --runner-json '{"kind":"codex","model":"gpt-wrong"}' \
  --state "$CX_MSTATE" --codex-dir "$CX_SESS" --session-id thr-codex-1)"
check_eq "codex adapter: model mismatch" "mismatch" "$(printf '%s' "$out" | jq -r '.status')"
jq -n '{model:{declared:"gpt-6.3-astra",status:"pending"}}' >"$CX_MSTATE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm \
  --runner-json '{"kind":"codex","model":"gpt-6.3-astra"}' \
  --state "$CX_MSTATE" --codex-dir "$CX_SESS")"
check_eq "codex adapter: newest fallback without session id" "mismatch" \
  "$(printf '%s' "$out" | jq -r '.status')"
check_eq "codex adapter: newest fallback named" "gpt-other" "$(printf '%s' "$out" | jq -r '.model')"
jq -n '{model:{declared:"gpt-6.3-astra",status:"pending"}}' >"$CX_MSTATE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm \
  --runner-json '{"kind":"codex","model":"gpt-6.3-astra"}' \
  --state "$CX_MSTATE" --codex-dir "$CX_SESS" --session-id thr-missing)"
check_eq "codex adapter: missing session unverifiable" "unverifiable" \
  "$(printf '%s' "$out" | jq -r '.status')"
CX_SUBSTR="$TMP/codex-sessions-substr"; mkdir -p "$CX_SUBSTR"
cat >"$CX_SUBSTR/rollout-prefix-thr-codex-1-extra.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"thr-other-id"}}
{"type":"turn_context","payload":{"model":"gpt-6.3-astra","reasoning_effort":"high"}}
EOF
jq -n '{model:{declared:"gpt-6.3-astra",status:"pending"}}' >"$CX_MSTATE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm \
  --runner-json '{"kind":"codex","model":"gpt-6.3-astra"}' \
  --state "$CX_MSTATE" --codex-dir "$CX_SUBSTR" --session-id thr-codex-1)"
check_eq "codex adapter: basename substring not bound" "unverifiable" \
  "$(printf '%s' "$out" | jq -r '.status')"
cat >"$CX_SUBSTR/rollout-meta.jsonl" <<'EOF'
{"type":"session_meta","payload":{"id":"thr-meta-1"}}
{"type":"turn_context","payload":{"model":"gpt-6.3-astra"}}
EOF
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm \
  --runner-json '{"kind":"codex","model":"gpt-6.3-astra"}' \
  --state "$CX_MSTATE" --codex-dir "$CX_SUBSTR" --session-id thr-meta-1)"
check_eq "codex adapter: verified metadata id binds" "confirmed" \
  "$(printf '%s' "$out" | jq -r '.status')"
CX_EMPTY="$TMP/codex-sessions-empty"; mkdir -p "$CX_EMPTY"
jq -n '{model:{declared:"gpt-6.3-astra",status:"pending"}}' >"$CX_MSTATE"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm \
  --runner-json '{"kind":"codex","model":"gpt-6.3-astra"}' \
  --state "$CX_MSTATE" --codex-dir "$CX_EMPTY")"
check_eq "codex adapter: empty store unverifiable" "unverifiable" \
  "$(printf '%s' "$out" | jq -r '.status')"
CX_UNKNOWN="$TMP/codex-sessions-unknown"; mkdir -p "$CX_UNKNOWN"
printf '{"type":"weird","payload":{"foo":"bar"}}\n' >"$CX_UNKNOWN/r.jsonl"
out="$(python3 "$ROOT/runtime/lib/boss_model.py" native-confirm \
  --runner-json '{"kind":"codex","model":"gpt-6.3-astra"}' \
  --state "$CX_MSTATE" --codex-dir "$CX_UNKNOWN")"
check_eq "codex adapter: unknown shape unverifiable" "unverifiable" \
  "$(printf '%s' "$out" | jq -r '.status')"
check_not_contains "codex adapter: unverifiable not confirmed" '"status":"confirmed"' "$out"
CX_SQLHOME="$TMP/cx-codex-home"; mkdir -p "$CX_SQLHOME/.codex"
python3 - "$CX_SQLHOME/.codex/state_5.sqlite" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE threads (id TEXT, model TEXT, reasoning_effort TEXT, updated_at INTEGER, created_at INTEGER, tokens_used INTEGER)")
con.execute("INSERT INTO threads VALUES (?,?,?,?,?,?)", ("thr-sql-1", "gpt-6.3-astra", "high", 1800000000, 1800000000, 42))
con.commit(); con.close()
PY
jq -n '{model:{declared:"gpt-6.3-astra",effort_declared:"high",status:"pending"}}' >"$CX_MSTATE"
out="$(HOME="$CX_SQLHOME" python3 "$ROOT/runtime/lib/boss_model.py" native-confirm \
  --runner-json '{"kind":"codex","model":"gpt-6.3-astra","effort":"high"}' \
  --state "$CX_MSTATE" --session-id thr-sql-1)"
check_eq "codex adapter: sqlite thread confirmed" "confirmed" "$(printf '%s' "$out" | jq -r '.status')"
check_eq "codex adapter: sqlite source" "codex_thread_record" "$(printf '%s' "$out" | jq -r '.source')"
CX_SQLMISS="$TMP/cx-codex-missing-ts"; mkdir -p "$CX_SQLMISS/.codex"
python3 - "$CX_SQLMISS/.codex/state_5.sqlite" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE threads (id TEXT, model TEXT, reasoning_effort TEXT, updated_at, created_at, tokens_used INTEGER)")
con.execute("INSERT INTO threads VALUES (?,?,?,?,?,?)", ("thr-old-1", "gpt-6.3-astra", "high", None, "not-a-time", 7))
con.commit(); con.close()
PY
jq -n '{model:{declared:"gpt-6.3-astra",status:"pending"}}' >"$CX_MSTATE"
out="$(HOME="$CX_SQLMISS" python3 "$ROOT/runtime/lib/boss_model.py" native-confirm \
  --runner-json '{"kind":"codex","model":"gpt-6.3-astra"}' \
  --state "$CX_MSTATE" --since "2026-12-17T00:00:00")"
check_eq "codex adapter: missing sqlite timestamp unverifiable" "unverifiable" \
  "$(printf '%s' "$out" | jq -r '.status')"
check_not_contains "codex adapter: missing timestamp not confirmed" '"status":"confirmed"' "$out"

# A quota Codex apply stays unverifiable without a readable record: no
# fabricated confirmation, no interrupt and no stop.
CX_WSTATE="$TMP/cx-waiter-state"; mkdir -p "$CX_WSTATE/applies"
CX_WSF="$CX_WSTATE/applies/$(run_lib sha1_hex "$CX_P")-codex-quota.json"
jq -n --arg p "$CX_P" '{change:"codex-quota",project:$p,agent:"apply-codex-quota",
  pane_id:"p-cx",tab_id:"tab-cx",workspace_id:"ws-1",transport:"herdr",kind:"codex",
  runner:"codex",boss:"boss-ws-1",boss_pane:"p-boss",boss_workspace:"ws-1",
  boss_cwd:$p,boss_cross_workspace:false,boss_cross_project:false,parked:false,
  started_at:(now|strftime("%Y-%m-%dT%H:%M:%S%z")),
  model:{declared:"gpt-6.3-astra",effort_declared:"high",status:"pending",source:null,
    confirmed:null,seen:[],cost_usd:null,tokens:null,billing:"quota",provider:"openai"}}' >"$CX_WSF"
CX_WKEYS="$TMP/cx-waiter-keys.log"; : >"$CX_WKEYS"
env PATH="$BIN:$PATH" HOME="$TMP" BOSS_CONFIG="$CX_CONF" BOSS_STATE_DIR="$CX_WSTATE" \
  BOSS_PROFILE="${BOSS_TEST_PROFILE-}" BOSS_CODEX_SESSIONS_DIR="$CX_EMPTY" \
  HERDR_ENV=1 HERDR_PANE_ID=p-cx HERDR_WORKSPACE_ID=ws-1 HERDR_LIVE_PANES="p-cx p-boss" \
  HERDR_AGENTS_JSON='[{"name":"boss-ws-1","pane_id":"p-boss","workspace_id":"ws-1"}]' \
  HERDR_SEND_KEYS_LOG="$CX_WKEYS" \
  BOSS_WAITER_SETTLE_GRACE_MS=0 BOSS_MODEL_CONFIRM_TIMEOUT_S=1 \
  "$BIN/deadline" 5 bash "$ROOT/runtime/bin/boss-waiter" "$CX_WSF" >/dev/null 2>&1 || true
check_eq "codex quota waiter: unverifiable" "unverifiable" \
  "$(jq -r '.model.status' "$CX_WSF" 2>/dev/null)"
check_eq "codex quota waiter: no fabricated confirmation" "null" \
  "$(jq -r '.model.confirmed // "null"' "$CX_WSF" 2>/dev/null)"
check_eq "codex quota waiter: no interrupt" "0" "$(grep -c 'esc' "$CX_WKEYS" 2>/dev/null || true)"

# 91.7 Policy is honest about the Codex bypass boundary.
out="$(run_lib policy_check '{"name":"codex","kind":"codex","args":[],"apply":"x"}' "$TMP")"
check_eq "codex policy: non-empty unavailable" "unavailable" "$(printf '%s' "$out" | jq -r '.status')"
check_contains "codex policy: names bypass mode" "bypass mode" "$(printf '%s' "$out" | jq -r '.hint')"
check_contains "codex policy: names missing deny list" "command-pattern deny list" "$(printf '%s' "$out" | jq -r '.hint')"
out="$(run_lib policy_check '{"name":"codex","kind":"codex","args":[],"apply":"x","deny":[]}' "$TMP")"
check_eq "codex policy: empty deny list off" "off" "$(printf '%s' "$out" | jq -r '.status')"

# 91.8 Doctor checks Codex read-only: CLI on PATH, Herdr integration
# current/unknown/stale and bypass boundary; ~/.codex/config.toml is untouched.
CX_CODEX_BIN="$TMP/cx-codex-bin"; mkdir -p "$CX_CODEX_BIN"
cat >"$CX_CODEX_BIN/codex" <<'EOF'
#!/usr/bin/env bash
echo "codex-cli 0.178.0"
EOF
chmod +x "$CX_CODEX_BIN/codex"
mkdir -p "$TMP/.codex"
printf 'sentinel = true\n' >"$TMP/.codex/config.toml"
CX_CFG_BEFORE="$(cat "$TMP/.codex/config.toml")"
CX_DOC_ST="$TMP/cx-doctor-state"; mkdir -p "$CX_DOC_ST"
CX_OK_STATUS=$'opencode: current (v13)\nclaude: current (v11)\ncodex: current (v1)'
out="$(PATH="$CX_CODEX_BIN:$PATH" BOSS_CONFIG="$CX_CONF" HERDR_INTEGRATION_STATUS="$CX_OK_STATUS" \
  run_boss_state "$CX_DOC_ST" doctor --project "$CX_P" --json 2>/dev/null)"
check_eq "codex doctor: binary ok" "ok" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_runner:codex") | .status')"
check_eq "codex doctor: integration ok" "ok" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_integration:codex") | .status')"
check_eq "codex doctor: bypass boundary warn" "warn" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .status')"
check_contains "codex doctor: bypass hint" "bypass mode" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .hint')"
check_contains "codex doctor: no file changed note" "boss doctor changed no file" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .hint')"
text="$(PATH="$CX_CODEX_BIN:$PATH" BOSS_CONFIG="$CX_CONF" HERDR_INTEGRATION_STATUS="$CX_OK_STATUS" \
  run_boss_state "$CX_DOC_ST" doctor --project "$CX_P" 2>/dev/null)"
check_contains "codex doctor text: runner check" "codex_runner:codex: ok" "$text"
check_contains "codex doctor text: integration check" "codex_integration:codex: ok" "$text"
check_contains "codex doctor text: bypass check" "codex_bypass:codex: warn" "$text"
out="$(PATH="$CX_CODEX_BIN:$PATH" BOSS_CONFIG="$CX_CONF" \
  HERDR_INTEGRATION_STATUS=$'opencode: current (v13)\nclaude: current (v11)\ncodex: stale (v1)' \
  run_boss_state "$CX_DOC_ST" doctor --project "$CX_P" --json 2>/dev/null)"
check_eq "codex doctor: stale integration fails" "fail" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_integration:codex") | .status')"
check_contains "codex doctor: stale integration hint" "codex integration is not current" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_integration:codex") | .hint')"
out="$(PATH="$CX_CODEX_BIN:$PATH" BOSS_CONFIG="$CX_CONF" \
  HERDR_INTEGRATION_STATUS=$'opencode: current (v13)\nclaude: current (v11)' \
  run_boss_state "$CX_DOC_ST" doctor --project "$CX_P" --json 2>/dev/null)"
check_eq "codex doctor: unknown integration fails" "fail" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_integration:codex") | .status')"
check_contains "codex doctor: unknown integration hint" "no codex integration (unknown)" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_integration:codex") | .hint')"
CX_NOBIN="$TMP/cx-nobin"; mkdir -p "$CX_NOBIN"
for cmd in bash sh env jq python3 git sed awk grep cut sort uniq tr wc head tail cat stat date sleep ps find dirname basename mktemp rm mkdir mv cp chmod ln touch printf test flock timeout gtimeout openssl sha1sum sha256sum readlink realpath paste uname hostname id whoami expr seq; do
  p="$(command -v "$cmd" 2>/dev/null || true)"
  [ -n "$p" ] && ln -sf "$p" "$CX_NOBIN/$cmd"
done
out="$(PATH="$CX_NOBIN" BOSS_CONFIG="$CX_CONF" HERDR_INTEGRATION_STATUS="$CX_OK_STATUS" \
  run_boss_state "$CX_DOC_ST" doctor --project "$CX_P" --json 2>/dev/null)"
check_eq "codex doctor: missing CLI fails" "fail" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_runner:codex") | .status')"
check_contains "codex doctor: missing CLI hint" "codex CLI on PATH" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_runner:codex") | .hint')"
CX_DOC_OVERRIDE="$TMP/cx-doctor-override.toml"
sed 's/^apply = .*/args = ["--sandbox", "workspace-write"]\napply = "$openspec-apply-change {change}"/' "$CX_CONF" >"$CX_DOC_OVERRIDE"
out="$(PATH="$CX_CODEX_BIN:$PATH" BOSS_CONFIG="$CX_DOC_OVERRIDE" HERDR_INTEGRATION_STATUS="$CX_OK_STATUS" \
  run_boss_state "$CX_DOC_ST" doctor --project "$CX_P" --json 2>/dev/null)"
check_eq "codex doctor: explicit sandbox boundary ok" "ok" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .status')"
check_contains "codex doctor: explicit sandbox wording" "explicit sandbox/approval flags" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .hint')"
CX_DOC_BYPASS="$TMP/cx-doctor-explicit-bypass.toml"
sed 's/^apply = .*/args = ["--dangerously-bypass-approvals-and-sandbox"]\napply = "$openspec-apply-change {change}"/' "$CX_CONF" >"$CX_DOC_BYPASS"
out="$(PATH="$CX_CODEX_BIN:$PATH" BOSS_CONFIG="$CX_DOC_BYPASS" HERDR_INTEGRATION_STATUS="$CX_OK_STATUS" \
  run_boss_state "$CX_DOC_ST" doctor --project "$CX_P" --json 2>/dev/null)"
check_eq "codex doctor: explicit bypass ok" "ok" \
  "$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .status')"
cx_bypass_hint="$(printf '%s' "$out" | jq -r '.checks[] | select(.id=="codex_bypass:codex") | .hint')"
check_contains "codex doctor: explicit bypass wording" "sets the explicit Codex bypass flag" "$cx_bypass_hint"
check_not_contains "codex doctor: explicit bypass not called override" "overrides Codex bypass mode" "$cx_bypass_hint"
check_eq "codex doctor: config.toml untouched" "$CX_CFG_BEFORE" "$(cat "$TMP/.codex/config.toml")"

# 91.9 Documentation: README field table and spelling text, shared RUN block.
readme_cx="$(cat "$ROOT/README.md")"
cx_field_table="$(printf '%s\n' "$readme_cx" | sed -n '/^| Field | Meaning |$/,/^$/p')"
check_contains "codex README table: model" '`model`' "$cx_field_table"
check_contains "codex README table: effort" '`effort`' "$cx_field_table"
check_contains "codex README table: profile" '`profile`' "$cx_field_table"
check_contains "codex README table: codex" 'codex' "$cx_field_table"
check_contains "codex README table: bypass default" \
  '--dangerously-bypass-approvals-and-sandbox' "$cx_field_table"
check_contains "codex README: explore spelling" '$openspec-explore' "$readme_cx"
check_contains "codex README: propose spelling" '$openspec-propose' "$readme_cx"
check_contains "codex README: quota billing" 'billing = "quota"' "$readme_cx"
check_contains "codex README: no fabricated confirmation" \
  'never fabricates `confirmed` without a readable session record' "$readme_cx"
check_contains "codex README: unverifiable quota apply" 'reports its model status as `unverifiable`' "$readme_cx"
check_contains "codex README layout: JSONL adapter" "Codex JSONL rollout" "$readme_cx"
check_contains "codex README layout: thread-state adapter" "thread-state database" "$readme_cx"
boss_model_src="$(cat "$ROOT/runtime/lib/boss_model.py")"
check_contains "codex model header: --codex-dir" "[--codex-dir <dir>]" "$boss_model_src"
check_contains "codex model header: env override" "BOSS_CODEX_SESSIONS_DIR" "$boss_model_src"
for f in "$ROOT/vision/SKILL.md" "$ROOT/boss/SKILL.md"; do
  name="$(basename "$(dirname "$f")")"
  doc="$(cat "$f")"
  check_contains "codex skill ($name): explore spelling" '$openspec-explore' "$doc"
  check_contains "codex skill ($name): propose spelling" '$openspec-propose' "$doc"
  check_contains "codex skill ($name): apply template" '$openspec-apply-change {change}' "$doc"
  check_contains "codex skill ($name): bypass default" \
    '--dangerously-bypass-approvals-and-sandbox' "$doc"
  check_contains "codex skill ($name): profile mapping" '--profile <value>' "$doc"
  check_contains "codex skill ($name): quota billing" 'billing = "quota"' "$doc"
  check_contains "codex skill ($name): unverifiable" 'unverifiable' "$doc"
  check_contains "codex skill ($name): no fabricated confirmation" 'fabricated `confirmed`' "$doc"
  check_contains "codex skill ($name): policy boundary" 'command-pattern deny list' "$doc"
  check_contains "codex skill ($name): doctor no write" '~/.codex/config.toml' "$doc"
done

# --------------------------------------------------------------- result ---

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
