#!/usr/bin/env bash
# shellcheck disable=SC2034  # this file defines globals the other runtime files read.
# boss-jobs.sh -- independent OpenCode jobs for the boss.
#
# A job is a real OpenCode session started with `opencode run`, pinned to a
# role's model selector (`provider/model#variant`) and running in the change's
# worktree. A detached waiter records the structured result and wakes the boss
# by continuing the boss's own OpenCode session. No Herdr, ACP or pane is
# involved on this path.

BOSS_JOBS_DIR="${BOSS_JOBS_DIR:-$BOSS_STATE_DIR/jobs}"
BOSS_JOB_START_TIMEOUT_S="${BOSS_JOB_START_TIMEOUT_S:-30}"
BOSS_JOB_WAKE_ATTEMPTS="${BOSS_JOB_WAKE_ATTEMPTS:-5}"

job_usage() {
  cat >&2 <<'EOF'
usage:
  boss job start <change> --role apply|review [--project <name|path>] [--prompt <text>] [--prompt-file <path>] [--selector <provider/model[#variant]>] [--agent <name>] [--boss-session <id>] [--review-file <path>]
  boss job status <change> [--role apply|review] [--project <name|path>] [--json]
  boss job collect <change> --role apply|review [--project <name|path>]
  boss job cancel <change> --role apply|review [--project <name|path>]
  boss plan start <scope> [--project <name|path>] [--prompt <text>] [--runner <name>] [--profile <name>] [--json]
EOF
}

plan_usage() {
  cat >&2 <<'EOF'
usage:
  boss plan start <scope> [--project <name|path>] [--prompt <text>] [--runner <name>] [--profile <name>] [--json]
EOF
}

# job_role_config <role> -- print "<selector>\t<agent>" for the role. A [jobs]
# entry may be a selector string or a table {selector, agent}. Defaults keep
# apply on DeepSeek and plan/review on GPT Sol at maximum effort.
job_role_config() {
  local role="$1" cfg selector agent
  cfg="$(config_json)" || exit 1
  selector="$(printf '%s' "$cfg" | jq -r --arg r "$role" '
    (.jobs // {}) as $j | ($j[$r] // empty)
    | if type == "object" then (.selector // empty) else . end' 2>/dev/null || true)"
  agent="$(printf '%s' "$cfg" | jq -r --arg r "$role" '
    (.jobs // {}) as $j | ($j[$r] // empty)
    | if type == "object" then (.agent // empty) else empty end' 2>/dev/null || true)"
  if [ -z "$selector" ]; then
    case "$role" in
      apply) selector="deepseek/deepseek-flash" ;;
      review-gpt) selector="openai/gpt-6.2-sol#xhigh" ;;
      review*|plan|boss) selector="openai/gpt-6.2-sol#max" ;;
      *) die_json "job_role_invalid" "unknown job role '$role'; use apply, review, plan or boss" ;;
    esac
  fi
  if [ -z "$agent" ]; then
    case "$role" in
      apply) agent="boss-apply" ;;
      review*) agent="boss-review" ;;
      plan) agent="boss-plan" ;;
    esac
  fi
  printf '%s\t%s\n' "$selector" "$agent"
}

