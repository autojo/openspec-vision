#!/usr/bin/env bash
# boss-status -- part of the boss runtime, sourced by bin/boss after boss-lib.sh.
# Contains only function definitions; nothing runs when this file is sourced.

find_state_file() {
  local change="$1" project_name="${2:-}" norm files count f want
  norm="$(normalize_name "$change")"
  files="$(ls "$BOSS_APPLIES_DIR"/*-"$norm".json 2>/dev/null || true)"
  [ -n "$files" ] || die_json "no_apply" "no recorded apply for change '$change' (start one with 'boss dispatch $change')"
  count="$(printf '%s\n' "$files" | wc -l | tr -d ' ')"
  if [ "$count" -gt 1 ]; then
    if [ -n "$project_name" ]; then
      want="$(resolve_project "$project_name")" || exit 1
      for f in $files; do
        if [ "$(jq -r '.project' "$f")" = "$want" ]; then
          printf '%s' "$f"
          return 0
        fi
      done
    fi
    local names=""
    for f in $files; do names="$names $(jq -r '.project' "$f")"; done
    die_json "ambiguous_change" "change '$change' has applies in multiple projects:$names; pass --project to disambiguate"
  fi
  printf '%s' "$files"
}

# ----------------------------------------------------------------- status ---

# herdr_agent_of <target> -- the Herdr agent object as compact JSON, or empty
herdr_agent_of() {
  local out
  if out="$(herdr agent get "$1" 2>&1)"; then
    printf '%s' "$out" | jq -c '.result.agent // empty'
  fi
}

agent_state_of() {
  local obj
  obj="$(herdr_agent_of "$1")"
  if [ -n "$obj" ]; then
    printf '%s' "$obj" | jq -r '.agent_status // "unknown"'
  else
    printf 'no_agent'
  fi
}

