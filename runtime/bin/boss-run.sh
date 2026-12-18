#!/usr/bin/env bash
# shellcheck disable=SC2034  # sourced module: globals/functions are shared.
# boss-run -- the serial autonomous change loop and its stop/resume boundary.

stop_requested_now() {
  local project="$1" state
  [ -f "$(stop_file_for "$project")" ] && return 0
  state="$(state_read_json "$project")"
  [ "$(printf '%s' "$state" | jq -r '.stop_requested // false')" = "true" ]
}

set_state_phase() {
  local project="$1" phase="$2"
  state_update "$project" '
    .phase = $p
    | .status = "running"
    | .paused = false
    | .updated_at = $at
    | (if (.active | type) == "object" then .active.phase = $p else . end)
  ' --arg p "$phase" --arg at "$(now_iso)"
}

pause_change() {
  local project="$1" reason="$2" result_json="${3:-null}"
  state_update "$project" '
    .paused = true
    | .stop_requested = false
    | .status = "paused"
    | .last_result = $r
    | .updated_at = $at
  ' --argjson r "$result_json" --arg at "$(now_iso)"
  local active phase
  active="$(state_read_json "$project" | jq -r '.active_change // .active.change // empty')"
  phase="$(state_read_json "$project" | jq -r '.phase // empty')"
  journal_append "$project" "paused $reason; active change ${active:-none} phase ${phase:-none}"
}

# dirty_guard_check_and_pause <project> <context> [<active-change>] -- fail
# closed on dirty paths or a working-tree snapshot error. Returns 1 after
# pausing and sets DIRTY_GUARD_OUTCOME to dirty_workspace or snapshot_error.
dirty_guard_check_and_pause() {
  local project="$1" context="$2" active="${3:-}" guard kind err paths result
  DIRTY_GUARD_OUTCOME=""
  local ownership_err
  ownership_err="$(state_read_json "$project" | jq -r '.active.turn_baseline.error // empty' 2>/dev/null || true)"
  if [ -n "$ownership_err" ]; then
    guard="$(jq -nc --arg e "ownership unknown after snapshot failure: $ownership_err" '{kind: "error", error: $e}')"
  else
    guard="$(dirty_guard_result_json "$project")"
  fi
  kind="$(printf '%s' "$guard" | jq -r '.kind // "error"')"
  [ "$kind" = "clean" ] && return 0
  if [ "$kind" = "error" ]; then
    err="$(printf '%s' "$guard" | jq -r '.error // "working-tree snapshot failed"')"
    result="$(jq -nc --arg change "$active" --arg err "$err" --arg at "$(now_iso)" \
      '{status: "snapshot_error", change: (if $change == "" then null else $change end), error: $err, at: $at}')"
    DIRTY_GUARD_OUTCOME="snapshot_error"
    if [ -n "$active" ]; then
      pause_change "$project" "$context: working-tree snapshot failed: $err" "$result"
    else
      state_update "$project" '
        .status = "paused" | .paused = true | .stop_requested = false
        | .last_result = $r | .updated_at = $at
      ' --argjson r "$result" --arg at "$(now_iso)"
      journal_append "$project" "$context: working-tree snapshot failed: $err"
    fi
    return 1
  fi
  paths="$(printf '%s' "$guard" | jq -c '.paths // []')"
  result="$(jq -nc --arg change "$active" --argjson paths "$paths" --arg at "$(now_iso)" \
    '{status: "dirty_workspace", change: (if $change == "" then null else $change end), paths: $paths, at: $at}')"
  DIRTY_GUARD_OUTCOME="dirty_workspace"
  if [ -n "$active" ]; then
    pause_change "$project" "$context: unrelated uncommitted files in the checkout" "$result"
  else
    state_update "$project" '
      .status = "paused" | .paused = true | .stop_requested = false
      | .last_result = $r | .updated_at = $at
    ' --argjson r "$result" --arg at "$(now_iso)"
    journal_append "$project" "$context: unrelated uncommitted files in the checkout"
  fi
  return 1
}