# job_selector_valid <selector> -- provider/model with at most one #variant.
job_selector_valid() {
  local selector="$1"
  case "$selector" in
    *[[:space:]]*|'') return 1 ;;
    */*) ;;
    *) return 1 ;;
  esac
  [ "$(printf '%s' "$selector" | tr -cd '#' | wc -c | tr -d ' ')" -le 1 ]
}

job_selector_model() { printf '%s\n' "${1%%#*}"; }
job_selector_variant() {
  case "$1" in
    *'#'*) printf '%s\n' "${1#*#}" ;;
    *) printf '\n' ;;
  esac
}
job_selector_provider() { printf '%s\n' "${1%%/*}"; }

# job_state_file_for <project> <change> <role>
job_state_file_for() {
  local project="$1" change="$2" role="$3"
  printf '%s/%s-%s-%s.json\n' "$BOSS_JOBS_DIR" "$(sha1_hex "$project")" \
    "$(normalize_name "$change")" "$(normalize_name "$role")"
}

# job_state_update <file> <filter> [jq args...] -- locked, atomic update.
job_state_update() {
  local f="$1" filter="$2" lock tmp
  shift 2
  lock="$(state_lock "$f")"
  if ! lock_acquire "$lock" 2000; then
    log "warning: job state lock busy; updating without it"
  fi
  tmp="$f.$$.tmp"
  if jq "$@" "$filter" "$f" >"$tmp" 2>/dev/null; then
    mv "$tmp" "$f"
  else
    rm -f "$tmp"
    lock_release "$lock"
    return 1
  fi
  lock_release "$lock"
}

job_state_read() { jq -c '.' "$1" 2>/dev/null; }

# job_ensure_worktree <project> <change> -- print "<path>\t<branch>".
job_ensure_worktree() {
  local project="$1" change="$2" path branch base
  path="$(worktree_path_for "$project" "$change")"
  branch="$(worktree_branch_for "$change")"
  if [ -d "$path" ]; then
    git -C "$path" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
      || die_json "worktree_exists" "the worktree path $path exists but is not a git worktree"
    printf '%s\t%s\n' "$path" "$branch"
    return 0
  fi
  mkdir -p "$(dirname "$path")" || die_json "worktree_create_failed" "cannot create the worktree parent for $path"
  boss_git_worktree_admin_remove_target "$project" "$path"
  base="$(git -C "$project" rev-parse HEAD 2>/dev/null || true)"
  [ -n "$base" ] || die_json "git_head" "cannot determine HEAD in $project"
  if git -C "$project" rev-parse --verify --quiet "$branch" >/dev/null 2>&1; then
    git -C "$project" worktree add "$path" "$branch" >/dev/null 2>&1 \
      || die_json "worktree_create_failed" "cannot add the worktree $path for $branch"
  else
    git -C "$project" worktree add -b "$branch" "$path" "$base" >/dev/null 2>&1 \
      || die_json "worktree_create_failed" "cannot create the worktree $path for $branch"
  fi
  printf '%s\t%s\n' "$path" "$branch"
}

# job_default_prompt <role> <change> <worktree> <review_file> <review_md>
job_default_prompt() {
  local role="$1" change="$2" worktree="$3" review_file="$4" review_md="$5"
  case "$role" in
    apply)
      printf '/opsx-apply %s\n' "$change"
      printf 'Follow the OpenSpec apply skill in %s; it owns the steps and may call the other OpenSpec skills it needs. Implement every task, run the tests and commit the tested work when the commit policy says so. Do not reimplement the workflow from prose. End your turn when done or blocked.\n' "$worktree"
      ;;
    review*)
      printf 'Independently review the committed OpenSpec change %s in %s.\n' "$change" "$worktree"
      printf 'Read the proposal, specs, design, tasks, the committed diff, the tests and AGENTS.md. Do not edit code.\n'
      printf 'Write %s as JSON {"verdict":"clean"|"findings","findings":[],"reviewed_sha":"<sha>"} and %s as Markdown starting with "# Independent review by <model> - not a verdict".\n' "$review_file" "$review_md"
      printf 'End your turn after writing both files.\n'
      ;;
    *)
      printf 'Work on the OpenSpec change %s in %s.\n' "$change" "$worktree"
      ;;
  esac
}

# job_wait_session <state> <log> -- wait for the first sessionID in the JSONL
# log. Prints the id, or nothing on failure.
job_wait_session() {
  local state="$1" log="$2" deadline session pid
  deadline=$(( $(now_ms) + BOSS_JOB_START_TIMEOUT_S * 1000 ))
  pid="$(jq -r '.pid // empty' "$state" 2>/dev/null || true)"
  while :; do
    session="$(sed -n 's/.*"sessionID":"\([^"]*\)".*/\1/p' "$log" 2>/dev/null | head -n 1)"
    [ -n "$session" ] && { printf '%s\n' "$session"; return 0; }
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
      return 1
    fi
    [ "$(now_ms)" -lt "$deadline" ] || return 1
    sleep 0.2
  done
}

# ---------------------------------------------------------------- job start ---