status_one() {
  local change="$1" project_name="$2" json_only="$3" role_status="${4:-}"
  local state_file project agent runner pane_id tab_id workspace_id last_state last_state_at waiter_pid waiter_alive_flag
  local opencode_version permission_mode waiter_state muted=false waiter_field
  local transport acp_json acp_phase acp_stalled pending_permission pending_permissions last_stop_reason acp_usage acp_transcript acp_last_update
  local acp_child_alive acp_reader_alive acp_last_activity_at acp_last_activity_age acp_transport_lost_reason
  local worktree branch worktree_workspace merge_state merged merge_test kept review_root touches declared model_json
  local suite_lock_json suite_lock_desc owned_json owned_count cleanup_json
  state_file="$(find_state_file "$change" "$project_name")" || exit 1
  project="$(jq -r '.project' "$state_file")"
  suite_lock_json="$(suite_lock_state_json)"
  suite_lock_desc="$(suite_lock_state_desc "$suite_lock_json")"
  owned_json="$(state_reap_list_json "$state_file")"
  owned_count="$(printf '%s' "$owned_json" | jq -r '.owned_count // 0' 2>/dev/null || printf 0)"
  cleanup_json="$(jq -c '.cleanup // null' "$state_file" 2>/dev/null || printf null)"
  runner="$(jq -r '.runner // empty' "$state_file" 2>/dev/null || true)"
  model_json="$(model_state_json "$state_file")"
  muted="$(jq -r '.model.mismatch_reported // false' "$state_file" 2>/dev/null || printf false)"
  [ "$muted" = "true" ] || muted=false
  transport="$(jq -r '.transport // "herdr"' "$state_file" 2>/dev/null || printf herdr)"
  acp_json="$(jq -c '.acp // null' "$state_file" 2>/dev/null || printf null)"
  acp_phase="$(jq -r '.acp.phase // "unknown"' "$state_file" 2>/dev/null || printf unknown)"
  acp_stalled="$(jq -r '.acp.stalled // false' "$state_file" 2>/dev/null || printf false)"
  pending_permission="$(jq -c '.acp.pending_permission // null' "$state_file" 2>/dev/null || printf null)"
  pending_permissions="$(jq -c '.acp.pending_permissions // (if .acp.pending_permission != null then [.acp.pending_permission] else [] end)' "$state_file" 2>/dev/null || printf '[]')"
  last_stop_reason="$(jq -r '.acp.last_stop_reason // empty' "$state_file" 2>/dev/null || true)"
  acp_usage="$(jq -c '.acp.usage // null' "$state_file" 2>/dev/null || printf null)"
  acp_transcript="$(jq -r '.acp.transcript // empty' "$state_file" 2>/dev/null || true)"
  acp_last_update="$(jq -r '.acp.last_update // empty' "$state_file" 2>/dev/null || true)"
  # '// empty' would swallow a legitimate false; keep the boolean string.
  acp_child_alive="$(jq -r 'if .acp.child_alive == null then empty else (.acp.child_alive | tostring) end' "$state_file" 2>/dev/null || true)"
  acp_reader_alive="$(jq -r 'if .acp.reader_alive == null then empty else (.acp.reader_alive | tostring) end' "$state_file" 2>/dev/null || true)"
  acp_last_activity_at="$(jq -r '.acp.last_activity_at // empty' "$state_file" 2>/dev/null || true)"
  acp_transport_lost_reason="$(jq -r '.acp.transport_lost_reason // empty' "$state_file" 2>/dev/null || true)"
  acp_last_activity_age=""
  if [ -n "$acp_last_activity_at" ]; then
    local activity_epoch
    activity_epoch="$(epoch_of_iso "$acp_last_activity_at")"
    [ -n "$activity_epoch" ] && acp_last_activity_age=$(( $(date +%s) - activity_epoch ))
  fi
  worktree="$(jq -r '.worktree // empty' "$state_file" 2>/dev/null || true)"
  branch="$(jq -r '.branch // empty' "$state_file" 2>/dev/null || true)"
  worktree_workspace="$(jq -r '.worktree_workspace // empty' "$state_file" 2>/dev/null || true)"
  merge_state="$(jq -r '.merge_state // "none"' "$state_file" 2>/dev/null || true)"
  merged="$(jq -r '.merged // false' "$state_file" 2>/dev/null || printf false)"
  merge_test="$(jq -r '.merge_test // "not_run"' "$state_file" 2>/dev/null || true)"
  kept="$(jq -r '.kept // false' "$state_file" 2>/dev/null || printf false)"
  touches="$(jq -c '.touches // []' "$state_file" 2>/dev/null || printf '[]')"
  declared="$(jq -r '.declared // false' "$state_file" 2>/dev/null || printf false)"
  review_root="${worktree:-$project}"
  agent="$(jq -r '.agent' "$state_file")"
  pane_id="$(jq -r '.pane_id' "$state_file")"
  tab_id="$(jq -r '.tab_id' "$state_file")"
  workspace_id="$(jq -r '.workspace_id' "$state_file")"
  last_state="$(jq -r '.last_state // ""' "$state_file")"
  last_state_at="$(jq -r '.last_state_at // ""' "$state_file")"
  opencode_version="$(jq -r '.opencode_version // empty' "$state_file")"
  permission_mode="$(jq -r '.permission_mode // empty' "$state_file")"
  waiter_pid="$(effective_waiter_pid "$state_file")"
  waiter_alive_flag=false
  effective_waiter_alive "$state_file" && waiter_alive_flag=true
  if [ -z "$waiter_pid" ]; then
    waiter_state="none"
  elif [ "$waiter_alive_flag" = true ]; then
    waiter_state="alive"
  else
    waiter_state="dead"
  fi
  waiter_field="$waiter_state"
  [ "$muted" = true ] && waiter_field="muted"

  local herdr_agent agent_state pane_json
  herdr_agent="$(herdr_agent_of "$pane_id")"
  if [ -n "$herdr_agent" ]; then
    agent_state="$(printf '%s' "$herdr_agent" | jq -r '.agent_status // "unknown"')"
  else
    herdr_agent="null"
    agent_state="no_agent"
  fi
  if [ "$transport" = "acp" ]; then
    # An ACP apply has no Herdr agent: its phase is the state, and the tab is
    # only a transcript view.
    herdr_agent="null"
    case "$acp_phase" in
      starting|working) agent_state="working" ;;
      blocked) agent_state="blocked" ;;
      idle) agent_state="idle" ;;
      failed) agent_state="failed" ;;
      closed) agent_state="closed" ;;
      *) agent_state="$acp_phase" ;;
    esac
    # Liveness came from the supervisor above; a recorded but dead supervisor
    # frees the slot and wakes the boss once. No pid yet means the supervisor
    # has not started, not that it died.
    if [ "$waiter_alive_flag" != true ] && [ -n "$(acp_supervisor_pid "$state_file")" ]; then
      acp_report_dead "$state_file"
    fi
  fi
  pane_json="$(jq -nc --argjson a "$herdr_agent" --arg p "$pane_id" --arg t "$tab_id" --arg w "$workspace_id" \
    '{pane_id: ($a.pane_id // $p), tab_id: ($a.tab_id // $t), workspace_id: ($a.workspace_id // $w), cwd: ($a.cwd // null), focused: ($a.focused // null)}')"

  local tasks_json tasks_open tasks_done tasks_total tasks_path
  tasks_path="$(tasks_file_for "$review_root" "$change")"
  if [ -n "$tasks_path" ]; then
    tasks_open="$(grep -c '^[[:space:]]*- \[ \]' "$tasks_path" || true)"
    tasks_done="$(grep -c '^[[:space:]]*- \[x\]' "$tasks_path" || true)"
    tasks_total=$((tasks_open + tasks_done))
    tasks_json="$(jq -nc --argjson o "$tasks_open" --argjson d "$tasks_done" --argjson t "$tasks_total" '{missing: false, open: $o, done: $d, total: $t}')"
  else
    tasks_json='{"missing":true,"open":null,"done":null,"total":null}'
  fi

  local changed_files diff_stat
  changed_files="$(git -C "$review_root" status --short 2>/dev/null || true)"
  diff_stat="$(git -C "$review_root" diff --stat 2>/dev/null || true)"

  local base_head commits diff_stat_range summary
  base_head="$(git_range_base "$review_root" "$(jq -r '.base_head // empty' "$state_file")")"
  commits=""
  diff_stat_range=""
  if [ -n "$base_head" ]; then
    commits="$(git -C "$review_root" log --oneline "$base_head..HEAD" 2>/dev/null || true)"
    diff_stat_range="$(git -C "$review_root" diff --stat "$base_head..HEAD" 2>/dev/null || true)"
  fi
  summary="$(jq -r '.summary // empty' "$state_file")"
  [ -n "$summary" ] || summary="$(last_event_field "$(events_file_for "$project" "$change")" summary summary)"

  local inbox_pending
  inbox_pending="$(inbox_count "$project" "$change")"

  local dialog=""
  if [ "$agent_state" = "blocked" ]; then
    if [ "$transport" = "acp" ]; then
      dialog="$(printf '%s' "$pending_permissions" | jq -r '
        if length == 0 then "pending permission"
        else .[] |
          ((.tool_call_id // "?") + ": " + (.title // "permission request")
          + (if (.raw_input.command // .raw_input.path // "") != "" then
               " -- " + (.raw_input.command // .raw_input.path) else "" end)
          + " (options: " + ([.options[]?.optionId] | join(", ")) + ")")
        end' 2>/dev/null || printf 'pending permission')"
    else
      dialog="$(herdr agent read "$pane_id" --source visible 2>/dev/null || true)"
    fi
  fi

  local boss_wakeup boss boss_pane boss_reachable boss_name_ok boss_state
  local boss_workspace_state boss_pane_state
  boss_workspace_state="$(jq -r '.boss_workspace // .workspace_id // empty' "$state_file" 2>/dev/null || true)"
  boss_pane_state="$(jq -r '.boss_pane // empty' "$state_file" 2>/dev/null || true)"
  boss_wakeup="$(boss_wakeup_check "$boss_workspace_state" "$(jq -r '.boss // empty' "$state_file")" "$boss_pane_state")"
  boss="$(printf '%s' "$boss_wakeup" | jq -r '.boss // ""')"
  boss_pane="$(printf '%s' "$boss_wakeup" | jq -r '.boss_pane // ""')"
  boss_reachable="$(printf '%s' "$boss_wakeup" | jq -r '.boss_reachable')"
  boss_name_ok="$(printf '%s' "$boss_wakeup" | jq -r '.boss_name_ok')"
  boss_state="$(printf '%s' "$boss_wakeup" | jq -r '.state')"

  local wake_plan wake_target last_wake events_file
  wake_plan="$(boss_wake_plan "$state_file")"
  wake_target="$(printf '%s' "$wake_plan" | jq -c '.next // null')"
  events_file="$(events_file_for "$project" "$change")"
  last_wake="$(last_wake_event "$events_file")"

  local lessons_global_json lessons_project_json gfile pfile
  lessons_global_json="[]"
  lessons_project_json="[]"
  gfile="$(lessons_global_path 2>/dev/null || true)"
  pfile="$(lessons_project_path "$project" 2>/dev/null || true)"
  [ -n "$gfile" ] && lessons_global_json="$(lessons_active_json "$gfile")"
  [ -n "$pfile" ] && lessons_project_json="$(lessons_active_json "$pfile")"

  local mission_st mission_state mission_human mission_external
  mission_st="$(mission_done_state "$project" "$change")"
  mission_state="$(printf '%s' "$mission_st" | jq -r '.state')"
  mission_human="$(printf '%s' "$mission_st" | jq -c '.human_tasks // []')"
  mission_external="$(printf '%s' "$mission_st" | jq -c '.external_tasks // []')"

  local json
  [ -n "$role_status" ] || role_status='{"profile":null,"active_profile":null,"agents":{},"resolved_agents":{},"profile_agents":{},"resolved":{},"roles":{}}'
  json="$(jq -n \
    --argjson role_status "$role_status" \
    --arg change "$change" --arg project "$project" --arg agent "$agent" \
    --arg agent_state "$agent_state" --arg pane_id "$pane_id" --arg tab_id "$tab_id" \
    --arg workspace_id "$workspace_id" --arg last_state "$last_state" --arg last_state_at "$last_state_at" \
    --argjson tasks "$tasks_json" --arg dialog "$dialog" \
    --argjson herdr_agent "$herdr_agent" --argjson pane "$pane_json" --arg note "$(jq -r '.note // ""' "$state_file")" \
    --arg waiter_pid "$waiter_pid" --argjson waiter_alive "$waiter_alive_flag" \
    --arg waiter "$waiter_field" --argjson muted "$muted" \
    --argjson inbox_pending "$inbox_pending" \
    --argjson changed_files "$(printf '%s' "$changed_files" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
    --argjson diff_stat "$(printf '%s' "$diff_stat" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
    --arg base_head "$base_head" \
    --argjson commits "$(printf '%s' "$commits" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
    --argjson diff_stat_range "$(printf '%s' "$diff_stat_range" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
    --arg summary "$summary" \
    --argjson lessons_global "$lessons_global_json" --argjson lessons_project "$lessons_project_json" \
    --argjson wake_plan "$wake_plan" --argjson wake_target "$wake_target" \
    --argjson last_wake "$last_wake" \
    --arg boss "$boss" --arg boss_pane "$boss_pane" \
    --argjson boss_reachable "$boss_reachable" --argjson boss_name_ok "$boss_name_ok" \
    --arg state "$mission_state" --argjson human_tasks "$mission_human" \
    --argjson external_tasks "$mission_external" \
    --arg opencode_version "$opencode_version" --arg permission_mode "$permission_mode" \
    --arg runner "$runner" \
    --arg transport "$transport" --argjson acp "$acp_json" --arg acp_phase "$acp_phase" --argjson acp_stalled "$acp_stalled" \
    --argjson pending_permission "$pending_permission" --argjson pending_permissions "$pending_permissions" --arg last_stop_reason "$last_stop_reason" \
    --argjson acp_usage "$acp_usage" --arg acp_transcript "$acp_transcript" --arg acp_last_update "$acp_last_update" \
    --arg acp_child_alive "$acp_child_alive" --arg acp_reader_alive "$acp_reader_alive" \
    --arg acp_last_activity_at "$acp_last_activity_at" --arg acp_last_activity_age "$acp_last_activity_age" \
    --arg acp_transport_lost_reason "$acp_transport_lost_reason" \
    --arg worktree "$worktree" --arg branch "$branch" --arg worktree_workspace "$worktree_workspace" \
    --arg merge_state "$merge_state" --argjson merged "$merged" --arg merge_test "$merge_test" \
    --argjson kept "$kept" --argjson touches "$touches" --argjson declared "$declared" --argjson model "$model_json" \
    --argjson suite_lock "$suite_lock_json" \
    --argjson owned "$owned_json" --argjson cleanup "$cleanup_json" \
    '{change: $change, project: $project, agent: $agent, runner: (if $runner == "" then null else $runner end), model: $model, agent_state: $agent_state, agent_status: $agent_state, pane_id: $pane_id, tab_id: $tab_id, workspace_id: $workspace_id, transport: $transport, acp: (if $transport == "acp" then $acp else null end), acp_phase: (if $transport == "acp" then $acp_phase else null end), acp_stalled: (if $transport == "acp" then $acp_stalled else null end), pending_permission: (if $transport == "acp" then $pending_permission else null end), pending_permissions: (if $transport == "acp" then $pending_permissions else [] end), last_stop_reason: (if $last_stop_reason == "" then null else $last_stop_reason end), acp_usage: (if $transport == "acp" then $acp_usage else null end), acp_transcript: (if $acp_transcript == "" then null else $acp_transcript end), acp_last_update: (if $acp_last_update == "" then null else $acp_last_update end), acp_child_alive: (if $transport == "acp" then (if $acp_child_alive == "" then null else ($acp_child_alive == "true") end) else null end), acp_reader_alive: (if $transport == "acp" then (if $acp_reader_alive == "" then null else ($acp_reader_alive == "true") end) else null end), acp_last_activity_at: (if $acp_last_activity_at == "" then null else $acp_last_activity_at end), acp_last_activity_age_s: (if $acp_last_activity_age == "" then null else ($acp_last_activity_age | tonumber? // null) end), acp_transport_lost_reason: (if $acp_transport_lost_reason == "" then null else $acp_transport_lost_reason end), worktree: (if $worktree == "" then null else $worktree end), branch: (if $branch == "" then null else $branch end), worktree_workspace: (if $worktree_workspace == "" then null else $worktree_workspace end), merge_state: $merge_state, merged: $merged, merge_test: $merge_test, kept: $kept, touches: $touches, declared: $declared, pane: $pane, herdr_agent: $herdr_agent, waiter_pid: (if $waiter_pid == "" then null else ($waiter_pid | tonumber? // $waiter_pid) end), waiter_alive: $waiter_alive, waiter: $waiter, muted: $muted, inbox_pending: $inbox_pending, note: (if $note == "" then null else $note end), summary: (if $summary == "" then null else $summary end), last_state: $last_state, last_state_at: $last_state_at, tasks: $tasks, state: $state, human_tasks: $human_tasks, external_tasks: $external_tasks, opencode_version: (if $opencode_version == "" then null else ($opencode_version | tonumber? // null) end), permission_mode: (if $permission_mode == "" then null else $permission_mode end), lessons: {global: $lessons_global, project: $lessons_project}, git: {base_head: (if $base_head == "" then null else $base_head end), commits: $commits, diff_stat_range: $diff_stat_range, changed_files: $changed_files, diff_stat: $diff_stat}, blocked_dialog: (if $dialog == "" then null else $dialog end), boss: (if $boss == "" then null else $boss end), boss_pane: (if $boss_pane == "" then null else $boss_pane end), boss_reachable: $boss_reachable, boss_name_ok: $boss_name_ok, wake_plan: $wake_plan, wake_target: $wake_target, last_wake: $last_wake, suite_lock: $suite_lock, processes_owned: ($owned.owned // []), processes_owned_count: ($owned.owned_count // 0), cleanup: $cleanup} + $role_status')"

  if [ "$json_only" -eq 1 ]; then
    printf '%s\n' "$json"
    return 0
  fi

  printf 'change: %s\n' "$change"
  printf 'project: %s\n' "$project"
  if [ "$(printf '%s' "$role_status" | jq -r '.profile // empty')" != "" ]; then
    printf 'profile: %s\n' "$(printf '%s' "$role_status" | jq -r '.profile')"
  fi
  status_resolved_agents_line "$role_status"
  printf 'suite_lock: %s\n' "$suite_lock_desc"
  if [ -n "$worktree" ]; then
    printf 'worktree: %s\n' "$worktree"
    printf 'branch: %s\n' "${branch:-unknown}"
  fi
  printf 'merge: %s (merged: %s, test: %s)\n' "$merge_state" "$merged" "$merge_test"
  if [ "$declared" = "true" ]; then
    printf 'locks: %s\n' "$(printf '%s' "$touches" | jq -r 'if length == 0 then "none" else join(", ") end')"
  else
    printf 'locks: undeclared (exclusive)\n'
  fi
  if [ -n "$opencode_version" ]; then
    printf 'opencode: v%s (permission %s)\n' "$opencode_version" "${permission_mode:-unknown}"
  elif [ -n "$permission_mode" ]; then
    printf 'permission: %s (OpenCode version unknown)\n' "$permission_mode"
  fi
  printf 'agent: %s (%s)\n' "$agent" "$agent_state"
  printf '%s\n' "$model_json" | jq -r '
    if .status == "unknown" then
      "model: unknown (no model was recorded; state from an older runtime)"
    else
      "model: " + (.declared // "unpinned") + " (" + .status + ")"
      + (if (.effort_declared // "") != "" then ", effort " + .effort_declared else "" end)
      + (if (.provider // "") != "" then ", provider " + .provider else "" end)
      + (if (.billing // "") != "" then ", billing " + .billing else "" end)
      + "\n  confirmed: " + (.confirmed // "none")
      + (if (.effort_confirmed // "") != "" then " (effort " + .effort_confirmed + ")" else "" end)
      + ", source " + (.source // "none")
      + (if (.checked_at // "") != "" then " at " + .checked_at else "" end)
      + (if ((.warnings // []) | length) > 0 then "\n  warning: " + ((.warnings | join("; "))) else "" end)
      + (if .warning_80 == true then "\n  warning: " + (.warning // "passed 80 percent of the limit") else "" end)
      + (if .status == "mismatch" and (.actual // null) != null then "\n  actual: " + (.actual | tostring) else "" end)
      + "\n  cost: " + (if (.billing // "") == "quota" then "quota"
                       elif (.cost_usd // null) == null then "unknown"
                       else ((.cost_usd | tostring) + " USD") end)
      + ", tokens " + (if (.tokens // null) == null then "unknown" else (.tokens | tostring) end)
      + (if (.limit_usd // null) != null then ", limit " + (.limit_usd | tostring) + " USD" else "" end)
      + (if (.limit_tokens // null) != null then ", limit " + (.limit_tokens | tostring) + " tokens" else "" end)
      + (if ((.seen // []) | length) > 1 then "\n  seen: " + (.seen | join(", ")) else "" end)
    end'
  if [ "$transport" = "acp" ]; then
    printf 'transport: acp (%s, model %s, mode %s)\n' \
      "$(jq -r '.acp.command // "-"' "$state_file")" \
      "$(jq -r '.acp.model // "-"' "$state_file")" \
      "$(jq -r '.acp.mode // "-"' "$state_file")"
    [ -n "$runner" ] && printf 'runner: %s\n' "$runner"
    printf 'acp phase: %s\n' "$acp_phase"
    printf 'acp child: %s, reader: %s\n' "${acp_child_alive:-unknown}" "${acp_reader_alive:-unknown}"
    if [ -n "$acp_last_activity_at" ]; then
      printf 'acp last activity: %s at %s (%ss ago)\n' \
        "${acp_last_update:-no transcript activity}" "$acp_last_activity_at" "${acp_last_activity_age:-?}"
    fi
    if [ "$acp_stalled" = "true" ]; then
      printf 'acp stalled: yes -- no transcript progress; last activity: %s, child: %s, reader: %s\n' \
        "${acp_last_update:-unknown}" "${acp_child_alive:-unknown}" "${acp_reader_alive:-unknown}"
      if [ "$acp_reader_alive" = "false" ]; then
        printf 'acp hint: the protocol reader is gone; use boss retrigger %s to continue in the same worktree\n' "$change"
      fi
    fi
    if [ "$pending_permission" != "null" ]; then
      if [ "$(printf '%s' "$pending_permissions" | jq 'length')" -gt 1 ]; then
        printf 'pending permissions (%s):\n' "$(printf '%s' "$pending_permissions" | jq 'length')"
        printf '%s' "$pending_permissions" | jq -r '.[] | "- \(.tool_call_id // "?") -- \(.title // "permission request")\(if (.raw_input.command // .raw_input.path // "") != "" then " -- " + (.raw_input.command // .raw_input.path) else "" end) (options: \([.options[]?.optionId] | join(", ")))"'
      else
        printf 'pending permission: %s\n' "$dialog"
      fi
    fi
    if [ -n "$last_stop_reason" ]; then
      printf 'last stop: %s' "$last_stop_reason"
      [ "$last_stop_reason" = "transport_lost" ] && [ -n "$acp_transport_lost_reason" ] \
        && printf ' (%s)' "$acp_transport_lost_reason"
      [ "$acp_usage" != "null" ] && printf ' (usage %s)' "$(printf '%s' "$acp_usage" | jq -c '.')"
      printf '\n'
    fi
    [ -n "$acp_last_update" ] && printf 'last update: %s\n' "$acp_last_update"
    [ -n "$acp_transcript" ] && printf 'transcript: %s\n' "$acp_transcript"
  fi
  printf 'tab/pane: %s / %s (workspace %s)\n' "$tab_id" "$pane_id" "$workspace_id"
  if [ "${owned_count:-0}" -gt 0 ] 2>/dev/null; then
    printf 'processes owned: %s (%s)\n' "$owned_count" \
      "$(printf '%s' "$owned_json" | jq -r '[.owned[]? | ((.pid | tostring) + ":" + (.cmd // "?"))] | join(", ")' 2>/dev/null || true)"
  fi
  if [ "$cleanup_json" != "null" ] && [ -n "$cleanup_json" ]; then
    printf 'cleanup: %s -- %s\n' \
      "$(printf '%s' "$cleanup_json" | jq -r '.state // "unknown"' 2>/dev/null || printf unknown)" \
      "$(printf '%s' "$cleanup_json" | jq -r '.last_error // "incomplete"' 2>/dev/null || printf incomplete)"
  fi
  case "$waiter_field" in
    muted) printf 'waiter: muted (pid %s) -- model mismatch reported; boss wait %s clears it\n' "${waiter_pid:-none}" "$change" ;;
    alive) printf 'waiter: alive (pid %s)\n' "$waiter_pid" ;;
    dead)  printf 'waiter: DEAD -- the apply is not watched; boss wait %s\n' "$change" ;;
    none)  printf 'waiter: none -- boss wait %s\n' "$change" ;;
  esac
  if [ "$inbox_pending" -gt 0 ]; then
    printf 'inbox: %s pending -- boss inbox\n' "$inbox_pending"
  fi
  if [ "$boss_state" = "name_stale" ]; then
    printf 'warning: workspace boss %s on pane %s lost its Herdr name; the waiter may not wake it (run boss claim there to heal it)\n' "${boss:-unknown}" "${boss_pane:-unknown}"
  elif [ "$boss_state" = "not_reachable" ]; then
    printf 'warning: workspace boss %s on pane %s is not reachable and no fallback boss was found\n' "${boss:-unknown}" "${boss_pane:-unknown}"
  fi
  if [ "$(printf '%s' "$wake_target" | jq -r 'if . == null then "none" else "ok" end')" = "none" ]; then
    printf 'wake next: no safe target\n'
  else
    printf 'wake next: %s (pane %s, workspace %s, source %s)\n' \
      "$(printf '%s' "$wake_target" | jq -r '.target')" \
      "$(printf '%s' "$wake_target" | jq -r '.pane // "-"')" \
      "$(printf '%s' "$wake_target" | jq -r '.workspace // "-"')" \
      "$(printf '%s' "$wake_target" | jq -r '.source')"
  fi
  printf '%s' "$wake_plan" | jq -r '.skipped[]? | "wake skipped: \(.target) (\(.source), reason: \(.reason))"'
  if [ "$(printf '%s' "$last_wake" | jq -r 'if . == null then "none" else "ok" end')" = "none" ]; then
    printf 'last wake: none\n'
  elif [ "$(printf '%s' "$last_wake" | jq -r '.event')" = "wake" ]; then
    printf 'last wake: %s at %s (pane %s, workspace %s, state %s)\n' \
      "$(printf '%s' "$last_wake" | jq -r '.target // "-"')" \
      "$(printf '%s' "$last_wake" | jq -r '.t // "-"')" \
      "$(printf '%s' "$last_wake" | jq -r '.pane // "-"')" \
      "$(printf '%s' "$last_wake" | jq -r '.workspace // "-"')" \
      "$(printf '%s' "$last_wake" | jq -r '.state // "-"')"
  else
    printf 'last wake: FAILED at %s (reason: %s, tried: %s)\n' \
      "$(printf '%s' "$last_wake" | jq -r '.t // "-"')" \
      "$(printf '%s' "$last_wake" | jq -r '.reason // "unknown"')" \
      "$(printf '%s' "$last_wake" | jq -r '(.tried // []) | join(", ") | if . == "" then "-" else . end')"
  fi
  if [ "$(printf '%s' "$tasks_json" | jq -r '.missing')" = "true" ]; then
    printf 'tasks: missing (no tasks.md)\n'
  else
    printf 'tasks: %s open, %s done\n' "$(printf '%s' "$tasks_json" | jq -r '.open')" "$(printf '%s' "$tasks_json" | jq -r '.done')"
  fi
  printf 'state: %s\n' "$mission_state"
  if [ "$mission_state" = "waiting_human" ]; then
    printf 'waiting for human tasks:\n'
    printf '%s' "$mission_human" | jq -r '.[] | "- \(.text) [criterion: \(.criterion)]"'
    if [ "$(printf '%s' "$mission_external" | jq 'length')" -gt 0 ]; then
      printf 'waiting for external verification:\n'
      printf '%s' "$mission_external" | jq -r '.[] | "- \(.text) [criterion: \(.criterion)]"'
    fi
  fi
  if [ -n "$summary" ]; then
    printf 'summary (last agent output):\n%s\n' "$summary"
  fi
  if [ -n "$commits" ]; then
    printf 'git log --oneline %s..HEAD:\n%s\n' "$base_head" "$commits"
  fi
  if [ -n "$changed_files" ]; then
    printf 'git status --short:\n%s\n' "$changed_files"
  else
    printf 'git: working tree clean\n'
  fi
  if [ -n "$diff_stat" ]; then
    printf 'git diff --stat:\n%s\n' "$diff_stat"
  fi
  if [ "$(printf '%s' "$lessons_global_json" | jq 'length')" -gt 0 ]; then
    printf 'lessons (global):\n%s\n' "$(printf '%s' "$lessons_global_json" | jq -r 'join("\n")')"
  fi
  if [ "$(printf '%s' "$lessons_project_json" | jq 'length')" -gt 0 ]; then
    printf 'lessons (project):\n%s\n' "$(printf '%s' "$lessons_project_json" | jq -r 'join("\n")')"
  fi
  if [ "$agent_state" = "blocked" ] && [ -n "$dialog" ]; then
    printf 'blocked dialog:\n%s\n' "$dialog"
  fi
  printf '%s\n' "$json"
}

# status_role_agent_label <role-status-json> <role> -- the resolved agent label
# for text output: the named agent and its tag when they add information, then
# the runner that executes it; an untagged role names the runner.
status_role_agent_label() {
  local role_status="$1" role="$2" name tag runner label
  name="$(printf '%s' "$role_status" | jq -r --arg r "$role" '.agents[$r].name // empty')"
  tag="$(printf '%s' "$role_status" | jq -r --arg r "$role" '.agents[$r].tag // empty')"
  runner="$(printf '%s' "$role_status" | jq -r --arg r "$role" '.agents[$r].runner // empty')"
  if [ -n "$name" ]; then
    label="$name"
    if [ -n "$tag" ] && [ "$tag" != "$name" ]; then
      label="${label}[$tag]"
    fi
    if [ -n "$runner" ] && [ "$runner" != "$name" ]; then
      label="$label($runner)"
    fi
  elif [ -n "$runner" ]; then
    label="$runner"
  else
    label="-"
  fi
  printf '%s\n' "$label"
}

# status_resolved_agents_line <role-status-json> -- one text line naming the
# resolved plan, apply and review agents.
status_resolved_agents_line() {
  local role_status="$1"
  printf 'resolved agents: plan=%s apply=%s review=%s\n' \
    "$(status_role_agent_label "$role_status" plan)" \
    "$(status_role_agent_label "$role_status" apply)" \
    "$(status_role_agent_label "$role_status" review)"
}

# agent_runner_label <agent> <runner> -- the aggregate row names the runner
# that drives the apply, so an ACP apply is not mistaken for its pane name.
agent_runner_label() {
  if [ -n "$2" ]; then printf '%s/%s' "$1" "$2"; else printf '%s' "$1"; fi
}

status_all() {
  local json_only="$1" role_status="${2:-}"
  [ -n "$role_status" ] || role_status='{"profile":null,"active_profile":null,"agents":{},"resolved_agents":{},"profile_agents":{},"resolved":{},"roles":{}}'
  local files state_file agent agent_state waiter_pid waiter_alive_flag inbox_pending muted e json="[]" idx mission_state
  local opencode_version permission_mode transport acp_phase runner pending_count pending_ids pending_text model_json
  local suite_lock_json suite_lock_desc owned_json owned_count cleanup_json
  suite_lock_json="$(suite_lock_state_json)"
  suite_lock_desc="$(suite_lock_state_desc "$suite_lock_json")"
  files="$(ls "$BOSS_APPLIES_DIR"/*.json 2>/dev/null || true)"
  if [ "$json_only" -eq 0 ]; then
    if [ "$(printf '%s' "$role_status" | jq -r '.profile // empty')" != "" ]; then
      printf 'profile: %s\n' "$(printf '%s' "$role_status" | jq -r '.profile')"
    fi
    status_resolved_agents_line "$role_status"
    printf 'suite_lock: %s\n' "$suite_lock_desc"
    if [ -z "$files" ]; then
      printf 'no applies recorded\n'
    fi
  fi
  idx=0
  for state_file in $files; do
    idx=$((idx + 1))
    agent="$(jq -r '.agent' "$state_file")"
    agent_state="$(agent_state_of "$agent")"
    transport="$(jq -r '.transport // "herdr"' "$state_file" 2>/dev/null || printf herdr)"
    acp_phase="$(jq -r '.acp.phase // "unknown"' "$state_file" 2>/dev/null || printf unknown)"
    if [ "$transport" = "acp" ]; then
      case "$acp_phase" in
        starting|working) agent_state="working" ;;
        blocked) agent_state="blocked" ;;
        idle) agent_state="idle" ;;
        failed) agent_state="failed" ;;
        closed) agent_state="closed" ;;
        *) agent_state="$acp_phase" ;;
      esac
    fi
    # Same liveness rule as the per-apply view: an ACP apply is watched by its
    # supervisor, a native one by its waiter.
    waiter_pid="$(effective_waiter_pid "$state_file")"
    waiter_alive_flag=false
    effective_waiter_alive "$state_file" && waiter_alive_flag=true
    runner="$(jq -r '.runner // empty' "$state_file" 2>/dev/null || true)"
    model_json="$(model_state_json "$state_file")"
    muted="$(jq -r '.model.mismatch_reported // false' "$state_file" 2>/dev/null || printf false)"
    [ "$muted" = "true" ] || muted=false
    pending_count="$(jq -r '(.acp.pending_permissions // (if .acp.pending_permission != null then [.acp.pending_permission] else [] end)) | length' "$state_file" 2>/dev/null || printf 0)"
    pending_ids="$(jq -c '(.acp.pending_permissions // (if .acp.pending_permission != null then [.acp.pending_permission] else [] end)) | map(.tool_call_id // "?")' "$state_file" 2>/dev/null || printf '[]')"
    pending_text="$(printf '%s' "$pending_ids" | jq -r 'join(", ")')"
    inbox_pending="$(inbox_count "$(jq -r '.project' "$state_file")" "$(jq -r '.change' "$state_file")")"
    mission_state="$(mission_done_state "$(jq -r '.project' "$state_file")" "$(jq -r '.change' "$state_file")" | jq -r '.state')"
    opencode_version="$(jq -r '.opencode_version // empty' "$state_file")"
    permission_mode="$(jq -r '.permission_mode // empty' "$state_file")"
    owned_json="$(state_reap_list_json "$state_file")"
    owned_count="$(printf '%s' "$owned_json" | jq -r '.owned_count // 0' 2>/dev/null || printf 0)"
    cleanup_json="$(jq -c '.cleanup // null' "$state_file" 2>/dev/null || printf null)"
    e="$(jq -c --argjson role_status "$role_status" --arg s "$agent_state" --argjson wa "$waiter_alive_flag" --argjson ip "$inbox_pending" --arg ms "$mission_state" \
      --arg ov "$opencode_version" --arg pm "$permission_mode" --arg tr "$transport" --arg ap "$acp_phase" \
      --arg rn "$runner" --argjson pc "$pending_count" --argjson pids "$pending_ids" --arg wpid "$waiter_pid" \
      --argjson model "$model_json" --argjson muted "$muted" --argjson owned "$owned_json" --argjson cleanup "$cleanup_json" \
      '. + {agent_state: $s, waiter_alive: $wa, inbox_pending: $ip, waiter_pid: (if $wpid == "" then null else ($wpid | tonumber? // $wpid) end), muted: $muted, waiter: (if $muted then "muted" else null end)} | {change, project, agent, runner: (if $rn == "" then null else $rn end), model: $model, agent_state, waiter_pid, waiter_alive, muted, waiter: (if $muted then "muted" else null end), inbox_pending, pane_id, tab_id, workspace_id, transport: $tr, acp_phase: (if $tr == "acp" then $ap else null end), acp_stalled: (if $tr == "acp" then (.acp.stalled // false) else null end), pending_count: (if $tr == "acp" then $pc else 0 end), pending_ids: (if $tr == "acp" then $pids else [] end), worktree: (.worktree // null), branch: (.branch // null), merge_state: (.merge_state // "none"), merged: (.merged // false), merge_test: (.merge_test // "not_run"), kept: (.kept // false), touches: (.touches // []), declared: (.declared // false), last_state, last_state_at, state: $ms, opencode_version: (if $ov == "" then null else ($ov | tonumber? // null) end), permission_mode: (if $pm == "" then null else $pm end), processes_owned: ($owned.owned // []), processes_owned_count: ($owned.owned_count // 0), cleanup: $cleanup} + $role_status' "$state_file")"
    json="$(printf '%s' "$json" | jq -c --argjson e "$e" '. + [$e]')"
    if [ "$json_only" -eq 0 ]; then
      if [ "$mission_state" = "waiting_human" ]; then
        printf '%s) %s in %s: waiting_human (parked)\n' "$idx" "$(jq -r '.change' "$state_file")" "$(jq -r '.project' "$state_file")"
      elif [ "$muted" = true ]; then
        printf '%s) %s in %s: %s (%s), waiter: muted (pid %s)\n' "$idx" "$(jq -r '.change' "$state_file")" "$(jq -r '.project' "$state_file")" "$(agent_runner_label "$agent" "$runner")" "$agent_state" "${waiter_pid:-none}"
      elif [ "$waiter_alive_flag" = true ]; then
        printf '%s) %s in %s: %s (%s), waiter: alive (pid %s)\n' "$idx" "$(jq -r '.change' "$state_file")" "$(jq -r '.project' "$state_file")" "$(agent_runner_label "$agent" "$runner")" "$agent_state" "$waiter_pid"
      else
        printf '%s) %s in %s: %s (%s), waiter: DEAD\n' "$idx" "$(jq -r '.change' "$state_file")" "$(jq -r '.project' "$state_file")" "$(agent_runner_label "$agent" "$runner")" "$agent_state"
      fi
      if [ "${owned_count:-0}" -gt 0 ] 2>/dev/null; then
        printf '   processes owned: %s (%s)\n' "$owned_count" \
          "$(printf '%s' "$owned_json" | jq -r '[.owned[]? | ((.pid | tostring) + ":" + (.cmd // "?"))] | join(", ")' 2>/dev/null || true)"
      fi
      if [ "$cleanup_json" != "null" ] && [ -n "$cleanup_json" ]; then
        printf '   cleanup: %s -- %s\n' \
          "$(printf '%s' "$cleanup_json" | jq -r '.state // "unknown"' 2>/dev/null || printf unknown)" \
          "$(printf '%s' "$cleanup_json" | jq -r '.last_error // "incomplete"' 2>/dev/null || printf incomplete)"
      fi
      if [ "$transport" = "acp" ] && [ "$pending_count" -gt 0 ]; then
        printf '   pending: %s permission request%s (%s)\n' "$pending_count" \
          "$([ "$pending_count" -ne 1 ] && printf s || true)" "$pending_text"
      fi
      printf '   model: %s\n' "$(printf '%s' "$model_json" | jq -r '
        if .status == "unknown" then "unknown (older state)"
        else (.declared // "unpinned") + " (" + .status + ")"
          + (if (.billing // "") != "" then ", " + .billing else "" end)
          + (if (.cost_usd // null) != null then ", cost " + (.cost_usd | tostring) + " USD"
             elif (.billing // "") == "quota" then ", quota"
             else ", cost unknown" end)
        end')"
      if [ "$transport" = "acp" ] && [ "$(jq -r '.acp.stalled // false' "$state_file")" = "true" ]; then
        printf '   acp stalled: no transcript progress; last activity: %s\n' \
          "$(jq -r '.acp.last_update // "unknown"' "$state_file")"
      fi
      if [ "$(jq -r '.worktree // empty' "$state_file")" != "" ]; then
        printf '   worktree: %s (branch %s, merge %s)\n' \
          "$(jq -r '.worktree' "$state_file")" \
          "$(jq -r '.branch // "unknown"' "$state_file")" \
          "$(jq -r '.merge_state // "none"' "$state_file")"
      fi
      if [ "$(jq -r '.declared // false' "$state_file")" = "true" ]; then
        printf '   locks: %s\n' "$(jq -r '(.touches // []) | if length == 0 then "none" else join(", ") end' "$state_file")"
      else
        printf '   locks: undeclared (exclusive)\n'
      fi
      if [ -n "$opencode_version" ]; then
        printf '   opencode: v%s, permission: %s\n' "$opencode_version" "${permission_mode:-unknown}"
      elif [ -n "$permission_mode" ]; then
        printf '   permission: %s (OpenCode version unknown)\n' "$permission_mode"
      fi
      if [ "$inbox_pending" -gt 0 ]; then
        printf '   inbox: %s pending -- boss inbox\n' "$inbox_pending"
      fi
    fi
  done
  # Aggregate JSON is one object: the active profile and resolved agents at the
  # top level plus the per-apply rows in "applies". This keeps the profile and
  # agents visible even when no apply is recorded.
  jq -nc --argjson role_status "$role_status" --argjson applies "$json" \
    --argjson suite_lock "$suite_lock_json" \
    '$role_status + {applies: $applies, suite_lock: $suite_lock}'
}

cmd_status() {
  ensure_boss_claim status
  ensure_config
  local json_only=0 change="" project_name="" profile_explicit="" arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --json) json_only=1 ;;
      --project) project_name="${1:-}"; shift ;;
      --profile) profile_explicit="${1:-}"; shift ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  local role_status role_project=""
  if [ -n "$project_name" ]; then
    role_project="$(resolve_project "$project_name")" || exit 1
  elif [ -z "$change" ]; then
    role_project="$(find_openspec_root "$PWD" || true)"
  fi
  role_status="$(resolved_roles_json "$profile_explicit" "$role_project")" || exit 1
  if [ -z "$change" ]; then
    status_all "$json_only" "$role_status"
  else
    status_one "$change" "$project_name" "$json_only" "$role_status"
  fi
}

# ------------------------------------------------------------------ review ---

# review_locate <change> [<project-name>] -- locate the apply's sources without
# dying when only an event log is left. Prints
# "<project>\t<events-file>\t<state-file>\t<worktree>". The state file comes
# before the worktree so a finished apply can leave both trailing fields empty;
# a legacy state without a worktree prints an empty fourth field. Dies with
# no_apply when there is nothing to review.