honor_stop() {
  local project="$1" active phase result
  rm -f "$(stop_file_for "$project")" 2>/dev/null || true
  state_update "$project" '.paused = true | .stop_requested = false | .status = "paused" | .updated_at = $at' --arg at "$(now_iso)"
  active="$(state_read_json "$project" | jq -r '.active_change // .active.change // empty')"
  phase="$(state_read_json "$project" | jq -r '.phase // empty')"
  result="$(jq -nc --arg active "$active" --arg phase "$phase" --arg at "$(now_iso)" \
    '{status: "stopped", reason: "operator_stop", active_change: (if $active == "" then null else $active end), phase: (if $phase == "" then null else $phase end), at: $at}')"
  state_update "$project" '.last_result = $r | .updated_at = $at' --argjson r "$result" --arg at "$(now_iso)"
  journal_append "$project" "stop honoured at safe boundary; paused with active change ${active:-none} phase ${phase:-none}"
}

cmd_stop() {
  local project_name="" json_only=0 arg project active phase held=false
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
  mkdir -p "$(state_dir_for "$project")" 2>/dev/null || true
  printf '%s\n' "$(now_iso)" >"$(stop_file_for "$project")" 2>/dev/null || true
  if run_lock_held "$project"; then
    held=true
    if [ -f "$(state_file_for "$project")" ]; then
      state_update "$project" '.stop_requested = true | .updated_at = $at' --arg at "$(now_iso)" 2>/dev/null || true
    fi
  else
    rm -f "$(stop_file_for "$project")" 2>/dev/null || true
    if [ -f "$(state_file_for "$project")" ]; then
      state_update "$project" '.stop_requested = false | .paused = true | .status = "paused" | .updated_at = $at' --arg at "$(now_iso)" 2>/dev/null || true
    else
      state_update "$project" '{status: "paused", paused: true, stop_requested: false, active_change: null, phase: null, updated_at: $at}' --arg at "$(now_iso)" 2>/dev/null || true
    fi
  fi
  active="$(state_read_json "$project" | jq -r '.active_change // .active.change // empty')"
  phase="$(state_read_json "$project" | jq -r '.phase // empty')"
  journal_append "$project" "stop requested"
  if [ "$held" = "true" ]; then
    jq -nc --arg project "$project" --arg active "$active" --arg phase "$phase" \
      '{project: $project, status: "stop_requested", requested: true,
        stop_requested: true, active_change: (if $active == "" then null else $active end),
        phase: (if $phase == "" then null else $phase end)}'
  else
    jq -nc --arg project "$project" --arg active "$active" --arg phase "$phase" \
      '{project: $project, status: "paused", stopped: true,
        requested: true, stop_requested: false, paused: true,
        active_change: (if $active == "" then null else $active end),
        phase: (if $phase == "" then null else $phase end)}'
  fi
}

cmd_resume() {
  # cmd_run takes the project run lock before clearing the pause/stop markers,
  # so resume obeys the same serialization as a fresh run.
  cmd_run "$@"
}