cmd_job_start() {
  local change="" role="" project_name="" prompt="" prompt_file="" selector="" agent=""
  local boss_session="${OPENCODE_SESSION_ID:-}" review_file="" arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --role) role="${1:-}"; shift ;;
      --project) project_name="${1:-}"; shift ;;
      --prompt) prompt="${1:-}"; shift ;;
      --prompt-file) prompt_file="${1:-}"; shift ;;
      --selector) selector="${1:-}"; shift ;;
      --agent) agent="${1:-}"; shift ;;
      --boss-session) boss_session="${1:-}"; shift ;;
      --review-file) review_file="${1:-}"; shift ;;
      -h|--help) job_usage; exit 2 ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  [ -n "$change" ] || { job_usage; exit 2; }
  case "$role" in
    apply|review|review-*) ;;
    '') die_json "job_role_missing" "pass --role apply, review or review-<name>" ;;
    *) die_json "job_role_invalid" "job role '$role' is not startable; use apply, review or review-<name>" ;;
  esac
  local is_review=0
  case "$role" in review*) is_review=1 ;; esac

  local project
  project="$(resolve_project "$project_name")" || exit 1
  [ -d "$project/openspec/changes/$change" ] \
    || die_json "change_not_found" "change '$change' not found in $project"

  local role_cfg
  role_cfg="$(job_role_config "$role")"
  local role_selector role_agent
  role_selector="$(printf '%s' "$role_cfg" | cut -f1)"
  role_agent="$(printf '%s' "$role_cfg" | cut -f2)"
  [ -n "$selector" ] || selector="$role_selector"
  [ -n "$agent" ] || agent="$role_agent"
  [ -n "$selector" ] || die_json "job_selector_missing" "role '$role' has no model selector"

  job_selector_valid "$selector" \
    || die_json "job_selector_invalid" "invalid model selector '$selector'; expected provider/model[#variant]"
  if [ "$is_review" -eq 1 ] && [ -z "$agent" ]; then
    die_json "review_agent_missing" "the review role needs its own OpenCode agent; set [jobs.$role].agent"
  fi
  if ! command -v opencode >/dev/null 2>&1; then
    die_json "opencode_missing" "the opencode command is not on PATH"
  fi

  local prompt_text=""
  if [ -n "$prompt_file" ]; then
    [ -f "$prompt_file" ] || die_json "prompt_file_missing" "prompt file not found: $prompt_file"
    prompt_text="$(cat "$prompt_file")"
  fi
  [ -n "$prompt" ] && prompt_text="$prompt"

  local wt_info worktree branch base_head reviewed_sha review_json review_md
  wt_info="$(job_ensure_worktree "$project" "$change")"
  worktree="$(printf '%s' "$wt_info" | cut -f1)"
  branch="$(printf '%s' "$wt_info" | cut -f2)"
  base_head="$(git -C "$project" rev-parse HEAD 2>/dev/null || true)"
  reviewed_sha="$(git -C "$worktree" rev-parse HEAD 2>/dev/null || true)"

  review_json="reviews/${reviewed_sha}-independent.json"
  review_md="reviews/${reviewed_sha}-independent.md"
  [ -n "$review_file" ] && review_json="$review_file"
  if [ -z "$prompt_text" ]; then
    prompt_text="$(job_default_prompt "$role" "$change" "$worktree" "$worktree/$review_json" "$worktree/$review_md")"
  elif [ "$role" = "apply" ]; then
    case "$prompt_text" in
      /opsx-apply*) ;;
      *) prompt_text="/opsx-apply $change
