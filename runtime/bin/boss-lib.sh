#!/usr/bin/env bash
# shellcheck disable=SC2034  # this file defines globals that the other
# runtime files read; a per-line directive cannot cover a cross-file use.
# Shared helpers for the openspec-boss scripts (bin/boss, bin/boss-waiter).
# Sourced, never executed directly. Comments and messages are in English.

set -u

# --- Paths (overridable via environment) ---
BOSS_CONFIG="${BOSS_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/openspec-boss/boss.toml}"
BOSS_STATE_DIR="${BOSS_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/openspec-boss}"
BOSS_APPLIES_DIR="$BOSS_STATE_DIR/applies"
BOSS_LOGS_DIR="$BOSS_STATE_DIR/logs"
BOSS_CYCLES_DIR="$BOSS_STATE_DIR/cycles"
BOSS_BOSSES_DIR="$BOSS_STATE_DIR/bosses"
BOSS_INBOX_DIR="$BOSS_STATE_DIR/inbox"
BOSS_WORKTREES_DIR="$BOSS_STATE_DIR/worktrees"
# Trial records for metered models (model-selection capability).
BOSS_MODELS_DIR="$BOSS_STATE_DIR/models"
# Sidecar state for the live review tab: the runner and vendor that the tab
# actually started with, so a later reuse cannot relabel it from configuration.
BOSS_REVIEWS_DIR="$BOSS_STATE_DIR/reviews"
# Sidecar state for plan tabs: the identity (scope and agent tag), runner and
# tab/pane that a plan start created.
BOSS_PLANS_DIR="$BOSS_STATE_DIR/plans"

# cpu_count -- number of online CPUs, or 1 when it cannot be determined.
cpu_count() {
  local n
  n="$(nproc 2>/dev/null || true)"
  [ -n "$n" ] || n="$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)"
  [ -n "$n" ] || n=1
  printf '%s\n' "$n"
}

# --- Tunables ---
BOSS_AGENT_NAME="${BOSS_AGENT_NAME:-boss}"
BOSS_WAITER_MAX_S="${BOSS_WAITER_MAX_S:-7200}"
BOSS_AGENT_START_TIMEOUT_MS="${BOSS_AGENT_START_TIMEOUT_MS:-120000}"
BOSS_AGENT_BUSY_RETRY_MS="${BOSS_AGENT_BUSY_RETRY_MS:-30000}"
BOSS_AGENT_TUI_TIMEOUT_MS="${BOSS_AGENT_TUI_TIMEOUT_MS:-60000}"
BOSS_AGENT_PROMPT_TIMEOUT_MS="${BOSS_AGENT_PROMPT_TIMEOUT_MS:-90000}"
# Short bounded probe for 'boss model check <runner> --start': the throwaway
# tab only needs long enough to show ready or a start dialog.
BOSS_MODEL_CHECK_TIMEOUT_MS="${BOSS_MODEL_CHECK_TIMEOUT_MS:-15000}"
# Backoff between prompt retries, capped at 15 s. A test sets it to 0 so a
# rejected prompt can be retried without waiting.
BOSS_AGENT_PROMPT_RETRY_S="${BOSS_AGENT_PROMPT_RETRY_S:-2}"
BOSS_RUNNER_READY_TIMEOUT_MS="${BOSS_RUNNER_READY_TIMEOUT_MS:-90000}"
# Whether BOSS_REVIEW_TEST_TIMEOUT_S was set explicitly. The default below must
# not outrank a project's [tests.<project>].timeout_s; only a real environment
# value does. Recorded before the default is applied.
if [ -n "${BOSS_REVIEW_TEST_TIMEOUT_S+x}" ] && [ -n "${BOSS_REVIEW_TEST_TIMEOUT_S}" ]; then
  BOSS_REVIEW_TEST_TIMEOUT_S_EXPLICIT=true
else
  BOSS_REVIEW_TEST_TIMEOUT_S_EXPLICIT=false
fi
BOSS_REVIEW_TEST_TIMEOUT_S="${BOSS_REVIEW_TEST_TIMEOUT_S:-300}"
# Shared suite lock: one host-wide flock around boss-managed test runs.
# BOSS_SUITE_LOCK_TIMEOUT_S bounds the wait for the lock, never the test itself.
BOSS_SUITE_LOCK_TIMEOUT_S="${BOSS_SUITE_LOCK_TIMEOUT_S:-3600}"
BOSS_WAITER_STALL_MS="${BOSS_WAITER_STALL_MS:-2700000}"
# After dispatch/retrigger/answer the apply may still sit at its old settled
# state for a moment (the prompt has not been taken yet). Before the first
# settle is reported, the waiter waits up to this many milliseconds for the
# apply to become active, so a stale 'idle' is not reported as a completion.
# 0 disables the gate.
BOSS_WAITER_SETTLE_GRACE_MS="${BOSS_WAITER_SETTLE_GRACE_MS:-5000}"

# --- ACP transport tunables ------------------------------------------------
# An ACP apply is driven by a detached boss-acp supervisor instead of a
# Herdr-native agent. Dispatch waits this long for the supervisor to finish the
# handshake and write the session id (or an error) before it gives up. The
# supervisor allows 60 s for initialize and 120 s for session/new, so the
# default leaves headroom for a slow host (for example a loaded Pi) without a
# dead process waiting the full budget: acp_wait_ready detects an exited
# supervisor early.
BOSS_ACP_START_TIMEOUT_MS="${BOSS_ACP_START_TIMEOUT_MS:-240000}"
# A turn that does not answer within this time is recorded as 'turn_timeout'
# instead of waking as if the turn had ended. The default is two hours: above
# any expected command (the full suite takes about eight minutes) and below an
# unattended hang. 0 disables the timeout explicitly.
BOSS_ACP_TURN_TIMEOUT_S="${BOSS_ACP_TURN_TIMEOUT_S:-7200}"
# A working turn whose transcript has made no progress for this long wakes the
# boss once with 'stalled' and the last activity. The supervisor checks every
# min(30 s, this value / 2). Blocked turns are excluded. 0 disables the check.
BOSS_ACP_STALL_S="${BOSS_ACP_STALL_S:-1800}"
# How long 'boss interrupt' waits for the agent to confirm the cancellation
# before it records 'cancel_unconfirmed'.
BOSS_ACP_CANCEL_TIMEOUT_S="${BOSS_ACP_CANCEL_TIMEOUT_S:-15}"
# The supervisor writes a heartbeat this often (seconds).
BOSS_ACP_HEARTBEAT_S="${BOSS_ACP_HEARTBEAT_S:-5}"
# Rotate the per-apply JSONL transcript at this size (bytes).
BOSS_ACP_TRANSCRIPT_MAX_BYTES="${BOSS_ACP_TRANSCRIPT_MAX_BYTES:-8388608}"

# Resource notice before 'boss dispatch': warn (never block) when the number of
# open applies, the free memory or the 1-minute load reaches a threshold.
# BOSS_DISPATCH_MAX_LOAD defaults to the number of CPUs.
BOSS_DISPATCH_MAX_APPLIES="${BOSS_DISPATCH_MAX_APPLIES:-3}"
BOSS_DISPATCH_MIN_FREE_MB="${BOSS_DISPATCH_MIN_FREE_MB:-1024}"
BOSS_DISPATCH_MAX_LOAD="${BOSS_DISPATCH_MAX_LOAD:-$(cpu_count)}"
# The resource helpers read these files; overridable so a system without /proc
# (macOS) or a test can point them elsewhere. A missing or unreadable file drops
# the respective check instead of failing.
BOSS_MEMINFO_FILE="${BOSS_MEMINFO_FILE:-/proc/meminfo}"
BOSS_LOADAVG_FILE="${BOSS_LOADAVG_FILE:-/proc/loadavg}"
# Caps for the lessons block injected into an apply prompt: at most this many
# active lesson lines and this many characters, taken global-first.
BOSS_LESSONS_MAX="${BOSS_LESSONS_MAX:-20}"
BOSS_LESSONS_MAX_CHARS="${BOSS_LESSONS_MAX_CHARS:-2000}"
# How many retriggers the Explorer allows a change before it gives up on it and
# turns the remaining work into a follow-up change (see the skill).
BOSS_MAX_RETRIGGERS="${BOSS_MAX_RETRIGGERS:-3}"

# Appended to every apply prompt unless the runner overrides or disables it:
# the apply must end its turn, the boss is woken by the waiter and retriggers.
BOSS_APPLY_YIELD_DEFAULT="When done or paused, end your turn and stop. Do not wait or poll for a review - the boss is woken automatically and will retrigger you."

# Env for an opencode V1 runner without an explicit 'env' field: inline config
# with the highest standard precedence, so only tabs started by boss get it.
# OpenCode V2 reads this from its shared background server, not per tab, so the
# V2 path uses '--auto' instead and never injects this default.
BOSS_OPENCODE_ENV_DEFAULT='OPENCODE_CONFIG_CONTENT={"permission":"allow"}'

# Cached result of the OpenCode major-version probe: "2", "1" or "unknown".
# Empty means the probe has not run yet in this process.
BOSS_OPENCODE_MAJOR="${BOSS_OPENCODE_MAJOR:-}"

# When set (by bin/boss-waiter), log() appends to this file instead of stderr.
BOSS_LOG_FILE="${BOSS_LOG_FILE:-}"

# Version of the runtime. 'boss --version' prints it together with the commit
# of the checkout it runs from (when there is one), so an installed copy can be
# traced back to the source it was vendored from.
BOSS_VERSION="1.13.0"

# Locking: a lock is a directory created with mkdir, which is atomic on every
# POSIX filesystem (NFS included) and needs no flock. A lock is broken when its
# holder is gone or when it is older than BOSS_LOCK_STALE_S, so a killed command
# never blocks the state. BOSS_LOCK_TIMEOUT_MS bounds the wait; state writes
# continue without the lock rather than failing when it cannot be had.
BOSS_LOCK_TIMEOUT_MS="${BOSS_LOCK_TIMEOUT_MS:-5000}"
BOSS_LOCK_STALE_S="${BOSS_LOCK_STALE_S:-60}"
BOSS_LOCKS_DIR="$BOSS_STATE_DIR/locks"

# Commands an apply never needs. A runner can extend the list with
# 'deny = [...]' in its [runners.<name>] table; the doctor verifies that the
# agent configuration in effect actually denies them and dispatch reports the
# result as 'policy'. This is defence in depth: the apply agent still runs with
# broad permissions, and the charter remains the authoritative boundary.
BOSS_POLICY_DENY_DEFAULT='git push --force
git push -f
git push --mirror
git push --delete
git filter-branch
git filter-repo'

now_iso() {
  date '+%Y-%m-%dT%H:%M:%S%z'
}

# epoch_of_iso <iso> -- epoch seconds for a timestamp in the format now_iso
# emits (YYYY-MM-DDTHH:MM:SS+ZZZZ). Tries GNU 'date -d' first and falls back
# to BSD 'date -j -f' (macOS), which has no '-d'. Prints nothing when neither
# parser understands the value, so callers keep a missing/odd timestamp neutral.
epoch_of_iso() {
  local iso="${1:-}" out
  [ -n "$iso" ] || return 0
  out="$(date -d "$iso" +%s 2>/dev/null || true)"
  if [ -z "$out" ]; then
    out="$(date -j -f '%Y-%m-%dT%H:%M:%S%z' "$iso" +%s 2>/dev/null || true)"
  fi
  [ -n "$out" ] && printf '%s' "$out"
}

# now_ms -- current time in milliseconds since the epoch. GNU 'date' prints
# real milliseconds for '%3N'; BSD/macOS 'date' has no '%N' and prints a literal
# '3N', which the probe below detects once, and whole seconds are used instead.
# Every deadline and comparison uses this helper, so the coarser resolution is
# consistent and timeouts keep working on either platform.
BOSS_NOW_MS_PRECISE="${BOSS_NOW_MS_PRECISE:-}"
now_ms() {
  local out
  if [ -z "$BOSS_NOW_MS_PRECISE" ]; then
    out="$(date +%s%3N 2>/dev/null || true)"
    case "$out" in
      *[!0-9]*|"") BOSS_NOW_MS_PRECISE=0 ;;
      *) BOSS_NOW_MS_PRECISE=1 ;;
    esac
  fi
  if [ "$BOSS_NOW_MS_PRECISE" = "1" ]; then
    out="$(date +%s%3N 2>/dev/null || true)"
    case "$out" in *[!0-9]*|"") out="" ;; esac
    [ -n "$out" ] && { printf '%s\n' "$out"; return 0; }
  fi
  printf '%s\n' "$(( $(date +%s) * 1000 ))"
}

# --- Locking ------------------------------------------------------------
# lock_holder_alive <lock-dir> -- 0 when the recorded holder process is alive.
lock_holder_alive() {
  local pid
  pid="$(cat "$1/pid" 2>/dev/null || true)"
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null
}

# lock_age_s <lock-dir> -- age of the lock directory in seconds (0 when the
# mtime cannot be read, which keeps the lock treated as fresh).
lock_age_s() {
  local mtime
  mtime="$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || true)"
  case "$mtime" in ''|*[!0-9]*) printf '0'; return 0 ;; esac
  printf '%s' "$(( $(date +%s) - mtime ))"
}

# lock_acquire <lock-dir> [<timeout-ms>] -- take the lock or return 1 after the
# timeout. A lock whose holder is gone, or that is older than BOSS_LOCK_STALE_S,
# is broken and retried, so a killed process cannot block the state forever.
lock_acquire() {
  local dir="$1" timeout="${2:-$BOSS_LOCK_TIMEOUT_MS}" deadline
  deadline=$(( $(now_ms) + timeout ))
  mkdir -p "$(dirname "$dir")" 2>/dev/null || true
  while :; do
    if mkdir "$dir" 2>/dev/null; then
      printf '%s\n' "$$" >"$dir/pid" 2>/dev/null || true
      return 0
    fi
    if ! lock_holder_alive "$dir" || [ "$(lock_age_s "$dir")" -ge "$BOSS_LOCK_STALE_S" ]; then
      rm -rf "$dir" 2>/dev/null || true
      continue
    fi
    [ "$(now_ms)" -lt "$deadline" ] || return 1
    sleep 0.05 2>/dev/null || sleep 1
  done
}

# lock_release <lock-dir> -- drop the lock, but only when this process holds it,
# so a lock broken by someone else is never removed twice.
lock_release() {
  local dir="$1" pid
  [ -n "$dir" ] || return 0
  pid="$(cat "$dir/pid" 2>/dev/null || true)"
  if [ -z "$pid" ] || [ "$pid" = "$$" ]; then
    rm -rf "$dir" 2>/dev/null || true
  fi
}

# lock_key <text> -- a filesystem-safe key for a lock path (sha1 of the text).
lock_key() {
  sha1_hex "$1"
}

# state_lock <state-file> -- lock path guarding one apply's state file.
state_lock() {
  printf '%s/%s.lock\n' "$BOSS_LOCKS_DIR" "$(lock_key "${1:-state}")"
}

# dispatch_lock <project> <change> -- lock path serializing the dispatch of one
# change, so two bosses cannot pass the 'already running' check and start two
# applies for the same change at the same time.
dispatch_lock() {
  printf '%s/%s.lock\n' "$BOSS_LOCKS_DIR" "$(lock_key "dispatch:$1:$2")"
}

# --- Shared suite lock ---------------------------------------------------
# One host-wide lock (or up to [tests] max_heavy_runners slot locks) guards
# every boss-managed heavy command. Locks are held with flock so the kernel
# releases them on exit, crash or reboot; the holder writes JSON metadata
# (pid, boot id, project, change, sha, command, started_at, result_file) into
# the slot file while the lock is held. Waiters enqueue in a FIFO ticket queue;
# a request for the same project+change+sha+command as a running holder waits
# for and adopts that holder's result instead of running twice.
BOSS_SUITE_LOCK_HELD=0
BOSS_SUITE_LOCK_FD_OPEN=0
BOSS_SUITE_LOCK_SLOT_FILE=""
BOSS_SUITE_LOCK_COALESCED=0
BOSS_SUITE_LOCK_ADOPTED_JSON=""
BOSS_SUITE_LOCK_ADOPTED_RESULT=""
BOSS_SUITE_LOCK_ADOPTED_EXIT=""
BOSS_SUITE_LOCK_ADOPTED_LOG=""
BOSS_SUITE_LOCK_ADOPTED_TAIL=""
BOSS_SUITE_LOCK_RESULT_FILE=""
BOSS_SUITE_LOCK_SHA=""
BOSS_SUITE_LOCK_PROJECT=""
BOSS_SUITE_LOCK_CHANGE=""
BOSS_SUITE_LOCK_COMMAND=""
BOSS_SUITE_LOCK_STARTED_AT=""

# suite_lock_path -- path of the first shared suite lock slot.
suite_lock_path() {
  printf '%s/suite.lock\n' "$BOSS_LOCKS_DIR"
}

# suite_lock_slot_path <index> -- path of one heavy-run slot file. Slot 1 is
# the historical suite.lock path; extra slots are suite.lock.2 ... .
suite_lock_slot_path() {
  local n="${1:-1}"
  if [ "$n" = "1" ] || [ -z "$n" ]; then
    printf '%s/suite.lock\n' "$BOSS_LOCKS_DIR"
  else
    printf '%s/suite.lock.%s\n' "$BOSS_LOCKS_DIR" "$n"
  fi
}

# suite_lock_slots -- configured number of concurrent heavy-run slots: env
# BOSS_MAX_HEAVY_RUNNERS, then [tests] max_heavy_runners, default 1.
suite_lock_slots() {
  local env_val="${BOSS_MAX_HEAVY_RUNNERS:-}" val=""
  if [ -n "$env_val" ]; then
    val="$env_val"
  elif [ -f "$BOSS_CONFIG" ] && command -v python3 >/dev/null 2>&1; then
    val="$(python3 - "$BOSS_CONFIG" 2>/dev/null <<'PY'
import sys
try:
    import tomllib
except ModuleNotFoundError:
    sys.exit(0)
try:
    with open(sys.argv[1], "rb") as f:
        cfg = tomllib.load(f)
except Exception:
    sys.exit(0)
tests = cfg.get("tests")
value = tests.get("max_heavy_runners") if isinstance(tests, dict) else None
if isinstance(value, int) and not isinstance(value, bool):
    print(value)
PY
)"
  fi
  case "$val" in
    "") val=1 ;;
    *[!0-9]*|0*) die_json "invalid_max_heavy_runners" "max_heavy_runners must be a positive integer, got '$val'" ;;
  esac
  [ "$val" -ge 1 ] 2>/dev/null || die_json "invalid_max_heavy_runners" "max_heavy_runners must be a positive integer, got '$val'"
  printf '%s' "$val"
}

# host_boot_id -- kernel boot id when available, so stale apply/suite metadata
# from an earlier boot is distinguishable; 'unknown' otherwise.
host_boot_id() {
  local id=""
  if [ -r /proc/sys/kernel/random/boot_id ]; then
    id="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)"
  fi
  if [ -z "$id" ] && command -v sysctl >/dev/null 2>&1; then
    id="$(sysctl -n kern.boottime 2>/dev/null | tr -d ' ' || true)"
  fi
  printf '%s' "${id:-unknown}"
}

# suite_lock_boot_id -- boot id stored in suite-lock holder metadata.
suite_lock_boot_id() {
  host_boot_id
}

# suite_lock_enabled -- 0 when the shared suite lock is enabled. The default is
# on; [tests] suite_lock = false disables it, and BOSS_SUITE_LOCK=on|1 or
# off|0 overrides the config for one process (the environment wins).
suite_lock_enabled() {
  local env_val="${BOSS_SUITE_LOCK:-}" val=""
  case "$(printf '%s' "$env_val" | tr '[:upper:]' '[:lower:]')" in
    on|1|true) return 0 ;;
    off|0|false) return 1 ;;
  esac
  if [ -f "$BOSS_CONFIG" ] && command -v python3 >/dev/null 2>&1; then
    val="$(python3 - "$BOSS_CONFIG" 2>/dev/null <<'PY'
import sys
try:
    import tomllib
except ModuleNotFoundError:
    sys.exit(0)
try:
    with open(sys.argv[1], "rb") as f:
        cfg = tomllib.load(f)
except Exception:
    sys.exit(0)
tests = cfg.get("tests")
value = tests.get("suite_lock") if isinstance(tests, dict) else None
if isinstance(value, bool):
    print("true" if value else "false")
elif isinstance(value, str):
    print(value.strip().lower())
PY
)"
  fi
  case "$val" in
    false|off|0|no) return 1 ;;
    *) return 0 ;;
  esac
}

# suite_lock_holder_json [<lock-file>] -- compact JSON holder metadata from the
# lock file, or empty when the file is missing, empty or not valid metadata.
suite_lock_holder_json() {
  local lock="${1:-$(suite_lock_path)}" raw
  [ -f "$lock" ] || return 0
  raw="$(cat "$lock" 2>/dev/null || true)"
  [ -n "$raw" ] || return 0
  printf '%s' "$raw" | jq -ce 'if type == "object" and (.pid != null) then . else empty end' 2>/dev/null || true
}

# suite_lock_holder_desc <holder-json> -- one-line holder description naming
# project, change, pid, start time and command.
suite_lock_holder_desc() {
  local holder="${1:-}" out
  [ -n "$holder" ] || { printf 'unknown holder'; return 0; }
  out="$(printf '%s' "$holder" | jq -r '"project=\(.project // "-") change=\(.change // "-") pid=\(.pid // "-") started_at=\(.started_at // "-") command=\(.command // "-")"' 2>/dev/null || true)"
  printf '%s' "${out:-unknown holder}"
}

# suite_lock_slot_held <slot-file> -- 0 when the slot lock is currently held.
suite_lock_slot_held() {
  local lock="$1"
  [ -f "$lock" ] || return 1
  command -v flock >/dev/null 2>&1 || return 1
  if flock -n "$lock" -c : >/dev/null 2>&1; then
    return 1
  fi
  return 0
}

# suite_lock_first_holder_json -- compact metadata of the first held slot, or
# empty when no slot is held.
suite_lock_first_holder_json() {
  local slots n path holder
  slots="$(suite_lock_slots 2>/dev/null || printf 1)"
  n=1
  while [ "$n" -le "$slots" ]; do
    path="$(suite_lock_slot_path "$n")"
    if suite_lock_slot_held "$path"; then
      holder="$(suite_lock_holder_json "$path")"
      if [ -n "$holder" ]; then
        printf '%s' "$holder"
        return 0
      fi
    fi
    n=$((n + 1))
  done
  return 0
}

# suite_lock_report_wait <holder-json> [<position> <total>] -- visible notice
# while this process waits for another heavy run to release a slot. Always on
# stderr so `boss test --json` keeps stdout pure JSON.
suite_lock_report_wait() {
  local holder="$1" position="${2:-}" total="${3:-}" desc suffix=""
  desc="$(suite_lock_holder_desc "$holder")"
  if [ -n "$position" ] && [ -n "$total" ]; then
    suffix=" (queue position $position of $total)"
  fi
  if [ -n "${BOSS_LOG_FILE:-}" ]; then
    log "suite lock: waiting for suite lock held by $desc$suffix"
  fi
  printf 'waiting for suite lock held by %s%s\n' "$desc" "$suffix" >&2
}

# suite_lock_state_json -- compact {enabled, holder, holders} describing the
# lock for status and doctor. When no slot is held, holder is null even if
# stale metadata from a crash remains in the files.
suite_lock_state_json() {
  if ! suite_lock_enabled; then
    jq -nc '{enabled: false, holder: null, holders: []}'
    return 0
  fi
  local slots n path holder holders="[]"
  slots="$(suite_lock_slots 2>/dev/null || printf 1)"
  n=1
  while [ "$n" -le "$slots" ]; do
    path="$(suite_lock_slot_path "$n")"
    if suite_lock_slot_held "$path"; then
      holder="$(suite_lock_holder_json "$path")"
      if [ -n "$holder" ]; then
        holders="$(printf '%s' "$holders" | jq -c --argjson h "$holder" '. + [$h]')"
      fi
    fi
    n=$((n + 1))
  done
  if [ "$holders" != "[]" ]; then
    printf '%s' "$holders" | jq -c --argjson enabled true '{
      enabled: $enabled, holder: .[0], holders: .
    }'
  else
    jq -nc '{enabled: true, holder: null, holders: []}'
  fi
}

# suite_lock_state_desc <state-json> -- short text: off, on (holder: none), or
# on (holder: ...), or on (holders: ...).
suite_lock_state_desc() {
  local state="$1" enabled count holder desc out=""
  enabled="$(printf '%s' "$state" | jq -r '.enabled // false' 2>/dev/null || printf false)"
  if [ "$enabled" != "true" ]; then
    printf 'off'
    return 0
  fi
  count="$(printf '%s' "$state" | jq -r '(.holders // []) | length' 2>/dev/null || printf 0)"
  if [ "$count" -eq 0 ]; then
    holder="$(printf '%s' "$state" | jq -c '.holder // empty' 2>/dev/null || true)"
    if [ -n "$holder" ]; then
      printf 'on (holder: %s)' "$(suite_lock_holder_desc "$holder")"
    else
      printf 'on (holder: none)'
    fi
    return 0
  fi
  while IFS= read -r holder; do
    [ -n "$holder" ] || continue
    desc="$(suite_lock_holder_desc "$holder")"
    out="${out:+$out; }$desc"
  done < <(printf '%s' "$state" | jq -c '.holders[]? // empty' 2>/dev/null)
  [ -n "$out" ] || out="none"
  if [ "$count" -eq 1 ]; then
    printf 'on (holder: %s)' "$out"
  else
    printf 'on (holders: %s)' "$out"
  fi
}

# --- suite queue helpers -------------------------------------------------
suite_queue_file() {
  printf '%s/suite.queue\n' "$BOSS_LOCKS_DIR"
}

suite_queue_read() {
  local qf
  qf="$(suite_queue_file)"
  if [ -s "$qf" ] && jq -e 'type == "array"' "$qf" >/dev/null 2>&1; then
    jq -c '.' "$qf" 2>/dev/null || printf '[]'
  else
    printf '[]'
  fi
}

suite_queue_write() {
  local qf tmp
  qf="$(suite_queue_file)"
  tmp="$(mktemp "$qf.XXXXXX" 2>/dev/null)" || { printf '%s\n' "$1" >"$qf"; return 0; }
  if printf '%s\n' "$1" >"$tmp" && mv "$tmp" "$qf"; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}

suite_queue_prune_json() {
  local qjson="$1" current_boot="$2" kept="[]" e pid boot
  while IFS= read -r e; do
    [ -n "$e" ] || continue
    pid="$(printf '%s' "$e" | jq -r '.pid // empty' 2>/dev/null || true)"
    boot="$(printf '%s' "$e" | jq -r '.boot_id // empty' 2>/dev/null || true)"
    [ -n "$pid" ] || continue
    kill -0 "$pid" 2>/dev/null || continue
    if [ -n "$boot" ] && [ "$boot" != "unknown" ] && [ "$current_boot" != "unknown" ] \
       && [ "$boot" != "$current_boot" ]; then
      continue
    fi
    kept="$(printf '%s' "$kept" | jq -c --argjson e "$e" '. + [$e]')"
  done < <(printf '%s' "$qjson" | jq -c '.[]?' 2>/dev/null)
  printf '%s' "$kept"
}

# suite_queue_lock / suite_queue_unlock -- guard queue read-modify-write.
suite_queue_lock() {
  exec 8<>"$(suite_queue_file).lock" || return 1
  flock 8
}

suite_queue_unlock() {
  flock -u 8 2>/dev/null || true
  exec 8>&- || true
}

suite_queue_enqueue() {
  local entry="$1" current_boot="$2" q
  if ! suite_queue_lock; then printf '1 1\n'; return 0; fi
  q="$(suite_queue_read)"
  q="$(suite_queue_prune_json "$q" "$current_boot")"
  q="$(printf '%s' "$q" | jq -c --argjson e "$entry" '. + [$e]')"
  suite_queue_write "$q"
  local total pos
  total="$(printf '%s' "$q" | jq 'length' 2>/dev/null || printf 1)"
  pos="$(printf '%s' "$q" | jq -r --arg t "$(printf '%s' "$entry" | jq -r '.ticket')" \
    '(. as $a | [range(0; length) as $i | select($a[$i].ticket == $t) | $i + 1] | .[0] // 1)' 2>/dev/null || printf 1)"
  suite_queue_unlock
  printf '%s %s\n' "$pos" "$total"
}

suite_queue_position() {
  local ticket="$1" current_boot="$2" q pos total
  if ! suite_queue_lock; then printf '0 0\n'; return 0; fi
  q="$(suite_queue_read)"
  q="$(suite_queue_prune_json "$q" "$current_boot")"
  suite_queue_write "$q"
  total="$(printf '%s' "$q" | jq 'length' 2>/dev/null || printf 0)"
  pos="$(printf '%s' "$q" | jq -r --arg t "$ticket" \
    '(. as $a | [range(0; length) as $i | select($a[$i].ticket == $t) | $i + 1] | .[0] // 0)' 2>/dev/null || printf 0)"
  suite_queue_unlock
  printf '%s %s\n' "$pos" "$total"
}

suite_queue_remove() {
  local ticket="$1" current_boot="$2" q
  if ! suite_queue_lock; then return 0; fi
  q="$(suite_queue_read)"
  q="$(suite_queue_prune_json "$q" "$current_boot")"
  q="$(printf '%s' "$q" | jq -c --arg t "$ticket" 'map(select(.ticket != $t))')"
  suite_queue_write "$q"
  suite_queue_unlock
}

# suite_lock_find_match <project> <change> <sha> <command> -- print JSON
# {slot_path, holder} of a running holder with the same key, or empty. Only
# requests with a non-empty change and sha coalesce.
suite_lock_find_match() {
  local project="$1" change="$2" sha="$3" command="$4" slots n path holder
  [ -n "$change" ] && [ -n "$sha" ] || return 0
  slots="$(suite_lock_slots 2>/dev/null || printf 1)"
  n=1
  while [ "$n" -le "$slots" ]; do
    path="$(suite_lock_slot_path "$n")"
    if suite_lock_slot_held "$path"; then
      holder="$(suite_lock_holder_json "$path")"
      if [ -n "$holder" ] && printf '%s' "$holder" | jq -e \
          --arg p "$project" --arg c "$change" --arg s "$sha" --arg x "$command" \
          '.project == $p and .change == $c and (.sha // "") == $s and .command == $x' \
          >/dev/null 2>&1; then
        jq -nc --arg sp "$path" --argjson h "$holder" '{slot_path: $sp, holder: $h}'
        return 0
      fi
    fi
    n=$((n + 1))
  done
  return 0
}

suite_lock_adopt_result_file() {
  local file="$1" holder="$2" data result exit_code log tail
  [ -f "$file" ] || return 1
  if ! jq -e '.finished_at != null and (.result // "") != ""' "$file" >/dev/null 2>&1; then
    return 1
  fi
  data="$(cat "$file" 2>/dev/null || true)"
  [ -n "$data" ] || return 1
  result="$(printf '%s' "$data" | jq -r '.result // "fail"')"
  exit_code="$(printf '%s' "$data" | jq -r '.exit_code // 1')"
  log="$(printf '%s' "$data" | jq -r '.log // empty')"
  tail="$(printf '%s' "$data" | jq -r '.tail // empty')"
  BOSS_SUITE_LOCK_COALESCED=1
  BOSS_SUITE_LOCK_ADOPTED_JSON="$data"
  BOSS_SUITE_LOCK_ADOPTED_RESULT="$result"
  BOSS_SUITE_LOCK_ADOPTED_EXIT="$exit_code"
  BOSS_SUITE_LOCK_ADOPTED_LOG="$log"
  BOSS_SUITE_LOCK_ADOPTED_TAIL="$tail"
  BOSS_SUITE_LOCK_RESULT_FILE="$file"
  return 0
}

# suite_lock_wait_coalesced <match-json> <deadline-ms> -- wait for the matching
# holder's result file; adopt it when present. Returns 0 adopted, 1 holder
# gone without a result, 2 timeout.
suite_lock_wait_coalesced() {
  local match="$1" deadline="$2" holder slot_path pid result_file now
  holder="$(printf '%s' "$match" | jq -c '.holder')"
  slot_path="$(printf '%s' "$match" | jq -r '.slot_path // empty')"
  pid="$(printf '%s' "$holder" | jq -r '.pid // empty')"
  result_file="$(printf '%s' "$holder" | jq -r '.result_file // empty')"
  [ -n "$result_file" ] || return 1
  while :; do
    if suite_lock_adopt_result_file "$result_file" "$holder"; then
      return 0
    fi
    if ! suite_lock_slot_held "$slot_path"; then
      if suite_lock_adopt_result_file "$result_file" "$holder"; then
        return 0
      fi
      return 1
    fi
    now="$(now_ms)"
    [ "$now" -lt "$deadline" ] || return 2
    sleep 0.2 2>/dev/null || sleep 1
  done
}

# suite_lock_record_result <result> <exit_code> [<log>] [<tail>] -- atomically
# publish this holder's outcome so a coalesced waiter can adopt it.
suite_lock_record_result() {
  local result="$1" exit_code="$2" log="${3:-}" tail="${4:-}" file tmp
  file="${BOSS_SUITE_LOCK_RESULT_FILE:-}"
  [ -n "$file" ] || return 0
  mkdir -p "$(dirname "$file")" 2>/dev/null || return 0
  tmp="$(mktemp "$file.XXXXXX" 2>/dev/null)" || return 0
  if jq -n --argjson pid "$$" --arg boot "$(host_boot_id)" \
      --arg project "${BOSS_SUITE_LOCK_PROJECT:-}" \
      --arg change "${BOSS_SUITE_LOCK_CHANGE:-}" \
      --arg sha "${BOSS_SUITE_LOCK_SHA:-}" \
      --arg command "${BOSS_SUITE_LOCK_COMMAND:-}" \
      --arg started "${BOSS_SUITE_LOCK_STARTED_AT:-}" \
      --arg finished "$(now_iso)" --arg result "$result" \
      --argjson exit_code "${exit_code:-1}" --arg log "$log" --arg tail "$tail" \
      '{holder_pid: $pid, pid: $pid, boot_id: $boot,
        project: $project, change: $change, sha: $sha, command: $command,
        result: $result, exit_code: $exit_code, log: $log, tail: $tail,
        started_at: $started, finished_at: $finished}' >"$tmp" 2>/dev/null \
     && mv "$tmp" "$file"; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 0
}