archive_change_and_merge() {
  local project="$1" change="$2" branch="$3" base="$4" rc=0 out archive_dir active_dir short_sha commit_sha merged=false
  active_dir="$project/openspec/changes/$change"
  if [ -d "$active_dir" ]; then
    if ! command -v openspec >/dev/null 2>&1; then
      printf 'openspec CLI is not available; cannot archive change %s' "$change"
      return 1
    fi
    out="$(cd "$project" && openspec archive "$change" --yes 2>&1)" || rc=$?
    if [ "$rc" -ne 0 ]; then
      printf 'openspec archive failed for %s (exit %s): %s' "$change" "$rc" "$(printf '%s' "$out" | tail -n 3)"
      return 1
    fi
    if [ -d "$active_dir" ]; then
      printf 'openspec archive reported success but did not archive %s' "$change"
      return 1
    fi
  fi
  queue_set_status "$project" "$change" "done"
  archive_dir="$(ls -d "$project"/openspec/changes/archive/*-"$change" 2>/dev/null | head -n 1 || true)"
  commit_sha="$(git_commit_all "$project" "chore(openspec): archive $change")" || { printf 'could not commit archive changes for %s' "$change"; return 1; }
  if [ -z "$commit_sha" ]; then
    commit_sha="$(git -C "$project" rev-parse HEAD 2>/dev/null || true)"
  fi
  short_sha="$(printf '%s' "$commit_sha" | cut -c1-7)"
  local current
  current="$(git_current_branch "$project")"
  if [ -n "$base" ] && [ "$current" != "$base" ]; then
    if ! git -C "$project" checkout "$base" >/dev/null 2>&1; then
      printf 'cannot check out base branch %s in %s' "$base" "$project"
      return 1
    fi
  fi
  if [ -n "$branch" ] && git_branch_exists "$project" "$branch"; then
    if ! git -C "$project" merge --ff-only "$branch" >/dev/null 2>&1; then
      if ! git -C "$project" -c user.name="${BOSS_GIT_AUTHOR_NAME:-boss}" \
          -c user.email="${BOSS_GIT_AUTHOR_EMAIL:-boss@localhost}" \
          merge --no-edit "$branch" >/dev/null 2>&1; then
        printf 'could not merge change branch %s into %s in %s' "$branch" "$base" "$project"
        return 1
      fi
    fi
    if ! git -C "$project" merge-base --is-ancestor "$branch" "$base" >/dev/null 2>&1; then
      printf 'change branch %s is not merged into %s in %s' "$branch" "$base" "$project"
      return 1
    fi
    merged=true
    git -C "$project" branch -D "$branch" >/dev/null 2>&1 || {
      git -C "$project" branch -d "$branch" >/dev/null 2>&1 || log "warning: could not delete change branch $branch"
    }
  fi
  jq -nc --arg change "$change" --arg branch "$branch" --arg base "$base" \
    --arg archive "${archive_dir:-}" --arg sha "$commit_sha" --argjson merged "$merged" \
    --arg at "$(now_iso)" \
    '{status: "archived", change: $change, branch: $branch, base_branch: $base,
      archive: (if $archive == "" then null else $archive end),
      commit: (if $sha == "" then null else $sha end), merged: $merged, at: $at}'
}