$prompt_text" ;;
    esac
  fi

  local state
  state="$(job_state_file_for "$project" "$change" "$role")"
  mkdir -p "$BOSS_JOBS_DIR" "$BOSS_LOGS_DIR" || die_json "state_write" "cannot create the job state directories"
  if [ -f "$state" ]; then
    local old_pid old_phase
    old_pid="$(jq -r '.pid // empty' "$state" 2>/dev/null || true)"
    old_phase="$(jq -r '.phase // empty' "$state" 2>/dev/null || true)"
    if [ "$old_phase" = "running" ] || [ "$old_phase" = "starting" ]; then
      if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
        die_json "job_running" "a $role job for '$change' is already running (pid $old_pid); cancel it first"
      fi
    fi
  fi

  local round=1
  [ -f "$state" ] && round="$(jq -r '(.round // 0) + 1' "$state" 2>/dev/null || printf 1)"

  local log err rcfile title
  log="$BOSS_LOGS_DIR/job-$(sha1_hex "$project:$change:$role")-$round.jsonl"
  err="$BOSS_LOGS_DIR/job-$(sha1_hex "$project:$change:$role")-$round.err"
  rcfile="$BOSS_LOGS_DIR/job-$(sha1_hex "$project:$change:$role")-$round.rc"
  title="boss job $change $role $round"
  : >"$log"; : >"$err"; rm -f "$rcfile"

  local -a oargs=(run --format json --title "$title" --model "$selector")
  [ -n "$agent" ] && oargs+=(--agent "$agent")
  oargs+=("$prompt_text")

  ( cd "$worktree" && opencode "${oargs[@]}" >"$log" 2>"$err"; printf '%s\n' "$?" >"$rcfile" ) &
  local pid=$!

  jq -n \
    --arg change "$change" --arg project "$project" --arg role "$role" \
    --arg selector "$selector" --arg model "$(job_selector_model "$selector")" \
    --arg variant "$(job_selector_variant "$selector")" --arg agent "$agent" \
    --arg worktree "$worktree" --arg branch "$branch" --arg base "$base_head" \
    --arg reviewed "$reviewed_sha" --arg log "$log" --arg err "$err" \
    --arg rc "$rcfile" --arg boss_session "$boss_session" \
    --arg review_json "$review_json" --arg review_md "$review_md" \
    --argjson pid "$pid" --argjson round "$round" --argjson is_review "$is_review" \
    '{change:$change, project:$project, role:$role, phase:"starting",
      selector:$selector, model:$model, variant:(if $variant=="" then null else $variant end),
      agent:(if $agent=="" then null else $agent end),
      worktree:$worktree, branch:$branch, base_head:$base, reviewed_sha:$reviewed,
      session_id:null, pid:$pid, waiter_pid:null, log:$log, err_log:$err, rc_file:$rc,
      boss_session:(if $boss_session=="" then null else $boss_session end),
      review_file:(if $is_review==1 then $review_json else null end),
      review_md:(if $is_review==1 then $review_md else null end),
      round:$round, started_at:(now | strftime("%Y-%m-%dT%H:%M:%S%z")),
      settled_at:null, result:null, gap:null, independent:null,
      wake:{attempts:0, at:null, error:null, skipped:($boss_session=="")}}' \
    >"$state" || die_json "state_write" "cannot write the job state $state"

  local session
  if ! session="$(job_wait_session "$state" "$log")"; then
    kill "$pid" 2>/dev/null || true
    local tail_text
    tail_text="$(tail -n 5 "$err" 2>/dev/null | tr '\n' ' ' | cut -c1-400)"
    job_state_update "$state" '.phase="failed" | .result={status:"failed",error:$e}' --arg e "no session id from opencode" >/dev/null 2>&1 || true
    die_json "job_start_failed" "opencode did not report a session id for the $role job${tail_text:+ (stderr: $tail_text)}"
  fi

  # Same-vendor review is not independent; it is reported, not relabelled.
  local independent="null" gap="null"
  if [ "$is_review" -eq 1 ]; then
    local apply_selector apply_provider review_provider
    apply_selector="$(job_role_config apply | cut -f1)"
    apply_provider="$(job_selector_provider "$apply_selector")"
    review_provider="$(job_selector_provider "$selector")"
    if [ -n "$apply_provider" ] && [ "$apply_provider" = "$review_provider" ]; then
      independent="false"; gap='"same_vendor"'
      log "warning: review job uses the same vendor as apply ($review_provider); reporting a gap"
    else
      independent="true"
    fi
  fi

  job_state_update "$state" \
    '.phase="running" | .session_id=$s | .independent=$ind | .gap=$gap' \
    --arg s "$session" --argjson ind "$independent" --argjson gap "$gap" \
    >/dev/null 2>&1 || true

  local boss_bin waiter
  boss_bin="${BIN_DIR:-$(dirname "$(resolve_path "${BASH_SOURCE[0]}")")}/boss"
  nohup "$boss_bin" job _wait "$state" >/dev/null 2>&1 &
  waiter=$!
  job_state_update "$state" \
    'if .phase=="running" then .waiter_pid=$w else . end' \
    --argjson w "$waiter" >/dev/null 2>&1 || true

  printf '%s\n' "$(jq -n \
    --arg change "$change" --arg project "$project" --arg role "$role" \
    --arg selector "$selector" --arg agent "$agent" --arg worktree "$worktree" --arg branch "$branch" \
    --arg session "$session" --argjson pid "$pid" --argjson waiter "$waiter" \
    --argjson round "$round" --argjson independent "$independent" \
    '{change:$change, project:$project, role:$role, status:"started",
      selector:$selector, agent:(if $agent=="" then null else $agent end),
      worktree:$worktree, branch:$branch,
      session_id:$session, pid:$pid, waiter_pid:$waiter, round:$round,
      independent:$independent}')"
}

