#!/usr/bin/env bash
# shellcheck disable=SC2034  # sourced module: globals/functions are shared.
# boss-status -- status, queue, goal and journal views.

status_build_json() {
  local project="$1" cfg state queue goal journal_file journal_text journal_tail active_change next_change derived quota_json limits_json
  local effective_limits_json budget_overrides_json supervisor_json
  cfg="$(config_json "$project")" || return 1
  limits_json="$(config_limits_json "$project" "$cfg")" || return 1
  state="$(state_read_json "$project")"
  effective_limits_json="$(operator_request_effective_limits_json "$limits_json" "$state")"
  budget_overrides_json="$(printf '%s' "$state" | jq -c '.budget_overrides // {}')"
  supervisor_json="$(supervisor_overview_json "$project" 2>/dev/null || printf '{}')"
  [ -n "$supervisor_json" ] || supervisor_json='{}'
  queue="$(queue_list_json "$project")"
  goal="$(goal_text_of "$project")"
  journal_file="$(journal_file_for "$project")"
  journal_text=""
  if [ -f "$journal_file" ]; then
    journal_text="$(cat "$journal_file" 2>/dev/null || true)"
  fi
  journal_tail="$(printf '%s\n' "$journal_text" | awk 'NF' | tail -n 20)"
  quota_json="$(quota_overview_json "$project" "$state" "$cfg" 2>/dev/null || printf '{}')"
  [ -n "$quota_json" ] || quota_json='{}'
  active_change="$(printf '%s' "$state" | jq -r '.active_change // .active.change // .change // empty')"
  next_change="$(printf '%s' "$queue" | jq -r --arg a "$active_change" '
    [ .[] | select(.change != $a) | select(.status == "pending" or .status == "active") | .change ] | .[0] // empty')"
  if [ -z "$next_change" ] && [ -z "$active_change" ] && [ -n "$goal" ]; then
    derived="$(goal_derived_change "$project")"
    next_change="$derived"
  fi
  if [ -z "$next_change" ]; then
    next_change="$(printf '%s' "$state" | jq -r --arg a "$active_change" '
      if (.next_change // "") != "" and (.next_change // "") != $a then .next_change else empty end')"
  fi
  local lock_held=false
  run_lock_held "$project" && lock_held=true
  jq -nc --arg project "$project" --argjson cfg "$cfg" --argjson s "$state" \
    --argjson queue "$queue" --arg goal "$goal" --arg journal_text "$journal_text" \
    --arg journal_tail "$journal_tail" --arg next_change "$next_change" \
    --argjson lock_held "$lock_held" --argjson quota "$quota_json" \
    --argjson limits "$limits_json" --argjson effective_limits "$effective_limits_json" \
    --argjson budget_overrides "$budget_overrides_json" \
    --argjson supervisor "$supervisor_json" '
    ($s.active_change // $s.active.change // $s.change // null) as $active
    | ($s.phase // $s.active.phase // null) as $phase
    | ($s.branch // $s.active.branch // null) as $branch
    | ($s.worker // $s.active.worker // null) as $worker
    | ($s.last_test // $s.active.last_test // null) as $last_test
    | ($s.last_review // $s.active.last_review // null) as $last_review
    | ($s.status // (if $active == null then "idle" else "active" end)) as $status
    | {
        project: $project,
        status: $status,
        paused: ($s.paused // false),
        stop_requested: ($s.stop_requested // false),
        active_change: $active,
        phase: $phase,
        branch: $branch,
        base_branch: ($s.base_branch // $s.active.base_branch // null),
        worker: $worker,
        last_test: $last_test,
        last_review: $last_review,
        last_result: ($s.last_result // null),
        model: ($s.model // $worker.model // null),
        limits: $limits,
        effective_limits: $effective_limits,
        budget_overrides: $budget_overrides,
        budgets: {
          apply_fix_rounds: ($s.apply_fix_rounds // 0),
          max_apply_fix_rounds: $effective_limits.max_apply_fix_rounds,
          review_window_rounds: (($s.review_window_shas // []) | unique | length),
          max_review_rounds: $effective_limits.max_review_rounds
        },
        pending_request: ($s.pending_request // null),
        last_request: ($s.last_request // null),
        pending_fix: ($s.pending_fix // null),
        supervisor: $supervisor,
        quota: $quota,
        waiting_quota: ($quota.waiting_quota // false),
        resume_at: ($quota.resume_at // null),
        resume_at_iso: ($quota.resume_at_iso // null),
        quota_wait: ($quota.quota_wait // null),
        next_change: (if $next_change == "" then null else $next_change end),
        goal: (if $goal == "" then null else $goal end),
        queue: $queue,
        items: $queue,
        journal: $journal_text,
        journal_tail: ($journal_tail | split("\n") | map(select(length > 0))),
        active: $s.active,
        workers: ($s.workers // {}),
        roles: {
          plan: (($cfg.roles // {}).plan // null),
          apply: (($cfg.roles // {}).apply // null),
          review: (($cfg.roles // {}).review // ($cfg.review // {}).runner // null),
          boss: (($cfg.roles // {}).boss // null)
        },
        runners: ($cfg.runners // {}),
        lock: {path: ($project + "/.boss/run.lock"), held: $lock_held},
        started_at: ($s.started_at // null),
        updated_at: ($s.updated_at // null)
      }'
}

cmd_status() {
  local project_name="" json_only=0 arg project out
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --json) json_only=1 ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) usage_error "unexpected argument: $arg" ;;
    esac
  done
  project="$(resolve_project "$project_name")"
  out="$(status_build_json "$project")" || exit 1
  if [ "$json_only" -eq 1 ]; then
    printf '%s\n' "$out"
    return 0
  fi
  printf 'project: %s\n' "$project"
  printf '%s\n' "$out" | jq -r '
    "status: \(.status)" +
    (if .paused then " (paused)" else "" end),
    "active change: \(.active_change // "-")",
    "phase: \(.phase // "-")",
    "branch: \(.branch // "-")",
    (if .worker != null then
      if (.worker | type) == "string" then "worker: \(.worker)"
      else "worker: \(.worker.role // "?") \(.worker.runner // "?") [\(.worker.kind // "?")] agent=\(.worker.agent // "-") state=\(.worker.state // "-") model=\(.worker.model_status // .worker.model.status // "unknown")" end
     else "worker: -" end),
    (if .last_test != null then
      if (.last_test | type) == "string" then "last test: \(.last_test)"
      else "last test: \(.last_test.result // "unknown") (executed \(.last_test.count // 0), failed \(.last_test.failed // 0))" end
     else "last test: -" end),
    (if .last_review != null then
      if (.last_review | type) == "string" then "last review: \(.last_review)"
      else "last review: \(.last_review.result // "unknown")" +
        (if .last_review.model then " by \(.last_review.model)" else "" end) +
        (if (.last_review.model_status // "") != "" then " (\(.last_review.model_status))" else "" end) end
     else "last review: -" end),
    "limits: max_apply_fix_rounds=\(.limits.max_apply_fix_rounds // 3) max_review_rounds=\(.limits.max_review_rounds // 5)",
    "effective limits: max_apply_fix_rounds=\(.effective_limits.max_apply_fix_rounds // 3) max_review_rounds=\(.effective_limits.max_review_rounds // 5)",
    (.budget_overrides // {} | to_entries[] |
      "budget override \(.key): base=\(.value.base_limit // "?") extra=\(.value.extra_rounds // 0) effective=\(.value.effective_limit // "?") source=\(.value.source // "continue-extra") request=\(.value.request_id // "-")"),
    "budget window: test-fix \(.budgets.apply_fix_rounds // 0)/\(.budgets.max_apply_fix_rounds // 3), review \(.budgets.review_window_rounds // 0)/\(.budgets.max_review_rounds // 5)",
    (if (.supervisor // {}) != {} then
       (.supervisor // {}) as $sup
       | "supervisor: \($sup.status // "stopped")" +
         (if ($sup.pid // null) != null then " (pid \($sup.pid))" else "" end) +
         (if ($sup.live // false) then " live" else " not-running" end) +
         (if ($sup.stale // false) then " stale" else "" end) +
         (if ($sup.child_pid // null) != null then " child=\($sup.child_pid)" +
            (if ($sup.child_mode // null) != null then " mode=\($sup.child_mode)" else "" end)
          else "" end) +
         (if ($sup.child_outcome // null) != null then " child_outcome=\($sup.child_outcome)" else "" end) +
         (if ($sup.waiting_request_id // null) != null then " waiting_request=\($sup.waiting_request_id)" else "" end) +
         (if ($sup.retry_attempt // 0) > 0 then " retry=\($sup.retry_attempt)" else "" end) +
         (if ($sup.next_retry_at // null) != null then " next_retry=\($sup.next_retry_at)" else "" end) +
         (if ($sup.last_error // null) != null then " error=\($sup.last_error)" else "" end) +
         (if ($sup.stop_reason // null) != null then " stop_reason=\($sup.stop_reason)" else "" end)
     else empty end),
    (if (.pending_request // null) != null then
       (.pending_request) as $r
       | "operator request: \($r.id) [\($r.status // "pending")]",
         "operator request kind: \($r.kind)",
         "operator request change: \($r.change // "-")",
         "operator request phase: \($r.phase // "-")",
         "operator request reason: \($r.reason // "")",
         "operator request choices: \((($r.choices // []) | map(.id + (if .requires_extra_rounds then " --extra-rounds <n>" else "" end)) | join(", ")))",
         (($r.choices // [])[] |
           "  choice \(.id): \(.label // .id) - \(.description // "") [\(.command // ("boss answer " + $r.id + " " + .id))]"),
         "operator request answer: \($r.answer_command // ("boss answer " + $r.id + " <choice> [--extra-rounds <n>]"))",
         "operator request resume: \($r.resume_command // "boss resume") (\($r.consumes_with // "boss resume consumes the recorded answer"))",
         (if ($r.answer // null) != null then
            "operator request answered: \($r.answer.choice) (source \($r.answer.source // "-"))"
          else "operator request answer: unanswered (boss resume records the default)" end)
     else empty end),
    (if (.quota // null) != null then
      (
        ((if ((.quota.providers // {}) | length) > 0 then .quota.providers
          elif (.quota.provider // null) != null then {(.quota.provider): {status: (.quota.status // "unknown"), windows: (.quota.windows // {})}}
          else {} end)
         | to_entries[]
         | (if (.value.windows.five_hour.used_percent // null) != null then ((.value.windows.five_hour.used_percent | tostring) + "%") else "unknown" end) as $u5
         | (if (.value.windows.week.used_percent // null) != null then ((.value.windows.week.used_percent | tostring) + "%") else "unknown" end) as $uw
         | "quota \(.key): \(.value.status // "unknown") (5h \($u5), week \($uw))"),
        (if (.quota.quota_wait // null) != null then
           (.quota.quota_wait.blocking_windows // []) as $bw
           | if ($bw | length) > 0 then
               "quota wait: " + ($bw | map(
                 ((.provider // "unknown") | tostring) + " " + ((.window // "unknown") | tostring) + " " +
                 (if .used_percent != null then ((.used_percent | tostring) + "%") else "unknown%" end) +
                 " (threshold \(.threshold_percent // "unknown")%)"
               ) | join(", ")) + " until " + ((.quota.resume_at_iso // .quota.resume_at // "unknown") | tostring)
             else
               "quota wait: " + ((.quota.provider // "unknown") | tostring) + " until " + ((.quota.resume_at_iso // .quota.resume_at // "unknown") | tostring)
             end
         else empty end),
        ((.quota.warnings // [])[] | "quota warning: \(.)")
      )
     else empty end),
    "next change: \(.next_change // "-")",
    (if .goal != null then "goal: \(.goal)" else "goal: -" end),
    (if (.queue | length) > 0 then
      "queue:\n" + (.queue | map("  - \(.change) [\(.status)]") | join("\n"))
     else "queue: (empty)" end),
    (if (.journal_tail | length) > 0 then
      "journal:\n" + (.journal_tail | map("  " + .) | join("\n"))
     else "journal: (empty)" end)'
}

cmd_queue() {
  local sub="" project_name="" json_only=0 arg project
  if [ $# -gt 0 ]; then
    case "$1" in
      list|next|add|remove|set) sub="$1"; shift ;;
    esac
  fi
  [ -n "$sub" ] || sub="list"
  local add_change="" add_status="pending"
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --json) json_only=1 ;;
      --status) add_status="${1:-}"; shift ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$add_change" ]; then add_change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  project="$(resolve_project "$project_name")"
  case "$sub" in
    add)
      [ -n "$add_change" ] || usage_error "usage: boss queue add <change> [--status pending|done|active]"
      queue_add_change "$project" "$add_change" "$add_status" >/dev/null
      ;;
    remove)
      [ -n "$add_change" ] || usage_error "usage: boss queue remove <change>"
      queue_remove_change "$project" "$add_change" >/dev/null
      ;;
    set)
      [ -n "$add_change" ] || usage_error "usage: boss queue set <change> --status <status>"
      queue_set_status "$project" "$add_change" "$add_status" >/dev/null
      ;;
  esac
  local queue next
  queue="$(queue_list_json "$project")"
  if [ "$sub" = "next" ]; then
    next="$(printf '%s' "$queue" | jq -r '[.[] | select(.status == "pending" or .status == "active") | .change] | .[0] // empty')"
    if [ -z "$next" ] && [ -n "$(goal_text_of "$project")" ]; then
      next="$(goal_derived_change "$project")"
    fi
    if [ "$json_only" -eq 1 ]; then
      jq -nc --arg project "$project" --arg next "$next" '{project: $project, next_change: (if $next == "" then null else $next end)}'
    else
      [ -n "$next" ] && printf '%s\n' "$next"
    fi
    return 0
  fi
  if [ "$json_only" -eq 1 ]; then
    jq -nc --arg project "$project" --argjson queue "$queue" \
      '{project: $project, queue: $queue, items: $queue}'
  else
    printf '%s' "$queue" | jq -r '.[] | "- [\(if .status == "done" then "x" else " " end)] \(.change) [\(.status)]"'
  fi
}

cmd_goal() {
  local sub="show" project_name="" json_only=0 arg project text="" goal_file
  if [ $# -gt 0 ]; then
    case "$1" in
      show|set) sub="$1"; shift ;;
    esac
  fi
  local -a words=()
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --json) json_only=1 ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) words+=("$arg") ;;
    esac
  done
  project="$(resolve_project "$project_name")"
  goal_file="$(goal_file_for "$project")"
  if [ "$sub" = "set" ]; then
    [ "${#words[@]}" -gt 0 ] || usage_error "usage: boss goal set <text>"
    text="$(printf '%s ' "${words[@]}" | sed -e 's/[[:space:]]*$//')"
    mkdir -p "$(dirname "$goal_file")" 2>/dev/null || true
    printf '%s\n' "$text" >"$goal_file" || die_json "goal_write" "cannot write $goal_file"
    if [ "$json_only" -eq 1 ]; then
      jq -nc --arg project "$project" --arg goal "$text" --arg path "$goal_file" \
        '{project: $project, goal: $goal, path: $path, status: "set"}'
    else
      printf 'goal: %s\n' "$text"
    fi
    return 0
  fi
  text="$(goal_text_of "$project")"
  if [ "$json_only" -eq 1 ]; then
    jq -nc --arg project "$project" --arg goal "$text" \
      '{project: $project, goal: (if $goal == "" then null else $goal end)}'
  else
    [ -n "$text" ] && printf '%s\n' "$text"
  fi
}

cmd_journal() {
  local project_name="" json_only=0 tail_n=20 change="" tag="" arg project file
  local -a words=()
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --json) json_only=1 ;;
      --tail) tail_n="${1:-20}"; shift ;;
      --change) change="${1:-}"; shift ;;
      --tag) tag="${1:-}"; shift ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) words+=("$arg") ;;
    esac
  done
  project="$(resolve_project "$project_name")"
  file="$(journal_file_for "$project")"
  if [ "${#words[@]}" -gt 0 ]; then
    local text
    text="$(printf '%s ' "${words[@]}" | sed -e 's/[[:space:]]*$//')"
    local meta=""
    [ -n "$change" ] && meta="$meta change=$change"
    [ -n "$tag" ] && meta="$meta tag=$tag"
    journal_append "$project" "${text}${meta:+ ($(one_line "$meta"))}"
    if [ "$json_only" -eq 1 ]; then
      jq -nc --arg project "$project" --arg path "$file" --arg entry "$text" \
        '{project: $project, path: $path, status: "appended", entry: $entry}'
    else
      printf 'journal: appended to %s\n' "$file"
    fi
    return 0
  fi
  local content
  content=""
  [ -f "$file" ] && content="$(tail -n "$tail_n" "$file" 2>/dev/null || true)"
  if [ "$json_only" -eq 1 ]; then
    jq -nc --arg project "$project" --arg path "$file" --arg content "$content" \
      '{project: $project, path: $path, text: $content,
        entries: ($content | split("\n") | map(select(length > 0))),
        tail: $content}'
  else
    [ -n "$content" ] && printf '%s\n' "$content"
  fi
}
