#!/usr/bin/env bash
# boss-review -- part of the boss runtime, sourced by bin/boss after boss-lib.sh.
# Contains only function definitions; nothing runs when this file is sourced.
# shellcheck disable=SC2034  # this file defines globals the other runtime files read.

review_locate() {
  local change="$1" project_name="${2:-}" norm files f count want names
  local evs ev project state_file worktree=""
  norm="$(normalize_name "$change")"

  files="$(ls "$BOSS_APPLIES_DIR"/*-"$norm".json 2>/dev/null || true)"
  count=0
  [ -n "$files" ] && count="$(printf '%s\n' "$files" | wc -l | tr -d ' ')"
  if [ "$count" -gt 0 ]; then
    if [ "$count" -gt 1 ]; then
      if [ -n "$project_name" ]; then
        want="$(resolve_project "$project_name")" || exit 1
        for f in $files; do
          [ "$(jq -r '.project' "$f")" = "$want" ] && { state_file="$f"; break; }
        done
        [ -n "$state_file" ] || die_json "no_apply" "no apply for change '$change' in $want"
      else
        names=""
        for f in $files; do names="$names $(jq -r '.project' "$f")"; done
        die_json "ambiguous_change" "change '$change' has applies in multiple projects:$names; pass --project to disambiguate"
      fi
    else
      state_file="$files"
    fi
    project="$(jq -r '.project' "$state_file")"
    if [ -n "$project_name" ]; then
      want="$(resolve_project "$project_name")" || exit 1
      [ "$project" = "$want" ] \
        || die_json "no_apply" "no apply for change '$change' in $want (the only recorded apply is in $project)"
    fi
    worktree="$(jq -r '.worktree // empty' "$state_file" 2>/dev/null || true)"
    printf '%s\t%s\t%s\t%s\n' "$project" "$(events_file_for "$project" "$change")" \
      "$state_file" "$worktree"
    return 0
  fi

  # No state file: an event log may still exist (it survives boss finish).
  evs="$(ls "$BOSS_CYCLES_DIR"/*-"$norm".events.jsonl 2>/dev/null || true)"
  count=0
  [ -n "$evs" ] && count="$(printf '%s\n' "$evs" | wc -l | tr -d ' ')"
  if [ "$count" -eq 0 ]; then
    die_json "no_apply" "no recorded apply or event log for change '$change'"
  fi
  if [ "$count" -gt 1 ]; then
    if [ -n "$project_name" ]; then
      want="$(resolve_project "$project_name")" || exit 1
      for ev in $evs; do
        [ "$(sed -n '1p' "$ev" | jq -r '.project // empty' 2>/dev/null)" = "$want" ] \
          && { printf '%s\t%s\t\t\n' "$want" "$ev"; return 0; }
      done
    fi
    names=""
    for ev in $evs; do names="$names $(sed -n '1p' "$ev" | jq -r '.project // empty' 2>/dev/null)"; done
    die_json "ambiguous_change" "change '$change' has event logs in multiple projects:$names; pass --project to disambiguate"
  fi
  project="$(sed -n '1p' "$evs" | jq -r '.project // empty' 2>/dev/null)"
  [ -n "$project" ] || die_json "no_apply" "event log for change '$change' carries no project"
  if [ -n "$project_name" ]; then
    want="$(resolve_project "$project_name")" || exit 1
    [ "$project" = "$want" ] \
      || die_json "no_apply" "no recorded apply or event log for change '$change' in $want (the only event log is in $project)"
  fi
  printf '%s\t%s\t\t\n' "$project" "$evs"
}

# is_project_registered <project> -- 0 when the canonical path is in the
# [projects] registry (by any name).
is_project_registered() {
  local project="$1" cfg name path
  cfg="$(config_json)" || exit 1
  while IFS= read -r name; do
    path="$(printf '%s' "$cfg" | jq -r --arg n "$name" '
      (.projects[$n] // empty)
      | if type == "string" then .
        elif type == "object" then (.path // "")
        else "" end')"
    [ -n "$path" ] || continue
    [ "$(canonical_path "$path")" = "$project" ] && return 0
  done < <(printf '%s' "$cfg" | jq -r '(.projects // {}) | keys[]')
  return 1
}

# _config_test_entry <project> -- "<name>\t<json>" for the [tests] entry of the
# registered project whose path resolves to <project>, or empty. The registry
# maps a name to a path, so the override is keyed by that name. A string is the
# legacy command form; a table is the structured form.
_config_test_entry() {
  local project="$1" cfg name path entry
  cfg="$(config_json)" || exit 1
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    path="$(printf '%s' "$cfg" | jq -r --arg n "$name" '
      (.projects[$n] // empty)
      | if type == "string" then .
        elif type == "object" then (.path // "")
        else "" end')"
    [ -n "$path" ] || continue
    if [ "$(canonical_path "$path")" = "$project" ]; then
      entry="$(printf '%s' "$cfg" | jq -c --arg n "$name" '.tests[$n] // empty')"
      [ "$entry" = "null" ] && entry=""
      [ -n "$entry" ] || return 0
      printf '%s\t%s\n' "$name" "$entry"
      return 0
    fi
  done < <(printf '%s' "$cfg" | jq -r '(.tests // {}) | keys[]')
  return 0
}

# config_test_command <project> -- the command from the [tests] override for
# the registered project whose path resolves to <project>, or empty. The
# legacy string form defines the command; a table may define `command`, and a
# table without it falls back to detection.
config_test_command() {
  local project="$1" line name entry
  line="$(_config_test_entry "$project")"
  [ -n "$line" ] || return 0
  IFS=$'\t' read -r name entry <<<"$line"
  printf '%s' "$entry" | jq -r '
    if type == "string" then .
    elif type == "object" then (.command // "")
    else "" end'
}

# _validate_test_timeout <value> <source> <project> -- abort unless <value> is a
# positive integer number of seconds. The error names the source and project.
_validate_test_timeout() {
  local value="$1" source="$2" project="$3"
  case "$value" in
    ''|*[!0-9]*) ;;
    *) [ "$value" -gt 0 ] 2>/dev/null && return 0 ;;
  esac
  die_json "invalid_test_timeout" "$source must be a positive integer number of seconds, got '$value' (project: $project)"
}

# config_test_timeout <project> -- the test budget in seconds. Precedence:
# explicit BOSS_REVIEW_TEST_TIMEOUT_S, then [tests.<project>].timeout_s, then
# 300. The environment counts only when it was really set; the library default
# would otherwise outrank the project table.
config_test_timeout() {
  local project="$1" line name entry configured="" source
  if [ "$BOSS_REVIEW_TEST_TIMEOUT_S_EXPLICIT" = "true" ]; then
    _validate_test_timeout "$BOSS_REVIEW_TEST_TIMEOUT_S" "BOSS_REVIEW_TEST_TIMEOUT_S" "$project"
    printf '%s' "$BOSS_REVIEW_TEST_TIMEOUT_S"
    return 0
  fi
  line="$(_config_test_entry "$project")"
  if [ -n "$line" ]; then
    IFS=$'\t' read -r name entry <<<"$line"
    configured="$(printf '%s' "$entry" | jq -r '
      if type == "object" and has("timeout_s") then (.timeout_s | tostring) else empty end')"
  fi
  if [ -n "$configured" ]; then
    source="[tests.$name].timeout_s"
    _validate_test_timeout "$configured" "$source" "$project"
    printf '%s' "$configured"
    return 0
  fi
  printf '300'
}

# detect_test_command <project> -- a recognizable standard test command, or empty
detect_test_command() {
  local project="$1" jf="" runner=""
  [ -f "$project/Justfile" ] && jf="$project/Justfile"
  [ -z "$jf" ] && [ -f "$project/justfile" ] && jf="$project/justfile"
  if [ -n "$jf" ] && grep -qE '^[[:space:]]*test[[:space:]]*:' "$jf" 2>/dev/null; then
    printf 'just test'
    return 0
  fi
  if [ -f "$project/package.json" ] && jq -e '.scripts.test' "$project/package.json" >/dev/null 2>&1; then
    if [ -f "$project/pnpm-lock.yaml" ]; then
      runner="pnpm test"
    elif [ -f "$project/yarn.lock" ]; then
      runner="yarn test"
    else
      runner="npm test"
    fi
    printf '%s' "$runner"
    return 0
  fi
  if [ -f "$project/pytest.ini" ] || [ -f "$project/tox.ini" ] \
    || { [ -f "$project/pyproject.toml" ] && grep -q 'pytest' "$project/pyproject.toml" 2>/dev/null; }; then
    if [ -f "$project/uv.lock" ]; then
      runner="uv run pytest"
    elif [ -f "$project/poetry.lock" ]; then
      runner="poetry run pytest"
    else
      runner="pytest"
    fi
    printf '%s' "$runner"
    return 0
  fi
  if [ -f "$project/Makefile" ] && grep -qE '^test:' "$project/Makefile" 2>/dev/null; then
    printf 'make test'
    return 0
  fi
  # Repository conventions come after the manifest-based checks so a project
  # that declares its suite keeps that declaration. The command runs from the
  # project root, so the relative path stays correct.
  if [ -f "$project/tests/run.sh" ] && [ -x "$project/tests/run.sh" ]; then
    printf './tests/run.sh'
    return 0
  fi
  if [ -f "$project/scripts/test.sh" ] && [ -x "$project/scripts/test.sh" ]; then
    printf './scripts/test.sh'
    return 0
  fi
  return 0
}

# state_commit_policy <state-file> -- commit policy of the apply: the recorded
# commit_policy, else the runner config's commit value, else explorer.
state_commit_policy() {
  local state_file="$1" policy runner
  policy="$(jq -r '.commit_policy // empty' "$state_file" 2>/dev/null || true)"
  if [ -z "$policy" ]; then
    runner="$(jq -r '.runner // empty' "$state_file" 2>/dev/null || true)"
    if [ -n "$runner" ]; then
      policy="$(config_json 2>/dev/null | jq -r --arg n "$runner" '.runners[$n].commit // empty' 2>/dev/null || true)"
    fi
  fi
  [ -n "$policy" ] || policy="explorer"
  case "$policy" in agent|explorer) printf '%s' "$policy" ;; *) printf 'explorer' ;; esac
}

# changed_files_of <root> [<base>] -- every path changed in <root>, one per
# line: uncommitted and untracked files from git status plus committed files
# since <base>. Errors are ignored; the caller sorts and intersects the result.
changed_files_of() {
  local root="$1" base="${2:-}" line path
  git -C "$root" status --porcelain --untracked-files=all 2>/dev/null \
    | while IFS= read -r line; do
        [ -n "$line" ] || continue
        path="${line:3}"
        case "$path" in *" -> "*) path="${path#* -> }" ;; esac
        printf '%s\n' "$path"
      done
  if [ -n "$base" ]; then
    git -C "$root" diff --name-only "$base...HEAD" 2>/dev/null || true
  fi
  return 0
}