# ------------------------------------------------------------------ waiter ---

cmd_job_wait() {
  local state="${1:-}" pid log rc_file last rc status reason cost tokens
  local phase boss_session review_file verdict result independent gap
  [ -f "$state" ] || exit 0
  pid="$(jq -r '.pid // empty' "$state")"
  [ -n "$pid" ] || exit 0
  while kill -0 "$pid" 2>/dev/null; do
    phase="$(jq -r '.phase // empty' "$state" 2>/dev/null || true)"
    [ "$phase" = "cancelled" ] && exit 0
    sleep 2
  done
  phase="$(jq -r '.phase // empty' "$state" 2>/dev/null || true)"
  [ "$phase" = "cancelled" ] && exit 0

  log="$(jq -r '.log // empty' "$state")"
  rc_file="$(jq -r '.rc_file // empty' "$state")"
  rc="$(cat "$rc_file" 2>/dev/null || printf 1)"
  last="$(grep '"type":"step_finish"' "$log" 2>/dev/null | tail -n 1)"
  if [ -n "$last" ]; then
    reason="$(printf '%s' "$last" | jq -r '.part.reason // "unknown"' 2>/dev/null || printf unknown)"
    cost="$(printf '%s' "$last" | jq -c '.part.cost // null' 2>/dev/null || printf null)"
    tokens="$(printf '%s' "$last" | jq -c '.part.tokens // null' 2>/dev/null || printf null)"
    if [ "$rc" = "0" ] && [ "$reason" = "stop" ]; then
      status="end_turn"
    else
      status="failed"
    fi
  else
    status="failed"; reason="no_finish"; cost="null"; tokens="null"
  fi

  boss_session="$(jq -r '.boss_session // empty' "$state")"
  review_file="$(jq -r '.review_file // empty' "$state")"
  local review_path=""
  [ -n "$review_file" ] && review_path="$(jq -r '.worktree' "$state")/$review_file"
  verdict="null"
  if [ -n "$review_path" ] && [ -f "$review_path" ]; then
    verdict="$(jq -c '.verdict // null' "$review_path" 2>/dev/null || printf null)"
  fi
  independent="$(jq -c '.independent // null' "$state")"
  gap="$(jq -c '.gap // null' "$state")"

  result="$(jq -n \
    --arg status "$status" --arg reason "$reason" \
    --arg session "$(jq -r '.session_id // ""' "$state")" \
    --arg selector "$(jq -r '.selector // ""' "$state")" \
    --arg worktree "$(jq -r '.worktree // ""' "$state")" \
    --arg review_file "$review_file" --argjson verdict "$verdict" \
    --argjson cost "$cost" --argjson tokens "$tokens" \
    --argjson independent "$independent" --argjson gap "$gap" \
    '{status:$status, stop_reason:$reason, session_id:$session, selector:$selector,
      worktree:$worktree, cost_usd:$cost, tokens:$tokens,
      verdict:$verdict, review_file:(if $review_file=="" then null else $review_file end),
      independent:$independent, gap:$gap}')"

  job_state_update "$state" \
    '.phase="settled" | .settled_at=(now | strftime("%Y-%m-%dT%H:%M:%S%z")) | .result=$r' \
    --argjson r "$result" >/dev/null 2>&1 || true

  if [ -n "$boss_session" ]; then
    wake_boss "$state" "$boss_session"
  fi
}