# suite_lock_acquire <project> <change> <command> [<timeout-seconds>] [<sha>]
# [<allow-coalesce:1|0>] -- take one shared heavy-run slot in FIFO queue order.
# A disabled lock returns 0 without opening a file. A same
# project+change+sha+command running holder is awaited and its result adopted
# (BOSS_SUITE_LOCK_COALESCED=1) unless allow-coalesce is 0. On success the
# holder metadata is written into the slot file and an EXIT trap releases the
# lock. The fd is closed in test child processes by the callers.
suite_lock_acquire() {
  local project="${1:-}" change="${2:-}" command="${3:-}"
  local timeout="${4:-${BOSS_SUITE_LOCK_TIMEOUT_S:-3600}}"
  local sha="${5:-}" allow_coalesce="${6:-1}" slots lock_meta boot started holder json rc now
  BOSS_SUITE_LOCK_HELD=0
  BOSS_SUITE_LOCK_FD_OPEN=0
  BOSS_SUITE_LOCK_SLOT_FILE=""
  BOSS_SUITE_LOCK_COALESCED=0
  BOSS_SUITE_LOCK_ADOPTED_JSON=""
  BOSS_SUITE_LOCK_ADOPTED_RESULT=""
  BOSS_SUITE_LOCK_ADOPTED_EXIT=""
  BOSS_SUITE_LOCK_ADOPTED_LOG=""
  BOSS_SUITE_LOCK_ADOPTED_TAIL=""
  BOSS_SUITE_LOCK_RESULT_FILE=""
  if ! suite_lock_enabled; then
    return 0
  fi
  if ! command -v flock >/dev/null 2>&1; then
    die_json "suite_lock_unavailable" "the suite lock is enabled but 'flock' is not on PATH; install flock or set [tests] suite_lock = false / BOSS_SUITE_LOCK=off"
  fi
  case "$timeout" in
    ''|*[!0-9]*) die_json "invalid_suite_lock_timeout" "BOSS_SUITE_LOCK_TIMEOUT_S must be a non-negative integer number of seconds, got '$timeout'" ;;
  esac
  slots="$(suite_lock_slots)"
  mkdir -p "$BOSS_LOCKS_DIR" 2>/dev/null \
    || die_json "suite_lock_unavailable" "cannot create suite lock directory $BOSS_LOCKS_DIR"
  if [ -z "$sha" ] && [ -n "$project" ] && [ -d "$project" ]; then
    sha="$(git -C "$project" rev-parse HEAD 2>/dev/null || true)"
  fi
  BOSS_SUITE_LOCK_PROJECT="$project"
  BOSS_SUITE_LOCK_CHANGE="$change"
  BOSS_SUITE_LOCK_COMMAND="$command"
  BOSS_SUITE_LOCK_SHA="$sha"
  BOSS_SUITE_LOCK_STARTED_AT="$(now_iso)"
  local key result_dir result_file ticket current_boot deadline entry pos total
  current_boot="$(host_boot_id)"
  key="$(sha1_hex "$project|$change|$sha|$command")"
  result_dir="$BOSS_STATE_DIR/test-results"
  mkdir -p "$result_dir" 2>/dev/null || true
  result_file="${BOSS_TESTS_RESULTS_DIR:-$result_dir}/$key.json"
  BOSS_SUITE_LOCK_RESULT_FILE="$result_file"
  deadline=$(( $(now_ms) + timeout * 1000 ))
  ticket="$$-$(now_ms)-${RANDOM:-0}"
  entry="$(jq -nc --arg ticket "$ticket" --argjson pid "$$" --arg boot "$current_boot" \
    --arg project "$project" --arg change "$change" --arg sha "$sha" --arg command "$command" \
    --arg requested "$BOSS_SUITE_LOCK_STARTED_AT" \
    '{ticket: $ticket, pid: $pid, boot_id: $boot, project: $project,
      change: $change, sha: $sha, command: $command, requested_at: $requested}')"
  read -r pos total < <(suite_queue_enqueue "$entry" "$current_boot")
  pos="${pos:-1}"; total="${total:-1}"
  local last_desc="" last_pos="" match adopt_rc slot_path meta slot
  while :; do
    match=""
    if [ "$allow_coalesce" = "1" ]; then
      match="$(suite_lock_find_match "$project" "$change" "$sha" "$command")"
    fi
    if [ -n "$match" ]; then
      suite_queue_remove "$ticket" "$current_boot"
      adopt_rc=0
      suite_lock_wait_coalesced "$match" "$deadline" || adopt_rc=$?
      if [ "$adopt_rc" -eq 0 ]; then
        log "suite lock: adopted running result for $change ($sha)"
        return 0
      fi
      if [ "$adopt_rc" -eq 2 ]; then
        holder="$(printf '%s' "$match" | jq -c '.holder')"
        die_json "suite_busy" "suite lock wait timed out after ${timeout}s (held by $(suite_lock_holder_desc "$holder"))" \
          "$(jq -nc --argjson h "${holder:-null}" '{holder: $h}')"
      fi
      # Holder vanished without a result: re-enqueue and try normally.
      read -r pos total < <(suite_queue_enqueue "$entry" "$current_boot")
      pos="${pos:-1}"; total="${total:-1}"
    fi
    read -r pos total < <(suite_queue_position "$ticket" "$current_boot")
    if [ "${pos:-0}" -eq 0 ]; then
      # Ticket disappeared; re-enqueue once.
      read -r pos total < <(suite_queue_enqueue "$entry" "$current_boot")
      pos="${pos:-1}"; total="${total:-1}"
    fi
    if [ "$pos" -eq 1 ]; then
      # Head of the FIFO queue: try the available slots.
      slot=1
      while [ "$slot" -le "$slots" ]; do
        slot_path="$(suite_lock_slot_path "$slot")"
        exec 9<>"$slot_path" || { slot=$((slot + 1)); continue; }
        if flock -n 9; then
          BOSS_SUITE_LOCK_FD_OPEN=1
          BOSS_SUITE_LOCK_SLOT_FILE="$slot_path"
          BOSS_SUITE_LOCK_HELD=1
          break
        fi
        exec 9>&- || true
        slot=$((slot + 1))
      done
      if [ "$BOSS_SUITE_LOCK_HELD" -eq 1 ]; then
        boot="$(suite_lock_boot_id)"
        meta="$(jq -nc --argjson pid "$$" --arg boot "$boot" --arg project "$project" \
          --arg change "$change" --arg command "$command" --arg sha "$sha" \
          --arg started "$BOSS_SUITE_LOCK_STARTED_AT" --arg result_file "$result_file" \
          --argjson slot "$slot" \
          '{pid: $pid, boot_id: $boot, project: $project,
            change: (if $change == "" then null else $change end),
            sha: (if $sha == "" then null else $sha end),
            command: $command, started_at: $started,
            result_file: $result_file, slot: $slot}')"
        : >"$BOSS_SUITE_LOCK_SLOT_FILE"
        printf '%s\n' "$meta" >&9
        suite_queue_remove "$ticket" "$current_boot"
        trap 'suite_lock_release' EXIT
        return 0
      fi
    fi
    now="$(now_ms)"
    if [ "$timeout" -eq 0 ] 2>/dev/null || [ "$now" -ge "$deadline" ]; then
      suite_queue_remove "$ticket" "$current_boot"
      holder="$(suite_lock_first_holder_json)"
      die_json "suite_busy" "suite lock wait timed out after ${timeout}s (held by $(suite_lock_holder_desc "$holder"))" \
        "$(jq -nc --argjson h "${holder:-null}" '{holder: $h}')"
    fi
    holder="$(suite_lock_first_holder_json)"
    local desc
    desc="$(suite_lock_holder_desc "$holder")"
    if [ "$desc" != "$last_desc" ] || [ "${pos}/${total}" != "$last_pos" ]; then
      suite_lock_report_wait "$holder" "$pos" "$total"
      last_desc="$desc"
      last_pos="${pos}/${total}"
    fi
    sleep 0.5 2>/dev/null || sleep 1
  done
}

# suite_lock_release -- clear the holder metadata and close the lock fd. Safe
# to call when no lock is held, when coalesced, or from the EXIT trap after an
# explicit release.
suite_lock_release() {
  local lock
  if [ "${BOSS_SUITE_LOCK_FD_OPEN:-0}" != "1" ]; then
    BOSS_SUITE_LOCK_HELD=0
    BOSS_SUITE_LOCK_SLOT_FILE=""
    return 0
  fi
  lock="${BOSS_SUITE_LOCK_SLOT_FILE:-$(suite_lock_path)}"
  if [ -f "$lock" ]; then
    : >"$lock" 2>/dev/null || true
  fi
  exec 9>&- || true
  BOSS_SUITE_LOCK_FD_OPEN=0
  BOSS_SUITE_LOCK_HELD=0
  BOSS_SUITE_LOCK_SLOT_FILE=""
  return 0
}

# boss_version_line -- one line naming the runtime version and, when it can be
# determined, the commit the running copy came from (a checkout, or the stamp
# the installer wrote next to the binaries).
boss_version_line() {
  local dir="${BIN_DIR:-}" commit=""
  if [ -n "$dir" ]; then
    commit="$(git -C "$dir" rev-parse --short HEAD 2>/dev/null || true)"
    if [ -n "$commit" ] && [ -n "$(git -C "$dir" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
      # A checkout with uncommitted runtime changes is not that commit.
      commit="$commit-dirty"
    fi
    [ -n "$commit" ] || commit="$(cat "$dir/.boss-runtime-commit" 2>/dev/null || true)"
  fi
  if [ -n "$commit" ]; then
    printf 'boss %s (%s)\n' "$BOSS_VERSION" "$commit"
  else
    printf 'boss %s\n' "$BOSS_VERSION"
  fi
}

log() {
  local line
  line="$(now_iso) $*"
  if [ -n "$BOSS_LOG_FILE" ]; then
    printf '%s\n' "$line" >>"$BOSS_LOG_FILE"
  else
    printf '%s\n' "$line" >&2
  fi
}

# claude_start_dialog_json <pane-text> -- recognise a known Claude start dialog
# in visible pane text and print compact JSON {dialog, remedy}. Returns 1 for
# an unknown pane. The runtime reports the remedy and never sends keys for
# these two dialogs.
claude_start_dialog_json() {
  local text="${1:-}"
  case "$text" in
    *"Bypass Permissions mode"*)
      jq -nc --arg dialog "bypass_permissions" \
        --arg remedy "Set skipDangerousModePermissionPrompt = true in ~/.claude/settings.json; the bypass-permissions warning blocks the start and boss never confirms it automatically" \
        '{dialog: $dialog, remedy: $remedy}'
      return 0
      ;;
    *"Do you trust the files in this folder?"*)
      jq -nc --arg dialog "trust_folder" \
        --arg remedy 'Trust the project or worktree root in ~/.claude.json by setting projects["<path>"].hasTrustDialogAccepted = true; boss never confirms the dialog automatically' \
        '{dialog: $dialog, remedy: $remedy}'
      return 0
      ;;
  esac
  return 1
}