cmd_run() {
  local project_name="" runner_name="" once=0 max_changes=0 json_only=0 arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --runner) runner_name="${1:-}"; shift ;;
      --once) once=1 ;;
      --max-changes) max_changes="${1:-0}"; shift ;;
      --json) json_only=1 ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) usage_error "unexpected argument: $arg" ;;
    esac
  done
  [ "$once" -eq 1 ] && max_changes=1
  case "$max_changes" in ''|*[!0-9]*) usage_error "--max-changes must be a non-negative integer" ;; esac
  local project apply_runner project_state outcome="" archived_count=0 archived_json="[]" stop_loop=0
  project="$(resolve_project "$project_name")"
  apply_runner="$(resolve_role_runner "$project" apply "$runner_name")" || exit 1
  git_repo_check "$project"
  mkdir -p "$(state_dir_for "$project")" 2>/dev/null || true
  run_lock_acquire "$project"
  BOSS_RUN_PROJECT="$project"
  # A crash during a worker turn leaves its baseline in state; adopt only the
  # files changed during that turn before checking the working tree.
  state_finish_worker_turn "$project"
  # Refuse/pause a resumed active change when unrelated uncommitted work
  # exists; only the active change's own recorded work is allowed.
  project_state="$(state_read_json "$project")"
  local initial_active
  initial_active="$(printf '%s' "$project_state" | jq -r '.active_change // .active.change // empty')"
  if [ -n "$initial_active" ]; then
    if ! dirty_guard_check_and_pause "$project" "on resume" "$initial_active"; then
      outcome="$DIRTY_GUARD_OUTCOME"
    fi
  fi
  if [ -z "$outcome" ]; then
    ensure_project_ignores "$project"
    # Starting a run clears an operator pause/stop from a previous invocation;
    # the active change (if any) resumes at its recorded phase.
    rm -f "$(stop_file_for "$project")" 2>/dev/null || true
    if [ ! -f "$(state_file_for "$project")" ]; then
      state_update "$project" '{status: "running", paused: false, stop_requested: false, active_change: null, phase: null, updated_at: $at}' --arg at "$(now_iso)"
    else
      state_update "$project" '.paused = false | .stop_requested = false | .status = (if (.active_change // .active.change // "") == "" then "idle" else "running" end) | .updated_at = $at' --arg at "$(now_iso)"
    fi
    journal_append "$project" "loop run started"
  fi

  while [ -z "$outcome" ]; do
    if stop_requested_now "$project"; then
      honor_stop "$project"
      outcome="stopped"
      break
    fi
    project_state="$(state_read_json "$project")"
    local active phase base branch
    active="$(printf '%s' "$project_state" | jq -r '.active_change // .active.change // empty')"
    if [ -z "$active" ]; then
      if ! dirty_guard_check_and_pause "$project" "paused before starting a change" ""; then
        outcome="$DIRTY_GUARD_OUTCOME"
        break
      fi
      local next source derived_flag=false
      next="$(queue_next_change "$project")"
      source="queue"
      if [ -z "$next" ]; then
        if [ -n "$(goal_text_of "$project")" ]; then
          next="$(goal_derived_change "$project")"
          source="goal"
          derived_flag=true
          if [ -n "$next" ]; then
            queue_add_change "$project" "$next" pending
          fi
        fi
      fi
      if [ -z "$next" ]; then
        state_update "$project" '
          .status = "idle" | .paused = false | .stop_requested = false
          | .active_change = null | .phase = null | .branch = null
          | .next_change = null
          | .last_result = {status: "no_next_change", at: $at}
          | .updated_at = $at
        ' --arg at "$(now_iso)"
        journal_append "$project" "no next change can be derived; waiting for operator input"
        outcome="no_next_change"
        break
      fi
      if ls -d "$project"/openspec/changes/archive/*-"$next" >/dev/null 2>&1 && [ ! -d "$project/openspec/changes/$next" ]; then
        queue_set_status "$project" "$next" "done"
        continue
      fi
      base="$(git_current_branch "$project")"
      if [ -z "$base" ] || printf '%s' "$base" | grep -q '^boss/'; then
        base="$(printf '%s' "$project_state" | jq -r '.base_branch // empty')"
      fi
      if [ -z "$base" ]; then
        if git_branch_exists "$project" main; then base="main"
        elif git_branch_exists "$project" master; then base="master"
        else die_json "base_branch_unknown" "cannot determine a base branch in $project"
        fi
      fi
      branch="$(git_ensure_change_branch "$project" "$next" "$base")" || exit 1
      local started
      started="$(now_iso)"
      state_update "$project" '
        .version = 1
        | .active_change = $change
        | .phase = "explore"
        | .branch = $branch
        | .base_branch = $base
        | .status = "running"
        | .paused = false
        | .stop_requested = false
        | .started_at = $started
        | .updated_at = $started
        | .workers = {}
        | .worker = null
        | .review_worker = null
        | .plan_worker = null
        | .apply_fix_rounds = 0
        | .last_test = null
        | .last_review = null
        | .model = null
        | .next_change = null
        | .active = {
            change: $change, phase: "explore", branch: $branch, base_branch: $base,
            started_at: $started, worker: null, last_test: null, last_review: null,
            owned_paths: [], owned_fingerprints: {}
          }
        | .derived_from_goal = $derived
        | .last_result = {status: "started", change: $change, source: $source, at: $started}
      ' --arg change "$next" --arg branch "$branch" --arg base "$base" --arg started "$started" --arg source "$source" --argjson derived "$derived_flag"
      if printf '%s' "$(queue_list_json "$project")" | jq -e --arg c "$next" 'any(.[]; .change == $c)' >/dev/null 2>&1; then
        queue_set_status "$project" "$next" active
      else
        queue_add_change "$project" "$next" active
      fi
      journal_append "$project" "started change $next from $source on branch $branch (base $base)"
      active="$next"
    fi

    # Ensure the active change branch is checked out (also after restart).
    project_state="$(state_read_json "$project")"
    branch="$(printf '%s' "$project_state" | jq -r '.branch // empty')"
    base="$(printf '%s' "$project_state" | jq -r '.base_branch // empty')"
    if [ -z "$branch" ]; then
      branch="boss/$(normalize_name "$active")"
      state_update "$project" '.branch = $b | .active.branch = $b' --arg b "$branch"
    fi
    if [ "$(git_current_branch "$project")" != "$branch" ]; then
      if git_branch_exists "$project" "$branch"; then
        git -C "$project" checkout "$branch" >/dev/null 2>&1 || die_json "branch_checkout_failed" "cannot check out recorded branch $branch"
      else
        git_ensure_change_branch "$project" "$active" "$base" >/dev/null || exit 1
      fi
    fi

    local change_done=0
    while :; do
      if stop_requested_now "$project"; then
        honor_stop "$project"
        outcome="stopped"
        stop_loop=1
        break
      fi
      project_state="$(state_read_json "$project")"
      phase="$(printf '%s' "$project_state" | jq -r '.phase // "explore"')"
      case "$phase" in
        explore)
          local plan_runner model_result
          plan_runner="$(resolve_role_runner "$project" plan "")" || exit 1
          model_result="$(exec 8>&-; run_exploration "$project" "$active" "$plan_runner" "$branch")" || exit 1
          if [ "$(state_read_json "$project" | jq -r '.model.status // empty')" = "mismatch" ]; then
            local mismatch_json
            mismatch_json="$(state_read_json "$project" | jq -c '.model')"
            pause_change "$project" "on model mismatch during exploration" \
              "$(jq -nc --arg change "$active" --arg phase "explore" --argjson m "$mismatch_json" \
                '{status: "model_mismatch", change: $change, phase: $phase, model: $m, at: (now | strftime("%Y-%m-%dT%H:%M:%S%z"))}')"
            outcome="model_mismatch"
            stop_loop=1
            break
          fi
          if ! artifacts_ready "$project" "$active"; then
            local art
            art="$(artifacts_ready_json "$project" "$active")"
            pause_change "$project" "because exploration did not write the change artifacts" \
              "$(jq -nc --arg change "$active" --argjson a "$art" \
                '{status: "artifacts_missing", change: $change, artifacts: $a, at: (now | strftime("%Y-%m-%dT%H:%M:%S%z"))}')"
            outcome="artifacts_missing"
            stop_loop=1
            break
          fi
          set_state_phase "$project" apply
          state_update "$project" '.last_result = {status: "explored", change: $c, at: $at} | .updated_at = $at' --arg c "$active" --arg at "$(now_iso)"
          journal_append "$project" "exploration complete for $active; starting apply"
          ;;
        apply)
          local apply_prompt test_cmd model_result
          apply_runner="$(resolve_role_runner "$project" apply "$runner_name")" || exit 1
          test_cmd="$(config_test_command "$project" 2>/dev/null || true)"
          apply_prompt="$(compose_apply_prompt "$project" "$active" "$apply_runner" "$branch" "$test_cmd")"
          model_result="$(exec 8>&-; run_apply_prompt "$project" "$active" "$apply_runner" "$apply_prompt")" || exit 1
          if [ "$(state_read_json "$project" | jq -r '.model.status // empty')" = "mismatch" ]; then
            local mismatch_json
            mismatch_json="$(state_read_json "$project" | jq -c '.model')"
            pause_change "$project" "on model mismatch during apply" \
              "$(jq -nc --arg change "$active" --arg phase "apply" --argjson m "$mismatch_json" \
                '{status: "model_mismatch", change: $change, phase: $phase, model: $m, at: (now | strftime("%Y-%m-%dT%H:%M:%S%z"))}')"
            outcome="model_mismatch"
            stop_loop=1
            break
          fi
          set_state_phase "$project" test
          state_update "$project" '.last_result = {status: "applied", change: $c, at: $at} | .updated_at = $at' --arg c "$active" --arg at "$(now_iso)"
          journal_append "$project" "apply worker settled for $active; running the test gate"
          ;;
        test)
          local test_out test_rc test_result test_count test_tail fix_rounds max_fix apply_runner model_result
          set_state_phase "$project" test
          test_out="$(exec 8>&-; test_gate_execute "$project" "$active" test)" || test_rc=$?
          test_rc="${test_rc:-0}"
          if [ -z "$test_out" ]; then
            die_json "test_gate_failed" "test gate could not run for $active"
          fi
          state_update "$project" '.last_test = $t | .active.last_test = $t | .updated_at = $at' \
            --argjson t "$test_out" --arg at "$(now_iso)"
          test_result="$(printf '%s' "$test_out" | jq -r '.result')"
          test_count="$(printf '%s' "$test_out" | jq -r '.count')"
          journal_append "$project" "test gate for $active: $test_result (executed $test_count)"
          if [ "$test_result" = "pass" ]; then
            set_state_phase "$project" commit
            state_update "$project" '.last_result = {status: "tests_passed", change: $c, count: $n, at: $at} | .updated_at = $at' \
              --arg c "$active" --argjson n "$test_count" --arg at "$(now_iso)"
          else
            fix_rounds="$(printf '%s' "$project_state" | jq -r '.apply_fix_rounds // 0')"
            max_fix="${BOSS_MAX_APPLY_FIX_ROUNDS:-3}"
            if [ "$fix_rounds" -ge "$max_fix" ] 2>/dev/null; then
              pause_change "$project" "after the test gate stayed red for $active" \
                "$(jq -nc --arg change "$active" --argjson t "$test_out" --argjson rounds "$fix_rounds" \
                  '{status: "tests_failed", change: $change, test: $t, fix_rounds: $rounds, at: (now | strftime("%Y-%m-%dT%H:%M:%S%z"))}')"
              outcome="tests_failed"
              stop_loop=1
              break
            fi
            apply_runner="$(resolve_role_runner "$project" apply "$runner_name")" || exit 1
            test_tail="$(test_output_tail "$(printf '%s' "$test_out" | jq -r '.log')" 40)"
            local fix_prompt
            fix_prompt="$(compose_test_fix_prompt "$active" "$test_result" "$test_count" "$test_tail" "$(printf '%s' "$test_out" | jq -r '.command')")"
            journal_append "$project" "returning $test_result test gate for $active to the apply worker (round $((fix_rounds + 1)))"
            model_result="$(exec 8>&-; run_apply_prompt "$project" "$active" "$apply_runner" "$fix_prompt")" || exit 1
            state_update "$project" '.apply_fix_rounds = ((.apply_fix_rounds // 0) + 1) | .updated_at = $at' --arg at "$(now_iso)"
            if [ "$(state_read_json "$project" | jq -r '.model.status // empty')" = "mismatch" ]; then
              local mismatch_json
              mismatch_json="$(state_read_json "$project" | jq -c '.model')"
              pause_change "$project" "on model mismatch during test fix" \
                "$(jq -nc --arg change "$active" --argjson m "$mismatch_json" \
                  '{status: "model_mismatch", change: $change, model: $m, at: (now | strftime("%Y-%m-%dT%H:%M:%S%z"))}')"
              outcome="model_mismatch"
              stop_loop=1
              break
            fi
          fi
          ;;
        commit)
          local commit_sha
          if ! dirty_guard_check_and_pause "$project" "before commit" "$active"; then
            outcome="$DIRTY_GUARD_OUTCOME"
            stop_loop=1
            break
          fi
          commit_sha="$(git_commit_all "$project" "feat(boss): apply $active")" || die_json "commit_failed" "could not commit the applied change $active"
          [ -n "$commit_sha" ] || commit_sha="$(git -C "$project" rev-parse HEAD 2>/dev/null || true)"
          state_update "$project" '.last_result = {status: "committed", change: $c, commit: $s, at: $at} | .active.owned_paths = [] | .active.owned_fingerprints = {} | .active.turn_baseline = null | .updated_at = $at' \
            --arg c "$active" --arg s "$commit_sha" --arg at "$(now_iso)"
          journal_append "$project" "committed change $active on $(printf '%s' "$commit_sha" | cut -c1-7)"
          if [ -n "$(review_runner_configured "$project" 2>/dev/null || true)" ]; then
            set_state_phase "$project" review
          else
            state_update "$project" '.last_review = {result: "skipped", reason: "no_review_runner", at: $at} | .active.last_review = .last_review' --arg at "$(now_iso)"
            set_state_phase "$project" archive
          fi
          ;;
        review)
          local review_name review_runner review_out review_verdict review_findings review_round max_rounds apply_runner model_result
          review_name="$(review_runner_configured "$project" 2>/dev/null || true)"
          if [ -z "$review_name" ]; then
            state_update "$project" '.last_review = {result: "skipped", reason: "no_review_runner", at: $at} | .active.last_review = .last_review' --arg at "$(now_iso)"
            set_state_phase "$project" archive
            continue
          fi
          review_runner="$(resolve_role_runner "$project" review "$review_name")" || exit 1
          review_out="$(exec 8>&-; review_worker_turn "$project" "$active" "$review_runner")" || exit 1
          if [ "$(state_read_json "$project" | jq -r '.model.status // empty')" = "mismatch" ]; then
            local mismatch_json
            mismatch_json="$(state_read_json "$project" | jq -c '.model')"
            pause_change "$project" "on reviewer model mismatch" \
              "$(jq -nc --arg change "$active" --argjson m "$mismatch_json" \
                '{status: "model_mismatch", change: $change, model: $m, at: (now | strftime("%Y-%m-%dT%H:%M:%S%z"))}')"
            outcome="model_mismatch"
            stop_loop=1
            break
          fi
          review_verdict="$(printf '%s' "$review_out" | jq -r '.verdict')"
          review_findings="$(printf '%s' "$review_out" | jq -c '.findings // []')"
          review_round="$(printf '%s' "$review_out" | jq -r '.round // 1')"
          journal_append "$project" "review for $active: $review_verdict (round $review_round)"
          if [ "$review_verdict" = "clean" ]; then
            set_state_phase "$project" archive
          elif [ "$review_verdict" = "findings" ]; then
            max_rounds="${BOSS_MAX_REVIEW_ROUNDS:-5}"
            if [ "$review_round" -ge "$max_rounds" ] 2>/dev/null; then
              pause_change "$project" "after $review_round review round(s) still had findings" \
                "$(jq -nc --arg change "$active" --argjson f "$review_findings" --argjson r "$review_round" \
                  '{status: "review_findings", change: $change, findings: $f, review_round: $r, at: (now | strftime("%Y-%m-%dT%H:%M:%S%z"))}')"
              outcome="review_findings"
              stop_loop=1
              break
            fi
            apply_runner="$(resolve_role_runner "$project" apply "$runner_name")" || exit 1
            local finding_text fix_prompt
            finding_text="$(printf '%s' "$review_findings" | jq -r '.[]? | if type == "string" then . else tostring end')"
            fix_prompt="$(compose_review_fix_prompt "$active" "$finding_text")"
            journal_append "$project" "returning review findings for $active to the apply worker"
            model_result="$(exec 8>&-; run_apply_prompt "$project" "$active" "$apply_runner" "$fix_prompt")" || exit 1
            if [ "$(state_read_json "$project" | jq -r '.model.status // empty')" = "mismatch" ]; then
              local mismatch_json
              mismatch_json="$(state_read_json "$project" | jq -c '.model')"
              pause_change "$project" "on model mismatch during review fix" \
                "$(jq -nc --arg change "$active" --argjson m "$mismatch_json" \
                  '{status: "model_mismatch", change: $change, model: $m, at: (now | strftime("%Y-%m-%dT%H:%M:%S%z"))}')"
              outcome="model_mismatch"
              stop_loop=1
              break
            fi
            set_state_phase "$project" test
          else
            pause_change "$project" "because the review produced no valid verdict ($review_verdict)" \
              "$(jq -nc --arg change "$active" --arg v "$review_verdict" \
                '{status: "review_unverifiable", change: $change, verdict: $v, at: (now | strftime("%Y-%m-%dT%H:%M:%S%z"))}')"
            outcome="review_unverifiable"
            stop_loop=1
            break
          fi
          ;;
        archive)
          local archive_result archive_rc=0 archive_err next_after
          if ! dirty_guard_check_and_pause "$project" "before archive" "$active"; then
            outcome="$DIRTY_GUARD_OUTCOME"
            stop_loop=1
            break
          fi
          archive_result="$(exec 8>&-; archive_change_and_merge "$project" "$active" "$branch" "$base")" || archive_rc=$?
          if [ "$archive_rc" -ne 0 ]; then
            archive_err="$archive_result"
            pause_change "$project" "because openspec archive failed for $active" \
              "$(jq -nc --arg change "$active" --arg error "$archive_err" --arg at "$(now_iso)" \
                '{status: "archive_failed", change: $change, error: $error, at: $at}')"
            outcome="archive_failed"
            stop_loop=1
            break
          fi
          close_worker_tabs "$project"
          archived_json="$(printf '%s' "$archived_json" | jq -c --argjson r "$archive_result" '. + [$r]')"
          archived_count=$((archived_count + 1))
          next_after="$(next_change_for "$project")"
          state_update "$project" '
            .active_change = null
            | .phase = null
            | .branch = null
            | .base_branch = null
            | .active = null
            | .workers = {}
            | .worker = null
            | .review_worker = null
            | .plan_worker = null
            | .apply_fix_rounds = 0
            | .status = "idle"
            | .paused = false
            | .stop_requested = false
            | .derived_from_goal = false
            | .next_change = (if $n == "" then null else $n end)
            | .last_result = $r
            | .updated_at = $at
          ' --argjson r "$archive_result" --arg n "$next_after" --arg at "$(now_iso)"
          journal_append "$project" "archived change $active; merged into ${base:-base}; branch cleaned up"
          change_done=1
          break
          ;;
        done)
          change_done=1
          break
          ;;
        *)
          die_json "invalid_state_phase" "unknown phase '$phase' in $(state_file_for "$project")"
          ;;
      esac
    done
    if [ "$stop_loop" -eq 1 ]; then
      break
    fi
    if [ "$change_done" -eq 1 ]; then
      if [ "$max_changes" -gt 0 ] && [ "$archived_count" -ge "$max_changes" ]; then
        outcome="finished"
        break
      fi
      continue
    fi
    break
  done

  local final_state final_status active_out phase_out branch_out next_out
  final_state="$(state_read_json "$project")"
  final_status="$(printf '%s' "$final_state" | jq -r '.status // "idle"')"
  active_out="$(printf '%s' "$final_state" | jq -r '.active_change // .active.change // empty')"
  phase_out="$(printf '%s' "$final_state" | jq -r '.phase // empty')"
  branch_out="$(printf '%s' "$final_state" | jq -r '.branch // empty')"
  next_out="$(printf '%s' "$final_state" | jq -r '.next_change // empty')"
  if [ -n "$active_out" ] && [ "$next_out" = "$active_out" ]; then
    next_out=""
  fi
  [ -n "$next_out" ] || next_out="$(next_change_for_excluding "$project" "$active_out")"
  journal_append "$project" "loop run ended: ${outcome:-done}"
  run_lock_release "$project"
  jq -nc --arg project "$project" --arg status "$final_status" \
    --arg outcome "${outcome:-done}" --arg active "$active_out" --arg phase "$phase_out" \
    --arg branch "$branch_out" --arg next "$next_out" \
    --argjson archived "$archived_json" \
    --argjson s "$final_state" \
    '{project: $project, status: $status, outcome: $outcome,
      paused: ($s.paused // false),
      active_change: (if $active == "" then null else $active end),
      phase: (if $phase == "" then null else $phase end),
      branch: (if $branch == "" then null else $branch end),
      worker: ($s.worker // null),
      last_test: ($s.last_test // null),
      last_review: ($s.last_review // null),
      last_result: ($s.last_result // null),
      model: ($s.model // null),
      next_change: (if $next == "" then null else $next end),
      archived: $archived, changes_archived: $archived}'
}