# wake_boss <state> <boss-session> -- continue the boss session after a settle.
wake_boss() {
  local state="$1" boss_session="$2" attempt=1 delay=2 ok=0 error=""
  local change role
  change="$(jq -r '.change' "$state")"
  role="$(jq -r '.role' "$state")"
  while [ "$attempt" -le "$BOSS_JOB_WAKE_ATTEMPTS" ]; do
    if opencode run --session "$boss_session" --format json \
      "Job $role for $change settled: boss job status $change --role $role" \
      >/dev/null 2>&1; then
      ok=1; break
    fi
    error="wake attempt $attempt failed"
    attempt=$((attempt + 1))
    [ "$attempt" -le "$BOSS_JOB_WAKE_ATTEMPTS" ] && sleep "$delay"
    delay=$((delay * 2))
  done
  if [ "$ok" -eq 1 ]; then
    job_state_update "$state" '.wake={attempts:$a, at:(now | strftime("%Y-%m-%dT%H:%M:%S%z")), error:null, skipped:false}' \
      --argjson a "$attempt" >/dev/null 2>&1 || true
  else
    job_state_update "$state" '.wake={attempts:$a, at:null, error:$e, skipped:false}' \
      --argjson a "$attempt" --arg e "$error" >/dev/null 2>&1 || true
  fi
}

# ------------------------------------------------------------- status/collect ---

cmd_job_status() {
  local change="" role="" project_name="" json_only=0 arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --role) role="${1:-}"; shift ;;
      --project) project_name="${1:-}"; shift ;;
      --json) json_only=1 ;;
      -h|--help) job_usage; exit 2 ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  [ -n "$change" ] || { job_usage; exit 2; }
  local project
  project="$(resolve_project "$project_name")" || exit 1
  local hash files=()
  hash="$(sha1_hex "$project")"
  if [ -n "$role" ]; then
    local f
    f="$(job_state_file_for "$project" "$change" "$role")"
    [ -f "$f" ] || die_json "job_not_found" "no $role job for '$change' in $project"
    files=("$f")
  else
    while IFS= read -r f; do
      [ -n "$f" ] && files+=("$f")
    done < <(find "$BOSS_JOBS_DIR" -maxdepth 1 -type f \
      -name "$hash-$(normalize_name "$change")-*.json" 2>/dev/null | sort)
    [ "${#files[@]}" -gt 0 ] || die_json "job_not_found" "no job for '$change' in $project"
  fi
  if [ "$json_only" -eq 1 ]; then
    if [ "${#files[@]}" -eq 1 ]; then
      job_state_read "${files[0]}"
    else
      local out="[]"
      for f in "${files[@]}"; do out="$(printf '%s' "$out" | jq -c --argjson j "$(job_state_read "$f")" '. + [$j]')"; done
      printf '%s\n' "$out"
    fi
    return 0
  fi
  local f
  for f in "${files[@]}"; do
    jq -r '"job \(.change) [\(.role)] \(.phase)  \(.selector)  session=\(.session_id // "-")  worktree=\(.worktree // "-")  result=\(.result.status // "-")"' "$f"
  done
}

cmd_job_collect() {
  local change="" role="" project_name="" arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --role) role="${1:-}"; shift ;;
      --project) project_name="${1:-}"; shift ;;
      -h|--help) job_usage; exit 2 ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  [ -n "$change" ] && [ -n "$role" ] || { job_usage; exit 2; }
  local project state
  project="$(resolve_project "$project_name")" || exit 1
  state="$(job_state_file_for "$project" "$change" "$role")"
  [ -f "$state" ] || die_json "job_not_found" "no $role job for '$change' in $project"
  local phase result verdict
  phase="$(jq -r '.phase // empty' "$state")"
  result="$(jq -c '.result // null' "$state")"
  [ "$result" != "null" ] || die_json "job_not_settled" "the $role job for '$change' has not settled (phase $phase)"
  case "$role" in
    review*)
      if [ "$(printf '%s' "$result" | jq -r '.verdict // empty')" = "" ]; then
        die_json "review_verdict_missing" "the review job for '$change' wrote no verdict; the result is not a review"
      fi
      ;;
  esac
  printf '%s\n' "$result"
}