# find_review_agent <change> <review-root> <workspace> [<tag>] -- compact JSON
# {pane_id,tab_id,workspace_id} of a living review-<tag>-<change> (or untagged
# review-<change>) agent that belongs to this checkout: its cwd must be the
# review root or below it, and when a workspace is known it must match too. A
# same-named agent in another project is never reused. The calling pane is
# never reused.
find_review_agent() {
  local change="$1" root="$2" ws="$3" tag="${4:-}" name agents found
  name="$(review_agent_name "$change" "$tag")"
  agents="$(herdr_json agent list)" || exit 1
  found="$(printf '%s' "$agents" | jq -c \
    --arg n "$name" --arg p "$root" --arg ps "$root/" --arg w "$ws" \
    --arg self "${BOSS_CALLER_PANE:-${HERDR_PANE_ID:-}}" '
    [.agents[] | select(.name == $n)
      | select(((.cwd // "") == $p) or (((.cwd // "") | startswith($ps))))
      | select($w == "" or (.workspace_id // "") == $w)
      | .pane_id as $pid
      | select(($pid // "") != $self)
      | {pane_id, tab_id, workspace_id,
         session_id: (.agent_session.value // .agent_session.id // null)}] | .[0] // empty')"
  if { [ -z "$found" ] || [ "$found" = "null" ]; } && [ -n "$ws" ]; then
    # Herdr may have recreated the tab in a new workspace after a restart;
    # the checkout (cwd) and agent name still identify the same review.
    found="$(printf '%s' "$agents" | jq -c \
      --arg n "$name" --arg p "$root" --arg ps "$root/" \
      --arg self "${BOSS_CALLER_PANE:-${HERDR_PANE_ID:-}}" '
      [.agents[] | select(.name == $n)
        | select(((.cwd // "") == $p) or (((.cwd // "") | startswith($ps))))
        | .pane_id as $pid
        | select(($pid // "") != $self)
        | {pane_id, tab_id, workspace_id,
           session_id: (.agent_session.value // .agent_session.id // null)}] | .[0] // empty')"
  fi
  printf '%s\n' "$found"
}

# review_retire_existing <sidecar> <existing-json> -- close a replaced review
# tab, its waiter and its sidecar. Never closes the verified caller tab.
review_retire_existing() {
  local sidecar="$1" existing="$2" tab pane waiter caller_pane caller_tab
  tab="$(printf '%s' "$existing" | jq -r '.tab_id // empty')"
  pane="$(printf '%s' "$existing" | jq -r '.pane_id // empty')"
  caller_pane="${BOSS_CALLER_PANE:-${HERDR_PANE_ID:-}}"
  if [ -n "$caller_pane" ] && [ "$pane" = "$caller_pane" ]; then
    return 1
  fi
  if [ -n "$tab" ] && [ "$tab" != "null" ]; then
    caller_tab="$(herdr_caller_tab_id "$caller_pane" 2>/dev/null || true)"
    [ -n "$caller_tab" ] && [ "$tab" = "$caller_tab" ] && return 1
    herdr tab close "$tab" >/dev/null 2>&1 || true
  fi
  if [ -f "$sidecar" ]; then
    waiter="$(jq -r '.waiter_pid // empty' "$sidecar" 2>/dev/null || true)"
    [ -n "$waiter" ] && kill_waiter "$waiter" >/dev/null 2>&1 || true
    sidecar_remove_after_session_cleanup "$sidecar" >/dev/null 2>&1 || true
  fi
  return 0
}

# review_start_usage -- the 'boss review start' usage line.
review_start_usage() {
  cat >&2 <<'EOF'
usage:
  boss review start <change> [--project <name|path>] [--runner <name>] [--profile <name>] [--replace] [--json]
EOF
}

# ensure_review_waiter <review-sidecar> -- make sure one review waiter is alive
# for this round; prints armed when a waiter lives, none when it could not be
# armed. The waiter claim is serialized under the sidecar lock so overlapping
# starts cannot stack two waiters for the same round.
ensure_review_waiter() {
  local f="$1" pid round wround claim_round claim_at claim_token token now lock tmp
  local i=0 claimed=0 elapsed
  round="$(jq -r '.round // 1' "$f" 2>/dev/null || printf 1)"
  lock="$(state_lock "$f")"
  if ! lock_acquire "$lock"; then
    log "warning: review state lock busy; cannot claim the wake waiter"
    printf 'none\n'
    return 1
  fi
  pid="$(jq -r '.waiter_pid // empty' "$f" 2>/dev/null || true)"
  wround="$(jq -r '.waiter_round // empty' "$f" 2>/dev/null || true)"
  if waiter_alive "$pid" && { [ -z "$wround" ] || [ "$wround" = "$round" ]; }; then
    lock_release "$lock"
    printf 'armed\n'
    return 0
  fi
  now="$(now_ms)"
  claim_round="$(jq -r '.waiter_claim_round // empty' "$f" 2>/dev/null || true)"
  claim_at="$(jq -r '.waiter_claim_at // empty' "$f" 2>/dev/null || true)"
  case "$claim_at" in ''|*[!0-9]*) claim_at=0 ;; esac
  elapsed=$(( now - claim_at ))
  if [ "$claim_round" = "$round" ] && [ "$claim_at" -gt 0 ] \
     && [ "$elapsed" -ge 0 ] && [ "$elapsed" -lt 5000 ]; then
    # Another start is arming this same round; wait for its waiter below.
    lock_release "$lock"
  else
    token="$$-$now-$RANDOM"
    tmp="$(mktemp)"
    if jq --argjson round "$round" --argjson now "$now" --arg token "$token" \
        '. + {waiter_claim_round: $round, waiter_claim_at: $now,
               waiter_claim_token: $token, waiter_pid: null, waiter_round: null}' \
        "$f" >"$tmp" 2>/dev/null; then
      mv "$tmp" "$f"
      claimed=1
    else
      rm -f "$tmp"
    fi
    lock_release "$lock"
    if [ "$claimed" -ne 1 ]; then
      printf 'none\n'
      return 1
    fi
    detach_waiter "$f"
  fi
  while [ "$i" -lt 10 ]; do
    pid="$(jq -r '.waiter_pid // empty' "$f" 2>/dev/null || true)"
    wround="$(jq -r '.waiter_round // empty' "$f" 2>/dev/null || true)"
    if waiter_alive "$pid" && { [ -z "$wround" ] || [ "$wround" = "$round" ]; }; then
      printf 'armed\n'
      return 0
    fi
    sleep 0.05 2>/dev/null || sleep 1
    i=$((i + 1))
  done
  if [ "$claimed" -eq 1 ] && [ -n "${token:-}" ]; then
    # No waiter recorded a pid for our claim; release it so a later start can
    # retry instead of waiting out the claim window.
    if lock_acquire "$lock"; then
      pid="$(jq -r '.waiter_pid // empty' "$f" 2>/dev/null || true)"
      if ! waiter_alive "$pid"; then
        tmp="$(mktemp)"
        if jq --arg token "$token" \
            'if (.waiter_claim_token // "") == $token then
               .waiter_claim_round = null | .waiter_claim_at = null
               | .waiter_claim_token = null
             else . end' "$f" >"$tmp" 2>/dev/null; then
          mv "$tmp" "$f"
        else
          rm -f "$tmp"
        fi
      fi
      lock_release "$lock"
    fi
  fi
  printf 'none\n'
  return 1
}

# cmd_review_start <change> [--project <name|path>] [--runner <name>]
# [--profile <name>] [--json] -- open (or re-prompt) the independent review tab
# in the apply's workspace. The tab is the review session: no job state and no
# boss job is created. Each round arms a one-shot waiter that wakes the
# dispatcher once with the verdict and review file; a repeated start while the
# reviewer is working is a prompt-free reuse. A named agent tags its tab,
# sidecar, wakes and report files so several reviewers can review one change
# side by side.
cmd_review_start() {
  local change="" project_name="" runner_name="" profile_explicit="" json_only=0 replace=0 arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --runner) runner_name="${1:-}"; shift ;;
      --profile) profile_explicit="${1:-}"; shift ;;
      --replace) replace=1 ;;
      --json) json_only=1 ;;
      -h|--help) review_start_usage; exit 2 ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  [ -n "$change" ] || { review_start_usage; exit 2; }

  if [ "${HERDR_ENV:-}" != "1" ]; then
    die_json "not_in_herdr" "boss review start requires a Herdr pane (HERDR_ENV is not set); run it from the Explorer session"
  fi
  boss_use_caller ""
  ensure_config

  local line state_file project located_worktree
  line="$(review_locate "$change" "$project_name")" || exit 1
  IFS=$'\t' read -r project _ state_file located_worktree <<<"$line"

  local review_root="$project" worktree="$located_worktree" workspace_id=""
  local apply_model="" apply_vendor=""
  local dispatcher_boss="" dispatcher_pane="" dispatcher_workspace="" dispatcher_cwd=""
  local dispatcher_cross="false" dispatcher_cross_project="false"
  if [ -n "$state_file" ] && [ -f "$state_file" ]; then
    local ws_heal_json=""
    ws_heal_json="$(state_workspace_heal_json "$state_file" 1)"
    workspace_id="$(printf '%s' "$ws_heal_json" | jq -r '.workspace_id // empty' 2>/dev/null || true)"
    apply_model="$(jq -r '.model.declared // empty' "$state_file" 2>/dev/null || true)"
    apply_vendor="$(apply_vendor_from_state "$state_file" "$(config_json)")"
    dispatcher_boss="$(jq -r '.boss // empty' "$state_file" 2>/dev/null || true)"
    dispatcher_pane="$(jq -r '.boss_pane // empty' "$state_file" 2>/dev/null || true)"
    dispatcher_workspace="$(jq -r '.boss_workspace // empty' "$state_file" 2>/dev/null || true)"
    dispatcher_cwd="$(jq -r '.boss_cwd // empty' "$state_file" 2>/dev/null || true)"
    dispatcher_cross="$(jq -r 'if (.boss_cross_workspace // false) == true then "true" else "false" end' "$state_file" 2>/dev/null || printf false)"
    dispatcher_cross_project="$(jq -r 'if (.boss_cross_project // false) == true then "true" else "false" end' "$state_file" 2>/dev/null || printf false)"
    [ -n "$worktree" ] || worktree="$(jq -r '.worktree // empty' "$state_file" 2>/dev/null || true)"
    if [ -n "$worktree" ]; then
      review_root="$worktree"
      workspace_id="$(printf '%s' "$ws_heal_json" | jq -r '.worktree_workspace // .workspace_id // empty' 2>/dev/null || true)"
      if [ -z "$workspace_id" ]; then
        workspace_id="$(find_workspace_for_repo "$review_root")"
        if [ -n "$workspace_id" ]; then
          acp_update_state "$state_file" \
            '.workspace_id = $ws | .worktree_workspace = $ws
             | .workspace_healed_at = (now | strftime("%Y-%m-%dT%H:%M:%S%z"))' \
            --arg ws "$workspace_id"
        fi
      fi
    fi
  fi
  [ -d "$review_root" ] || die_json "worktree_missing" "the review root $review_root for '$change' is missing"
  # The review waiter wakes the caller that started it. Fall back to the
  # verified caller identity when the apply state predates the dispatcher
  # fields, and record the cross-workspace/cross-project scope explicitly.
  [ -n "$dispatcher_pane" ] || dispatcher_pane="${BOSS_CALLER_PANE:-${HERDR_PANE_ID:-}}"
  [ -n "$dispatcher_workspace" ] || dispatcher_workspace="${BOSS_CALLER_WORKSPACE:-${HERDR_WORKSPACE_ID:-}}"
  [ -n "$dispatcher_cwd" ] || dispatcher_cwd="${BOSS_CALLER_CWD:-}"
  if [ -z "$dispatcher_boss" ]; then
    dispatcher_boss="${BOSS_CALLER_AGENT:-}"
    [ -n "$dispatcher_boss" ] || dispatcher_boss="$(boss_agent_name "$dispatcher_workspace")"
  fi
  if [ "$dispatcher_cross" != "true" ] && [ -n "$dispatcher_workspace" ] \
     && [ -n "$workspace_id" ] && [ "$dispatcher_workspace" != "$workspace_id" ]; then
    dispatcher_cross="true"
  fi
  if [ "$dispatcher_cross_project" != "true" ] && [ -n "$dispatcher_cwd" ] \
     && ! boss_cwd_related "$dispatcher_cwd" "$project"; then
    dispatcher_cross_project="true"
  fi

  # The apply vendor comes only from the model the dispatch recorded. A state
  # without .model is unknown: substituting today's role/default would compare
  # the review against a configuration that never applied the change.

  local review_runner kind requested_model requested_vendor independence independent gap
  independence="null"; independent="null"; gap="null"

  profile_preflight "$profile_explicit" "$project"
  review_runner="$(resolve_role_runner review "$runner_name" "$profile_explicit" "$project")" || exit 1
  local tag selected_profile tag_norm tab_label
  tag="$(printf '%s' "$review_runner" | jq -r '.tag // empty')"
  selected_profile="$(profile_name_for "$profile_explicit" "$project")"
  if [ -n "$tag" ]; then
    tag_norm="$(normalize_name "$tag")"
    tab_label="$(role_identity_label review "$change" "$tag")"
  else
    tag_norm=""
    tab_label="review-$(normalize_name "$change")"
  fi

  local reviewed_sha review_json review_md review_baseline=""
  reviewed_sha="$(git -C "$review_root" rev-parse HEAD 2>/dev/null || true)"
  [ -n "$reviewed_sha" ] || reviewed_sha="unknown"
  if [ -n "$tag_norm" ]; then
    review_json="reviews/${reviewed_sha}-independent-${tag_norm}.json"
    review_md="reviews/${reviewed_sha}-independent-${tag_norm}.md"
  else
    review_json="reviews/${reviewed_sha}-independent.json"
    review_md="reviews/${reviewed_sha}-independent.md"
  fi
  local prompt
  prompt="$(review_prompt_for "$change" "$review_root" "$review_root/$review_json" "$review_root/$review_md")"

  local agent_name existing pane_id tab_id status runner_out engine_out
  local review_vendor_out apply_vendor_out rs_sidecar wake_status="none" wake_warning=""
  agent_name="$(review_agent_name "$change" "$tag")"
  rs_sidecar="$(review_state_file_for "$project" "$change" "$tag")"
  existing="$(find_review_agent "$change" "$review_root" "$workspace_id" "$tag")"
  if [ -n "$existing" ] && [ "$existing" != "null" ]; then
    local existing_state existing_pane existing_tab existing_ws
    existing_pane="$(printf '%s' "$existing" | jq -r '.pane_id // empty')"
    existing_tab="$(printf '%s' "$existing" | jq -r '.tab_id // empty')"
    existing_ws="$(printf '%s' "$existing" | jq -r '.workspace_id // empty')"
    existing_state="$(herdr agent get "$existing_pane" 2>/dev/null | jq -r '.result.agent.agent_status // "unknown"' 2>/dev/null || true)"
    [ -n "$existing_state" ] || existing_state="unknown"
    if [ -n "$runner_name" ] || [ "$replace" -eq 1 ]; then
      if [ "$replace" -eq 1 ] || [ "$existing_state" != "working" ]; then
        if ! review_retire_existing "$rs_sidecar" "$existing"; then
          die_json "review_runner_conflict" "the existing review tab for '$change' could not be replaced safely (it may be the caller tab); close it manually or use another tag" \
            "$(jq -nc --arg c "$change" --arg r "$runner_name" --arg s "$existing_state" \
              '{change: $c, requested_runner: $r, existing_state: $s}')"
        fi
        existing=""
      else
        die_json "review_runner_conflict" "a working review-<change> tab is already open for '$change'; it keeps its runner. Wait for it, close it, use --replace, or reuse it without --runner" \
          "$(jq -nc --arg c "$change" --arg r "$runner_name" --arg s "$existing_state" \
            '{change: $c, requested_runner: $r, existing_state: $s}')"
      fi
    fi
  fi
  if [ -n "$existing" ] && [ "$existing" != "null" ]; then
    pane_id="$(printf '%s' "$existing" | jq -r '.pane_id // empty')"
    tab_id="$(printf '%s' "$existing" | jq -r '.tab_id // empty')"
    workspace_id="$(printf '%s' "$existing" | jq -r '.workspace_id // empty')"
    if [ -f "$rs_sidecar" ]; then
      sidecar_workspace_heal_json "$rs_sidecar" 1 "$workspace_id" >/dev/null 2>&1 || true
    fi
    if [ "$dispatcher_cross" != "true" ] && [ -n "$dispatcher_workspace" ] \
       && [ -n "$workspace_id" ] && [ "$dispatcher_workspace" != "$workspace_id" ]; then
      dispatcher_cross="true"
    fi
    # The result must describe the live session, not the requested config.
    local rs_file rs_json
    rs_file="$rs_sidecar"
    if [ -f "$rs_file" ]; then
      rs_json="$(jq -c '.' "$rs_file" 2>/dev/null || printf null)"
    else
      rs_json="null"
    fi
    local matched=1 rs_missing=0 rs_session cur_session
    [ "$rs_json" != "null" ] || { matched=0; rs_missing=1; }
    [ "$(printf '%s' "$rs_json" | jq -r '.project // ""')" = "$project" ] || matched=0
    [ "$(printf '%s' "$rs_json" | jq -r '.agent // ""')" = "$agent_name" ] || matched=0
    [ "$(printf '%s' "$rs_json" | jq -r '.pane_id // ""')" = "$pane_id" ] || matched=0
    [ "$(printf '%s' "$rs_json" | jq -r '.tab_id // ""')" = "$tab_id" ] || matched=0
    [ "$(printf '%s' "$rs_json" | jq -r '.workspace_id // ""')" = "$workspace_id" ] || matched=0
    # Positive live identity is required. A missing sidecar, a replaced
    # pane/tab/workspace or a missing/changed session is a visible gap and
    # sends no prompt.
    if [ "$rs_missing" = "1" ]; then
      matched=0
      gap='"unverified_reused_session"'
    else
      rs_session="$(printf '%s' "$rs_json" | jq -r '.session_id // empty')"
      cur_session="$(printf '%s' "$existing" | jq -r '.session_id // empty')"
      if [ -z "$rs_session" ] || [ -z "$cur_session" ] || [ "$rs_session" != "$cur_session" ]; then
        matched=0
        if [ -n "$rs_session" ] && [ -n "$cur_session" ]; then
          gap='"replaced_reviewer"'
        else
          gap='"unverified_session"'
        fi
      elif [ "$matched" = "0" ]; then
        gap='"replaced_reviewer"'
      fi
    fi
    if [ "$matched" = "1" ]; then
      local stored_model live_state side_round side_sha side_rj side_rmd
      runner_out="$(printf '%s' "$rs_json" | jq -r '.runner // empty')"
      engine_out="$(printf '%s' "$rs_json" | jq -r '.engine // empty')"
      # The reviewer model pinned at start is the only model identity a reused
      # session carries; a missing model is an unknown workflow, not the stale
      # vendor cached in an old sidecar.
      stored_model="$(printf '%s' "$rs_json" | jq -r '.review_model // empty')"
      review_vendor_out="$(vendor_for_model "$stored_model" "$(config_json)")"
      independence="$(review_independence_vendors "$review_vendor_out" "$apply_vendor")"
      independent="$(printf '%s' "$independence" | jq -c '.independent')"
      gap="$(printf '%s' "$independence" | jq -c '.gap')"
      apply_vendor_out="$apply_vendor"
      live_state="$(herdr agent get "$pane_id" 2>/dev/null | jq -r '.result.agent.agent_status // "unknown"' 2>/dev/null || true)"
      [ -n "$live_state" ] || live_state="unknown"
      side_round="$(printf '%s' "$rs_json" | jq -r '.round // 0')"
      case "$side_round" in ''|*[!0-9]*) side_round=0 ;; esac
      side_sha="$(printf '%s' "$rs_json" | jq -r '.reviewed_sha // empty')"
      side_rj="$(printf '%s' "$rs_json" | jq -r '.review_file // empty')"
      side_rmd="$(printf '%s' "$rs_json" | jq -r '.review_md // empty')"
      if [ "$live_state" = "working" ]; then
        # A repeated call while the reviewer is working keeps the round: no
        # prompt is sent and the existing waiter is not replaced.
        [ -n "$side_sha" ] && reviewed_sha="$side_sha"
        [ -n "$side_rj" ] && review_json="$side_rj"
        [ -n "$side_rmd" ] && review_md="$side_rmd"
        if ! printf '%s' "$rs_json" | jq -e \
            '(.role // "") == "review" and (.round != null) and (.round > 0) and (.review_root // "") != "" and has("boss_pane")' \
            >/dev/null 2>&1; then
          local upgraded_round="$side_round"
          [ "$upgraded_round" -ge 1 ] || upgraded_round=1
          rs_json="$(printf '%s' "$rs_json" | jq -c \
            --arg role "review" --arg root "$review_root" --argjson round "$upgraded_round" \
            --arg b "$dispatcher_boss" --arg bp "$dispatcher_pane" \
            --arg bw "$dispatcher_workspace" --arg bc "$dispatcher_cwd" \
            --argjson cross "$dispatcher_cross" --argjson crossp "$dispatcher_cross_project" \
            '. + {role: $role, review_root: $root, round: $round,
                  boss: (if .boss != null then .boss elif $b == "" then null else $b end),
                  boss_pane: (if .boss_pane != null then .boss_pane elif $bp == "" then null else $bp end),
                  boss_workspace: (if .boss_workspace != null then .boss_workspace elif $bw == "" then null else $bw end),
                  boss_cwd: (if .boss_cwd != null then .boss_cwd elif $bc == "" then null else $bc end),
                  boss_cross_workspace: $cross, boss_cross_project: $crossp,
                  waiter_pid: (.waiter_pid // null)}')"
          review_state_write "$rs_sidecar" "$rs_json"
        fi
        status="reused"
      else
        # A settled reviewer takes the next round: stop a leftover waiter from
        # the old round, prompt the same session for the new SHA and store the
        # new round with a fresh waiter slot.
        local old_waiter new_round updated review_json_abs
        old_waiter="$(printf '%s' "$rs_json" | jq -r '.waiter_pid // empty')"
        if [ -n "$old_waiter" ]; then
          kill_waiter "$old_waiter" >/dev/null 2>&1 || true
        fi
        review_json_abs="$review_json"
        case "$review_json_abs" in
          /*) ;;
          *) review_json_abs="$review_root/$review_json_abs" ;;
        esac
        review_baseline="$(review_baseline_json "$review_json_abs")"
        new_round=$(( side_round + 1 ))
        [ "$new_round" -ge 1 ] || new_round=1
        updated="$(printf '%s' "$rs_json" | jq -c \
          --arg role "review" --arg root "$review_root" --argjson round "$new_round" \
          --arg sha "$reviewed_sha" --arg rj "$review_json" --arg rmd "$review_md" \
          --argjson baseline "$review_baseline" \
          --arg rv "$review_vendor_out" --arg av "$apply_vendor_out" \
          --argjson independent "$independent" --argjson gap "$gap" \
          --arg b "$dispatcher_boss" --arg bp "$dispatcher_pane" \
          --arg bw "$dispatcher_workspace" --arg bc "$dispatcher_cwd" \
          --arg boot "$(host_boot_id)" \
          --argjson cross "$dispatcher_cross" --argjson crossp "$dispatcher_cross_project" \
          '. + {role: $role, review_root: $root, round: $round,
                reviewed_sha: $sha, review_file: $rj, review_md: $rmd,
                review_baseline: $baseline,
                review_vendor: (if $rv == "" then null else $rv end),
                apply_vendor: (if $av == "" then null else $av end),
                independent: $independent, gap: $gap,
                boss: (if $b == "" then (.boss // null) else $b end),
                boss_pane: (if $bp == "" then null else $bp end),
                boss_workspace: (if $bw == "" then null else $bw end),
                boss_cwd: (if $bc == "" then null else $bc end),
                boss_cross_workspace: $cross, boss_cross_project: $crossp,
                boot_id: $boot,
                waiter_pid: null, waiter_round: null,
                waiter_claim_round: null, waiter_claim_at: null,
                waiter_claim_token: null}')"
        review_state_write "$rs_sidecar" "$updated"
        # Arm the waiter before prompting: an ambiguous paste/placeholder
        # delivery must still leave the round observable.
        wake_status="$(ensure_review_waiter "$rs_sidecar")" || true
        send_prompt "$pane_id" "$prompt"
        status="reused"
      fi
      wake_status="$(ensure_review_waiter "$rs_sidecar")" || true
      if [ "$wake_status" != "armed" ]; then
        wake_status="none"
        wake_warning="the review wake waiter could not be armed; the review will not wake you (watch the review tab or start the review again)"
      fi
    else
      runner_out=""
      engine_out=""
      review_vendor_out=""
      independent="null"
      status="unverified"
      local unverified_pid=""
      [ -f "$rs_sidecar" ] && unverified_pid="$(jq -r '.waiter_pid // empty' "$rs_sidecar" 2>/dev/null || true)"
      if [ -n "$unverified_pid" ] && waiter_alive "$unverified_pid"; then
        wake_status="armed"
      else
        wake_status="none"
        wake_warning="no review wake waiter is armed for the unverified reviewer"
      fi
    fi
    log "review: change=$change project=$project agent=$agent_name tab=$tab_id pane=$pane_id workspace=$workspace_id status=$status runner=${runner_out:-unknown}${tag:+ tag=$tag}${selected_profile:+ profile=$selected_profile}${gap:+ gap=$gap} wake=$wake_status"
  else
    kind="$(printf '%s' "$review_runner" | jq -r '.kind // empty')"
    requested_model="$(printf '%s' "$review_runner" | jq -r '.model // empty')"
    requested_vendor="$(vendor_for_model "$requested_model" "$(config_json)")"
    independence="$(review_independence_vendors "$requested_vendor" "$apply_vendor")"
    independent="$(printf '%s' "$independence" | jq -c '.independent')"
    gap="$(printf '%s' "$independence" | jq -c '.gap')"
    # Validate the engine and the tab adapter before a workspace or tab is
    # created. Process substitution would hide the exit status, so capture it.
    local engine_args
    if ! engine_args="$(engine_start_args review "$review_runner")"; then
      exit 1
    fi
    [ -n "$engine_args" ] || die_json "unknown_engine" "the review runner '$(printf '%s' "$review_runner" | jq -r '.name')' produced no start command"
    local -a agent_args=()
    while IFS= read -r a; do [ -n "$a" ] && agent_args+=("$a"); done <<<"$engine_args"

    [ -n "$workspace_id" ] || workspace_id="$(ensure_workspace "$review_root" "$(basename "$review_root")")"
    if [ "$dispatcher_cross" != "true" ] && [ -n "$dispatcher_workspace" ] \
       && [ -n "$workspace_id" ] && [ "$dispatcher_workspace" != "$workspace_id" ]; then
      dispatcher_cross="true"
    fi

    local -a env_args=()
    while IFS= read -r e; do [ -n "$e" ] && env_args+=(--env "$e"); done < <(runner_env_of "$review_runner")

    local created
    if [ "${#env_args[@]}" -gt 0 ]; then
      created="$(herdr_json tab create --workspace "$workspace_id" --cwd "$review_root" --label "$tab_label" --no-focus "${env_args[@]}")" || exit 1
    else
      created="$(herdr_json tab create --workspace "$workspace_id" --cwd "$review_root" --label "$tab_label" --no-focus)" || exit 1
    fi
    pane_id="$(printf '%s' "$created" | jq -r '.root_pane.pane_id // empty')"
    tab_id="$(printf '%s' "$created" | jq -r '.tab.tab_id // .root_pane.tab_id // empty')"
    [ -n "$pane_id" ] && [ -n "$tab_id" ] || die_json "tab_create_failed" "herdr tab create returned no pane/tab for the review in $review_root"
    BOSS_FAILED_TAB="$tab_id"
    BOSS_FAILED_PANE="$pane_id"

    start_runner "herdr" "$agent_name" "$pane_id" "$kind" - "${agent_args[@]}"
    await_runner_ready "$agent_name" "$pane_id" "$review_runner"
    local review_json_abs="$review_json"
    case "$review_json_abs" in
      /*) ;;
      *) review_json_abs="$review_root/$review_json_abs" ;;
    esac
    review_baseline="$(review_baseline_json "$review_json_abs")"
    local started_session
    started_session="$(herdr agent get "$pane_id" 2>/dev/null | jq -r '.result.agent.agent_session.value // .result.agent.agent_session.id // empty' 2>/dev/null || true)"
    runner_out="$(printf '%s' "$review_runner" | jq -r '.name')"
    engine_out="$kind"
    review_vendor_out="$requested_vendor"
    apply_vendor_out="$apply_vendor"
    independence="$(review_independence_vendors "$review_vendor_out" "$apply_vendor_out")"
    independent="$(printf '%s' "$independence" | jq -c '.independent')"
    gap="$(printf '%s' "$independence" | jq -c '.gap')"
    review_state_write "$rs_sidecar" \
      "$(jq -nc --arg change "$change" --arg project "$project" \
        --arg workspace "$workspace_id" --arg agent "$agent_name" \
        --arg pane "$pane_id" --arg tab "$tab_id" \
        --arg runner "$runner_out" --arg engine "$engine_out" \
        --arg tag "$tag" --arg profile "$selected_profile" \
        --arg label "$tab_label" --arg rj "$review_json" --arg rmd "$review_md" \
        --argjson baseline "$review_baseline" \
        --arg rm "$requested_model" --arg rv "$review_vendor_out" --arg av "$apply_vendor_out" \
        --arg am "$apply_model" --arg sha "$reviewed_sha" --arg sid "$started_session" \
        --arg root "$review_root" \
        --arg b "$dispatcher_boss" --arg bp "$dispatcher_pane" \
        --arg bw "$dispatcher_workspace" --arg bc "$dispatcher_cwd" \
        --arg boot "$(host_boot_id)" \
        --argjson cross "$dispatcher_cross" --argjson crossp "$dispatcher_cross_project" \
        --argjson independent "$independent" --argjson gap "$gap" \
        '{role: "review",
          change: $change, project: $project, workspace_id: $workspace,
          review_root: $root,
          agent: $agent, pane_id: $pane, tab_id: $tab,
          tag: (if $tag == "" then null else $tag end),
          profile: (if $profile == "" then null else $profile end),
          tab_label: $label,
          runner: (if $runner == "" then null else $runner end),
          engine: (if $engine == "" then null else $engine end),
          review_model: (if $rm == "" then null else $rm end),
          review_vendor: (if $rv == "" then null else $rv end),
          apply_vendor: (if $av == "" then null else $av end),
          apply_model: (if $am == "" then null else $am end),
          review_file: $rj, review_md: $rmd,
          review_baseline: $baseline,
          session_id: (if $sid == "" then null else $sid end),
          reviewed_sha: $sha, independent: $independent, gap: $gap,
          round: 1, waiter_pid: null, waiter_round: null,
          waiter_claim_round: null, waiter_claim_at: null,
          waiter_claim_token: null, boot_id: $boot,
          boss: (if $b == "" then null else $b end),
          boss_pane: (if $bp == "" then null else $bp end),
          boss_workspace: (if $bw == "" then null else $bw end),
          boss_cwd: (if $bc == "" then null else $bc end),
          boss_cross_workspace: $cross, boss_cross_project: $crossp,
          created_at: (now | strftime("%Y-%m-%dT%H:%M:%S%z"))}')"
    # Arm the waiter before prompting so a placeholder/paste stall still leaves
    # the round observable and wakeable.
    wake_status="$(ensure_review_waiter "$rs_sidecar")" || true
    if [ "$wake_status" != "armed" ]; then
      wake_status="none"
      wake_warning="the review wake waiter could not be armed; the review will not wake you (watch the review tab or start the review again)"
    fi
    send_prompt "$agent_name" "$prompt"
    BOSS_FAILED_TAB=""
    status="started"
    log "review: change=$change project=$project runner=$runner_out agent=$agent_name${tag:+ tag=$tag}${selected_profile:+ profile=$selected_profile} tab=$tab_id pane=$pane_id workspace=$workspace_id wake=$wake_status"
  fi

  if [ "$independent" = "false" ] && [ "$gap" = '"same_vendor"' ]; then
    log "warning: review runner ${runner_out:-unknown} uses the same vendor as the apply; reporting a gap, not an independent review"
  fi
  if [ -n "$wake_warning" ]; then
    log "warning: $wake_warning"
  fi

  if [ "$json_only" -eq 1 ]; then
    printf '%s\n' "$(jq -n --arg change "$change" --arg project "$project" \
      --arg worktree "$worktree" --arg review_root "$review_root" \
      --arg runner "$runner_out" --arg engine "$engine_out" --arg agent "$agent_name" \
      --arg pane_id "$pane_id" --arg tab_id "$tab_id" --arg workspace_id "$workspace_id" \
      --arg status "$status" --arg reviewed "$reviewed_sha" \
      --arg review_json "$review_json" --arg review_md "$review_md" \
      --arg tag "$tag" --arg profile "$selected_profile" --arg label "$tab_label" \
      --arg sidecar "$rs_sidecar" \
      --arg apply_model "$apply_model" \
      --arg wake "$wake_status" --arg warning "$wake_warning" \
      --argjson independent "$independent" --argjson gap "$gap" \
      --argjson vendors "$independence" \
      '{change: $change, project: $project, status: $status,
        runner: (if $runner == "" then null else $runner end),
        engine: (if $engine == "" then null else $engine end),
        agent: $agent,
        tag: (if $tag == "" then null else $tag end),
        profile: (if $profile == "" then null else $profile end),
        tab_label: $label, sidecar: $sidecar,
        pane_id: $pane_id, tab_id: $tab_id, workspace_id: $workspace_id,
        worktree: (if $worktree == "" then null else $worktree end),
        review_root: $review_root, reviewed_sha: $reviewed,
        apply_model: (if $apply_model == "" then null else $apply_model end),
        review_file: $review_json, review_md: $review_md,
        independent: $independent, gap: $gap,
        review_vendor: $vendors.review_vendor, apply_vendor: $vendors.apply_vendor,
        wake: $wake, warning: (if $warning == "" then null else $warning end)}')"
  else
    printf 'review tab for %s: agent %s (runner %s, tab %s, status %s)\n' \
      "$change" "$agent_name" "${runner_out:-unknown}" "$tab_id" "$status"
    printf 'wake: %s\n' "$wake_status"
    [ -n "$wake_warning" ] && printf 'warning: %s\n' "$wake_warning"
    [ "$independent" = "false" ] && printf 'warning: %s review (review vendor %s, apply vendor %s)\n' \
      "$(printf '%s' "$independence" | jq -r '.gap // "unknown"')" \
      "$(printf '%s' "$independence" | jq -r '.review_vendor // "unknown"')" \
      "$(printf '%s' "$independence" | jq -r '.apply_vendor // "unknown"')"
  fi
}

cmd_review() {
  if [ "${1:-}" = "start" ]; then
    shift
    cmd_review_start "$@"
    return 0
  fi
  # Read-only and herd-free: review must work in the boss session and outside
  # Herdr alike, so it does not claim the boss agent identity.
  ensure_config
  local change="" project_name="" json_only=0 arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --json) json_only=1 ;;
      --project) project_name="${1:-}"; shift ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done
  [ -n "$change" ] || usage_error "usage: boss review <change> [--project <name|path>] [--json]"

  local line state_file project ev located_worktree
  line="$(review_locate "$change" "$project_name")" || exit 1
  IFS=$'\t' read -r project ev state_file located_worktree <<<"$line"

  local worktree="$located_worktree" branch="" worktree_workspace="" merge_state="none" merged=false
  local merge_test="not_run" kept=false review_root="$project"
  local model_json='{"status":"unknown","declared":null,"confirmed":null,"billing":null,"cost_usd":null,"tokens":null}'
  if [ -n "$state_file" ] && [ -f "$state_file" ]; then
    [ -n "$worktree" ] || worktree="$(jq -r '.worktree // empty' "$state_file" 2>/dev/null || true)"
    branch="$(jq -r '.branch // empty' "$state_file" 2>/dev/null || true)"
    worktree_workspace="$(jq -r '.worktree_workspace // empty' "$state_file" 2>/dev/null || true)"
    merge_state="$(jq -r '.merge_state // "none"' "$state_file" 2>/dev/null || true)"
    merged="$(jq -r '.merged // false' "$state_file" 2>/dev/null || printf false)"
    merge_test="$(jq -r '.merge_test // "not_run"' "$state_file" 2>/dev/null || true)"
    kept="$(jq -r '.kept // false' "$state_file" 2>/dev/null || printf false)"
    [ -n "$worktree" ] && review_root="$worktree"
    model_json="$(model_state_json "$state_file")"
  fi

  local boss_workspace="" boss_dispatcher="" boss_recorded_pane=""
  if [ -n "$state_file" ] && [ -f "$state_file" ]; then
    boss_workspace="$(jq -r '.boss_workspace // .workspace_id // empty' "$state_file")"
    boss_dispatcher="$(jq -r '.boss // empty' "$state_file")"
    boss_recorded_pane="$(jq -r '.boss_pane // empty' "$state_file")"
  fi
  local boss_wakeup boss boss_pane boss_reachable boss_name_ok boss_state
  boss_wakeup="$(boss_wakeup_check "$boss_workspace" "$boss_dispatcher" "$boss_recorded_pane")"
  boss="$(printf '%s' "$boss_wakeup" | jq -r '.boss // ""')"
  boss_pane="$(printf '%s' "$boss_wakeup" | jq -r '.boss_pane // ""')"
  boss_reachable="$(printf '%s' "$boss_wakeup" | jq -r '.boss_reachable')"
  boss_name_ok="$(printf '%s' "$boss_wakeup" | jq -r '.boss_name_ok')"
  boss_state="$(printf '%s' "$boss_wakeup" | jq -r '.state')"

  # Same wake block as 'boss status'. A finished apply keeps its event log but
  # has no state file, so the plan and next target are deliberately empty.
  local events_file wake_plan wake_target last_wake
  events_file="$ev"
  wake_plan='{"candidates":[],"skipped":[],"next":null}'
  wake_target='null'
  if [ -n "$state_file" ] && [ -f "$state_file" ]; then
    wake_plan="$(boss_wake_plan "$state_file")"
    wake_target="$(printf '%s' "$wake_plan" | jq -c '.next // null')"
  fi
  last_wake="$(last_wake_event "$events_file")"

  local tasks_file tasks_open tasks_done tasks_total tasks_json
  tasks_file="$(tasks_file_for "$review_root" "$change")"
  if [ -n "$tasks_file" ]; then
    tasks_open="$(grep -c '^[[:space:]]*- \[ \]' "$tasks_file" || true)"
    tasks_done="$(grep -c '^[[:space:]]*- \[x\]' "$tasks_file" || true)"
    tasks_total=$((tasks_open + tasks_done))
    tasks_json="$(jq -nc --argjson o "$tasks_open" --argjson d "$tasks_done" --argjson t "$tasks_total" \
      '{missing: false, open: $o, done: $d, total: $t}')"
  else
    tasks_json='{"missing":true,"open":null,"done":null,"total":null}'
  fi

  local validate_result="not_run"
  if command -v openspec >/dev/null 2>&1; then
    if (cd "$review_root" && openspec validate "$change" --strict >/dev/null 2>&1); then
      validate_result="pass"
    else
      validate_result="fail"
    fi
  fi

  local test_cmd test_result="not_run" test_timeout test_log="" test_count=""
  test_cmd="$(config_test_command "$project")"
  [ -n "$test_cmd" ] || test_cmd="$(detect_test_command "$review_root")"
  # A missing configured program/script is a visible missing-command report,
  # never a red timeout. Keep the command string in the report.
  if [ -n "$test_cmd" ] && ! test_command_available "$review_root" "$test_cmd"; then
    log "test command '$test_cmd' not found; reporting test_command_missing"
    test_result="test_command_missing"
    test_cmd=""
  fi
  test_timeout="$(config_test_timeout "$project")"
  if [ -n "$test_cmd" ]; then
    local test_sha test_exit
    test_sha="$(git -C "$review_root" rev-parse HEAD 2>/dev/null || true)"
    suite_lock_acquire "$project" "$change" "$test_cmd" "${BOSS_SUITE_LOCK_TIMEOUT_S:-3600}" "$test_sha"
    if [ "${BOSS_SUITE_LOCK_COALESCED:-0}" = "1" ]; then
      test_result="${BOSS_SUITE_LOCK_ADOPTED_RESULT:-fail}"
      test_log="${BOSS_SUITE_LOCK_ADOPTED_LOG:-}"
      [ -n "$test_log" ] || test_log="/dev/null"
    else
      test_log="$(test_log_file "$change" review)"
      [ -n "$test_log" ] || test_log="/dev/null"
      # Close the suite-lock fd in the command-substitution shell too: if the
      # boss is killed during the test, a surviving substitution shell must not
      # keep the flock held.
      test_result="$(exec 9>&-; test_gate_run "$review_root" "$test_cmd" "$test_timeout" "$test_log")"
      case "$test_result" in
        pass) test_exit=0 ;;
        timeout) test_exit=124 ;;
        *) test_exit=1 ;;
      esac
      suite_lock_record_result "$test_result" "$test_exit" "$test_log" \
        "$(test_output_tail "$test_log" 20 2>/dev/null || true)"
      suite_lock_release
    fi
    test_count="$(test_executed_count "$test_log")"
  fi

  local changed_files diff_stat
  changed_files="$(git -C "$review_root" status --short 2>/dev/null || true)"
  diff_stat="$(git -C "$review_root" diff --stat 2>/dev/null || true)"

  local base_head="" commits="" diff_stat_range="" foreign_commits="" foreign_count=0
  local expected_name expected_email commit_details commit_policy="explorer" violations="[]"
  if [ -n "$state_file" ] && [ -f "$state_file" ]; then
    commit_policy="$(state_commit_policy "$state_file")"
  fi
  if [ -n "$state_file" ] && [ -f "$state_file" ]; then
    base_head="$(git_range_base "$review_root" "$(jq -r '.base_head // empty' "$state_file")")"
  fi
  if [ -n "$base_head" ]; then
    commits="$(git -C "$review_root" log --oneline "$base_head..HEAD" 2>/dev/null || true)"
    diff_stat_range="$(git -C "$review_root" diff --stat "$base_head..HEAD" 2>/dev/null || true)"
    expected_name="$(git -C "$review_root" config user.name 2>/dev/null || true)"
    expected_email="$(git -C "$review_root" config user.email 2>/dev/null || true)"
    if [ -n "$expected_name" ] || [ -n "$expected_email" ]; then
      commit_details="$(git -C "$review_root" log --format='%H%x09%an%x09%ae%x09%s' "$base_head..HEAD" 2>/dev/null || true)"
      foreign_commits="$(printf '%s\n' "$commit_details" | awk -F '\t' -v n="$expected_name" -v e="$expected_email" \
        'NF >= 4 && ((n != "" && $2 != n) || (e != "" && $3 != e)) { print $1 "\t" $2 " <" $3 ">\t" $4 }')"
      foreign_count="$(printf '%s' "$foreign_commits" | grep -c . 2>/dev/null || true)"
    fi
  fi
  if [ "$commit_policy" = "explorer" ]; then
    violations="$(printf '%s' "$commits" | jq -Rsc 'split("\n") | map(select(length > 0))')"
  fi

  # Merge overlap backstop: compare this worktree's changed files with those of
  # the other running, parked and test-failed worktrees of the same project.
  # The runtime never merges, rebases or resolves; the Explorer decides.
  local overlaps="[]" current_files overlap_rows="[]"
  local holder holder_change holder_wt holder_base holder_files ofile
  current_files="$(changed_files_of "$review_root" "$base_head" | sort -u)"
  if [ -n "$current_files" ] && [ -n "$state_file" ] && [ -f "$state_file" ]; then
    while IFS= read -r holder; do
      [ -n "$holder" ] || continue
      holder_change="$(printf '%s' "$holder" | jq -r '.change')"
      holder_wt="$(printf '%s' "$holder" | jq -r '.worktree // empty')"
      [ -n "$holder_wt" ] && [ -d "$holder_wt" ] || continue
      holder_base="$(jq -r '.base_head // empty' "$(printf '%s' "$holder" | jq -r '.state_file')" 2>/dev/null || true)"
      holder_files="$(changed_files_of "$holder_wt" "$holder_base" | sort -u)"
      while IFS= read -r ofile; do
        [ -n "$ofile" ] || continue
        printf '%s\n' "$current_files" | grep -Fxq -- "$ofile" || continue
        overlap_rows="$(printf '%s' "$overlap_rows" | jq -c --arg f "$ofile" --arg c "$holder_change" \
          '. + [{file: $f, change: $c}]')"
      done <<<"$holder_files"
    done < <(lock_holders "$project" "$state_file" | jq -c '.[]')
    overlaps="$(printf '%s' "$overlap_rows" | jq -c --arg cur "$change" \
      'group_by(.file) | map({file: .[0].file, changes: ([$cur] + map(.change) | unique)})')"
  fi

  local summary
  summary=""
  if [ -n "$state_file" ] && [ -f "$state_file" ]; then
    summary="$(jq -r '.summary // empty' "$state_file")"
  fi
  [ -n "$summary" ] || summary="$(last_event_field "$ev" summary summary)"

  local inbox_pending
  inbox_pending="$(inbox_count "$project" "$change")"

  local retriggers blocked_count waiter_lost duration_s note started_at started_epoch
  retriggers="$(event_count_since_dispatch "$ev" retrigger)"
  blocked_count="$(event_count_since_dispatch "$ev" blocked)"
  waiter_lost=false
  [ "$(event_count_since_dispatch "$ev" lost)" -gt 0 ] && waiter_lost=true
  note=""
  duration_s=null
  if [ -n "$state_file" ] && [ -f "$state_file" ]; then
    note="$(jq -r '.note // ""' "$state_file")"
    started_at="$(jq -r '.started_at // ""' "$state_file")"
    if [ -n "$started_at" ]; then
      started_epoch="$(epoch_of_iso "$started_at")"
      [ -n "$started_epoch" ] && duration_s=$(( $(date +%s) - started_epoch ))
    fi
  fi

  local lessons_global_json lessons_project_json gfile pfile
  lessons_global_json="[]"
  lessons_project_json="[]"
  gfile="$(lessons_global_path 2>/dev/null || true)"
  pfile="$(lessons_project_path "$project" 2>/dev/null || true)"
  [ -n "$gfile" ] && lessons_global_json="$(lessons_active_json "$gfile")"
  [ -n "$pfile" ] && lessons_project_json="$(lessons_active_json "$pfile")"

  local json
  json="$(jq -n \
    --arg change "$change" --arg project "$project" \
    --argjson tasks "$tasks_json" --arg validate "$validate_result" \
    --arg test_result "$test_result" --arg test_cmd "$test_cmd" \
    --argjson test_timeout "$test_timeout" --arg test_log "$test_log" \
    --arg test_count "$test_count" \
    --argjson changed_files "$(printf '%s' "$changed_files" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
    --argjson diff_stat "$(printf '%s' "$diff_stat" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
    --arg base_head "$base_head" \
    --argjson commits "$(printf '%s' "$commits" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
    --argjson diff_stat_range "$(printf '%s' "$diff_stat_range" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
    --argjson foreign_commits "$(printf '%s' "$foreign_commits" | jq -Rsc 'split("\n") | map(select(length > 0))')" \
    --argjson foreign_count "$foreign_count" --arg commit_policy "$commit_policy" \
    --argjson violations "$violations" \
    --arg summary "$summary" \
    --argjson lessons_global "$lessons_global_json" --argjson lessons_project "$lessons_project_json" \
    --argjson retriggers "$retriggers" --argjson blocked_count "$blocked_count" \
    --argjson waiter_lost "$waiter_lost" --argjson duration_s "$duration_s" --arg note "$note" \
    --argjson inbox_pending "$inbox_pending" \
    --arg boss "$boss" --arg boss_pane "$boss_pane" \
    --argjson boss_reachable "$boss_reachable" --argjson boss_name_ok "$boss_name_ok" \
    --arg events_file "$events_file" --argjson wake_plan "$wake_plan" \
    --argjson wake_target "$wake_target" --argjson last_wake "$last_wake" \
    --arg worktree "$worktree" --arg branch "$branch" --arg worktree_workspace "$worktree_workspace" \
    --arg merge_state "$merge_state" --argjson merged "$merged" --arg merge_test "$merge_test" \
    --argjson kept "$kept" --argjson overlaps "$overlaps" --argjson model "$model_json" \
    '{change: $change, project: $project, summary: (if $summary == "" then null else $summary end),
      model: $model,
      worktree: (if $worktree == "" then null else $worktree end),
      branch: (if $branch == "" then null else $branch end),
      worktree_workspace: (if $worktree_workspace == "" then null else $worktree_workspace end),
      merge_state: $merge_state, merged: $merged, merge_test: $merge_test, kept: $kept,
      overlaps: $overlaps,
      boss: (if $boss == "" then null else $boss end),
      boss_pane: (if $boss_pane == "" then null else $boss_pane end),
      boss_reachable: $boss_reachable, boss_name_ok: $boss_name_ok,
      events_file: $events_file, wake_plan: $wake_plan, wake_target: $wake_target,
      last_wake: $last_wake,
      inbox_pending: $inbox_pending,
      lessons: {global: $lessons_global, project: $lessons_project},
      quality: {tasks: $tasks, validate: $validate,
        tests: {result: $test_result, command: (if $test_cmd == "" then null else $test_cmd end),
          timeout_s: $test_timeout, log: (if $test_log == "" then null else $test_log end),
          executed: (if $test_count == "" then null else ($test_count | tonumber? // null) end),
          zero: (if $test_count == "0" then true else false end)},
        git: {base_head: (if $base_head == "" then null else $base_head end),
          commits: $commits, diff_stat_range: $diff_stat_range,
          commit_policy: $commit_policy,
          foreign_commits: $foreign_commits,
          changed_files: $changed_files, diff_stat: $diff_stat}},
      friction: {retriggers: $retriggers, blocked_count: $blocked_count,
        waiter_lost: $waiter_lost, foreign_commits: $foreign_count,
        commit_policy_violations: $violations,
        duration_s: $duration_s, note: (if $note == "" then null else $note end)}}')"

  if [ "$json_only" -eq 1 ]; then
    printf '%s\n' "$json"
    return 0
  fi

  printf 'change: %s\n' "$change"
  printf 'project: %s\n' "$project"
  printf '%s\n' "$model_json" | jq -r '
    if .status == "unknown" then "model: unknown (older state)"
    else "model: " + (.declared // "unpinned") + " (" + .status + ")"
      + (if (.effort_declared // "") != "" then ", effort " + .effort_declared else "" end)
      + (if (.billing // "") != "" then ", " + .billing else "" end)
      + " -- confirmed: " + (.confirmed // "none")
      + (if (.effort_confirmed // "") != "" then " (effort " + .effort_confirmed + ")" else "" end)
      + ", source " + (.source // "none")
      + (if (.cost_usd // null) != null then ", cost " + (.cost_usd | tostring) + " USD"
         elif (.billing // "") == "quota" then ", quota"
         else ", cost unknown" end)
    end'
  if [ -n "$worktree" ]; then
    printf 'worktree: %s\n' "$worktree"
    printf 'branch: %s\n' "${branch:-unknown}"
  fi
  printf 'merge: %s (merged: %s, test: %s)\n' "$merge_state" "$merged" "$merge_test"
  if [ "$test_result" = "fail" ] || [ "$test_result" = "timeout" ]; then
    printf 'tests: %s (%ss) -- log: %s\n' "$test_result" "$test_timeout" "$test_log"
  fi
  printf '%s' "$overlaps" | jq -r '.[] | "overlap: \(.file) (changes: \(.changes | join(", ")))"'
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
  if [ "$inbox_pending" -gt 0 ]; then
    printf 'inbox: %s pending -- boss inbox\n' "$inbox_pending"
  fi
  printf 'validate: %s\n' "$validate_result"
  if [ -n "$test_count" ] && [ "$test_count" = "0" ]; then
    printf 'tests: %s -- 0 tests executed; treat the gate as not run\n' "$test_result"
  elif [ -n "$test_count" ]; then
    printf 'tests (%s): %s (%s executed)\n' "${test_cmd:-command}" "$test_result" "$test_count"
  elif [ -n "$test_cmd" ]; then
    printf 'tests (%s): %s\n' "$test_cmd" "$test_result"
  else
    printf 'tests: %s (no standard command recognized)\n' "$test_result"
  fi
  printf 'friction: %s retrigger(s), %s blocked, waiter_lost=%s, foreign commits=%s, commit policy=%s\n' \
    "$retriggers" "$blocked_count" "$waiter_lost" "$foreign_count" "$commit_policy"
  if [ "$(printf '%s' "$violations" | jq 'length')" -gt 0 ]; then
    printf 'commit-policy violations (explorer expects no commits):\n%s\n' \
      "$(printf '%s' "$violations" | jq -r 'join("\n")')"
  fi
  if [ -n "$foreign_commits" ]; then
    printf 'foreign-author commits:\n%s\n' "$foreign_commits"
  fi
  if [ "$(printf '%s' "$lessons_global_json" | jq 'length')" -gt 0 ]; then
    printf 'lessons (global):\n%s\n' "$(printf '%s' "$lessons_global_json" | jq -r 'join("\n")')"
  fi
  if [ "$(printf '%s' "$lessons_project_json" | jq 'length')" -gt 0 ]; then
    printf 'lessons (project):\n%s\n' "$(printf '%s' "$lessons_project_json" | jq -r 'join("\n")')"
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
  printf '%s\n' "$json"
}

# -------------------------------------------------------------------- wait ---

# ensure_waiter <state-file> -- start a waiter unless one is alive; prints
# "<pid> running|started".
tasks_file_for() {
  local project="$1" change="$2" f
  f="$project/openspec/changes/$change/tasks.md"
  if [ -f "$f" ]; then
    printf '%s\n' "$f"
    return 0
  fi
  f="$(ls "$project"/openspec/changes/archive/*-"$change"/tasks.md 2>/dev/null | sed -n '1p')"
  [ -n "$f" ] && printf '%s\n' "$f"
}

# record_finish_lesson <project> <text> <scope> -- append a verified lesson and
# print its JSON description. A write error never blocks the finish.
record_finish_lesson() {
  local project="$1" text="$2" scope="$3" file
  [ -n "$text" ] || { printf 'null\n'; return 0; }
  if [ "$scope" = "global" ]; then
    file="$(lessons_global_path 2>/dev/null || true)"
  else
    file="$(lessons_project_path "$project" 2>/dev/null || true)"
  fi
  if [ -z "$file" ]; then
    log "warning: could not record lesson: cannot resolve $scope lessons path"
    jq -nc --arg s "$scope" '{scope: $s, path: null, error: "cannot resolve lessons path"}'
  elif lesson_append "$file" "$text"; then
    log "finish: recorded $scope lesson in $file"
    jq -nc --arg s "$scope" --arg p "$file" '{scope: $s, path: $p}'
  else
    log "warning: could not record $scope lesson in $file"
    jq -nc --arg s "$scope" --arg p "$file" '{scope: $s, path: $p, error: "cannot write lessons file"}'
  fi
}

# finish_worktree <change> <project> <state-file> <worktree> <branch> <commit-
# policy> <keep> <no-merge> <lesson-text> <lesson-scope> -- the isolated finish:
# verify, merge into the base, test the merged base and clean up. Calls die_json
# for a dirty base/worktree, a conflict or a red integration test, always
# leaving the worktree and state intact in those cases.
