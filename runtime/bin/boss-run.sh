#!/usr/bin/env bash
# boss-run -- part of the boss runtime, sourced by bin/boss after boss-lib.sh.
# Contains only function definitions; nothing runs when this file is sourced.

ensure_waiter() {
  local state_file="$1" pid
  if acp_is_acp "$state_file"; then
    pid="$(acp_supervisor_pid "$state_file")"
    if acp_pid_alive "$pid"; then
      printf '%s running\n' "$pid"
    else
      printf '%s dead\n' "${pid:-unknown}"
      return 1
    fi
    return 0
  fi
  pid="$(jq -r '.waiter_pid // empty' "$state_file")"
  if waiter_alive "$pid"; then
    printf '%s running\n' "$pid"
    return 0
  fi
  detach_waiter "$state_file"
  # The waiter records its pid in the state file shortly after start.
  local _
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pid="$(jq -r '.waiter_pid // empty' "$state_file")"
    waiter_alive "$pid" && break
    sleep 0.2
  done
  printf '%s started\n' "${pid:-unknown}"
}

cmd_wait() {
  ensure_boss_claim wait
  ensure_config
  local change="" project_name="" all=0 all_projects=0 arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --all) all=1 ;;
      --all-projects) all_projects=1 ;;
      --project) project_name="${1:-}"; shift ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  if [ "$all" -eq 1 ]; then
    [ -z "$change" ] || usage_error "boss wait --all takes no change"
    [ "$all_projects" -eq 1 ] && [ -n "$project_name" ] \
      && usage_error "boss wait --all takes either --project or --all-projects, not both"
    local scope_project="" scope_ws=""
    if [ "$all_projects" -eq 0 ]; then
      if [ -n "$project_name" ]; then
        scope_project="$(resolve_project "$project_name")" || exit 1
      else
        scope_project="$(find_openspec_root "$PWD" || true)"
        [ -n "$scope_project" ] || scope_ws="${HERDR_WORKSPACE_ID:-}"
      fi
    fi
    cmd_wait_all "$scope_project" "$scope_ws" "$all_projects"
    return 0
  fi
  [ -n "$change" ] || usage_error "usage: boss wait <change> [--project <name|path>] | boss wait --all [--project <name|path> | --all-projects]"

  local state_file agent pane_id res muted=false
  state_file="$(find_state_file "$change" "$project_name")" || exit 1
  agent="$(jq -r '.agent' "$state_file")"
  pane_id="$(jq -r '.pane_id' "$state_file")"
  muted="$(jq -r '.model.mismatch_reported // false' "$state_file" 2>/dev/null || printf false)"
  [ "$muted" = "true" ] || muted=false
  if [ "$(jq -r '.parked // false' "$state_file" 2>/dev/null || printf false)" = "true" ]; then
    printf '%s\n' "$(jq -n --arg change "$change" --arg agent "$agent" --argjson muted "$muted" \
      '{change: $change, agent: $agent, waiter_pid: null, status: "parked", muted: $muted}')"
    return 0
  fi
  if acp_is_acp "$state_file"; then
    local transport_pid status
    transport_pid="$(acp_supervisor_pid "$state_file")"
    if acp_pid_alive "$transport_pid"; then
      status="running"
    else
      status="dead"
      acp_report_dead "$state_file"
    fi
    if [ "$muted" = true ]; then
      model_state_update "$state_file" '{"mismatch_reported": false}'
      log "wait: cleared model.mismatch_reported"
    fi
    log "wait: change=$change transport=acp supervisor=${transport_pid:-none} status=$status"
    printf '%s\n' "$(jq -n --arg change "$change" --arg agent "$agent" \
      --arg pid "$transport_pid" --arg status "$status" --argjson muted "$muted" \
      '{change: $change, agent: $agent, transport: "acp",
        supervisor_pid: (if $pid == "" then null else ($pid | tonumber? // $pid) end),
        waiter_pid: null, status: $status, muted: $muted,
        waiter: (if $muted then "muted" else null end)}')"
    return 0
  fi
  herdr agent get "$pane_id" >/dev/null 2>&1 || die_json "agent_gone" "agent '$agent' no longer exists; start a new apply with 'boss dispatch $change'"
  res="$(ensure_waiter "$state_file")"
  if [ "$muted" = true ]; then
    model_state_update "$state_file" '{"mismatch_reported": false}'
    log "wait: cleared model.mismatch_reported"
  fi
  log "wait: change=$change agent=$agent waiter=$res"
  printf '%s\n' "$(jq -n --arg change "$change" --arg agent "$agent" \
    --arg pid "${res%% *}" --arg status "${res##* }" --argjson muted "$muted" \
    '{change: $change, agent: $agent, waiter_pid: ($pid | tonumber? // $pid),
      status: $status, muted: $muted,
      waiter: (if $muted then "muted" else null end)}')"
}

# cmd_wait_all -- re-arm every open apply after e.g. a reboot: for each state
# file in $BOSS_APPLIES_DIR report 'running' (a living waiter), 'started' (the
# apply agent lives and a waiter was just started) or 'agent_gone' (the apply
# agent is gone, so no waiter is started). Prints a JSON list, one object per
# change with change/agent/waiter_pid/status.
cmd_wait_all() {
  local scope_project="${1:-}" scope_ws="${2:-}" all_projects="${3:-0}"
  local files state_file change agent pane_id pid status res muted json="[]"
  if [ "$all_projects" -ne 1 ] && [ -z "$scope_project" ] && [ -z "$scope_ws" ]; then
    log "wait --all: cannot determine project or workspace; pass --all-projects for a global pass"
    printf '[]\n'
    return 0
  fi
  files="$(ls "$BOSS_APPLIES_DIR"/*.json 2>/dev/null || true)"
  if [ -z "$files" ]; then
    log "wait --all: no open applies"
  fi
  for state_file in $files; do
    if [ "$all_projects" -ne 1 ]; then
      if [ -n "$scope_project" ]; then
        [ "$(jq -r '.project // empty' "$state_file" 2>/dev/null || true)" = "$scope_project" ] || continue
      elif [ -n "$scope_ws" ]; then
        [ "$(jq -r '.workspace_id // empty' "$state_file" 2>/dev/null || true)" = "$scope_ws" ] || continue
      fi
    fi
    change="$(jq -r '.change // empty' "$state_file")"
    agent="$(jq -r '.agent // empty' "$state_file")"
    pane_id="$(jq -r '.pane_id // empty' "$state_file")"
    pid="$(jq -r '.waiter_pid // empty' "$state_file")"
    muted="$(jq -r '.model.mismatch_reported // false' "$state_file" 2>/dev/null || printf false)"
    [ "$muted" = "true" ] || muted=false
    if [ "$(jq -r '.parked // false' "$state_file" 2>/dev/null || printf false)" = "true" ]; then
      status="parked"
      pid=""
    elif acp_is_acp "$state_file"; then
      pid="$(acp_supervisor_pid "$state_file")"
      if acp_pid_alive "$pid"; then
        status="running"
      else
        status="dead"
        acp_report_dead "$state_file"
      fi
    elif waiter_alive "$pid"; then
      status="running"
    elif [ -n "$pane_id" ] && herdr agent get "$pane_id" >/dev/null 2>&1; then
      res="$(ensure_waiter "$state_file")"
      pid="${res%% *}"
      status="started"
    else
      status="agent_gone"
      pid=""
    fi
    if [ "$muted" = true ] && [ "$status" != "parked" ]; then
      model_state_update "$state_file" '{"mismatch_reported": false}'
      log "wait --all: cleared model.mismatch_reported for $change"
    fi
    log "wait --all: change=$change agent=$agent waiter=${pid:-none} status=$status"
    json="$(printf '%s' "$json" | jq -c \
      --arg change "$change" --arg agent "$agent" --arg pid "$pid" --arg status "$status" \
      --argjson muted "$muted" \
      '. + [{change: $change, agent: $agent, waiter_pid: (if $pid == "" then null else ($pid | tonumber? // $pid) end), status: $status, muted: $muted, waiter: (if $muted then "muted" else null end)}]')"
  done
  printf '%s\n' "$json"
}

# ----------------------------------------------------------------- recover ---