cmd_job_cancel() {
  local change="" role="" project_name="" arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --role) role="${1:-}"; shift ;;
      --project) project_name="${1:-}"; shift ;;
      -h|--help) job_usage; exit 2 ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  [ -n "$change" ] && [ -n "$role" ] || { job_usage; exit 2; }
  local project state pid waiter
  project="$(resolve_project "$project_name")" || exit 1
  state="$(job_state_file_for "$project" "$change" "$role")"
  [ -f "$state" ] || die_json "job_not_found" "no $role job for '$change' in $project"
  pid="$(jq -r '.pid // empty' "$state")"
  waiter="$(jq -r '.waiter_pid // empty' "$state")"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    local i=0
    while [ "$i" -lt 50 ] && kill -0 "$pid" 2>/dev/null; do sleep 0.1; i=$((i + 1)); done
    kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
  fi
  [ -n "$waiter" ] && kill "$waiter" 2>/dev/null || true
  job_state_update "$state" \
    '.phase="cancelled" | .settled_at=(now | strftime("%Y-%m-%dT%H:%M:%S%z")) | .result={status:"cancelled", session_id:.session_id, selector:.selector, worktree:.worktree}' \
    >/dev/null 2>&1 || true
  printf '%s\n' "$(jq -n --arg change "$change" --arg project "$project" --arg role "$role" \
    '{change:$change, project:$project, role:$role, status:"cancelled"}')"
}

# -------------------------------------------------------------------- plan ---