# herdr_error_extra <raw-output> -- compact error-extra JSON carrying the raw
# Herdr error code/message, so a failed native start or readiness wait keeps
# the original evidence alongside pane_tail and any dialog remedy.
herdr_error_extra() {
  local out="${1:-}"
  if [ -z "$out" ]; then
    printf '%s' '{"herdr_error":{"code":"unknown","message":"herdr returned no error output"}}'
    return 0
  fi
  if printf '%s' "$out" | jq -e . >/dev/null 2>&1; then
    printf '%s' "$out" | jq -c '
      if (.error | type) == "object" then
        {herdr_error: {code: (.error.code // "unknown"), message: (.error.message // (.error | tostring))}}
      elif (.error | type) == "string" then
        {herdr_error: {code: .error, message: (.message // .error)}}
      elif (.code | type) == "string" then
        {herdr_error: {code: .code, message: (.message // (. | tostring))}}
      else
        {herdr_error: {code: "unknown", message: tostring}}
      end'
  else
    jq -nc --arg raw "$out" '{herdr_error: {code: "unknown", message: $raw}}'
  fi
}

# die_json <code> <message> -- error JSON on stderr, exit 1.
# When BOSS_FAILED_TAB/BOSS_FAILED_PANE are set (dispatch after tab create),
# the pane is read before any cleanup can close its tab, the pane's last
# visible lines are attached as pane_tail (even when empty), and the tab is
# closed again unless BOSS_KEEP_FAILED_TAB=1. A known Claude start dialog in
# the pane adds dialog and remedy fields and appends the remedy to message.
# The keep flag also suppresses the worktree rollback, supervisor stop and
# state deletion for an ambiguous prompt delivery, so a possibly live apply
# survives.
die_json() {
  local code="$1" msg="$2" extra="${3:-}" tail_json="null" keep_failed="${BOSS_KEEP_FAILED_TAB:-0}"
  local pane_text="" pane_tail="" dialog_json="" remedy_text=""
  local original_code="$code" rollback_failed=0 cleanup_json="" cleanup_code="cleanup_failed"
  local stop_failed=0 stop_json="" fail_res
  BOSS_FAILED_CLEANUP_JSON=""
  # Read pane evidence before cleanup can close the tab or remove the worktree.
  if [ -n "${BOSS_FAILED_TAB:-}" ] || [ -n "${BOSS_FAILED_PANE:-}" ]; then
    pane_text="$(herdr pane read "${BOSS_FAILED_PANE:-}" --source visible --lines 15 2>/dev/null || true)"
    pane_tail="$(printf '%s' "$pane_text" | grep -v '^[[:space:]]*$' | tail -n 15 || true)"
    tail_json="$(printf '%s' "$pane_tail" | jq -Rs . 2>/dev/null || printf 'null')"
    if dialog_json="$(claude_start_dialog_json "$pane_text")"; then
      remedy_text="$(printf '%s' "$dialog_json" | jq -r '.remedy // empty')"
      [ -z "$remedy_text" ] || msg="$msg; $remedy_text"
    else
      dialog_json=""
    fi
  fi
  # An ambiguous prompt delivery is not a failed launch: the agent may already
  # be working. Keep the tab, worktree, branch, supervisor and state for the
  # operator instead of rolling any of them back.
  if [ "$keep_failed" = "1" ]; then
    if [ -n "${BOSS_FAILED_WORKTREE:-}" ] || [ -n "${BOSS_FAILED_STATE:-}" ] || [ -n "${BOSS_FAILED_ACP_PID:-}" ]; then
      log "keeping the dispatched tab, worktree and state after $code (delivery unknown)"
    fi
  else
    # Stop the failed supervisor/apply tree before any removal. When a state
    # exists the reaper uses the apply's marker and recorded pids; the old
    # supervisor-pid escalation remains as a legacy fallback.
    if [ -n "${BOSS_FAILED_ACP_PID:-}" ] && [ -n "${BOSS_FAILED_STATE:-}" ] && [ -f "$BOSS_FAILED_STATE" ]; then
      if ! boss_stop_apply_owned "$BOSS_FAILED_STATE" finish; then
        stop_failed=1
        stop_json="${BOSS_STOP_RESULT_JSON:-}"
      fi
      BOSS_FAILED_ACP_PID=""
    fi
    if [ -n "${BOSS_FAILED_ACP_PID:-}" ]; then
      # Wait for the failed supervisor to leave before its state file is
      # removed or a retry reuses the same path: a supervisor still in cleanup
      # could otherwise write into the next attempt's state.
      local failed_pid="$BOSS_FAILED_ACP_PID" failed_wait=0
      BOSS_FAILED_ACP_PID=""
      if acp_pid_alive "$failed_pid"; then
        kill "$failed_pid" 2>/dev/null || true
        while [ "$failed_wait" -lt 60 ] && acp_pid_alive "$failed_pid"; do
          sleep 0.05
          failed_wait=$((failed_wait + 1))
        done
        acp_pid_alive "$failed_pid" && kill -9 "$failed_pid" 2>/dev/null || true
      fi
    fi
    # A worktree dispatch that fails after creating its worktree must not leave
    # a half-created apply behind. Verified removal is retried by doctor/finish;
    # a failed rollback keeps the state and reports worktree_cleanup_failed.
    if [ -n "${BOSS_FAILED_WORKTREE:-}" ]; then
      if ! worktree_cleanup_failed; then
        rollback_failed=1
        cleanup_json="$BOSS_FAILED_CLEANUP_JSON"
        cleanup_code="worktree_cleanup_failed"
        if [ "$stop_failed" -eq 1 ] && [ -n "$stop_json" ]; then
          cleanup_json="$(printf '%s' "$cleanup_json" | jq -c --argjson p "$stop_json" \
            '. + {processes: $p}' 2>/dev/null || printf '%s' "$cleanup_json")"
        fi
      fi
    fi
    # A stop failure keeps the state for base-checkout and existing-worktree
    # dispatches too, not only the newly created worktree rollback path.
    if [ "$stop_failed" -eq 1 ] && [ "$rollback_failed" -eq 0 ]; then
      rollback_failed=1
      cleanup_json="${stop_json:-}"
      cleanup_code="cleanup_failed"
    fi
    if [ "$rollback_failed" -eq 1 ] && [ -n "${BOSS_FAILED_STATE:-}" ] && [ -f "$BOSS_FAILED_STATE" ]; then
      fail_res="${cleanup_json:-}"
      [ -n "$fail_res" ] || fail_res='{}'
      state_mark_cleanup_incomplete "$BOSS_FAILED_STATE" "dispatch" \
        "failed dispatch rollback incomplete" "$fail_res"
    fi
    if [ "$rollback_failed" -eq 0 ] && [ -n "${BOSS_FAILED_STATE:-}" ]; then
      local failed_socket
      failed_socket="$(jq -r '.acp.control_socket // empty' "$BOSS_FAILED_STATE" 2>/dev/null || true)"
      [ -n "$failed_socket" ] && rm -f "$failed_socket" 2>/dev/null || true
      rm -f "$BOSS_FAILED_STATE" 2>/dev/null || true
      BOSS_FAILED_STATE=""
    fi
    if [ "$rollback_failed" -eq 1 ]; then
      code="$cleanup_code"
      local cleanup_detail cleanup_arg
      cleanup_arg="${cleanup_json:-}"
      [ -n "$cleanup_arg" ] || cleanup_arg='{}'
      cleanup_detail="$(printf '%s' "$cleanup_arg" | jq -r '
        if (.detail // "") != "" then .detail
        elif ((.survivors // []) | length) > 0 then
          "owned processes survived: " + ((.survivors // []) | map(((.pid // 0) | tostring) + ":" + (.cmd // "?")) | join(", "))
        else "incomplete" end' 2>/dev/null || printf incomplete)"
      msg="dispatch failed ($original_code: $msg) and the failed-dispatch rollback could not finish ($cleanup_detail); state and residuals kept for doctor --fix or a retry"
      if [ -n "$extra" ] && printf '%s' "$extra" | jq -e . >/dev/null 2>&1; then
        extra="$(printf '%s' "$extra" | jq -c --argjson c "$cleanup_arg" --arg o "$original_code" \
          '. + {cleanup_rollback: $c, original_error: $o}')"
      else
        extra="$(jq -nc --argjson c "$cleanup_arg" --arg o "$original_code" \
          '{cleanup_rollback: $c, original_error: $o}')"
      fi
    fi
  fi
  # A dispatch that dies must not keep the dispatch lock (the next attempt in
  # another session would see 'dispatch_busy' for the rest of the stale window).
  if [ -n "${BOSS_DISPATCH_LOCK:-}" ]; then
    lock_release "$BOSS_DISPATCH_LOCK"
    BOSS_DISPATCH_LOCK=""
  fi
  if [ -n "${BOSS_FAILED_TAB:-}" ]; then
    if [ "$keep_failed" != "1" ]; then
      herdr tab close "$BOSS_FAILED_TAB" >/dev/null 2>&1 || true
      log "closed tab $BOSS_FAILED_TAB after failed dispatch ($code)"
    fi
    BOSS_FAILED_TAB=""
  fi
  if [ -n "$extra" ]; then
    if ! printf '%s' "$extra" | jq -e . >/dev/null 2>&1; then
      log "warning: dropping malformed error extra for $code"
      extra=""
    fi
  fi
  if [ -n "$dialog_json" ]; then
    if [ -n "$extra" ]; then
      extra="$(printf '%s' "$extra" | jq -c --argjson d "$dialog_json" '. + $d')"
    else
      extra="$dialog_json"
    fi
  fi
  if [ -n "$extra" ]; then
    jq -nc --arg code "$code" --arg msg "$msg" --argjson tail "$tail_json" --argjson extra "$extra" \
      '{error: $code, message: $msg} + (if $tail == null then {} else {pane_tail: $tail} end) + $extra' >&2
  else
    jq -nc --arg code "$code" --arg msg "$msg" --argjson tail "$tail_json" \
      '{error: $code, message: $msg} + (if $tail == null then {} else {pane_tail: $tail} end)' >&2
  fi
  exit 1
}

# usage_error <message> -- usage JSON on stderr, exit 2 (same convention as herdr)
usage_error() {
  local msg="$1" json
  # A usage error must stay valid JSON even when the offending argument carries
  # a quote: jq escapes it, and the sed fallback covers a system without jq.
  json="$(jq -nc --arg m "$msg" '{error: "usage", message: $m}' 2>/dev/null)" || json=""
  if [ -z "$json" ]; then
    json="$(printf '{"error":"usage","message":"%s"}' \
      "$(printf '%s' "$msg" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/	/\\t/g')")"
  fi
  printf '%s\n' "$json" >&2
  exit 2
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die_json "missing_dependency" "required command '$1' not found in PATH"
}

# herdr_json <args...> -- run herdr, print the .result payload as compact JSON.
# Dies with a JSON error on stderr (exit 1) when herdr fails or .result is null.
herdr_json() {
  local out rc
  out="$(herdr "$@" 2>&1)"
  rc=$?
  if [ "$rc" -ne 0 ] || ! printf '%s' "$out" | jq -e '.result != null' >/dev/null 2>&1; then
    local code msg
    code="$(printf '%s' "$out" | jq -r '.error.code // "herdr_error"' 2>/dev/null || printf 'herdr_error')"
    msg="$(printf '%s' "$out" | jq -r '.error.message // empty' 2>/dev/null || true)"
    die_json "$code" "herdr ${*:-}: ${msg:-call failed with exit $rc}"
  fi
  printf '%s' "$out" | jq -c '.result'
}

# normalize_name <s> -- lower-case, keep only [a-z0-9_-] (herdr-safe names)
normalize_name() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9_-]/-/g' -e 's/-\{2,\}/-/g' -e 's/^-//' -e 's/-$//'
}

# sha1_hex <text> -- lowercase hex SHA1 of <text>. Tries GNU 'sha1sum', then
# BSD/macOS 'shasum -a 1', then 'python3' (hashlib) and 'openssl dgst -sha1',
# so no single tool is required. Aborts with a clear error when none exists:
# an empty hash would collapse the state key and let two projects collide.
sha1_hex() {
  local text="${1:-}" h=""
  if command -v sha1sum >/dev/null 2>&1; then
    h="$(printf '%s' "$text" | sha1sum | cut -d' ' -f1)"
  elif command -v shasum >/dev/null 2>&1; then
    h="$(printf '%s' "$text" | shasum -a 1 | cut -d' ' -f1)"
  elif command -v python3 >/dev/null 2>&1; then
    h="$(printf '%s' "$text" | python3 -c 'import sys, hashlib; sys.stdout.write(hashlib.sha1(sys.stdin.buffer.read()).hexdigest())' 2>/dev/null || true)"
  elif command -v openssl >/dev/null 2>&1; then
    h="$(printf '%s' "$text" | openssl dgst -sha1 | sed 's/^.*= //')"
  fi
  if [ -z "$h" ]; then
    die_json "missing_dependency" "no SHA1 tool available (need one of: sha1sum, shasum, python3, openssl)"
  fi
  printf '%s' "$h"
}

# apply_agent_name <change> -- herdr agent name for a change's apply.
# Herdr allows [a-z][a-z0-9_-]{0,31}; "apply-<change>" is used when it fits,
# otherwise "apply-" + the first 19 characters + "-" + 6 hex of sha1(change)
# so two long names with the same beginning still differ.
apply_agent_name() {
  local norm full head hash
  norm="$(normalize_name "$1")"
  full="apply-$norm"
  if [ "${#full}" -le 32 ]; then
    printf '%s\n' "$full"
    return 0
  fi
  head="$(printf '%s' "$norm" | cut -c1-19 | sed -e 's/[-_]*$//')"
  hash="$(sha1_hex "$norm" | cut -c1-6)"
  printf 'apply-%s-%s\n' "$head" "$hash"
}

# role_identity_label <role> <scope> [<tag>] -- the readable identity shared by
# a role tab label, agent name and sidecar. Untagged keeps the old plain
# "<role>-<scope>" (and old state paths) readable. A tagged identity separates
# the tag from the scope with "--", which normalize_name can never produce
# because it collapses repeated hyphens, so a tagged "<tag>"/"<scope>" tuple
# can never collide with an untagged scope (for example tag "foo" with scope
# "bar" is "role-foo--bar", never untagged "role-foo-bar").
role_identity_label() {
  local role="$1" norm tag="${3:-}" tag_norm
  norm="$(normalize_name "$2")"
  if [ -n "$tag" ]; then
    tag_norm="$(normalize_name "$tag")"
    printf '%s-%s--%s\n' "$role" "$tag_norm" "$norm"
  else
    printf '%s-%s\n' "$role" "$norm"
  fi
}

# role_agent_name <role> <scope> [<tag>] -- herdr agent name for a role tab.
# The plain "<role>-<scope>" (or "<role>-<tag>--<scope>" with an agent tag) is
# used when it fits; an over-long name keeps a prefix and a short hash of the
# unambiguously separated identity so two long names or two tags for the same
# scope stay distinct. A tagged name always keeps the "--" marker.
role_agent_name() {
  local role="$1" norm tag="${3:-}" tag_norm prefix full head hash max_head max_tag
  norm="$(normalize_name "$2")"
  if [ -n "$tag" ]; then
    tag_norm="$(normalize_name "$tag")"
    prefix="$role-$tag_norm"
    full="$prefix--$norm"
    if [ "${#full}" -le 32 ]; then
      printf '%s\n' "$full"
      return 0
    fi
    hash="$(sha1_hex "$full" | cut -c1-6)"
    # prefix + '--' + head + '-' + 6 hash characters must fit Herdr's 32.
    max_head=$((23 - ${#prefix}))
    if [ "$max_head" -ge 1 ]; then
      head="$(printf '%s' "$norm" | cut -c1-"$max_head" | sed -e 's/[-_]*$//')"
    else
      head=""
    fi
    if [ -n "$head" ]; then
      printf '%s--%s-%s\n' "$prefix" "$head" "$hash"
      return 0
    fi
    if [ "${#prefix}" -le 24 ]; then
      printf '%s--%s\n' "$prefix" "$hash"
      return 0
    fi
    # The tag itself is too long: keep the role, a tag prefix and the hash.
    max_tag=$((23 - ${#role}))
    tag_norm="$(printf '%s' "$tag_norm" | cut -c1-"$max_tag" | sed -e 's/[-_]*$//')"
    printf '%s--%s-%s\n' "$role" "$tag_norm" "$hash"
    return 0
  fi
  full="$role-$norm"
  if [ "${#full}" -le 32 ]; then
    printf '%s\n' "$full"
    return 0
  fi
  # role + '-' + head + '-' + 6 hash characters must fit Herdr's 32.
  max_head=$((24 - ${#role}))
  [ "$max_head" -gt 19 ] && max_head=19
  head="$(printf '%s' "$norm" | cut -c1-"$max_head" | sed -e 's/[-_]*$//')"
  hash="$(sha1_hex "$norm" | cut -c1-6)"
  printf '%s-%s-%s\n' "$role" "$head" "$hash"
}

# plan_agent_name <scope> [<tag>] / review_agent_name <change> [<tag>] -- the
# tab agent names the plan and review starts create. Both follow the same
# Herdr length rule; without a tag they keep the old untagged names.
plan_agent_name() { role_agent_name plan "$1" "${2:-}"; }
review_agent_name() { role_agent_name review "$1" "${2:-}"; }

# worktree_path_for <base-project> <change> -- state-owned worktree path. Kept
# outside the project tree on purpose: an in-tree path would match
# find_workspace_for_repo and share the base workspace.
worktree_path_for() {
  local project="$1" change="$2"
  printf '%s/%s/%s\n' "$BOSS_WORKTREES_DIR" "$(sha1_hex "$project")" "$(normalize_name "$change")"
}

# worktree_branch_for <change> -- branch a worktree apply runs on.
worktree_branch_for() {
  printf 'boss/%s\n' "$(normalize_name "$1")"
}

# herdr_worktree_list <base> -- worktrees Herdr knows for the repository as a
# compact JSON array of {path, branch, workspace_id}. Tolerant about the exact
# nested shape; an unavailable Herdr yields an empty array.
herdr_worktree_list() {
  local base="$1" out
  out="$(herdr worktree list --cwd "$base" 2>/dev/null || true)"
  [ -n "$out" ] || { printf '[]\n'; return 0; }
  printf '%s' "$out" | jq -c '
    (.result.worktrees // .result.worktree // .worktrees // .worktree // [])
    | (if type == "array" then . else [.] end)
    | map(select(type == "object"))
    | map({path: (.path // .worktree.path // .worktree // empty),
           branch: (.branch // .worktree.branch // empty),
           workspace_id: (.open_workspace_id // .workspace_id // .workspace.workspace_id
                          // .worktree.open_workspace_id // .worktree.workspace_id
                          // .workspace.id // .worktree.workspace.id // empty)})' \
    2>/dev/null || printf '[]\n'
}

# herdr_worktree_create <base> <branch> <base-head> <path> <label> -- create a
# worktree through Herdr and print {path,branch,workspace_id}. Falls back to
# 'herdr worktree list' when the create result omits path, branch or workspace.
herdr_worktree_create() {
  local base="$1" branch="$2" base_head="$3" path="$4" label="$5" out rc parsed
  out="$(herdr worktree create --cwd "$base" --branch "$branch" --base "$base_head" \
    --path "$path" --label "$label" --no-focus 2>&1)"
  rc=$?
  if [ "$rc" -ne 0 ] || ! printf '%s' "$out" | jq -e '.result != null' >/dev/null 2>&1; then
    local code msg
    code="$(printf '%s' "$out" | jq -r '.error.code // "worktree_create_failed"' 2>/dev/null || printf 'worktree_create_failed')"
    msg="$(printf '%s' "$out" | jq -r '.error.message // empty' 2>/dev/null || true)"
    die_json "$code" "herdr worktree create for $path failed: ${msg:-exit $rc}"
  fi
  parsed="$(printf '%s' "$out" | jq -c '
    (.result // {}) as $r
    | {path: ($r.worktree.path // $r.path // $r.worktree // empty),
       branch: ($r.worktree.branch // $r.branch // empty),
       workspace_id: ($r.worktree.open_workspace_id // $r.open_workspace_id
                      // $r.worktree.workspace_id // $r.workspace_id
                      // $r.workspace.workspace_id // $r.worktree.workspace.id
                      // $r.workspace.id // empty)}' 2>/dev/null || true)"
  [ -n "$parsed" ] || parsed='{"path":"","branch":"","workspace_id":""}'
  if [ -z "$(printf '%s' "$parsed" | jq -r '.path // empty')" ] \
     || [ -z "$(printf '%s' "$parsed" | jq -r '.branch // empty')" ] \
     || [ -z "$(printf '%s' "$parsed" | jq -r '.workspace_id // empty')" ]; then
    local row
    row="$(herdr_worktree_list "$base" | jq -c --arg p "$path" --arg b "$branch" '
      map(select((.path // "") == $p or (.branch // "") == $b)) | .[0] // {}')"
    parsed="$(jq -nc --argjson p "$parsed" --argjson r "$row" --arg path "$path" --arg branch "$branch" '
      {path: (if ($p.path // "") == "" then ($r.path // $path) else $p.path end),
       branch: (if ($p.branch // "") == "" then ($r.branch // $branch) else $p.branch end),
       workspace_id: (if ($p.workspace_id // "") == "" then ($r.workspace_id // "") else $p.workspace_id end)}')"
  fi
  printf '%s\n' "$parsed"
}

# herdr_worktree_open <base> <path> -- open an existing worktree through Herdr,
# printing the same shape as herdr_worktree_create. An unsupported command is
# not fatal here; the caller falls back to a normal workspace.
herdr_worktree_open() {
  local base="$1" path="$2" out
  out="$(herdr worktree open --cwd "$base" --path "$path" 2>/dev/null || true)"
  if [ -n "$out" ] && printf '%s' "$out" | jq -e '.result != null' >/dev/null 2>&1; then
    printf '%s' "$out" | jq -c '
      (.result // {}) as $r
      | {path: ($r.worktree.path // $r.path // empty),
         branch: ($r.worktree.branch // $r.branch // empty),
         workspace_id: ($r.worktree.open_workspace_id // $r.open_workspace_id
                        // $r.worktree.workspace_id // $r.workspace_id
                        // $r.workspace.workspace_id // empty)}'
    return 0
  fi
  return 1
}

# herdr_worktree_remove <base> <path> [<workspace>] -- remove a worktree through
# Herdr. Herdr addresses a worktree by its open workspace, not by --cwd/--path;
# when the recorded workspace is unknown, look it up by path in
# 'herdr worktree list'. Returns nonzero and leaves the error in
# HERDR_WORKTREE_REMOVE_OUTPUT when Herdr rejects the removal; callers still
# verify the path and git registration themselves.
herdr_worktree_remove() {
  local base="$1" path="$2" workspace="${3:-}" out rc
  HERDR_WORKTREE_REMOVE_OUTPUT=""
  if [ -z "$workspace" ] && [ -n "$path" ]; then
    workspace="$(herdr_worktree_list "$base" | jq -r --arg p "$path" \
      'map(select((.path // "") == $p)) | .[0].workspace_id // empty' 2>/dev/null || true)"
  fi
  [ -n "$workspace" ] || return 0
  out="$(herdr worktree remove --workspace "$workspace" --force 2>&1)"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    HERDR_WORKTREE_REMOVE_OUTPUT="$out"
    return 1
  fi
  return 0
}

# herdr_workspace_for_path <path> -- workspace that hosts <path>: a workspace
# whose worktree checkout is the path, or a pane whose cwd is the path or below
# it. Empty when Herdr is unavailable or nothing matches. Never fails.
herdr_workspace_for_path() {
  local path="$1" out ws=""
  [ -n "$path" ] || { printf '\n'; return 0; }
  out="$(herdr workspace list 2>/dev/null || true)"
  if [ -n "$out" ]; then
    ws="$(printf '%s' "$out" | jq -r --arg p "$path" '
      [(.result.workspaces // .workspaces // [])[]?
       | select((.worktree.checkout_path // .checkout_path // "") == $p)
       | .workspace_id] | .[0] // empty' 2>/dev/null || true)"
  fi
  if [ -z "$ws" ]; then
    out="$(herdr pane list 2>/dev/null || true)"
    if [ -n "$out" ]; then
      ws="$(printf '%s' "$out" | jq -r --arg p "$path" --arg ps "$path/" '
        [.result.panes[]?
         | select((.cwd // "") == $p or ((.cwd // "") | startswith($ps)))
         | .workspace_id] | .[0] // empty' 2>/dev/null || true)"
    fi
  fi
  printf '%s\n' "$ws"
}

# herdr_workspace_exists <workspace-id> -- 0 when the workspace exists in a
# readable Herdr workspace list, 1 when the list confirms it is gone, 2 when
# Herdr is unavailable and existence is unknown.
herdr_workspace_exists() {
  local ws="${1:-}" out rc=0
  [ -n "$ws" ] && [ "$ws" != "null" ] || return 1
  out="$(herdr workspace list 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$out" ] \
     || ! printf '%s' "$out" | jq -e '((.result.workspaces // .workspaces) | type) == "array"' >/dev/null 2>&1; then
    return 2
  fi
  printf '%s' "$out" | jq -e --arg w "$ws" \
    '((.result.workspaces // .workspaces) | map(.workspace_id) | index($w) != null)' >/dev/null 2>&1
}

# state_workspace_heal_json <state-file> [<fix:0|1>] -- inspect the apply's
# workspace_id/worktree_workspace against Herdr. A confirmed-missing id is
# stale; the fallback is the other live id of the state, then a workspace
# hosting the worktree or project path. With fix=1 the state is healed. An
# unavailable Herdr (rc 2) is never treated as stale.
state_workspace_heal_json() {
  local f="$1" fix="${2:-0}" ws wws root project has_wt stale=false new="" rc=0 out
  [ -f "$f" ] || { printf '%s\n' '{"stale":false,"healed":false}'; return 0; }
  ws="$(jq -r '.workspace_id // empty' "$f" 2>/dev/null || true)"
  wws="$(jq -r '.worktree_workspace // empty' "$f" 2>/dev/null || true)"
  root="$(jq -r '.worktree // .project // empty' "$f" 2>/dev/null || true)"
  project="$(jq -r '.project // empty' "$f" 2>/dev/null || true)"
  has_wt="$(jq -r 'if (.worktree // "") != "" then "true" else "false" end' "$f" 2>/dev/null || printf false)"
  [ "$ws" = "null" ] && ws=""
  [ "$wws" = "null" ] && wws=""
  local old_ws="$ws" old_wws="$wws"
  if [ -n "$ws" ]; then
    herdr_workspace_exists "$ws"; rc=$?
    [ "$rc" -eq 1 ] && { stale=true; ws=""; }
  fi
  if [ -n "$wws" ]; then
    herdr_workspace_exists "$wws"; rc=$?
    [ "$rc" -eq 1 ] && { stale=true; wws=""; }
  fi
  if [ "$stale" = true ]; then
    # Prefer an already-live id from the state, then resolve from the path.
    if [ -n "$ws" ]; then new="$ws"; fi
    if [ -z "$new" ] && [ -n "$wws" ]; then new="$wws"; fi
    if [ -z "$new" ] && [ -n "$root" ]; then
      new="$(herdr_workspace_for_path "$root" 2>/dev/null || true)"
    fi
    if [ -z "$new" ] && [ -n "$project" ] && [ "$project" != "$root" ]; then
      new="$(herdr_workspace_for_path "$project" 2>/dev/null || true)"
    fi
  else
    new="$ws"
    [ -n "$new" ] || new="$wws"
  fi
  local healed=false out_ws="$old_ws" out_wws="$old_wws"
  if [ "$stale" = true ] && [ -n "$new" ]; then
    out_ws="$new"
    [ "$has_wt" = true ] && out_wws="$new"
    if [ "$fix" = "1" ]; then
      acp_update_state "$f" \
        'if $has_wt then .workspace_id = $ws | .worktree_workspace = $ws
         else .workspace_id = $ws end
         | .workspace_healed_at = (now | strftime("%Y-%m-%dT%H:%M:%S%z"))
         | .workspace_healed_from = $old' \
        --arg ws "$new" --arg old "$old_ws" --argjson has_wt "$has_wt"
      healed=true
    fi
  fi
  out="$(jq -nc --argjson stale "$stale" --argjson healed "$healed" \
    --arg old_ws "$old_ws" --arg old_wws "$old_wws" \
    --arg ws "$out_ws" --arg wws "$out_wws" \
    '{stale: $stale, healed: $healed,
      old_workspace_id: (if $old_ws == "" then null else $old_ws end),
      old_worktree_workspace: (if $old_wws == "" then null else $old_wws end),
      workspace_id: (if $ws == "" then null else $ws end),
      worktree_workspace: (if $wws == "" then null else $wws end)}')"
  printf '%s\n' "$out"
}

# sidecar_workspace_heal_json <sidecar-file> [<fix:0|1>] [<candidate-ws>] --
# inspect and optionally heal a review/plan sidecar whose recorded workspace
# no longer exists in Herdr. Prints {stale, healed, workspace_id}.
sidecar_workspace_heal_json() {
  local f="$1" fix="${2:-0}" candidate="${3:-}" ws root new="" rc=0 stale=false healed=false
  [ -f "$f" ] || { printf '%s\n' '{"stale":false,"healed":false}'; return 0; }
  ws="$(jq -r '.workspace_id // empty' "$f" 2>/dev/null || true)"
  [ "$ws" = "null" ] && ws=""
  root="$(jq -r '.review_root // .worktree // .root // .project // empty' "$f" 2>/dev/null || true)"
  if [ -n "$ws" ]; then
    herdr_workspace_exists "$ws"; rc=$?
    [ "$rc" -eq 1 ] && stale=true
  fi
  if [ "$stale" = true ]; then
    if [ -n "$candidate" ] && herdr_workspace_exists "$candidate"; then
      new="$candidate"
    elif [ -n "$root" ]; then
      new="$(herdr_workspace_for_path "$root" 2>/dev/null || true)"
    fi
    if [ -n "$new" ] && [ "$fix" = "1" ]; then
      acp_update_state "$f" '.workspace_id = $ws' --arg ws "$new"
      healed=true
    fi
  else
    new="$ws"
  fi
  jq -nc --argjson stale "$stale" --argjson healed "$healed" \
    --arg old "$ws" --arg new "$new" \
    '{stale: $stale, healed: $healed,
      old_workspace_id: (if $old == "" then null else $old end),
      workspace_id: (if $new == "" then null else $new end)}'
}

# pane_background_running <pane-or-agent> -- 0 when the visible pane footer
# reports a still-running background shell or monitor (native Claude keeps
# these while Herdr may already report idle/done).
pane_background_running() {
  local pane="$1" visible
  visible="$(run_with_deadline 2 herdr pane read "$pane" --source visible --lines 30 2>/dev/null || true)"
  printf '%s' "$visible" | grep -Eq '[1-9][0-9]* (shell|shells|monitor|monitors) still running'
}

# pane_has_paste_placeholder <pane-or-agent> -- 0 when the visible input area
# shows a collapsed paste placeholder such as '[Pasted text #1 +6 lines]'.
pane_has_paste_placeholder() {
  local target="$1" pane visible
  pane="$(run_with_deadline 2 herdr agent get "$target" 2>/dev/null \
    | jq -r '.result.agent.pane_id // empty' 2>/dev/null || true)"
  [ -n "$pane" ] || pane="$target"
  visible="$(run_with_deadline 2 herdr pane read "$pane" --source visible --lines 40 2>/dev/null || true)"
  printf '%s' "$visible" | grep -Eq '\[Pasted text #[0-9]+( \+[0-9]+ lines)?\]|\[Pasted text #[0-9]+'
}

# herdr_close_apply_tabs <worktree> <change> <workspace> <base-workspace>
# [<recorded-tab>] [<caller-tab>] -- close every tab that belongs to an apply's
# worktree: all tabs in the dedicated worktree workspace, tabs whose cwd is
# inside the worktree and the recorded tab (when it is not in the base
# workspace). The base project workspace and the whole verified caller tab are
# never touched. When a caller pane is known but its tab cannot be verified
# (failed/empty pane listing), nothing is closed and the function returns 1.
herdr_close_apply_tabs() {
  local worktree="$1" change="$2" ws="${3:-}" base="${4:-}" recorded="${5:-}" caller_tab="${6:-}"
  local tabs panes ids id caller_pane
  tabs="$(herdr tab list 2>/dev/null || true)"
  [ -n "$tabs" ] || tabs='{}'
  panes="$(herdr pane list 2>/dev/null)" || panes=""
  if [ -z "$caller_tab" ]; then
    caller_pane="${BOSS_CALLER_PANE:-${HERDR_PANE_ID:-}}"
    if [ -n "$caller_pane" ]; then
      [ -n "$panes" ] || return 1
      caller_tab="$(printf '%s' "$panes" | jq -r --arg p "$caller_pane" \
        '[.result.panes[]? | select(.pane_id == $p) | .tab_id] | .[0] // empty' 2>/dev/null)" || return 1
      [ -n "$caller_tab" ] || return 1
    fi
  fi
  [ -n "$panes" ] || panes='{}'
  ids="$(jq -rn --argjson t "$tabs" --argjson p "$panes" \
    --arg worktree "$worktree" --arg change "$change" \
    --arg ws "$ws" --arg base "$base" --arg rec "$recorded" \
    --arg caller "$caller_tab" '
    (($t.result.tabs // .tabs // []) | map(select(type == "object"))) as $tabs
    | (($p.result.panes // .panes // []) | map(select(type == "object"))) as $panes
    | $tabs
    | map(. as $tab
        | (($panes | map(select(.tab_id == $tab.tab_id)) | .[0]) // {}) as $pane
        | {tab_id: ($tab.tab_id // ""), label: ($tab.label // ""),
           pane_id: ($pane.pane_id // ""),
           workspace_id: ($tab.workspace_id // $pane.workspace_id // ""),
           cwd: ($pane.cwd // $pane.foreground_cwd // "")})
    | map(select(.tab_id != "")
        | select($caller == "" or .tab_id != $caller)
        | select($base == "" or .workspace_id != $base)
        | select(($rec != "" and .tab_id == $rec)
                 or ($ws != "" and .workspace_id == $ws)
                 or ($worktree != "" and
                     (.cwd == $worktree or ((.cwd // "") | startswith($worktree + "/"))))
                 or ($ws == "" and $worktree == "" and $change != ""
                     and .label == $change)))
    | map(.tab_id) | unique | .[]' 2>/dev/null || true)"
  [ -n "$ids" ] || return 0
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    herdr tab close "$id" >/dev/null 2>&1 || true
    printf '%s\n' "$id"
  done <<<"$ids"
}

# herdr_caller_tab_id <pane> -- the tab that hosts the verified caller pane.
# Returns 1 when the pane list cannot be read or the pane is absent, so a
# caller-excluding sweep can fail closed instead of closing the caller's tab.
herdr_caller_tab_id() {
  local pane="$1" out tab
  [ -n "$pane" ] || return 1
  out="$(herdr pane list 2>/dev/null)" || return 1
  [ -n "$out" ] || return 1
  tab="$(printf '%s' "$out" | jq -r --arg p "$pane" \
    '[.result.panes[]? | select(.pane_id == $p) | .tab_id] | .[0] // empty' 2>/dev/null)" || return 1
  [ -n "$tab" ] || return 1
  printf '%s\n' "$tab"
}

# herdr_close_review_tab <project> <change> [<caller-tab>] -- close every review
# tab recorded for this project/change, including tagged reviewers, and handle
# each ownership sidecar independently. The ownership sidecars are the
# authority: an unrecorded same-label tab, a nested checkout or another
# project's reviewer is never closed. The entire caller tab is excluded, not
# just its first pane. A sidecar is removed when its tab is closed, is
# verifiably gone from a readable tab list, is the caller tab, or records no
# resolvable tab; only a tab whose close failed while still present keeps its
# sidecar and returns 1. A failed pane listing while a caller is known is not
# treated as an empty list: it returns 1 and keeps every record.
herdr_close_review_tab() {
  local project="$1" change="$2" caller_tab="${3:-}" caller panes rc=0
  local state tab pane fail_tabs
  local -a states=()
  while IFS= read -r state; do
    [ -n "$state" ] && states+=("$state")
  done < <(review_state_files_for "$project" "$change")
  [ "${#states[@]}" -gt 0 ] || return 0
  caller="${BOSS_CALLER_PANE:-${HERDR_PANE_ID:-}}"
  panes="$(herdr pane list 2>/dev/null)" || panes=""
  if [ -n "$caller" ] && [ -z "$caller_tab" ]; then
    [ -n "$panes" ] || return 1
    caller_tab="$(printf '%s' "$panes" | jq -r --arg p "$caller" \
      '[.result.panes[]? | select(.pane_id == $p) | .tab_id] | .[0] // empty' 2>/dev/null)" || return 1
    [ -n "$caller_tab" ] || return 1
  fi
  [ -n "$panes" ] || panes='{}'
  for state in "${states[@]}"; do
    [ -f "$state" ] || continue
    tab="$(jq -r '.tab_id // empty' "$state" 2>/dev/null || true)"
    pane="$(jq -r '.pane_id // empty' "$state" 2>/dev/null || true)"
    if [ -z "$tab" ] && [ -n "$pane" ]; then
      tab="$(printf '%s' "$panes" | jq -r --arg p "$pane" \
        '[.result.panes[]? | select(.pane_id == $p) | .tab_id] | .[0] // empty' 2>/dev/null || true)"
    fi
    if [ -z "$tab" ]; then
      # The record names no tab and no live pane: nothing to close, clean its
      # stored session and drop the stale record only on verified cleanup.
      if ! sidecar_remove_after_session_cleanup "$state"; then rc=1; fi
      continue
    fi
    if [ -n "$caller_tab" ] && [ "$caller_tab" = "$tab" ]; then
      # The caller tab is never closed and its live session stays untouched;
      # its ownership record is cleared.
      rm -f "$state" 2>/dev/null || true
      continue
    fi
    if herdr tab close "$tab" >/dev/null 2>&1; then
      printf '%s\n' "$tab"
      if ! sidecar_remove_after_session_cleanup "$state"; then rc=1; fi
      continue
    fi
    # Close failed: a tab verifiably absent from a fresh readable tab list is
    # permanent tab-gone and its record is dead; otherwise keep only this
    # unclosed sidecar and report the failure.
    fail_tabs="$(herdr tab list 2>/dev/null || true)"
    if [ -n "$fail_tabs" ] \
       && printf '%s' "$fail_tabs" | jq -e '((.result.tabs // .tabs) | type) == "array"' >/dev/null 2>&1 \
       && ! printf '%s' "$fail_tabs" | jq -e --arg t "$tab" \
         '((.result.tabs // .tabs) | map(.tab_id) | index($t) != null)' >/dev/null 2>&1; then
      if ! sidecar_remove_after_session_cleanup "$state"; then rc=1; fi
      continue
    fi
    rc=1
  done
  return "$rc"
}

# worktree_cleanup_failed -- undo a half-created worktree dispatch through the
# verified helper. Removes the worktree and branch only when removal is
# verified; on failure keeps the state and records the residuals for doctor or
# a retry. die_json calls it before printing the final error; sets
# BOSS_FAILED_CLEANUP_JSON and returns 1 when the rollback is incomplete.
worktree_cleanup_failed() {
  local project="${BOSS_FAILED_WORKTREE_PROJECT:-}" path="${BOSS_FAILED_WORKTREE:-}"
  local branch="${BOSS_FAILED_WORKTREE_BRANCH:-}" workspace="${BOSS_FAILED_WORKTREE_WS:-}"
  local state="${BOSS_FAILED_STATE:-}" out rc
  BOSS_FAILED_CLEANUP_JSON='{"worktree_removed":false,"branch_removed":false,"worktree_present":false,"branch_present":false,"herdr_removed":false,"detail":""}'
  [ -n "$path" ] || return 0
  if [ -z "$project" ]; then
    out='{"worktree_removed":false,"branch_removed":false,"worktree_present":true,"branch_present":true,"herdr_removed":false,"detail":"project unknown"}'
    BOSS_FAILED_CLEANUP_JSON="$out"
    return 1
  fi
  out="$(boss_worktree_remove_verified "$project" "$path" "$branch" "$workspace" "$state")"
  rc=$?
  BOSS_FAILED_CLEANUP_JSON="$out"
  if [ "$rc" -eq 0 ] \
     && [ "$(printf '%s' "$out" | jq -r '.worktree_removed == true and .branch_removed == true' 2>/dev/null || printf false)" = "true" ]; then
    BOSS_FAILED_WORKTREE=""
    BOSS_FAILED_WORKTREE_WS=""
    log "cleaned up a failed worktree dispatch${path:+ for $path}"
    return 0
  fi
  if [ -n "$state" ] && [ -f "$state" ]; then
    state_mark_cleanup_incomplete "$state" "dispatch" "failed dispatch rollback incomplete" "$out"
  fi
  return 1
}

# boss_registry_file_for <workspace-id> -- registry file for the workspace's boss
boss_registry_file_for() {
  printf '%s/%s.json\n' "$BOSS_BOSSES_DIR" "$(normalize_name "$1")"
}

# boss_name_for <workspace-id> -- default herdr agent name of a workspace boss.
# Herdr allows [a-z][a-z0-9_-]{0,31}; "boss-<workspace>" is used when it fits,
# otherwise "boss-" + the first 19 characters + "-" + 6 hex of sha1(workspace)
# so two long ids with the same beginning still differ.
boss_name_for() {
  local norm full head hash
  norm="$(normalize_name "$1")"
  full="boss-$norm"
  if [ "${#full}" -le 32 ]; then
    printf '%s\n' "$full"
    return 0
  fi
  head="$(printf '%s' "$norm" | cut -c1-19 | sed -e 's/[-_]*$//')"
  hash="$(sha1_hex "$norm" | cut -c1-6)"
  printf 'boss-%s-%s\n' "$head" "$hash"
}

# opencode_major_version -- the installed OpenCode major version: 2, 1 or
# unknown. The answer is cached for the process. Only call this for an
# opencode runner: a missing or unparsable 'opencode --version' warns and
# returns unknown, so callers keep the conservative legacy path instead of
# guessing V2.
opencode_major_version() {
  if [ -n "${BOSS_OPENCODE_MAJOR:-}" ]; then
    printf '%s\n' "$BOSS_OPENCODE_MAJOR"
    return 0
  fi
  local out major
  out="$(opencode --version 2>/dev/null || true)"
  major="$(printf '%s' "$out" | sed -nE 's/^[^0-9]*([0-9]+).*/\1/p' | sed -n '1p')"
  case "${major:-}" in
    1|2) : ;;
    *)
      log "warning: cannot determine the OpenCode major version from 'opencode --version' (${out:-no output}); using the legacy inline permission path"
      major="unknown"
      ;;
  esac
  BOSS_OPENCODE_MAJOR="$major"
  printf '%s\n' "$major"
}

# codex_args_have_bypass_control <runner-json> -- 0 when explicit args already
# carry a sandbox, approval or bypass flag. Such an explicit operator choice
# wins over the default bypass flag and must not be duplicated.
codex_args_have_bypass_control() {
  printf '%s' "$1" | jq -e '
    def has_flag($f): (.args // []) | map(tostring)
      | any(.[]; . == $f or startswith($f + "="));
    def has_short($f): (.args // []) | map(tostring)
      | any(.[]; . == $f or startswith($f + "=")
          or (startswith($f) and length > 2 and (startswith("--") | not)));
    has_flag("--dangerously-bypass-approvals-and-sandbox")
    or has_flag("--sandbox") or has_short("-s")
    or has_flag("--ask-for-approval") or has_short("-a")
    or has_flag("--approve-for-me")' >/dev/null 2>&1
}

# codex_start_args <runner-json> -- the one start-argument builder for native
# Codex runners, shared by apply/session (runner_args_of) and role tabs
# (engine_start_args). Explicit args are passed through first, then the mapped
# model/effort/profile fields, then the default bypass flag unless an explicit
# sandbox, approval or bypass flag already controls it.
codex_start_args() {
  local runner="$1" args model effort profile
  args="$(printf '%s' "$runner" | jq -r '(.args // [])[]? | tostring')"
  [ -n "$args" ] && printf '%s\n' "$args"
  model="$(printf '%s' "$runner" | jq -r '.model // empty')"
  effort="$(printf '%s' "$runner" | jq -r '.effort // empty')"
  profile="$(printf '%s' "$runner" | jq -r '.profile // empty')"
  [ -n "$model" ] && printf '%s\n' "--model" "$model"
  [ -n "$effort" ] && printf '%s\n' "--config" "model_reasoning_effort=$effort"
  [ -n "$profile" ] && printf '%s\n' "--profile" "$profile"
  if ! codex_args_have_bypass_control "$runner"; then
    printf '%s\n' "--dangerously-bypass-approvals-and-sandbox"
  fi
  return 0
}

# runner_args_of <runner-json> -- the runner's resolved start arguments, one per
# line. Explicit non-empty args are passed through unchanged. An opencode
# runner with absent or empty args gets '--auto' on OpenCode V2; V1 and an
# unknown version get no extra argument and keep their legacy behavior.
runner_args_of() {
  local runner="$1" with_policy="${2:-1}" args kind version model effort
  kind="$(printf '%s' "$runner" | jq -r '.kind // empty')"
  if [ "$kind" = "codex" ]; then
    codex_start_args "$runner"
    return 0
  fi
  args="$(printf '%s' "$runner" | jq -r '.args[]? // empty')"
  if [ -n "$args" ]; then
    printf '%s\n' "$args"
  else
    if [ "$kind" = "opencode" ]; then
      version="$(opencode_major_version)"
      [ "$version" = "2" ] && printf '%s\n' '--auto'
    fi
  fi
  # A native agent that takes a model at start gets it from the runner's
  # declared fields (a second --model in args is refused by resolve_runner).
  # An explicit agent profile (runner.agent or a named agent override) is
  # passed to both native engines.
  local agent
  agent="$(printf '%s' "$runner" | jq -r '.agent // empty')"
  if [ "$kind" = "claude" ]; then
    model="$(printf '%s' "$runner" | jq -r '.model // empty')"
    effort="$(printf '%s' "$runner" | jq -r '.effort // empty')"
    [ -n "$model" ] && printf '%s\n' "--model" "$model"
    [ -n "$effort" ] && printf '%s\n' "--effort" "$effort"
  fi
  if { [ "$kind" = "opencode" ] || [ "$kind" = "claude" ]; } && [ -n "$agent" ]; then
    printf '%s\n' "--agent" "$agent"
  fi
  # The deny block goes last: '--disallowedTools' takes several values, so
  # anything after it would be read as a tool name. It applies to the apply
  # agent; the boss session itself may be granted a force-push of its own
  # branch, so cmd_session passes 0 here.
  if [ "$with_policy" = "1" ]; then
    policy_claude_args "$runner"
  fi
  return 0
}

# runner_env_of <runner-json> -- the runner's resolved env entries, one per
# line. An explicit 'env' field always wins, including an empty array. Without
# one, an OpenCode V1 (or unknown-version) runner gets the legacy inline
# permission default; an OpenCode V2 runner gets nothing, because its shared
# background server would apply an inline allow-all beyond the current tab.
runner_env_of() {
  local runner="$1" kind version
  if printf '%s' "$runner" | jq -e 'has("env")' >/dev/null 2>&1; then
    printf '%s' "$runner" | jq -r '.env[]? // empty'
    return 0
  fi
  kind="$(printf '%s' "$runner" | jq -r '.kind // empty')"
  [ "$kind" = "opencode" ] || return 0
  version="$(opencode_major_version)"
  [ "$version" = "2" ] && return 0
  printf '%s\n' "$BOSS_OPENCODE_ENV_DEFAULT"
}

# runner_mode_of <runner-json> -- compact JSON with the detected OpenCode major
# version and the permission mode boss will use: {opencode_version,
# permission_mode}. Both are null for a non-opencode runner. An opencode
# runner reports auto on V2 and inline on V1 or when the version is unknown.
runner_mode_of() {
  local runner="$1" kind version
  kind="$(printf '%s' "$runner" | jq -r '.kind // empty')"
  if [ "$kind" != "opencode" ]; then
    jq -nc '{opencode_version: null, permission_mode: null}'
    return 0
  fi
  version="$(opencode_major_version)"
  case "$version" in
    1) jq -nc '{opencode_version: 1, permission_mode: "inline"}' ;;
    2) jq -nc '{opencode_version: 2, permission_mode: "auto"}' ;;
    *) jq -nc '{opencode_version: null, permission_mode: "inline"}' ;;
  esac
}

# --- Engine adapters for role tabs ---------------------------------------
# A plan or review tab runs a full interactive agent, not a headless
# 'opencode run'. The runner's engine selects both the start command and the
# OpenSpec command spelling, so a new engine cannot silently inherit the wrong
# spelling.

# engine_command <kind> <command> -- the engine's real OpenSpec command, e.g.
# '/opsx-explore' on OpenCode and '/opsx:explore' on Claude Code. An engine
# without a mapping is an explicit error; guessing a spelling would send a
# command the agent cannot resolve.
engine_command() {
  local kind="${1:-}" name="${2:-}"
  [ -n "$name" ] || die_json "engine_command_missing" "engine_command needs a command name"
  case "$kind" in
    opencode) printf '/opsx-%s\n' "$name" ;;
    claude|gemini) printf '/opsx:%s\n' "$name" ;;
    codex)
      case "$name" in
        explore) printf '$openspec-explore\n' ;;
        propose) printf '$openspec-propose\n' ;;
        *)
          die_json "unknown_engine_command" "engine 'codex' has no OpenSpec command spelling for '$name'; use explore or propose" \
            "$(jq -nc --arg k "$kind" --arg n "$name" '{engine: $k, command: $n}')"
          ;;
      esac
      ;;
    *)
      die_json "unknown_engine" "runner engine '${kind:-none}' has no OpenSpec command spelling; use opencode, claude or codex" \
        "$(jq -nc --arg k "$kind" '{engine: (if $k == "" then null else $k end)}')"
      ;;
  esac
}

# review_state_file_for <project> <change> [<tag>] -- the review tab sidecar
# path. A tag selects a named reviewer's own sidecar, separated from the change
# by "--" so it cannot collide with an untagged change containing that hyphen
# (tag foo on change bar is "<hash>-bar--foo.json", never untagged "foo-bar");
# without a tag the old untagged path stays in use so existing state reads
# unchanged.
review_state_file_for() {
  local project="$1" change="$2" tag="${3:-}"
  if [ -n "$tag" ]; then
    printf '%s/%s-%s--%s.json\n' "$BOSS_REVIEWS_DIR" "$(sha1_hex "$project")" \
      "$(normalize_name "$change")" "$(normalize_name "$tag")"
  else
    printf '%s/%s-%s.json\n' "$BOSS_REVIEWS_DIR" "$(sha1_hex "$project")" "$(normalize_name "$change")"
  fi
}

# review_state_files_for <project> <change> -- every sidecar (untagged and
# tagged) belonging to this project and change.
review_state_files_for() {
  local project="$1" change="$2" dir prefix f
  dir="$BOSS_REVIEWS_DIR"
  [ -d "$dir" ] || return 0
  prefix="$dir/$(sha1_hex "$project")-"
  for f in "$prefix"*.json; do
    [ -f "$f" ] || continue
    [ "$(jq -r '.project // ""' "$f" 2>/dev/null || true)" = "$project" ] || continue
    [ "$(jq -r '.change // ""' "$f" 2>/dev/null || true)" = "$change" ] || continue
    printf '%s\n' "$f"
  done
}

# review_state_remove <project> <change> [<tag>] -- drop the sidecar after
# finish/park. Without a tag every reviewer sidecar for the change is removed.
review_state_remove() {
  local project="$1" change="$2" tag="${3:-}" file
  if [ -n "$tag" ]; then
    file="$(review_state_file_for "$project" "$change" "$tag")"
    rm -f "$file" 2>/dev/null || true
    return 0
  fi
  while IFS= read -r file; do
    [ -n "$file" ] && rm -f "$file" 2>/dev/null || true
  done < <(review_state_files_for "$project" "$change")
}

# sidecar_remove_after_session_cleanup <sidecar-file> -- remove a permanently
# closed review/plan sidecar only after its recorded OpenCode session was
# aborted, deleted and verified absent. A cleanup failure keeps the sidecar so
# the session id remains retryable and visible to doctor.
sidecar_remove_after_session_cleanup() {
  local file="$1" out rc=0
  [ -f "$file" ] || return 0
  out="$(opencode_sidecar_sessions_cleanup "$file")" || rc=$?
  if [ "$rc" -eq 0 ]; then
    rm -f "$file" 2>/dev/null || true
    return 0
  fi
  log "warning: could not clean up session for sidecar $file: $(printf '%s' "$out" | jq -c '.failed // []' 2>/dev/null || printf '%s' "$out")"
  return 1
}

# file_mtime_ns <path> -- modification time in integer nanoseconds, or empty
# when the file does not exist or its mtime cannot be read. Keeps sub-second
# precision where stat supports it so a same-SHA report rewrite is detectable.
file_mtime_ns() {
  local file="$1" out sec frac
  [ -e "$file" ] || return 0
  out="$(stat -c '%.9Y' "$file" 2>/dev/null || true)"
  case "$out" in
    *.*)
      sec="${out%%.*}"
      frac="${out#*.}"
      case "$sec" in ''|*[!0-9]*) out="" ;; esac
      if [ -n "$out" ]; then
        frac="$(printf '%s' "$frac" | tr -cd '0-9' | cut -c1-9)"
        while [ "${#frac}" -lt 9 ]; do frac="${frac}0"; done
        printf '%s%s' "$sec" "$frac"
        return 0
      fi
      ;;
    *) out="" ;;
  esac
  out="$(stat -f '%m' "$file" 2>/dev/null || true)"
  case "$out" in
    ''|*[!0-9]*) out="" ;;
  esac
  if [ -n "$out" ]; then
    printf '%s000000000' "$out"
    return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$file" <<'PY' 2>/dev/null || true
import os, sys
try:
    print(os.stat(sys.argv[1]).st_mtime_ns)
except OSError:
    pass
PY
  fi
}

# review_baseline_json <path> -- round-start baseline of a review report path:
# whether it existed and its modification time. The review waiter only takes
# the fast path for a verdict file written after this baseline.
review_baseline_json() {
  local file="$1" exists=false mtime=""
  if [ -e "$file" ]; then
    exists=true
    mtime="$(file_mtime_ns "$file")"
  fi
  jq -nc --argjson exists "$exists" --arg mtime "$mtime" \
    '{exists: $exists, mtime_ns: (if $mtime == "" then null else $mtime end)}'
}

# review_state_write <file> <json> -- atomically persist the review tab state.
review_state_write() {
  local file="$1" json="$2" tmp
  mkdir -p "$(dirname "$file")" 2>/dev/null || true
  tmp="$file.$$.tmp"
  if printf '%s\n' "$json" | jq -c . >"$tmp" 2>/dev/null; then
    mv "$tmp" "$file"
  else
    rm -f "$tmp"
    die_json "state_write" "cannot write the review state $file"
  fi
}

# plan_state_file_for <project> <scope> [<tag>] -- the plan tab sidecar path.
# A tag selects the named planner's own sidecar (plan-<tag>--<scope>); without a
# tag the plain untagged identity plan-<scope> stays in use.
plan_state_file_for() {
  local project="$1" scope="$2" tag="${3:-}" label
  label="$(role_identity_label plan "$scope" "$tag")"
  printf '%s/%s-%s.json\n' "$BOSS_PLANS_DIR" "$(sha1_hex "$project")" "$label"
}

# plan_state_write <file> <json> -- atomically persist the plan tab state.
plan_state_write() {
  local file="$1" json="$2" tmp
  mkdir -p "$(dirname "$file")" 2>/dev/null || true
  tmp="$file.$$.tmp"
  if printf '%s\n' "$json" | jq -c . >"$tmp" 2>/dev/null; then
    mv "$tmp" "$file"
  else
    rm -f "$tmp"
    die_json "state_write" "cannot write the plan state $file"
  fi
}

# plan_state_files_for <project> -- every plan-tab sidecar of this project.
plan_state_files_for() {
  local project="$1" dir prefix f
  dir="$BOSS_PLANS_DIR"
  [ -d "$dir" ] || return 0
  prefix="$dir/$(sha1_hex "$project")-"
  for f in "$prefix"*.json; do
    [ -f "$f" ] || continue
    [ "$(jq -r '.project // ""' "$f" 2>/dev/null || true)" = "$project" ] || continue
    printf '%s\n' "$f"
  done
}

# plan_state_remove <project> <scope> [<tag>] -- permanently remove a plan
# sidecar after its recorded OpenCode session was cleaned up; a cleanup
# failure keeps the sidecar for retry.
plan_state_remove() {
  local project="$1" scope="$2" tag="${3:-}" file
  file="$(plan_state_file_for "$project" "$scope" "$tag")"
  sidecar_remove_after_session_cleanup "$file"
}

# apply_vendor_from_state <state-file> <config-json> -- the vendor of the model
# the apply actually used in the current round, looked up in the explicit
# [models] vendor map. A confirmed state uses .confirmed; a mismatch uses the
# ACP .actual value. Any other status is unknown: a historical confirmed value
# is stale, and a provider string or model prefix does not prove a vendor.
apply_vendor_from_state() {
  local state="$1" cfg="${2:-}" model status key
  model="$(jq -c '.model // null' "$state" 2>/dev/null || printf null)"
  [ -n "$model" ] && [ "$model" != "null" ] || { printf '\n'; return 0; }
  status="$(printf '%s' "$model" | jq -r '.status // empty')"
  case "$status" in
    confirmed) key="$(printf '%s' "$model" | jq -r '.confirmed // empty')" ;;
    mismatch) key="$(printf '%s' "$model" | jq -r '.actual // empty')" ;;
    *) printf '\n'; return 0 ;;
  esac
  [ -n "$key" ] || { printf '\n'; return 0; }
  vendor_for_model "$key" "$cfg"
}

# review_independence_vendors <review-vendor> <apply-vendor> -- the same
# decision as review_independence without re-deriving the vendors.
review_independence_vendors() {
  local rv="$1" av="$2" independent="null" gap="null"
  if [ -n "$rv" ] && [ -n "$av" ]; then
    if [ "$rv" = "$av" ]; then
      independent=false
      gap='"same_vendor"'
    else
      independent=true
    fi
  else
    gap='"unknown_vendor"'
  fi
  jq -nc --arg rv "$rv" --arg av "$av" --argjson i "$independent" --argjson g "$gap" \
    '{independent: $i, gap: $g,
      review_vendor: (if $rv == "" then null else $rv end),
      apply_vendor: (if $av == "" then null else $av end)}'
}

# engine_start_args <role> <runner-json> -- the start argv of a role tab, one
# argument per line, WITHOUT the prompt. The caller appends the prompt as one
# final array element: an OpenCode runner then receives it after '--prompt',
# a Claude runner as its positional argument. Keeping the prompt out of the
# line protocol preserves its newlines as one argument.
engine_start_args() {
  local role="$1" runner="$2" kind model variant agent mode settings start
  start="$(printf '%s' "$runner" | jq -r '.start // "herdr"')"
  if [ "$start" = "acp" ]; then
    die_json "role_tab_acp_unsupported" "the ${role} tab needs a Herdr-native runner; runner '$(printf '%s' "$runner" | jq -r '.name')' uses start = \"acp\"" \
      "$(jq -nc --arg r "$role" --arg n "$(printf '%s' "$runner" | jq -r '.name')" '{role: $r, runner: $n}')"
  fi
  kind="$(printf '%s' "$runner" | jq -r '.kind // empty')"
  model="$(printf '%s' "$runner" | jq -r '.model // empty')"
  variant="$(printf '%s' "$runner" | jq -r '.variant // empty')"
  agent="$(printf '%s' "$runner" | jq -r '.agent // empty')"
  case "$kind" in
    opencode)
      printf 'mini\n'
      if [ -n "$model" ]; then
        case "$model" in
          *'#'*) ;;
          *) [ -n "$variant" ] && model="$model#$variant" ;;
        esac
        printf -- '--model\n%s\n' "$model"
      fi
      # A plan or review without its role profile would start a full-access
      # agent. Default to the installed profile; an explicit agent wins for a
      # plan, while a review must use the boss-review profile.
      if [ -z "$agent" ]; then
        case "$role" in
          plan) agent="boss-plan" ;;
          review) agent="boss-review" ;;
        esac
      fi
      if [ "$role" = "review" ] && [ "$agent" != "boss-review" ]; then
        die_json "review_agent_invalid" "an OpenCode review must use the boss-review profile, got '$agent'" \
          "$(jq -nc --arg a "$agent" '{agent: $a}')"
      fi
      [ -n "$agent" ] && printf -- '--agent\n%s\n' "$agent"
      ;;
    claude)
      if [ -n "$model" ]; then
        printf -- '--model\n%s\n' "$model"
      fi
      local effort
      effort="$(printf '%s' "$runner" | jq -r '.effort // empty')"
      [ -n "$effort" ] && printf -- '--effort\n%s\n' "$effort"
      # Claude Code takes the named agent profile with --agent. An empty agent
      # keeps the CLI's default profile (the boss-* profiles are OpenCode only).
      [ -n "$agent" ] && printf -- '--agent\n%s\n' "$agent"
      mode="$(printf '%s' "$runner" | jq -r '.permission_mode // "bypassPermissions"')"
      printf -- '--permission-mode\n%s\n' "$mode"
      # Settings are optional operator configuration; the runtime does not
      # enforce a review policy.
      settings="$(printf '%s' "$runner" | jq -r '.settings // empty')"
      [ -n "$settings" ] && printf -- '--settings\n%s\n' "$settings"
      ;;
    codex)
      codex_start_args "$runner"
      ;;
    *)
      die_json "unknown_engine" "runner engine '${kind:-none}' has no tab adapter; use opencode, claude or codex" \
        "$(jq -nc --arg k "$kind" '{engine: (if $k == "" then null else $k end)}')"
      ;;
  esac
  return 0
}

# plan_prompt_for <kind> <scope> [<operator-prompt>] -- the planning prompt.
# The runtime owns the envelope: it always begins with the engine's explore
# command, always tells the agent to settle the questions with the operator,
# and always names the propose command only for the step after the exploration.
# A custom prompt that starts with the other engine's explore command or with
# propose is rejected instead of being sent with the wrong command.
plan_prompt_for() {
  local kind="$1" scope="$2" prompt="${3:-}" explore propose other="" body="" token
  explore="$(engine_command "$kind" explore)" || return 1
  propose="$(engine_command "$kind" propose)" || return 1
  # Explicit per-engine accepted/rejected spellings. A token is only stripped
  # when it is this engine's explore command; a foreign workflow command is
  # refused instead of being sent.
  case "$kind" in
    opencode) other="/opsx:explore" ;;
    claude|gemini) other="/opsx-explore" ;;
    codex) other="" ;;
  esac

  if [ -n "$prompt" ]; then
    # Trim first so a leading space cannot hide a workflow token.
    body="$(printf '%s' "$prompt" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    token="${body%%[[:space:]]*}"
    case "$kind" in
      codex)
        case "$token" in
          "$explore")
            body="${body#"$explore"}"
            body="$(printf '%s' "$body" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
            ;;
          /opsx-explore|/opsx:explore|/opsx-propose|/opsx:propose)
            die_json "plan_prompt_engine" "the plan prompt begins with $token but this runner uses $explore; start with $explore"
            ;;
          '$openspec-propose')
            die_json "plan_prompt_propose" "the plan prompt begins with propose; the exploration must come first ($explore $scope)"
            ;;
        esac
        ;;
      *)
        case "$token" in
          "$explore")
            body="${body#"$explore"}"
            body="$(printf '%s' "$body" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
            ;;
          "$other")
            die_json "plan_prompt_engine" "the plan prompt begins with $other but this runner uses $explore; start with $explore"
            ;;
          /opsx-propose|/opsx:propose)
            die_json "plan_prompt_propose" "the plan prompt begins with propose; the exploration must come first ($explore $scope)"
            ;;
        esac
        ;;
    esac
    # A workflow command embedded in operator context would run before the gate.
    case "$body" in
      *"/opsx-propose"*|*"/opsx:propose"*)
        die_json "plan_prompt_propose" "the plan prompt carries propose in the operator context; keep workflow commands out of the question"
        ;;
    esac
    if [ "$kind" = "codex" ]; then
      case "$body" in
        *'$openspec-propose'*)
          die_json "plan_prompt_propose" "the plan prompt carries propose in the operator context; keep workflow commands out of the question"
          ;;
      esac
    fi
  fi

  printf '%s %s\n' "$explore" "$scope"
  [ -n "$body" ] && printf '%s\n' "$body"
  printf 'Explore the change and settle the open questions with the operator, each with a recommendation.\n'
  printf 'Then run %s %s and write the proposal, design, specs and tasks. Do not write artifacts before the exploration is complete.\n' "$propose" "$scope"
}

# review_prompt_for <change> <review-root> <review-json> <review-md> -- the
# independent-review prompt. It asks for the same two files on every round, so
# a fix round writes next to the earlier review instead of replacing a finding
# with prose. The final line names the callback the review waiter implements:
# settling after writing both files wakes the Explorer once with the verdict
# and the review file named here.
review_prompt_for() {
  local change="$1" root="$2" review_json="$3" review_md="$4"
  printf 'Independently review the committed OpenSpec change %s in %s.\n' "$change" "$root"
  printf 'Read the proposal, specs, design, tasks, the committed diff, the tests and AGENTS.md. Do not edit code.\n'
  printf 'Write %s as JSON {"verdict":"clean"|"findings","findings":[],"reviewed_sha":"<sha>"} and %s as Markdown starting with "# Independent review by <model> - not a verdict".\n' "$review_json" "$review_md"
  printf 'End your turn after writing both files: that settle is the callback, and it wakes the Explorer once with the verdict from %s and the review file %s.\n' "$review_json" "$review_md"
}

# vendor_for_model <model> <config-json> -- the model vendor from the explicit
# [models] vendor map, keyed by the model without a #variant. No provider
# string, model prefix or engine fallback: those do not prove a model vendor,
# so an absent entry is unknown.
vendor_for_model() {
  local model="$1" cfg="${2:-}" key vendor
  [ -n "$model" ] && [ -n "$cfg" ] || { printf '\n'; return 0; }
  key="$model"
  case "$key" in *'#'*) key="${key%%#*}" ;; esac
  vendor="$(printf '%s' "$cfg" | jq -r --arg m "$key" '.models[$m].vendor // empty' 2>/dev/null || true)"
  printf '%s\n' "$vendor"
}

# runner_vendor_of <runner-json> <config-json> -- the configured runner model's
# vendor through vendor_for_model. Unknown stays empty.
runner_vendor_of() {
  local runner="$1" cfg="${2:-}" model
  model="$(printf '%s' "$runner" | jq -r '.model // empty')"
  vendor_for_model "$model" "$cfg"
}

# review_independence <review-runner-json> <apply-runner-json> <config-json> --
# compact JSON {independent, gap, review_vendor, apply_vendor}. A same-vendor
# pair is a gap, never an independent review.
review_independence() {
  local review="$1" apply="$2" cfg="$3" rv av
  rv="$(runner_vendor_of "$review" "$cfg")"
  av="$(runner_vendor_of "$apply" "$cfg")"
  review_independence_vendors "$rv" "$av"
}


# _opencode_in_dir <dir> <command...> -- run an opencode query in the target
# project directory, or in the current directory when none is given. The
# effective config depends on the project's .opencode directory, so a probe
# must not inherit the caller's cwd.
_opencode_in_dir() {
  local dir="$1"
  shift
  if [ -n "$dir" ]; then
    (cd "$dir" && "$@")
  else
    "$@"
  fi
}

# opencode_effective_permissions [<project-dir>] -- the effective OpenCode V2
# permission rules as compact JSON: {status, source, permissions, error}. The
# primary query is 'opencode debug config'; 'opencode api get /api/config' is
# the fallback. Both run in <project-dir> when given, because the effective
# config includes that project's .opencode directory. The permission rules are
# the union of every document's .info.permissions[].
opencode_effective_permissions() {
  local dir="${1:-}" out source="" rc
  out="$(_opencode_in_dir "$dir" opencode debug config 2>/dev/null)"
  rc=$?
  if [ "$rc" -eq 0 ] && printf '%s' "$out" | jq -e '
      type == "array"
      or (type == "object" and ((.info? | type) == "object" or has("permissions")))' \
      >/dev/null 2>&1; then
    source="debug_config"
  else
    out="$(_opencode_in_dir "$dir" opencode api get /api/config 2>/dev/null)"
    rc=$?
    if [ "$rc" -eq 0 ] && printf '%s' "$out" | jq -e '
        type == "array"
        or (type == "object" and ((.info? | type) == "object" or has("permissions")))' \
        >/dev/null 2>&1; then
      source="api_config"
    else
      jq -nc '{status: "unavailable", source: null, permissions: [],
        error: "opencode debug config and opencode api get /api/config both failed"}'
      return 0
    fi
  fi
  printf '%s' "$out" | jq -c --arg src "$source" '
    {status: "ok", source: $src,
     permissions: [ (if type == "array" then .[]? else . end)
                    | select(type == "object")
                    | ((.info.permissions // .permissions) // [])[]?
                    | select(type == "object") ],
     plugins: [ (if type == "array" then .[]? else . end)
                | select(type == "object")
                | ((.info.plugins // .info.plugin // .plugins // .plugin) // [])[]?
                | (if type == "string" then .
                   elif type == "object" then (.name // .path // "")
                   else "" end)
                | select(length > 0) ] | unique}'
}

# opencode_memory_plugins <plugins-array-json> -- known plugins that can inject
# text from earlier sessions into a prompt. Only the known list is reported;
# unknown plugins stay silent (they may do anything, but naming them would be a
# guess). Case does not matter.
opencode_memory_plugins() {
  printf '%s' "${1:-[]}" | jq -r '
    [ .[]?
      | tostring
      | select(test("(?i)(supermemory|mem0|memory|memoir|claude-mem)")) ]
    | unique[]
  ' 2>/dev/null || true
}

# opencode_broad_denials <permissions-array-json> -- the permission categories
# with a broad deny rule: shell, edit, read and external_directory. A rule is
# broad when its resource is '*' or empty; action '*' denies every category.
# Narrow deny rules (a specific path or command) are intentionally ignored.
opencode_broad_denials() {
  printf '%s' "$1" | jq -c '
    def categories($a):
      ($a | tostring | ascii_downcase) as $x
      | if $x == "*" then ["shell", "edit", "read", "external_directory"]
        elif ($x | test("^(shell|bash|command)")) then ["shell"]
        elif ($x | test("^(edit|write|patch)")) then ["edit"]
        elif ($x | test("^read")) then ["read"]
        elif ($x | test("^external[-_]?director")) then ["external_directory"]
        else [] end;
    [ .[]?
      | select(type == "object")
      | select(((.effect // "") | tostring | ascii_downcase) == "deny")
      | (.resource // "*") as $r
      | select($r == "*" or $r == "**" or $r == "")
      | categories(.action // "*")[]
    ] | unique'
}

# opencode_permission_probe [<project-dir>] -- the V2 effective-permission
# check as compact JSON: {status, source, permissions, denied, message}. status
# is ok when the config was read and no broad deny blocks shell/edit/read/
# external directory, deny when one does, and unavailable when neither query
# worked. The queries run in <project-dir> when given.
opencode_permission_probe() {
  local dir="${1:-}" effective denied
  effective="$(opencode_effective_permissions "$dir")"
  if [ "$(printf '%s' "$effective" | jq -r '.status')" != "ok" ]; then
    printf '%s' "$effective" | jq -c \
      '{status: "unavailable", source: null, permissions: [], denied: [], message: .error}'
    return 0
  fi
  denied="$(opencode_broad_denials "$(printf '%s' "$effective" | jq -c '.permissions')")"
  printf '%s' "$effective" | jq -c --argjson denied "$denied" '
    . + {status: (if ($denied | length) > 0 then "deny" else "ok" end),
         denied: $denied,
         message: (if ($denied | length) > 0
                   then "broad deny for " + ($denied | join(", "))
                   else "no broad deny for shell, edit, read or external directory" end)}'
}

# --- Policy: destructive commands an apply never needs -------------------
# policy_denies <runner-json> -- the deny patterns of the runner, one per line:
# the runner's own 'deny = [...]' when the field is present (an empty array
# disables the list), otherwise BOSS_POLICY_DENY_DEFAULT.
policy_denies() {
  printf '%s' "$1" | jq -r --arg d "$BOSS_POLICY_DENY_DEFAULT" \
    'if has("deny") then (.deny[]? // empty) else $d end' \
    | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
    | grep -v '^$' || true
}

# policy_rule_covers <deny-rule> <required-pattern> -- 0 when every command
# matching <required-pattern> is denied by <deny-rule>. A rule is a glob over
# the command line: '*' covers everything, 'git push --force*' covers the
# pattern when the pattern starts with that prefix, otherwise they must match.
policy_rule_covers() {
  local rule="$1" pat="$2" prefix
  case "$rule" in
    "*") return 0 ;;
    *"*")
      prefix="${rule%\*}"
      [ -n "$prefix" ] || return 0
      case "$pat" in
        "$prefix"*) return 0 ;;
      esac
      ;;
  esac
  [ "$rule" = "$pat" ]
}

# policy_claude_args <runner-json> -- agent-start arguments that deny the
# destructive commands at the CLI level for a claude runner. Nothing is printed
# for other kinds. '--disallowedTools' takes several values, so the block goes
# last and every pattern becomes one 'Bash(prefix:*)' entry.
policy_claude_args() {
  local kind pattern count=0
  kind="$(printf '%s' "$1" | jq -r '.kind // empty')"
  [ "$kind" = "claude" ] || return 0
  local patterns
  patterns="$(policy_denies "$1")"
  [ -n "$patterns" ] || return 0
  printf '%s\n' "--disallowedTools"
  while IFS= read -r pattern; do
    [ -n "$pattern" ] || continue
    printf '%s\n' "Bash($pattern:*)"
    count=$((count + 1))
  done <<EOF
$patterns
EOF
  [ "$count" -gt 0 ] || return 0
}

# policy_check <runner-json> [<project-dir>] -- how the deny list is enforced
# for this runner, as compact JSON:
#   status enforced     the runner's start arguments carry the denies (claude)
#   status verified     the effective OpenCode rules deny every pattern
#   status missing      patterns are not denied by the effective rules
#   status unavailable  the effective rules cannot be read (no opencode V2)
#   status off          the runner has an empty deny list
# The check never fails a run; it makes the boundary visible in dispatch and
# in 'boss doctor'.
policy_check() {
  local runner="$1" dir="${2:-}" effective="${3:-}" kind denies mode_json
  kind="$(printf '%s' "$runner" | jq -r '.kind // (if (.start // "") == "acp" then "acp" else "" end)')"
  denies="$(policy_denies "$runner")"
  mode_json="$(runner_mode_of "$runner")"

  if [ -z "$denies" ]; then
    jq -nc --arg k "$kind" --argjson m "$mode_json" \
      '{status: "off", kind: $k, mode: $m.permission_mode, denies: [],
        missing: [], source: null,
        hint: "the runner has an empty deny list; only the charter bounds the apply"}'
    return 0
  fi

  if [ "$kind" = "claude" ]; then
    jq -nc --arg k "$kind" --argjson m "$mode_json" \
      --argjson d "$(printf '%s' "$denies" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
      '{status: "enforced", kind: $k, mode: $m.permission_mode, denies: $d,
        missing: [], source: "agent args (--disallowedTools)",
        hint: "dispatch passes --disallowedTools for every deny pattern"}'
    return 0
  fi

  if [ "$kind" = "codex" ]; then
    jq -nc --arg k "$kind" --argjson m "$mode_json" \
      --argjson d "$(printf '%s' "$denies" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
      '{status: "unavailable", kind: $k, mode: $m.permission_mode, denies: $d,
        missing: [], source: null,
        hint: "the Codex runner starts in bypass mode (--dangerously-bypass-approvals-and-sandbox) unless explicit args override it, and has no command-pattern deny list or --disallowedTools equivalent; only the charter bounds the apply"}'
    return 0
  fi

  if [ "$kind" != "opencode" ] && [ "$kind" != "acp" ]; then
    jq -nc --arg k "$kind" --argjson m "$mode_json" \
      --argjson d "$(printf '%s' "$denies" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
      '{status: "unavailable", kind: $k, mode: $m.permission_mode, denies: $d,
        missing: [], source: null,
        hint: "no generic way to verify the deny list for this runner kind"}'
    return 0
  fi

  local perms missing="" pattern boundary
  # A caller that already probed the effective rules passes them in, so the
  # agent CLI is asked only once per command.
  if [ -z "$effective" ]; then
    effective="$(opencode_effective_permissions "$dir")"
  fi
  perms="$(printf '%s' "$effective" | jq -c '.permissions // empty' 2>/dev/null || true)"
  if [ -z "$perms" ] || [ "$perms" = "null" ] || [ "$perms" = "empty" ]; then
    jq -nc --arg k "$kind" --argjson m "$mode_json" \
      --argjson d "$(printf '%s' "$denies" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
      --arg e "$(printf '%s' "$effective" | jq -r '.error // "no effective rules"')" \
      '{status: "unavailable", kind: $k, mode: $m.permission_mode, denies: $d,
        missing: [], source: null,
        hint: ("the effective OpenCode rules could not be read: " + $e)}'
    return 0
  fi
  # A broad allow rule is the real boundary: the ACP policy only sees requests
  # OpenCode actually sends. Name it instead of presenting the deny list as
  # enforcement.
  boundary="$(printf '%s' "$perms" | jq -r '
    ([ .[]? | select(type == "object")
       | select(((.effect // "") | tostring | ascii_downcase) == "allow")
       | select((((.action // "*") | tostring | ascii_downcase) as $a
                 | $a == "*" or $a == ""))
       | select((((.resource // "*") | tostring) as $r
                 | $r == "*" or $r == "**" or $r == "")) ] | length) > 0
    | if . then "broad allow" else "effective rules" end')"
  while IFS= read -r pattern; do
    [ -n "$pattern" ] || continue
    if ! policy_opencode_denied "$perms" "$pattern"; then
      missing="$missing$pattern
"
    fi
  done <<EOF
$denies
EOF
  if [ -z "$missing" ]; then
    jq -nc --arg k "$kind" --argjson m "$mode_json" \
      --argjson d "$(printf '%s' "$denies" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
      --arg s "$(printf '%s' "$effective" | jq -r '.source // ""')" --arg b "$boundary" \
      '{status: "verified", kind: $k, mode: $m.permission_mode, denies: $d,
        missing: [], source: $s, boundary: $b,
        hint: "the effective OpenCode rules deny every pattern"}'
  else
    jq -nc --arg k "$kind" --argjson m "$mode_json" \
      --argjson d "$(printf '%s' "$denies" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
      --argjson miss "$(printf '%s' "$missing" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
      --arg s "$(printf '%s' "$effective" | jq -r '.source // ""')" --arg b "$boundary" \
      '{status: "missing", kind: $k, mode: $m.permission_mode, denies: $d,
        missing: $miss, source: $s, boundary: $b,
        hint: ("the effective OpenCode rules (" + $b + ") do not deny every pattern; add a deny rule for each missing pattern to the OpenCode config")}'
  fi
}

# policy_opencode_denied <permissions-json> <pattern> -- 0 when a deny rule of
# the effective OpenCode V2 rules covers every command matching <pattern>.
policy_opencode_denied() {
  local perms="$1" pattern="$2" rule
  while IFS= read -r rule; do
    [ -n "$rule" ] || continue
    policy_rule_covers "$rule" "$pattern" && return 0
  done < <(printf '%s' "$perms" | jq -r '
    .[]? | select(type == "object")
    | select(((.effect // "") | ascii_downcase) == "deny")
    | select(((.action // "") | ascii_downcase) | test("^(shell|bash|command|\\*)"))
    | (.resource // "*")')
  return 1
}

# boss_agents -- compact '.agents' array from 'herdr agent list', or '[]' when
# Herdr is unavailable. Tolerant on purpose: callers use it only for liveness.
boss_agents() {
  local out
  out="$(herdr agent list 2>/dev/null || true)"
  printf '%s' "$out" | jq -c '.result.agents // .agents // []' 2>/dev/null || printf '[]'
}

# boss_agent_alive_name <agents-json> <name> -- 0 when an agent has that name
boss_agent_alive_name() {
  printf '%s' "$1" | jq -e --arg n "$2" \
    'map(select(type == "object" and .name == $n)) | length > 0' >/dev/null 2>&1
}

# boss_agent_alive_pane <agents-json> <pane-id> -- 0 when an agent sits on that pane
boss_agent_alive_pane() {
  printf '%s' "$1" | jq -e --arg p "$2" \
    'map(select(type == "object" and .pane_id == $p)) | length > 0' >/dev/null 2>&1
}

# boss_agent_name_on_pane <agents-json> <pane-id> -- the real Herdr name of the
# agent on that pane, or empty when no agent sits there or it carries no name.
# A pane can lose its name while still hosting the agent, so the pane id is the
# only stable handle then.
boss_agent_name_on_pane() {
  printf '%s' "$1" | jq -r --arg p "$2" \
    'map(select(type == "object" and .pane_id == $p)) | .[0].name // empty' 2>/dev/null || true
}

# boss_agent_meta <agents-json> <name-or-pane> -- compact agent object
# {name,pane_id,workspace_id,cwd} for that name or pane, or empty.
boss_agent_meta() {
  printf '%s' "$1" | jq -c --arg t "$2" \
    'map(select(type == "object" and (.name == $t or .pane_id == $t))) | .[0] // empty' \
    2>/dev/null || true
}

# boss_panes -- compact '.panes' array from 'herdr pane list', or '[]' when
# Herdr is unavailable. Tolerant on purpose: callers use it for identity data.
boss_panes() {
  local out
  out="$(herdr pane list 2>/dev/null || true)"
  printf '%s' "$out" | jq -c '.result.panes // .panes // []' 2>/dev/null || printf '[]'
}

# boss_pane_meta <panes-json> <pane-id> -- the pane object, or empty
boss_pane_meta() {
  printf '%s' "$1" | jq -c --arg p "$2" \
    'map(select(type == "object" and .pane_id == $p)) | .[0] // empty' 2>/dev/null || true
}

# boss_cwd_related <a> <b> -- 0 when the paths are equal or one contains the other.
# Both sides are resolved first: a pane reports the directory as it was opened
# (often through a symlink - macOS has /tmp and /var as links), while the calling
# process sees the physical path via 'pwd -P'. Comparing the raw strings would
# report a caller identity mismatch for the same directory.
boss_cwd_related() {
  local a="${1:-}" b="${2:-}"
  [ -n "$a" ] && [ -n "$b" ] || return 1
  a="$(canonical_path "$a")"
  b="$(canonical_path "$b")"
  [ "$a" = "$b" ] && return 0
  case "$a/" in "$b"/*) return 0 ;; esac
  case "$b/" in "$a"/*) return 0 ;; esac
  return 1
}

# boss_pane_process_pids <pane-id> -- shell and foreground pids Herdr reports
# for a pane, one per line. The real Herdr response nests them under
# result.process_info (shell_pid and foreground_processes[].pid); older or
# stubbed responses use flat result fields. A missing or failing process-info
# call yields nothing, so ancestry detection simply finds no match.
boss_pane_process_pids() {
  local pane="$1" out
  out="$(herdr pane process-info --pane "$pane" 2>/dev/null || true)"
  [ -n "$out" ] || return 0
  printf '%s' "$out" | jq -r '
    (.result.process_info // .result // .) as $r
    | [ $r.shell_pid?, $r.foreground_pid?,
        ($r.foreground_pids[]?),
        ($r.foreground_processes[]? | if type == "object" then .pid else . end),
        ($r.processes[]? | if type == "object" then .pid else . end),
        ($r.pids[]?) ]
    | map(select(. != null and . != "") | tostring) | unique | .[]' 2>/dev/null || true
}

# boss_caller_ancestry_pids -- $$ and its parents, one pid per line.
boss_caller_ancestry_pids() {
  local pid="$$" parent i=0
  while [ -n "$pid" ] && [ "$pid" != "0" ] && [ "$i" -lt 64 ]; do
    printf '%s\n' "$pid"
    parent="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
    [ -n "$parent" ] || break
    pid="$parent"
    i=$((i + 1))
  done
}

# boss_caller_session_id -- the calling agent session id, if one is exposed.
# Checks the known environment variables first, then the ancestor command line
# for --session-id/--resume. Prints nothing when no source is available.
boss_caller_session_id() {
  local var value pid cmd flag rest
  for var in CLAUDE_SESSION_ID CLAUDE_CODE_SESSION_ID OPENCODE_SESSION_ID \
             CODEX_THREAD_ID GEMINI_SESSION_ID HERDR_AGENT_SESSION_ID; do
    eval "value=\${$var:-}"
    [ -n "$value" ] && { printf '%s' "$value"; return 0; }
  done
  while IFS= read -r pid; do
    [ -n "$pid" ] || continue
    if [ -r "/proc/$pid/cmdline" ]; then
      cmd="$(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null || true)"
    else
      cmd="$(ps -o command= -p "$pid" 2>/dev/null || true)"
    fi
    for flag in --session-id --resume; do
      case "$cmd" in
        *"$flag="*)
          rest="${cmd#*$flag=}"
          value="${rest%% *}"
          [ -n "$value" ] && { printf '%s' "$value"; return 0; }
          ;;
        *"$flag "*)
          rest="${cmd#*$flag }"
          value="${rest%% *}"
          [ -n "$value" ] && { printf '%s' "$value"; return 0; }
          ;;
      esac
    done
  done <<<"$(boss_caller_ancestry_pids)"
  return 0
}

# boss_detect_caller_pane -- compact {pane_id,workspace_id,cwd,agent} of the
# Herdr pane whose shell or foreground process is an ancestor of $$, or empty.
# Only called on a mismatch, never on the correct fast path.
boss_detect_caller_pane() {
  local panes ancestry pane pids hit agents ameta
  panes="$(boss_panes)"
  ancestry="$(boss_caller_ancestry_pids)"
  [ -n "$ancestry" ] || return 0
  while IFS= read -r pane; do
    [ -n "$pane" ] || continue
    pids="$(boss_pane_process_pids "$pane")"
    [ -n "$pids" ] || continue
    hit="$(printf '%s\n%s\n' "$ancestry" "$pids" | sort | uniq -d | sed -n '1p')"
    [ -n "$hit" ] || continue
    agents="$(boss_agents)"
    ameta="$(boss_agent_meta "$agents" "$pane")"
    [ -n "$ameta" ] || ameta="null"
    printf '%s' "$panes" | jq -c --arg p "$pane" --argjson a "$ameta" \
      'map(select(type == "object" and .pane_id == $p)) | .[0]
       | {pane_id: (.pane_id // $p), workspace_id: (.workspace_id // $a.workspace_id // null),
          cwd: ((.foreground_cwd // .cwd) // $a.cwd // null),
          agent: (if $a == null then null else ($a.name // null) end)}'
    return 0
  done < <(printf '%s' "$panes" | jq -r '.[] | select(type == "object") | .pane_id // empty' 2>/dev/null)
}

# boss_caller_identity_json [<as-pane-or-agent>] -- resolve the caller identity
# without dying. Prints {status, code, message, pane_id, workspace_id, cwd,
# agent, source, env_mismatch, detected_pane}. status is ok, mismatch, missing,
# invalid_override or not_in_herdr. An explicit --as target skips the workspace
# and cwd checks: an intentional cross-workspace caller is allowed.
boss_caller_identity_json() {
  local as_target="${1:-}" caller_cwd panes agents env_pane env_ws source
  local pane_json pane_id workspace_id cwd agent="" status message detected="null"
  local caller_session="" pane_session="" session_match="null" mismatch_code="caller_pane_mismatch"
  caller_cwd="$(pwd -P 2>/dev/null || pwd)"

  if [ "${HERDR_ENV:-}" != "1" ]; then
    jq -nc --arg m "boss write commands require a Herdr pane (HERDR_ENV is not set); run them inside Herdr" \
      '{status: "not_in_herdr", code: "not_in_herdr", message: $m,
        pane_id: null, workspace_id: null, cwd: null, agent: null,
        source: "env", env_mismatch: false, detected_pane: null}'
    return 0
  fi

  panes="$(boss_panes)"
  agents="$(boss_agents)"

  if [ -n "$as_target" ]; then
    source="as"
    pane_json="$(boss_pane_meta "$panes" "$as_target")"
    if [ -z "$pane_json" ] || [ "$pane_json" = "null" ]; then
      local ameta ameta_pane
      ameta="$(boss_agent_meta "$agents" "$as_target")"
      ameta_pane="$(printf '%s' "$ameta" | jq -r '.pane_id // empty' 2>/dev/null || true)"
      [ -n "$ameta_pane" ] && pane_json="$(boss_pane_meta "$panes" "$ameta_pane")"
      if [ -z "$pane_json" ] || [ "$pane_json" = "null" ]; then
        # An agent may be listed without a pane entry; use its own fields.
        [ -n "$ameta" ] && pane_json="$ameta"
      fi
    fi
    if [ -z "$pane_json" ] || [ "$pane_json" = "null" ]; then
      jq -nc --arg t "$as_target" \
        --arg m "--as '$as_target' names no living Herdr pane or agent" \
        '{status: "invalid_override", code: "invalid_override", message: $m,
          pane_id: null, workspace_id: null, cwd: null, agent: null,
          source: "as", env_mismatch: false, detected_pane: null}'
      return 0
    fi
    pane_id="$(printf '%s' "$pane_json" | jq -r '.pane_id // empty')"
    workspace_id="$(printf '%s' "$pane_json" | jq -r '.workspace_id // empty')"
    cwd="$(printf '%s' "$pane_json" | jq -r '.foreground_cwd // .cwd // empty')"
    agent="$(printf '%s' "$pane_json" | jq -r '.name // empty')"
    [ -n "$agent" ] || agent="$(printf '%s' "$agents" | jq -r --arg p "$pane_id" \
      'map(select(type == "object" and .pane_id == $p)) | .[0].name // empty' 2>/dev/null || true)"
    jq -nc --arg p "$pane_id" --arg w "$workspace_id" --arg c "$cwd" --arg a "$agent" \
      --arg src "$source" \
      '{status: "ok", code: null, message: null,
        pane_id: (if $p == "" then null else $p end),
        workspace_id: (if $w == "" then null else $w end),
        cwd: (if $c == "" then null else $c end),
        agent: (if $a == "" then null else $a end),
        source: $src, env_mismatch: false, detected_pane: null,
        session_id: null, pane_session_id: null, session_match: null}'
    return 0
  fi

  source="env"
  env_pane="${HERDR_PANE_ID:-}"
  env_ws="${HERDR_WORKSPACE_ID:-}"
  if [ -z "$env_pane" ]; then
    jq -nc --arg m "HERDR_PANE_ID is not set; cannot verify the caller identity" \
      '{status: "missing", code: "caller_pane_missing", message: $m,
        pane_id: null, workspace_id: null, cwd: null, agent: null,
        source: "env", env_mismatch: false, detected_pane: null}'
    return 0
  fi
  if [ -z "$env_ws" ]; then
    jq -nc --arg p "$env_pane" \
      --arg m "HERDR_PANE_ID '$env_pane' is set but HERDR_WORKSPACE_ID is empty; a pane id alone is not a verified caller identity" \
      '{status: "missing", code: "caller_pane_missing", message: $m,
        pane_id: null, workspace_id: null, cwd: null, agent: null,
        source: "env", env_mismatch: false, detected_pane: null}'
    return 0
  fi
  pane_json="$(boss_pane_meta "$panes" "$env_pane")"
  if [ -z "$pane_json" ] || [ "$pane_json" = "null" ]; then
    jq -nc --arg p "$env_pane" \
      --arg m "HERDR_PANE_ID '$env_pane' names no living Herdr pane; pass --as <pane|agent> or start the session in the right pane" \
      '{status: "missing", code: "caller_pane_missing", message: $m,
        pane_id: null, workspace_id: null, cwd: null, agent: null,
        source: "env", env_mismatch: false, detected_pane: null}'
    return 0
  fi
  pane_id="$env_pane"
  workspace_id="$(printf '%s' "$pane_json" | jq -r '.workspace_id // empty')"
  cwd="$(printf '%s' "$pane_json" | jq -r '.foreground_cwd // .cwd // empty')"
  agent="$(printf '%s' "$agents" | jq -r --arg p "$pane_id" \
    'map(select(type == "object" and .pane_id == $p)) | .[0].name // empty' 2>/dev/null || true)"

  status="ok"
  message=""
  if [ -n "$env_ws" ] && [ "$workspace_id" != "$env_ws" ]; then
    status="mismatch"
    message="caller identity mismatch: environment pane $pane_id is in workspace ${workspace_id:-unknown} but HERDR_WORKSPACE_ID is $env_ws"
  elif ! boss_cwd_related "$cwd" "$caller_cwd"; then
    status="mismatch"
    message="caller identity mismatch: environment pane $pane_id has cwd ${cwd:-unknown} but the calling process runs in $caller_cwd"
  else
    pane_session="$(printf '%s' "$agents" | jq -r --arg p "$pane_id" \
      'map(select(type == "object" and .pane_id == $p)) | .[0].agent_session.value // empty' 2>/dev/null || true)"
    caller_session="$(boss_caller_session_id)"
    if [ -n "$caller_session" ] && [ -n "$pane_session" ]; then
      if [ "$caller_session" = "$pane_session" ]; then
        session_match=true
      else
        session_match=false
        status="mismatch"
        mismatch_code="caller_session_mismatch"
        message="caller session mismatch: this process is session $caller_session but pane $pane_id hosts session $pane_session"
      fi
    fi
  fi

  if [ "$status" = "mismatch" ]; then
    detected="$(boss_detect_caller_pane)"
    [ -n "$detected" ] || detected="null"
    if [ "$detected" != "null" ]; then
      message="$message; likely calling pane: $(printf '%s' "$detected" | jq -r '"\(.pane_id) in workspace \(.workspace_id // "unknown") (cwd \(.cwd // "unknown"))"')"
    else
      message="$message; process ancestry matched no Herdr pane, so the caller identity is unverified"
    fi
    message="$message. Pass --as <pane|agent> or run 'boss retarget <change>' from the right pane"
  fi

  jq -nc --arg status "$status" --arg m "$message" \
    --arg p "$pane_id" --arg w "$workspace_id" --arg c "$cwd" --arg a "$agent" \
    --arg cs "$caller_session" --arg ps "$pane_session" --argjson sm "$session_match" \
    --arg mc "$mismatch_code" --argjson detected "$detected" \
    '{status: $status,
      code: (if $status == "ok" then null elif $status == "mismatch" then $mc else "caller_pane_missing" end),
      message: (if $m == "" then null else $m end),
      pane_id: (if $p == "" then null else $p end),
      workspace_id: (if $w == "" then null else $w end),
      cwd: (if $c == "" then null else $c end),
      agent: (if $a == "" then null else $a end),
      source: "env", env_mismatch: ($status == "mismatch"), detected_pane: $detected,
      session_id: (if $cs == "" then null else $cs end),
      pane_session_id: (if $ps == "" then null else $ps end),
      session_match: $sm}'
}

# boss_caller_identity [<as-pane-or-agent>] -- the verified caller identity as
# compact JSON, or a JSON error on stderr (exit 1). Fail-closed: a stale
# environment never falls back to the detected pane without an explicit --as.
boss_caller_identity() {
  local resp status
  resp="$(boss_caller_identity_json "${1:-}")" || exit 1
  status="$(printf '%s' "$resp" | jq -r '.status')"
  case "$status" in
    ok) printf '%s\n' "$resp" ;;
    mismatch) die_json "caller_pane_mismatch" "$(printf '%s' "$resp" | jq -r '.message')" ;;
    missing) die_json "caller_pane_missing" "$(printf '%s' "$resp" | jq -r '.message')" ;;
    invalid_override) die_json "invalid_override" "$(printf '%s' "$resp" | jq -r '.message')" ;;
    not_in_herdr) die_json "not_in_herdr" "$(printf '%s' "$resp" | jq -r '.message')" ;;
    *) die_json "caller_pane_mismatch" "$(printf '%s' "$resp" | jq -r '.message // "caller identity is unverified"')" ;;
  esac
}

# boss_use_caller [<as-pane-or-agent>] -- resolve and export the caller in the
# BOSS_CALLER_* globals used by ensure_boss_claim and dispatch_change. Dies
# with the resolver error, before any claim or state write.
boss_use_caller() {
  local resp
  resp="$(boss_caller_identity "${1:-}")" || exit 1
  BOSS_CALLER_PANE="$(printf '%s' "$resp" | jq -r '.pane_id // empty')"
  BOSS_CALLER_WORKSPACE="$(printf '%s' "$resp" | jq -r '.workspace_id // empty')"
  BOSS_CALLER_CWD="$(printf '%s' "$resp" | jq -r '.cwd // empty')"
  BOSS_CALLER_AGENT="$(printf '%s' "$resp" | jq -r '.agent // empty')"
  BOSS_CALLER_SOURCE="$(printf '%s' "$resp" | jq -r '.source // "env"')"
}

# boss_target_meta <name-or-pane> -- compact {name,pane_id,workspace_id,cwd} of
# a wake target from the current agent list, or an object with the target name
# and nulls when Herdr no longer knows it.
boss_target_meta() {
  local target="$1" meta
  meta="$(boss_agent_meta "$(boss_agents)" "$target")"
  if [ -n "$meta" ]; then
    printf '%s' "$meta" | jq -c '{name: (if (.name // "") == "" then null else .name end),
      pane_id: (.pane_id // null), workspace_id: (.workspace_id // null), cwd: (.cwd // null)}'
  else
    jq -nc --arg t "$target" '{name: $t, pane_id: null, workspace_id: null, cwd: null}'
  fi
}

# boss_write_registry <file> <workspace-id> <pane-id> <agent> -- write the entry
boss_write_registry() {
  local file="$1" workspace_id="$2" pane_id="$3" agent="$4"
  mkdir -p "$BOSS_BOSSES_DIR" || die_json "state_write" "cannot create boss registry dir $BOSS_BOSSES_DIR"
  jq -n --arg w "$workspace_id" --arg p "$pane_id" --arg a "$agent" --arg t "$(now_iso)" \
    '{workspace_id: $w, pane_id: $p, agent: $a, claimed_at: $t}' >"$file" \
    || die_json "state_write" "cannot write boss registry $file"
}

# boss_registered_pane_ids -- pane ids of every registered boss, one per line
boss_registered_pane_ids() {
  local f
  [ -d "$BOSS_BOSSES_DIR" ] || return 0
  for f in "$BOSS_BOSSES_DIR"/*.json; do
    [ -f "$f" ] || continue
    jq -r '.pane_id // empty' "$f" 2>/dev/null || true
  done
}

# boss_agent_name <workspace-id> -- registered agent of the workspace's boss, or empty
boss_agent_name() {
  local reg
  [ -n "${1:-}" ] || return 0
  reg="$(boss_registry_file_for "$1")"
  [ -f "$reg" ] || return 0
  jq -r '.agent // empty' "$reg" 2>/dev/null || true
}

# boss_workspace_boss_pane <workspace-id> -- pane id of the workspace's living
# boss, or empty (no entry, no pane, or the pane is gone).
boss_workspace_boss_pane() {
  local workspace_id="${1:-}" reg reg_pane
  [ -n "$workspace_id" ] || return 0
  reg="$(boss_registry_file_for "$workspace_id")"
  [ -f "$reg" ] || return 0
  reg_pane="$(jq -r '.pane_id // empty' "$reg" 2>/dev/null || true)"
  [ -n "$reg_pane" ] || return 0
  if boss_agent_alive_pane "$(boss_agents)" "$reg_pane"; then
    printf '%s' "$reg_pane"
  fi
}

# boss_guard_foreign_name <agents-json> <pane-id> <requested-name> [<force>] --
# refuse to rename a pane that already carries a different living boss name
# registered in bosses/*.json. The explicit 'boss claim --force' is the only
# caller that passes force=1; auto-claiming commands never do. Dies with
# boss_exists before any rename or registry write.
boss_guard_foreign_name() {
  local agents="$1" pane_id="$2" name="$3" force="${4:-0}"
  local current f entry_agent entry_pane entry_ws
  [ "$force" = "1" ] && return 0
  current="$(boss_agent_name_on_pane "$agents" "$pane_id")"
  [ -n "$current" ] && [ "$current" != "$name" ] || return 0
  [ -d "$BOSS_BOSSES_DIR" ] || return 0
  for f in "$BOSS_BOSSES_DIR"/*.json; do
    [ -f "$f" ] || continue
    entry_agent="$(jq -r '.agent // empty' "$f" 2>/dev/null || true)"
    [ "$entry_agent" = "$current" ] || continue
    entry_pane="$(jq -r '.pane_id // empty' "$f" 2>/dev/null || true)"
    [ -n "$entry_pane" ] || continue
    if boss_agent_alive_pane "$agents" "$entry_pane"; then
      entry_ws="$(jq -r '.workspace_id // "unknown"' "$f" 2>/dev/null || true)"
      die_json "boss_exists" "pane $pane_id already carries the living boss name '$current' (registered for workspace ${entry_ws:-unknown} on pane $entry_pane); refusing to rename it to '$name' (pass --force to override)"
    fi
  done
  return 0
}

# boss_claim_pane <workspace-id> <pane-id> [<name>] [<force>] -- register an
# existing pane as the boss of its workspace, keeping one registry entry per
# workspace and following the same rules as 'boss claim'. Prints the claim JSON
# (status claimed/already_claimed/renamed). Dies with boss_exists when another
# living pane owns the workspace or the derived name, or when the pane already
# carries a different registered living boss name and force is not set. Used by
# 'boss claim' (caller pane) and 'boss session' (the newly created pane).
boss_claim_pane() {
  local workspace_id="${1:-}" pane_id="${2:-}" name="${3:-}" force="${4:-0}"
  [ -n "$pane_id" ] || die_json "not_in_herdr" "cannot claim the boss role without a pane id"
  [ -n "$workspace_id" ] || die_json "not_in_herdr" "cannot claim the boss role without a workspace id"

  local reg
  reg="$(boss_registry_file_for "$workspace_id")"

  if [ -z "$name" ]; then
    name="$(boss_name_for "$workspace_id")"
  else
    name="$(normalize_name "$name")"
    [ -n "$name" ] || usage_error "--name must contain a usable name (letters, digits, - or _)"
  fi

  local agents current reg_pane reg_agent status
  agents="$(boss_agents)"
  current="$(boss_agent_name_on_pane "$agents" "$pane_id")"
  boss_guard_foreign_name "$agents" "$pane_id" "$name" "$force"

  if [ -f "$reg" ]; then
    reg_pane="$(jq -r '.pane_id // empty' "$reg" 2>/dev/null || true)"
    reg_agent="$(jq -r '.agent // empty' "$reg" 2>/dev/null || true)"
    if [ -n "$reg_pane" ]; then
      if [ "$reg_pane" = "$pane_id" ]; then
        # The registry compares wishes; the pane's real name is the reality.
        # Heal a lost or renamed pane so the wake path works again, and report
        # a real change as 'renamed' rather than 'already_claimed'.
        if [ "$current" = "$name" ] && [ "$reg_agent" = "$name" ]; then
          printf '%s\n' "$(jq -n --arg w "$workspace_id" --arg p "$pane_id" --arg a "$reg_agent" \
            '{workspace_id: $w, pane_id: $p, agent: $a, status: "already_claimed"}')"
          return 0
        fi
        if [ "$current" != "$name" ]; then
          herdr_json agent rename "$pane_id" "$name" >/dev/null || exit 1
        fi
        boss_write_registry "$reg" "$workspace_id" "$pane_id" "$name"
        printf '%s\n' "$(jq -n --arg w "$workspace_id" --arg p "$pane_id" --arg a "$name" \
          '{workspace_id: $w, pane_id: $p, agent: $a, status: "renamed"}')"
        return 0
      fi
      if boss_agent_alive_pane "$agents" "$reg_pane"; then
        die_json "boss_exists" "workspace $workspace_id already has a boss on pane $reg_pane (agent ${reg_agent:-unknown})"
      fi
    fi
  fi

  local owner
  owner="$(printf '%s' "$agents" | jq -r --arg n "$name" \
    'map(select(type == "object" and .name == $n)) | .[0].pane_id // empty')"
  if [ -n "$owner" ] && [ "$owner" != "$pane_id" ]; then
    die_json "boss_exists" "agent '$name' already belongs to pane $owner; choose another name with --name"
  fi

  if [ -n "$current" ] && [ "$current" != "$name" ]; then
    status="renamed"
    herdr_json agent rename "$pane_id" "$name" >/dev/null || exit 1
  else
    status="claimed"
  fi
  boss_write_registry "$reg" "$workspace_id" "$pane_id" "$name"
  log "claimed boss of workspace $workspace_id as agent '$name' (pane $pane_id, $status)"
  printf '%s\n' "$(jq -n --arg w "$workspace_id" --arg p "$pane_id" --arg a "$name" --arg s "$status" \
    '{workspace_id: $w, pane_id: $p, agent: $a, status: $s}')"
}

# boss_wake_plan <state-file> -- ordered wake candidates and the candidates
# that were filtered, as compact JSON:
#   {candidates: [{target, source, pane, workspace, status:"ok"}],
#    skipped:    [{target, source, pane, workspace, reason}],
#    next: <first candidate or null>}
# Order: dispatcher -> workspace boss -> global BOSS_AGENT_NAME. The dispatcher
# is used only when it is alive and either in the apply's workspace or marked
# boss_cross_workspace; a missing flag means false, so an old cross-workspace
# state is skipped. It is also skipped as cross_project when its recorded
# boss_cwd is unrelated to the apply project and boss_cross_project is not set.
# The workspace registry pane must still be in its workspace; when its cwd is
# known it gets the same project check. A legacy state without boss_cwd keeps
# the workspace-only rule.
boss_wake_plan() {
  local state_file="$1" agents ws project state_boss state_pane boss_ws cross
  local state_cwd cross_project
  local reg reg_pane reg_ws target target_pane target_ws target_cwd meta reason
  local -a c_target=() c_source=() c_pane=() c_ws=()
  local -a s_target=() s_source=() s_pane=() s_ws=() s_reason=()
  local candidates_json="[]" skipped_json="[]" i

  agents="$(boss_agents)"
  ws="$(jq -r '.workspace_id // empty' "$state_file" 2>/dev/null || true)"
  project="$(jq -r '.project // empty' "$state_file" 2>/dev/null || true)"
  state_boss="$(jq -r '.boss // empty' "$state_file" 2>/dev/null || true)"
  state_pane="$(jq -r '.boss_pane // empty' "$state_file" 2>/dev/null || true)"
  boss_ws="$(jq -r '.boss_workspace // empty' "$state_file" 2>/dev/null || true)"
  state_cwd="$(jq -r '.boss_cwd // empty' "$state_file" 2>/dev/null || true)"
  cross="$(jq -r 'if (.boss_cross_workspace // false) == true then "true" else "false" end' \
    "$state_file" 2>/dev/null || printf 'false')"
  cross_project="$(jq -r 'if (.boss_cross_project // false) == true then "true" else "false" end' \
    "$state_file" 2>/dev/null || printf 'false')"

  # Stage 1: the boss that dispatched the apply. Prefer its name; fall back to
  # the pane id recorded at dispatch when the name was lost.
  target=""
  target_pane=""
  meta=""
  if [ -n "$state_boss" ] && boss_agent_alive_name "$agents" "$state_boss"; then
    target="$state_boss"
    meta="$(boss_agent_meta "$agents" "$state_boss")"
  elif [ -n "$state_pane" ] && boss_agent_alive_pane "$agents" "$state_pane"; then
    meta="$(boss_agent_meta "$agents" "$state_pane")"
    target="$(printf '%s' "$meta" | jq -r '.name // empty' 2>/dev/null || true)"
    [ -n "$target" ] || target="$state_pane"
  fi
  if [ -n "$target" ]; then
    target_pane="$(printf '%s' "$meta" | jq -r '.pane_id // empty' 2>/dev/null || true)"
    [ -n "$target_pane" ] || target_pane="$state_pane"
    target_ws="$(printf '%s' "$meta" | jq -r '.workspace_id // empty' 2>/dev/null || true)"
    [ -n "$target_ws" ] || target_ws="$boss_ws"
    reason=""
    if [ "$cross" = "true" ]; then
      :
    elif [ -n "$ws" ] && [ "$target_ws" = "$ws" ]; then
      :
    elif [ -z "$ws" ] && [ -z "$target_ws" ]; then
      # Without any workspace to compare against there is no unsafe claim.
      :
    else
      reason="cross_workspace"
    fi
    # Only the recorded boss_cwd is used here, so a legacy state without it
    # keeps the workspace-only rule even when Herdr reports a current cwd.
    if [ -z "$reason" ] && [ "$cross_project" != "true" ] \
       && [ -n "$state_cwd" ] && [ -n "$project" ] \
       && ! boss_cwd_related "$state_cwd" "$project"; then
      reason="cross_project"
    fi
    if [ -z "$reason" ]; then
      c_target+=("$target"); c_source+=("dispatcher"); c_pane+=("$target_pane"); c_ws+=("$target_ws")
    else
      s_target+=("$target"); s_source+=("dispatcher"); s_pane+=("$target_pane")
      s_ws+=("$target_ws"); s_reason+=("$reason")
    fi
  elif [ -n "$state_boss" ] || [ -n "$state_pane" ]; then
    s_target+=("${state_boss:-$state_pane}"); s_source+=("dispatcher")
    s_pane+=("$state_pane"); s_ws+=("$boss_ws"); s_reason+=("dead")
  fi

  # Stage 2: the boss registered for the apply's workspace.
  if [ -n "$ws" ]; then
    reg="$(boss_registry_file_for "$ws")"
    if [ -f "$reg" ]; then
      reg_pane="$(jq -r '.pane_id // empty' "$reg" 2>/dev/null || true)"
      if [ -n "$reg_pane" ] && boss_agent_alive_pane "$agents" "$reg_pane"; then
        meta="$(boss_agent_meta "$agents" "$reg_pane")"
        target="$(printf '%s' "$meta" | jq -r '.name // empty' 2>/dev/null || true)"
        [ -n "$target" ] || target="$reg_pane"
        reg_ws="$(printf '%s' "$meta" | jq -r '.workspace_id // empty' 2>/dev/null || true)"
        target_cwd="$(printf '%s' "$meta" | jq -r '.cwd // empty' 2>/dev/null || true)"
        reason=""
        if [ "$reg_ws" != "$ws" ]; then
          reason="moved"
        elif [ "$cross_project" != "true" ] \
             && [ -n "$target_cwd" ] && [ -n "$project" ] \
             && ! boss_cwd_related "$target_cwd" "$project"; then
          reason="cross_project"
        fi
        if [ -z "$reason" ]; then
          c_target+=("$target"); c_source+=("workspace_boss"); c_pane+=("$reg_pane"); c_ws+=("$reg_ws")
        else
          s_target+=("$target"); s_source+=("workspace_boss"); s_pane+=("$reg_pane")
          s_ws+=("$reg_ws"); s_reason+=("$reason")
        fi
      fi
    fi
  fi

  # Stage 3: the global boss agent.
  if [ -n "${BOSS_AGENT_NAME:-}" ] && boss_agent_alive_name "$agents" "$BOSS_AGENT_NAME"; then
    meta="$(boss_agent_meta "$agents" "$BOSS_AGENT_NAME")"
    target_pane="$(printf '%s' "$meta" | jq -r '.pane_id // empty' 2>/dev/null || true)"
    target_ws="$(printf '%s' "$meta" | jq -r '.workspace_id // empty' 2>/dev/null || true)"
    c_target+=("$BOSS_AGENT_NAME"); c_source+=("global"); c_pane+=("$target_pane"); c_ws+=("$target_ws")
  fi

  # Deduplicate the ordered candidates; a later duplicate is silent.
  i=0
  while [ "$i" -lt "${#c_target[@]}" ]; do
    local seen=0 j=0
    while [ "$j" -lt "$i" ]; do
      if [ "${c_target[$j]}" = "${c_target[$i]}" ]; then seen=1; break; fi
      j=$((j + 1))
    done
    if [ "$seen" -eq 0 ] && [ -n "${c_target[$i]}" ]; then
      candidates_json="$(printf '%s' "$candidates_json" | jq -c \
        --arg t "${c_target[$i]}" --arg s "${c_source[$i]}" \
        --arg p "${c_pane[$i]}" --arg w "${c_ws[$i]}" \
        '. + [{target: $t, source: $s,
               pane: (if $p == "" then null else $p end),
               workspace: (if $w == "" then null else $w end),
               status: "ok"}]')"
    fi
    i=$((i + 1))
  done

  i=0
  while [ "$i" -lt "${#s_target[@]}" ]; do
    skipped_json="$(printf '%s' "$skipped_json" | jq -c \
      --arg t "${s_target[$i]}" --arg s "${s_source[$i]}" \
      --arg p "${s_pane[$i]}" --arg w "${s_ws[$i]}" --arg r "${s_reason[$i]}" \
      '. + [{target: $t, source: $s,
             pane: (if $p == "" then null else $p end),
             workspace: (if $w == "" then null else $w end),
             reason: $r}]')"
    i=$((i + 1))
  done

  jq -nc --argjson candidates "$candidates_json" --argjson skipped "$skipped_json" \
    '{candidates: $candidates, skipped: $skipped, next: ($candidates[0] // null)}'
}

# boss_resolve_agent <state-file> -- ordered wake targets, one per line, from
# boss_wake_plan. Prints nothing when no safe boss is reachable.
boss_resolve_agent() {
  boss_wake_plan "$1" | jq -r '.candidates[].target'
}

# boss_wakeup_check <workspace-id> [<dispatcher-name>] [<recorded-boss-pane>]
# -- visible state of the wake path for a workspace's apply, as compact JSON:
# 'state' is one of ok/name_stale/not_reachable, 'boss' the registered name,
# 'boss_pane' the registered pane, 'boss_reachable' true when any candidate
# (workspace boss, dispatcher, global) is alive and 'boss_name_ok' false when
# the living boss pane no longer carries the registered name. The recorded
# boss pane is a fallback when the registry has no pane, and the registry may
# be found by dispatcher when a worktree apply passes its worktree workspace
# instead of the boss workspace. A missing workspace id, or an unreachable
# Herdr, makes no claim: state 'ok' and boss_reachable true, so a finished
# apply's review stays silent.
boss_wakeup_check() {
  local workspace_id="${1:-}" dispatcher="${2:-}" recorded_pane="${3:-}"
  local out agents reg reg_agent="" reg_pane="" real="" reachable=false name_ok=true state="ok"
  local meta pane_from_meta="" candidate

  out="$(herdr agent list 2>/dev/null || true)"
  if ! printf '%s' "$out" | jq -e '(.result.agents // .agents) | type == "array"' >/dev/null 2>&1; then
    jq -nc '{state: "ok", boss: null, boss_pane: null, boss_reachable: true, boss_name_ok: true}'
    return 0
  fi
  agents="$(printf '%s' "$out" | jq -c '.result.agents // .agents // []')"

  if [ -n "$workspace_id" ]; then
    reg="$(boss_registry_file_for "$workspace_id")"
    if [ ! -f "$reg" ] && [ -n "$dispatcher" ]; then
      for candidate in "$BOSS_BOSSES_DIR"/*.json; do
        [ -f "$candidate" ] || continue
        if [ "$(jq -r '.agent // empty' "$candidate" 2>/dev/null || true)" = "$dispatcher" ] \
           || [ "$(jq -r '.pane_id // empty' "$candidate" 2>/dev/null || true)" = "$dispatcher" ]; then
          reg="$candidate"
          break
        fi
      done
    fi
    if [ -f "$reg" ]; then
      reg_agent="$(jq -r '.agent // empty' "$reg" 2>/dev/null || true)"
      reg_pane="$(jq -r '.pane_id // empty' "$reg" 2>/dev/null || true)"
    fi
    if [ -z "$reg_pane" ] && [ -n "$recorded_pane" ]; then
      reg_pane="$recorded_pane"
      [ -n "$reg_agent" ] || reg_agent="$dispatcher"
    fi
    # Prefer the pane behind the registry entry: a nameless Explorer still
    # sits on the pane and can be reached there even when its Herdr name is
    # missing or lost. Fall back to the registered name only when the pane is
    # not known.
    if [ -n "$reg_pane" ] && boss_agent_alive_pane "$agents" "$reg_pane"; then
      reachable=true
      real="$(boss_agent_name_on_pane "$agents" "$reg_pane")"
      if [ -n "$reg_agent" ] && [ "$real" != "$reg_agent" ]; then
        name_ok=false
      elif [ -z "$reg_agent" ] && [ -n "$real" ]; then
        reg_agent="$real"
      fi
    elif [ -n "$reg_agent" ] && boss_agent_alive_name "$agents" "$reg_agent"; then
      meta="$(boss_agent_meta "$agents" "$reg_agent")"
      pane_from_meta="$(printf '%s' "$meta" | jq -r '.pane_id // empty' 2>/dev/null || true)"
      if [ -n "$pane_from_meta" ]; then
        reachable=true
        if [ -z "$reg_pane" ]; then reg_pane="$pane_from_meta"; fi
      fi
    fi
    # The fallback stages mirror boss_resolve_agent, so a reachable dispatcher
    # or global boss is not reported as a broken wake path.
    if [ "$reachable" != true ] && [ -n "$dispatcher" ] && boss_agent_alive_name "$agents" "$dispatcher"; then
      reachable=true
    fi
    if [ "$reachable" != true ] && [ -n "${BOSS_AGENT_NAME:-}" ] && boss_agent_alive_name "$agents" "$BOSS_AGENT_NAME"; then
      reachable=true
    fi
    if [ "$reachable" != true ]; then
      state="not_reachable"
    elif [ "$name_ok" != true ]; then
      state="name_stale"
    fi
  fi

  jq -nc --arg state "$state" --arg boss "$reg_agent" --arg pane "$reg_pane" \
    --argjson reachable "$reachable" --argjson name_ok "$name_ok" \
    '{state: $state, boss: (if $boss == "" then null else $boss end),
      boss_pane: (if $pane == "" then null else $pane end),
      boss_reachable: $reachable, boss_name_ok: $name_ok}'
}

# one_line <text> -- collapse newlines/tabs into single spaces, trim
one_line() {
  printf '%s' "$1" | tr '\n\r\t' '   ' | sed -e 's/  */ /g' -e 's/^ //' -e 's/ $//'
}

# lessons_read_active <file> -- the active lesson lines (each starting with
# '- ') under the '## Active' heading, one per line and in file order. A
# missing file or a missing '## Active' section yields nothing; a file that
# exists but cannot be read returns 1 so the caller can warn.
lessons_read_active() {
  local file="$1"
  [ -e "$file" ] || return 0
  [ -r "$file" ] || return 1
  awk '
    /^## Active[[:space:]]*$/ { active = 1; next }
    /^## / { active = 0 }
    active && /^- / { print }
  ' "$file" || return 1
  return 0
}

# lesson_append <file> <text> -- append <text> as an active lesson under
# '## Active' and as a dated entry under '## Log', creating the file and the
# sections as needed. The active list is never shortened or reordered. The
# write goes through mktemp + mv in the target directory, so a reader never
# sees a half-written file.
lesson_append() {
  local file="$1" text="$2" stamp tmp
  [ -n "$file" ] || return 1
  mkdir -p "$(dirname "$file")" || return 1
  stamp="$(now_iso)"
  tmp="$(mktemp "${file}.XXXXXX" 2>/dev/null)" || return 1
  if [ ! -f "$file" ]; then
    printf '## Active\n\n- %s\n\n## Log\n\n- %s %s\n' "$text" "$stamp" "$text" >"$tmp" || { rm -f "$tmp"; return 1; }
  else
    awk -v text="$text" -v stamp="$stamp" '
      BEGIN { active = 0; log_seen = 0; inserted = 0 }
      /^## Active[[:space:]]*$/ { active = 1 }
      /^## Log[[:space:]]*$/ {
        if (!inserted) {
          if (!active) printf "## Active\n\n"
          printf "- %s\n\n", text
          inserted = 1
        }
        log_seen = 1
        print
        next
      }
      { print }
      END {
        if (!inserted) {
          if (!active) printf "\n## Active\n"
          printf "\n- %s\n", text
        }
        if (!log_seen) printf "\n## Log\n"
        printf "\n- %s %s\n", stamp, text
      }
    ' "$file" >"$tmp" || { rm -f "$tmp"; return 1; }
  fi
  mv "$tmp" "$file" || { rm -f "$tmp"; return 1; }
  return 0
}

# journal_append <file> <text> [<tag>] -- append a dated entry to the project's
# journal under '## Log', creating the file and the section as needed. The
# entry is '- <iso> [<tag>] <text>'; an existing log is never reordered, the
# new entry goes last. The write goes through mktemp + mv, so a reader never
# sees a half-written file.
journal_append() {
  local file="$1" text="$2" tag="${3:-}" stamp tmp line
  [ -n "$file" ] || return 1
  mkdir -p "$(dirname "$file")" || return 1
  stamp="$(now_iso)"
  line="- $stamp"
  [ -n "$tag" ] && line="$line [$tag]"
  line="$line $text"
  tmp="$(mktemp "${file}.XXXXXX" 2>/dev/null)" || return 1
  if [ ! -f "$file" ]; then
    printf '## Log\n\n%s\n' "$line" >"$tmp" || { rm -f "$tmp"; return 1; }
  else
    awk -v line="$line" '
      BEGIN { log_seen = 0 }
      /^## Log[[:space:]]*$/ { log_seen = 1 }
      { print }
      END {
        if (!log_seen) printf "\n## Log\n"
        printf "\n%s\n", line
      }
    ' "$file" >"$tmp" || { rm -f "$tmp"; return 1; }
  fi
  mv "$tmp" "$file" || { rm -f "$tmp"; return 1; }
  return 0
}

# apply_test_prompt_block <project> <change> -- prompt text routing the apply's
# test runs through 'boss test' under the shared suite lock.
apply_test_prompt_block() {
  local project="$1" change="$2"
  printf "Run the project tests through 'boss test %s --project %s' instead of ./tests/run.sh or another raw test command; boss holds a shared suite lock around test runs. Run any other heavy work (builds, filtered tests) through 'boss run-locked -- <command>' so the whole host is serialized under the same lock; never start a raw suite or build outside these commands. The lock is on by default; a fast server can switch it off with [tests] suite_lock = false or BOSS_SUITE_LOCK=off. Run tests synchronously and do not leave background test processes behind; stop any test process before ending the turn." "$change" "$project"
}

# compose_apply_prompt <apply-cmd> <note> <lessons> <external> <commit> <yield>
# [<test-block>] -- the text sent to the apply agent: command, note, lessons,
# external-verification instructions, commit policy, test instruction, then
# the yield. The yield ends the prompt on purpose.
compose_apply_prompt() {
  local out="$1"
  [ -n "${2:-}" ] && out="$out $2"
  [ -n "${3:-}" ] && out="$out $3"
  [ -n "${4:-}" ] && out="$out $4"
  [ -n "${5:-}" ] && out="$out $5"
  [ -n "${7:-}" ] && out="$out $7"
  [ -n "${6:-}" ] && out="$out $6"
  printf '%s' "$out"
}

# write_state_field <state-file> <key> <string-value> -- atomic update
write_state_field() {
  local f="$1" k="$2" v="$3" t lock rc=0 acquired=0
  # Read-modify-write of a JSON document: the waiter, retrigger, finish and
  # park all update the same file, so the update is serialized. A lock that
  # cannot be had within the timeout is not fatal - the write proceeds, and the
  # last writer still leaves a complete document because of the atomic rename.
  lock="$(state_lock "$f")"
  if lock_acquire "$lock"; then acquired=1; else log "warning: state lock busy for $f; writing without it"; fi
  t="$(mktemp)"
  if jq --arg k "$k" --arg v "$v" '.[$k] = $v' "$f" >"$t" 2>/dev/null; then
    mv "$t" "$f"
  else
    rm -f "$t"
    rc=1
  fi
  [ "$acquired" -eq 1 ] && lock_release "$lock"
  return "$rc"
}

# state_file_for <project-path> <change> -- path of the state file for an apply
state_file_for() {
  local project="$1" change="$2" hash
  hash="$(sha1_hex "$project")"
  printf '%s/%s-%s.json\n' "$BOSS_APPLIES_DIR" "$hash" "$(normalize_name "$change")"
}

# events_file_for <project-path> <change> -- append-only event log for the
# applies of this change in this project (same keying as state_file_for).
events_file_for() {
  local project="$1" change="$2" hash
  hash="$(sha1_hex "$project")"
  printf '%s/%s-%s.events.jsonl\n' "$BOSS_CYCLES_DIR" "$hash" "$(normalize_name "$change")"
}

# --- ACP transport paths --------------------------------------------------
# One supervisor owns one apply, so all of its side files are keyed by the
# state file path. The socket lives in its own directory and uses a SHA1, not
# the change name: a Unix socket path is limited to roughly 100 characters.
acp_socket_for() {
  local hash path
  hash="$(sha1_hex "acp:$1")"
  path="$BOSS_STATE_DIR/acp/$hash.sock"
  # BSD/macOS sun_path is about 104 bytes. A long state root (a CI TMPDIR)
  # would exceed it; fall back to the short /tmp path. The socket is 0600.
  if [ "${#path}" -gt 90 ]; then
    path="/tmp/boss-acp-$hash.sock"
  fi
  printf '%s\n' "$path"
}

# acp_transcript_for <state-file> -- the JSONL transcript of the apply.
acp_transcript_for() {
  printf '%s/transcripts/%s.jsonl\n' "$BOSS_STATE_DIR" "$(sha1_hex "transcript:$1")"
}

# acp_heartbeat_for <state-file> -- the supervisor heartbeat file.
acp_heartbeat_for() {
  printf '%s/acp/%s.heartbeat\n' "$BOSS_STATE_DIR" "$(sha1_hex "heartbeat:$1")"
}

# runner_start_of <runner-json> -- the runner's transport: herdr (default) or
# acp. Kept in the library because the waiter and doctor also read it.
runner_start_of() {
  printf '%s' "$1" | jq -r '.start // "herdr"' 2>/dev/null || printf 'herdr\n'
}

# runner_is_opencode_acp <runner-json> -- 0 when the runner is an ACP runner
# whose command starts OpenCode ('opencode acp'). Such a runner has no session
# modes and must use the global OpenCode configuration.
runner_is_opencode_acp() {
  local start command
  start="$(runner_start_of "$1")"
  [ "$start" = "acp" ] || return 1
  command="$(printf '%s' "$1" | jq -r '.command // empty' 2>/dev/null)"
  command="${command%% *}"
  command="${command##*/}"
  [ "$command" = "opencode" ]
}

# runner_is_isolated <runner-json> -- true when the runner asks for a per-apply
# profile. No profile builder exists any more; such a runner is rejected.
runner_is_isolated() {
  printf '%s' "$1" | jq -r 'if type == "object" and has("isolate") then (.isolate != false) else false end' 2>/dev/null \
    || printf 'false\n'
}

# boss_acp_py -- path of the ACP supervisor library. In a checkout it sits in
# runtime/lib next to runtime/bin; the installer flattens it into the bin
# directory next to boss-acp.
boss_acp_py() {
  local dir="${BIN_DIR:-}"
  [ -n "$dir" ] || dir="$(dirname "$(resolve_path "${BASH_SOURCE[0]}")")"
  if [ -f "$dir/boss_acp.py" ]; then
    printf '%s\n' "$dir/boss_acp.py"
  elif [ -f "$dir/../lib/boss_acp.py" ]; then
    printf '%s\n' "$dir/../lib/boss_acp.py"
  fi
}

# boss_model_py -- path of the native session-record adapter library.
boss_model_py() {
  local dir="${BIN_DIR:-}"
  [ -n "$dir" ] || dir="$(dirname "$(resolve_path "${BASH_SOURCE[0]}")")"
  if [ -f "$dir/boss_model.py" ]; then
    printf '%s\n' "$dir/boss_model.py"
  elif [ -f "$dir/../lib/boss_model.py" ]; then
    printf '%s\n' "$dir/../lib/boss_model.py"
  fi
}

# boss_process_py -- path of the process ownership/reaper helper.
boss_process_py() {
  local dir="${BIN_DIR:-}"
  [ -n "$dir" ] || dir="$(dirname "$(resolve_path "${BASH_SOURCE[0]}")")"
  if [ -f "$dir/boss_process.py" ]; then
    printf '%s\n' "$dir/boss_process.py"
  elif [ -f "$dir/../lib/boss_process.py" ]; then
    printf '%s\n' "$dir/../lib/boss_process.py"
  fi
}

# ---------------------------------------------------- model selection ---
# The model-selection capability keeps the declared and the confirmed model
# apart. The runtime reads these tables from boss.toml; a config without them
# keeps the previous behavior (policy 'warn', no catalog).

# model_policy_json <config-json> -- {unpinned, confirm_timeout_s}.
model_policy_json() {
  printf '%s' "$1" | jq -c '
    (.model_policy // {}) as $p
    | {unpinned: ($p.unpinned // "warn"),
       confirm_timeout_s: ($p.confirm_timeout_s // 120)}'
}

# role_config_validate <config-json> -- die with a specific config error when
# [agents] or [profiles] is malformed: unknown role, missing runner, unknown
# runner, bad tag/agent field, or a profile that names an agent not defined for
# that role.
role_config_validate() {
  local cfg="$1" bad first code msg
  bad="$(printf '%s' "$cfg" | jq -r '
    . as $c
    | def bad($code; $msg): $code + "\t" + $msg;
    def role_known: IN("plan", "apply", "review");
    ( if has("agents") and ((.agents | type) != "object") then
        bad("invalid_agents"; "agents must be a table of roles")
      else empty end )
    , ( (.agents // {}) | to_entries[]
      | .key as $role | .value as $role_table
      | if ($role | role_known | not) then
          bad("invalid_agent_role"; "unknown agent role \($role); use plan, apply or review")
        elif ($role_table | type) != "object" then
          bad("invalid_agent"; "agents.\($role) must be a table of named agents")
        else
          ($role_table | to_entries[]
            | .key as $name | .value as $v
            | if ($v | type) != "object" then
                bad("invalid_agent"; "agents.\($role).\($name) must be a table with runner")
              elif ($v.runner == null) or (($v.runner | type) != "string") or ($v.runner == "") then
                bad("invalid_agent"; "agents.\($role).\($name) names no runner")
              elif ((($c.runners // {}) | has($v.runner)) | not) then
                bad("invalid_agent_runner"; "agent \($role).\($name) names unknown runner \($v.runner)")
              elif ($v.tag != null) and ((($v.tag | type) != "string") or ($v.tag == "")) then
                bad("invalid_agent_tag"; "agent \($role).\($name) tag must be a non-empty string")
              elif ($v.agent != null) and ((($v.agent | type) != "string") or ($v.agent == "")) then
                bad("invalid_agent_agent"; "agent \($role).\($name) agent must be a non-empty string")
              else empty end)
        end )
    , ( (.agents // {}) | to_entries[]
      | select(.key | role_known)
      | .key as $role | .value as $role_table
      | select(($role_table | type) == "object")
      | $role_table | to_entries[]
      | .key as $name | .value as $v
      | select(($v | type) == "object")
      | (if ($v.tag // "") == "" then $name else $v.tag end) as $tag
      | (if ($tag | type) == "string"
         then ($tag | ascii_downcase | gsub("[^a-z0-9_-]"; "-") | gsub("-+"; "-")
               | sub("^-+"; "") | sub("-+$"; ""))
         else "" end) as $norm
      | if ($v.tag != null) and ((($v.tag | type) != "string") or ($v.tag == "")) then empty
        elif ($tag | type) != "string" or $tag == "" then empty
        elif ($norm == "") then
          bad("invalid_agent_tag"; "agent \($role).\($name) tag \($tag) has no usable characters")
        elif ($norm != $tag) then
          bad("invalid_agent_tag"; "agent \($role).\($name) tag \($tag) must be lowercase letters, digits, underscore and hyphen without leading, trailing or repeated hyphens")
        else empty end )
    , ( (.agents // {}) | to_entries[]
      | select(.key | role_known)
      | .key as $role | .value as $role_table
      | select(($role_table | type) == "object")
      | [ $role_table | to_entries[]
          | select((.value | type) == "object")
          | select((.value.tag == null) or (((.value.tag | type) == "string") and (.value.tag != "")))
          | {name: .key, tag: (if ((.value.tag // "") == "") then .key else .value.tag end)} ]
      | group_by(.tag) | .[]
      | select(length > 1)
      | bad("duplicate_agent_tag"; "agents.\($role) share tag \(.[0].tag): \([.[].name] | join(", "))") )
    , ( if has("profiles") and ((.profiles | type) != "object") then
        bad("invalid_profiles"; "profiles must be a table of named profiles")
      else empty end )
    , ( (.profiles // {}) | to_entries[]
      | .key as $p | .value as $profile
      | if ($profile | type) != "object" then
          bad("invalid_profile"; "profile \($p) must be a table mapping roles to agents")
        else
          ($profile | to_entries[]
            | .key as $role | .value as $a
            | if ($role | role_known | not) then
                bad("invalid_profile_role"; "profile \($p) names unknown role \($role); use plan, apply or review")
              elif ($a | type) != "string" or $a == "" then
                bad("invalid_profile_agent"; "profile \($p) role \($role) must name an agent")
              elif (((($c.agents // {})[$role] // {}) | type) != "object")
                or (((($c.agents // {})[$role] // {}) | has($a)) | not) then
                bad("unknown_profile_agent"; "profile \($p) role \($role) names unknown agent \($a)")
              else empty end)
        end )
  ' 2>/dev/null || true)"
  [ -n "$bad" ] || return 0
  first="$(printf '%s\n' "$bad" | head -n 1)"
  code="${first%%$'\t'*}"
  msg="${first#*$'\t'}"
  die_json "$code" "$msg"
}

# model_config_validate <config-json> -- die with a specific config error when
# [models], [model_policy], [model_roles], [model_providers], [agents] or
# [profiles] is malformed. Validates the billing class, positive limits, the
# policy values, known runner names in roles and project lists of provider
# names, and the named role agents and profiles.
model_config_validate() {
  local cfg="$1" bad first code msg
  bad="$(printf '%s' "$cfg" | jq -r '
    . as $c
    | def bad($code; $msg): $code + "\t" + $msg;
    ( (.models // {}) | to_entries[]
      | .key as $k | .value as $v
      | if ($v | type) != "object" then
          bad("invalid_model_billing"; "model \($k) must be a table")
        elif (($v.billing // "") | IN("free", "metered", "quota") | not) then
          bad("invalid_model_billing"; "model \($k) has invalid billing \($v.billing // "missing"); use free, metered or quota")
        elif (($v.provider // "") | type) != "string" or ($v.provider // "") == "" then
          bad("invalid_model_billing"; "model \($k) names no provider")
        elif ($v.limit_usd != null) and (($v.limit_usd | type) != "number" or $v.limit_usd <= 0) then
          bad("invalid_model_limit"; "model \($k) limit_usd must be a positive number")
        elif ($v.limit_tokens != null) and (($v.limit_tokens | type) != "number" or $v.limit_tokens <= 0 or ($v.limit_tokens | floor) != $v.limit_tokens) then
          bad("invalid_model_limit"; "model \($k) limit_tokens must be a positive integer")
        elif (($v.expect // []) | type) != "array" or any((($v.expect // [])[]); type != "string") then
          bad("invalid_model_billing"; "model \($k) expect must be a list of model ids")
        elif (($v.helpers // []) | type) != "array" or any((($v.helpers // [])[]); type != "string") then
          bad("invalid_model_billing"; "model \($k) helpers must be a list of globs")
        else empty end )
    , ( (.model_policy // {}) as $p
      | if (($p.unpinned // "warn") | IN("warn", "strict") | not) then
          bad("invalid_model_policy"; "model_policy.unpinned must be warn or strict")
        elif ($p.confirm_timeout_s != null) and (($p.confirm_timeout_s | type) != "number" or $p.confirm_timeout_s <= 0) then
          bad("invalid_model_policy"; "model_policy.confirm_timeout_s must be a positive number")
        else empty end )
    , ( (.model_roles // {}) | to_entries[]
      | .key as $role | .value as $n
      | if ($n | type) != "string" or (($c.runners // {}) | has($n) | not) then
          bad("invalid_model_role"; "model role \($role) names unknown runner \($n)")
        else empty end )
    , ( (.roles // {}) | to_entries[]
      | .key as $role | .value as $n
      | if ($n | type) != "string" or (($c.runners // {}) | has($n) | not) then
          bad("invalid_role_runner"; "role \($role) names unknown runner \($n)")
        else empty end )
    , ( (.model_providers // {}) | to_entries[]
      | .key as $p | .value as $v
      | if ($v | type) != "array" or any($v[]; type != "string" or length == 0) then
          bad("invalid_model_providers"; "model_providers.\($p) must be a list of provider names")
        else empty end )
  ' 2>/dev/null || true)"
  if [ -n "$bad" ]; then
    first="$(printf '%s\n' "$bad" | head -n 1)"
    code="${first%%$'\t'*}"
    msg="${first#*$'\t'}"
    die_json "$code" "$msg"
  fi
  role_config_validate "$cfg"
}

# model_project_key <config-json> <project-path> -- the [model_providers] key
# for a project: its registry name when one matches, otherwise the basename.
model_project_key() {
  local cfg="$1" project="$2" key path
  key="$(printf '%s' "$cfg" | jq -r --arg p "$project" --arg b "$(basename "$project")" '
    (.projects // {}) | to_entries[]
    | (.value | if type == "string" then . elif type == "object" then (.path // "") else "" end) as $path
    | select($path != "")
    | select($path == $p or $path == $b or ($path | split("/") | last) == $b)
    | .key' 2>/dev/null | head -n 1)"
  [ -n "$key" ] || key="$(basename "$project")"
  printf '%s' "$key"
}

# model_catalog_entry <config-json> <model> -- the entry as compact JSON, or
# null. The caller distinguishes "no entry" from "null entry".
model_catalog_entry() {
  printf '%s' "$1" | jq -c --arg m "$2" '.models[$m] // null'
}

# model_runner_pinned <runner-json> -- 0 when the runner pins a model in a way
# its transport can apply. Native OpenCode cannot be given a model at start, so
# a model field there does not count.
model_runner_pinned() {
  local runner="$1" declared start kind
  declared="$(printf '%s' "$runner" | jq -r '.model // empty')"
  [ -n "$declared" ] || return 1
  start="$(runner_start_of "$runner")"
  kind="$(printf '%s' "$runner" | jq -r '.kind // empty')"
  [ "$start" = "acp" ] && return 0
  [ "$kind" = "claude" ] && return 0
  [ "$kind" = "codex" ] && return 0
  return 1
}

# model_pinned_runners <config-json> -- names of the runners a dispatch can use
# with a pinned model, one per line.
model_pinned_runners() {
  printf '%s' "$1" | jq -r '
    (.runners // {}) | to_entries[]
    | select((.value.model // "") != "")
    | select(((.value.start // "herdr") == "acp")
        or ((.value.kind // "") == "claude")
        or ((.value.kind // "") == "codex"))
    | .key' 2>/dev/null || true
}

# model_agent_version <command|kind> -- a one-line version of the agent behind
# a runner, or empty when it cannot be read. BOSS_MODEL_AGENT_VERSION overrides
# the probe (tests, a wrapper that has no --version).
model_agent_version() {
  local command="$1" bin out
  [ -n "$command" ] || return 0
  if [ -n "${BOSS_MODEL_AGENT_VERSION:-}" ]; then
    printf '%s' "$BOSS_MODEL_AGENT_VERSION"
    return 0
  fi
  bin="${command%% *}"
  command -v "$bin" >/dev/null 2>&1 || return 0
  out="$(run_with_deadline 5 bash -c "$command --version" 2>/dev/null || true)"
  printf '%s' "$out" | sed -n '1p' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

# model_version_key <text> -- the first dotted version token in <text>, or the
# text itself when it carries none. Used to compare the ACP handshake version
# with the raw output of '<command> --version'.
model_version_key() {
  local text="$1" token
  token="$(printf '%s' "$text" | grep -Eo '[0-9]+(\.[0-9]+)+' | head -n 1 || true)"
  if [ -n "$token" ]; then printf '%s' "$token"; else printf '%s' "$text"; fi
}

# model_trial_record_for <model> -- path of the trial record of a model.
model_trial_record_for() {
  printf '%s/%s.json\n' "$BOSS_MODELS_DIR" "$(sha1_hex "trial:$1")"
}

# model_trial_status <runner-json> <config-json> <project> -- compact JSON
# {status, reasons, record, path}. status is missing, stale or valid. A trial
# counts as missing when the model, effort, command or agent version differs
# from the record, matching the spec's stale rule.
model_trial_status() {
  local runner="$1" cfg="$2" project="$3"
  local model entry command effort path record reasons_json="[]" reason
  model="$(printf '%s' "$runner" | jq -r '.model // empty')"
  entry="$(model_catalog_entry "$cfg" "$model")"
  command="$(printf '%s' "$runner" | jq -r '.command // .kind // empty')"
  effort="$(printf '%s' "$runner" | jq -r '.effort // empty')"
  path="$(model_trial_record_for "$model")"
  if [ "$entry" != "null" ] && [ "$(printf '%s' "$entry" | jq -r '.billing // empty')" != "metered" ]; then
    jq -nc --arg p "$path" '{status: "not_required", reasons: [], record: null, path: $p}'
    return 0
  fi
  if [ -z "$model" ] || [ ! -f "$path" ]; then
    jq -nc --arg p "$path" '{status: "missing", reasons: ["no_record"], record: null, path: $p}'
    return 0
  fi
  record="$(jq -c '.' "$path" 2>/dev/null || printf null)"
  if [ "$record" = "null" ]; then
    jq -nc --arg p "$path" '{status: "missing", reasons: ["unreadable_record"], record: null, path: $p}'
    return 0
  fi
  reason() { reasons_json="$(printf '%s' "$reasons_json" | jq -c --arg r "$1" '. + [$r]')"; }
  [ "$(printf '%s' "$record" | jq -r '.status // empty')" = "ok" ] || reason "status"
  [ "$(printf '%s' "$record" | jq -r '.confirmed // empty')" = "$model" ] || reason "model"
  [ "$(printf '%s' "$record" | jq -r '.model // empty')" = "$model" ] || reason "model"
  [ "$(printf '%s' "$record" | jq -r '.effort // empty')" = "$effort" ] || reason "effort"
  [ "$(printf '%s' "$record" | jq -r '.command // empty')" = "$command" ] || reason "command"
  local recorded_version current_version
  recorded_version="$(printf '%s' "$record" | jq -r '.agent_version // empty')"
  current_version="$(model_agent_version "$command")"
  # The ACP handshake reports a bare version ("2.4.1") while '<command>
  # --version' often prefixes it ("opencode v2.4.1"). Compare the version
  # token, not the presentation.
  if [ -n "$recorded_version" ] && [ -n "$current_version" ] \
     && [ "$(model_version_key "$recorded_version")" != "$(model_version_key "$current_version")" ]; then
    reason "agent_version"
  fi
  if [ "$(printf '%s' "$reasons_json" | jq 'length')" -eq 0 ]; then
    jq -nc --argjson rec "$record" --arg p "$path" \
      '{status: "valid", reasons: [], record: $rec, path: $p}'
  else
    jq -nc --argjson rec "$record" --argjson reasons "$reasons_json" --arg p "$path" \
      '{status: "stale", reasons: $reasons, record: $rec, path: $p}'
  fi
}

# model_gate_dispatch <runner-json> <project> <config-json> -- the dispatch
# gate of the model-selection capability. Prints the initial .model object as
# compact JSON, or dies with model_unpinned, model_uncataloged,
# model_limit_missing, provider_not_allowed, model_confirmation_late or
# model_untried. It runs before any tab, worktree or state exists.
model_gate_dispatch() {
  local runner="$1" project="$2" cfg="$3"
  local name declared effort policy strict start kind entry provider billing vendor
  local limit_usd limit_tokens expect_json helpers_json
  local pkey providers_json warnings_json='[]' unchecked=false status trust
  name="$(printf '%s' "$runner" | jq -r '.name // empty')"
  declared="$(printf '%s' "$runner" | jq -r '.model // empty')"
  effort="$(printf '%s' "$runner" | jq -r '.effort // empty')"
  policy="$(model_policy_json "$cfg" | jq -r '.unpinned')"
  strict=false
  [ "$policy" = "strict" ] && strict=true
  start="$(runner_start_of "$runner")"
  kind="$(printf '%s' "$runner" | jq -r '.kind // empty')"
  warn_add() { warnings_json="$(printf '%s' "$warnings_json" | jq -c --arg w "$1" '. + [$w]')"; }
  gate_json() {
    jq -nc --arg declared "$declared" --arg effort "$effort" \
      --arg status "$status" --arg trust "$trust" --arg provider "$provider" \
      --arg billing "$billing" --arg vendor "$vendor" --argjson unchecked "$unchecked" \
      --argjson limit_usd "${limit_usd:-null}" --argjson limit_tokens "${limit_tokens:-null}" \
      --argjson expect "$expect_json" --argjson helpers "$helpers_json" \
      --argjson warnings "$warnings_json" \
      '{declared: (if $declared == "" then null else $declared end),
        effort_declared: (if $effort == "" then null else $effort end),
        confirmed: null, effort_confirmed: null,
        status: $status, source: null, checked_at: null, trust: $trust,
        provider: (if $provider == "" then null else $provider end),
        billing: (if $billing == "" then null else $billing end),
        vendor: (if $vendor == "" then null else $vendor end),
        limit_usd: $limit_usd, limit_tokens: $limit_tokens,
        expect: $expect, helpers: $helpers, seen: [],
        cost_usd: null, tokens: null, unchecked: $unchecked,
        warnings: $warnings}'
  }

  if ! model_runner_pinned "$runner"; then
    if [ "$strict" = "true" ]; then
      die_json "model_unpinned" "runner '$name' pins no model that its transport can apply; set model = \"...\" or choose a pinned runner" \
        "$(jq -nc --arg r "$name" --argjson pinned "$(model_pinned_runners "$cfg" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
          '{runner: $r, pinned_runners: $pinned}')"
    fi
    warn_add "runner '$name' is unpinned; the agent's own default model may be used"
    status="unpinned"; trust="none"; provider=""; billing=""; vendor=""
    limit_usd=null; limit_tokens=null; expect_json='[]'; helpers_json='[]'; unchecked=true
    gate_json
    return 0
  fi

  entry="$(model_catalog_entry "$cfg" "$declared")"
  provider=""; billing=""; vendor=""
  limit_usd=null; limit_tokens=null; expect_json='[]'; helpers_json='[]'
  if [ "$entry" = "null" ]; then
    if [ "$strict" = "true" ]; then
      die_json "model_uncataloged" "model '$declared' has no [models] entry; add provider, billing and a limit" \
        "$(jq -nc --arg m "$declared" '{model: $m}')"
    fi
    warn_add "model '$declared' has no [models] entry; provider, billing and cost are unchecked"
    status="pending"; trust="unchecked"; unchecked=true
  else
    provider="$(printf '%s' "$entry" | jq -r '.provider // empty')"
    billing="$(printf '%s' "$entry" | jq -r '.billing // empty')"
    vendor="$(printf '%s' "$entry" | jq -r '.vendor // empty')"
    limit_usd="$(printf '%s' "$entry" | jq -c '.limit_usd // null')"
    limit_tokens="$(printf '%s' "$entry" | jq -c '.limit_tokens // null')"
    expect_json="$(printf '%s' "$entry" | jq -c '.expect // []')"
    helpers_json="$(printf '%s' "$entry" | jq -c '.helpers // []')"
    status="pending"; trust="declared"
    if [ "$billing" = "metered" ] && [ "$limit_usd" = "null" ] && [ "$limit_tokens" = "null" ]; then
      die_json "model_limit_missing" "metered model '$declared' has no limit_usd or limit_tokens; set a per-apply limit" \
        "$(jq -nc --arg m "$declared" --arg b "$billing" '{model: $m, billing: $b}')"
    fi

    pkey="$(model_project_key "$cfg" "$project")"
    providers_json="$(printf '%s' "$cfg" | jq -c --arg k "$pkey" '.model_providers[$k] // null')"
    local missing_provider=""
    if [ "$providers_json" = "null" ]; then
      missing_provider="${provider:-unknown provider}"
    else
      local check_provider found
      for check_provider in "$provider" "$vendor"; do
        [ -n "$check_provider" ] || continue
        found="$(printf '%s' "$providers_json" | jq -r --arg p "$check_provider" 'index($p) != null')"
        [ "$found" = "true" ] || missing_provider="$check_provider"
      done
    fi
    if [ -n "$missing_provider" ]; then
      if [ "$strict" = "true" ]; then
        die_json "provider_not_allowed" "provider '$missing_provider' of model '$declared' is not allowed for project '$project'" \
          "$(jq -nc --arg p "$missing_provider" --arg pr "$project" --arg k "$pkey" --argjson allowed "$providers_json" \
            '{provider: $p, project: $pr, project_key: $k, allowed: $allowed}')"
      fi
      if [ "$providers_json" = "null" ]; then
        warn_add "project '$pkey' lists no allowed providers; provider '$missing_provider' is unchecked"
      else
        warn_add "provider '$missing_provider' of model '$declared' is not on the list for project '$pkey'"
      fi
    fi
  fi

  if [ "$billing" = "metered" ] && [ "$start" != "acp" ]; then
    die_json "model_confirmation_late" "metered model '$declared' needs a transport that confirms before the first prompt; runner '$name' confirms only after the first turn" \
      "$(jq -nc --arg m "$declared" --arg r "$name" --arg t "$start" '{model: $m, runner: $r, transport: $t}')"
  fi

  if [ "$billing" = "metered" ]; then
    local trial
    trial="$(model_trial_status "$runner" "$cfg" "$project")"
    if [ "$(printf '%s' "$trial" | jq -r '.status')" != "valid" ]; then
      die_json "model_untried" "metered model '$declared' has no valid trial record for runner '$name'; run 'boss model trial $name' first" \
        "$(jq -nc --arg m "$declared" --arg r "$name" --argjson trial "$trial" \
          '{model: $m, runner: $r, trial: $trial, command: ("boss model trial " + $r)}')"
    fi
  fi

  gate_json
}

# model_state_json <state-file> -- the normalized .model object for display. An
# apply state written before this capability has no .model; it reads as
# {status:"unknown"} and the command still succeeds.
model_state_json() {
  local state_file="$1"
  local model
  model="$(jq -c '.model // null' "$state_file" 2>/dev/null || printf null)"
  if [ "$model" = "null" ]; then
    jq -nc '{declared: null, effort_declared: null, confirmed: null,
      effort_confirmed: null, status: "unknown", source: null,
      checked_at: null, provider: null, billing: null, cost_usd: null,
      tokens: null, limit_usd: null, limit_tokens: null, seen: []}'
    return 0
  fi
  printf '%s' "$model" | jq -c '
    . + {status: (.status // "unknown"),
         seen: (.seen // []),
         declared: (.declared // null),
         confirmed: (.confirmed // null)}'
}

# model_wake_suffix <state-file> -- a short model line for a wake text, or
# nothing for an old state without .model.
model_wake_suffix() {
  local state_file="$1" m
  m="$(jq -c '.model // null' "$state_file" 2>/dev/null || printf null)"
  [ "$m" != "null" ] || return 0
  printf '%s' "$m" | jq -r '
    " Model: " + (.declared // "unpinned") + " (" + (.status // "unknown") + ")" +
    (if (.effort_declared // "") != "" then ", effort " + .effort_declared else "" end) +
    (if (.confirmed // "") != "" then ", confirmed " + .confirmed else "" end) +
    (if (.billing // "") != "" then ", " + .billing else "" end) +
    (if (.cost_usd // null) != null then ", cost " + (.cost_usd | tostring) + " USD" else "" end) + "."'
}

# model_native_confirm <state-file> <runner-json> [<since-iso>] [<session-id>]
# -- read the native agent's own session record and return the adapter result
# as compact JSON. Read-only: it never starts or prompts an agent.
model_native_confirm() {
  local state_file="$1" runner="$2" since="${3:-}" session_id="${4:-}" py out
  py="$(boss_model_py)"
  [ -n "$py" ] || { jq -nc '{status:"unverifiable", source:null, message:"boss_model.py is missing"}'; return 0; }
  if [ -n "$session_id" ]; then
    out="$(python3 "$py" native-confirm --runner-json "$runner" --state "$state_file" --since "$since" --session-id "$session_id" 2>/dev/null || true)"
  else
    out="$(python3 "$py" native-confirm --runner-json "$runner" --state "$state_file" --since "$since" 2>/dev/null || true)"
  fi
  if ! printf '%s' "$out" | jq -e . >/dev/null 2>&1; then
    jq -nc '{status:"unverifiable", source:null, model:null, effort:null,
      seen:[], cost_usd:null, tokens:null, message:"the session-record adapter failed"}'
    return 0
  fi
  printf '%s' "$out"
}

# model_merge_confirm <state-file> <adapter-json> -- record an adapter result in
# .model without overwriting an existing confirmed value, and return the merged
# object.
model_merge_confirm() {
  local state_file="$1" result="$2"
  acp_update_state "$state_file" '
    .model = ((.model // {}) + {
      confirmed: (if ($r.status == "confirmed") then ($r.model // .model.declared) else (.model.confirmed // null) end),
      effort_confirmed: (if ($r.status == "confirmed") then ($r.effort // .model.effort_declared) else (.model.effort_confirmed // null) end),
      status: $r.status,
      source: ($r.source // .model.source),
      checked_at: (now | strftime("%Y-%m-%dT%H:%M:%S%z")),
      seen: ((.model.seen // []) + ($r.seen // []) | unique),
      cost_usd: (if ($r.cost_usd // null) != null then $r.cost_usd else (.model.cost_usd // null) end),
      tokens: (if ($r.tokens // null) != null then $r.tokens else (.model.tokens // null) end)
    })' --argjson r "$result"
  model_state_json "$state_file"
}

# model_state_update <state-file> <fields-json> -- merge a JSON object into
# .model atomically.
model_state_update() {
  acp_update_state "$1" '.model = ((.model // {}) + $f)' --argjson f "$2"
}

# model_usage_fields <usage-json> -- {cost_usd, tokens} from an ACP usage object
# or a session-record usage object. An absent value stays null, never zero.
model_usage_fields() {
  printf '%s' "${1:-null}" | jq -c '
    if type != "object" then {cost_usd: null, tokens: null} else
      {cost_usd: ([.cost, .cost_usd, .costUSD, .total_cost] | map(select(type == "number")) | .[0] // null),
       tokens: ([.inputTokens, .outputTokens, .input_tokens, .output_tokens,
                 .cache_creation_input_tokens, .cache_read_input_tokens]
                | map(select(type == "number")) | if length == 0 then null else add end)}
    end'
}

# model_configured_helpers <runner-json> <config-json> <project> -- helper model
# ids the runner's catalog entry lists, plus any model-looking value in the
# agent's own effective configuration. Read-only; an unreadable config adds
# nothing. Prints a compact JSON array.
model_configured_helpers() {
  local runner="$1" cfg="$2" project="$3" model kind helpers="[]" extra="[]"
  local settings out
  model="$(printf '%s' "$runner" | jq -r '.model // empty')"
  kind="$(printf '%s' "$runner" | jq -r '.kind // empty')"
  if [ -n "$model" ]; then
    helpers="$(model_catalog_entry "$cfg" "$model" | jq -c '.helpers // []')"
  fi
  case "$kind" in
    claude)
      settings="${BOSS_CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
      if [ -f "$settings" ]; then
        extra="$(jq -c '
          [ .. | objects | to_entries[]
            | select(.key | test("(?i)model"))
            | .value | select(type == "string" and length > 0) ]
          | unique' "$settings" 2>/dev/null || printf '[]')"
      fi
      ;;
    opencode)
      if [ -n "${BOSS_OPENCODE_SETTINGS:-}" ] && [ -f "$BOSS_OPENCODE_SETTINGS" ]; then
        extra="$(jq -c '
          [ .. | objects | to_entries[]
            | select(.key | test("(?i)(small|helper|fast|commit).*model|^model$"))
            | .value | select(type == "string" and length > 0) ]
          | unique' "$BOSS_OPENCODE_SETTINGS" 2>/dev/null || printf '[]')"
      fi
      ;;
  esac
  printf '%s' "$helpers" | jq -c --argjson extra "$extra" '. + $extra | unique'
}


# --- Inbox: durable wake items -------------------------------------------
# One JSON file per wake under $BOSS_INBOX_DIR. The waiter writes an item
# before it prompts, so a lost prompt can be recovered by draining the inbox
# on any later wake. Files are written atomically (mktemp + mv).

# inbox_write <state-file> <state> [<summary>] -- write one inbox item
# atomically and print its id (the file name). Fields: id, ts, change, project,
# state, summary, summary_at, workspace_id, dispatcher, boss_pane. A non-empty
# <summary> overrides the state file's summary (used by 'boss park'). Returns 1
# when it cannot write; the caller treats that as non-fatal.
inbox_write() {
  local state_file="$1" st="$2" summary_override="${3:-}" id ts tmp
  [ -n "$state_file" ] && [ -f "$state_file" ] || return 1
  mkdir -p "$BOSS_INBOX_DIR" || return 1
  ts="$(now_iso)"
  # Sortable and unique: second resolution plus the waiter pid and $RANDOM.
  id="$(date '+%Y%m%dT%H%M%S')-$$-${RANDOM}.json"
  tmp="$BOSS_INBOX_DIR/.$id.tmp"
  if jq --arg id "$id" --arg ts "$ts" --arg st "$st" --arg sum "$summary_override" \
      '{id: $id, ts: $ts, change: (.change // null), project: (.project // null),
        state: $st, summary: (if $sum == "" then (.summary // null) else $sum end),
        summary_at: (.summary_at // null),
        workspace_id: (.workspace_id // null), dispatcher: (.boss // null),
        boss_pane: (.boss_pane // null)}' \
      "$state_file" >"$tmp" 2>/dev/null; then
    mv "$tmp" "$BOSS_INBOX_DIR/$id" || { rm -f "$tmp"; return 1; }
    printf '%s\n' "$id"
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# inbox_item_path <id> -- path of an inbox item; rejects ids with a path
# separator so --ack cannot escape the inbox directory.
inbox_item_path() {
  local id="${1:-}"
  case "$id" in
    ""|*/*|*..*) return 1 ;;
  esac
  printf '%s/%s\n' "$BOSS_INBOX_DIR" "$id"
}

# inbox_remove <project> <change> -- remove every inbox item of an apply.
# Never fails; used by 'boss finish'.
inbox_remove() {
  local project="$1" change="$2" f
  [ -d "$BOSS_INBOX_DIR" ] || return 0
  for f in "$BOSS_INBOX_DIR"/*.json; do
    [ -f "$f" ] || continue
    if [ "$(jq -r '.project // empty' "$f" 2>/dev/null || true)" = "$project" ] \
       && [ "$(jq -r '.change // empty' "$f" 2>/dev/null || true)" = "$change" ]; then
      rm -f "$f"
    fi
  done
  return 0
}

# inbox_count <project> <change> -- pending inbox items for one apply.
inbox_count() {
  local project="$1" change="$2" f n=0
  [ -d "$BOSS_INBOX_DIR" ] || { printf '0\n'; return 0; }
  for f in "$BOSS_INBOX_DIR"/*.json; do
    [ -f "$f" ] || continue
    if [ "$(jq -r '.project // empty' "$f" 2>/dev/null || true)" = "$project" ] \
       && [ "$(jq -r '.change // empty' "$f" 2>/dev/null || true)" = "$change" ]; then
      n=$((n + 1))
    fi
  done
  printf '%s\n' "$n"
}

# inbox_pending_count -- pending inbox items across all applies.
inbox_pending_count() {
  local f n=0
  [ -d "$BOSS_INBOX_DIR" ] || { printf '0\n'; return 0; }
  for f in "$BOSS_INBOX_DIR"/*.json; do
    [ -f "$f" ] && n=$((n + 1))
  done
  printf '%s\n' "$n"
}

# append_event <file> <event> <json-object> -- append one JSONL event line.
# Adds the timestamp 't'; the object carries change/project and the
# event-specific fields. The append is a single O_APPEND write, so parallel
# writers (boss commands and the detached waiter) do not interleave.
append_event() {
  local file="$1" event="$2" extra="${3:-{\}}" line
  [ -n "$file" ] || return 1
  mkdir -p "$(dirname "$file")" || return 1
  line="$(jq -nc --arg t "$(now_iso)" --arg event "$event" --argjson extra "$extra" \
    '{t: $t, event: $event} + $extra')" || return 1
  printf '%s\n' "$line" >>"$file"
}

# boss_record_wake_event <events-file> <change> <project> <target> <state>
# Append a successful wake with the target's pane and workspace (when known).
boss_record_wake_event() {
  local file="$1" change="$2" project="$3" target="$4" state="$5" meta
  meta="$(boss_target_meta "$target")"
  if [ -z "$meta" ] || ! printf '%s' "$meta" | jq -e 'type == "object"' >/dev/null 2>&1; then
    meta='{"name":null,"pane_id":null,"workspace_id":null,"cwd":null}'
  fi
  append_event "$file" wake "$(jq -nc --arg c "$change" --arg p "$project" \
    --arg t "$target" --arg s "$state" --argjson m "$meta" \
    '{change: $c, project: $p, name: ($m.name // null), target: $t,
      pane: ($m.pane_id // null), workspace: ($m.workspace_id // null), state: $s}')"
}

# boss_record_wake_failed_event <events-file> <change> <project> <state> <reason> <plan-json>
# Append a failed wake with the candidates that were tried and the filtered ones.
boss_record_wake_failed_event() {
  local file="$1" change="$2" project="$3" state="$4" reason="$5" plan="$6"
  append_event "$file" wake_failed "$(jq -nc --arg c "$change" --arg p "$project" \
    --arg s "$state" --arg r "$reason" --argjson plan "$plan" \
    '{change: $c, project: $p, state: $s, reason: $r,
      tried: [($plan.candidates[]?.target)],
      skipped: [($plan.skipped[]? | {target, source, reason})]}')"
}

# event_count <file> <event> -- number of events of that name in the log.
event_count() {
  local file="$1" name="$2"
  [ -f "$file" ] || { printf '0\n'; return 0; }
  jq -Rc --arg e "$name" \
    'select(length > 0) | (fromjson? | select(type == "object")) | select(.event == $e)' \
    "$file" 2>/dev/null | wc -l | tr -d ' '
}

# git_range_base <project> <base-head> -- print <base-head> when it is a commit
# in <project> and an ancestor of HEAD, otherwise nothing. Used to guard the
# apply's commit range.
git_range_base() {
  local project="$1" base="${2:-}"
  [ -n "$base" ] || return 0
  git -C "$project" cat-file -e "${base}^{commit}" 2>/dev/null || return 0
  git -C "$project" merge-base --is-ancestor "$base" HEAD 2>/dev/null || return 0
  printf '%s' "$base"
}

# event_count_since_dispatch <file> <event> -- number of events of that name
# that belong to the current apply run, i.e. occurred at or after the last
# 'dispatch' event. Without a dispatch event the whole log is counted (same as
# event_count), so logs from before the event log keep working.
event_count_since_dispatch() {
  local file="$1" name="$2"
  [ -f "$file" ] || { printf '0\n'; return 0; }
  jq -Rsc --arg e "$name" \
    'split("\n")
     | map(select(length > 0) | (fromjson? | select(type == "object")))
     | (map(select(.event == "dispatch")) | last) as $d
     | [ .[] | select(.event == $e) | select($d == null or (.t // "") >= ($d.t // "")) ] | length' \
    "$file" 2>/dev/null || printf '0\n'
}

# last_event_field <file> <event> <field> -- value of <field> in the last event
# of that name (may be multi-line), or nothing. Skips malformed lines.
last_event_field() {
  local file="$1" event="$2" field="$3"
  [ -f "$file" ] || return 0
  jq -Rrc --arg e "$event" --arg f "$field" \
    'split("\n")
     | map(select(length > 0) | (fromjson? | select(type == "object" and .event == $e)))
     | map(.[$f] // empty)
     | last // empty' "$file" 2>/dev/null || true
}

# last_wake_event <events-file> -- the last wake or wake_failed event as compact
# JSON, or null when none was recorded.
last_wake_event() {
  local file="$1"
  if [ ! -f "$file" ]; then
    printf 'null\n'
    return 0
  fi
  jq -Rsc '
    split("\n")
    | map(select(length > 0) | (fromjson? | select(type == "object"))
          | select(.event == "wake" or .event == "wake_failed"))
    | last // null' "$file" 2>/dev/null || printf 'null\n'
}

# mission_human_markers -- the configured human-task markers, one per line.
# Reads '[missions] human_markers' from boss.toml and falls back to [Nutzer]
# and [human]. Read directly instead of through config_json, because this
# helper is also available to the waiter, which does not load the boss command
# layer.
mission_human_markers() {
  local out=""
  if [ -f "$BOSS_CONFIG" ] && command -v python3 >/dev/null 2>&1; then
    out="$(python3 - "$BOSS_CONFIG" 2>/dev/null <<'PY'
import sys
try:
    import tomllib
except ModuleNotFoundError:
    sys.exit(0)
try:
    with open(sys.argv[1], "rb") as f:
        cfg = tomllib.load(f)
except Exception:
    sys.exit(0)
markers = (cfg.get("missions") or {}).get("human_markers")
if isinstance(markers, list):
    for marker in markers:
        if isinstance(marker, str) and marker:
            print(marker)
PY
)"
  fi
  if [ -n "$out" ]; then
    printf '%s\n' "$out"
  else
    printf '%s\n' '[Nutzer]' '[human]'
  fi
}

# mission_external_markers -- the configured external-verification markers, one
# per line. These tasks are agent work whose proof comes from outside (Mac build,
# real data). Reads '[missions] external_verify_markers' and defaults to [Mac]
# and [Daten]; external wins over human when a task carries both.
mission_external_markers() {
  local out=""
  if [ -f "$BOSS_CONFIG" ] && command -v python3 >/dev/null 2>&1; then
    out="$(python3 - "$BOSS_CONFIG" 2>/dev/null <<'PY'
import sys
try:
    import tomllib
except ModuleNotFoundError:
    sys.exit(0)
try:
    with open(sys.argv[1], "rb") as f:
        cfg = tomllib.load(f)
except Exception:
    sys.exit(0)
markers = (cfg.get("missions") or {}).get("external_verify_markers")
if isinstance(markers, list):
    for marker in markers:
        if isinstance(marker, str) and marker:
            print(marker)
PY
)"
  fi
  if [ -n "$out" ]; then
    printf '%s\n' "$out"
  else
    printf '%s\n' '[Mac]' '[Daten]'
  fi
}

# mission_task_has_marker <text> <markers> -- 0 when the task text contains one
# of the newline-separated markers. Matching is a literal substring test.
mission_task_has_marker() {
  local text="$1" markers="$2" marker
  while IFS= read -r marker; do
    [ -n "$marker" ] || continue
    case "$text" in
      *"$marker"*) return 0 ;;
    esac
  done <<<"$markers"
  return 1
}

# mission_tasks_json <project> <change> -- tasks.md as compact JSON:
# {missing, open, done, total, human_open, agent_open, human_tasks, agent_tasks}.
# A task is human when its text contains a configured marker. 'criterion' is
# the text after 'Prüfen:' when present, otherwise the whole task text.
mission_tasks_json() {
  local project="$1" change="$2"
  local active_dir="$project/openspec/changes/$change" archive_dir tf
  archive_dir="$(ls -d "$project"/openspec/changes/archive/*-"$change" 2>/dev/null | sed -n '1p')"
  tf=""
  [ -f "$active_dir/tasks.md" ] && tf="$active_dir/tasks.md"
  if [ -z "$tf" ] && [ -n "$archive_dir" ] && [ -f "$archive_dir/tasks.md" ]; then
    tf="$archive_dir/tasks.md"
  fi
  if [ -z "$tf" ]; then
    jq -nc '{missing: true, open: null, done: null, total: null, human_open: null, external_open: null, agent_open: null, human_tasks: [], external_tasks: [], agent_tasks: []}'
    return 0
  fi

  local markers external_markers line text criterion
  local open=0 done=0 human_open=0 agent_open=0 external_open=0
  local human_json="[]" agent_json="[]" external_json="[]"
  markers="$(mission_human_markers)"
  external_markers="$(mission_external_markers)"
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ ^[[:space:]]*-[[:space:]]*\[[[:space:]]\](.*)$ ]]; then
      text="${BASH_REMATCH[1]}"
      text="${text#"${text%%[![:space:]]*}"}"
      text="${text%"${text##*[![:space:]]}"}"
      open=$((open + 1))
      criterion="$text"
      case "$text" in
        *"Prüfen:"*) criterion="${text#*Prüfen:}"; criterion="${criterion# }" ;;
      esac
      if mission_task_has_marker "$text" "$external_markers"; then
        external_open=$((external_open + 1))
        external_json="$(printf '%s' "$external_json" | jq -c --arg t "$text" --arg c "$criterion" \
          '. + [{text: $t, criterion: $c}]')"
      elif mission_task_has_marker "$text" "$markers"; then
        human_open=$((human_open + 1))
        human_json="$(printf '%s' "$human_json" | jq -c --arg t "$text" --arg c "$criterion" \
          '. + [{text: $t, criterion: $c}]')"
      else
        agent_open=$((agent_open + 1))
        agent_json="$(printf '%s' "$agent_json" | jq -c --arg t "$text" '. + [{text: $t}]')"
      fi
    elif [[ "$line" =~ ^[[:space:]]*-[[:space:]]*\[[xX]\](.*)$ ]]; then
      done=$((done + 1))
    fi
  done <"$tf"

  jq -nc --argjson o "$open" --argjson d "$done" --argjson ho "$human_open" \
    --argjson eo "$external_open" --argjson ao "$agent_open" \
    --argjson ht "$human_json" --argjson et "$external_json" --argjson at "$agent_json" \
    '{missing: false, open: $o, done: $d, total: ($o + $d),
      human_open: $ho, external_open: $eo, agent_open: $ao,
      human_tasks: $ht, external_tasks: $et, agent_tasks: $at}'
}

# mission_park_event <project> <change> -- the last event among park, resume
# and dispatch for that change, or empty. Only 'park' means parked: resume and
# a fresh dispatch clear a park, and all three survive 'boss finish'.
mission_park_event() {
  local file
  file="$(events_file_for "$1" "$2")"
  [ -f "$file" ] || return 0
  jq -Rrsc '
    split("\n")
    | map(select(length > 0) | (fromjson? | select(type == "object")))
    | map(select(.event == "park" or .event == "resume" or .event == "dispatch"))
    | last | .event // empty
  ' "$file" 2>/dev/null || true
}

# mission_is_parked <project> <change> -- 0 when the last park marker is a park
mission_is_parked() {
  [ "$(mission_park_event "$1" "$2")" = "park" ]
}

# mission_done_state <project> <change> -- derived mission state for one change
# as compact JSON: {change, proposal, tasks:{...}, validate, finished, archived,
# parked, human_tasks, state}. A mission stores no status; everything is read
# live: the change dir (proposal), tasks.md, 'openspec validate --strict', the
# park/finish events in the apply's event log and the archive folder. 'state' is
# change_not_ready (no proposal), in_progress, waiting_human (parked and only
# marked human tasks remain open), or done = finished + no open tasks +
# validate pass. An archived change counts as validated, because validation can
# no longer be re-run once the change left the active folder.
mission_done_state() {
  local project="$1" change="$2"
  local active_dir="$project/openspec/changes/$change"
  local archive_dir proposal=false archived=false tf validate="not_run"
  archive_dir="$(ls -d "$project"/openspec/changes/archive/*-"$change" 2>/dev/null | sed -n '1p')"
  [ -n "$archive_dir" ] && archived=true
  if [ -f "$active_dir/proposal.md" ] || { [ -n "$archive_dir" ] && [ -f "$archive_dir/proposal.md" ]; }; then
    proposal=true
  fi

  local tasks_json tasks_open human_open external_open agent_open human_tasks external_tasks parked=false
  tasks_json="$(mission_tasks_json "$project" "$change")"
  tasks_open="$(printf '%s' "$tasks_json" | jq -r '.open')"
  human_open="$(printf '%s' "$tasks_json" | jq -r '.human_open')"
  external_open="$(printf '%s' "$tasks_json" | jq -r '.external_open')"
  agent_open="$(printf '%s' "$tasks_json" | jq -r '.agent_open')"
  human_tasks="$(printf '%s' "$tasks_json" | jq -c '.human_tasks')"
  external_tasks="$(printf '%s' "$tasks_json" | jq -c '.external_tasks')"
  mission_is_parked "$project" "$change" && parked=true

  if [ "$proposal" = true ] && command -v openspec >/dev/null 2>&1; then
    if [ ! -d "$active_dir" ] && [ -n "$archive_dir" ]; then
      validate="pass"
    elif (cd "$project" && openspec validate "$change" --strict >/dev/null 2>&1); then
      validate="pass"
    else
      validate="fail"
    fi
  fi

  local finished=false
  [ "$(event_count "$(events_file_for "$project" "$change")" finish)" -gt 0 ] && finished=true

  local state="in_progress"
  if [ "$proposal" != true ]; then
    state="change_not_ready"
  elif [ "$finished" = true ] && [ "$tasks_open" = "0" ] && [ "$validate" = "pass" ]; then
    state="done"
  elif [ "$parked" = true ] && [ "$tasks_open" != "null" ] && [ "$tasks_open" -gt 0 ] \
       && [ "$agent_open" = "0" ] && [ $(( ${human_open:-0} + ${external_open:-0} )) -gt 0 ]; then
    state="waiting_human"
  fi

  # Readiness: which required artifacts are still missing, so 'mission next'
  # can name them instead of failing only at dispatch. 'design' is optional in
  # the spec-driven schema (a change may omit design.md), so it is not required
  # here; proposal/specs/tasks are. An archived or proposal-less change keeps
  # ready=true; its state already tells the whole story.
  local ready=true missing_json="[]"
  if [ "$proposal" = true ] && [ -d "$active_dir" ] && command -v openspec >/dev/null 2>&1; then
    local st_json
    st_json="$(cd "$project" && openspec status --change "$change" --json 2>/dev/null || true)"
    if [ -n "$st_json" ]; then
      missing_json="$(printf '%s' "$st_json" | jq -c \
        '[ (.artifacts // [])[] | select((.status != "done") and (.status != "skipped") and (.id != "design")) | .id ]' 2>/dev/null || printf '[]')"
      [ "$(printf '%s' "$missing_json" | jq 'length')" -gt 0 ] && ready=false
    fi
  fi

  jq -nc --arg change "$change" --argjson proposal "$proposal" \
    --argjson tasks "$tasks_json" --arg validate "$validate" \
    --argjson finished "$finished" --argjson archived "$archived" --arg state "$state" \
    --argjson ready "$ready" --argjson missing "$missing_json" \
    --argjson parked "$parked" --argjson human_tasks "$human_tasks" --argjson external_tasks "$external_tasks" \
    '{change: $change, proposal: $proposal, tasks: $tasks, validate: $validate, finished: $finished, archived: $archived, parked: $parked, human_tasks: $human_tasks, external_tasks: $external_tasks, state: $state, ready: $ready, missing_artifacts: $missing}'
}

# expand_home <path> -- expand a leading ~
# shellcheck disable=SC2088  # a literal tilde prefix, not an unexpanded path
expand_home() {
  case "$1" in
    "~") printf '%s' "$HOME" ;;
    "~/"*) printf '%s/%s' "$HOME" "${1#\~/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# resolve_path <path> -- print the absolute, symlink-resolved path without
# relying on 'readlink -f' (macOS has no -f). The symlink chain is walked by
# hand: a relative target is taken relative to the link's directory, and the
# final directory is made physical with 'pwd -P'. A path that does not exist is
# returned expanded but unresolved, so error messages can still show it.
resolve_path() {
  local p resolved target dir hops=0
  p="$(expand_home "$1")"
  case "$p" in
    /*) ;;
    *) p="$PWD/$p" ;;
  esac
  while [ -L "$p" ] && [ "$hops" -lt 40 ]; do
    hops=$((hops + 1))
    target="$(readlink "$p" 2>/dev/null)" || break
    case "$target" in
      /*) p="$target" ;;
      *) p="$(dirname "$p")/$target" ;;
    esac
  done
  if [ -d "$p" ]; then
    resolved="$(cd "$p" 2>/dev/null && pwd -P)" && {
      printf '%s' "$resolved"
      return 0
    }
  fi
  dir="$(dirname "$p")"
  if resolved="$(cd "$dir" 2>/dev/null && pwd -P)"; then
    printf '%s/%s' "$resolved" "$(basename "$p")"
  else
    printf '%s' "$p"
  fi
}

# canonical_path <path> -- absolute, resolved path (no symlink components).
# A path that does not exist is returned expanded but unresolved, so error
# messages can still show it.
canonical_path() {
  resolve_path "$1"
}

# herdr_raw <method> <params-json> -- call the Herdr socket API directly.
# Used where the herdr CLI cannot express a call (e.g. pane.report_metadata).
# Prints the .result payload as compact JSON, dies on error.
herdr_raw() {
  local method="$1" params sock out rc code msg
  method="${1:-}"
  params="${2:-}"
  [ -n "$params" ] || params='{}'
  sock="${HERDR_SOCKET_PATH:-}"
  [ -n "$sock" ] || die_json "herdr_socket" "HERDR_SOCKET_PATH is not set; cannot reach the Herdr socket"
  out="$(python3 - "$sock" "$method" "$params" 2>&1 <<'PY'
import json, socket, sys
sock_path, method, params = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    params = json.loads(params)
except ValueError:
    params = {}
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
try:
    s.connect(sock_path)
    s.sendall(json.dumps({"id": "boss", "method": method, "params": params}).encode() + b"\n")
    f = s.makefile("r")
    sys.stdout.write(f.readline())
finally:
    s.close()
PY
)"
  rc=$?
  if [ "$rc" -ne 0 ] || ! printf '%s' "$out" | jq -e '.result != null' >/dev/null 2>&1; then
    code="$(printf '%s' "$out" | jq -r '.error.code // "herdr_error"' 2>/dev/null || printf 'herdr_error')"
    msg="$(printf '%s' "$out" | jq -r '.error.message // empty' 2>/dev/null || true)"
    die_json "$code" "herdr ${method}: ${msg:-socket call failed (exit $rc)}"
  fi
  printf '%s' "$out" | jq -c '.result'
}

# ------------------------------------------------------------- resources ---

# open_apply_count [<exclude-state-file>] -- number of applies that are still
# running. A parked change keeps its state file for 'boss status' but holds no
# executer, so it is not counted; a merged/kept state (merge_state=done) is
# finished and not counted either. A merge_test_failed, test_timeout or
# merge_conflict state still counts because the change is unfinished even when
# its agent is gone.
# A state whose recorded pane no longer hosts a live agent is stale and does
# not consume a slot; when the agent list cannot be read, every unfinished
# state counts (fail-safe).
# shellcheck disable=SC2120  # the optional argument skips one state file
open_apply_count() {
  local skip="${1:-}" f n=0 agents="" have_agents=0 ms parked pane transport
  [ -d "$BOSS_APPLIES_DIR" ] || { printf '0\n'; return 0; }
  if agents="$(herdr_json agent list 2>/dev/null)"; then
    printf '%s' "$agents" | jq -e '.agents' >/dev/null 2>&1 && have_agents=1
  fi
  for f in "$BOSS_APPLIES_DIR"/*.json; do
    [ -f "$f" ] || continue
    [ -n "$skip" ] && [ "$f" = "$skip" ] && continue
    parked="$(jq -r '.parked // false' "$f" 2>/dev/null || printf false)"
    [ "$parked" = "true" ] && continue
    ms="$(jq -r '.merge_state // "none"' "$f" 2>/dev/null || printf none)"
    [ "$ms" = "done" ] && continue
    transport="$(jq -r '.transport // "herdr"' "$f" 2>/dev/null || printf herdr)"
    if [ "$transport" = "acp" ]; then
      # Liveness follows the supervisor process, not a Herdr agent. A dead
      # supervisor no longer holds a slot; the dead path still counts when a
      # merge conflict, failed merge test or timed-out merge test keeps the
      # change unfinished.
      case "$ms" in
        test_failed|test_timeout|conflict) ;;
        *)
          if ! acp_supervisor_alive "$f"; then
            acp_report_dead "$f"
            continue
          fi
          ;;
      esac
      n=$((n + 1))
      continue
    fi
    case "$ms" in
      test_failed|test_timeout|conflict) ;;
      *)
        if [ "$have_agents" -eq 1 ]; then
          pane="$(jq -r '.pane_id // empty' "$f" 2>/dev/null || true)"
          if [ -z "$pane" ] || [ "$pane" = "null" ] \
             || ! printf '%s' "$agents" | jq -e --arg p "$pane" \
                  '[.agents[] | select(.pane_id == $p)] | length > 0' >/dev/null 2>&1; then
            continue
          fi
        fi
        ;;
    esac
    n=$((n + 1))
  done
  printf '%s\n' "$n"
}

# touches_overlap <a-json> <b-json> -- 0 when the two lock arrays intersect.
# Locks match exactly, or by path prefix when both sides contain '/'. A
# trailing slash is ignored; a key without '/' never prefix-matches a path.
touches_overlap() {
  local a="$1" b="$2" x y
  while IFS= read -r x; do
    [ -n "$x" ] || continue
    x="$(printf '%s' "$x" | sed 's:/*$::')"
    [ -n "$x" ] || continue
    while IFS= read -r y; do
      [ -n "$y" ] || continue
      y="$(printf '%s' "$y" | sed 's:/*$::')"
      [ -n "$y" ] || continue
      [ "$x" = "$y" ] && return 0
      case "$x" in
        */*)
          case "$y" in
            */*)
              case "$y" in "$x"/*) return 0 ;; esac
              case "$x" in "$y"/*) return 0 ;; esac
              ;;
          esac
          ;;
      esac
    done < <(printf '%s' "$b" | jq -r '.[]?')
  done < <(printf '%s' "$a" | jq -r '.[]?')
  return 1
}

# lock_holders <project> [<exclude-state-file>] -- compact JSON array of the
# applies of <project> that still hold locks: running applies, parked applies
# with a worktree (unmerged work) and conflict/test-failed states. A merged
# green kept worktree holds nothing because its code is already in the base.
lock_holders() {
  local project="$1" exclude="${2:-}" f json='[]' ms parked wt
  [ -d "$BOSS_APPLIES_DIR" ] || { printf '[]\n'; return 0; }
  for f in "$BOSS_APPLIES_DIR"/*.json; do
    [ -f "$f" ] || continue
    [ -n "$exclude" ] && [ "$f" = "$exclude" ] && continue
    [ "$(jq -r '.project // empty' "$f" 2>/dev/null || true)" = "$project" ] || continue
    ms="$(jq -r '.merge_state // "none"' "$f" 2>/dev/null || printf none)"
    [ "$ms" = "done" ] && continue
    parked="$(jq -r '.parked // false' "$f" 2>/dev/null || printf false)"
    wt="$(jq -r '.worktree // empty' "$f" 2>/dev/null || true)"
    if [ "$parked" = "true" ] && [ -z "$wt" ]; then continue; fi
    json="$(printf '%s' "$json" | jq -c --arg f "$f" \
      --arg change "$(jq -r '.change // empty' "$f" 2>/dev/null || true)" \
      --arg project "$project" --arg merge_state "$ms" --arg worktree "$wt" \
      --argjson touches "$(jq -c '.touches // []' "$f" 2>/dev/null || printf '[]')" \
      --argjson declared "$(jq -r '.declared // false' "$f" 2>/dev/null || printf false)" \
      '. + [{change: $change, project: $project, touches: $touches,
             declared: $declared, merge_state: $merge_state,
             worktree: (if $worktree == "" then null else $worktree end),
             state_file: $f}]')"
  done
  printf '%s\n' "$json"
}

# lock_check <project> <change> <touches-json> <declared> [<exclude-state>] --
# compact JSON {change, conflict, holders, holder}. A candidate without a
# declaration is exclusive: it conflicts with any holder. If any holder is
# undeclared, a declared candidate waits too. Otherwise only intersecting lock
# sets conflict.
lock_check() {
  local project="$1" change="$2" touches="$3" declared="$4" exclude="${5:-}"
  local holders h ht hd conflict=false conflicts="[]"
  holders="$(lock_holders "$project" "$exclude")"
  while IFS= read -r h; do
    [ -n "$h" ] || continue
    ht="$(printf '%s' "$h" | jq -c '.touches')"
    hd="$(printf '%s' "$h" | jq -r '.declared')"
    if [ "$declared" != "true" ] || [ "$hd" != "true" ] || touches_overlap "$touches" "$ht"; then
      conflict=true
      conflicts="$(printf '%s' "$conflicts" | jq -c --argjson h "$h" '. + [$h]')"
    fi
  done < <(printf '%s' "$holders" | jq -c '.[]')
  jq -nc --arg change "$change" --argjson conflict "$conflict" \
    --argjson holders "$conflicts" \
    '{change: $change, conflict: $conflict, holders: $holders,
      holder: ($holders[0] // null)}'
}

# free_mem_mb -- MemAvailable from BOSS_MEMINFO_FILE (/proc/meminfo) in MB, or
# nothing when the file is missing/unreadable or carries no MemAvailable line.
free_mem_mb() {
  local kb
  [ -r "$BOSS_MEMINFO_FILE" ] || return 0
  kb="$(awk '/^MemAvailable:/ {print $2; exit}' "$BOSS_MEMINFO_FILE" 2>/dev/null || true)"
  [ -n "$kb" ] || return 0
  printf '%s\n' "$(( kb / 1024 ))"
}

# load_1min -- the 1-minute load average as a decimal, read from
# BOSS_LOADAVG_FILE (/proc/loadavg) and otherwise from 'uptime'; nothing when
# neither source yields a value.
load_1min() {
  local first up
  if [ -r "$BOSS_LOADAVG_FILE" ]; then
    read -r first _ <"$BOSS_LOADAVG_FILE" 2>/dev/null || true
    if [ -n "${first:-}" ]; then
      printf '%s\n' "$first"
      return 0
    fi
  fi
  command -v uptime >/dev/null 2>&1 || return 0
  up="$(uptime 2>/dev/null || true)"
  first="$(printf '%s' "$up" | sed -n 's/.*load average[s]*:[[:space:]]*\([0-9.][0-9.]*\).*/\1/p')"
  [ -n "$first" ] && printf '%s\n' "$first"
  return 0
}

# resource_warning -- one-line, non-blocking notice for 'boss dispatch' naming
# every resource whose threshold is reached: open applies >=
# BOSS_DISPATCH_MAX_APPLIES, free memory < BOSS_DISPATCH_MIN_FREE_MB, 1-minute
# load >= BOSS_DISPATCH_MAX_LOAD. Prints nothing when every value is within
# budget or cannot be measured. Never fails.
resource_warning() {
  local parts="" n free load
  n="$(open_apply_count)"
  if [ -n "$n" ] && [ "$n" -ge "$BOSS_DISPATCH_MAX_APPLIES" ] 2>/dev/null; then
    parts="open applies: $n (threshold $BOSS_DISPATCH_MAX_APPLIES)"
  fi
  free="$(free_mem_mb)"
  if [ -n "$free" ] && [ "$free" -lt "$BOSS_DISPATCH_MIN_FREE_MB" ] 2>/dev/null; then
    parts="${parts:+$parts; }free memory: ${free}MB below ${BOSS_DISPATCH_MIN_FREE_MB}MB"
  fi
  load="$(load_1min)"
  if [ -n "$load" ] && awk -v l="$load" -v m="$BOSS_DISPATCH_MAX_LOAD" 'BEGIN { exit !(l >= m) }' 2>/dev/null; then
    parts="${parts:+$parts; }1-min load: $load at or above $BOSS_DISPATCH_MAX_LOAD"
  fi
  [ -n "$parts" ] && printf 'resource warning: %s\n' "$parts"
  return 0
}

# run_with_deadline <seconds> <command> [args...] -- run a command and stop it
# after the deadline, keeping the command's exit status. GNU/compatible
# 'timeout' (with '--kill-after' via '-k') is used when present; macOS ships
# neither it nor a coreutils build, so a Python process-group watchdog enforces
# the deadline there. A deadline is always reported as 124, never as the
# command's own non-zero status, and the whole process group is terminated so
# test workers cannot survive. Callers must not silently skip work when
# 'timeout' is missing - a skipped integration test reads as not_run.
run_with_deadline() {
  local secs="$1" rc
  shift
  case "$secs" in
    ''|*[!0-9]*) secs=300 ;;
  esac
  if command -v timeout >/dev/null 2>&1; then
    # -k 5 sends KILL five seconds after TERM. A command that ignores TERM then
    # exits 137; map that to the deadline status too.
    timeout -k 5 "$secs" "$@"
    rc=$?
    [ "$rc" -eq 137 ] && rc=124
    return "$rc"
  fi
  if command -v gtimeout >/dev/null 2>&1; then
    gtimeout -k 5 "$secs" "$@"
    rc=$?
    [ "$rc" -eq 137 ] && rc=124
    return "$rc"
  fi
  # 0 has always meant "no deadline" in the timeout paths; keep that.
  if [ "$secs" -eq 0 ] 2>/dev/null; then
    "$@"
    return $?
  fi
  # A subshell watchdog cannot kill a process group portably (neither bash 3.2
  # nor macOS has job control for it), so Python does the wait from the parent:
  # start_new_session gives the command its own group, killpg reaches workers.
  python3 - "$secs" "$@" <<'PY'
import os
import signal
import subprocess
import sys

secs = int(sys.argv[1])
proc = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    proc.wait(timeout=secs)
except subprocess.TimeoutExpired:
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(proc.pid, sig)
        except ProcessLookupError:
            break
        try:
            proc.wait(timeout=5)
            break
        except subprocess.TimeoutExpired:
            continue
    # Reap the direct child even when a worker stays unkillable.
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        pass
    sys.exit(124)
rc = proc.returncode
sys.exit(rc if rc >= 0 else 128 - rc)
PY
}

# test_log_file <change> [<label>] -- a fresh log path for one test run, under
# BOSS_LOGS_DIR (or the temp dir when the log directory is not writable). The
# caller redirects both streams into it.
test_log_file() {
  local change="$1" label="${2:-test}" name
  name="$(normalize_name "$change")"
  [ -n "$name" ] || name="change"
  if mkdir -p "$BOSS_LOGS_DIR" 2>/dev/null; then
    # Keep the template ending in X: BSD/macOS mktemp rejects a suffix.
    mktemp "$BOSS_LOGS_DIR/$name-$label-XXXXXXXX" 2>/dev/null && return 0
  fi
  mktemp "${TMPDIR:-/tmp}/boss-$name-$label-XXXXXXXX" 2>/dev/null
}

# test_command_token_available <root> <token> -- whether one program or script
# token can be resolved, relative scripts against <root>.
test_command_token_available() {
  local root="$1" prog="$2"
  case "$prog" in
    ""|*=*) return 0 ;;
    /*) [ -x "$prog" ] ;;
    */*) [ -x "$root/$prog" ] ;;
    *) command -v "$prog" >/dev/null 2>&1 ;;
  esac
}

# test_command_available <root> <command> -- whether the command's program (and
# a script operand behind common wrappers such as nice, taskset, timeout, env
# or bash) can be resolved. Relative script paths are checked against <root>,
# where test_gate_run executes them; plain programs are checked against PATH.
# A missing command must be reported as test_command_missing, never as a red
# timeout/fail.
test_command_available() {
  local root="$1" cmd="$2" tok i n=0
  local -a toks=()
  [ -n "$cmd" ] || return 1
  # Word splitting is sufficient for the runtime's own configured commands.
  # shellcheck disable=SC2086
  set -- $cmd
  while [ $# -gt 0 ]; do toks+=("$1"); shift; done
  while [ "$n" -lt "${#toks[@]}" ]; do
    tok="${toks[$n]}"
    n=$((n + 1))
    case "$tok" in
      ""|*=*) continue ;;
      nice)
        command -v nice >/dev/null 2>&1 || return 1
        if [ "$n" -lt "${#toks[@]}" ] && [ "${toks[$n]}" = "-n" ]; then n=$((n + 2)); fi
        continue
        ;;
      taskset)
        command -v taskset >/dev/null 2>&1 || return 1
        if [ "$n" -lt "${#toks[@]}" ]; then
          case "${toks[$n]}" in -c|--cpu-list) n=$((n + 2)) ;; -*) n=$((n + 1)) ;; esac
        fi
        continue
        ;;
      timeout)
        command -v timeout >/dev/null 2>&1 || return 1
        while [ "$n" -lt "${#toks[@]}" ]; do
          case "${toks[$n]}" in
            -k|-s|--kill-after|--signal) n=$((n + 2)) ;;
            -*) n=$((n + 1)) ;;
            *) break ;;
          esac
        done
        # Skip the duration argument, then resolve the wrapped command.
        [ "$n" -lt "${#toks[@]}" ] && n=$((n + 1))
        continue
        ;;
      env)
        command -v env >/dev/null 2>&1 || return 1
        while [ "$n" -lt "${#toks[@]}" ]; do
          case "${toks[$n]}" in
            -*|*=*) n=$((n + 1)) ;;
            *) break ;;
          esac
        done
        continue
        ;;
      bash|sh|zsh)
        command -v "$tok" >/dev/null 2>&1 || return 1
        while [ "$n" -lt "${#toks[@]}" ]; do
          case "${toks[$n]}" in
            -c)
              # A shell string cannot be resolved reliably; the shell itself
              # exists, which is the best preflight answer available.
              return 0
              ;;
            -*) n=$((n + 1)) ;;
            *) break ;;
          esac
        done
        continue
        ;;
      *)
        test_command_token_available "$root" "$tok"
        return $?
        ;;
    esac
  done
  return 1
}

# test_gate_run <root> <command> <timeout-seconds> <log-file> -- run the
# project's test command in <root>, capture both streams to <log-file>, and
# print pass, fail or timeout.
test_gate_run() {
  local root="$1" cmd="$2" secs="$3" log="$4" rc
  # Close the suite-lock fd in the test child so a killed boss process releases
  # the lock instead of leaving the test process holding it.
  ( cd "$root" && exec 9>&-; run_with_deadline "$secs" bash -c "$cmd" ) >"$log" 2>&1
  rc=$?
  case "$rc" in
    0) printf 'pass' ;;
    124) printf 'timeout' ;;
    *) printf 'fail' ;;
  esac
}

# test_output_tail <log-file> [<lines>] -- the last <lines> (default 40) of a
# test log, bounded so the apply state stays small.
test_output_tail() {
  local log="$1" lines="${2:-40}"
  [ -f "$log" ] || return 0
  tail -n "$lines" "$log" 2>/dev/null || true
}

# test_executed_count <log-file> -- the number of executed tests parsed from the
# usual reporters, or empty when the output carries no count. Zero is a real
# count: a gate that ran nothing must not read as green evidence.
test_executed_count() {
  local log="$1" count
  [ -f "$log" ] || return 0
  # unittest: "Ran 12 tests in 0.4s" (also "Ran 0 tests").
  count="$(sed -n 's/^Ran \([0-9][0-9]*\) tests\?.*/\1/p' "$log" 2>/dev/null | tail -n 1)"
  if [ -n "$count" ]; then printf '%s' "$count"; return 0; fi
  # TAP plan: "1..12".
  count="$(sed -n 's/^1\.\.\([0-9][0-9]*\)[[:space:]]*$/\1/p' "$log" 2>/dev/null | tail -n 1)"
  if [ -n "$count" ]; then printf '%s' "$count"; return 0; fi
  # pytest, jest and similar summaries: "42 passed", "42 tests passed".
  count="$(grep -Eo '[0-9]+ (tests? )?passed' "$log" 2>/dev/null \
    | grep -Eo '^[0-9]+' | tail -n 1)"
  if [ -n "$count" ]; then printf '%s' "$count"; return 0; fi
  # Node test runner: "# tests 42" or "tests 42".
  count="$(sed -n 's/^#\?[[:space:]]*tests[[:space:]][[:space:]]*\([0-9][0-9]*\).*/\1/p' "$log" 2>/dev/null | tail -n 1)"
  if [ -n "$count" ]; then printf '%s' "$count"; return 0; fi
  # Jest summary: "Tests:       42 passed".
  count="$(sed -n 's/^Tests:[[:space:]]*\([0-9][0-9]*\) passed.*/\1/p' "$log" 2>/dev/null | tail -n 1)"
  if [ -n "$count" ]; then printf '%s' "$count"; return 0; fi
  return 0
}

# waiter_alive <pid> -- 0 when pid is a running boss-waiter. The script runs
# under bash, so comm= is "bash"; the command line carries the script name.
# Prefers 'ps'; without it (slim container) it falls back to a live pid plus a
# matching command line in /proc, so a reused pid is still not accepted.
waiter_alive() {
  local pid="$1" args
  [ -n "$pid" ] && [ "$pid" != "null" ] || return 1
  if command -v ps >/dev/null 2>&1; then
    ps -p "$pid" -o args= 2>/dev/null | grep -qE '(^|/)boss-waiter( |$)' && return 0
    return 1
  fi
  kill -0 "$pid" 2>/dev/null || return 1
  [ -r "/proc/$pid/cmdline" ] || return 1
  args="$(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null || true)"
  printf '%s' "$args" | grep -qE '(^|/)boss-waiter( |$)'
}

# kill_waiter <pid> -- stop a running waiter, if the pid really is a
# boss-waiter. Sends TERM, waits briefly, escalates to KILL and verifies the
# process is gone; returns nonzero only when a waiter survives.
kill_waiter() {
  local pid="$1" grace="${BOSS_WAITER_STOP_GRACE_S:-2}" ticks i=0
  [ -n "$pid" ] && [ "$pid" != "null" ] || return 0
  if ! waiter_alive "$pid"; then
    return 0
  fi
  kill "$pid" 2>/dev/null || true
  ticks="$(awk -v g="$grace" 'BEGIN { n = int(g / 0.05); if (n < 1) n = 1; print n }' 2>/dev/null || printf 20)"
  case "$ticks" in ''|*[!0-9]*) ticks=20 ;; esac
  while [ "$i" -lt "$ticks" ]; do
    waiter_alive "$pid" || return 0
    sleep 0.05
    i=$((i + 1))
  done
  if waiter_alive "$pid"; then
    kill -9 "$pid" 2>/dev/null || true
    i=0
    while [ "$i" -lt 40 ]; do
      waiter_alive "$pid" || return 0
      sleep 0.05
      i=$((i + 1))
    done
  fi
  ! waiter_alive "$pid"
}

# detach_waiter <state-file> -- start the waiter detached from this process so
# it survives the dispatch command. Uses setsid (own session) when available,
# then nohup (macOS), and as a last resort a plain background process with a
# warning (a slim container should run with an init that reaps it).
# BIN_DIR is set by the caller (bin/boss).
detach_waiter() {
  local state_file="$1"
  if command -v setsid >/dev/null 2>&1; then
    setsid -f "$BIN_DIR/boss-waiter" "$state_file" >/dev/null 2>&1
  elif command -v nohup >/dev/null 2>&1; then
    nohup "$BIN_DIR/boss-waiter" "$state_file" >/dev/null 2>&1 &
  else
    log "warning: neither setsid nor nohup available; starting the waiter as a background process"
    "$BIN_DIR/boss-waiter" "$state_file" >/dev/null 2>&1 &
    disown 2>/dev/null || true
  fi
}

# --- ACP supervisor helpers ----------------------------------------------
# The ACP transport has no Herdr agent to ask about liveness. Its supervisor
# process is the running apply; everything below is keyed on the state file so
# the boss commands and the supervisor agree on socket, transcript and pid.

# acp_pid_alive <pid> -- 0 when pid is a living boss-acp supervisor. The
# wrapper execs python3, so the command line carries boss_acp.py, not boss-acp.
acp_pid_alive() {
  local pid="$1" args
  [ -n "$pid" ] && [ "$pid" != "null" ] || return 1
  if command -v ps >/dev/null 2>&1; then
    args="$(ps -p "$pid" -o args= 2>/dev/null || true)"
    printf '%s' "$args" | grep -qE '(^|/)(boss-acp|boss_acp\.py)( |$)'
    return $?
  fi
  kill -0 "$pid" 2>/dev/null || return 1
  [ -r "/proc/$pid/cmdline" ] || return 1
  args="$(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null || true)"
  printf '%s' "$args" | grep -qE '(^|/)(boss-acp|boss_acp\.py)( |$)'
}

# acp_supervisor_pid <state-file> -- the recorded pid, or nothing.
acp_supervisor_pid() {
  jq -r '.acp.supervisor_pid // empty' "$1" 2>/dev/null || true
}

# acp_supervisor_alive <state-file> -- 0 when the apply's supervisor lives.
acp_supervisor_alive() {
  local pid
  pid="$(acp_supervisor_pid "$1")"
  acp_pid_alive "$pid"
}

# effective_waiter_pid <state-file> -- the pid whose liveness says whether the
# apply is watched: the ACP supervisor for an ACP apply, else waiter_pid. One
# rule for the per-apply and the aggregate status view.
effective_waiter_pid() {
  local f="$1" pid
  if acp_is_acp "$f"; then
    pid="$(acp_supervisor_pid "$f")"
    if [ -n "$pid" ]; then
      printf '%s' "$pid"
      return 0
    fi
  fi
  jq -r '.waiter_pid // empty' "$f" 2>/dev/null || true
}

# effective_waiter_alive <state-file> -- 0 when the effective waiter lives.
effective_waiter_alive() {
  local f="$1"
  if acp_is_acp "$f"; then
    acp_supervisor_alive "$f"
  else
    waiter_alive "$(effective_waiter_pid "$f")"
  fi
}

# acp_is_acp <state-file> -- 0 for an ACP apply (old state files are native).
acp_is_acp() {
  [ "$(jq -r '.transport // "herdr"' "$1" 2>/dev/null || printf herdr)" = "acp" ]
}

# acp_control_send <socket> <json> [<timeout-seconds>] -- send one control
# command and print the one-line JSON response. python3 is a hard prerequisite
# of the runtime, so no socat/nc is needed. Returns 1 when the socket cannot be
# reached; the response then carries connect_failed.
acp_control_send() {
  local socket="$1" payload="$2" timeout="${3:-30}"
  python3 - "$socket" "$payload" "$timeout" <<'PY'
import json, socket, sys
path, payload, timeout = sys.argv[1], sys.argv[2], float(sys.argv[3])
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(timeout)
try:
    s.connect(path)
except OSError as exc:
    print(json.dumps({"ok": False, "error": "connect_failed", "message": str(exc)}))
    sys.exit(1)
try:
    s.sendall((payload + "\n").encode())
except OSError as exc:
    print(json.dumps({"ok": False, "error": "send_failed", "message": str(exc)}))
    sys.exit(1)
buf = b""
while b"\n" not in buf:
    chunk = s.recv(65536)
    if not chunk:
        break
    buf += chunk
s.close()
line = buf.split(b"\n", 1)[0].decode(errors="replace")
try:
    print(json.dumps(json.loads(line)))
except Exception:
    print(json.dumps({"ok": False, "error": "bad_response", "message": line}))
PY
}

# acp_update_state <state-file> <jq-filter> -- atomic read-modify-write of the
# state with the same directory lock the bash writers use. Used by the boss
# commands to mark a dead supervisor or an interrupted ACP turn.
acp_update_state() {
  local f="$1" filter="$2" lock tmp acquired=0
  shift 2
  lock="$(state_lock "$f")"
  if lock_acquire "$lock"; then acquired=1; else log "warning: state lock busy for $f; writing without it"; fi
  tmp="$(mktemp)"
  if jq "$@" "$filter" "$f" >"$tmp" 2>/dev/null; then
    mv "$tmp" "$f"
  else
    rm -f "$tmp"
  fi
  [ "$acquired" -eq 1 ] && lock_release "$lock"
  return 0
}

# acp_report_dead <state-file> -- free the slot of an ACP apply whose
# supervisor is gone and wake the boss exactly once. A parked apply stays
# quiet. Liveness other than this call is a pure read.
acp_report_dead() {
  local f="$1" reported change project pid
  [ -f "$f" ] || return 0
  acp_is_acp "$f" || return 0
  reported="$(jq -r '.acp.dead_reported // false' "$f" 2>/dev/null || printf false)"
  [ "$reported" = "true" ] && return 0
  pid="$(acp_supervisor_pid "$f")"
  acp_pid_alive "$pid" && return 0
  [ "$(jq -r '.parked // false' "$f" 2>/dev/null || printf false)" = "true" ] && return 0
  change="$(jq -r '.change // empty' "$f" 2>/dev/null || true)"
  project="$(jq -r '.project // empty' "$f" 2>/dev/null || true)"
  acp_update_state "$f" '.acp.dead_reported = true | .acp.phase = "failed"
    | .acp.supervisor_pid = null | .last_state = "failed"
    | .last_state_at = (now | strftime("%Y-%m-%dT%H:%M:%S%z"))'
  append_event "$(events_file_for "$project" "$change")" acp_exit \
    "$(jq -nc --arg c "$change" --arg p "$project" --arg r "supervisor_gone" \
      '{change: $c, project: $p, reason: $r}')" \
    || true
  # The wake must not block a foreground status/dispatch command while the
  # dispatcher is unreachable, so it runs detached like the native waiter.
  detach_acp_event "$f" lost failed \
    "Apply $change in $project: failed (the ACP supervisor exited). Next step: boss status $change"
  return 0
}

# detach_acp_event <state-file> <event> <state> <text> -- run the wake path in
# the background. Without a bin directory (a library-only invocation) the wake
# is sent inline; the supervisor's own wakes always use acp-event directly.
detach_acp_event() {
  local f="$1" event="$2" st="$3" text="$4" bin="${BIN_DIR:-}"
  if [ -z "$bin" ] || [ ! -x "$bin/boss" ]; then
    local change project
    change="$(jq -r '.change // empty' "$f" 2>/dev/null || true)"
    project="$(jq -r '.project // empty' "$f" 2>/dev/null || true)"
    append_event "$(events_file_for "$project" "$change")" "$event" \
      "$(jq -nc --arg c "$change" --arg p "$project" --arg s "$st" --arg t "$text" \
        '{change: $c, project: $p, transport: "acp", state: $s, text: $t}')" \
      || true
    boss_deliver "$f" "$text" "$st" || true
    return 0
  fi
  if command -v nohup >/dev/null 2>&1; then
    nohup "$bin/boss" acp-event "$f" "$event" "$st" "$text" >/dev/null 2>&1 &
    disown 2>/dev/null || true
  else
    "$bin/boss" acp-event "$f" "$event" "$st" "$text" >/dev/null 2>&1 &
    disown 2>/dev/null || true
  fi
  return 0
}

# --- Apply ownership, process reaping and session cleanup -----------------

# new_apply_token <project> -- a unique ownership marker for one apply. The
# project hash prefix lets doctor attribute marker-only orphans to a project
# without matching generic process names.
new_apply_token() {
  local project="${1:-}" hash="000000000000" rand
  if [ -n "$project" ]; then
    hash="$(sha1_hex "$(canonical_path "$project")" 2>/dev/null || sha1_hex "$project" 2>/dev/null || true)"
    hash="$(printf '%s' "${hash:-000000000000}" | cut -c1-12)"
  fi
  rand="$(python3 -c 'import secrets; print(secrets.token_hex(12))' 2>/dev/null || true)"
  [ -n "$rand" ] || rand="$(date +%s)-$$-${RANDOM:-0}"
  printf 'boss-%s-%s\n' "$hash" "$rand"
}

# state_ownership_token <state-file> -- the recorded marker, or empty.
state_ownership_token() {
  jq -r '.ownership.token // empty' "$1" 2>/dev/null || true
}

# state_record_session <state-file> <session-id> [<role>] -- append a session
# id to the apply's ownership history without duplicating an identical entry.
state_record_session() {
  local f="$1" sid="${2:-}" role="${3:-apply}" lock tmp acquired=0 at
  [ -n "$sid" ] && [ "$sid" != "null" ] || return 0
  [ -f "$f" ] || return 0
  lock="$(state_lock "$f")"
  if lock_acquire "$lock"; then acquired=1; fi
  tmp="$(mktemp)"
  at="$(now_iso)"
  if jq --arg id "$sid" --arg role "$role" --arg at "$at" '
      .ownership = ((.ownership // {}) | if (.sessions | type) == "array" then . else .sessions = [] end)
      | .ownership.sessions = (((.ownership.sessions // [])
          | map(select((.id // "") != $id or (.role // "") != $role)))
        + [{id: $id, role: $role, recorded_at: $at}])
    ' "$f" >"$tmp" 2>/dev/null; then
    mv "$tmp" "$f"
  else
    rm -f "$tmp"
    return 1
  fi
  [ "$acquired" -eq 1 ] && lock_release "$lock"
  return 0
}

# state_sessions_cleanup_ids <state-file> -- every recorded OpenCode session
# id of an apply (ownership history plus legacy .acp.session_id), unique.
state_sessions_cleanup_ids() {
  jq -r '
    ([ (.ownership.sessions // [])[]?.id, .acp.session_id // empty,
       (if .session_id != null then .session_id else empty end) ]
     | map(select(. != null and . != "" and . != "null"))
     | unique | .[]) // empty' "$1" 2>/dev/null || true
}

# state_is_opencode_backed <state-file> -- whether the recorded session ids
# belong to OpenCode rather than another agent.
state_is_opencode_backed() {
  jq -e '
    ((.opencode_version // null) != null)
    or ((.kind // "") == "opencode")
    or (((.runner // "") | tostring | ascii_downcase | contains("opencode")))
    or (((.acp.command // "") | tostring | ascii_downcase | contains("opencode")))
    or ((((.ownership.sessions // []) | length) > 0) and ((.transport // "herdr") == "herdr") and ((.kind // "") == ""))
  ' "$1" >/dev/null 2>&1
}

# state_mark_cleanup_incomplete <state-file> <mode> <error> <residuals-json>
# [<backup-branch>] -- keep retryable residuals in the state after a failed
# cleanup; the state is never deleted while this record exists.
state_mark_cleanup_incomplete() {
  local f="$1" mode="$2" error="$3" residuals="${4:-}" backup="${5:-}"
  [ -f "$f" ] || return 0
  [ -n "$residuals" ] || residuals='{}'
  if ! printf '%s' "$residuals" | jq -e . >/dev/null 2>&1; then
    residuals='{}'
  fi
  acp_update_state "$f" '
    .cleanup = {
      state: "incomplete",
      mode: $mode,
      last_error: $error,
      residuals: $residuals,
      at: (now | strftime("%Y-%m-%dT%H:%M:%S%z"))
    } + (if $backup == "" then {} else {backup_branch: $backup} end)
  ' --arg mode "$mode" --arg error "$error" --argjson residuals "$residuals" --arg backup "$backup"
}

# state_clear_cleanup <state-file> -- drop the incomplete-cleanup record.
state_clear_cleanup() {
  local f="$1"
  [ -f "$f" ] || return 0
  acp_update_state "$f" 'del(.cleanup)'
}

# state_owned_pids_csv <state-file> -- recorded supervisor/child pids for the
# legacy fallback (without a marker) and for descendant discovery.
state_owned_pids_csv() {
  jq -r '[.acp.supervisor_pid, .acp.child_pid]
    | map(select(. != null and . != "" and . != "null") | tostring)
    | unique | join(",")' "$1" 2>/dev/null || true
}

boss_process_list_raw() {
  local py out rc=0
  py="$(boss_process_py)"
  if [ -z "$py" ] || [ ! -f "$py" ]; then
    printf '{"ok":false,"discovery_error":"boss_process.py missing","owned_count":0,"owned":[],"skipped_shared":[]}\n'
    return 1
  fi
  out="$(python3 "$py" list "$@" 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$out" ] || ! printf '%s' "$out" | jq -e . >/dev/null 2>&1; then
    if [ "$rc" -ne 0 ] && printf '%s' "$out" | jq -e '.ok == false' >/dev/null 2>&1; then
      printf '%s\n' "$out"
    else
      printf '{"ok":false,"discovery_error":"process discovery unavailable","owned_count":0,"owned":[],"skipped_shared":[]}\n'
    fi
    return 1
  fi
  printf '%s\n' "$out"
}

boss_process_reap_raw() {
  local py out rc=0
  py="$(boss_process_py)"
  if [ -z "$py" ] || [ ! -f "$py" ]; then
    printf '{"ok":false,"discovery_error":"boss_process.py missing","stopped":[],"survivors":[{"pid":0,"cmd":"boss_process.py missing","evidence":"reaper_missing"}],"skipped_shared":[],"owned_count":0}\n'
    return 1
  fi
  out="$(python3 "$py" reap "$@" 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$out" ] || ! printf '%s' "$out" | jq -e . >/dev/null 2>&1; then
    if [ "$rc" -ne 0 ] && printf '%s' "$out" | jq -e '.ok == false' >/dev/null 2>&1; then
      printf '%s\n' "$out"
    else
      printf '{"ok":false,"discovery_error":"process discovery unavailable","stopped":[],"survivors":[{"pid":0,"cmd":"process discovery unavailable","evidence":"discovery_error"}],"skipped_shared":[],"owned_count":0}\n'
    fi
    return 1
  fi
  printf '%s\n' "$out"
}

# state_reap_list_json <state-file> -- list processes owned by an apply.
state_reap_list_json() {
  local f="$1" token pids wt
  token="$(state_ownership_token "$f")"
  pids="$(state_owned_pids_csv "$f")"
  wt="$(jq -r '.worktree // empty' "$f" 2>/dev/null || true)"
  if [ -n "$token" ]; then
    if [ -n "$pids" ]; then
      boss_process_list_raw --token "$token" --pids "$pids"
    else
      boss_process_list_raw --token "$token"
    fi
  elif [ -n "$pids" ] && [ -n "$wt" ]; then
    boss_process_list_raw --pids "$pids" --pid-match acp --worktree "$wt"
  elif [ -n "$pids" ]; then
    boss_process_list_raw --pids "$pids" --pid-match acp
  elif [ -n "$wt" ]; then
    boss_process_list_raw --worktree "$wt"
  else
    printf '{"owned_count":0,"owned":[],"skipped_shared":[]}\n'
  fi
}

# state_reap_json <state-file> [<grace>] -- reap every process owned by an
# apply (marker plus recorded pids; a legacy state without a marker falls back
# to its recorded pids and worktree directory).
state_reap_json() {
  local f="$1" grace="${2:-${BOSS_REAP_GRACE_S:-5}}" token pids wt
  token="$(state_ownership_token "$f")"
  pids="$(state_owned_pids_csv "$f")"
  wt="$(jq -r '.worktree // empty' "$f" 2>/dev/null || true)"
  if [ -n "$token" ]; then
    if [ -n "$pids" ]; then
      boss_process_reap_raw --token "$token" --pids "$pids" --grace "$grace"
    else
      boss_process_reap_raw --token "$token" --grace "$grace"
    fi
  elif [ -n "$pids" ] && [ -n "$wt" ]; then
    boss_process_reap_raw --pids "$pids" --pid-match acp --worktree "$wt" --grace "$grace"
  elif [ -n "$pids" ]; then
    boss_process_reap_raw --pids "$pids" --pid-match acp --grace "$grace"
  elif [ -n "$wt" ]; then
    boss_process_reap_raw --worktree "$wt" --grace "$grace"
  else
    printf '{"stopped":[],"survivors":[],"skipped_shared":[],"owned_count":0}\n'
  fi
}

# boss_stop_apply_owned <state-file> [<command>] -- stop the apply's complete
# owned process tree (graceful supervisor finish for ACP, TERM->wait->KILL and
# verification for all), setting BOSS_STOP_RESULT_JSON. Returns 1 when any
# process survives or the supervisor cannot be verified gone.
BOSS_STOP_RESULT_JSON='{"stopped":[],"survivors":[],"skipped_shared":[],"owned_count":0}'
boss_stop_apply_owned() {
  local f="$1" command="${2:-finish}" out survivors supervisor_left=0
  BOSS_STOP_RESULT_JSON='{"stopped":[],"survivors":[],"skipped_shared":[],"owned_count":0}'
  [ -f "$f" ] || return 0
  if acp_is_acp "$f"; then
    if ! acp_stop_supervisor "$f" "$command"; then
      supervisor_left=1
    fi
  else
    BOSS_STOP_RESULT_JSON="$(state_reap_json "$f" "${BOSS_REAP_GRACE_S:-5}")"
  fi
  out="${BOSS_STOP_RESULT_JSON:-}"
  if [ -z "$out" ] || ! printf '%s' "$out" | jq -e . >/dev/null 2>&1; then
    out='{"stopped":[],"survivors":[{"pid":0,"cmd":"stop_result_unavailable"}],"skipped_shared":[],"owned_count":0}'
    BOSS_STOP_RESULT_JSON="$out"
  fi
  survivors="$(printf '%s' "$out" | jq -r '.survivors // [] | length' 2>/dev/null || printf 1)"
  [ "$survivors" = "0" ] && [ "$supervisor_left" -eq 0 ]
}

# --- Verified worktree and branch removal ---------------------------------

# boss_git_common_dir <project> -- absolute git common directory, or empty.
boss_git_common_dir() {
  local project="$1" common
  common="$(git -C "$project" rev-parse --git-common-dir 2>/dev/null || true)"
  [ -n "$common" ] || return 1
  case "$common" in
    /*) canonical_path "$common" ;;
    *) canonical_path "$project/$common" ;;
  esac
}

# boss_worktree_canonical_ok <project> <worktree> <branch> -- 0 only for a
# canonical boss worktree path of this project. The expected path is derived
# from the project hash and the normalized change name; an arbitrary path is
# never eligible for rm -rf or verified removal.
boss_worktree_canonical_ok() {
  local project="$1" worktree="$2" branch="${3:-}" change expected_raw expected_canon
  local wt_canon project_canon
  [ -n "$project" ] && [ -n "$worktree" ] || return 1
  case "$branch" in
    refs/heads/boss/*) change="${branch#refs/heads/boss/}" ;;
    boss/*) change="${branch#boss/}" ;;
    *) change="$(basename "$worktree")" ;;
  esac
  change="$(normalize_name "$change")"
  [ -n "$change" ] || return 1
  wt_canon="$(canonical_path "$worktree")"
  expected_raw="$(canonical_path "$(worktree_path_for "$project" "$change")")"
  project_canon="$(canonical_path "$project")"
  expected_canon="$(canonical_path "$(worktree_path_for "$project_canon" "$change")")"
  [ "$wt_canon" = "$expected_raw" ] || [ "$wt_canon" = "$expected_canon" ]
}

# boss_git_worktree_registered <project> <path> -- 0 when git worktree list
# still records the path (either the literal or canonical spelling).
boss_git_worktree_registered() {
  local project="$1" path="$2" wt_canon line entry entry_canon
  wt_canon="$(canonical_path "$path")"
  while IFS= read -r line; do
    case "$line" in
      "worktree "*)
        entry="${line#worktree }"
        entry_canon="$(canonical_path "$entry")"
        if [ "$entry" = "$path" ] || [ "$entry_canon" = "$wt_canon" ]; then
          return 0
        fi
        ;;
    esac
  done < <(git -C "$project" worktree list --porcelain 2>/dev/null || true)
  return 1
}

# boss_git_worktree_admin_remove_target <project> <worktree> -- remove only
# the git admin directory whose gitdir points at this worktree's .git, never a
# repo-wide prune and never another project's registration.
boss_git_worktree_admin_remove_target() {
  local project="$1" worktree="$2" common admin gitdir target_dir wt_canon
  common="$(boss_git_common_dir "$project" 2>/dev/null || true)"
  [ -n "$common" ] && [ -d "$common/worktrees" ] || return 0
  wt_canon="$(canonical_path "$worktree")"
  for admin in "$common/worktrees"/*; do
    [ -d "$admin" ] || continue
    [ -f "$admin/gitdir" ] || continue
    gitdir="$(head -n 1 "$admin/gitdir" 2>/dev/null | sed -e 's/^gitdir:[[:space:]]*//' -e 's/[[:space:]]*$//')"
    [ -n "$gitdir" ] || continue
    target_dir="$(dirname "$(canonical_path "$gitdir")")"
    if [ "$target_dir" = "$wt_canon" ]; then
      rm -rf -- "$admin" 2>/dev/null || true
    fi
  done
}

# boss_worktree_remove_verified <project> <worktree> <branch> <workspace>
# [<state-file>] -- stop owned processes first, capture Herdr/git errors,
# remove the worktree and branch, verify directory/registration/branch absence
# and print structured facts:
# {worktree_removed, branch_removed, worktree_present, branch_present,
#  herdr_removed, detail}. Never runs a global 'git worktree prune' and only
# uses rm -rf on a verified canonical boss worktree path of this project.
boss_worktree_remove_verified() {
  local project="$1" worktree="$2" branch="${3:-}" workspace="${4:-}" state_file="${5:-}"
  local wt_canon wt_root project_canon hash_raw hash_canon detail="" herdr_removed=false
  local out out2 rc worktree_present=false branch_present=false
  local canonical_ok=0 common="" wt_common=""
  project_canon="$(canonical_path "$project")"
  wt_canon="$(canonical_path "$worktree")"
  wt_root="$(canonical_path "$BOSS_WORKTREES_DIR")"
  hash_raw="$(sha1_hex "$project" 2>/dev/null || true)"
  hash_canon="$(sha1_hex "$project_canon" 2>/dev/null || true)"
  if [ -n "$worktree" ]; then
    case "$wt_canon/" in
      "$wt_root/$hash_raw/"*|"$wt_root/$hash_canon/"*) canonical_ok=1 ;;
    esac
  fi
  if [ "$canonical_ok" -eq 1 ] && boss_worktree_canonical_ok "$project" "$worktree" "$branch"; then
    canonical_ok=1
  else
    canonical_ok=0
  fi
  if [ "$canonical_ok" -ne 1 ]; then
    detail="not a canonical boss worktree path for this project"
  fi
  # Stop the apply's owned tree first; never remove a worktree under a live
  # process that could still write into it.
  if [ -n "$state_file" ] && [ -f "$state_file" ]; then
    if ! boss_stop_apply_owned "$state_file" finish; then
      detail="${detail:+$detail; }owned processes remain: $(printf '%s' "$BOSS_STOP_RESULT_JSON" | jq -c '.survivors // []' 2>/dev/null || printf '[]')"
      worktree_present=false
      [ -e "$worktree" ] && worktree_present=true
      boss_git_worktree_registered "$project" "$worktree" && worktree_present=true
      branch_present=false
      if [ -n "$branch" ] && git -C "$project" rev-parse --verify --quiet "refs/heads/$branch" >/dev/null 2>&1; then
        branch_present=true
      fi
      printf '%s' "$(jq -nc --argjson wr false --argjson br false \
        --argjson wp "$worktree_present" --argjson bp "$branch_present" \
        --argjson hr false --arg detail "$detail" \
        '{worktree_removed: $wr, branch_removed: $br, worktree_present: $wp,
          branch_present: $bp, herdr_removed: $hr, detail: $detail}')"
      return 1
    fi
  fi
  if [ "$canonical_ok" -ne 1 ]; then
    worktree_present=false
    [ -e "$worktree" ] && worktree_present=true
    boss_git_worktree_registered "$project" "$worktree" && worktree_present=true
    branch_present=false
    if [ -n "$branch" ] && git -C "$project" rev-parse --verify --quiet "refs/heads/$branch" >/dev/null 2>&1; then
      branch_present=true
    fi
    printf '%s' "$(jq -nc --argjson wp "$worktree_present" --argjson bp "$branch_present" --arg detail "$detail" \
      '{worktree_removed: false, branch_removed: false, worktree_present: $wp,
        branch_present: $bp, herdr_removed: false, detail: $detail}')"
    return 1
  fi

  common="$(boss_git_common_dir "$project" 2>/dev/null || true)"
  # Herdr removal is attempted first, but its failure is not hidden: git and
  # the filesystem checks below still run and the detail names the error.
  HERDR_WORKTREE_REMOVE_OUTPUT=""
  if herdr_worktree_remove "$project" "$worktree" "$workspace"; then
    herdr_removed=true
  else
    detail="${detail:+$detail; }herdr_remove_failed: ${HERDR_WORKTREE_REMOVE_OUTPUT:-unknown}"
  fi

  # git worktree remove (with a second force path after unlock). A failed git
  # removal is kept as a residual fact: the canonical rm -rf fallback is only
  # used after git itself accepted the removal, never to mask a git failure.
  local git_remove_failed=0
  if [ -d "$worktree" ] || boss_git_worktree_registered "$project" "$worktree"; then
    out="$(git -C "$project" worktree remove --force "$worktree" 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ]; then
      git -C "$project" worktree unlock "$worktree" >/dev/null 2>&1 || true
      out2="$(git -C "$project" worktree remove --force --force "$worktree" 2>&1)"
      rc=$?
      if [ "$rc" -ne 0 ]; then
        git_remove_failed=1
        out="$(printf '%s' "$out" | tr '\n' ' ') ${out2:-}"
        detail="${detail:+$detail; }git_worktree_remove_failed: ${out:0:500}"
      fi
    fi
  fi

  # Verify the directory before any rm -rf fallback: canonical path, project
  # identity (git common dir from the worktree when it still exists).
  if [ "$git_remove_failed" -eq 0 ] && { [ -e "$worktree" ] || [ -L "$worktree" ]; }; then
    wt_common="$(git -C "$worktree" rev-parse --git-common-dir 2>/dev/null || true)"
    if [ -n "$wt_common" ]; then
      case "$wt_common" in
        /*) wt_common="$(canonical_path "$wt_common")" ;;
        *) wt_common="$(canonical_path "$worktree/$wt_common")" ;;
      esac
    fi
    if [ "$canonical_ok" -eq 1 ] && [ -n "$common" ] && [ -n "$wt_common" ] \
       && [ "$wt_common" = "$common" ]; then
      # rm -rf is only allowed once the canonical path and project hash and
      # basename have all been verified above.
      rm -rf -- "$wt_canon" 2>/dev/null || detail="${detail:+$detail; }rm_rf_failed"
    else
      detail="${detail:+$detail; }worktree_common_dir_mismatch"
    fi
  fi
  # Remove targeted stale metadata only (admin dir for this exact worktree)
  # when removal did not fail; never mask a git failure with metadata surgery.
  if [ "$git_remove_failed" -eq 0 ] \
     && { boss_git_worktree_registered "$project" "$worktree" || [ ! -e "$worktree" ]; }; then
    boss_git_worktree_admin_remove_target "$project" "$worktree"
  fi
  if [ -d "$(dirname "$wt_canon")" ] \
     && { [ "$(canonical_path "$(dirname "$wt_canon")")" = "$(canonical_path "$wt_root/$hash_raw")" ] \
          || [ "$(canonical_path "$(dirname "$wt_canon")")" = "$(canonical_path "$wt_root/$hash_canon")" ]; }; then
    rmdir "$(dirname "$wt_canon")" 2>/dev/null || true
  fi

  worktree_present=false
  if [ -e "$worktree" ] || [ -L "$worktree" ]; then worktree_present=true; fi
  if boss_git_worktree_registered "$project" "$worktree"; then worktree_present=true; fi
  branch_present=false
  if [ -n "$branch" ] && git -C "$project" rev-parse --verify --quiet "refs/heads/$branch" >/dev/null 2>&1; then
    branch_present=true
  fi

  # Only delete the branch after the worktree path and registration are gone.
  if [ "$worktree_present" = false ] && [ -n "$branch" ] && [ "$branch_present" = true ]; then
    out="$(git -C "$project" branch -D "$branch" 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ]; then
      detail="${detail:+$detail; }git_branch_delete_failed: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-500)"
    fi
    branch_present=false
    if git -C "$project" rev-parse --verify --quiet "refs/heads/$branch" >/dev/null 2>&1; then
      branch_present=true
    fi
  fi
  local worktree_removed=false branch_removed=false
  [ "$worktree_present" = false ] && worktree_removed=true
  if [ -z "$branch" ] || [ "$branch_present" = false ]; then branch_removed=true; fi
  if [ "$worktree_present" = true ] && [ -z "$detail" ]; then
    detail="worktree is still present"
  fi
  if [ "$branch_present" = true ] && [ -z "$detail" ]; then
    detail="branch is still present"
  fi
  if [ "$herdr_removed" = false ] && [ -z "$detail" ]; then
    detail="herdr removal failed"
  fi
  printf '%s' "$(jq -nc --argjson wr "$worktree_removed" --argjson br "$branch_removed" \
    --argjson wp "$worktree_present" --argjson bp "$branch_present" \
    --argjson hr "$herdr_removed" --arg detail "$detail" \
    '{worktree_removed: $wr, branch_removed: $br, worktree_present: $wp,
      branch_present: $bp, herdr_removed: $hr, detail: $detail}')"
  [ "$worktree_removed" = true ] && [ "$branch_removed" = true ] && [ "$herdr_removed" = true ]
}

# --- OpenCode session store helpers --------------------------------------

# opencode_session_list_json [<cwd>] -- list stored sessions once, bounded.
# Prints a compact JSON array and returns nonzero (fail closed) when listing
# fails or returns something other than a JSON array/object.
opencode_session_list_json() {
  local cwd="${1:-}" out rc=0 dir timeout
  dir="${cwd:-$PWD}"
  [ -d "$dir" ] || dir="${HOME:-/}"
  timeout="${BOSS_OPENCODE_SESSION_TIMEOUT_S:-30}"
  if ! command -v opencode >/dev/null 2>&1; then
    return 1
  fi
  out="$(cd "$dir" 2>/dev/null && run_with_deadline "$timeout" opencode session list --format json 2>/dev/null)" || rc=$?
  [ "$rc" -eq 0 ] || return 1
  [ -n "$out" ] || return 1
  if printf '%s' "$out" | jq -e 'type == "array"' >/dev/null 2>&1; then
    printf '%s' "$out" | jq -c '.'
    return 0
  fi
  if printf '%s' "$out" | jq -e '(.sessions | type) == "array"' >/dev/null 2>&1; then
    printf '%s' "$out" | jq -c '.sessions'
    return 0
  fi
  return 1
}

# opencode_session_error_not_found <text> -- 0 when an OpenCode API/CLI error
# means the session is already absent (404 / SessionNotFoundError). Cleanup
# treats that as already cleaned so retries converge.
opencode_session_error_not_found() {
  printf '%s' "$1" | grep -Eiq 'sessionnotfound|404|not[[:space:]_-]*found|no such session|does not exist'
}

# opencode_session_abort <id> [<cwd>] -- abort one session in the shared server.
# A not-found/404 response means the session is already gone and succeeds.
opencode_session_abort() {
  local id="$1" cwd="${2:-}" dir timeout rc=0 out
  dir="${cwd:-$PWD}"
  [ -d "$dir" ] || dir="${HOME:-/}"
  timeout="${BOSS_OPENCODE_SESSION_TIMEOUT_S:-30}"
  out="$( cd "$dir" 2>/dev/null || exit 1
    run_with_deadline "$timeout" opencode api post "/api/session/$id/abort" 2>&1 )" || rc=$?
  OPENCODE_SESSION_LAST_OUTPUT="$out"
  if [ "$rc" -ne 0 ] && opencode_session_error_not_found "$out"; then
    return 0
  fi
  return "$rc"
}

# opencode_session_delete <id> [<cwd>] -- delete one session from the store.
# A not-found/404 response means the session is already gone and succeeds.
opencode_session_delete() {
  local id="$1" cwd="${2:-}" dir timeout rc=0 out
  dir="${cwd:-$PWD}"
  [ -d "$dir" ] || dir="${HOME:-/}"
  timeout="${BOSS_OPENCODE_SESSION_TIMEOUT_S:-30}"
  out="$( cd "$dir" 2>/dev/null || exit 1
    run_with_deadline "$timeout" opencode session delete "$id" 2>&1 )" || rc=$?
  OPENCODE_SESSION_LAST_OUTPUT="$out"
  if [ "$rc" -ne 0 ] && opencode_session_error_not_found "$out"; then
    return 0
  fi
  return "$rc"
}

# opencode_sessions_cleanup_ids <cwd> <id>... -- stop processes carrying a
# recorded session id, skip ids already absent from a fresh session list,
# abort and delete the rest (treating not-found/404 as already cleaned), then
# verify absence with a final list. Prints a structured result and returns 1
# on any failure.
opencode_sessions_cleanup_ids() {
  local cwd="$1"; shift
  local ids_csv="" id abort_ok delete_ok cleaned='[]' failed='[]' remaining='[]'
  local reap_out reap_survivors list_out list_rc=0 initial_list initial_rc=0 error_text="" timeout
  if [ "$#" -eq 0 ]; then
    printf '{"ok":true,"cleaned":[],"failed":[],"remaining":[]}\n'
    return 0
  fi
  ids_csv="$(printf '%s\n' "$@" | paste -sd, - 2>/dev/null || printf '%s' "$*" | tr ' ' ',')"
  reap_out="$(boss_process_reap_raw --session-ids "$ids_csv" --grace "${BOSS_REAP_GRACE_S:-2}")"
  reap_survivors="$(printf '%s' "$reap_out" | jq -r '.survivors // [] | length' 2>/dev/null || printf 1)"
  if [ "$reap_survivors" != "0" ]; then
    printf '%s' "$reap_out" | jq -c --arg error "session processes survived" \
      '{ok:false,cleaned:[],failed:[{id:"",error:$error,processes: (.survivors // [])}],remaining:[]}' 2>/dev/null \
      || printf '{"ok":false,"cleaned":[],"failed":[{"id":"","error":"session processes survived"}],"remaining":[]}\n'
    return 1
  fi
  # The initial list also detects sessions that were already deleted (for
  # example by a previous cleanup whose worktree removal then failed).
  initial_list="$(opencode_session_list_json "$cwd")" || initial_rc=$?
  if [ "$initial_rc" -ne 0 ]; then
    printf '{"ok":false,"cleaned":[],"failed":[{"id":"","error":"session_list_failed"}],"remaining":[]}\n'
    return 1
  fi
  for id in "$@"; do
    [ -n "$id" ] || continue
    if ! printf '%s' "$initial_list" | jq -e --arg id "$id" \
        '[.[]? | select((.id // "") == $id)] | length > 0' >/dev/null 2>&1; then
      cleaned="$(printf '%s' "$cleaned" | jq -c --arg id "$id" '. + [$id]')"
      continue
    fi
    abort_ok=1
    delete_ok=1
    if ! opencode_session_abort "$id" "$cwd"; then
      abort_ok=0
      failed="$(printf '%s' "$failed" | jq -c --arg id "$id" --arg e "abort_failed" '. + [{id:$id,error:$e}]')"
      continue
    fi
    if ! opencode_session_delete "$id" "$cwd"; then delete_ok=0; fi
    if [ "$abort_ok" -eq 1 ] && [ "$delete_ok" -eq 1 ]; then
      cleaned="$(printf '%s' "$cleaned" | jq -c --arg id "$id" '. + [$id]')"
    else
      error_text=""
      [ "$abort_ok" -eq 1 ] || error_text="abort_failed"
      if [ "$delete_ok" -eq 0 ]; then
        error_text="${error_text:+$error_text,}delete_failed"
      fi
      failed="$(printf '%s' "$failed" | jq -c --arg id "$id" --arg e "$error_text" '. + [{id:$id,error:$e}]')"
    fi
  done
  # Verify absence with a fresh list; a list failure leaves the result failed
  # (fail closed, never claim the session is gone without proof).
  list_out="$(opencode_session_list_json "$cwd")" || list_rc=$?
  if [ "$list_rc" -ne 0 ]; then
    printf '%s' "$failed" | jq -e 'length > 0' >/dev/null 2>&1 \
      || failed="$(printf '%s' "$failed" | jq -c '. + [{id:"",error:"session_list_failed"}]')"
    printf '{"ok":false,"cleaned":%s,"failed":%s,"remaining":[]}\n' "$cleaned" "$failed"
    return 1
  fi
  for id in "$@"; do
    [ -n "$id" ] || continue
    if printf '%s' "$list_out" | jq -e --arg id "$id" \
        '[.[]? | select((.id // "") == $id)] | length > 0' >/dev/null 2>&1; then
      remaining="$(printf '%s' "$remaining" | jq -c --arg id "$id" '. + [$id]')"
      if ! printf '%s' "$failed" | jq -e --arg id "$id" \
          '[.[]? | select((.id // "") == $id)] | length > 0' >/dev/null 2>&1; then
        failed="$(printf '%s' "$failed" | jq -c --arg id "$id" '. + [{id:$id,error:"still_present"}]')"
      fi
    fi
  done
  if [ "$(printf '%s' "$failed" | jq 'length' 2>/dev/null || printf 1)" = "0" ] \
     && [ "$(printf '%s' "$remaining" | jq 'length' 2>/dev/null || printf 1)" = "0" ]; then
    printf '{"ok":true,"cleaned":%s,"failed":[],"remaining":[]}\n' "$cleaned"
    return 0
  fi
  printf '{"ok":false,"cleaned":%s,"failed":%s,"remaining":%s}\n' "$cleaned" "$failed" "$remaining"
  return 1
}

# opencode_apply_sessions_cleanup <state-file> -- abort/delete every recorded
# session of an OpenCode-backed apply and verify absence. Prints JSON.
opencode_apply_sessions_cleanup() {
  local f="$1" ids=() id cwd project worktree
  if [ ! -f "$f" ]; then
    printf '{"ok":true,"cleaned":[],"failed":[],"remaining":[]}\n'
    return 0
  fi
  while IFS= read -r id; do
    [ -n "$id" ] && ids+=("$id")
  done < <(state_sessions_cleanup_ids "$f")
  if [ "${#ids[@]}" -eq 0 ]; then
    printf '{"ok":true,"cleaned":[],"failed":[],"remaining":[]}\n'
    return 0
  fi
  state_is_opencode_backed "$f" || {
    printf '{"ok":true,"cleaned":[],"failed":[],"remaining":[],"skipped":"not_opencode"}\n'
    return 0
  }
  project="$(jq -r '.project // empty' "$f" 2>/dev/null || true)"
  worktree="$(jq -r '.worktree // .acp.apply_root // empty' "$f" 2>/dev/null || true)"
  cwd="$project"
  [ -n "$worktree" ] && [ -d "$worktree" ] && cwd="$worktree"
  [ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"
  opencode_sessions_cleanup_ids "$cwd" "${ids[@]}"
}

# opencode_sidecar_sessions_cleanup <sidecar-file> -- abort/delete the recorded
# session of a review or plan sidecar. A sidecar without a session id (or a
# non-OpenCode engine) is a no-op success.
opencode_sidecar_sessions_cleanup() {
  local f="$1" sid engine runner project root cwd
  [ -f "$f" ] || { printf '{"ok":true,"cleaned":[],"failed":[],"remaining":[]}\n'; return 0; }
  sid="$(jq -r '.session_id // empty' "$f" 2>/dev/null || true)"
  engine="$(jq -r '.engine // empty' "$f" 2>/dev/null || true)"
  runner="$(jq -r '.runner // empty' "$f" 2>/dev/null || true)"
  if [ -z "$sid" ] || [ "$sid" = "null" ]; then
    printf '{"ok":true,"cleaned":[],"failed":[],"remaining":[]}\n'
    return 0
  fi
  if [ -n "$engine" ] && [ "$engine" != "opencode" ] \
     && ! printf '%s' "$runner" | grep -qi 'opencode'; then
    printf '{"ok":true,"cleaned":[],"failed":[],"remaining":[],"skipped":"not_opencode"}\n'
    return 0
  fi
  project="$(jq -r '.project // empty' "$f" 2>/dev/null || true)"
  root="$(jq -r '.review_root // .project // empty' "$f" 2>/dev/null || true)"
  cwd="$root"
  [ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$project"
  [ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"
  opencode_sessions_cleanup_ids "$cwd" "$sid"
}

# acp_stop_supervisor <state-file> [<command>] -- ask the supervisor to close
# its session and exit, wait for the pid to disappear, escalate TERM -> KILL,
# then reap every remaining owned process and verify it is gone. Sets
# BOSS_STOP_RESULT_JSON; returns 1 when the supervisor or an owned process
# survives.
acp_stop_supervisor() {
  local f="$1" command="${2:-finish}" socket pid out i ticks
  local budget stop_timeout wait_ticks term_ticks kill_ticks reap_out survivors
  BOSS_STOP_RESULT_JSON='{"stopped":[],"survivors":[],"skipped_shared":[],"owned_count":0}'
  [ -f "$f" ] || return 0
  acp_is_acp "$f" || return 0
  socket="$(jq -r '.acp.control_socket // empty' "$f" 2>/dev/null || true)"
  pid="$(acp_supervisor_pid "$f")"
  if [ -n "$socket" ] && [ -S "$socket" ]; then
    out="$(acp_control_send "$socket" "$(jq -nc --arg c "$command" '{command: $c}')" 20 || true)"
  fi
  budget="${BOSS_ACP_SHUTDOWN_BUDGET_S:-15}"
  case "$budget" in ''|*[!0-9.]*) budget=15 ;; esac
  stop_timeout="${BOSS_ACP_STOP_TIMEOUT_S:-$(awk -v b="$budget" 'BEGIN { v = b + 5; if (v < 3) v = 3; print v }' 2>/dev/null || printf 20)}"
  case "$stop_timeout" in ''|*[!0-9.]*) stop_timeout=20 ;; esac
  ticks="$(awk -v t="$stop_timeout" 'BEGIN { n = int(t / 0.05); if (n < 1) n = 1; print n }' 2>/dev/null || printf 400)"
  case "$ticks" in ''|*[!0-9]*) ticks=400 ;; esac
  i=0
  if [ -n "$pid" ] && acp_pid_alive "$pid"; then
    while [ "$i" -lt "$ticks" ] && acp_pid_alive "$pid"; do
      sleep 0.05
      i=$((i + 1))
    done
  fi
  if [ -n "$pid" ] && acp_pid_alive "$pid"; then
    kill "$pid" 2>/dev/null || true
    term_ticks="${BOSS_ACP_STOP_GRACE_S:-3}"
    term_ticks="$(awk -v t="$term_ticks" 'BEGIN { n = int(t / 0.05); if (n < 1) n = 1; print n }' 2>/dev/null || printf 60)"
    case "$term_ticks" in ''|*[!0-9]*) term_ticks=60 ;; esac
    i=0
    while [ "$i" -lt "$term_ticks" ] && acp_pid_alive "$pid"; do
      sleep 0.05
      i=$((i + 1))
    done
  fi
  if [ -n "$pid" ] && acp_pid_alive "$pid"; then
    kill -9 "$pid" 2>/dev/null || true
    kill_ticks=40
    i=0
    while [ "$i" -lt "$kill_ticks" ] && acp_pid_alive "$pid"; do
      sleep 0.05
      i=$((i + 1))
    done
  fi
  reap_out="$(state_reap_json "$f" "${BOSS_REAP_GRACE_S:-2}")"
  BOSS_STOP_RESULT_JSON="$reap_out"
  if [ -n "$pid" ] && acp_pid_alive "$pid"; then
    BOSS_STOP_RESULT_JSON="$(printf '%s' "$reap_out" | jq -c --argjson pid "$pid" \
      '.survivors = ((.survivors // []) + [{pid: $pid, cmd: "boss-acp supervisor"}])' 2>/dev/null || printf '%s' "$reap_out")"
  fi
  survivors="$(printf '%s' "$BOSS_STOP_RESULT_JSON" | jq -r '.survivors // [] | length' 2>/dev/null || printf 1)"
  [ "$survivors" = "0" ]
}

# boss_deliver <state-file> <text> <state> -- record the wake durably, then
# prompt the responsible boss agent. Moved here from boss-waiter so the ACP
# supervisor's acp-event command reuses exactly the same inbox, wake plan,
# retry and notification path as a native apply.
boss_deliver() {
  local state_file="$1" text="$2" st="$3"
  local change project events_file
  local candidates candidate attempt backoff start now out rc code prompt_text plan
  # The wake text names the model state as recorded; an old state adds nothing.
  text="$text$(model_wake_suffix "$state_file")"
  change="$(jq -r '.change // empty' "$state_file" 2>/dev/null || true)"
  project="$(jq -r '.project // empty' "$state_file" 2>/dev/null || true)"
  events_file="$(events_file_for "$project" "$change")"
  inbox_write "$state_file" "$st" >/dev/null 2>&1 \
    || log "warning: could not write an inbox item for $change"
  printf -v prompt_text '%s\nPending wakeups: run '\''boss inbox'\''.' "$text"
  plan="$(boss_wake_plan "$state_file")"
  candidates="$(printf '%s' "$plan" | jq -r '.candidates[].target' 2>/dev/null || true)"
  if [ -z "$candidates" ]; then
    log "no safe boss agent reachable (dispatcher/workspace/global); showing a notification instead"
    boss_record_wake_failed_event "$events_file" "$change" "$project" "$st" "no_candidate" "$plan" \
      || log "warning: could not record the failed wake"
    herdr notification show "Boss: apply $change" --body "Apply $change in $project: $st" >/dev/null 2>&1 || true
    return 1
  fi
  start="$(date +%s)"
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    attempt=1
    backoff=15
    while true; do
      out="$(herdr agent prompt "$candidate" "$prompt_text" --wait --until working --until blocked --timeout "$BOSS_AGENT_PROMPT_TIMEOUT_MS" 2>&1)"
      rc=$?
      if [ "$rc" -eq 0 ]; then
        log "prompt delivered to agent '$candidate' (state=$st, attempt=$attempt)"
        boss_record_wake_event "$events_file" "$change" "$project" "$candidate" "$st" \
          || log "warning: could not record the wake"
        return 0
      fi
      code="$(printf '%s' "$out" | jq -r '.error.code // "unknown"' 2>/dev/null || true)"
      if [ "$code" = "agent_not_found" ]; then
        log "candidate '$candidate' not found; trying the next candidate"
        break
      fi
      now="$(date +%s)"
      if [ $(( now - start + backoff )) -gt "$BOSS_WAITER_MAX_S" ]; then
        log "delivery retry budget exceeded (${BOSS_WAITER_MAX_S}s); giving up"
        boss_record_wake_failed_event "$events_file" "$change" "$project" "$st" \
          "delivery_failed:$code" "$plan" \
          || log "warning: could not record the failed wake"
        herdr notification show "Boss: apply $change" --body "Apply $change in $project: $st (delivery failed)" >/dev/null 2>&1 || true
        return 1
      fi
      log "delivery to '$candidate' failed ($code); retrying in ${backoff}s"
      sleep "$backoff"
      attempt=$((attempt + 1))
      backoff=$((backoff * 2))
    done
  done <<<"$candidates"
  log "no boss candidate reachable (dispatcher/workspace/global); showing a notification instead"
  boss_record_wake_failed_event "$events_file" "$change" "$project" "$st" "not_delivered" "$plan" \
    || log "warning: could not record the failed wake"
  herdr notification show "Boss: apply $change" --body "Apply $change in $project: $st" >/dev/null 2>&1 || true
  return 1
}
