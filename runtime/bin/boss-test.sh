#!/usr/bin/env bash
# boss-test -- part of the boss runtime, sourced by bin/boss after boss-lib.sh.
# Contains only function definitions; nothing runs when this file is sourced.
# shellcheck disable=SC2034  # this file defines globals the other runtime files read.

# suite_test_project_base [<name|path>] -- resolve the base project for
# 'boss test'. A path that is a recorded apply worktree maps to the apply's
# base project, so running from inside a worktree still finds the registry
# project and its test configuration.
suite_test_project_base() {
  local name="${1:-}" project f wt
  project="$(resolve_project "$name")" || return 1
  if [ -d "$BOSS_APPLIES_DIR" ]; then
    for f in "$BOSS_APPLIES_DIR"/*.json; do
      [ -f "$f" ] || continue
      wt="$(jq -r '.worktree // empty' "$f" 2>/dev/null || true)"
      [ -n "$wt" ] || continue
      if [ "$(canonical_path "$wt")" = "$project" ]; then
        jq -r '.project' "$f"
        return 0
      fi
    done
  fi
  printf '%s\n' "$project"
}

# suite_test_find_state <change> <project> -- the apply state file for change
# in project, or empty when no apply is recorded there. Unlike find_state_file
# it does not abort: a change without a live apply is tested in the checkout.
suite_test_find_state() {
  local change="$1" project="$2" norm f
  norm="$(normalize_name "$change")"
  for f in "$BOSS_APPLIES_DIR"/*-"$norm".json; do
    [ -f "$f" ] || continue
    if [ "$(jq -r '.project // empty' "$f" 2>/dev/null || true)" = "$project" ]; then
      printf '%s\n' "$f"
      return 0
    fi
  done
  return 0
}

# cmd_test [<change>] [--project <name|path>] [--json] -- run the configured
# or detected project test command in the apply's live worktree (or the
# project checkout) under the shared suite lock, streaming output to the
# caller. Needs no Herdr claim. Exit code: 0 pass, 1 fail, 124 timeout.
cmd_test() {
  ensure_config
  local change="" project_name="" json_only=0 arg
  while [ $# -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in
      --project) project_name="${1:-}"; shift ;;
      --json) json_only=1 ;;
      -h|--help) usage ;;
      --*) usage_error "unknown option: $arg" ;;
      *) if [ -z "$change" ]; then change="$arg"; else usage_error "unexpected argument: $arg"; fi ;;
    esac
  done

  local project root state_file worktree=""
  project="$(suite_test_project_base "$project_name")" || exit 1
  root="$project"
  if [ -n "$change" ]; then
    state_file="$(suite_test_find_state "$change" "$project")"
    if [ -n "$state_file" ]; then
      worktree="$(jq -r '.worktree // empty' "$state_file" 2>/dev/null || true)"
      if [ -n "$worktree" ]; then
        [ -d "$worktree" ] \
          || die_json "worktree_missing" "the recorded worktree $worktree for '$change' is missing; do not fall back to the base checkout"
        root="$worktree"
      fi
    fi
  fi
  root="$(canonical_path "$root")"

  local test_cmd test_timeout
  test_cmd="$(config_test_command "$project")"
  [ -n "$test_cmd" ] || test_cmd="$(detect_test_command "$root")"
  [ -n "$test_cmd" ] \
    || die_json "test_command_missing" "no test command configured or detected for $root (project $project)"
  test_timeout="$(config_test_timeout "$project")"

  local lock_enabled=false lock_path="" lock_timeout="${BOSS_SUITE_LOCK_TIMEOUT_S:-3600}"
  case "$lock_timeout" in ''|*[!0-9]*) lock_timeout=3600 ;; esac
  if suite_lock_enabled; then
    lock_enabled=true
    lock_path="$(suite_lock_path)"
  fi
  suite_lock_acquire "$project" "$change" "$test_cmd" "$lock_timeout"

  local log rc result exit_code
  log="$(test_log_file "${change:-project}" test)"
  [ -n "$log" ] || log="/dev/null"
  if [ "$json_only" -eq 1 ]; then
    ( cd "$root" && exec 9>&-; run_with_deadline "$test_timeout" bash -c "$test_cmd" ) 2>&1 \
      | tee "$log" 9>&- >&2
    rc="${PIPESTATUS[0]}"
  else
    ( cd "$root" && exec 9>&-; run_with_deadline "$test_timeout" bash -c "$test_cmd" ) 2>&1 \
      | tee "$log" 9>&-
    rc="${PIPESTATUS[0]}"
  fi
  suite_lock_release

  case "$rc" in
    0) result="pass"; exit_code=0 ;;
    124) result="timeout"; exit_code=124 ;;
    *) result="fail"; exit_code=1 ;;
  esac

  if [ "$json_only" -eq 1 ]; then
    jq -n --arg result "$result" --arg command "$test_cmd" --arg root "$root" \
      --arg project "$project" --arg change "$change" --arg log "$log" \
      --argjson timeout_s "$test_timeout" --argjson exit_code "$exit_code" \
      --argjson enabled "$lock_enabled" --arg lock_path "$lock_path" \
      --argjson wait_timeout_s "$lock_timeout" \
      '{result: $result, command: $command, root: $root, project: $project,
        change: (if $change == "" then null else $change end),
        log: $log, timeout_s: $timeout_s, exit_code: $exit_code,
        lock: {enabled: $enabled, acquired: $enabled,
               path: (if $lock_path == "" then null else $lock_path end),
               wait_timeout_s: $wait_timeout_s}}'
  fi
  return "$exit_code"
}