# cmd_recover [--project <name|path>] [--all-projects] [--json] -- detect apply
# states, review/plan sidecars and waiters from an earlier host boot and heal
# what can be healed safely: stale workspace ids, dead native waiters, dead
# ACP supervisors and missing review sidecar workspaces. It never retriggers or
# removes work automatically; each ACP apply with worktree work names the
# explicit `boss retrigger` next step.
cmd_recover() {
  ensure_config
  local project_name="" all_projects=0 json_only=0 arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --all-projects) all_projects=1 ;;
      --json) json_only=1 ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) usage_error "unexpected argument: $arg" ;;
    esac
  done
  local scope_project="" scope_ws=""
  if [ "$all_projects" -eq 0 ]; then
    if [ -n "$project_name" ]; then
      scope_project="$(resolve_project "$project_name")" || exit 1
    else
      scope_project="$(find_openspec_root "$PWD" || true)"
      [ -n "$scope_project" ] || scope_ws="${BOSS_CALLER_WORKSPACE:-${HERDR_WORKSPACE_ID:-}}"
    fi
    if [ -z "$scope_project" ] && [ -z "$scope_ws" ]; then
      die_json "project_unknown" "cannot derive a project from $PWD; pass --project or --all-projects"
    fi
  fi

  local current_boot f project change transport parked old_boot at
  local boot_changed action next_step next_command
  local ws_heal ws_old ws_new ws_healed worktree dirty_paths dirty_count dirty
  local acp_pid pane_id res
  local applies_json="[]" sidecars_json="[]"
  current_boot="$(host_boot_id)"
  at="$(now_iso)"
  if [ -d "$BOSS_APPLIES_DIR" ]; then
    for f in "$BOSS_APPLIES_DIR"/*.json; do
      [ -f "$f" ] || continue
      project="$(jq -r '.project // empty' "$f" 2>/dev/null || true)"
      if [ "$all_projects" -ne 1 ]; then
        if [ -n "$scope_project" ]; then
          [ "$project" = "$scope_project" ] || continue
        elif [ -n "$scope_ws" ]; then
          local sw
          sw="$(jq -r '.workspace_id // .worktree_workspace // .boss_workspace // empty' "$f" 2>/dev/null || true)"
          [ "$sw" = "$scope_ws" ] || continue
        fi
      fi
      change="$(jq -r '.change // empty' "$f" 2>/dev/null || true)"
      transport="$(jq -r '.transport // "herdr"' "$f" 2>/dev/null || printf herdr)"
      parked="$(jq -r '.parked // false' "$f" 2>/dev/null || printf false)"
      old_boot="$(jq -r '.boot_id // empty' "$f" 2>/dev/null || true)"
      boot_changed=false
      if [ -n "$old_boot" ] && [ "$old_boot" != "unknown" ] \
         && [ "$current_boot" != "unknown" ] && [ "$old_boot" != "$current_boot" ]; then
        boot_changed=true
      fi
      ws_old="$(jq -r '.worktree_workspace // .workspace_id // empty' "$f" 2>/dev/null || true)"
      ws_heal="$(state_workspace_heal_json "$f" 1)"
      ws_new="$(printf '%s' "$ws_heal" | jq -r '.worktree_workspace // .workspace_id // empty' 2>/dev/null || true)"
      ws_healed="$(printf '%s' "$ws_heal" | jq -r '.healed // false' 2>/dev/null || printf false)"
      [ "$ws_healed" = true ] || ws_healed=false
      [ "$ws_new" = "null" ] && ws_new=""
      worktree="$(jq -r '.worktree // empty' "$f" 2>/dev/null || true)"
      dirty=false; dirty_count=0; dirty_paths=""
      if [ -n "$worktree" ] && [ -d "$worktree" ]; then
        dirty_paths="$(git_dirty_paths "$worktree" all 2>/dev/null || true)"
        if [ -n "$dirty_paths" ]; then
          dirty=true
          dirty_count="$(printf '%s\n' "$dirty_paths" | grep -c . 2>/dev/null || true)"
        fi
      fi
      action="ok"; next_step="none"; next_command=""
      if [ "$parked" = "true" ]; then
        action="parked"
      elif [ "$boot_changed" = "true" ]; then
        acp_update_state "$f" \
          '.boot_id = $b | .recovered_at = $at | .recovered_from_boot_id = $old' \
          --arg b "$current_boot" --arg at "$at" --arg old "$old_boot"
        append_event "$(events_file_for "$project" "$change")" recover \
          "$(jq -nc --arg c "$change" --arg p "$project" --arg b "$current_boot" --arg o "$old_boot" \
            '{change: $c, project: $p, previous_boot_id: $o, boot_id: $b}')" || true
        if [ "$transport" = "acp" ]; then
          acp_pid="$(acp_supervisor_pid "$f")"
          if acp_pid_alive "$acp_pid"; then
            action="running"
            next_step="wait"
            next_command="boss status $change --project $project"
          else
            acp_update_state "$f" \
              '.acp.dead_reported = true | .acp.phase = "failed"
               | .acp.supervisor_pid = null | .last_state = "failed"
               | .last_state_at = (now | strftime("%Y-%m-%dT%H:%M:%S%z"))'
            append_event "$(events_file_for "$project" "$change")" acp_exit \
              "$(jq -nc --arg c "$change" --arg p "$project" --arg r "host_reboot" \
                '{change: $c, project: $p, reason: $r}')" || true
            action="retrigger"
            next_step="retrigger"
            if [ "$dirty" = "true" ]; then
              next_command="boss retrigger $change --project $project --note \"recover $dirty_count uncommitted worktree change(s) from the previous boot\""
            elif [ -n "$worktree" ] && [ -d "$worktree" ]; then
              next_command="boss retrigger $change --project $project --note \"continue after host reboot\""
            else
              next_command="boss status $change --project $project"
              next_step="status"
            fi
          fi
        else
          pane_id="$(jq -r '.pane_id // empty' "$f" 2>/dev/null || true)"
          if [ -n "$pane_id" ] && [ "$pane_id" != "null" ] && herdr agent get "$pane_id" >/dev/null 2>&1; then
            res="$(ensure_waiter "$f" 2>/dev/null || true)"
            action="waiter_started"
            next_step="wait"
            next_command="boss status $change --project $project"
          else
            action="agent_gone"
            next_step="status"
            next_command="boss status $change --project $project"
          fi
        fi
      fi
      applies_json="$(printf '%s' "$applies_json" | jq -c \
        --arg change "$change" --arg project "$project" --arg boot "$current_boot" \
        --arg old_boot "$old_boot" --argjson boot_changed "$boot_changed" \
        --arg transport "$transport" --arg action "$action" \
        --arg next_step "$next_step" --arg next_command "$next_command" \
        --arg worktree "$worktree" --argjson dirty "$dirty" \
        --argjson dirty_count "${dirty_count:-0}" \
        --arg ws_old "$ws_old" --arg ws_new "$ws_new" --argjson ws_healed "$ws_healed" \
        '. + [{change: $change, project: $project, transport: $transport,
               boot_changed: $boot_changed,
               previous_boot_id: (if $old_boot == "" then null else $old_boot end),
               current_boot_id: $boot,
               workspace_healed: $ws_healed,
               old_workspace_id: (if $ws_old == "" then null else $ws_old end),
               workspace_id: (if $ws_new == "" then null else $ws_new end),
               worktree: (if $worktree == "" then null else $worktree end),
               worktree_dirty: $dirty, uncommitted_count: $dirty_count,
               action: $action, next_step: $next_step,
               next_command: (if $next_command == "" then null else $next_command end)}]')"
    done
  fi

  local dir sidecar sc_project sc_kind sc_heal sc_stale sc_healed sc_new sc_old sc_armed sc_boot sc_boot_changed
  for dir in "$BOSS_REVIEWS_DIR" "$BOSS_PLANS_DIR"; do
    [ -d "$dir" ] || continue
    case "$dir" in
      "$BOSS_REVIEWS_DIR") sc_kind="review" ;;
      *) sc_kind="plan" ;;
    esac
    for sidecar in "$dir"/*.json; do
      [ -f "$sidecar" ] || continue
      sc_project="$(jq -r '.project // empty' "$sidecar" 2>/dev/null || true)"
      if [ "$all_projects" -ne 1 ]; then
        if [ -n "$scope_project" ]; then
          [ "$sc_project" = "$scope_project" ] || continue
        elif [ -n "$scope_ws" ]; then
          local scws
          scws="$(jq -r '.workspace_id // empty' "$sidecar" 2>/dev/null || true)"
          [ "$scws" = "$scope_ws" ] || continue
        fi
      fi
      sc_heal="$(sidecar_workspace_heal_json "$sidecar" 1)"
      sc_stale="$(printf '%s' "$sc_heal" | jq -r '.stale // false' 2>/dev/null || printf false)"
      [ "$sc_stale" = true ] || continue
      sc_healed="$(printf '%s' "$sc_heal" | jq -r '.healed // false' 2>/dev/null || printf false)"
      [ "$sc_healed" = true ] || sc_healed=false
      sc_old="$(printf '%s' "$sc_heal" | jq -r '.old_workspace_id // empty' 2>/dev/null || true)"
      sc_new="$(printf '%s' "$sc_heal" | jq -r '.workspace_id // empty' 2>/dev/null || true)"
      sc_armed=false
      sc_boot="$(jq -r '.boot_id // empty' "$sidecar" 2>/dev/null || true)"
      sc_boot_changed=false
      if [ -n "$sc_boot" ] && [ "$sc_boot" != "unknown" ] \
         && [ "$current_boot" != "unknown" ] && [ "$sc_boot" != "$current_boot" ]; then
        sc_boot_changed=true
      fi
      if [ "$sc_boot_changed" = true ] && [ "$sc_kind" = "review" ] \
         && command -v ensure_review_waiter >/dev/null 2>&1; then
        if [ "$(ensure_review_waiter "$sidecar" 2>/dev/null || true)" = "armed" ]; then
          sc_armed=true
        fi
      fi
      sidecars_json="$(printf '%s' "$sidecars_json" | jq -c \
        --arg path "$sidecar" --arg kind "$sc_kind" --arg project "$sc_project" \
        --arg old_ws "$sc_old" --arg new_ws "$sc_new" \
        --argjson healed "$sc_healed" --argjson waiter_armed "$sc_armed" \
        '. + [{path: $path, kind: $kind, project: $project,
               old_workspace_id: (if $old_ws == "" then null else $old_ws end),
               workspace_id: (if $new_ws == "" then null else $new_ws end),
               workspace_healed: $healed, waiter_armed: $waiter_armed}]')"
    done
  done

  if [ "$json_only" -eq 1 ]; then
    jq -n --arg boot "$current_boot" --argjson applies "$applies_json" \
      --argjson sidecars "$sidecars_json" \
      '{boot_id: $boot, applies: $applies, sidecars: $sidecars}'
    return 0
  fi
  printf 'boot: %s\n' "$current_boot"
  printf '%s' "$applies_json" | jq -r '.[] |
    "\(.change) (\(.project)): action=\(.action)" +
    (if .boot_changed then " boot_changed=\(.previous_boot_id)->\(.current_boot_id)" else "" end) +
    (if .workspace_healed then " workspace_healed=\(.old_workspace_id)->\(.workspace_id)" else "" end) +
    (if .worktree_dirty then " uncommitted=\(.uncommitted_count)" else "" end) +
    (if .next_command != null then "\n  next: \(.next_command)" else "" end)'
  printf '%s' "$sidecars_json" | jq -r '.[] |
    "sidecar \(.kind) \(.project): workspace_healed=\(.old_workspace_id)->\(.workspace_id) waiter_armed=\(.waiter_armed)"'
  return 0
}

# ------------------------------------------------------------------ inbox ---

# cmd_inbox [--project <name|path>] [--json] [--ack <id>] -- list the durable
# wake items and, with --ack, drop one. Items whose apply state file is gone
# are dropped while listing, so a finished apply leaves nothing behind.
cmd_inbox() {
  ensure_config
  local project_name="" want_json=0 ack="" arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --json) want_json=1 ;;
      --ack) ack="${1:-}"; shift ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) usage_error "unexpected argument: $arg" ;;
    esac
  done

  local acked="null"
  if [ -n "$ack" ]; then
    local ack_path
    ack_path="$(inbox_item_path "$ack")" || usage_error "invalid inbox id: $ack"
    if [ -f "$ack_path" ]; then
      rm -f "$ack_path"
      acked=true
    else
      acked=false
    fi
  fi

  local filter_project=""
  if [ -n "$project_name" ]; then
    filter_project="$(resolve_project "$project_name")" || exit 1
  fi

  local json="[]" f item change project
  for f in "$BOSS_INBOX_DIR"/*.json; do
    [ -f "$f" ] || continue
    change="$(jq -r '.change // empty' "$f" 2>/dev/null || true)"
    project="$(jq -r '.project // empty' "$f" 2>/dev/null || true)"
    if [ -z "$change" ] || [ -z "$project" ]; then
      rm -f "$f"
      continue
    fi
    # Drop an item whose apply is gone (finished).
    if [ ! -f "$(state_file_for "$project" "$change")" ]; then
      rm -f "$f"
      continue
    fi
    if [ -n "$filter_project" ] && [ "$project" != "$filter_project" ]; then
      continue
    fi
    item="$(jq -c '{id, ts, change, project, state, summary_at}' "$f" 2>/dev/null || true)"
    [ -n "$item" ] && json="$(printf '%s' "$json" | jq -c --argjson i "$item" '. + [$i]')"
  done

  if [ "$want_json" -eq 1 ]; then
    jq -nc --argjson items "$json" --argjson ack "$acked" \
      '{ack: $ack, pending: ($items | length), items: $items}'
    return 0
  fi
  if [ "$(printf '%s' "$json" | jq 'length')" -eq 0 ]; then
    printf 'inbox empty\n'
  else
    printf '%s' "$json" | jq -r '.[] | "\(.change) in \(.project): \(.state) (\(.ts)) -- boss status \(.change)"'
  fi
  return 0
}

# ---------------------------------------------------------------- journal ---

# cmd_journal [--project <name|path>] [--change <change>] [--tag <tag>] <text>
# -- append a dated entry to the project's decision journal. The journal is
# read by the human, never injected into an apply prompt.
cmd_journal() {
  ensure_config
  local project_name="" change="" tag="" text="" arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --change) change="${1:-}"; shift ;;
      --tag) tag="$(normalize_name "${1:-}")"; shift ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$text" ]; then text="$arg"; else text="$text $arg"; fi ;;
    esac
  done
  [ -n "$text" ] || usage_error "usage: boss journal [--project <name|path>] [--change <change>] [--tag <tag>] <text>"

  local project file clean
  project="$(resolve_project "$project_name")" || exit 1
  file="$(journal_project_path "$project")" || die_json "journal_path" "cannot resolve the journal path for $project"
  clean="$(one_line "$text")"
  journal_append "$file" "$clean" "$tag" \
    || die_json "journal_write" "cannot write the journal $file"

  printf '%s\n' "$(jq -n \
    --arg project "$project" --arg path "$file" --arg change "$change" --arg tag "$tag" \
    --arg text "$clean" --arg at "$(now_iso)" \
    '{project: $project, path: $path, change: (if $change == "" then null else $change end),
      tag: (if $tag == "" then null else $tag end), text: $text, at: $at, status: "journaled"}')"
}

# ----------------------------------------------------------------- doctor ---

# doctor_check_json <id> <status> <hint> -- one doctor check as compact JSON.
cmd_retrigger() {
  local change="" project_name="" note="" note_given=0 as_target="" profile_explicit="" arg
  local fresh_session=0 confirm_provider_credit=0
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --profile) profile_explicit="${1:-}"; shift ;;
      --note) note="$(one_line "${1:-}")"; note_given=1; shift ;;
      --as) as_target="${1:-}"; shift ;;
      --fresh-session) fresh_session=1 ;;
      --confirm-provider-credit) confirm_provider_credit=1 ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  [ -n "$change" ] || usage_error "usage: boss retrigger <change> [--project <name|path>] [--profile <name>] [--note <text>] [--fresh-session] [--confirm-provider-credit] [--as <pane|agent>]"
  boss_use_caller "$as_target"
  ensure_config

  local state_file agent pane_id apply_cmd res project runner_yield lessons_block external_block commit_block test_block
  local recorded_runner retrigger_explicit
  state_file="$(find_state_file "$change" "$project_name")" || exit 1
  recorded_runner="$(jq -r '.runner // empty' "$state_file")"
  agent="$(jq -r '.agent' "$state_file")"
  pane_id="$(jq -r '.pane_id' "$state_file")"
  apply_cmd="$(jq -r '.apply_cmd' "$state_file")"
  project="$(jq -r '.project' "$state_file")"
  profile_preflight "$profile_explicit" "$project"
  # Validate the profile against the recorded apply runner before any claim,
  # state mutation or event write. A conflict is refused, never ignored.
  retrigger_explicit="$(recorded_runner_for_apply retrigger "$recorded_runner" "$profile_explicit" "$project")" || exit 1

  # A provider credit stop is never retried automatically; the operator must
  # confirm the decision explicitly.
  local prior_stop
  prior_stop="$(jq -r '.acp.last_stop_reason // .model.stop_reason // .last_state // empty' "$state_file" 2>/dev/null || true)"
  if [ "$prior_stop" = "provider_credit_exhausted" ] && [ "$confirm_provider_credit" -ne 1 ]; then
    die_json "provider_credit_exhausted" "apply '$change' stopped at provider_credit_exhausted; retrigger requires an explicit operator decision: pass --confirm-provider-credit (or use 'boss dispatch $change')" \
      "$(jq -nc --arg c "$change" --arg r "$prior_stop" \
        '{change: $c, stop_reason: $r, confirm_flag: "--confirm-provider-credit"}')"
  fi
  if [ "$fresh_session" -eq 1 ] && ! acp_is_acp "$state_file"; then
    die_json "fresh_session_unsupported" "retrigger --fresh-session is available for ACP applies only; use boss dispatch '$change' for a new native session" \
      "$(jq -nc --arg c "$change" '{change: $c}')"
  fi

  # Re-evaluate the model gate for a native apply when the runner
  # configuration now names a different model than the state's declaration.
  # A live ACP apply cannot reconfigure its running supervisor; refuse with
  # explicit new-dispatch guidance instead of rewriting only the state. The
  # gate is computed before any claim or state mutation so a refusal leaves
  # the state untouched. ACP with a dead supervisor starts a new session via
  # dispatch_change below, which runs its own gate.
  local model_gate_json=""
  if jq -e '(.model | type) == "object"' "$state_file" >/dev/null 2>&1; then
    local state_declared retrigger_runner retrigger_model model_cfg model_gate_tmp
    state_declared="$(jq -r '.model.declared // empty' "$state_file" 2>/dev/null || true)"
    retrigger_runner="$(resolve_role_runner apply "$retrigger_explicit" "$profile_explicit" "$project")" || exit 1
    retrigger_model="$(printf '%s' "$retrigger_runner" | jq -r '.model // empty')"
    if [ "$retrigger_model" != "$state_declared" ]; then
      if acp_is_acp "$state_file"; then
        local acp_live_pid
        acp_live_pid="$(acp_supervisor_pid "$state_file")"
        if acp_pid_alive "$acp_live_pid"; then
          die_json "model_change_requires_dispatch" "the live ACP apply '$change' keeps its running supervisor on model '$state_declared'; changed runner model '$retrigger_model' requires a new dispatch: finish this apply and run 'boss dispatch $change'" \
            "$(jq -nc --arg c "$change" --arg r "$state_declared" --arg n "$retrigger_model" \
              '{change: $c, recorded_model: $r, runner_model: $n, command: ("boss dispatch " + $c)}')"
        fi
      else
        model_cfg="$(config_json)" || exit 1
        model_gate_tmp="$(mktemp)"
        model_gate_dispatch "$retrigger_runner" "$project" "$model_cfg" >"$model_gate_tmp"
        model_gate_json="$(cat "$model_gate_tmp")"
        rm -f "$model_gate_tmp"
      fi
    fi
  fi
  ensure_boss_claim retrigger

  # A retrigger is the explicit resume after an interrupt; the next settle is
  # a normal completion again. Clear the mismatch report, reset the last state
  # to retriggered, and merge the new declaration/catalog fields (status
  # pending) when the runner model changed, preserving accumulated usage,
  # seen models and warning state.
  acp_update_state "$state_file" '
    del(.interrupted, .interrupted_at, .interrupt_keys)
    | .last_state = "retriggered" | .last_state_at = $at
    | (if (.model | type) == "object" then .model |= del(.mismatch_reported, .stop_reason) else . end)
    | (if $gate != null then
         ((.model // {}) as $old
          | ((.model // {}) + $gate) as $merged
          | .model = ($merged
              | if ($old | has("cost_usd")) then .cost_usd = $old.cost_usd else . end
              | if ($old | has("tokens")) then .tokens = $old.tokens else . end
              | if ($old | has("seen")) then .seen = $old.seen else . end))
       else . end)
  ' --arg at "$(now_iso)" --argjson gate "${model_gate_json:-null}"
  if jq -e 'has("yield")' "$state_file" >/dev/null 2>&1; then
    runner_yield="$(jq -r '.yield' "$state_file")"
  else
    # State files from before the yield field: derive it from the runner config.
    runner_yield="$(runner_yield_of "$(resolve_role_runner apply "$retrigger_explicit" "$profile_explicit" "$project")")"
  fi
  if jq -e 'has("lessons")' "$state_file" >/dev/null 2>&1; then
    # The dispatch froze the block in the state; resend exactly that.
    lessons_block="$(jq -r '.lessons // ""' "$state_file")"
  else
    # State files from before the lessons field: read the stores again.
    local rgfile rpfile
    rgfile="$(lessons_global_path 2>/dev/null || true)"
    rpfile="$(lessons_project_path "$project" 2>/dev/null || true)"
    lessons_block=""
    if [ -n "$rgfile" ] && [ -n "$rpfile" ]; then
      lessons_block="$(lessons_prompt_block "$rgfile" "$rpfile")" || lessons_block=""
    fi
  fi
  if jq -e 'has("external_block")' "$state_file" >/dev/null 2>&1; then
    external_block="$(jq -r '.external_block // ""' "$state_file")"
  else
    external_block="$(external_verify_prompt_block "$project" "$change")"
  fi
  if jq -e 'has("commit_block")' "$state_file" >/dev/null 2>&1; then
    commit_block="$(jq -r '.commit_block // ""' "$state_file")"
  else
    commit_block="$(runner_commit_block "$(jq -c --arg c "$(jq -r '.commit_policy // "explorer"' "$state_file")" '. + {commit: $c}' "$state_file")")"
  fi
  if jq -e 'has("test_block")' "$state_file" >/dev/null 2>&1; then
    test_block="$(jq -r '.test_block // ""' "$state_file")"
  else
    test_block="$(apply_test_prompt_block "$project" "$change")"
  fi
  if [ "$note_given" -eq 1 ]; then
    write_state_field "$state_file" note "$note"
  else
    note="$(jq -r '.note // ""' "$state_file")"
  fi

  # State files from before the commit range: set the base, never move it.
  if [ -z "$(jq -r '.base_head // empty' "$state_file")" ]; then
    local base_head
    base_head="$(git -C "$project" rev-parse HEAD 2>/dev/null || true)"
    [ -n "$base_head" ] && write_state_field "$state_file" base_head "$base_head"
  fi

  if acp_is_acp "$state_file"; then
    local acp_root acp_prompt acp_pid resp resp_ok retrigger_worktree retrigger_runner
    retrigger_worktree="$(jq -r '.worktree // empty' "$state_file" 2>/dev/null || true)"
    acp_root="${retrigger_worktree:-$project}"
    acp_pid="$(acp_supervisor_pid "$state_file")"
    if [ "$fresh_session" -eq 1 ]; then
      local acp_phase old_session old_cost old_tokens new_session
      acp_phase="$(jq -r '.acp.phase // empty' "$state_file" 2>/dev/null || true)"
      if [ "$acp_phase" = "working" ] && acp_pid_alive "$acp_pid"; then
        die_json "agent_working" "ACP apply '$change' is still working; wait for it (boss wait $change), interrupt it, or use --force on finish before --fresh-session" \
          "$(jq -nc --arg c "$change" '{change: $c, phase: "working"}')"
      fi
      acp_prompt="$(compose_acp_apply_prompt "$acp_root" "$change" "$note" "$lessons_block" \
        "$external_block" "$commit_block" "$runner_yield" "$apply_cmd" "$test_block")"
      if acp_pid_alive "$acp_pid"; then
        if ! acp_stop_supervisor "$state_file" retrigger; then
          local fresh_stop="${BOSS_STOP_RESULT_JSON:-}"
          [ -n "$fresh_stop" ] || fresh_stop='{"survivors":[]}'
          die_json "cleanup_failed" "cannot start a fresh ACP session for '$change': the previous supervisor did not stop cleanly; state and worktree kept" \
            "$(printf '%s' "$fresh_stop" | jq -c '{cleanup:"processes_remaining", residuals:.}' 2>/dev/null || printf '{"cleanup":"processes_remaining"}')"
        fi
      fi
      old_session="$(jq -r '.acp.session_id // empty' "$state_file" 2>/dev/null || true)"
      old_cost="$(jq -r 'if (.model.cost_usd | type) == "number" then .model.cost_usd elif (.model.cost_offset | type) == "number" then .model.cost_offset else 0 end' "$state_file" 2>/dev/null || printf 0)"
      old_tokens="$(jq -r 'if (.model.tokens | type) == "number" then .model.tokens elif (.model.tokens_offset | type) == "number" then .model.tokens_offset else 0 end' "$state_file" 2>/dev/null || printf 0)"
      acp_update_state "$state_file" '
        .acp.previous_sessions = ((.acp.previous_sessions // []) + (if (.acp.session_id // "") != "" then [.acp.session_id] else [] end))
        | .acp.session_id = null | .acp.resume = false | .acp.ready = false
        | .acp.phase = "starting" | .acp.error = null | .acp.dead_reported = false
        | .acp.pending_permission = null | .acp.pending_permissions = []
        | .acp.stalled = false | .acp.stalled_at = null
        | .acp.last_stop_reason = null | .acp.usage = null
        | .acp.transport_lost_reason = null | .acp.reader_alive = true
        | .acp.prompt = $prompt
        | .model.cost_offset = $cost | .model.tokens_offset = $tokens
        | .model.stop_reason = null | .model.mismatch_reported = false
        | .last_state = "starting" | .last_state_at = $at
      ' --arg prompt "$acp_prompt" --argjson cost "${old_cost:-0}" \
        --argjson tokens "${old_tokens:-0}" --arg at "$(now_iso)"
      start_acp_supervisor "$state_file" >/dev/null
      acp_wait_ready "$state_file"
      ensure_acp_apply_tab "$state_file"
      BOSS_FAILED_ACP_PID=""
      new_session="$(jq -r '.acp.session_id // empty' "$state_file" 2>/dev/null || true)"
      append_event "$(events_file_for "$project" "$change")" retrigger \
        "$(jq -nc --arg c "$change" --arg p "$project" --arg old "$old_session" --arg new "$new_session" \
          '{change: $c, project: $p, fresh_session: true,
            previous_session_id: (if $old == "" then null else $old end),
            session_id: (if $new == "" then null else $new end)}')" \
        || log "warning: could not record fresh-session retrigger event"
      log "retrigger: change=$change transport=acp fresh_session=true supervisor=$(acp_supervisor_pid "$state_file") session=${new_session:-none}"
      printf '%s\n' "$(jq -n \
        --arg change "$change" --arg project "$project" --arg agent "$agent" \
        --arg old "$old_session" --arg new "$new_session" \
        '{change: $change, project: $project, agent: $agent, transport: "acp",
          status: "retriggered", fresh_session: true,
          previous_session_id: (if $old == "" then null else $old end),
          session_id: (if $new == "" then null else $new end)}')"
      return 0
    fi
    if acp_pid_alive "$acp_pid"; then
      acp_prompt="$(compose_acp_apply_prompt "$acp_root" "$change" "$note" "$lessons_block" \
        "$external_block" "$commit_block" "$runner_yield" "$apply_cmd" "$test_block")"
      resp="$(acp_control_send "$(jq -r '.acp.control_socket // empty' "$state_file")" \
        "$(jq -nc --arg t "$acp_prompt" '{command: "prompt", text: $t}')" 30 || true)"
      resp_ok="$(printf '%s' "$resp" | jq -r '.ok // false' 2>/dev/null || printf false)"
      if [ "$resp_ok" != "true" ]; then
        local resp_error
        resp_error="$(printf '%s' "$resp" | jq -r '.error // "control_failed"' 2>/dev/null || printf control_failed)"
        die_json "acp_control_failed" "cannot send a new prompt to the ACP supervisor: $resp_error"
      fi
      ensure_acp_apply_tab "$state_file"
      append_event "$(events_file_for "$project" "$change")" retrigger \
        "$(jq -nc --arg c "$change" --arg p "$project" '{change: $c, project: $p}')" \
        || log "warning: could not record retrigger event"
      log "retrigger: change=$change transport=acp supervisor=$acp_pid"
      printf '%s\n' "$(jq -n \
        --arg change "$change" --arg project "$project" \
        --arg agent "$agent" --arg status "retriggered" \
        '{change: $change, project: $project, agent: $agent, transport: "acp", status: $status}')"
      return 0
    fi
    # No supervisor: an explicit retrigger starts a new session (never a silent
    # fallback). A recorded worktree is reused so the work stays isolated.
    retrigger_runner="$(resolve_role_runner apply "$retrigger_explicit" "$profile_explicit" "$project")" || exit 1
    log "retrigger: ACP supervisor for $change is gone; starting a new session"
    if [ -n "$retrigger_worktree" ]; then
      dispatch_change "$change" "$project" "$retrigger_runner" "$note" 1
    else
      dispatch_change "$change" "$project" "$retrigger_runner" "$note" 0
    fi
    return 0
  fi

  if [ -z "$pane_id" ] || [ "$pane_id" = "null" ] || ! herdr agent get "$pane_id" >/dev/null 2>&1; then
    local retrigger_worktree retrigger_runner
    retrigger_worktree="$(jq -r '.worktree // empty' "$state_file" 2>/dev/null || true)"
    if [ -n "$retrigger_worktree" ]; then
      [ -d "$retrigger_worktree" ] \
        || die_json "worktree_missing" "the recorded worktree $retrigger_worktree for '$change' is missing; do not fall back to the base checkout"
      retrigger_runner="$(resolve_role_runner apply "$retrigger_explicit" "$profile_explicit" "$project")" || exit 1
      log "retrigger: agent $agent is gone; starting a new agent in $retrigger_worktree"
      dispatch_change "$change" "$project" "$retrigger_runner" "$note" 1
      return 0
    fi
    die_json "agent_gone" "agent '$agent' no longer exists; start a new apply with 'boss dispatch $change'"
  fi

  # The waiter stays armed across turns; make sure one is alive before prompting.
  res="$(ensure_waiter "$state_file")"
  send_prompt "$pane_id" "$(compose_apply_prompt "$apply_cmd" "$note" "$lessons_block" "$external_block" "$commit_block" "$runner_yield" "$test_block")"
  log "retrigger: change=$change agent=$agent waiter=$res"

  append_event "$(events_file_for "$project" "$change")" retrigger \
    "$(jq -nc --arg c "$change" --arg p "$project" '{change: $c, project: $p}')" \
    || log "warning: could not record retrigger event"

  printf '%s\n' "$(jq -n \
    --arg change "$change" --arg project "$project" \
    --arg agent "$agent" --arg status "retriggered" \
    '{change: $change, project: $project, agent: $agent, status: $status}')"
}

# finish_run_test <project> <change> <command> <timeout-seconds> -- run the
# finish test gate on the base checkout and print compact JSON with the result,
# log path, timestamp, budget and a bounded output tail.
finish_run_test() {
  local project="$1" change="$2" cmd="$3" secs="$4" log result at tail
  log="$(test_log_file "$change" finish)"
  [ -n "$log" ] || log="/dev/null"
  result="$(test_gate_run "$project" "$cmd" "$secs" "$log")"
  at="$(now_iso)"
  tail="$(test_output_tail "$log" 40)"
  jq -nc --arg result "$result" --arg log "$log" --arg at "$at" \
    --argjson timeout_s "$secs" --arg tail "$tail" \
    '{result: $result, log: $log, at: $at, timeout_s: $timeout_s, tail: $tail}'
}

# finish_record_test <state-file> <merge-state> <merge-test> <gate-json> --
# record the test outcome, timestamp and captured output on the apply state.
finish_record_test() {
  local f="$1" ms="$2" mt="$3" gate="$4" tmp
  tmp="$(mktemp)"
  if jq --arg ms "$ms" --arg mt "$mt" \
      --arg at "$(printf '%s' "$gate" | jq -r '.at')" \
      --arg path "$(printf '%s' "$gate" | jq -r '.log')" \
      --arg tail "$(printf '%s' "$gate" | jq -r '.tail')" \
      '.merged = true | .merge_state = $ms | .merge_test = $mt
       | .merge_test_at = $at | .merge_test_output = {path: $path, tail: $tail}
       | .last_state_at = $at' "$f" >"$tmp" 2>/dev/null; then
    mv "$tmp" "$f"
  else
    rm -f "$tmp"
    return 1
  fi
}

# finish_refuse_caller_workspace <worktree> <workspace> -- refuse to remove a
# workspace that hosts the verified caller tab. Dies with caller_in_workspace;
# the state, the worktree and the tabs stay untouched.
finish_refuse_caller_workspace() {
  local worktree="$1" ws="$2" caller_ws="${BOSS_CALLER_WORKSPACE:-}"
  [ -n "$caller_ws" ] || return 0
  [ -n "$ws" ] || return 0
  [ "$ws" != "$caller_ws" ] || die_json "caller_in_workspace" \
    "the verified caller is in workspace $ws, which finish would remove for $worktree; close the caller tab or run finish from another workspace" \
    "$(jq -nc --arg w "$ws" --arg c "$caller_ws" '{workspace: $w, caller_workspace: $c}')"
}

# finish_close_apply_tabs <project> <state-file> <worktree> <change>
# <worktree-workspace> <recorded-tab> [<caller-tab>] -- close every tab of the
# apply's worktree before finish keeps or removes it. The recorded tab is
# closed last as the fallback for a workspace that cannot be resolved. The
# whole verified caller tab is excluded. Returns 1 when the caller tab cannot
# be verified, so a removing finish can refuse before the workspace disappears.
finish_close_apply_tabs() {
  local project="$1" state_file="$2" worktree="$3" change="$4" ws="$5" tab="$6" caller_tab="${7:-}"
  local base_ws closed review_closed review_rc=0 caller_pane
  caller_pane="${BOSS_CALLER_PANE:-${HERDR_PANE_ID:-}}"
  if [ -z "$caller_tab" ] && [ -n "$caller_pane" ]; then
    log "warning: caller tab is unresolved for $change; no tabs were closed"
    return 1
  fi
  base_ws="$(herdr_workspace_for_path "$project")"
  [ -n "$base_ws" ] || base_ws="$(jq -r '.boss_workspace // empty' "$state_file" 2>/dev/null || true)"
  # Each reviewer sidecar is handled independently: closed or dead tabs have
  # their record removed, while only an unclosed tab keeps its sidecar.
  review_closed="$(herdr_close_review_tab "$project" "$change" "$caller_tab")" || review_rc=$?
  if [ -n "$review_closed" ]; then
    log "finish: closed review tab(s) $(printf '%s' "$review_closed" | paste -sd ', ' -) for $change"
  fi
  if [ "$review_rc" -ne 0 ]; then
    log "warning: could not close every review tab for $change; keeping the unclosed ownership record(s)"
  fi
  if ! closed="$(herdr_close_apply_tabs "$worktree" "$change" "$ws" "$base_ws" "$tab" "$caller_tab")"; then
    log "warning: cannot verify the caller tab for $change; no apply tabs were closed"
    return 1
  fi
  if [ -n "$tab" ] && [ "$tab" != "null" ] \
     && [ -n "$caller_tab" ] && [ "$tab" != "$caller_tab" ] \
     && ! printf '%s\n' "$closed" | grep -Fxq "$tab"; then
    herdr tab close "$tab" >/dev/null 2>&1 || true
  fi
  [ -n "$closed" ] || return 0
  log "finish: closed apply tab(s) $(printf '%s' "$closed" | paste -sd ', ' -) for $change"
}

# tasks_file_for <project> <change> -- active or archived tasks.md, or empty
finish_worktree() {
  local change="$1" project="$2" state_file="$3" worktree="$4" branch="$5"
  local commit_policy="$6" keep="$7" no_merge="$8" lesson_text="$9" lesson_scope="${10}" discard="${11:-0}" caller_tab="${12:-}"
  local tab_id waiter_pid base_head merge_state merged merge_test worktree_workspace
  local finish_ws_heal=""
  tab_id="$(jq -r '.tab_id // empty' "$state_file")"
  waiter_pid="$(jq -r '.waiter_pid // empty' "$state_file")"
  if [ -f "$state_file" ]; then
    finish_ws_heal="$(state_workspace_heal_json "$state_file" 1)"
    worktree_workspace="$(printf '%s' "$finish_ws_heal" | jq -r '.worktree_workspace // .workspace_id // empty' 2>/dev/null || true)"
  fi
  [ -n "$worktree_workspace" ] || worktree_workspace="$(jq -r '.worktree_workspace // empty' "$state_file" 2>/dev/null || true)"
  if [ -z "$worktree_workspace" ] && [ -n "$worktree" ]; then
    worktree_workspace="$(herdr_workspace_for_path "$worktree")"
  fi
  if [ -z "$worktree_workspace" ] && [ -n "$worktree" ]; then
    worktree_workspace="$(herdr_worktree_list "$project" | jq -r --arg p "$worktree" \
      'map(select((.path // "") == $p)) | .[0].workspace_id // empty' 2>/dev/null || true)"
  fi
  # A removing finish must not delete the workspace that hosts the caller.
  # --keep-worktree and --no-merge keep the workspace and are exempt.
  if [ "$keep" != "1" ] && [ "$no_merge" != "1" ]; then
    finish_refuse_caller_workspace "$worktree" "$worktree_workspace"
  fi
  base_head="$(jq -r '.base_head // empty' "$state_file")"
  merge_state="$(jq -r '.merge_state // "none"' "$state_file")"
  merged="$(jq -r '.merged // false' "$state_file")"
  merge_test="$(jq -r '.merge_test // "not_run"' "$state_file")"

  # The worktree must be clean: under explorer the Explorer has not committed
  # yet; under agent the apply was expected to commit its tested work.
  local wt_changed wt_paths
  wt_changed="$(git -C "$worktree" status --porcelain 2>/dev/null || true)"
  wt_paths="$(git_dirty_paths "$worktree" all)"
  if [ -n "$wt_changed" ]; then
    die_json "worktree_dirty" "the worktree $worktree still has uncommitted changes: $(printf '%s' "$wt_paths" | paste -sd ', ' -); commit them before finishing (commit policy: $commit_policy)"
  fi

  # A merge into a dirty base is worse than refusing. Boss-owned journal and
  # lessons files are excluded from the base gate (plan commit includes them).
  local base_paths
  base_paths="$(git_dirty_paths "$project" base)"
  if [ -n "$base_paths" ]; then
    die_json "base_dirty" "the base checkout $project has uncommitted changes: $(printf '%s' "$base_paths" | paste -sd ', ' -); commit or stash them before finishing"
  fi

  local already_merged=false
  git -C "$project" rev-parse --verify "$branch" >/dev/null 2>&1 || {
    git -C "$project" merge-base --is-ancestor "$branch" HEAD >/dev/null 2>&1 \
      && already_merged=true \
      || die_json "branch_missing" "the recorded branch '$branch' for '$change' does not exist in $project"
  }
  if git -C "$project" merge-base --is-ancestor "$branch" HEAD >/dev/null 2>&1; then
    already_merged=true
  fi

  # --discard is the deliberate drop: secure the branch under park/<change>-<ts>,
  # verify that backup before deleting anything, stop the owned tree, clean up
  # recorded sessions, then verified-remove worktree, branch and state.
  if [ "$discard" = "1" ]; then
    local discard_head discard_backup="" discard_tab discard_now cleanup_prev
    local remove_json remove_rc=0 backup_ok=0 sess_json sess_rc=0 session_failed=0
    discard_tab="$(jq -r '.tab_id // empty' "$state_file" 2>/dev/null || true)"
    cleanup_prev="$(jq -r '.cleanup.backup_branch // empty' "$state_file" 2>/dev/null || true)"
    discard_head="$(git -C "$project" rev-parse --verify --quiet "refs/heads/$branch" 2>/dev/null || true)"
    if [ -n "$cleanup_prev" ] \
       && [ "$(git -C "$project" rev-parse --verify --quiet "refs/heads/$cleanup_prev" 2>/dev/null || true)" = "$discard_head" ] \
       && [ -n "$discard_head" ]; then
      discard_backup="$cleanup_prev"
      backup_ok=1
    elif [ -n "$discard_head" ]; then
      discard_now="$(date +%Y%m%dT%H%M%S)"
      discard_backup="park/$(normalize_name "$change")-$discard_now"
      if git -C "$project" branch "$discard_backup" "$discard_head" >/dev/null 2>&1 \
         && [ "$(git -C "$project" rev-parse --verify --quiet "refs/heads/$discard_backup" 2>/dev/null || true)" = "$discard_head" ]; then
        backup_ok=1
      else
        discard_backup=""
      fi
    fi
    if [ "$backup_ok" -ne 1 ]; then
      state_mark_cleanup_incomplete "$state_file" "discard" "discard backup branch could not be created or verified" \
        '{"worktree_removed":false,"branch_removed":false,"worktree_present":true,"branch_present":true,"detail":"backup_failed"}'
      die_json "cleanup_failed" "cannot discard '$change': the backup branch park/$(normalize_name "$change")-<timestamp> could not be created or verified; nothing was removed" \
        '{"cleanup":"backup_failed","residuals":{"worktree_present":true,"branch_present":true,"detail":"backup_failed"}}'
    fi
    finish_refuse_caller_workspace "$worktree" "$worktree_workspace"
    # Stop the complete owned tree before closing tabs/deleting the session.
    if ! boss_stop_apply_owned "$state_file" finish; then
      local stop_res
      stop_res="${BOSS_STOP_RESULT_JSON:-}"
      [ -n "$stop_res" ] || stop_res='{"survivors":[]}'
      state_mark_cleanup_incomplete "$state_file" "discard" "owned processes survived discard stop" "$stop_res" "$discard_backup"
      die_json "cleanup_failed" "cannot discard '$change': owned process(es) survived termination; state, worktree and branch kept" \
        "$(printf '%s' "$stop_res" | jq -c --arg b "$discard_backup" '{cleanup:"processes_remaining", backup_branch:$b, residuals:.}' 2>/dev/null || printf '{"cleanup":"processes_remaining"}')"
    fi
    # Abort/delete recorded OpenCode sessions and verify absence before any
    # worktree removal; a failure keeps the state and worktree.
    sess_json="$(opencode_apply_sessions_cleanup "$state_file")" || sess_rc=$?
    if [ "$sess_rc" -ne 0 ] || [ "$(printf '%s' "$sess_json" | jq -r '.ok // false' 2>/dev/null || printf false)" != "true" ]; then
      session_failed=1
    fi
    if [ "$session_failed" -eq 1 ]; then
      state_mark_cleanup_incomplete "$state_file" "discard" "session cleanup failed during discard" \
        "$(printf '%s' "$sess_json" | jq -c '{sessions: .}' 2>/dev/null || printf '{}')" "$discard_backup"
      die_json "cleanup_failed" "cannot discard '$change': recorded OpenCode session cleanup failed; state and worktree kept" \
        "$(printf '%s' "$sess_json" | jq -c --arg b "$discard_backup" '{cleanup:"session_cleanup_failed", backup_branch:$b, sessions:.}' 2>/dev/null || printf '{"cleanup":"session_cleanup_failed"}')"
    fi
    if ! finish_close_apply_tabs "$project" "$state_file" "$worktree" "$change" "$worktree_workspace" "$discard_tab" "$caller_tab"; then
      die_json "caller_tab_unverified" "cannot verify the caller tab before discarding $worktree; refusing to remove it"
    fi
    if ! kill_waiter "$waiter_pid" >/dev/null 2>&1; then
      state_mark_cleanup_incomplete "$state_file" "discard" "waiter survived termination" \
        '{"waiter_present":true,"detail":"waiter_remaining"}' "$discard_backup"
      die_json "cleanup_failed" "cannot discard '$change': the apply waiter survived termination; state and worktree kept" \
        '{"cleanup":"waiter_remaining"}'
    fi
    remove_json="$(boss_worktree_remove_verified "$project" "$worktree" "$branch" "$worktree_workspace" "$state_file")" || remove_rc=$?
    if [ "$remove_rc" -ne 0 ] \
       || [ "$(printf '%s' "$remove_json" | jq -r '.worktree_removed == true and .branch_removed == true' 2>/dev/null || printf false)" != "true" ]; then
      state_mark_cleanup_incomplete "$state_file" "discard" "verified worktree/branch removal failed during discard" \
        "$remove_json" "$discard_backup"
      die_json "cleanup_failed" "cannot discard '$change': worktree or branch removal could not be verified; state kept" \
        "$(printf '%s' "$remove_json" | jq -c --arg b "$discard_backup" '{cleanup:"removal_incomplete", backup_branch:$b, residuals:.}' 2>/dev/null || printf '{"cleanup":"removal_incomplete"}')"
    fi
    rm -f "$state_file"
    inbox_remove "$project" "$change"
    append_event "$(events_file_for "$project" "$change")" finish \
      "$(jq -nc --arg c "$change" --arg p "$project" --arg b "$discard_backup" \
        '{change: $c, project: $p, discarded: true, backup_branch: (if $b == "" then null else $b end)}')" \
      || log "warning: could not record discard event"
    log "finish: change=$change project=$project discarded worktree=$worktree branch=$branch backup=${discard_backup:-none}"
    printf '%s\n' "$(jq -n --arg change "$change" --arg project "$project" \
      --arg worktree "$worktree" --arg branch "$branch" --arg backup "$discard_backup" \
      '{change: $change, project: $project, status: "discarded", removed: true,
        no_merge: true, discarded: true, merge_state: "discarded", merged: false,
        worktree: $worktree, branch: $branch,
        backup_branch: (if $backup == "" then null else $backup end)}')"
    return 0
  fi

  # --no-merge is the manual path: clean its record sessions, close the agent
  # and keep worktree and state.
  if [ "$no_merge" = "1" ]; then
    local nm_now tmp nm_sess="" nm_sess_rc=0
    nm_sess="$(opencode_apply_sessions_cleanup "$state_file")" || nm_sess_rc=$?
    if [ "$nm_sess_rc" -ne 0 ] || [ "$(printf '%s' "$nm_sess" | jq -r '.ok // false' 2>/dev/null || printf false)" != "true" ]; then
      state_mark_cleanup_incomplete "$state_file" "finish" "session cleanup failed during --no-merge" \
        "$(printf '%s' "$nm_sess" | jq -c '{sessions: .}' 2>/dev/null || printf '{}')"
      die_json "cleanup_failed" "cannot detach '$change': recorded OpenCode session cleanup failed; state and worktree kept" \
        "$(printf '%s' "$nm_sess" | jq -c '{cleanup:"session_cleanup_failed", sessions:.}' 2>/dev/null || printf '{"cleanup":"session_cleanup_failed"}')"
    fi
    finish_close_apply_tabs "$project" "$state_file" "$worktree" "$change" "$worktree_workspace" "$tab_id" "$caller_tab" \
      || log "warning: cannot verify the caller tab for $change; kept the worktree and its tabs"
    if ! kill_waiter "$waiter_pid" >/dev/null 2>&1; then
      state_mark_cleanup_incomplete "$state_file" "finish" "waiter survived --no-merge termination" '{"waiter_present":true}'
      die_json "cleanup_failed" "cannot detach '$change': the apply waiter survived termination; worktree and state kept" '{"cleanup":"waiter_remaining"}'
    fi
    nm_now="$(now_iso)"
    tmp="$(mktemp)"
    if jq --arg t "$nm_now" \
        '.pane_id = null | .tab_id = null | .waiter_pid = null
         | .kept = true | .last_state = "detached" | .last_state_at = $t' \
        "$state_file" >"$tmp" 2>/dev/null; then
      mv "$tmp" "$state_file"
    else
      rm -f "$tmp"
      die_json "state_write" "cannot mark apply $change as detached"
    fi
    log "finish: --no-merge kept worktree $worktree and branch $branch for $change"
    printf '%s\n' "$(jq -n --arg change "$change" --arg project "$project" \
      --arg worktree "$worktree" --arg branch "$branch" --arg status "kept" \
      --arg merge_state "$merge_state" --argjson merged "$merged" --arg merge_test "$merge_test" \
      '{change: $change, project: $project, status: $status, no_merge: true,
        worktree: $worktree, branch: $branch, merge_state: $merge_state,
        merged: $merged, merge_test: $merge_test}')"
    return 0
  fi

  # A configured test command whose program or script is missing is a
  # pre-merge failure with a stable code, not a later timeout.
  local pre_test_cmd=""
  pre_test_cmd="$(config_test_command "$project" 2>/dev/null || true)"
  [ -n "$pre_test_cmd" ] || pre_test_cmd="$(detect_test_command "$project" 2>/dev/null || true)"
  if [ -n "$pre_test_cmd" ] && ! test_command_available "$project" "$pre_test_cmd"; then
    die_json "test_command_missing" "the configured test command is not available in $project: $pre_test_cmd" \
      "$(jq -nc --arg project "$project" --arg command "$pre_test_cmd" '{project: $project, command: $command}')"
  fi

  if [ "$already_merged" != true ]; then
    local base_now
    base_now="$(git -C "$project" rev-parse HEAD 2>/dev/null || true)"
    if [ -n "$base_head" ] && [ "$base_now" = "$base_head" ]; then
      git -C "$project" merge --ff-only "$branch" >/dev/null 2>&1 || true
    else
      git -C "$project" merge --no-ff --no-edit "$branch" >/dev/null 2>&1 || true
    fi
    if ! git -C "$project" merge-base --is-ancestor "$branch" HEAD >/dev/null 2>&1; then
      local conflicts
      conflicts="$(git -C "$project" diff --name-only --diff-filter=U 2>/dev/null || true)"
      git -C "$project" merge --abort >/dev/null 2>&1 || true
      write_state_field "$state_file" merge_state "conflict" >/dev/null 2>&1 || true
      die_json "merge_conflict" "merging '$branch' into $project conflicted: $(printf '%s' "$conflicts" | paste -sd ', ' -); the merge was aborted and the worktree and state were kept"
    fi
    merged=true
  else
    merged=true
  fi

  # Integration test on the merged base. 'not_run' passes, as in review.
  local test_cmd="" test_result="not_run" test_timeout=300 test_gate="" test_log=""
  test_cmd="$(config_test_command "$project")"
  [ -n "$test_cmd" ] || test_cmd="$(detect_test_command "$project")"
  if [ -n "$test_cmd" ] && ! test_command_available "$project" "$test_cmd"; then
    die_json "test_command_missing" "the configured test command is not available in $project: $test_cmd" \
      "$(jq -nc --arg project "$project" --arg command "$test_cmd" '{project: $project, command: $command}')"
  fi
  if [ -n "$test_cmd" ]; then
    test_timeout="$(config_test_timeout "$project")"
    test_gate="$(exec 9>&-; finish_run_test "$project" "$change" "$test_cmd" "$test_timeout")"
    test_result="$(printf '%s' "$test_gate" | jq -r '.result')"
    test_log="$(printf '%s' "$test_gate" | jq -r '.log')"
  fi

  local done_now tmp
  done_now="$(now_iso)"
  if [ "$test_result" = "timeout" ]; then
    finish_record_test "$state_file" "test_timeout" "timeout" "$test_gate" || true
    die_json "merge_test_timeout" "the change merged into $project but '$test_cmd' did not finish within ${test_timeout}s on the merged base (log: $(printf '%s' "$test_gate" | jq -r '.log')); raise [tests.<project>].timeout_s or BOSS_REVIEW_TEST_TIMEOUT_S and run boss finish again" \
      "$(printf '%s' "$test_gate" | jq -c --argjson timeout_s "$test_timeout" '{timeout_s: $timeout_s, log}')"
  fi
  if [ "$test_result" = "fail" ]; then
    finish_record_test "$state_file" "test_failed" "fail" "$test_gate" >/dev/null 2>&1 || true
    die_json "merge_test_failed" "the change merged into $project but '$test_cmd' failed on the merged base (log: $(printf '%s' "$test_gate" | jq -r '.log')); the state was kept so a second finish can retry after the fix"
  fi
  if [ -n "$test_cmd" ]; then
    merge_test="$test_result"
  else
    merge_test="not_run"
  fi
  # The merge and the base test are done; release the suite lock before the
  # cleanup work continues.
  suite_lock_release

  if [ -n "$test_gate" ]; then
    finish_record_test "$state_file" "done" "$merge_test" "$test_gate" \
      || die_json "state_write" "cannot update state file $state_file"
  else
    tmp="$(mktemp)"
    if jq --arg t "$done_now" --arg ms "done" --arg mt "$merge_test" \
        '.merged = true | .merge_state = $ms | .merge_test = $mt | .last_state_at = $t' \
        "$state_file" >"$tmp" 2>/dev/null; then
      mv "$tmp" "$state_file"
    else
      rm -f "$tmp"
      die_json "state_write" "cannot update state file $state_file"
    fi
  fi

  # Snapshot the friction before the state file disappears.
  local ev retriggers blocked_count waiter_lost duration_s tasks_open started_at tasks_file archived=false
  ev="$(events_file_for "$project" "$change")"
  retriggers="$(event_count_since_dispatch "$ev" retrigger)"
  blocked_count="$(event_count_since_dispatch "$ev" blocked)"
  waiter_lost=false
  [ "$(event_count_since_dispatch "$ev" lost)" -gt 0 ] && waiter_lost=true
  started_at="$(jq -r '.started_at // ""' "$state_file")"
  duration_s=null
  if [ -n "$started_at" ]; then
    local started_epoch
    started_epoch="$(epoch_of_iso "$started_at")"
    [ -n "$started_epoch" ] && duration_s=$(( $(date +%s) - started_epoch ))
  fi
  tasks_open=null
  tasks_file="$(tasks_file_for "$worktree" "$change")"
  if [ -n "$tasks_file" ]; then
    tasks_open="$(grep -c '^[[:space:]]*- \[ \]' "$tasks_file" || true)"
  fi
  ls -d "$project"/openspec/changes/archive/*-"$change" >/dev/null 2>&1 && archived=true

  append_event "$ev" finish \
    "$(jq -nc --arg c "$change" --arg p "$project" --argjson a "$archived" --argjson o "$tasks_open" \
      '{change: $c, project: $p, archived: $a, tasks_open: $o}')" \
    || log "warning: could not record finish event"
  append_event "$ev" cycle \
    "$(jq -nc --arg c "$change" --arg p "$project" --arg started_at "$started_at" \
      --arg finished_at "$(now_iso)" --argjson duration_s "$duration_s" \
      --argjson retriggers "$retriggers" --argjson blocked_count "$blocked_count" \
      --argjson waiter_lost "$waiter_lost" --argjson tasks_open "$tasks_open" --argjson archived "$archived" \
      '{change: $c, project: $p, started_at: $started_at, finished_at: $finished_at, duration_s: $duration_s, retriggers: $retriggers, blocked_count: $blocked_count, waiter_lost: $waiter_lost, tasks_open: $tasks_open, archived: $archived}')" \
    || log "warning: could not record cycle event"

  # Session cleanup and waiter verification happen before any permanent
  # removal; failures keep the state and are retryable.
  local sess_json sess_rc=0
  sess_json="$(opencode_apply_sessions_cleanup "$state_file")" || sess_rc=$?
  if [ "$sess_rc" -ne 0 ] || [ "$(printf '%s' "$sess_json" | jq -r '.ok // false' 2>/dev/null || printf false)" != "true" ]; then
    state_mark_cleanup_incomplete "$state_file" "finish" "session cleanup failed during finish" \
      "$(printf '%s' "$sess_json" | jq -c '{sessions: .}' 2>/dev/null || printf '{}')"
    die_json "cleanup_failed" "cannot finish '$change': recorded OpenCode session cleanup failed; state kept" \
      "$(printf '%s' "$sess_json" | jq -c '{cleanup:"session_cleanup_failed", sessions:.}' 2>/dev/null || printf '{"cleanup":"session_cleanup_failed"}')"
  fi
  if ! finish_close_apply_tabs "$project" "$state_file" "$worktree" "$change" "$worktree_workspace" "$tab_id" "$caller_tab"; then
    if [ "$keep" = "1" ]; then
      log "warning: cannot verify the caller tab; kept the worktree and its tabs"
    else
      die_json "caller_tab_unverified" "cannot verify the caller tab before removing $worktree; refusing to remove the workspace"
    fi
  fi
  if ! kill_waiter "$waiter_pid" >/dev/null 2>&1; then
    state_mark_cleanup_incomplete "$state_file" "finish" "waiter survived finish termination" '{"waiter_present":true}'
    die_json "cleanup_failed" "cannot finish '$change': the apply waiter survived termination; worktree and state kept" '{"cleanup":"waiter_remaining"}'
  fi

  local lesson_json
  lesson_json="$(record_finish_lesson "$project" "$lesson_text" "$lesson_scope")"

  if [ "$keep" = "1" ]; then
    tmp="$(mktemp)"
    if jq --arg t "$done_now" \
        '.kept = true | .pane_id = null | .tab_id = null | .waiter_pid = null
         | .last_state = "finished" | .last_state_at = $t | del(.cleanup)' \
        "$state_file" >"$tmp" 2>/dev/null; then
      mv "$tmp" "$state_file"
    else
      rm -f "$tmp"
    fi
    log "finish: --keep-worktree kept $worktree and branch $branch for $change"
    printf '%s\n' "$(jq -n --arg change "$change" --arg project "$project" \
      --arg worktree "$worktree" --arg branch "$branch" --arg status "kept" \
      --argjson archived "$archived" --argjson lesson "$lesson_json" \
      --arg merge_state "$merge_state" --arg merge_test "$merge_test" \
      --argjson test_timeout "$test_timeout" --arg test_log "$test_log" \
      '{change: $change, project: $project, status: $status, kept: true,
        worktree: $worktree, branch: $branch, merge_state: "done",
        merged: true, merge_test: $merge_test, test_timeout: $test_timeout,
        test_log: (if $test_log == "" then null else $test_log end),
        archived: $archived, lesson: $lesson}')"
    return 0
  fi

  # Cleanup on green: verified removal of worktree, registration and branch
  # before the state is deleted and removed is reported.
  local remove_json remove_rc=0
  remove_json="$(boss_worktree_remove_verified "$project" "$worktree" "$branch" "$worktree_workspace" "$state_file")" || remove_rc=$?
  if [ "$remove_rc" -ne 0 ] \
     || [ "$(printf '%s' "$remove_json" | jq -r '.worktree_removed == true and .branch_removed == true' 2>/dev/null || printf false)" != "true" ]; then
    state_mark_cleanup_incomplete "$state_file" "finish" "verified worktree/branch removal failed during finish" "$remove_json"
    die_json "cleanup_failed" "cannot finish '$change': worktree or branch removal could not be verified; state kept" \
      "$(printf '%s' "$remove_json" | jq -c '{cleanup:"removal_incomplete", residuals:.}' 2>/dev/null || printf '{"cleanup":"removal_incomplete"}')"
  fi
  rm -f "$state_file"
  inbox_remove "$project" "$change"

  log "finish: change=$change project=$project worktree=$worktree branch=$branch removed"
  printf '%s\n' "$(jq -n --arg change "$change" --arg project "$project" \
    --arg worktree "$worktree" --arg branch "$branch" --arg status "finished" \
    --arg json_merge_state "done" --arg merge_test "$merge_test" \
    --argjson test_timeout "$test_timeout" --arg test_log "$test_log" \
    --argjson archived "$archived" --argjson lesson "$lesson_json" \
    '{change: $change, project: $project, status: $status,
      worktree: $worktree, branch: $branch, removed: true,
      merge_state: $json_merge_state, merged: true, merge_test: $merge_test,
      test_timeout: $test_timeout,
      test_log: (if $test_log == "" then null else $test_log end),
      archived: $archived, lesson: $lesson,
      working_tree_warning: false, changed_files: []}')"
}

# ------------------------------------------------------------------ finish ---

cmd_finish() {
  local change="" project_name="" force=0 lesson_text="" lesson_scope="project" as_target="" arg caller_tab=""
  local keep_worktree=0 no_merge=0 discard=0
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --force) force=1 ;;
      --keep-worktree) keep_worktree=1 ;;
      --no-merge) no_merge=1 ;;
      --discard) discard=1 ;;
      --lesson) lesson_text="$(one_line "${1:-}")"; shift ;;
      --lesson-scope) lesson_scope="${1:-}"; shift ;;
      --as) as_target="${1:-}"; shift ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  [ -n "$change" ] || usage_error "usage: boss finish <change> [--project <name|path>] [--force] [--keep-worktree] [--no-merge] [--discard] [--lesson <text>] [--lesson-scope project|global] [--as <pane|agent>]"
  if [ "$discard" -eq 1 ] && { [ "$keep_worktree" -eq 1 ] || [ "$no_merge" -eq 1 ]; }; then
    usage_error "--discard cannot be combined with --keep-worktree or --no-merge"
  fi
  boss_use_caller "$as_target"
  # Resolve the caller tab once, before any close. A later lookup must never
  # supply a different answer for the recorded-tab fallback.
  if ! caller_tab="$(herdr_caller_tab_id "${BOSS_CALLER_PANE:-}")"; then
    die_json "caller_tab_unverified" "cannot verify the caller tab from pane ${BOSS_CALLER_PANE:-unknown}; run finish from another workspace before closing any tab" \
      "$(jq -nc --arg p "${BOSS_CALLER_PANE:-}" '{caller_pane: (if $p == "" then null else $p end)}')"
  fi
  ensure_boss_claim finish
  ensure_config
  case "$lesson_scope" in
    project|global) ;;
    *) usage_error "--lesson-scope must be project or global" ;;
  esac

  local state_file project tab_id pane_id waiter_pid archived=false agent_state
  local commit_policy working_tree_warning=false changed_files=""
  state_file="$(find_state_file "$change" "$project_name")" || exit 1
  project="$(jq -r '.project' "$state_file")"
  tab_id="$(jq -r '.tab_id' "$state_file")"
  pane_id="$(jq -r '.pane_id' "$state_file")"
  waiter_pid="$(jq -r '.waiter_pid // empty' "$state_file")"
  commit_policy="$(state_commit_policy "$state_file")"
  changed_files="$(git -C "$project" status --short 2>/dev/null || true)"
  if [ "$commit_policy" = "explorer" ] && [ -n "$changed_files" ]; then
    working_tree_warning=true
    log "warning: explorer commit policy expects a clean reviewed tree, but $project has uncommitted changes; commit the reviewed change paths before finishing"
  fi
  if ls -d "$project"/openspec/changes/archive/*-"$change" >/dev/null 2>&1; then
    archived=true
  fi

  # Finishing only ends the apply session; archiving stays a separate step.
  # The one thing worth guarding is an agent that is still working.
  if acp_is_acp "$state_file"; then
    local acp_phase
    acp_phase="$(jq -r '.acp.phase // "unknown"' "$state_file" 2>/dev/null || printf unknown)"
    if [ "$force" -ne 1 ] && [ "$acp_phase" = "working" ]; then
      die_json "agent_working" "ACP apply for '$change' is still working; wait for it (boss wait $change) or use --force"
    fi
  else
    agent_state="$(agent_state_of "$pane_id")"
    if [ "$force" -ne 1 ] && [ "$agent_state" = "working" ]; then
      die_json "agent_working" "apply agent for '$change' is still working; wait for it (boss wait $change) or use --force"
    fi
  fi

  # The suite lock is taken before the merge and held through the base test;
  # --discard and --no-merge neither merge nor run the base test.
  if [ "$discard" -ne 1 ] && [ "$no_merge" -ne 1 ]; then
    local finish_lock_cmd
    finish_lock_cmd="$(config_test_command "$project" 2>/dev/null || true)"
    [ -n "$finish_lock_cmd" ] || finish_lock_cmd="$(detect_test_command "$project" 2>/dev/null || true)"
    [ -n "$finish_lock_cmd" ] || finish_lock_cmd="boss finish $change"
    local finish_lock_sha
    finish_lock_sha="$(git -C "$project" rev-parse HEAD 2>/dev/null || true)"
    suite_lock_acquire "$project" "$change" "$finish_lock_cmd" \
      "${BOSS_SUITE_LOCK_TIMEOUT_S:-3600}" "$finish_lock_sha" 0
  fi
  # Stop the complete owned process tree before any merge, tab close or
  # removal. Survivors are a cleanup failure, never ignored.
  if ! boss_stop_apply_owned "$state_file" finish; then
    local stop_residuals
    stop_residuals="${BOSS_STOP_RESULT_JSON:-}"
    [ -n "$stop_residuals" ] || stop_residuals='{"survivors":[]}'
    state_mark_cleanup_incomplete "$state_file" "finish" "owned processes survived finish stop" "$stop_residuals"
    die_json "cleanup_failed" "cannot finish '$change': owned process(es) for the apply survived termination; state and worktree kept" \
      "$(printf '%s' "$stop_residuals" | jq -c '{cleanup: "processes_remaining", residuals: .}' 2>/dev/null || printf '{"cleanup":"processes_remaining"}')"
  fi

  local finish_worktree_path finish_branch
  finish_worktree_path="$(jq -r '.worktree // empty' "$state_file" 2>/dev/null || true)"
  finish_branch="$(jq -r '.branch // empty' "$state_file" 2>/dev/null || true)"
  if [ -n "$finish_worktree_path" ]; then
    finish_worktree "$change" "$project" "$state_file" "$finish_worktree_path" \
      "${finish_branch:-$(worktree_branch_for "$change")}" "$commit_policy" \
      "$keep_worktree" "$no_merge" "$lesson_text" "$lesson_scope" "$discard" "$caller_tab"
    return 0
  fi

  if [ -n "$tab_id" ] && [ "$tab_id" != "null" ]; then
    if [ -n "$caller_tab" ] && [ "$tab_id" = "$caller_tab" ]; then
      log "finish: not closing the caller tab $tab_id"
    elif [ -z "$caller_tab" ]; then
      log "warning: cannot verify the caller tab; keeping tab $tab_id open"
    elif herdr tab close "$tab_id" >/dev/null 2>&1; then
      log "finish: closed tab $tab_id"
    else
      log "finish: tab $tab_id already gone"
    fi
  fi
  local review_closed review_rc=0
  review_closed="$(herdr_close_review_tab "$project" "$change" "$caller_tab")" || review_rc=$?
  if [ -n "$review_closed" ]; then
    log "finish: closed review tab(s) $(printf '%s' "$review_closed" | paste -sd ', ' -) for $change"
  fi
  if [ "$review_rc" -ne 0 ]; then
    log "warning: could not close every review tab for $change; keeping the unclosed ownership record(s)"
  fi
  if ! kill_waiter "$waiter_pid" >/dev/null 2>&1; then
    state_mark_cleanup_incomplete "$state_file" "finish" "waiter survived finish termination" '{"waiter_present":true}'
    die_json "cleanup_failed" "cannot finish '$change': the apply waiter survived termination; state kept" '{"cleanup":"waiter_remaining"}'
  fi

  # The base-checkout path has no merge step, but it runs the same test gate so
  # a serial apply cannot be finished with a red or timed-out suite either.
  local test_cmd="" test_result="not_run" test_timeout=300 test_gate="" test_log="" merge_test="not_run"
  test_cmd="$(config_test_command "$project")"
  [ -n "$test_cmd" ] || test_cmd="$(detect_test_command "$project")"
  if [ -n "$test_cmd" ] && ! test_command_available "$project" "$test_cmd"; then
    die_json "test_command_missing" "the configured test command is not available in $project: $test_cmd" \
      "$(jq -nc --arg project "$project" --arg command "$test_cmd" '{project: $project, command: $command}')"
  fi
  if [ -n "$test_cmd" ]; then
    test_timeout="$(config_test_timeout "$project")"
    test_gate="$(exec 9>&-; finish_run_test "$project" "$change" "$test_cmd" "$test_timeout")"
    test_result="$(printf '%s' "$test_gate" | jq -r '.result')"
    test_log="$(printf '%s' "$test_gate" | jq -r '.log')"
    merge_test="$test_result"
  fi
  if [ "$test_result" = "timeout" ]; then
    finish_record_test "$state_file" "test_timeout" "timeout" "$test_gate" || true
    die_json "merge_test_timeout" "the base checkout $project did not finish '$test_cmd' within ${test_timeout}s (log: $test_log); raise [tests.<project>].timeout_s or BOSS_REVIEW_TEST_TIMEOUT_S and run boss finish again" \
      "$(printf '%s' "$test_gate" | jq -c --argjson timeout_s "$test_timeout" '{timeout_s: $timeout_s, log}')"
  fi
  if [ "$test_result" = "fail" ]; then
    finish_record_test "$state_file" "test_failed" "fail" "$test_gate" >/dev/null 2>&1 || true
    die_json "merge_test_failed" "the base checkout $project failed '$test_cmd' (log: $test_log); the state was kept so a second finish can retry after the fix"
  fi
  # The base test is done; release the suite lock before the remaining finish
  # work.
  suite_lock_release

  # Snapshot the friction before the state file (and with it started_at/note)
  # disappears: append the raw finish event and one aggregated cycle record.
  local ev retriggers blocked_count waiter_lost duration_s tasks_open started_at tasks_file
  ev="$(events_file_for "$project" "$change")"
  retriggers="$(event_count_since_dispatch "$ev" retrigger)"
  blocked_count="$(event_count_since_dispatch "$ev" blocked)"
  waiter_lost=false
  [ "$(event_count_since_dispatch "$ev" lost)" -gt 0 ] && waiter_lost=true
  started_at="$(jq -r '.started_at // ""' "$state_file")"
  duration_s=null
  if [ -n "$started_at" ]; then
    local started_epoch
    started_epoch="$(epoch_of_iso "$started_at")"
    [ -n "$started_epoch" ] && duration_s=$(( $(date +%s) - started_epoch ))
  fi
  tasks_open=null
  tasks_file="$(tasks_file_for "$project" "$change")"
  if [ -n "$tasks_file" ]; then
    tasks_open="$(grep -c '^[[:space:]]*- \[ \]' "$tasks_file" || true)"
  fi

  append_event "$ev" finish \
    "$(jq -nc --arg c "$change" --arg p "$project" --argjson a "$archived" --argjson o "$tasks_open" \
      '{change: $c, project: $p, archived: $a, tasks_open: $o}')" \
    || log "warning: could not record finish event"
  append_event "$ev" cycle \
    "$(jq -nc --arg c "$change" --arg p "$project" --arg started_at "$started_at" \
      --arg finished_at "$(now_iso)" --argjson duration_s "$duration_s" \
      --argjson retriggers "$retriggers" --argjson blocked_count "$blocked_count" \
      --argjson waiter_lost "$waiter_lost" --argjson tasks_open "$tasks_open" --argjson archived "$archived" \
      '{change: $c, project: $p, started_at: $started_at, finished_at: $finished_at, duration_s: $duration_s, retriggers: $retriggers, blocked_count: $blocked_count, waiter_lost: $waiter_lost, tasks_open: $tasks_open, archived: $archived}')" \
    || log "warning: could not record cycle event"

  local base_sess="" base_sess_rc=0
  base_sess="$(opencode_apply_sessions_cleanup "$state_file")" || base_sess_rc=$?
  if [ "$base_sess_rc" -ne 0 ] || [ "$(printf '%s' "$base_sess" | jq -r '.ok // false' 2>/dev/null || printf false)" != "true" ]; then
    state_mark_cleanup_incomplete "$state_file" "finish" "session cleanup failed during finish" \
      "$(printf '%s' "$base_sess" | jq -c '{sessions: .}' 2>/dev/null || printf '{}')"
    die_json "cleanup_failed" "cannot finish '$change': recorded OpenCode session cleanup failed; state kept" \
      "$(printf '%s' "$base_sess" | jq -c '{cleanup:"session_cleanup_failed", sessions:.}' 2>/dev/null || printf '{"cleanup":"session_cleanup_failed"}')"
  fi
  rm -f "$state_file"
  # The apply is gone: drop its pending wake items with it.
  inbox_remove "$project" "$change"

  # The verified lesson of the run is written only here, never by the apply
  # agent. A write error is reported but must not block the finish.
  local lesson_json="null" lesson_file
  if [ -n "$lesson_text" ]; then
    if [ "$lesson_scope" = "global" ]; then
      lesson_file="$(lessons_global_path 2>/dev/null || true)"
    else
      lesson_file="$(lessons_project_path "$project" 2>/dev/null || true)"
    fi
    if [ -z "$lesson_file" ]; then
      lesson_json="$(jq -nc --arg s "$lesson_scope" '{scope: $s, path: null, error: "cannot resolve lessons path"}')"
      log "warning: could not record lesson: cannot resolve $lesson_scope lessons path"
    elif lesson_append "$lesson_file" "$lesson_text"; then
      lesson_json="$(jq -nc --arg s "$lesson_scope" --arg p "$lesson_file" '{scope: $s, path: $p}')"
      log "finish: recorded $lesson_scope lesson in $lesson_file"
    else
      lesson_json="$(jq -nc --arg s "$lesson_scope" --arg p "$lesson_file" '{scope: $s, path: $p, error: "cannot write lessons file"}')"
      log "warning: could not record $lesson_scope lesson in $lesson_file"
    fi
  fi

  log "finish: change=$change project=$project"

  printf '%s\n' "$(jq -n \
    --arg change "$change" --arg project "$project" --arg tab_id "$tab_id" --arg status "finished" \
    --argjson archived "$archived" --argjson lesson "$lesson_json" \
    --arg merge_test "$merge_test" --argjson test_timeout "$test_timeout" --arg test_log "$test_log" \
    --arg commit_policy "$commit_policy" --argjson working_tree_warning "$working_tree_warning" \
    --argjson changed_files "$(printf '%s' "$changed_files" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
    '{change: $change, project: $project, tab_id: $tab_id, archived: $archived, lesson: $lesson,
      merge_test: $merge_test, test_timeout: $test_timeout, test_log: (if $test_log == "" then null else $test_log end),
      commit_policy: $commit_policy, working_tree_warning: $working_tree_warning,
      changed_files: $changed_files, status: $status}')"
}

# -------------------------------------------------------------------- park ---

# cmd_park <change> [--project <name|path>] [--note <text>] -- detach a change
# whose only open tasks belong to a human: close the apply tab, stop the
# waiter, keep the state and event log, record the park, and write the handoff
# to the inbox and journal. The workspace becomes free for other changes.
cmd_park() {
  local change="" project_name="" note="" as_target="" arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --note) note="$(one_line "${1:-}")"; shift ;;
      --as) as_target="${1:-}"; shift ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  [ -n "$change" ] || usage_error "usage: boss park <change> [--project <name|path>] [--note <text>] [--as <pane|agent>]"
  boss_use_caller "$as_target"
  ensure_boss_claim park
  ensure_config

  local project st tasks_missing human_open external_open agent_open human_tasks external_tasks agent_tasks
  local state_file tab_id waiter_pid now summary human_lines external_lines journal_text jfile
  project="$(resolve_project "$project_name")" || exit 1
  st="$(mission_done_state "$project" "$change")"
  tasks_missing="$(printf '%s' "$st" | jq -r '.tasks.missing')"
  [ "$tasks_missing" = "true" ] && die_json "no_tasks" "change '$change' in $project has no tasks.md to park"
  human_open="$(printf '%s' "$st" | jq -r '.tasks.human_open // 0')"
  external_open="$(printf '%s' "$st" | jq -r '.tasks.external_open // 0')"
  agent_open="$(printf '%s' "$st" | jq -r '.tasks.agent_open // 0')"
  human_tasks="$(printf '%s' "$st" | jq -c '.human_tasks // []')"
  external_tasks="$(printf '%s' "$st" | jq -c '.external_tasks // []')"
  agent_tasks="$(printf '%s' "$st" | jq -c '.tasks.agent_tasks // []')"
  if [ "$agent_open" -gt 0 ]; then
    die_json "agent_tasks_open" "change '$change' still has agent task(s) open, e.g. '$(printf '%s' "$agent_tasks" | jq -r '.[0].text // "unknown"')'; finish or retrigger them before parking"
  fi
  [ $(( human_open + external_open )) -gt 0 ] || die_json "no_human_tasks" "change '$change' has no open human or external-verification tasks; nothing to park"

  state_file="$(find_state_file "$change" "$project_name" 2>/dev/null || true)"
  now="$(now_iso)"
  if [ -n "$state_file" ] && [ -f "$state_file" ]; then
    local park_pane park_agent_state
    if acp_is_acp "$state_file"; then
      park_agent_state="$(jq -r '.acp.phase // "unknown"' "$state_file" 2>/dev/null || printf unknown)"
      if [ "$park_agent_state" = "working" ]; then
        die_json "agent_working" "ACP apply for '$change' is still working; wait for it (boss wait $change) before parking"
      fi
    else
      park_pane="$(jq -r '.pane_id // empty' "$state_file")"
      if [ -n "$park_pane" ] && herdr agent get "$park_pane" >/dev/null 2>&1; then
        park_agent_state="$(agent_state_of "$park_pane")"
        if [ "$park_agent_state" = "working" ]; then
          die_json "agent_working" "apply agent for '$change' is still working; wait for it (boss wait $change) before parking"
        fi
      fi
    fi
    # Stop the complete owned process tree before closing the tab and updating
    # state; the recorded session id stays for resume/retrigger.
    if ! boss_stop_apply_owned "$state_file" finish; then
      local park_stop_res
      park_stop_res="${BOSS_STOP_RESULT_JSON:-}"
      [ -n "$park_stop_res" ] || park_stop_res='{"survivors":[]}'
      state_mark_cleanup_incomplete "$state_file" "park" "owned processes survived park stop" "$park_stop_res"
      die_json "cleanup_failed" "cannot park '$change': owned process(es) survived termination; state kept" \
        "$(printf '%s' "$park_stop_res" | jq -c '{cleanup:"processes_remaining", residuals:.}' 2>/dev/null || printf '{"cleanup":"processes_remaining"}')"
    fi
    tab_id="$(jq -r '.tab_id // empty' "$state_file")"
    waiter_pid="$(jq -r '.waiter_pid // empty' "$state_file")"
    local park_tab_closed=0
    if [ -n "$tab_id" ] && [ "$tab_id" != "null" ]; then
      if herdr tab close "$tab_id" >/dev/null 2>&1; then
        park_tab_closed=1
        log "park: closed tab $tab_id for $change"
      elif ! herdr tab get "$tab_id" >/dev/null 2>&1; then
        park_tab_closed=1
        log "park: tab $tab_id already gone for $change"
      else
        log "park: could not close tab $tab_id for $change"
      fi
    fi
    kill_waiter "$waiter_pid" >/dev/null 2>&1 || true
    local tmp park_lock acquired=0
    park_lock="$(state_lock "$state_file")"
    if lock_acquire "$park_lock"; then acquired=1; else log "warning: park: state lock busy; updating without it"; fi
    tmp="$(mktemp)"
    if jq --arg t "$now" --arg n "$note" --argjson closed "$park_tab_closed" \
        '.parked = true | .parked_at = $t | .parked_note = (if $n == "" then null else $n end) | .waiter_pid = null
         | (if .transport == "acp" then .acp.supervisor_pid = null | .acp.phase = "closed" else . end)
         | (if $closed == 1 then (.tab_id = null | .pane_id = null) else . end)' \
        "$state_file" >"$tmp" 2>/dev/null; then
      mv "$tmp" "$state_file"
    else
      rm -f "$tmp"
      log "park: could not update state file $state_file"
    fi
    [ "$acquired" -eq 1 ] && lock_release "$park_lock"
  else
    mkdir -p "$BOSS_APPLIES_DIR" || die_json "state_write" "cannot create state dir $BOSS_APPLIES_DIR"
    state_file="$(state_file_for "$project" "$change")"
    jq -n --arg change "$change" --arg project "$project" --arg t "$now" --arg n "$note" \
      '{change: $change, project: $project, runner: null, kind: null, agent: null,
        pane_id: null, tab_id: null, workspace_id: null, boss: null, boss_pane: null,
        waiter_pid: null, started_at: $t, last_state: "waiting_human", last_state_at: $t,
        parked: true, parked_at: $t, parked_note: (if $n == "" then null else $n end)}' \
      >"$state_file" || die_json "state_write" "cannot write state file $state_file"
  fi

  append_event "$(events_file_for "$project" "$change")" park \
    "$(jq -nc --arg c "$change" --arg p "$project" --arg n "$note" \
      --argjson h "$human_tasks" --argjson e "$external_tasks" \
      '{change: $c, project: $p, note: (if $n == "" then null else $n end),
        human_tasks: $h, external_tasks: $e}')" \
    || log "warning: could not record park event"

  human_lines="$(printf '%s' "$human_tasks" | jq -r '.[] | "- [human] \(.text) [criterion: \(.criterion)]"')"
  external_lines="$(printf '%s' "$external_tasks" | jq -r '.[] | "- [external] \(.text) [criterion: \(.criterion)]"')"
  summary="$(printf 'Parked for human/external work:\n%s\n%s' "$human_lines" "$external_lines")"
  inbox_write "$state_file" "waiting_human" "$summary" >/dev/null 2>&1 \
    || log "warning: could not write an inbox item for $change"

  jfile="$(journal_project_path "$project" 2>/dev/null || true)"
  journal_text="$(printf '%s' "$human_tasks" | jq -r 'map("[human] " + .text + " (Prüfkriterium: " + .criterion + ")") | join("; ")')"
  local external_journal
  external_journal="$(printf '%s' "$external_tasks" | jq -r 'map("[external] " + .text + " (Prüfkriterium: " + .criterion + ")") | join("; ")')"
  [ -n "$external_journal" ] && journal_text="${journal_text:+$journal_text; }$external_journal"
  [ -n "$note" ] && journal_text="$journal_text -- note: $note"
  if [ -n "$jfile" ]; then
    journal_append "$jfile" "parked $change for human/external work: $journal_text" "park" \
      || log "warning: could not write the park journal entry"
  fi

  printf '%s\n' "$(jq -n --arg change "$change" --arg project "$project" --arg note "$note" \
    --argjson h "$human_tasks" --argjson e "$external_tasks" \
    '{change: $change, project: $project, status: "parked", workspace_released: true,
      note: (if $note == "" then null else $note end), human_tasks: $h, external_tasks: $e}')"
}

# cmd_resume <change> [--project <name|path>] [--note <text>] -- clear a park
# and make the change selectable again. Without a live apply this starts a
# fresh dispatch with the note, so the human's result is in the new context.
cmd_resume() {
  local change="" project_name="" note="" note_given=0 as_target="" profile_explicit="" arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --profile) profile_explicit="${1:-}"; shift ;;
      --note) note="$(one_line "${1:-}")"; note_given=1; shift ;;
      --as) as_target="${1:-}"; shift ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  [ -n "$change" ] || usage_error "usage: boss resume <change> [--project <name|path>] [--profile <name>] [--note <text>] [--as <pane|agent>]"
  boss_use_caller "$as_target"
  ensure_config

  local project state_file pane_id jfile state_runner="" resume_worktree="" resume_explicit=""
  project="$(resolve_project "$project_name")" || exit 1
  profile_preflight "$profile_explicit" "$project"
  state_file="$(find_state_file "$change" "$project_name" 2>/dev/null || true)"
  pane_id=""
  if [ -n "$state_file" ]; then
    pane_id="$(jq -r '.pane_id // empty' "$state_file" 2>/dev/null || true)"
    state_runner="$(jq -r '.runner // empty' "$state_file" 2>/dev/null || true)"
    resume_worktree="$(jq -r '.worktree // empty' "$state_file" 2>/dev/null || true)"
    if [ -n "$resume_worktree" ] && [ ! -d "$resume_worktree" ]; then
      die_json "worktree_missing" "the recorded worktree $resume_worktree for '$change' is missing; do not fall back to the base checkout"
    fi
  fi
  # Validate the profile against the recorded apply runner before any claim,
  # event or journal write. A conflict is refused, never ignored.
  resume_explicit="$(recorded_runner_for_apply resume "$state_runner" "$profile_explicit" "$project")" || exit 1
  ensure_boss_claim resume

  append_event "$(events_file_for "$project" "$change")" resume \
    "$(jq -nc --arg c "$change" --arg p "$project" --arg n "$note" \
      '{change: $c, project: $p, note: (if $n == "" then null else $n end)}')" \
    || log "warning: could not record resume event"
  jfile="$(journal_project_path "$project" 2>/dev/null || true)"
  if [ -n "$jfile" ]; then
    journal_append "$jfile" "resumed $change${note:+ -- $note}" "resume" \
      || log "warning: could not write the resume journal entry"
  fi

  if [ -n "$state_file" ] && acp_is_acp "$state_file"; then
    local acp_pid acp_session acp_load
    acp_pid="$(acp_supervisor_pid "$state_file")"
    if acp_pid_alive "$acp_pid"; then
      acp_update_state "$state_file" \
        'del(.parked, .parked_at, .parked_note) | .acp.dead_reported = false'
      ensure_acp_apply_tab "$state_file"
      printf '%s\n' "$(jq -n --arg change "$change" --arg project "$project" \
        '{change: $change, project: $project, transport: "acp", status: "resumed", started: false}')"
      return 0
    fi
    acp_session="$(jq -r '.acp.session_id // empty' "$state_file" 2>/dev/null || true)"
    acp_load="$(jq -r '.acp.load_session // false' "$state_file" 2>/dev/null || printf false)"
    if [ -z "$acp_session" ]; then
      # The supervisor died before session/new: there is nothing to load, so
      # resume is the same explicit fresh start as a resume without an apply.
      local runner want_worktree=0
      [ -n "$resume_worktree" ] && want_worktree=1
      runner="$(resolve_role_runner apply "$resume_explicit" "$profile_explicit" "$project")" || exit 1
      dispatch_change "$change" "$project" "$runner" "$note" "$want_worktree"
      return 0
    fi
    if [ "$acp_load" != "true" ]; then
      die_json "unresumable" "the ACP agent does not support session/load, so '$change' cannot be resumed in place; use 'boss retrigger $change' for an explicit new session"
    fi
    # Resume in place: the supervisor calls session/load, replays the updates
    # into the transcript and re-applies model and mode. It never silently
    # starts a second session on the same worktree.
    acp_update_state "$state_file" \
      'del(.parked, .parked_at, .parked_note)
       | .acp.resume = true | .acp.ready = false | .acp.error = null
       | .acp.phase = "starting" | .acp.pending_permission = null
       | .acp.pending_permissions = []
       | .acp.stalled = false | .acp.stalled_at = null
       | .acp.dead_reported = false | .last_state = "starting"'
    # Unlike a fresh dispatch, a failed resume must keep the state: it carries
    # the session id and worktree the Explorer needs to inspect or retrigger.
    start_acp_supervisor "$state_file" >/dev/null
    acp_wait_ready "$state_file"
    ensure_acp_apply_tab "$state_file"
    # shellcheck disable=SC2034  # read by die_json in boss-lib.sh
    BOSS_FAILED_ACP_PID=""
    printf '%s\n' "$(jq -n --arg change "$change" --arg project "$project" \
      --arg session "$acp_session" \
      '{change: $change, project: $project, transport: "acp", status: "resumed",
        started: true, session_id: $session}')"
    return 0
  fi

  if [ -n "$pane_id" ] && herdr agent get "$pane_id" >/dev/null 2>&1; then
    local tmp
    tmp="$(mktemp)"
    if jq 'del(.parked, .parked_at, .parked_note)' "$state_file" >"$tmp" 2>/dev/null; then
      mv "$tmp" "$state_file"
    else
      rm -f "$tmp"
    fi
    printf '%s\n' "$(jq -n --arg change "$change" --arg project "$project" \
      '{change: $change, project: $project, status: "resumed", started: false}')"
    return 0
  fi

  # Preserve the runner of the original dispatch; a missing state field keeps
  # the configured default. A removed/renamed runner is an explicit error.
  local runner want_worktree=0
  [ -n "$resume_worktree" ] && want_worktree=1
  runner="$(resolve_role_runner apply "$resume_explicit" "$profile_explicit" "$project")" || exit 1
  dispatch_change "$change" "$project" "$runner" "$note" "$want_worktree"
}

# --------------------------------------------------------------- interrupt ---

# cmd_interrupt <change> [--project <name|path>] [--as <pane|agent>] -- send the
# runner's interrupt keys, mark the state/event log and journal the action. The
# waiter reports the next settle as 'interrupted'.
cmd_interrupt() {
  local change="" project_name="" as_target="" keep_tab=0 arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --as) as_target="${1:-}"; shift ;;
      --keep-tab) keep_tab=1 ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  [ -n "$change" ] || usage_error "usage: boss interrupt <change> [--project <name|path>] [--keep-tab] [--as <pane|agent>]"
  boss_use_caller "$as_target"
  ensure_boss_claim interrupt
  ensure_config

  local state_file project pane_id tab_id runner_name runner_json kind
  local -a keys=()
  state_file="$(find_state_file "$change" "$project_name")" || exit 1
  project="$(jq -r '.project' "$state_file")"
  pane_id="$(jq -r '.pane_id // empty' "$state_file")"
  tab_id="$(jq -r '.tab_id // empty' "$state_file")"
  runner_name="$(jq -r '.runner // empty' "$state_file")"
  kind="$(jq -r '.kind // empty' "$state_file")"

  if acp_is_acp "$state_file"; then
    local acp_socket acp_resp acp_ok acp_status acp_phase
    acp_socket="$(jq -r '.acp.control_socket // empty' "$state_file" 2>/dev/null || true)"
    if ! acp_supervisor_alive "$state_file"; then
      acp_report_dead "$state_file"
      die_json "acp_not_running" "the ACP supervisor for '$change' is not running; use 'boss status $change' and then 'boss retrigger $change'"
    fi
    acp_resp="$(acp_control_send "$acp_socket" '{"command":"cancel"}' \
      "$(( BOSS_ACP_CANCEL_TIMEOUT_S + 5 ))" || true)"
    acp_ok="$(printf '%s' "$acp_resp" | jq -r '.ok // false' 2>/dev/null || printf false)"
    if [ "$acp_ok" != "true" ]; then
      die_json "acp_control_failed" "cannot cancel the ACP turn: $(printf '%s' "$acp_resp" | jq -r '.error // "control_failed"' 2>/dev/null || printf control_failed)"
    fi
    acp_status="$(printf '%s' "$acp_resp" | jq -r '.status // "cancel_requested"' 2>/dev/null || printf cancel_requested)"
    acp_phase="$(jq -r '.acp.phase // "unknown"' "$state_file" 2>/dev/null || printf unknown)"
    # Reap detached test/PTY descendants of a cancelled turn while preserving
    # the live supervisor and ACP child (and therefore the resumable session).
    local acp_token acp_sup_pid acp_child_pid acp_reap=""
    acp_token="$(state_ownership_token "$state_file")"
    acp_sup_pid="$(acp_supervisor_pid "$state_file")"
    acp_child_pid="$(jq -r '.acp.child_pid // empty' "$state_file" 2>/dev/null || true)"
    if [ -n "$acp_token" ]; then
      local -a acp_reap_args=("--token" "$acp_token" "--grace" "${BOSS_REAP_GRACE_S:-2}")
      [ -n "$acp_sup_pid" ] && acp_reap_args+=("--exclude-pid" "$acp_sup_pid")
      [ -n "$acp_child_pid" ] && acp_reap_args+=("--exclude-pid" "$acp_child_pid")
      acp_reap="$(boss_process_reap_raw "${acp_reap_args[@]}")"
      if [ "$(printf '%s' "$acp_reap" | jq -r '.survivors // [] | length' 2>/dev/null || printf 0)" != "0" ]; then
        log "warning: interrupt of '$change' left surviving owned process(es): $(printf '%s' "$acp_reap" | jq -c '.survivors // []' 2>/dev/null || printf '[]')"
        acp_update_state "$state_file" '.interrupt_survivors = $s' --argjson s "$(printf '%s' "$acp_reap" | jq -c '.survivors // []' 2>/dev/null || printf '[]')"
      fi
    fi
    local tab_closed=0
    if [ "$keep_tab" -eq 1 ]; then
      acp_update_state "$state_file" '.interrupted = true
        | .interrupted_at = (now | strftime("%Y-%m-%dT%H:%M:%S%z"))
        | .interrupt_keys = [] | .acp.last_stop_reason = $s
        | .tab_kept = true' --arg s "$acp_status"
    else
      if [ -n "$tab_id" ] && [ "$tab_id" != "null" ]; then
        if herdr tab close "$tab_id" >/dev/null 2>&1; then
          tab_closed=1
          log "interrupt: closed tab $tab_id for $change"
        elif ! herdr tab get "$tab_id" >/dev/null 2>&1; then
          tab_closed=1
          log "interrupt: tab $tab_id already gone for $change"
        else
          log "warning: interrupt: could not close tab $tab_id for $change; boss doctor --fix retries"
        fi
      fi
      acp_update_state "$state_file" '.interrupted = true
        | .interrupted_at = (now | strftime("%Y-%m-%dT%H:%M:%S%z"))
        | .interrupt_keys = [] | .acp.last_stop_reason = $s
        | .tab_kept = false
        | (if $closed == 1 then (.tab_id = null | .pane_id = null) else . end)' \
        --arg s "$acp_status" --argjson closed "$tab_closed"
    fi
    append_event "$(events_file_for "$project" "$change")" interrupt \
      "$(jq -nc --arg c "$change" --arg p "$project" --arg s "$acp_status" --argjson tc "$tab_closed" \
        '{change: $c, project: $p, transport: "acp", status: $s, tab_closed: ($tc == 1)}')" \
      || log "warning: could not record interrupt event"
    local ajfile
    ajfile="$(journal_project_path "$project" 2>/dev/null || true)"
    [ -n "$ajfile" ] && journal_append "$ajfile" "interrupted $change (ACP session/cancel: $acp_status)" "interrupt" \
      || true
    printf '%s\n' "$(jq -n --arg change "$change" --arg project "$project" \
      --arg status "$acp_status" --arg phase "$acp_phase" \
      --argjson tab_closed "$tab_closed" --argjson tab_kept "$keep_tab" \
      '{change: $change, project: $project, transport: "acp",
        status: $status, phase: $phase, cancelled: ($status == "cancelled"),
        tab_closed: ($tab_closed == 1), tab_kept: ($tab_kept == 1)}')"
    return 0
  fi

  if [ -n "$runner_name" ]; then
    runner_json="$(resolve_runner "$runner_name")" || exit 1
  else
    runner_json="$(jq -nc --arg k "$kind" '{kind: $k}')"
  fi
  while IFS= read -r k; do [ -n "$k" ] && keys+=("$k"); done < <(runner_interrupt_keys "$runner_json")
  [ "${#keys[@]}" -gt 0 ] || die_json "interrupt_keys" "runner '$runner_name' has no interrupt keys"

  local out
  if ! out="$(herdr agent send-keys "$pane_id" "${keys[@]}" 2>&1)"; then
    local code
    code="$(printf '%s' "$out" | jq -r '.error.code // "unknown"' 2>/dev/null || true)"
    die_json "send_keys_failed" "sending interrupt keys to pane $pane_id failed: $code"
  fi
  # Reap owned background test shells from the interrupted turn, excluding the
  # pane's shell and live agent so the session stays resumable.
  local nat_token nat_reap=""
  nat_token="$(state_ownership_token "$state_file")"
  if [ -n "$nat_token" ] && [ -n "$pane_id" ] && [ "$pane_id" != "null" ]; then
    local -a nat_reap_args=("--token" "$nat_token" "--grace" "${BOSS_REAP_GRACE_S:-2}")
    local pane_proc_pid
    while IFS= read -r pane_proc_pid; do
      [ -n "$pane_proc_pid" ] && nat_reap_args+=("--exclude-pid" "$pane_proc_pid")
    done < <(boss_pane_process_pids "$pane_id")
    nat_reap="$(boss_process_reap_raw "${nat_reap_args[@]}")"
    if [ "$(printf '%s' "$nat_reap" | jq -r '.survivors // [] | length' 2>/dev/null || printf 0)" != "0" ]; then
      log "warning: interrupt of '$change' left surviving owned process(es): $(printf '%s' "$nat_reap" | jq -c '.survivors // []' 2>/dev/null || printf '[]')"
    fi
  fi
  ensure_waiter "$state_file" >/dev/null || true

  local now keys_json
  now="$(now_iso)"
  keys_json="$(printf '%s\n' "${keys[@]}" | jq -Rsc 'split("\n") | map(select(length > 0))')"
  local tmp
  tmp="$(mktemp)"
  if jq --arg t "$now" --argjson k "$keys_json" \
      '.interrupted = true | .interrupted_at = $t | .interrupt_keys = $k' \
      "$state_file" >"$tmp" 2>/dev/null; then
    mv "$tmp" "$state_file"
  else
    rm -f "$tmp"
    die_json "state_write" "cannot mark apply $change as interrupted"
  fi
  append_event "$(events_file_for "$project" "$change")" interrupt \
    "$(jq -nc --arg c "$change" --arg p "$project" --argjson k "$keys_json" \
      '{change: $c, project: $p, keys: $k}')" \
    || log "warning: could not record interrupt event"
  local jfile
  jfile="$(journal_project_path "$project" 2>/dev/null || true)"
  [ -n "$jfile" ] && journal_append "$jfile" "interrupted $change with keys: $(printf '%s ' "${keys[@]}")" "interrupt" \
    || true

  printf '%s\n' "$(jq -n --arg change "$change" --arg project "$project" \
    --arg pane "$pane_id" --argjson keys "$keys_json" \
    '{change: $change, project: $project, pane_id: $pane, keys: $keys, status: "interrupted"}')"
}

# ------------------------------------------------------------------ answer ---

cmd_answer() {
  local change="" project_name="" as_target="" arg tool_call=""
  local -a keys=()
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --as) as_target="${1:-}"; shift ;;
      --tool-call) tool_call="${1:-}"; shift ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else keys+=("$arg"); fi ;;
    esac
  done
  [ -n "$change" ] || usage_error "usage: boss answer <change> <key>... [--tool-call <id>] [--project <name|path>] [--as <pane|agent>]"
  [ "${#keys[@]}" -gt 0 ] || usage_error "usage: boss answer <change> <key>... [--tool-call <id>] [--project <name|path>] [--as <pane|agent>]"
  # The tool-call id may also be given as the second positional argument.
  if [ -z "$tool_call" ] && [ "${#keys[@]}" -ge 2 ]; then
    tool_call="${keys[1]}"
  fi
  boss_use_caller "$as_target"
  ensure_boss_claim answer
  ensure_config

  local state_file agent pane_id project out code keys_json
  state_file="$(find_state_file "$change" "$project_name")" || exit 1
  agent="$(jq -r '.agent' "$state_file")"
  pane_id="$(jq -r '.pane_id' "$state_file")"
  project="$(jq -r '.project' "$state_file")"
  keys_json="$(printf '%s\n' "${keys[@]}" | jq -Rsc 'split("\n") | map(select(length > 0))')"

  if acp_is_acp "$state_file"; then
    local acp_socket option acp_resp acp_ok acp_error pending_json pending_count
    local -a pending_ids=()
    acp_socket="$(jq -r '.acp.control_socket // empty' "$state_file" 2>/dev/null || true)"
    option="${keys[0]}"
    pending_json="$(jq -c '.acp.pending_permissions // (if .acp.pending_permission != null then [.acp.pending_permission] else [] end)' "$state_file" 2>/dev/null || printf '[]')"
    pending_count="$(printf '%s' "$pending_json" | jq 'length' 2>/dev/null || printf 0)"
    if [ "$pending_count" -eq 0 ]; then
      die_json "no_pending_permission" "the ACP apply for '$change' has no pending permission request; run 'boss status $change'"
    fi
    while IFS= read -r id; do
      [ -n "$id" ] && pending_ids+=("$id")
    done < <(printf '%s' "$pending_json" | jq -r '.[].tool_call_id // empty' 2>/dev/null || true)
    acp_resp="$(acp_control_send "$acp_socket" \
      "$(jq -nc --arg o "$option" --arg t "$tool_call" \
        '{command: "answer", option: $o} + (if $t == "" then {} else {tool_call_id: $t} end)')" 30 || true)"
    acp_ok="$(printf '%s' "$acp_resp" | jq -r '.ok // false' 2>/dev/null || printf false)"
    if [ "$acp_ok" != "true" ]; then
      acp_error="$(printf '%s' "$acp_resp" | jq -r '.error // "control_failed"' 2>/dev/null || printf control_failed)"
      local offered
      offered="$(jq -r '[.acp.pending_permissions[]?.options[]?.optionId] | unique | join(", ")' "$state_file" 2>/dev/null || true)"
      [ -n "$offered" ] && acp_error="$acp_error; offered options: $offered"
      if [ "${#pending_ids[@]}" -gt 0 ]; then
        acp_error="$acp_error; pending tool calls: $(printf '%s, ' "${pending_ids[@]}" | sed 's/, $//')"
        acp_error="$acp_error; pass --tool-call <id>"
      fi
      die_json "answer_failed" "cannot answer the ACP permission request: $acp_error"
    fi
    local answered_id answered_grant
    answered_id="$(printf '%s' "$acp_resp" | jq -r '.tool_call_id // empty' 2>/dev/null || true)"
    answered_grant="$(printf '%s' "$acp_resp" | jq -r '.grant // false' 2>/dev/null || printf false)"
    append_event "$(events_file_for "$project" "$change")" answer \
      "$(jq -nc --arg c "$change" --arg p "$project" --arg o "$option" --arg t "$answered_id" \
        '{change: $c, project: $p, transport: "acp", option: $o}
         + (if $t == "" then {} else {tool_call_id: $t} end)')" \
      || log "warning: could not record answer event"
    printf '%s\n' "$(jq -n --arg change "$change" --arg agent "$agent" \
      --arg option "$option" --arg status "answered" --arg tool_call_id "$answered_id" \
      --argjson grant "$answered_grant" \
      '{change: $change, agent: $agent, transport: "acp", option: $option, status: $status, grant: $grant}
       + (if $tool_call_id == "" then {} else {tool_call_id: $tool_call_id} end)')"
    return 0
  fi

  ensure_waiter "$state_file" >/dev/null
  if ! out="$(herdr agent send-keys "$pane_id" "${keys[@]}" 2>&1)"; then
    code="$(printf '%s' "$out" | jq -r '.error.code // "unknown"' 2>/dev/null || true)"
    die_json "send_keys_failed" "sending keys to $agent failed: $code"
  fi
  append_event "$(events_file_for "$project" "$change")" answer \
    "$(jq -nc --arg c "$change" --arg p "$project" --arg a "$agent" --arg pane "$pane_id" --argjson k "$keys_json" \
      '{change: $c, project: $p, agent: $a, pane: $pane, keys: $k}')" \
    || log "warning: could not record answer event"

  printf '%s\n' "$(jq -n \
    --arg change "$change" --arg agent "$agent" --arg status "sent" \
    --argjson keys "$keys_json" \
    '{change: $change, agent: $agent, keys: $keys, status: $status}')"
}

# ----------------------------------------------------------------- acp-event ---

# cmd_acp_event <state-file> <event> <state> <text> -- hidden command used by
# the ACP supervisor. It appends the event and then uses the same durable
# wake path (inbox, wake plan, retry, notification) as boss-waiter, so an ACP
# turn end is indistinguishable from a native settle in the inbox and event
# log. A parked apply stays quiet: the event is recorded, but nobody is woken.
cmd_acp_event() {
  local state_file="${1:-}" event="${2:-}" st="${3:-}" text="${4:-}"
  [ -n "$state_file" ] && [ -f "$state_file" ] \
    || die_json "acp_event" "usage: boss acp-event <state-file> <event> <state> <text>"
  [ -n "$event" ] && [ -n "$st" ] || die_json "acp_event" "usage: boss acp-event <state-file> <event> <state> <text>"
  local change project events_file parked=false wake=false
  change="$(jq -r '.change // empty' "$state_file" 2>/dev/null || true)"
  project="$(jq -r '.project // empty' "$state_file" 2>/dev/null || true)"
  events_file="$(events_file_for "$project" "$change")"
  append_event "$events_file" "$event" \
    "$(jq -nc --arg c "$change" --arg p "$project" --arg s "$st" --arg t "$text" \
      '{change: $c, project: $p, transport: "acp", state: $s, text: $t}')" \
    || log "warning: could not record acp event $event"
  if [ "$(jq -r '.parked // false' "$state_file" 2>/dev/null || printf false)" = "true" ] \
     || mission_is_parked "$project" "$change"; then
    parked=true
  fi
  if [ "$parked" = false ]; then
    if boss_deliver "$state_file" "$text" "$st"; then
      wake=true
    fi
  else
    log "acp-event: $change is parked; recorded $event without a wake"
  fi
  printf '%s\n' "$(jq -n --arg change "$change" --arg event "$event" \
    --arg state "$st" --argjson parked "$parked" --argjson wake "$wake" \
    '{change: $change, event: $event, state: $state, parked: $parked, wake: $wake}')"
}

# ------------------------------------------------------------------ skills ---

# skills_dirs_json [<project>] -- the skill directories of both tools as compact
# JSON: the project-scoped ones (opencode plus claude) when a project is given,
# and the machine-global ones. A leading ~ is expanded, so all paths absolute.
# A skill is plain Markdown at <dir>/<name>/SKILL.md in either location.
skills_dirs_json() {
  local project="${1:-}" p_open p_claude g_open g_claude
  p_open=""
  p_claude=""
  if [ -n "$project" ]; then
    p_open="$project/.opencode/skills"
    p_claude="$project/.claude/skills"
  fi
  # shellcheck disable=SC2088  # a literal tilde, expanded by expand_home
  g_open="$(expand_home "~/.config/opencode/skills")"
  # shellcheck disable=SC2088  # a literal tilde, expanded by expand_home
  g_claude="$(expand_home "~/.claude/skills")"
  jq -nc --arg project "$project" --arg po "$p_open" --arg pc "$p_claude" \
    --arg go "$g_open" --arg gc "$g_claude" \
    '{project: (if $project == "" then null else $project end),
      project_skills: (if $project == "" then []
        else [{tool: "opencode", dir: $po}, {tool: "claude", dir: $pc}] end),
      global_skills: [{tool: "opencode", dir: $go}, {tool: "claude", dir: $gc}]}'
}

# cmd_skills dir [--project <name|path>] [--json] -- print where skills live:
# the project-scoped directories of both tools (when a project can be resolved)
# and the machine-global ones. Without --json a short labelled list; the
# explorer uses it instead of guessing tool-specific paths.
cmd_skills() {
  local action="" project_name="" want_json=0 arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --json) want_json=1 ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *)
        if [ -z "$action" ]; then action="$arg"
        else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  [ -n "$action" ] || usage_error "usage: boss skills dir [--project <name|path>] [--json]"
  case "$action" in
    dir) ;;
    *) usage_error "unknown skills action: $action" ;;
  esac
  ensure_config

  local project=""
  if [ -n "$project_name" ]; then
    project="$(resolve_project "$project_name")" || exit 1
  else
    project="$(find_openspec_root "$PWD" || true)"
  fi

  local json
  json="$(skills_dirs_json "$project")"
  if [ "$want_json" -eq 1 ]; then
    printf '%s\n' "$json"
    return 0
  fi
  printf 'project skills (write here for this project):\n'
  if [ -n "$project" ]; then
    printf '%s' "$json" | jq -r '.project_skills[] | "  \(.dir)  [\(.tool)]"'
  else
    printf '  (no project resolved; pass --project <name|path>)\n'
  fi
  printf 'global skills (write here for the machine):\n'
  printf '%s' "$json" | jq -r '.global_skills[] | "  \(.dir)  [\(.tool)]"'
}

# ----------------------------------------------------------------- mission ---

# missions_dir <project> -- directory of the mission docs: '[missions] dir'
# relative to the project root (default openspec/missions); an absolute or ~
# path is used as is. A leading ~ is expanded.
