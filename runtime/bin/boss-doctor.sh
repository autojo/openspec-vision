#!/usr/bin/env bash
# boss-doctor -- part of the boss runtime, sourced by bin/boss after boss-lib.sh.
# Contains only function definitions; nothing runs when this file is sourced.

doctor_check_json() {
  jq -nc --arg id "$1" --arg s "$2" --arg h "$3" \
    '{id: $id, status: $s, hint: (if $h == "" then null else $h end)}'
}

# doctor_add <id> <status> <hint> -- append one check to $DOCTOR_TMP.
doctor_add() {
  doctor_check_json "$1" "$2" "$3" >>"${DOCTOR_TMP:-/dev/null}"
}

# doctor_register_project <project> <name> -- add '[projects] name = "path"'
# to $BOSS_CONFIG when the project is not registered yet. Additive and safe;
# returns 0 when already present or written, 1 when it cannot (name taken).
doctor_register_project() {
  local project="$1" name="$2" cfg tmp
  is_project_registered "$project" && return 0
  cfg="$(config_json 2>/dev/null || true)"
  if printf '%s' "$cfg" | jq -e --arg n "$name" '.projects // {} | has($n)' >/dev/null 2>&1; then
    return 1
  fi
  [ -f "$BOSS_CONFIG" ] || return 1
  tmp="$(mktemp "${BOSS_CONFIG}.XXXXXX" 2>/dev/null)" || return 1
  if awk -v name="$name" -v path="$project" '
      BEGIN { in_projects = 0; inserted = 0 }
      /^\[projects\][[:space:]]*$/ { in_projects = 1; print; printf "%s = \"%s\"\n", name, path; inserted = 1; next }
      /^\[/ { if (in_projects) in_projects = 0 }
      { print }
      END { if (!inserted) printf "\n[projects]\n%s = \"%s\"\n", name, path }
    ' "$BOSS_CONFIG" >"$tmp"; then
    mv "$tmp" "$BOSS_CONFIG" || { rm -f "$tmp"; return 1; }
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# doctor_state_process_owner_live <state-file> -- an open apply state still
# owns its processes (parked/kept/detached/merged states are finished owners).
doctor_state_process_owner_live() {
  jq -e '
    (.parked // false) != true
    and (.kept // false) != true
    and (.last_state // "") != "detached"
    and (.last_state // "") != "finished"
    and (.merge_state // "none") != "done"
  ' "$1" >/dev/null 2>&1
}

# doctor_state_session_owner_live <state-file> -- a state whose recorded
# session is still live (parked keeps its resumable session; finished/detached
# states do not).
doctor_state_session_owner_live() {
  jq -e '
    (.last_state // "") != "detached"
    and (.last_state // "") != "finished"
    and (.merge_state // "none") != "done"
  ' "$1" >/dev/null 2>&1
}

# doctor_path_in_refs <path> <refs-file> -- 0 when the canonical path appears
# in the newline-separated canonical reference file.
doctor_path_in_refs() {
  local path="$1" refs="$2" canon line
  canon="$(canonical_path "$path")"
  [ -f "$refs" ] || return 1
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    if [ "$line" = "$path" ] || [ "$line" = "$canon" ] \
       || [ "$(canonical_path "$line")" = "$canon" ]; then
      return 0
    fi
  done < "$refs"
  return 1
}

# doctor_orphan_backup_name <change> -- unique park/<change>-reaped-<ts> name.
doctor_orphan_backup_name() {
  local change="$1" base ts n=1 candidate
  ts="${BOSS_DOCTOR_BACKUP_TS:-$(date +%Y%m%dT%H%M%S)}"
  base="park/$(normalize_name "$change")-reaped-$ts"
  candidate="$base"
  while git show-ref --verify --quiet "refs/heads/$candidate" 2>/dev/null; do
    n=$((n + 1))
    candidate="$base-$n"
  done
  printf '%s\n' "$candidate"
}

# doctor_backup_orphan_work <project> <worktree> <branch> <change> -- create a
# park/<change>-reaped-<ts> backup branch at the branch head, committing dirty
# or untracked work onto it first. Prints the backup branch name; returns 1
# without removing anything when preservation fails.
doctor_backup_orphan_work() {
  local project="$1" worktree="$2" branch="$3" change="$4"
  local head commit tree backup dirty tree_commit
  head="$(git -C "$project" rev-parse --verify --quiet "refs/heads/$branch" 2>/dev/null || true)"
  [ -n "$head" ] || return 1
  commit="$head"
  dirty="$(git -C "$worktree" status --porcelain 2>/dev/null || true)"
  if [ -n "$dirty" ]; then
    git -C "$worktree" add -A >/dev/null 2>&1 || return 1
    tree="$(git -C "$worktree" write-tree 2>/dev/null || true)"
    [ -n "$tree" ] || return 1
    tree_commit="$(GIT_AUTHOR_NAME=boss GIT_AUTHOR_EMAIL=boss@localhost \
      GIT_COMMITTER_NAME=boss GIT_COMMITTER_EMAIL=boss@localhost \
      git -C "$worktree" commit-tree "$tree" -p HEAD -m "boss doctor --fix backup of dirty orphan worktree $change" 2>/dev/null || true)"
    [ -n "$tree_commit" ] || return 1
    commit="$tree_commit"
  fi
  backup="$(doctor_orphan_backup_name "$change")"
  git -C "$project" branch "$backup" "$commit" >/dev/null 2>&1 || return 1
  [ "$(git -C "$project" rev-parse --verify --quiet "refs/heads/$backup" 2>/dev/null || true)" = "$commit" ] || return 1
  printf '%s\n' "$backup"
}

# doctor_retry_cleanup_state <state-file> <project> -- retry a cleanup
# incomplete apply state idempotently. Prints JSON {ok, ...}.
doctor_retry_cleanup_state() {
  local f="$1" project="$2" change worktree branch workspace mode backup change_norm
  local cleanup_prev branch_head backup_ok=1 remove_json remove_rc=0 sess_json sess_rc=0
  change="$(jq -r '.change // empty' "$f" 2>/dev/null || true)"
  worktree="$(jq -r '.worktree // empty' "$f" 2>/dev/null || true)"
  branch="$(jq -r '.branch // empty' "$f" 2>/dev/null || true)"
  workspace="$(jq -r '.worktree_workspace // empty' "$f" 2>/dev/null || true)"
  mode="$(jq -r '.cleanup.mode // "finish"' "$f" 2>/dev/null || true)"
  cleanup_prev="$(jq -r '.cleanup.backup_branch // empty' "$f" 2>/dev/null || true)"
  if ! boss_stop_apply_owned "$f" finish; then
    local stop_json="${BOSS_STOP_RESULT_JSON:-}"
    [ -n "$stop_json" ] || stop_json='{}'
    state_mark_cleanup_incomplete "$f" "$mode" "owned processes survived cleanup retry stop" \
      "$stop_json" "$cleanup_prev"
    jq -nc --argjson s "$stop_json" '{ok:false, error:"processes_remaining", residuals:$s}'
    return 1
  fi
  if [ "$mode" = "discard" ]; then
    branch_head="$(git -C "$project" rev-parse --verify --quiet "refs/heads/$branch" 2>/dev/null || true)"
    if [ -n "$branch_head" ]; then
      if [ -n "$cleanup_prev" ] \
         && [ "$(git -C "$project" rev-parse --verify --quiet "refs/heads/$cleanup_prev" 2>/dev/null || true)" = "$branch_head" ]; then
        backup="$cleanup_prev"
      else
        change_norm="$(normalize_name "$change")"
        backup="$(doctor_orphan_backup_name "$change_norm")"
        if ! git -C "$project" branch "$backup" "$branch_head" >/dev/null 2>&1 \
           || [ "$(git -C "$project" rev-parse --verify --quiet "refs/heads/$backup" 2>/dev/null || true)" != "$branch_head" ]; then
          backup_ok=0
        fi
      fi
      if [ "$backup_ok" -ne 1 ]; then
        jq -nc '{ok:false, error:"backup_failed"}'
        return 1
      fi
    fi
  fi
  sess_json="$(opencode_apply_sessions_cleanup "$f")" || sess_rc=$?
  if [ "$sess_rc" -ne 0 ] || [ "$(printf '%s' "$sess_json" | jq -r '.ok // false' 2>/dev/null || printf false)" != "true" ]; then
    state_mark_cleanup_incomplete "$f" "$mode" "session cleanup failed during doctor retry" \
      "$(printf '%s' "$sess_json" | jq -c '{sessions: .}' 2>/dev/null || printf '{}')" "$cleanup_prev"
    jq -nc --argjson s "$sess_json" '{ok:false, error:"session_cleanup_failed", sessions:$s}'
    return 1
  fi
  if [ -n "$worktree" ] || [ -n "$branch" ]; then
    remove_json="$(boss_worktree_remove_verified "$project" "$worktree" "$branch" "$workspace" "$f")" || remove_rc=$?
    if [ "$remove_rc" -ne 0 ] \
       || [ "$(printf '%s' "$remove_json" | jq -r '.worktree_removed == true and .branch_removed == true' 2>/dev/null || printf false)" != "true" ]; then
      state_mark_cleanup_incomplete "$f" "$mode" "doctor cleanup retry incomplete" "$remove_json" "${backup:-$cleanup_prev}"
      jq -nc --argjson r "$remove_json" '{ok:false, error:"removal_incomplete", residuals:$r}'
      return 1
    fi
  fi
  rm -f "$f"
  inbox_remove "$project" "$change"
  if [ -n "$worktree" ]; then rmdir "$(dirname "$worktree")" 2>/dev/null || true; fi
  jq -nc --arg change "$change" --arg backup "${backup:-$cleanup_prev}" \
    '{ok:true, change:$change, backup_branch:(if $backup == "" then null else $backup end)}'
}

# doctor_cleanup_orphan_worktree <project> <worktree> -- back up unmerged or
# dirty work, then verified-remove an orphan boss worktree and branch. Prints
# JSON {ok, backup_branch, detail}.
doctor_cleanup_orphan_worktree() {
  local project="$1" worktree="$2" branch branch_line ws backup remove_json remove_rc=0
  local change common wt_common
  if ! boss_worktree_canonical_ok "$project" "$worktree" ""; then
    jq -nc '{ok:false, detail:"path is not a canonical boss worktree for this project"}'
    return 1
  fi
  branch="$(git -C "$worktree" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  if [ -z "$branch" ] || [ "$branch" = "HEAD" ]; then
    branch_line="$(git -C "$project" worktree list --porcelain 2>/dev/null | awk -v p="$worktree" '
      $0 == "worktree " p { found=1; next }
      found && /^branch / { sub(/^branch /, ""); print; exit }
      found && /^$/ { exit }' || true)"
    branch="${branch_line#refs/heads/}"
  fi
  case "$branch" in
    boss/*) ;;
    *) jq -nc --arg b "$branch" '{ok:false, detail:("branch is not boss/<change>: " + $b)}'; return 1 ;;
  esac
  change="${branch#boss/}"
  if ! boss_worktree_canonical_ok "$project" "$worktree" "$branch"; then
    jq -nc '{ok:false, detail:"branch does not match the canonical worktree path"}'
    return 1
  fi
  common="$(boss_git_common_dir "$project" 2>/dev/null || true)"
  wt_common="$(git -C "$worktree" rev-parse --git-common-dir 2>/dev/null || true)"
  case "$wt_common" in
    /*) wt_common="$(canonical_path "$wt_common")" ;;
    *) wt_common="$(canonical_path "$worktree/$wt_common")" ;;
  esac
  if [ -z "$common" ] || [ "$wt_common" != "$common" ]; then
    jq -nc '{ok:false, detail:"git common dir does not match the project"}'
    return 1
  fi
  # Stop processes working inside the orphan worktree first.
  local reap_out survivors
  reap_out="$(boss_process_reap_raw --worktree "$worktree" --grace "${BOSS_REAP_GRACE_S:-2}")"
  survivors="$(printf '%s' "$reap_out" | jq -r '.survivors // [] | length' 2>/dev/null || printf 1)"
  if [ "$survivors" != "0" ]; then
    jq -nc --argjson r "$reap_out" '{ok:false, detail:"processes survived in orphan worktree", process_residuals:$r}'
    return 1
  fi
  if ! backup="$(doctor_backup_orphan_work "$project" "$worktree" "$branch" "$change")"; then
    jq -nc '{ok:false, detail:"backup of orphan worktree work failed; kept in place"}'
    return 1
  fi
  ws="$(herdr_worktree_list "$project" | jq -r --arg p "$worktree" \
    'map(select((.path // "") == $p)) | .[0].workspace_id // empty' 2>/dev/null || true)"
  remove_json="$(boss_worktree_remove_verified "$project" "$worktree" "$branch" "$ws" "")" || remove_rc=$?
  if [ "$remove_rc" -eq 0 ] \
     && [ "$(printf '%s' "$remove_json" | jq -r '.worktree_removed == true and .branch_removed == true' 2>/dev/null || printf false)" = "true" ]; then
    jq -nc --arg backup "$backup" --arg change "$change" \
      '{ok:true, backup_branch:$backup, change:$change}'
    return 0
  fi
  jq -nc --argjson r "$remove_json" --arg backup "$backup" \
    '{ok:false, detail:($r.detail // "removal failed"), backup_branch:$backup, residuals:$r}'
  return 1
}

# doctor_cleanup_orphan_branch <project> <branch> -- verify boss/<change>
# naming, back up the branch as park/<change>-reaped-<ts>, delete and verify.
# Prints JSON {ok, backup_branch, change, detail}.
doctor_cleanup_orphan_branch() {
  local project="$1" branch="$2" change head backup out
  case "$branch" in
    refs/heads/boss/*) branch="${branch#refs/heads/}"; change="${branch#boss/}" ;;
    boss/*) change="${branch#boss/}" ;;
    *) jq -nc '{ok:false, detail:"branch is not boss/<change>"}'; return 1 ;;
  esac
  [ -n "$change" ] || { jq -nc '{ok:false, detail:"empty branch change"}'; return 1; }
  head="$(git -C "$project" rev-parse --verify --quiet "refs/heads/$branch" 2>/dev/null || true)"
  [ -n "$head" ] || { jq -nc '{ok:false, detail:"branch is gone"}'; return 1; }
  backup="$(doctor_orphan_backup_name "$change")"
  if ! git -C "$project" branch "$backup" "$head" >/dev/null 2>&1 \
     || [ "$(git -C "$project" rev-parse --verify --quiet "refs/heads/$backup" 2>/dev/null || true)" != "$head" ]; then
    jq -nc '{ok:false, detail:"backup branch could not be created"}'
    return 1
  fi
  out="$(git -C "$project" branch -D "$branch" 2>&1)"
  if git -C "$project" rev-parse --verify --quiet "refs/heads/$branch" >/dev/null 2>&1; then
    jq -nc --arg b "$backup" --arg d "$out" '{ok:false, detail:$d, backup_branch:$b}'
    return 1
  fi
  jq -nc --arg backup "$backup" --arg change "$change" '{ok:true, backup_branch:$backup, change:$change}'
}

# doctor_check_worktrees <project> <have-herdr> <fix> -- the worktree checks of
# one project: whether dispatch can create a worktree at all, which worktree
# applies are open, and which worktrees under BOSS_WORKTREES_DIR have no state.
# Split out of cmd_doctor so the command stays navigable.
doctor_check_worktrees() {
  local project="$1" have_herdr="$2" fix="$3"
  # Worktree support and the state of every worktree apply of this project.
  local wt_support=ok wt_support_hint=""
  if ! git -C "$project" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    wt_support=warn
    wt_support_hint="$project is not a git repository; worktree dispatch is unavailable"
  elif ! git -C "$project" worktree list >/dev/null 2>&1; then
    wt_support=warn
    wt_support_hint="git worktree is unavailable in $project"
  elif [ "$have_herdr" -ne 1 ]; then
    wt_support=warn
    wt_support_hint="cannot check 'herdr worktree list' without herdr"
  elif ! herdr worktree list --cwd "$project" >/dev/null 2>&1; then
    wt_support=warn
    wt_support_hint="'herdr worktree list' failed in $project; update Herdr for native worktree support"
  fi
  doctor_add worktree_support "$wt_support" "$wt_support_hint"

  local wt_project_hash wt_warn="" wt_orphans="" wt_removed="" wt_states="" wt_tabs="" wt_count=0
  local wt_f wt_ch wt_path wt_ms wt_merged wt_kept wt_branch wt_tab wt_ws
  wt_project_hash="$(sha1_hex "$project")"
  if [ -d "$BOSS_APPLIES_DIR" ]; then
    for wt_f in "$BOSS_APPLIES_DIR"/*.json; do
      [ -f "$wt_f" ] || continue
      [ "$(jq -r '.project // empty' "$wt_f" 2>/dev/null || true)" = "$project" ] || continue
      wt_path="$(jq -r '.worktree // empty' "$wt_f" 2>/dev/null || true)"
      [ -n "$wt_path" ] || continue
      wt_count=$((wt_count + 1))
      wt_ch="$(jq -r '.change // empty' "$wt_f" 2>/dev/null || true)"
      wt_ms="$(jq -r '.merge_state // "none"' "$wt_f" 2>/dev/null || true)"
      wt_merged="$(jq -r '.merged // false' "$wt_f" 2>/dev/null || true)"
      wt_kept="$(jq -r '.kept // false' "$wt_f" 2>/dev/null || true)"
      wt_branch="$(jq -r '.branch // empty' "$wt_f" 2>/dev/null || true)"
      wt_ws="$(jq -r '.worktree_workspace // empty' "$wt_f" 2>/dev/null || true)"
      if [ ! -d "$wt_path" ]; then
        local wt_branch_missing=0 wt_close wt_socket wt_waiter
        if [ -z "$wt_branch" ] \
           || ! git -C "$project" rev-parse --verify --quiet "$wt_branch" >/dev/null 2>&1; then
          wt_branch_missing=1
        fi
        if [ "$fix" -eq 1 ] && [ -n "$wt_branch" ] && [ "$wt_branch_missing" -eq 1 ]; then
          # Neither the worktree nor its branch exists: nothing can be merged or
          # restored. Stop/reap the owned tree and clean recorded sessions
          # before deleting the stale state.
          local stale_stop_ok=1 stale_sess_json stale_sess_rc=0 stale_clean=1
          local stale_mode stale_err="" stale_res='{}' stale_backup
          wt_tab="$(jq -r '.tab_id // empty' "$wt_f" 2>/dev/null || true)"
          wt_socket="$(jq -r '.acp.control_socket // empty' "$wt_f" 2>/dev/null || true)"
          wt_waiter="$(jq -r '.waiter_pid // empty' "$wt_f" 2>/dev/null || true)"
          stale_mode="$(jq -r '.cleanup.mode // "finish"' "$wt_f" 2>/dev/null || true)"
          [ -n "$stale_mode" ] || stale_mode="finish"
          stale_backup="$(jq -r '.cleanup.backup_branch // empty' "$wt_f" 2>/dev/null || true)"
          if ! boss_stop_apply_owned "$wt_f" finish; then
            stale_stop_ok=0
            stale_err="doctor stale cleanup: owned processes remain"
            stale_res="${BOSS_STOP_RESULT_JSON:-}"
            [ -n "$stale_res" ] || stale_res='{}'
          fi
          if [ "$stale_stop_ok" -eq 1 ]; then
            stale_sess_json="$(opencode_apply_sessions_cleanup "$wt_f")" || stale_sess_rc=$?
            if [ "$stale_sess_rc" -ne 0 ] || [ "$(printf '%s' "$stale_sess_json" | jq -r '.ok // false' 2>/dev/null || printf false)" != "true" ]; then
              stale_clean=0
              stale_err="doctor stale cleanup: session cleanup failed"
              stale_res="$(printf '%s' "$stale_sess_json" | jq -c '{sessions: .}' 2>/dev/null || printf '{}')"
            fi
          fi
          if [ "$stale_stop_ok" -eq 1 ] && [ "$stale_clean" -eq 1 ]; then
            wt_close="$(herdr_close_apply_tabs "$wt_path" "$wt_ch" "$wt_ws" "" "$wt_tab")"
            [ -n "$wt_close" ] && wt_tabs="$wt_tabs $wt_ch:$(printf '%s' "$wt_close" | paste -sd ',' -)"
            [ -n "$wt_socket" ] && rm -f "$wt_socket" 2>/dev/null || true
            kill_waiter "$wt_waiter" >/dev/null 2>&1 || true
            rm -f "$wt_f"
            inbox_remove "$project" "$wt_ch"
            rmdir "$(dirname "$wt_path")" 2>/dev/null || true
            wt_states="$wt_states $wt_ch"
            log "doctor --fix: removed stale apply state for $wt_ch (worktree and branch $wt_branch are gone)"
          else
            state_mark_cleanup_incomplete "$wt_f" "$stale_mode" \
              "${stale_err:-doctor stale cleanup incomplete}" "$stale_res" "$stale_backup"
            wt_warn="$wt_warn $wt_ch:stale state kept (processes or sessions could not be cleaned)"
          fi
          continue
        fi
        wt_warn="$wt_warn $wt_ch:path missing ($wt_path)"
        continue
      fi
      case "$wt_ms" in
        conflict|test_failed|test_timeout) wt_warn="$wt_warn $wt_ch:merge_state=$wt_ms" ;;
      esac
      if [ -d "$wt_path/openspec/changes/$wt_ch" ]; then
        local wt_plan_dirty
        wt_plan_dirty="$(git -C "$wt_path" status --porcelain -- "openspec/changes/$wt_ch" 2>/dev/null || true)"
        [ -n "$wt_plan_dirty" ] && wt_warn="$wt_warn $wt_ch:change dir not committed in the worktree"
      fi
      if [ "$fix" -eq 1 ] && [ "$wt_merged" = "true" ]; then
        if [ "$wt_kept" = "true" ] || [ "$wt_ms" = "done" ]; then
          local wt_base_ws wt_closed wt_stop_ok=1 wt_sess_json wt_sess_rc=0 wt_sess_ok=1 wt_remove_json wt_remove_rc=0
          local wt_cleanup_err="" wt_cleanup_res='{}'
          wt_tab="$(jq -r '.tab_id // empty' "$wt_f" 2>/dev/null || true)"
          wt_base_ws="$(herdr_workspace_for_path "$project")"
          [ -n "$wt_base_ws" ] || wt_base_ws="$(jq -r '.boss_workspace // empty' "$wt_f" 2>/dev/null || true)"
          if ! boss_stop_apply_owned "$wt_f" finish; then
            wt_stop_ok=0
            wt_cleanup_err="doctor merged cleanup: owned processes remain"
            wt_cleanup_res="${BOSS_STOP_RESULT_JSON:-}"
            [ -n "$wt_cleanup_res" ] || wt_cleanup_res='{}'
          fi
          if [ "$wt_stop_ok" -eq 1 ]; then
            wt_sess_json="$(opencode_apply_sessions_cleanup "$wt_f")" || wt_sess_rc=$?
            if [ "$wt_sess_rc" -ne 0 ] || [ "$(printf '%s' "$wt_sess_json" | jq -r '.ok // false' 2>/dev/null || printf false)" != "true" ]; then
              wt_sess_ok=0
              wt_cleanup_err="doctor merged cleanup: session cleanup failed"
              wt_cleanup_res="$(printf '%s' "$wt_sess_json" | jq -c '{sessions: .}' 2>/dev/null || printf '{}')"
            fi
          fi
          if [ "$wt_stop_ok" -eq 1 ] && [ "$wt_sess_ok" -eq 1 ]; then
            wt_remove_json="$(boss_worktree_remove_verified "$project" "$wt_path" "$wt_branch" "$wt_ws" "$wt_f")" || wt_remove_rc=$?
            if [ "$wt_remove_rc" -eq 0 ] \
               && [ "$(printf '%s' "$wt_remove_json" | jq -r '.worktree_removed == true and .branch_removed == true' 2>/dev/null || printf false)" = "true" ]; then
              wt_closed="$(herdr_close_apply_tabs "$wt_path" "$wt_ch" "$wt_ws" "$wt_base_ws" "$wt_tab")"
              if [ -n "$wt_tab" ] && [ "$wt_tab" != "null" ] \
                 && ! printf '%s\n' "$wt_closed" | grep -Fxq "$wt_tab"; then
                herdr tab close "$wt_tab" >/dev/null 2>&1 || true
              fi
              if [ -n "$wt_closed" ]; then
                wt_tabs="$wt_tabs $wt_ch:$(printf '%s' "$wt_closed" | paste -sd ',' -)"
                log "doctor --fix: closed apply tab(s) $(printf '%s' "$wt_closed" | paste -sd ', ' -) for $wt_ch"
              fi
              kill_waiter "$(jq -r '.waiter_pid // empty' "$wt_f" 2>/dev/null || true)" >/dev/null 2>&1 || true
              rm -f "$wt_f"
              inbox_remove "$project" "$wt_ch"
              wt_removed="$wt_removed $wt_ch"
              log "doctor --fix: removed merged worktree $wt_path for $wt_ch"
            else
              local wt_fail_res
              wt_fail_res="${wt_remove_json:-}"
              [ -n "$wt_fail_res" ] || wt_fail_res='{}'
              state_mark_cleanup_incomplete "$wt_f" "finish" "doctor merged cleanup failed" "$wt_fail_res"
              wt_warn="$wt_warn $wt_ch:merged cleanup incomplete"
            fi
          else
            state_mark_cleanup_incomplete "$wt_f" "finish" \
              "${wt_cleanup_err:-doctor merged cleanup incomplete}" "$wt_cleanup_res"
            wt_warn="$wt_warn $wt_ch:merged cleanup skipped (processes or sessions could not be cleaned)"
          fi
        fi
      fi
    done
  fi

  if [ -d "$BOSS_WORKTREES_DIR/$wt_project_hash" ]; then
    local wt_dir wt_name wt_state
    for wt_dir in "$BOSS_WORKTREES_DIR/$wt_project_hash"/*; do
      [ -d "$wt_dir" ] || continue
      wt_name="$(basename "$wt_dir")"
      wt_state="$BOSS_APPLIES_DIR/$wt_project_hash-$wt_name.json"
      if [ ! -f "$wt_state" ]; then
        wt_orphans="$wt_orphans $wt_dir"
      fi
    done
  fi

  if [ -z "$wt_warn" ]; then
    local wt_hint=""
    [ -n "$wt_removed" ] && wt_hint="removed merged worktrees:$wt_removed"
    [ -n "$wt_states" ] && wt_hint="${wt_hint:+$wt_hint; }removed stale apply states:$wt_states"
    [ -n "$wt_tabs" ] && wt_hint="${wt_hint:+$wt_hint; }closed apply tabs:$wt_tabs"
    doctor_add worktree_state ok "$wt_hint"
  else
    local wt_hint="worktree states need attention:$wt_warn; run 'boss review' and 'boss finish', or 'boss doctor --fix' for merged kept worktrees"
    [ -n "$wt_removed" ] && wt_hint="$wt_hint; removed merged worktrees:$wt_removed"
    [ -n "$wt_states" ] && wt_hint="$wt_hint; removed stale apply states:$wt_states"
    [ -n "$wt_tabs" ] && wt_hint="$wt_hint; closed apply tabs:$wt_tabs"
    doctor_add worktree_state warn "$wt_hint"
  fi
  if [ -z "$wt_orphans" ]; then
    doctor_add worktree_orphans ok ""
  else
    doctor_add worktree_orphans warn "worktrees under $BOSS_WORKTREES_DIR have no apply state:$wt_orphans; inspect them before removing anything"
  fi

  if [ "$wt_count" -gt 0 ] || [ -n "$wt_orphans" ]; then
    local wt_base_paths wt_base_hint=""
    wt_base_paths="$(git_dirty_paths "$project" code)"
    [ -n "$wt_base_paths" ] && wt_base_hint="dirty base outside openspec/: $(printf '%s' "$wt_base_paths" | paste -sd ', ' -)"
    local wt_plan_paths
    wt_plan_paths="$(git_dirty_paths "$project" plan)"
    if [ -n "$wt_plan_paths" ]; then
      wt_base_hint="${wt_base_hint:+$wt_base_hint; }plan paths not committed: $(printf '%s' "$wt_plan_paths" | paste -sd ', ' -)"
    fi
    if [ -n "$wt_base_hint" ]; then
      doctor_add worktree_base warn "$wt_base_hint"
    else
      doctor_add worktree_base ok ""
    fi
  fi

  if is_project_registered "$project"; then
    doctor_add project_registry ok ""
  elif [ "$fix" -eq 1 ] && doctor_register_project "$project" "$(basename "$project")"; then
    log "doctor --fix: registered '$project' as '$(basename "$project")'"
    doctor_add project_registry ok ""
  else
    doctor_add project_registry warn "add '$project' under [projects] in $BOSS_CONFIG"
  fi

}

# doctor_check_acp_runners <project> <config-json> -- validate every configured
# ACP runner: the command must exist, the ACP handshake must succeed, and the
# configured model and mode must be offered. No check is added when no ACP
# runner is configured. The probe is the same boss_acp.py that the supervisor
# uses, so a passing doctor run exercises the real handshake.
doctor_check_acp_runners() {
  local project="$1" cfg="$2" name command binary model effort mode script out rc status hint errfile
  local runner_json isolated policy policy_status policy_hint boundary session_left
  script="$(boss_acp_py)"
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    command="$(printf '%s' "$cfg" | jq -r --arg n "$name" '.runners[$n].command // empty')"
    model="$(printf '%s' "$cfg" | jq -r --arg n "$name" '.runners[$n].model // empty')"
    effort="$(printf '%s' "$cfg" | jq -r --arg n "$name" '.runners[$n].effort // empty')"
    mode="$(printf '%s' "$cfg" | jq -r --arg n "$name" '.runners[$n].mode // ""')"
    runner_json="$(printf '%s' "$cfg" | jq -c --arg n "$name" '.runners[$n] + {name: $n}')"
    if [ -z "$command" ]; then
      doctor_add "acp_runner:$name" fail "runner '$name' uses start = \"acp\" but has no command; set command = \"opencode\""
      continue
    fi
    binary="${command%% *}"
    if ! command -v "$binary" >/dev/null 2>&1; then
      doctor_add "acp_runner:$name" fail "the ACP command '$binary' for runner '$name' is not on PATH"
      continue
    fi
    if [ -z "$script" ]; then
      doctor_add "acp_runner:$name" fail "the ACP supervisor library boss_acp.py is missing; reinstall the runtime"
      continue
    fi
    # No per-apply profile exists any more: an OpenCode ACP runner uses the
    # user's global OpenCode configuration and must not set isolate = true.
    isolated="$(runner_is_isolated "$runner_json")"
    if [ "$isolated" = "true" ]; then
      doctor_add "acp_runner:$name" fail "runner '$name' sets isolate = true; an OpenCode ACP runner uses the global OpenCode configuration, set isolate = false"
      continue
    fi
    errfile="$(mktemp "${TMPDIR:-/tmp}/boss-acp-probe.XXXXXX")"
    out="$(cd "$project" && run_with_deadline 300 python3 "$script" --probe "$command" --cwd "$project" \
      --timeout 120 ${model:+--model "$model"} ${effort:+--effort "$effort"} ${mode:+--mode "$mode"} 2>"$errfile")"
    rc=$?
    if ! printf '%s' "$out" | jq -e '.status' >/dev/null 2>&1; then
      hint="$(tail -n 1 "$errfile" 2>/dev/null | cut -c1-400)"
      [ -n "$hint" ] || hint="$(printf '%s' "$out" | tail -n 1 | cut -c1-400)"
      rm -f "$errfile"
      doctor_add "acp_runner:$name" fail "the ACP handshake for runner '$name' failed (exit $rc): ${hint:-no output}"
      continue
    fi
    status="$(printf '%s' "$out" | jq -r '.status')"
    hint="$(printf '%s' "$out" | jq -r '.message // empty')"
    session_left="$(printf '%s' "$out" | jq -r '.session_left // false')"
    rm -f "$errfile"
    if [ "$status" = "ok" ]; then
      doctor_add "acp_runner:$name" ok "$(printf '%s' "$out" | jq -r '"command \(.command), protocol \(.protocol // "?"), model \(.models | join(", ")), effort \(.efforts | join(", ")), mode \(.modes | join(", "))"')"
    else
      doctor_add "acp_runner:$name" fail "runner '$name': ${hint:-ACP probe failed}"
      continue
    fi
    if [ "$session_left" = "true" ]; then
      doctor_add "acp_probe_session:$name" warn "runner '$name' is non-isolated; the probe closed its session but could not delete it from OpenCode's session store"
    else
      doctor_add "acp_probe_session:$name" ok "the probe sent no prompt and closed its session"
    fi

    # The effective OpenCode permission configuration is the real boundary.
    # OpenCode's ACP policy only sees the requests OpenCode actually sends, so
    # a broad allow is reported as a boundary, not as ACP enforcement.
    policy="$(policy_check "$runner_json" "$project")"
    policy_status="$(printf '%s' "$policy" | jq -r '.status // "unavailable"')"
    policy_hint="$(printf '%s' "$policy" | jq -r '.hint // ""')"
    boundary="$(printf '%s' "$policy" | jq -r '[(.source // ""), (.boundary // "")] | map(select(length > 0)) | join(", ")')"
    case "$policy_status" in
      weakened)
        doctor_add "acp_policy:$name" warn "OpenCode permissions: $boundary; $policy_hint"
        ;;
      enforced|verified)
        doctor_add "acp_policy:$name" ok "OpenCode permissions: $boundary; $policy_hint"
        ;;
      *)
        doctor_add "acp_policy:$name" warn "OpenCode permissions: $boundary; $policy_hint"
        ;;
    esac
  done < <(printf '%s' "$cfg" | jq -r '(.runners // {}) | to_entries[] | select((.value.start // "herdr") == "acp") | .key' 2>/dev/null || true)
}

# runner_uses_claude_bypass <runner-json> -- 0 when a native claude runner uses
# bypassPermissions in its start args or inherited the role-tab default (an
# absent permission_mode defaults to bypassPermissions).
runner_uses_claude_bypass() {
  local runner="$1"
  [ "$(printf '%s' "$runner" | jq -r '.kind // empty' 2>/dev/null)" = "claude" ] || return 1
  [ "$(runner_start_of "$runner")" != "acp" ] || return 1
  printf '%s' "$runner" | jq -e '
    ((.permission_mode // "bypassPermissions") == "bypassPermissions")
    or ((.args // []) | if type == "array" then
          any(.[]; . == "bypassPermissions" or . == "--permission-mode=bypassPermissions")
        else false end)' >/dev/null 2>&1
}

# doctor_check_claude_runners <project> <config-json> -- read-only warning for
# every native claude runner with bypassPermissions: the bypass warning setting
# in ~/.claude/settings.json and trust of the project and worktree roots in
# ~/.claude.json. It never edits or creates either file.
doctor_check_claude_runners() {
  local project="$1" cfg="$2" name runner_json
  local settings_file="$HOME/.claude/settings.json" claude_json="$HOME/.claude.json"
  local project_canon hash wbase sf st_project wt wroot root entry
  local seen_roots=" "
  local -a roots=()
  project_canon="$(canonical_path "$project")"
  hash="$(sha1_hex "$project")"
  wbase="$BOSS_WORKTREES_DIR/$hash"
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    runner_json="$(printf '%s' "$cfg" | jq -c --arg n "$name" '.runners[$n] + {name: $n}')"
    runner_uses_claude_bypass "$runner_json" || continue

    if [ -f "$settings_file" ] \
       && jq -e '.skipDangerousModePermissionPrompt == true' "$settings_file" >/dev/null 2>&1; then
      doctor_add "claude_bypass_settings:$name" ok \
        "skipDangerousModePermissionPrompt is true in ~/.claude/settings.json"
    else
      doctor_add "claude_bypass_settings:$name" warn \
        "runner '$name' uses bypassPermissions; set skipDangerousModePermissionPrompt = true in ~/.claude/settings.json (boss doctor changed no file)"
    fi

    roots=()
    seen_roots=" "
    roots+=("$project_canon")
    if [ -d "$BOSS_APPLIES_DIR" ]; then
      for sf in "$BOSS_APPLIES_DIR"/*.json; do
        [ -f "$sf" ] || continue
        st_project="$(jq -r '.project // empty' "$sf" 2>/dev/null || true)"
        [ -n "$st_project" ] || continue
        [ "$(canonical_path "$st_project")" = "$project_canon" ] || continue
        wt="$(jq -r '.worktree // empty' "$sf" 2>/dev/null || true)"
        [ -n "$wt" ] && [ "$wt" != "null" ] && roots+=("$(canonical_path "$wt")")
      done
    fi
    if [ -d "$wbase" ]; then
      for wroot in "$wbase"/*; do
        [ -d "$wroot" ] || continue
        roots+=("$(canonical_path "$wroot")")
      done
    fi
    for root in "${roots[@]}"; do
      [ -n "$root" ] || continue
      case "$seen_roots" in *" $root "*) continue ;; esac
      seen_roots="$seen_roots$root "
      if [ -f "$claude_json" ] \
         && jq -e --arg p "$root" '.projects[$p].hasTrustDialogAccepted == true' "$claude_json" >/dev/null 2>&1; then
        doctor_add "claude_trust:$name:$root" ok \
          "projects[\"$root\"].hasTrustDialogAccepted is true in ~/.claude.json"
      else
        doctor_add "claude_trust:$name:$root" warn \
          "runner '$name' uses bypassPermissions; trust root '$root' in ~/.claude.json by setting projects[\"$root\"].hasTrustDialogAccepted = true (boss doctor changed no file)"
      fi
    done
  done < <(printf '%s' "$cfg" | jq -r '(.runners // {}) | keys[]' 2>/dev/null || true)
}

# doctor_check_codex_runners <project> <config-json> <have-herdr> -- read-only
# Codex checks for every configured native codex runner: the CLI on PATH, the
# Herdr codex integration current/unknown, and the bypass boundary. It never
# reads or writes ~/.codex/config.toml.
doctor_check_codex_runners() {
  local project="$1" cfg="$2" have_herdr="${3:-0}" name runner_json kind start
  local status_out status_line
  status_out=""
  if [ "$have_herdr" -eq 1 ]; then
    status_out="$(herdr integration status 2>/dev/null || true)"
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    runner_json="$(printf '%s' "$cfg" | jq -c --arg n "$name" '.runners[$n] + {name: $n}')"
    kind="$(printf '%s' "$runner_json" | jq -r '.kind // empty' 2>/dev/null || true)"
    start="$(runner_start_of "$runner_json")"
    [ "$kind" = "codex" ] || continue
    [ "$start" != "acp" ] || continue

    if command -v codex >/dev/null 2>&1; then
      doctor_add "codex_runner:$name" ok "the codex CLI is on PATH"
    else
      doctor_add "codex_runner:$name" fail "put the codex CLI on PATH for runner '$name'"
    fi

    if [ "$have_herdr" -ne 1 ]; then
      doctor_add "codex_integration:$name" warn "cannot check the Herdr codex integration without herdr"
    elif printf '%s\n' "$status_out" | grep -q '^codex: current'; then
      doctor_add "codex_integration:$name" ok "herdr integration status reports codex: current"
    else
      status_line="$(printf '%s\n' "$status_out" | grep '^codex:' | head -n 1 || true)"
      if [ -n "$status_line" ]; then
        doctor_add "codex_integration:$name" fail "the Herdr codex integration is not current ($status_line); run 'herdr integration install codex' and update Herdr if needed (boss doctor changed no file)"
      else
        doctor_add "codex_integration:$name" fail "herdr integration status reports no codex integration (unknown); run 'herdr integration install codex' (boss doctor changed no file)"
      fi
    fi

    if printf '%s' "$runner_json" | jq -e '
        (.args // []) | map(tostring)
        | any(.[]; . == "--dangerously-bypass-approvals-and-sandbox"
            or startswith("--dangerously-bypass-approvals-and-sandbox="))' >/dev/null 2>&1; then
      doctor_add "codex_bypass:$name" ok "runner '$name' sets the explicit Codex bypass flag (--dangerously-bypass-approvals-and-sandbox); Codex has no command-pattern deny list (boss doctor changed no file)"
    elif codex_args_have_bypass_control "$runner_json"; then
      doctor_add "codex_bypass:$name" ok "runner '$name' sets explicit sandbox/approval flags so the default Codex bypass flag is not added; Codex has no command-pattern deny list (boss doctor changed no file)"
    else
      doctor_add "codex_bypass:$name" warn "runner '$name' starts Codex in bypass mode (--dangerously-bypass-approvals-and-sandbox) and has no command-pattern deny list; only the charter bounds the apply (boss doctor changed no file)"
    fi
  done < <(printf '%s' "$cfg" | jq -r '(.runners // {}) | keys[]' 2>/dev/null || true)
}

# doctor_check_model_runners <project> <config-json> -- the model-selection
# preflight: unpinned runners and the open mission changes that use them, a
# missing catalog entry or limit, an invalid or missing trial, a provider that
# is not allowed for the project, and the helper models the agent configures.
doctor_check_model_runners() {
  local project="$1" cfg="$2" policy name runner_json declared entry billing
  local use_map="" mdir mf mparsed pair rname rchange trial
  local providers_json pkey provider vendor missing_provider helper_json
  policy="$(model_policy_json "$cfg" | jq -r '.unpinned')"
  doctor_add model_policy ok "unpinned runners are handled as '$policy'"

  mdir="$(missions_dir "$project" 2>/dev/null || true)"
  if [ -n "$mdir" ] && [ -d "$mdir" ]; then
    for mf in "$mdir"/*.md; do
      [ -f "$mf" ] || continue
      mparsed="$(mission_parse "$mf" 2>/dev/null || true)"
      [ -n "$mparsed" ] || continue
      while IFS= read -r pair; do
        [ -n "$pair" ] || continue
        rchange="${pair%% *}"
        rname="${pair#* }"
        use_map="$use_map$rname	$(basename "$mf" .md):$rchange
"
      done < <(printf '%s' "$mparsed" | jq -r --arg d "$(printf '%s' "$cfg" | jq -r '.default // empty')" '
        .change_specs[]?
        | "\(.name) \(.runner // if $d != "" then $d else "default" end)"' 2>/dev/null)
    done
  fi

  while IFS= read -r name; do
    [ -n "$name" ] || continue
    runner_json="$(printf '%s' "$cfg" | jq -c --arg n "$name" '.runners[$n] + {name: $n}')"
    declared="$(printf '%s' "$runner_json" | jq -r '.model // empty')"
    if ! model_runner_pinned "$runner_json"; then
      local uses
      uses="$(printf '%s' "$use_map" | awk -F '\t' -v n="$name" '$1 == n { print $2 }' | paste -sd ', ' -)"
      [ -n "$uses" ] || uses="(no open mission change uses it)"
      doctor_add "model_runner:$name" warn "runner '$name' is unpinned; the agent's own default model may be used; used by: $uses"
      continue
    fi
    entry="$(model_catalog_entry "$cfg" "$declared")"
    if [ "$entry" = "null" ]; then
      doctor_add "model_runner:$name" warn "runner '$name' names model '$declared' with no [models] entry; provider, billing and cost are unchecked"
      continue
    fi
    billing="$(printf '%s' "$entry" | jq -r '.billing // empty')"
    provider="$(printf '%s' "$entry" | jq -r '.provider // empty')"
    vendor="$(printf '%s' "$entry" | jq -r '.vendor // empty')"
    pkey="$(model_project_key "$cfg" "$project")"
    providers_json="$(printf '%s' "$cfg" | jq -c --arg k "$pkey" '.model_providers[$k] // null')"
    missing_provider=""
    if [ "$providers_json" = "null" ]; then
      missing_provider="$provider"
    else
      local check_provider
      for check_provider in "$provider" "$vendor"; do
        [ -n "$check_provider" ] || continue
        [ "$(printf '%s' "$providers_json" | jq -r --arg p "$check_provider" 'index($p) != null')" = "true" ] \
          || missing_provider="$check_provider"
      done
    fi
    if [ -n "$missing_provider" ]; then
      doctor_add "model_provider:$name" warn "runner '$name' uses provider '$missing_provider', which is not on the list for project '$pkey'"
    else
      doctor_add "model_provider:$name" ok "provider '$provider' is allowed for project '$pkey'"
    fi
    if [ "$billing" = "metered" ]; then
      if [ "$(printf '%s' "$entry" | jq -r '(.limit_usd // null) == null and (.limit_tokens // null) == null')" = "true" ]; then
        doctor_add "model_limit:$name" fail "metered model '$declared' of runner '$name' has no limit_usd or limit_tokens"
      else
        doctor_add "model_limit:$name" ok "metered model '$declared' has a per-apply limit"
      fi
      trial="$(model_trial_status "$runner_json" "$cfg" "$project")"
      case "$(printf '%s' "$trial" | jq -r '.status')" in
        valid) doctor_add "model_trial:$name" ok "a valid trial record exists for '$declared'" ;;
        *) doctor_add "model_trial:$name" warn "no valid trial for metered model '$declared' (runner '$name'); run 'boss model trial $name'" ;;
      esac
    else
      doctor_add "model_limit:$name" ok "model '$declared' is $billing; no spending limit is needed"
    fi
    helper_json="$(model_configured_helpers "$runner_json" "$cfg" "$project")"
    if [ "$(printf '%s' "$helper_json" | jq 'length')" -gt 0 ]; then
      doctor_add "model_helpers:$name" ok "runner '$name' lists helper model(s): $(printf '%s' "$helper_json" | jq -r 'join(", ")')"
    fi
  done < <(printf '%s' "$cfg" | jq -r '(.runners // {}) | keys[]' 2>/dev/null || true)
}

# doctor_check_recovery <project> <fix> -- report stale apply/sidecar
# workspace ids and apply states from an earlier host boot. With --fix the
# workspace ids are healed where a live workspace can be resolved; boot
# recovery itself stays an explicit 'boss recover' action.
doctor_check_recovery() {
  local project="$1" fix="${2:-0}" current_boot f sidecar dir kind
  local ws_heal stale healed old new change old_boot
  local ws_warn="" ws_healed="" boot_warn=""
  current_boot="$(host_boot_id)"
  if [ -d "$BOSS_APPLIES_DIR" ]; then
    for f in "$BOSS_APPLIES_DIR"/*.json; do
      [ -f "$f" ] || continue
      [ "$(jq -r '.project // empty' "$f" 2>/dev/null || true)" = "$project" ] || continue
      change="$(jq -r '.change // empty' "$f" 2>/dev/null || true)"
      ws_heal="$(state_workspace_heal_json "$f" "$fix")"
      stale="$(printf '%s' "$ws_heal" | jq -r '.stale // false' 2>/dev/null || printf false)"
      healed="$(printf '%s' "$ws_heal" | jq -r '.healed // false' 2>/dev/null || printf false)"
      old="$(printf '%s' "$ws_heal" | jq -r '.old_worktree_workspace // .old_workspace_id // empty' 2>/dev/null || true)"
      new="$(printf '%s' "$ws_heal" | jq -r '.worktree_workspace // .workspace_id // empty' 2>/dev/null || true)"
      if [ "$stale" = true ]; then
        if [ "$healed" = true ]; then
          ws_healed="$ws_healed $change:$old->$new"
        else
          ws_warn="$ws_warn $change:workspace $old is gone and no live workspace was found"
        fi
      fi
      old_boot="$(jq -r '.boot_id // empty' "$f" 2>/dev/null || true)"
      if [ -n "$old_boot" ] && [ "$old_boot" != "unknown" ] \
         && [ "$current_boot" != "unknown" ] && [ "$old_boot" != "$current_boot" ]; then
        boot_warn="$boot_warn $change"
      fi
    done
  fi
  for dir in "$BOSS_REVIEWS_DIR" "$BOSS_PLANS_DIR"; do
    [ -d "$dir" ] || continue
    case "$dir" in
      "$BOSS_REVIEWS_DIR") kind="review" ;;
      *) kind="plan" ;;
    esac
    for sidecar in "$dir"/*.json; do
      [ -f "$sidecar" ] || continue
      [ "$(jq -r '.project // empty' "$sidecar" 2>/dev/null || true)" = "$project" ] || continue
      ws_heal="$(sidecar_workspace_heal_json "$sidecar" "$fix")"
      stale="$(printf '%s' "$ws_heal" | jq -r '.stale // false' 2>/dev/null || printf false)"
      healed="$(printf '%s' "$ws_heal" | jq -r '.healed // false' 2>/dev/null || printf false)"
      old="$(printf '%s' "$ws_heal" | jq -r '.old_workspace_id // empty' 2>/dev/null || true)"
      new="$(printf '%s' "$ws_heal" | jq -r '.workspace_id // empty' 2>/dev/null || true)"
      if [ "$stale" = true ]; then
        if [ "$healed" = true ]; then
          ws_healed="$ws_healed $kind:$(basename "$sidecar" .json):$old->$new"
        else
          ws_warn="$ws_warn $kind:$(basename "$sidecar" .json):workspace $old is gone"
        fi
      fi
    done
  done
  if [ -z "$ws_warn" ]; then
    local ws_hint=""
    [ -n "$ws_healed" ] && ws_hint="healed stale workspace id(s):$ws_healed"
    doctor_add workspace_ids ok "$ws_hint"
  else
    doctor_add workspace_ids warn "stale workspace id(s) in apply/sidecar state:$ws_warn; run 'boss doctor --fix' to heal resolvable ids or 'boss recover' after a reboot"
  fi
  if [ -z "$boot_warn" ]; then
    doctor_add boot_recovery ok ""
  else
    doctor_add boot_recovery warn "host rebooted since apply state(s) were recorded:$boot_warn; run 'boss recover' to restart waiters and plan the next step"
  fi
}

# doctor_check_apply_leftovers <project> <fix> -- report and (with --fix)
# safely reap orphan boss worktrees, branches, processes, stale git worktree
# registrations and cleanup-incomplete apply states. Never touches live
# applies, kept unmerged worktrees, other projects or shared daemons.
doctor_check_apply_leftovers() {
  local project="$1" fix="$2"
  local tmp hash_raw hash_canon project_canon root_raw root_canon
  local refs_wt refs_branch refs_branch_all live_tokens
  tmp="$(mktemp -d)" || tmp="$TMPDIR/boss-doctor-$$"
  mkdir -p "$tmp"
  refs_wt="$tmp/refs_wt"; refs_branch="$tmp/refs_branch"; refs_branch_all="$tmp/refs_branch_all"
  live_tokens="$tmp/live_tokens"
  : >"$refs_wt"; : >"$refs_branch"; : >"$refs_branch_all"; : >"$live_tokens"
  project_canon="$(canonical_path "$project")"
  hash_raw="$(sha1_hex "$project")"
  hash_canon="$(sha1_hex "$project_canon")"
  root_raw="$(canonical_path "$BOSS_WORKTREES_DIR/$hash_raw")"
  root_canon="$(canonical_path "$BOSS_WORKTREES_DIR/$hash_canon")"
  local warn="" fixed="" f st_project token st_wt st_br
  if [ -d "$BOSS_APPLIES_DIR" ]; then
    for f in "$BOSS_APPLIES_DIR"/*.json; do
      [ -f "$f" ] || continue
      st_project="$(jq -r '.project // empty' "$f" 2>/dev/null || true)"
      token="$(state_ownership_token "$f")"
      if doctor_state_process_owner_live "$f" && [ -n "$token" ]; then
        printf '%s\n' "$token" >>"$live_tokens"
      fi
      st_wt="$(jq -r '.worktree // empty' "$f" 2>/dev/null || true)"
      st_br="$(jq -r '.branch // empty' "$f" 2>/dev/null || true)"
      if [ -n "$st_br" ]; then
        printf '%s\n' "${st_br#refs/heads/}" >>"$refs_branch_all"
      fi
      if [ "$st_project" = "$project" ] || [ "$(canonical_path "$st_project" 2>/dev/null || true)" = "$project_canon" ]; then
        [ -n "$st_wt" ] && printf '%s\n' "$(canonical_path "$st_wt")" >>"$refs_wt"
        [ -n "$st_br" ] && printf '%s\n' "${st_br#refs/heads/}" >>"$refs_branch"
      fi
    done
  fi

  # 1) Cleanup-incomplete apply states: retry safely with --fix.
  if [ -d "$BOSS_APPLIES_DIR" ]; then
    for f in "$BOSS_APPLIES_DIR"/*.json; do
      [ -f "$f" ] || continue
      st_project="$(jq -r '.project // empty' "$f" 2>/dev/null || true)"
      [ "$st_project" = "$project" ] || [ "$(canonical_path "$st_project" 2>/dev/null || true)" = "$project_canon" ] || continue
      [ "$(jq -r '.cleanup.state // empty' "$f" 2>/dev/null || true)" = "incomplete" ] || continue
      local ci_change ci_mode ci_out ci_rc=0
      ci_change="$(jq -r '.change // "unknown"' "$f" 2>/dev/null || true)"
      ci_mode="$(jq -r '.cleanup.mode // "finish"' "$f" 2>/dev/null || true)"
      if [ "$fix" -eq 1 ]; then
        ci_out="$(doctor_retry_cleanup_state "$f" "$project")" || ci_rc=$?
        if [ "$ci_rc" -eq 0 ] && [ "$(printf '%s' "$ci_out" | jq -r '.ok // false' 2>/dev/null || printf false)" = "true" ]; then
          fixed="$fixed cleanup_state:$ci_change"
          log "doctor --fix: retried incomplete $ci_mode cleanup for $ci_change"
        else
          warn="$warn cleanup incomplete for $ci_change ($(printf '%s' "$ci_out" | jq -r '.error // .detail // "failed"' 2>/dev/null || printf failed))"
        fi
      else
        warn="$warn cleanup incomplete ($ci_mode) for $ci_change"
      fi
    done
  fi

  # 2) Orphan worktrees under this project's boss worktree root.
  local base dir wt_branch wt_clean
  local seen_wt=" "
  for base in "$BOSS_WORKTREES_DIR/$hash_raw" "$BOSS_WORKTREES_DIR/$hash_canon"; do
    [ -d "$base" ] || continue
    for dir in "$base"/*; do
      [ -d "$dir" ] || continue
      local dir_canon
      dir_canon="$(canonical_path "$dir")"
      case "$seen_wt" in *" $dir_canon "*) continue ;; esac
      seen_wt="$seen_wt$dir_canon "
      # A state file (even kept/unmerged or cleanup-incomplete) claims it.
      if doctor_path_in_refs "$dir" "$refs_wt"; then continue; fi
      if [ -f "$BOSS_APPLIES_DIR/$hash_raw-$(basename "$dir").json" ] \
         || [ -f "$BOSS_APPLIES_DIR/$hash_canon-$(basename "$dir").json" ]; then
        continue
      fi
      wt_branch="$(git -C "$dir" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
      if [ -z "$wt_branch" ] || [ "$wt_branch" = "HEAD" ]; then
        wt_branch="$(git -C "$project" worktree list --porcelain 2>/dev/null | awk -v p="$dir" -v pc="$dir_canon" '
          /^worktree / { cur=substr($0, 10); hit=(cur==p || cur==pc); next }
          hit && /^branch / { sub(/^branch /, ""); print; exit }
          hit && /^$/ { hit=0 }' || true)"
        wt_branch="${wt_branch#refs/heads/}"
      fi
      case "$wt_branch" in
        boss/*) ;;
        *)
          warn="$warn orphan worktree $dir has no boss/<change> branch (${wt_branch:-unknown}); left untouched"
          continue
          ;;
      esac
      if ! boss_worktree_canonical_ok "$project" "$dir" "$wt_branch"; then
        warn="$warn orphan worktree $dir is not a canonical boss worktree of this project; left untouched"
        continue
      fi
      if [ "$fix" -eq 1 ]; then
        local ow_out ow_rc=0
        ow_out="$(doctor_cleanup_orphan_worktree "$project" "$dir")" || ow_rc=$?
        if [ "$ow_rc" -eq 0 ] && [ "$(printf '%s' "$ow_out" | jq -r '.ok // false' 2>/dev/null || printf false)" = "true" ]; then
          wt_clean="$wt_branch"
          fixed="$fixed orphan_worktree:$dir(backup=$(printf '%s' "$ow_out" | jq -r '.backup_branch // ""'))"
          log "doctor --fix: removed orphan worktree $dir (branch $wt_clean) after backup"
        else
          warn="$warn orphan worktree $dir kept ($(printf '%s' "$ow_out" | jq -r '.detail // "backup/removal failed"' 2>/dev/null || printf 'backup/removal failed'))"
        fi
      else
        warn="$warn orphan worktree $dir (branch $wt_branch)"
      fi
    done
  done

  # 3) Stale git worktree registrations pointing into this project's boss root.
  local stale_regs="$tmp/stale_regs"
  : >"$stale_regs"
  local reg_wt="" line
  while IFS= read -r line; do
    case "$line" in
      "worktree "*)
        reg_wt="${line#worktree }"
        if [ ! -d "$reg_wt" ]; then
          local reg_canon
          reg_canon="$(canonical_path "$reg_wt")"
          case "$reg_canon/" in
            "$root_raw/"*|"$root_canon/"*)
              printf '%s\n' "$reg_wt" >>"$stale_regs"
              ;;
          esac
        fi
        ;;
    esac
  done < <(git -C "$project" worktree list --porcelain 2>/dev/null || true)
  local common admin gitdir reg_target
  common="$(boss_git_common_dir "$project" 2>/dev/null || true)"
  if [ -n "$common" ] && [ -d "$common/worktrees" ]; then
    for admin in "$common/worktrees"/*; do
      [ -d "$admin" ] && [ -f "$admin/gitdir" ] || continue
      gitdir="$(head -n 1 "$admin/gitdir" 2>/dev/null | sed -e 's/^gitdir:[[:space:]]*//' -e 's/[[:space:]]*$//')"
      [ -n "$gitdir" ] || continue
      reg_target="$(dirname "$(canonical_path "$gitdir")")"
      if [ ! -d "$reg_target" ]; then
        case "$reg_target/" in
          "$root_raw/"*|"$root_canon/"*) printf '%s\n' "$reg_target" >>"$stale_regs" ;;
        esac
      fi
    done
  fi
  if [ -s "$stale_regs" ]; then
    while IFS= read -r reg_target; do
      [ -n "$reg_target" ] || continue
      if [ "$fix" -eq 1 ]; then
        boss_git_worktree_admin_remove_target "$project" "$reg_target"
        if boss_git_worktree_registered "$project" "$reg_target"; then
          warn="$warn stale worktree registration $reg_target could not be removed"
        else
          fixed="$fixed stale_registration:$reg_target"
          log "doctor --fix: removed stale worktree registration for $reg_target"
        fi
      else
        warn="$warn stale worktree registration for missing path $reg_target"
      fi
    done < <(sort -u "$stale_regs")
  fi

  # 4) Orphan boss/<change> branches not owned by a state or checked out.
  local branch br_change checked
  while IFS= read -r branch; do
    [ -n "$branch" ] || continue
    case "$branch" in boss/*) ;; *) continue ;; esac
    if grep -Fxq "$branch" "$refs_branch_all" 2>/dev/null; then continue; fi
    checked=0
    if git -C "$project" worktree list --porcelain 2>/dev/null | grep -Fxq "branch refs/heads/$branch"; then
      checked=1
    fi
    [ "$checked" -eq 1 ] && continue
    br_change="${branch#boss/}"
    [ -n "$br_change" ] || continue
    if [ "$fix" -eq 1 ]; then
      local ob_out ob_rc=0
      ob_out="$(doctor_cleanup_orphan_branch "$project" "$branch")" || ob_rc=$?
      if [ "$ob_rc" -eq 0 ] && [ "$(printf '%s' "$ob_out" | jq -r '.ok // false' 2>/dev/null || printf false)" = "true" ]; then
        fixed="$fixed orphan_branch:$branch(backup=$(printf '%s' "$ob_out" | jq -r '.backup_branch // ""'))"
        log "doctor --fix: removed orphan branch $branch after backup"
      else
        warn="$warn orphan branch $branch kept ($(printf '%s' "$ob_out" | jq -r '.detail // "backup/deletion failed"' 2>/dev/null || printf 'backup/deletion failed'))"
      fi
    else
      warn="$warn orphan branch $branch"
    fi
  done < <(git -C "$project" for-each-ref --format='%(refname:short)' refs/heads/boss 2>/dev/null || true)

  # 5) Orphaned owned processes: marker prefix of this project without a live
  # state token, or legacy processes with cwd inside this project's boss root.
  local -a proc_list_args=("--token-prefix" "boss-$(printf '%s' "$hash_canon" | cut -c1-12)-")
  [ "$hash_raw" != "$hash_canon" ] && proc_list_args+=("--token-prefix" "boss-$(printf '%s' "$hash_raw" | cut -c1-12)-")
  proc_list_args+=("--cwd-prefix" "$BOSS_WORKTREES_DIR/$hash_raw" "--cwd-prefix" "$BOSS_WORKTREES_DIR/$hash_canon")
  local tok
  while IFS= read -r tok; do
    [ -n "$tok" ] && proc_list_args+=("--exclude-token" "$tok")
  done <"$live_tokens"
  local proc_list proc_rows="$tmp/proc_rows"
  : >"$proc_rows"
  proc_list="$(boss_process_list_raw "${proc_list_args[@]}")"
  if [ "$(printf '%s' "$proc_list" | jq -r '.ok // true' 2>/dev/null || printf true)" = "false" ]; then
    warn="$warn process discovery unavailable: $(printf '%s' "$proc_list" | jq -r '.discovery_error // "unknown"' 2>/dev/null || printf unknown)"
  fi
  local pid pcmd pcwd pev skip_cwd ref_line
  while IFS=$'\t' read -r pid pcmd pcwd pev; do
    [ -n "$pid" ] || continue
    skip_cwd=0
    if [ -n "$pcwd" ]; then
      while IFS= read -r ref_line; do
        [ -n "$ref_line" ] || continue
        case "$pcwd/" in
          "$ref_line/"*) skip_cwd=1; break ;;
        esac
      done <"$refs_wt"
    fi
    [ "$skip_cwd" -eq 1 ] && continue
    printf '%s\t%s\t%s\t%s\n' "$pid" "$pcmd" "$pcwd" "$pev" >>"$proc_rows"
  done < <(printf '%s' "$proc_list" | jq -r '.owned[]? | [.pid, (.cmd // ""), (.cwd // ""), (.evidence // "")] | @tsv' 2>/dev/null || true)
  if [ -s "$proc_rows" ]; then
    local proc_desc="" proc_pids="" proc_surv=""
    while IFS=$'\t' read -r pid pcmd pcwd pev; do
      [ -n "$pid" ] || continue
      proc_desc="$proc_desc pid=$pid cmd=$pcmd evidence=$pev;"
      proc_pids="${proc_pids:+$proc_pids,}$pid"
    done <"$proc_rows"
    if [ "$fix" -eq 1 ]; then
      local -a reap_args=("--pids" "$proc_pids" "--grace" "${BOSS_REAP_GRACE_S:-2}")
      while IFS= read -r tok; do
        [ -n "$tok" ] && reap_args+=("--exclude-token" "$tok")
      done <"$live_tokens"
      local proc_reap proc_survivors
      proc_reap="$(boss_process_reap_raw "${reap_args[@]}")"
      proc_survivors="$(printf '%s' "$proc_reap" | jq -r '.survivors // [] | length' 2>/dev/null || printf 1)"
      if [ "$proc_survivors" != "0" ]; then
        proc_surv="$(printf '%s' "$proc_reap" | jq -c '.survivors // []' 2>/dev/null || printf '[]')"
        warn="$warn orphan process(es) survived:$proc_desc survivors=$proc_surv"
      else
        fixed="$fixed orphan_processes:$proc_pids"
        log "doctor --fix: terminated orphaned owned process(es): $proc_pids"
      fi
    else
      warn="$warn orphan process(es):$proc_desc"
    fi
  fi

  local hint=""
  [ -n "$fixed" ] && hint="reaped leftovers:$fixed"
  [ -n "$warn" ] && hint="${hint:+$hint; }apply leftovers need attention:$warn"
  if [ -n "$warn" ]; then
    doctor_add apply_leftovers warn "$hint"
  else
    doctor_add apply_leftovers ok "$hint"
  fi
  rm -rf "$tmp" 2>/dev/null || true
}

# doctor_sidecar_tab_live <sidecar-file> -- 0 when the tab or pane recorded by
# a review/plan sidecar is live, 1 when a readable Herdr tab list proves the
# recorded tab is gone, 2 when Herdr is unavailable and liveness is unknown.
doctor_sidecar_tab_live() {
  local f="$1" tab pane list rc=0 list_ok=0
  tab="$(jq -r '.tab_id // empty' "$f" 2>/dev/null || true)"
  pane="$(jq -r '.pane_id // empty' "$f" 2>/dev/null || true)"
  list="$(herdr tab list 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 0 ] && [ -n "$list" ] \
     && printf '%s' "$list" | jq -e '((.result.tabs // .tabs) | type) == "array"' >/dev/null 2>&1; then
    list_ok=1
    if [ -n "$tab" ] && [ "$tab" != "null" ] \
       && printf '%s' "$list" | jq -e --arg t "$tab" \
          '((.result.tabs // .tabs) | map(.tab_id) | index($t) != null)' >/dev/null 2>&1; then
      return 0
    fi
  fi
  # A live tab/agent query is still positive evidence; absence from a readable
  # tab list is required before declaring a recorded tab permanently gone.
  if [ -n "$tab" ] && [ "$tab" != "null" ] && herdr tab get "$tab" >/dev/null 2>&1; then
    return 0
  fi
  if [ -n "$pane" ] && [ "$pane" != "null" ] && herdr agent get "$pane" >/dev/null 2>&1; then
    return 0
  fi
  if [ "$list_ok" -eq 1 ] && [ -n "$tab" ] && [ "$tab" != "null" ]; then
    return 1
  fi
  return 2
}

# doctor_check_ghost_sessions <project> <fix> -- detect ghost OpenCode
# sessions (missing boss worktree, stale/finished owning state or sidecar, or
# permanently gone tab), and with --fix stop their session processes, abort,
# delete and verify absence only when no live owner remains.
doctor_check_ghost_sessions() {
  local project="$1" fix="$2"
  local sessions list_ok=1
  sessions="$(opencode_session_list_json "$project" 2>/dev/null)" || list_ok=0
  if [ "$list_ok" -ne 1 ]; then
    doctor_add ghost_sessions warn "cannot list OpenCode sessions ('opencode session list --format json' failed); no sessions deleted"
    return 0
  fi
  local tmp hash_raw hash_canon project_canon root_raw root_canon
  tmp="$(mktemp -d)" || tmp="$TMPDIR/boss-ghost-$$"
  mkdir -p "$tmp"
  local live_ids="$tmp/live_ids" stale_recs="$tmp/stale_recs" stale_no_sess="$tmp/stale_no_sess"
  local unknown_sidecars="$tmp/unknown_sidecars"
  : >"$live_ids"; : >"$stale_recs"; : >"$stale_no_sess"; : >"$unknown_sidecars"
  project_canon="$(canonical_path "$project")"
  hash_raw="$(sha1_hex "$project")"
  hash_canon="$(sha1_hex "$project_canon")"
  root_raw="$(canonical_path "$BOSS_WORKTREES_DIR/$hash_raw")"
  root_canon="$(canonical_path "$BOSS_WORKTREES_DIR/$hash_canon")"

  local caller_sid="${OPENCODE_SESSION_ID:-}"
  [ -n "$caller_sid" ] || caller_sid="$(boss_caller_session_id 2>/dev/null || true)"
  [ -n "$caller_sid" ] && printf '%s\n' "$caller_sid" >>"$live_ids"

  local f st_project sid
  if [ -d "$BOSS_APPLIES_DIR" ]; then
    for f in "$BOSS_APPLIES_DIR"/*.json; do
      [ -f "$f" ] || continue
      st_project="$(jq -r '.project // empty' "$f" 2>/dev/null || true)"
      if doctor_state_session_owner_live "$f"; then
        while IFS= read -r sid; do
          [ -n "$sid" ] && printf '%s\n' "$sid" >>"$live_ids"
        done < <(state_sessions_cleanup_ids "$f")
      else
        if [ "$st_project" = "$project" ] || [ "$(canonical_path "$st_project" 2>/dev/null || true)" = "$project_canon" ]; then
          while IFS= read -r sid; do
            [ -n "$sid" ] || continue
            printf '%s\t%s\tstate\tstale_state\n' "$sid" "$f" >>"$stale_recs"
          done < <(state_sessions_cleanup_ids "$f")
        fi
      fi
    done
  fi

  local sidecar
  # Review sidecars of this project.
  if [ -d "$BOSS_REVIEWS_DIR" ]; then
    for sidecar in "$BOSS_REVIEWS_DIR/$(sha1_hex "$project")-"*.json \
                    "$BOSS_REVIEWS_DIR/$(sha1_hex "$project_canon")-"*.json; do
      [ -f "$sidecar" ] || continue
      [ "$(jq -r '.project // ""' "$sidecar" 2>/dev/null || true)" = "$project" ] \
        || [ "$(canonical_path "$(jq -r '.project // ""' "$sidecar" 2>/dev/null || true)" 2>/dev/null || true)" = "$project_canon" ] \
        || continue
      sid="$(jq -r '.session_id // empty' "$sidecar" 2>/dev/null || true)"
      local review_tab_state=0
      doctor_sidecar_tab_live "$sidecar" || review_tab_state=$?
      case "$review_tab_state" in
        0)
          [ -n "$sid" ] && [ "$sid" != "null" ] && printf '%s\n' "$sid" >>"$live_ids"
          ;;
        2)
          # Herdr could not be queried: treat as unknown/live and never reap.
          [ -n "$sid" ] && [ "$sid" != "null" ] && printf '%s\n' "$sid" >>"$live_ids"
          printf '%s\n' "$sidecar" >>"$unknown_sidecars"
          ;;
        *)
          if [ -n "$sid" ] && [ "$sid" != "null" ]; then
            printf '%s\t%s\tsidecar\ttab_gone\n' "$sid" "$sidecar" >>"$stale_recs"
          else
            printf '%s\n' "$sidecar" >>"$stale_no_sess"
          fi
          ;;
      esac
    done
  fi
  # Plan sidecars of this project.
  while IFS= read -r sidecar; do
    [ -n "$sidecar" ] || continue
    sid="$(jq -r '.session_id // empty' "$sidecar" 2>/dev/null || true)"
    local plan_tab_state=0
    doctor_sidecar_tab_live "$sidecar" || plan_tab_state=$?
    case "$plan_tab_state" in
      0)
        [ -n "$sid" ] && [ "$sid" != "null" ] && printf '%s\n' "$sid" >>"$live_ids"
        ;;
      2)
        # Herdr could not be queried: treat as unknown/live and never reap.
        [ -n "$sid" ] && [ "$sid" != "null" ] && printf '%s\n' "$sid" >>"$live_ids"
        printf '%s\n' "$sidecar" >>"$unknown_sidecars"
        ;;
      *)
        if [ -n "$sid" ] && [ "$sid" != "null" ]; then
          printf '%s\t%s\tsidecar\ttab_gone\n' "$sid" "$sidecar" >>"$stale_recs"
        else
          printf '%s\n' "$sidecar" >>"$stale_no_sess"
        fi
        ;;
    esac
  done < <(plan_state_files_for "$project" 2>/dev/null || true)

  # Persist current project worktree paths for directory ownership checks.
  local st_wt_file="$tmp/state_wt"
  : >"$st_wt_file"
  if [ -d "$BOSS_APPLIES_DIR" ]; then
    for f in "$BOSS_APPLIES_DIR"/*.json; do
      [ -f "$f" ] || continue
      st_project="$(jq -r '.project // empty' "$f" 2>/dev/null || true)"
      [ "$st_project" = "$project" ] || [ "$(canonical_path "$st_project" 2>/dev/null || true)" = "$project_canon" ] || continue
      jq -r '.worktree // empty' "$f" 2>/dev/null | while IFS= read -r line; do
        [ -n "$line" ] && canonical_path "$line" >>"$st_wt_file"
      done
    done
  fi

  local candidates="$tmp/candidates" seen="$tmp/seen"
  : >"$candidates"; : >"$seen"
  local sess_id sess_title sess_dir dir_under=0 dir_other=0 reason
  local rec_file rec_kind2 rec_reason
  # List-based candidates.
  while IFS=$'\t' read -r sess_id sess_title sess_dir; do
    [ -n "$sess_id" ] || continue
    if grep -Fxq "$sess_id" "$live_ids" >/dev/null 2>&1; then continue; fi
    dir_under=0; dir_other=0
    case "$sess_dir/" in
      "$root_raw/"*|"$root_canon/"*) dir_under=1 ;;
    esac
    if [ "$dir_under" -eq 0 ] && [ -n "$sess_dir" ]; then
      local wtroot_upper
      wtroot_upper="$(canonical_path "$BOSS_WORKTREES_DIR")"
      case "$sess_dir/" in
        "$wtroot_upper/"*) dir_other=1 ;;
      esac
    fi
    [ "$dir_other" -eq 1 ] && continue
    reason=""
    rec_file="$(awk -F '\t' -v id="$sess_id" '$1 == id { print $2 "\t" $3 "\t" $4; exit }' "$stale_recs" 2>/dev/null || true)"
    if [ -n "$rec_file" ]; then
      reason="$(printf '%s' "$rec_file" | cut -f3)"
    elif [ "$dir_under" -eq 1 ]; then
      if [ ! -d "$sess_dir" ]; then
        reason="missing_worktree"
      else
        # Existing boss-worktree directory: only a ghost when no state claims
        # the directory as its worktree.
        if ! awk -v d="$(canonical_path "$sess_dir")" '
            BEGIN { found = 0 }
            { p = $0; if (p == d || index(d, p "/") == 1) { found = 1; exit } }
            END { exit(found ? 0 : 1) }' "$st_wt_file" 2>/dev/null; then
          reason="no_owner_state"
        fi
      fi
    fi
    [ -n "$reason" ] || continue
    if ! grep -Fxq "$sess_id" "$seen" >/dev/null 2>&1; then
      printf '%s\t%s\t%s\t%s\n' "$sess_id" "$sess_title" "$sess_dir" "$reason" >>"$candidates"
      printf '%s\n' "$sess_id" >>"$seen"
    fi
  done < <(printf '%s' "$sessions" | jq -r '.[]? | [(.id // ""), (.title // ""), (.directory // "")] | @tsv' 2>/dev/null || true)

  # A stale recorded id may already be absent from the session list; still
  # clean it so the state/sidecar record and retry converge.
  while IFS=$'\t' read -r sess_id rec_file rec_kind2 rec_reason; do
    [ -n "$sess_id" ] || continue
    if grep -Fxq "$sess_id" "$live_ids" >/dev/null 2>&1; then continue; fi
    grep -Fxq "$sess_id" "$seen" >/dev/null 2>&1 && continue
    local rec_dir="" rec_title=""
    if [ -f "$rec_file" ]; then
      rec_dir="$(jq -r '.worktree // .review_root // .project // ""' "$rec_file" 2>/dev/null || true)"
      rec_title="$(jq -r '.title // .scope // .change // ""' "$rec_file" 2>/dev/null || true)"
    fi
    printf '%s\t%s\t%s\t%s\n' "$sess_id" "$rec_title" "$rec_dir" "$rec_reason" >>"$candidates"
    printf '%s\n' "$sess_id" >>"$seen"
  done <"$stale_recs"

  local cand_count=0
  [ -s "$candidates" ] && cand_count="$(wc -l <"$candidates" | tr -d ' ')"
  local stale_no_count=0
  [ -s "$stale_no_sess" ] && stale_no_count="$(wc -l <"$stale_no_sess" | tr -d ' ')"
  local unknown_count=0
  [ -s "$unknown_sidecars" ] && unknown_count="$(wc -l <"$unknown_sidecars" | tr -d ' ')"

  if [ "$fix" -ne 1 ]; then
    if [ "$cand_count" -eq 0 ] && [ "$stale_no_count" -eq 0 ] && [ "$unknown_count" -eq 0 ]; then
      doctor_add ghost_sessions ok ""
    else
      local desc=""
      while IFS=$'\t' read -r sess_id sess_title sess_dir reason; do
        [ -n "$sess_id" ] || continue
        desc="$desc id=$sess_id title=\"$sess_title\" directory=$sess_dir reason=$reason;"
      done <"$candidates"
      if [ "$stale_no_count" -gt 0 ]; then
        desc="$desc stale sidecar(s) without session id: $(paste -sd ', ' "$stale_no_sess" 2>/dev/null || cat "$stale_no_sess");"
      fi
      if [ "$unknown_count" -gt 0 ]; then
        desc="$desc sidecar tab state unknown (Herdr unavailable), kept: $(paste -sd ', ' "$unknown_sidecars" 2>/dev/null || cat "$unknown_sidecars");"
      fi
      doctor_add ghost_sessions warn "ghost OpenCode session(s):$desc"
    fi
    rm -rf "$tmp" 2>/dev/null || true
    return 0
  fi

  local deleted="" failed="" survivors_any=""
  local cleanup_out cleanup_rc=0
  while IFS=$'\t' read -r sess_id sess_title sess_dir reason; do
    [ -n "$sess_id" ] || continue
    if grep -Fxq "$sess_id" "$live_ids" >/dev/null 2>&1; then continue; fi
    # Stop orphaned session processes before touching the session store.
    local reap_out reap_survivors
    reap_out="$(boss_process_reap_raw --session-ids "$sess_id" --grace "${BOSS_REAP_GRACE_S:-2}")"
    reap_survivors="$(printf '%s' "$reap_out" | jq -r '.survivors // [] | length' 2>/dev/null || printf 1)"
    if [ "$reap_survivors" != "0" ]; then
      failed="$failed $sess_id:processes_survived"
      survivors_any="$survivors_any $(printf '%s' "$reap_out" | jq -c '.survivors // []' 2>/dev/null || printf '[]')"
      continue
    fi
    cleanup_rc=0
    cleanup_out="$(opencode_sessions_cleanup_ids "$project" "$sess_id")" || cleanup_rc=$?
    if [ "$cleanup_rc" -ne 0 ] || [ "$(printf '%s' "$cleanup_out" | jq -r '.ok // false' 2>/dev/null || printf false)" != "true" ]; then
      failed="$failed $sess_id:delete_or_abort_failed"
      continue
    fi
    # Clear the stale record only after verified deletion.
    rec_file="$(awk -F '\t' -v id="$sess_id" '$1 == id { print $2; exit }' "$stale_recs" 2>/dev/null || true)"
    rec_kind2="$(awk -F '\t' -v id="$sess_id" '$1 == id { print $3; exit }' "$stale_recs" 2>/dev/null || true)"
    if [ -n "$rec_file" ] && [ -f "$rec_file" ]; then
      if [ "$rec_kind2" = "sidecar" ]; then
        rm -f "$rec_file" 2>/dev/null || true
      elif [ "$rec_kind2" = "state" ]; then
        acp_update_state "$rec_file" '
          .ownership.sessions = ((.ownership.sessions // []) | map(select((.id // "") != $id)))
          | (if (.acp.session_id // "") == $id then .acp.session_id = null else . end)
        ' --arg id "$sess_id"
      fi
    fi
    deleted="$deleted $sess_id"
    log "doctor --fix: aborted, deleted and verified ghost OpenCode session $sess_id (reason=$reason)"
  done <"$candidates"

  while IFS= read -r sidecar; do
    [ -n "$sidecar" ] || continue
    if sidecar_remove_after_session_cleanup "$sidecar"; then
      deleted="$deleted sidecar:$(basename "$sidecar")"
      log "doctor --fix: removed stale sidecar $sidecar"
    else
      failed="$failed sidecar:$(basename "$sidecar"):session_cleanup_failed"
    fi
  done <"$stale_no_sess"

  if [ -n "$failed" ]; then
    doctor_add ghost_sessions warn "ghost OpenCode session cleanup failed:$failed${survivors_any:+; survivors:$survivors_any}${deleted:+; deleted:$deleted}${unknown_count:+; unverified Herdr sidecars kept:$unknown_count}"
  elif [ "$unknown_count" -gt 0 ]; then
    doctor_add ghost_sessions warn "could not verify Herdr tab state (Herdr unavailable); kept sidecar(s): $(paste -sd ', ' "$unknown_sidecars" 2>/dev/null || cat "$unknown_sidecars")${deleted:+; deleted:$deleted}"
  elif [ -n "$deleted" ]; then
    doctor_add ghost_sessions ok "deleted ghost OpenCode session(s):$deleted"
  else
    doctor_add ghost_sessions ok ""
  fi
  rm -rf "$tmp" 2>/dev/null || true
}

# cmd_doctor [--project <name|path>] [--json] [--fix] -- preflight the
# permissions and prerequisites of a run. Read-only by default; --fix performs
# only safe, reversible repairs. Never blocks: it reports, and exits 0.
cmd_doctor() {
  ensure_config
  local project_name="" want_json=0 fix=0 arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --json) want_json=1 ;;
      --fix) fix=1 ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) usage_error "unexpected argument: $arg" ;;
    esac
  done

  local project
  project="$(resolve_project "$project_name")" || exit 1

  DOCTOR_TMP="$(mktemp)" || die_json "state_write" "cannot create a temporary file"
  local cfg kinds k iname default_runner

  if command -v openspec >/dev/null 2>&1; then
    doctor_add openspec_cli ok ""
  else
    doctor_add openspec_cli fail "install OpenSpec ('openspec') and put it on PATH"
  fi

  local have_herdr=0
  if command -v herdr >/dev/null 2>&1; then
    have_herdr=1
    doctor_add herdr_cli ok ""
  else
    doctor_add herdr_cli fail "install Herdr and put 'herdr' on PATH"
  fi

  # dependencies: the tools a run needs, each satisfied by any alternative.
  local dep_missing=""
  if ! { command -v sha1sum >/dev/null 2>&1 || command -v shasum >/dev/null 2>&1 \
         || command -v python3 >/dev/null 2>&1 || command -v openssl >/dev/null 2>&1; }; then
    dep_missing="$dep_missing sha1"
  fi
  if ! command -v ps >/dev/null 2>&1 && [ ! -r /proc/self/cmdline ]; then
    dep_missing="$dep_missing ps"
  fi
  command -v jq >/dev/null 2>&1 || dep_missing="$dep_missing jq"
  command -v python3 >/dev/null 2>&1 || dep_missing="$dep_missing python3"
  if [ -z "$dep_missing" ]; then
    doctor_add dependencies ok ""
  else
    doctor_add dependencies fail "install:$dep_missing"
  fi

  cfg="$(config_json 2>/dev/null || true)"
  kinds="$(printf '%s' "$cfg" | jq -r '(.runners // {}) | to_entries[] | select((.value.start // "herdr") != "acp") | .value.kind // empty' 2>/dev/null | sort -u || true)"
  default_runner="$(printf '%s' "$cfg" | jq -r '.default // empty' 2>/dev/null || true)"
  local have_opencode=0 opencode_version=""
  # kinds is newline-separated (one kind per line from sort -u), so match the
  # whole line rather than a substring of a space-delimited value.
  if printf '%s\n' "$kinds" | grep -qx 'opencode'; then
    have_opencode=1
    opencode_version="$(opencode_major_version)"
  fi

  local init_missing=""
  [ -f "$project/.claude/commands/opsx/apply.md" ] || init_missing="$init_missing claude"
  ls "$project"/.opencode/commands/opsx-*.md >/dev/null 2>&1 || init_missing="$init_missing opencode"
  if [ -z "$init_missing" ]; then
    doctor_add project_init ok ""
  else
    # 'openspec init' writes project files (AGENTS.md, tool config); a doctor
    # run must not do that unasked.
    doctor_add project_init warn "run 'openspec init --tools claude,opencode' in $project (boss doctor never runs it)"
  fi

  local status_out bad_kinds="" bad_runner=""
  if [ "$have_herdr" -eq 1 ] && [ -n "$kinds" ]; then
    status_out="$(herdr integration status 2>/dev/null || true)"
    for k in $kinds; do
      iname="$k"
      [ "$k" = "gemini" ] && iname="antigravity-cli"
      printf '%s\n' "$status_out" | grep -q "^$iname: current" || bad_kinds="$bad_kinds $k"
    done
  fi
  if [ -z "$bad_kinds" ]; then
    doctor_add herdr_integration ok ""
  else
    doctor_add herdr_integration fail "run 'herdr integration install <kind>' for:$bad_kinds"
  fi

  for k in $kinds; do
    command -v "$k" >/dev/null 2>&1 || bad_runner="$bad_runner $k"
  done
  if [ -z "$bad_runner" ]; then
    doctor_add runner_path ok ""
  else
    doctor_add runner_path fail "put the runner on PATH:$bad_runner"
  fi

  if [ "$have_herdr" -eq 1 ]; then
    if [ -n "$(find_workspace_for_repo "$project" 2>/dev/null || true)" ]; then
      doctor_add workspace ok ""
    else
      doctor_add workspace warn "no Herdr workspace for $project yet; dispatch will create one"
    fi
  else
    doctor_add workspace warn "cannot check the workspace without herdr"
  fi

  local test_cmd
  test_cmd="$(config_test_command "$project" 2>/dev/null || true)"
  [ -n "$test_cmd" ] || test_cmd="$(detect_test_command "$project" 2>/dev/null || true)"
  if [ -n "$test_cmd" ]; then
    doctor_add test_command ok ""
  else
    doctor_add test_command warn "no test command recognized; the review will report not_run"
  fi

  local suite_lock_state suite_lock_desc
  suite_lock_state="$(suite_lock_state_json)"
  suite_lock_desc="$(suite_lock_state_desc "$suite_lock_state")"
  doctor_add suite_lock ok "$suite_lock_desc"

  doctor_check_worktrees "$project" "$have_herdr" "$fix"
  doctor_check_recovery "$project" "$fix"
  doctor_check_apply_leftovers "$project" "$fix"
  doctor_check_ghost_sessions "$project" "$fix"

  # The registry must only name living panes that are still in their workspace.
  local reg_warn="" reg_removed="" reg_nameless="" reg_f reg_pane reg_ws reg_meta reg_mws reg_name reg_real
  local reg_agents='[]'
  if [ "$have_herdr" -eq 1 ]; then
    reg_agents="$(boss_agents)"
    if [ -d "$BOSS_BOSSES_DIR" ]; then
      for reg_f in "$BOSS_BOSSES_DIR"/*.json; do
        [ -f "$reg_f" ] || continue
        reg_name="$(basename "$reg_f" .json)"
        reg_pane="$(jq -r '.pane_id // empty' "$reg_f" 2>/dev/null || true)"
        reg_ws="$(jq -r '.workspace_id // empty' "$reg_f" 2>/dev/null || true)"
        if [ -z "$reg_pane" ] || ! boss_agent_alive_pane "$reg_agents" "$reg_pane"; then
          if [ "$fix" -eq 1 ]; then
            rm -f "$reg_f"
            reg_removed="$reg_removed $reg_name:pane ${reg_pane:-unknown}"
            log "doctor --fix: removed dead registry $reg_f"
          else
            reg_warn="$reg_warn $reg_name:pane ${reg_pane:-unknown} is dead"
          fi
          continue
        fi
        reg_meta="$(boss_agent_meta "$reg_agents" "$reg_pane")"
        reg_mws="$(printf '%s' "$reg_meta" | jq -r '.workspace_id // empty' 2>/dev/null || true)"
        if [ -n "$reg_ws" ] && [ -n "$reg_mws" ] && [ "$reg_mws" != "$reg_ws" ]; then
          reg_warn="$reg_warn $reg_name:pane $reg_pane moved from $reg_ws to $reg_mws"
        fi
        reg_real="$(boss_agent_name_on_pane "$reg_agents" "$reg_pane")"
        if [ -z "$reg_real" ]; then
          reg_nameless="$reg_nameless $reg_name:$reg_pane"
        fi
      done
    fi
    if [ -z "$reg_warn" ] && [ -z "$reg_nameless" ]; then
      if [ -n "$reg_removed" ]; then
        doctor_add boss_registry ok "removed dead registry entries:$reg_removed"
      else
        doctor_add boss_registry ok ""
      fi
    else
      local reg_hint=""
      [ -n "$reg_warn" ] && reg_hint="registered boss entries are stale:$reg_warn; run 'boss claim' in the affected workspace to repair"
      if [ -n "$reg_nameless" ]; then
        reg_hint="${reg_hint:+$reg_hint; }nameless Explorer pane(s) have no Herdr agent name:$reg_nameless; run 'boss claim' in the affected workspace to repair"
      fi
      [ -n "$reg_removed" ] && reg_hint="${reg_hint:+$reg_hint; }removed dead registry entries:$reg_removed"
      doctor_add boss_registry warn "$reg_hint"
    fi
  else
    doctor_add boss_registry warn "cannot check the boss registry without herdr"
  fi

  # Each open apply needs a dispatcher that a wake may safely use.
  local wake_warn="" wake_nameless="" wake_f wake_ch wake_plan wake_reason wake_boss wake_pane wake_real
  local wake_ws wake_nameless_pane wake_reg wake_reg_pane wake_wf
  if [ -d "$BOSS_APPLIES_DIR" ]; then
    for wake_f in "$BOSS_APPLIES_DIR"/*.json; do
      [ -f "$wake_f" ] || continue
      [ "$(jq -r '.project // empty' "$wake_f" 2>/dev/null || true)" = "$project" ] || continue
      [ "$(jq -r '.parked // false' "$wake_f" 2>/dev/null || true)" = "true" ] && continue
      wake_ch="$(jq -r '.change // empty' "$wake_f" 2>/dev/null || true)"
      wake_boss="$(jq -r '.boss // empty' "$wake_f" 2>/dev/null || true)"
      wake_pane="$(jq -r '.boss_pane // empty' "$wake_f" 2>/dev/null || true)"
      wake_ws="$(jq -r '.boss_workspace // .workspace_id // empty' "$wake_f" 2>/dev/null || true)"
      if [ -z "$wake_boss" ] && [ -z "$wake_pane" ]; then
        wake_warn="$wake_warn $wake_ch:no dispatcher recorded"
        continue
      fi
      wake_nameless_pane=""
      if [ -n "$wake_pane" ] && boss_agent_alive_pane "$reg_agents" "$wake_pane"; then
        wake_real="$(boss_agent_name_on_pane "$reg_agents" "$wake_pane")"
        [ -z "$wake_real" ] && wake_nameless_pane="$wake_pane"
      fi
      # Legacy state without a recorded boss_pane: fall back to the pane
      # behind the boss-workspace registry entry before calling the target
      # dead. A worktree apply's own .workspace_id is the worktree workspace,
      # so prefer .boss_workspace above.
      if [ -z "$wake_nameless_pane" ] && [ -n "$wake_ws" ]; then
        wake_reg="$(boss_registry_file_for "$wake_ws")"
        if [ ! -f "$wake_reg" ] && [ -n "$wake_boss" ]; then
          for wake_wf in "$BOSS_BOSSES_DIR"/*.json; do
            [ -f "$wake_wf" ] || continue
            if [ "$(jq -r '.agent // empty' "$wake_wf" 2>/dev/null || true)" = "$wake_boss" ]; then
              wake_reg="$wake_wf"
              break
            fi
          done
        fi
        if [ -f "$wake_reg" ]; then
          wake_reg_pane="$(jq -r '.pane_id // empty' "$wake_reg" 2>/dev/null || true)"
          if [ -n "$wake_reg_pane" ] && boss_agent_alive_pane "$reg_agents" "$wake_reg_pane"; then
            wake_real="$(boss_agent_name_on_pane "$reg_agents" "$wake_reg_pane")"
            [ -z "$wake_real" ] && wake_nameless_pane="$wake_reg_pane"
          fi
        fi
      fi
      if [ -n "$wake_nameless_pane" ]; then
        wake_nameless="$wake_nameless $wake_ch:$wake_nameless_pane"
      fi
      wake_plan="$(boss_wake_plan "$wake_f")"
      wake_reason="$(printf '%s' "$wake_plan" | jq -r         '[.skipped[] | select(.source == "dispatcher") | .reason] | .[0] // empty')"
      if [ -n "$wake_reason" ] && { [ -z "$wake_nameless_pane" ] || [ "$wake_reason" != "dead" ]; }; then
        wake_warn="$wake_warn $wake_ch:$wake_reason"
      fi
    done
  fi
  if [ -z "$wake_warn" ] && [ -z "$wake_nameless" ]; then
    doctor_add wake_target ok ""
  else
    local wake_hint=""
    [ -n "$wake_warn" ] && wake_hint="the recorded dispatcher is missing, dead or unsafe for:$wake_warn; run 'boss retarget <change>' to point it at the verified caller"
    if [ -n "$wake_nameless" ]; then
      wake_hint="${wake_hint:+$wake_hint; }the registered Explorer has no Herdr agent name (nameless Explorer pane):$wake_nameless; the wake falls back to the pane, run 'boss claim' to heal the name"
    fi
    doctor_add wake_target warn "$wake_hint"
  fi

  # Read-only: report a stale inherited environment without claiming anything.
  if [ "${HERDR_ENV:-}" = "1" ]; then
    local ci_status ci_message
    ci_status="$(boss_caller_identity_json "" | jq -r '.status')"
    ci_message="$(boss_caller_identity_json "" | jq -r '.message // empty')"
    case "$ci_status" in
      ok) doctor_add caller_identity ok "" ;;
      mismatch) doctor_add caller_identity warn "$ci_message" ;;
      missing) doctor_add caller_identity warn "$ci_message" ;;
      invalid_override) doctor_add caller_identity warn "$ci_message" ;;
      *) doctor_add caller_identity warn "$ci_message" ;;
    esac
  else
    doctor_add caller_identity ok "not inside Herdr; the caller identity check is skipped"
  fi

  local mission_warn="" mdir mf mparsed first_change has_after first_human
  local known_runners="" runner_warn="" runner_pair runner_change runner_name
  mdir="$(missions_dir "$project" 2>/dev/null || true)"
  known_runners="$(printf '%s' "$cfg" | jq -r '(.runners // {}) | keys[]' 2>/dev/null || true)"
  if [ -n "$mdir" ] && [ -d "$mdir" ]; then
    for mf in "$mdir"/*.md; do
      [ -f "$mf" ] || continue
      mparsed="$(mission_parse "$mf" 2>/dev/null || true)"
      [ -n "$mparsed" ] || continue
      while IFS= read -r runner_pair; do
        [ -n "$runner_pair" ] || continue
        runner_change="${runner_pair%% *}"
        runner_name="${runner_pair#* }"
        if ! printf '%s\n' "$known_runners" | grep -qx "$runner_name"; then
          runner_warn="$runner_warn $(basename "$mf"):$runner_change=$runner_name"
        fi
      done < <(printf '%s' "$mparsed" | jq -r \
        '.change_specs[]? | select((.runner // "") != "") | "\(.name) \(.runner)"' 2>/dev/null)
      first_change="$(printf '%s' "$mparsed" | jq -r '.changes[0] // empty')"
      [ -n "$first_change" ] || continue
      has_after="$(printf '%s' "$mparsed" | jq -r '[.change_specs[]?.after[]?] | length')"
      [ "$has_after" -gt 0 ] && continue
      first_human="$(mission_tasks_json "$project" "$first_change" | jq -r '.human_open // 0')"
      case "$first_human" in ''|null) first_human=0 ;; esac
      [ "$first_human" -gt 0 ] && mission_warn="$mission_warn $mf"
    done
  fi
  if [ -z "$mission_warn" ]; then
    doctor_add mission_human_dependencies ok ""
  else
    doctor_add mission_human_dependencies warn "first change has human tasks but the mission declares no dependencies:$mission_warn; add (after: ...) to the changes that do not depend on the human result"
  fi
  if [ -z "$runner_warn" ]; then
    doctor_add mission_runners ok ""
  else
    doctor_add mission_runners warn "unknown runner(s) in missions:$runner_warn; add them under [runners] in $BOSS_CONFIG or correct the bullet"
  fi

  # The effective parallel limit and, above one, the lock declarations of every
  # mission change. A missing declaration is safe (the change runs alone) but
  # must be visible before a parallel run.
  local parallel_value="1" parallel_hint lock_missing="" lock_mf lock_parsed lock_change
  if parallel_value="$(mission_max_parallel 2>/dev/null)"; then
    parallel_hint="max_parallel = $parallel_value"
    [ -n "${BOSS_MAX_PARALLEL:-}" ] && parallel_hint="$parallel_hint (BOSS_MAX_PARALLEL)"
    [ "$parallel_value" -gt 1 ] && parallel_hint="$parallel_hint; parallel mode uses worktrees only"
    doctor_add mission_parallel ok "$parallel_hint"
  else
    parallel_value=1
    doctor_add mission_parallel fail "invalid max_parallel; use an integer >= 1 in [missions] or BOSS_MAX_PARALLEL"
  fi
  if [ "$parallel_value" -gt 1 ] && [ -n "$mdir" ] && [ -d "$mdir" ]; then
    for lock_mf in "$mdir"/*.md; do
      [ -f "$lock_mf" ] || continue
      lock_parsed="$(mission_parse "$lock_mf" 2>/dev/null || true)"
      [ -n "$lock_parsed" ] || continue
      while IFS= read -r lock_change; do
        [ -n "$lock_change" ] || continue
        lock_missing="$lock_missing $(basename "$lock_mf" .md):$lock_change"
      done < <(printf '%s' "$lock_parsed" | jq -r \
        '.changes[] as $c | select(([.change_specs[]? | select(.name == $c and (.declared // false) == true)] | length) == 0) | $c')
    done
  fi
  if [ -z "$lock_missing" ]; then
    doctor_add mission_parallel_locks ok ""
  else
    doctor_add mission_parallel_locks warn "changes without a touches declaration run exclusively:$lock_missing; add 'touches: none' or a lock list in P4"
  fi

  local jdir ldir
  jdir="$(dirname "$(journal_project_path "$project" 2>/dev/null)")"
  ldir="$(dirname "$(lessons_project_path "$project" 2>/dev/null)")"
  mdir="$(missions_dir "$project" 2>/dev/null || true)"
  [ "$fix" -eq 1 ] && mkdir -p "$jdir" "$ldir" "$mdir" 2>/dev/null || true
  if [ -d "$jdir" ] && [ -d "$ldir" ] && { [ -z "$mdir" ] || [ -d "$mdir" ]; }; then
    doctor_add write_access ok ""
  else
    doctor_add write_access warn "run 'boss doctor --fix' to create the journal/lessons/missions directories"
  fi

  # probe holds the effective OpenCode V2 rules, so the policy check below does
  # not have to ask 'opencode debug config' a second time.
  local probe="" probe_status probe_hint
  if [ "$have_opencode" -eq 0 ]; then
    doctor_add boss_permission ok "no OpenCode runner is configured; the OpenCode permission check is skipped"
  elif [ "$opencode_version" = "2" ]; then
    probe="$(opencode_permission_probe "$project")"
    probe_status="$(printf '%s' "$probe" | jq -r '.status')"
    case "$probe_status" in
      ok)
        doctor_add boss_permission ok "the effective OpenCode V2 config has no broad deny for shell, edit, read or external directory; explicit deny rules still apply"
        ;;
      deny)
        probe_hint="$(printf '%s' "$probe" | jq -r '.message') in the effective OpenCode V2 config; run 'opencode debug config' to inspect it"
        doctor_add boss_permission warn "$probe_hint"
        ;;
      *)
        doctor_add boss_permission warn "cannot read the effective OpenCode V2 config: 'opencode debug config' and 'opencode api get /api/config' both failed; run 'opencode debug config' manually"
        ;;
    esac
  elif printf '%s' "${OPENCODE_CONFIG_CONTENT:-}" | grep -q '"allow"'; then
    doctor_add boss_permission ok ""
  else
    doctor_add boss_permission warn "start the boss via 'boss session' so its tab carries the allow scope (OpenCode V1/legacy path)"
  fi

  # Memory plugins: a plugin that injects text from earlier sessions can make
  # an apply mistake an old summary for its task. The check is advisory and
  # changes nothing; only plugins from the known list are named.
  local plugin_probe memory_plugins memory_names
  plugin_probe=""
  if [ "$have_opencode" -eq 1 ]; then
    if [ "$opencode_version" = "2" ]; then
      plugin_probe="$probe"
    else
      plugin_probe="$(opencode_effective_permissions "$project")"
    fi
  fi
  memory_plugins=""
  if [ -n "$plugin_probe" ] \
     && [ "$(printf '%s' "$plugin_probe" | jq -r '.status // "unavailable"')" = "ok" ]; then
    memory_plugins="$(opencode_memory_plugins "$(printf '%s' "$plugin_probe" | jq -c '.plugins // []')")"
  fi
  if [ -z "$memory_plugins" ]; then
    doctor_add opencode_memory_plugins ok ""
  else
    memory_names="$(printf '%s' "$memory_plugins" | paste -sd', ' - 2>/dev/null || printf '%s' "$memory_plugins" | tr '\n' ' ')"
    doctor_add opencode_memory_plugins warn "OpenCode memory plugin enabled: $memory_names. It can add text from earlier sessions to an apply and make an agent mistake an old summary for its task. Exclude it for the boss runner: give [runners.<name>] an env entry that starts OpenCode without it, for example env = [\"OPENCODE_CONFIG_CONTENT={\\\"plugin\\\":[]}\"], or remove it from this project's OpenCode configuration. No file was changed."
  fi

  # Policy: does the agent configuration in effect deny the destructive
  # commands an apply never needs? Reported for the default runner; never a
  # hard failure, because the charter remains the boundary.
  if [ -n "$default_runner" ]; then
    local policy_json policy_status policy_hint policy_runner
    policy_runner="$(resolve_runner "$default_runner" 2>/dev/null || true)"
    policy_json="$(policy_check "$policy_runner" "$project" "$probe")"
    policy_status="$(printf '%s' "$policy_json" | jq -r '.status // "unavailable"')"
    policy_hint="$(printf '%s' "$policy_json" | jq -r '.hint // ""')"
    case "$policy_status" in
      enforced|verified) doctor_add policy ok "" ;;
      off) doctor_add policy warn "runner '$default_runner': $policy_hint" ;;
      missing)
        doctor_add policy warn "runner '$default_runner' denies no destructive command (missing: $(printf '%s' "$policy_json" | jq -r '.missing | join(", ")')); $policy_hint"
        ;;
      *) doctor_add policy warn "runner '$default_runner': $policy_hint" ;;
    esac
  else
    doctor_add policy warn "no default runner configured; the deny policy cannot be checked"
  fi

  # Under V2 the runner only gets --auto when its args are absent or empty.
  # An explicit non-empty args list without --auto is a supported opt-out, but
  # doctor names it so a silently missing auto-approval is visible.
  if [ "$have_opencode" -eq 1 ] && [ "$opencode_version" = "2" ]; then
    local runner_warn="" rn rargs
    while IFS= read -r rn; do
      [ -n "$rn" ] || continue
      rargs="$(printf '%s' "$cfg" | jq -c --arg n "$rn" '.runners[$n].args // []')"
      if [ "$(printf '%s' "$rargs" | jq 'length > 0 and (index("--auto") == null)')" = "true" ]; then
        runner_warn="$runner_warn $rn"
      fi
    done < <(printf '%s' "$cfg" | jq -r '(.runners // {}) | to_entries[] | select(.value.kind == "opencode") | .key')
    if [ -z "$runner_warn" ]; then
      doctor_add opencode_runner_args ok "the OpenCode V2 runner receives --auto"
    else
      doctor_add opencode_runner_args warn "explicit args without --auto on runner(s):$runner_warn; add '--auto' or remove the explicit args so boss adds it"
    fi
  fi

  # ACP runners are validated only when configured. The probe starts the real
  # command for the handshake; a bad model/mode names the offered values.
  doctor_check_acp_runners "$project" "$cfg"

  # Native Claude bypass runners: read-only warnings for the bypass warning
  # setting and the project/worktree trust entries.
  doctor_check_claude_runners "$project" "$cfg"

  # Native Codex runners: CLI, Herdr integration and bypass boundary, read-only.
  doctor_check_codex_runners "$project" "$cfg" "$have_herdr"

  # Model selection: pinning, catalog, limits, providers, trials, helpers.
  doctor_check_model_runners "$project" "$cfg"

  local checks overall json
  checks="$(jq -s '.' "$DOCTOR_TMP")"
  rm -f "$DOCTOR_TMP"

  if [ "$(printf '%s' "$checks" | jq '[.[] | select(.status == "fail")] | length')" -gt 0 ]; then
    overall="fail"
  elif [ "$(printf '%s' "$checks" | jq '[.[] | select(.status == "warn")] | length')" -gt 0 ]; then
    overall="warn"
  else
    overall="ok"
  fi

  json="$(jq -nc --arg project "$project" --arg status "$overall" --argjson checks "$checks" \
    '{project: $project, status: $status, checks: $checks}')"

  if [ "$want_json" -eq 1 ]; then
    printf '%s\n' "$json"
    return 0
  fi
  printf 'project: %s\n' "$project"
  printf '%s' "$checks" | jq -r '.[] | if .id == "suite_lock" then "suite_lock: \(.hint)" else "\(.id): \(.status)" + (if .hint then " -- \(.hint)" else "" end) end'
  printf 'overall: %s\n' "$overall"
  printf '%s\n' "$json"
  return 0
}

# --------------------------------------------------------------- retrigger ---