cmd_plan_start() {
  local scope="" project_name="" prompt="" runner_name="" profile_explicit="" json_only=0 arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --prompt) prompt="${1:-}"; shift ;;
      --runner) runner_name="${1:-}"; shift ;;
      --profile) profile_explicit="${1:-}"; shift ;;
      --json) json_only=1 ;;
      -h|--help) plan_usage; exit 2 ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$scope" ]; then scope="$arg"; else scope="$scope $arg"; fi ;;
    esac
  done
  [ -n "$scope" ] || { plan_usage; exit 2; }

  # A plan tab must sit in the calling Explorer's workspace. Resolve the
  # verified caller before anything is created, so a stale environment never
  # starts a plan in the wrong workspace.
  if [ "${HERDR_ENV:-}" != "1" ]; then
    die_json "not_in_herdr" "boss plan start requires a Herdr pane (HERDR_ENV is not set); run it from the Explorer session"
  fi
  boss_use_caller ""
  ensure_config

  local project runner kind workspace_id agent_name tab_label tag selected_profile
  project="$(resolve_project "$project_name")" || exit 1
  profile_preflight "$profile_explicit" "$project"
  runner="$(resolve_role_runner plan "$runner_name" "$profile_explicit" "$project")" || exit 1
  tag="$(printf '%s' "$runner" | jq -r '.tag // empty')"
  selected_profile="$(profile_name_for "$profile_explicit" "$project")"
  if [ "$(printf '%s' "$runner" | jq -r '.start // "herdr"')" = "acp" ]; then
    die_json "role_tab_acp_unsupported" "the plan tab needs a Herdr-native runner; runner '$(printf '%s' "$runner" | jq -r '.name')' uses start = \"acp\"" \
      "$(jq -nc --arg n "$(printf '%s' "$runner" | jq -r '.name')" '{role: "plan", runner: $n}')"
  fi
  kind="$(printf '%s' "$runner" | jq -r '.kind // empty')"
  workspace_id="${BOSS_CALLER_WORKSPACE:-${HERDR_WORKSPACE_ID:-}}"
  [ -n "$workspace_id" ] || die_json "not_in_herdr" "cannot determine the Explorer workspace for the plan tab"
  agent_name="$(plan_agent_name "$scope" "$tag")"
  tab_label="$(role_identity_label plan "$scope" "$tag")"

  prompt="$(plan_prompt_for "$kind" "$scope" "$prompt")" || exit 1
  [ -n "$prompt" ] || die_json "plan_prompt_empty" "the plan prompt is empty"

  local engine_args
  if ! engine_args="$(engine_start_args plan "$runner")"; then
    exit 1
  fi
  [ -n "$engine_args" ] || die_json "unknown_engine" "the plan runner '$(printf '%s' "$runner" | jq -r '.name')' produced no start command"
  local -a agent_args=()
  while IFS= read -r a; do [ -n "$a" ] && agent_args+=("$a"); done <<<"$engine_args"

  local -a env_args=()
  while IFS= read -r e; do [ -n "$e" ] && env_args+=(--env "$e"); done < <(runner_env_of "$runner")

  local created pane_id tab_id
  if [ "${#env_args[@]}" -gt 0 ]; then
    created="$(herdr_json tab create --workspace "$workspace_id" --cwd "$project" --label "$tab_label" --no-focus "${env_args[@]}")" || exit 1
  else
    created="$(herdr_json tab create --workspace "$workspace_id" --cwd "$project" --label "$tab_label" --no-focus)" || exit 1
  fi
  pane_id="$(printf '%s' "$created" | jq -r '.root_pane.pane_id // empty')"
  tab_id="$(printf '%s' "$created" | jq -r '.tab.tab_id // .root_pane.tab_id // empty')"
  [ -n "$pane_id" ] && [ -n "$tab_id" ] || die_json "tab_create_failed" "herdr tab create returned no pane/tab for the plan in $project"
  BOSS_FAILED_TAB="$tab_id"
  BOSS_FAILED_PANE="$pane_id"

  start_runner "herdr" "$agent_name" "$pane_id" "$kind" - "${agent_args[@]}"
  await_runner_ready "$agent_name" "$pane_id" "$runner"
  send_prompt "$agent_name" "$prompt"
  local plan_state started_session
  started_session="$(herdr agent get "$pane_id" 2>/dev/null | jq -r '.result.agent.agent_session.value // .result.agent.agent_session.id // empty' 2>/dev/null || true)"
  plan_state="$(plan_state_file_for "$project" "$scope" "$tag")"
  plan_state_write "$plan_state" "$(jq -nc --arg project "$project" --arg scope "$scope" \
    --arg tag "$tag" --arg profile "$selected_profile" --arg agent "$agent_name" \
    --arg runner "$(printf '%s' "$runner" | jq -r '.name')" --arg engine "$kind" \
    --arg pane "$pane_id" --arg tab "$tab_id" --arg ws "$workspace_id" \
    --arg label "$tab_label" --arg sid "$started_session" \
    '{project: $project, scope: $scope,
      tag: (if $tag == "" then null else $tag end),
      profile: (if $profile == "" then null else $profile end),
      agent: $agent, tab_label: $label,
      runner: (if $runner == "" then null else $runner end),
      engine: (if $engine == "" then null else $engine end),
      session_id: (if $sid == "" then null else $sid end),
      pane_id: $pane, tab_id: $tab, workspace_id: $ws,
      created_at: (now | strftime("%Y-%m-%dT%H:%M:%S%z"))}')"
  BOSS_FAILED_TAB=""

  log "plan: scope=$scope project=$project runner=$(printf '%s' "$runner" | jq -r '.name')${tag:+ tag=$tag}${selected_profile:+ profile=$selected_profile} agent=$agent_name tab=$tab_id pane=$pane_id workspace=$workspace_id"

  if [ "$json_only" -eq 1 ]; then
    printf '%s\n' "$(jq -n --arg scope "$scope" --arg project "$project" \
      --arg runner "$(printf '%s' "$runner" | jq -r '.name')" --arg kind "$kind" \
      --arg agent "$agent_name" --arg pane_id "$pane_id" --arg tab_id "$tab_id" \
      --arg workspace_id "$workspace_id" --arg status "started" \
      --arg tag "$tag" --arg profile "$selected_profile" --arg label "$tab_label" \
      --arg sidecar "$plan_state" --arg sid "$started_session" \
      '{scope: $scope, project: $project, status: $status, runner: $runner,
        engine: (if $kind == "" then null else $kind end), agent: $agent,
        tag: (if $tag == "" then null else $tag end),
        profile: (if $profile == "" then null else $profile end),
        tab_label: $label, sidecar: $sidecar,
        session_id: (if $sid == "" then null else $sid end),
        pane_id: $pane_id, tab_id: $tab_id, workspace_id: $workspace_id}')"
  else
    printf 'plan tab for %s started: agent %s (runner %s, tab %s)\n' \
      "$scope" "$agent_name" "$(printf '%s' "$runner" | jq -r '.name')" "$tab_id"
  fi
}

# ---------------------------------------------------------------- dispatch ---

cmd_job() {
  local action="${1:-}"
  [ $# -gt 0 ] && shift
  case "$action" in
    start) cmd_job_start "$@" ;;
    status) cmd_job_status "$@" ;;
    collect) cmd_job_collect "$@" ;;
    cancel) cmd_job_cancel "$@" ;;
    _wait) cmd_job_wait "$@" ;;
    -h|--help|"") job_usage; exit 2 ;;
    *) usage_error "unknown job action: $action" ;;
  esac
}
