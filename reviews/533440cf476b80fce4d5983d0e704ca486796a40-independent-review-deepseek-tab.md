# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `533440cf476b80fce4d5983d0e704ca486796a40` (the round-6 fix commit for `boss-autonomous-loop`) against base `cc58c27`, including the full committed change (`57866b7..533440c`), the round-1 to round-6 reviews, proposal, design, all spec deltas and main specs, `tasks.md`, `tests/run.sh`, `boss/SKILL.md`, README, CHANGELOG, installer/wrappers, and the runtime shell/Python modules. There is no repository-local `AGENTS.md`; I read `/home/ps/.config/opencode/AGENTS.md` (its commit-time `osv-scanner` rule does not apply to this read-only review). I made no code edits or commits; probes ran in temporary directories and were removed; the working tree was clean before writing these review files.

## Findings

### P3 - The apply worker tab is never closed after archive when a newer worker (review) overwrote the single `.worker` pointer

`runtime/bin/boss-lib.sh:1098-1106` (also `runtime/bin/boss-apply.sh:25-31, 236-243, 299-304`, `runtime/bin/boss-review.sh:84`, `runtime/bin/boss-run.sh:570`, `tests/run.sh:963-980`)

- `close_worker_tabs` only inspects three state slots: `.worker`, `.review_worker` and `.plan_worker` (`boss-lib.sh:1102-1105`). `record_worker_state` stores the apply worker under `.workers.apply` but has no dedicated apply pointer, and every role overwrites `.worker = $w` (`boss-apply.sh:25-31`). In a review-enabled change the worker order is plan -> apply -> review, so at archive time `.worker` and `.review_worker` are both the review worker while the apply tab is only reachable through `.workers.apply`.
- Reproduced with the test stubs in a temporary project (`plan = "codex"`, `apply = "opencode"`, `review = "claude"`, one queued change, `HERDR_APPLY_EDIT_FILE` unset):
  ```text
  tab create ... --label plan-probe-change
  tab create ... --label probe-change
  tab create ... --label review-probe-change
  tab close tab-review-probe-change
  tab close tab-review-probe-change
  tab close tab-plan-probe-change
  ```
  `tab close tab-probe-change` (the apply tab recorded as `workers.apply.tab_id`) is never issued, and the review tab is closed twice. Every archived review-enabled change leaks one idle apply tab in the Herdr workspace, and a re-dispatched change with the same agent name could collide with the leaked tab.
- `close_worker_tabs` runs before the archive state reset (`boss-run.sh:570` before `574-592`), so iterating all `.workers` entries there would see the apply worker. Fix by closing the deduplicated tab ids of all `.workers` values (plus the existing fallbacks), or add an explicit apply-worker pointer, and add a test asserting every started worker tab is closed exactly once after archive. The suite has no `tab close` assertions; the stub only logs them (`tests/run.sh:202-204`).

### P3 - Unvalidated `BOSS_TEST_TIMEOUT_S` override produces empty `boss test` output with exit 0 and breaks the test-gate JSON contract

`runtime/bin/boss-lib.sh:422-425` (also `runtime/bin/boss-lib.sh:420-436, 1640-1649`, `runtime/bin/boss-run.sh:430-431`)

- `config_test_timeout` returns a non-empty `BOSS_TEST_TIMEOUT_S` environment override verbatim at lines 422-425, before the positive-integer validation that the project-config path applies at 427-435. `test_gate_execute` then passes it to `jq --argjson timeout_s "$timeout"` (`1642`), which fails for a non-numeric value.
- Reproduced in a temporary project with a green command (`echo 2 passed, 0 failed`): `BOSS_TEST_TIMEOUT_S=abc boss test --project <p> --json` exited **0**, printed nothing on stdout, and wrote `jq: invalid JSON text passed to --argjson` to stderr. With the failing default test command it exited 1 with the same empty output. In `boss run`, empty `test_out` makes the loop die with `test_gate_failed` (`boss-run.sh:430-431`) even though the test command passed.
- Validate the environment override with the same positive-integer rule as `tests.timeout_s` (or reject it with `invalid_test_timeout`), and add a fixture for a malformed override. Related unvalidated numeric env overrides (`BOSS_MAX_APPLY_FIX_ROUNDS`, `BOSS_MAX_REVIEW_ROUNDS`) are used in `[ -ge ] 2>/dev/null` and silently disable the round cap when non-numeric, but they are undocumented internal knobs rather than a config-/JSON-contract path.

## Round-6 finding verification

- **12.1 (P2) stale adoptable baseline after a finish snapshot error:** fixed. A failed finish snapshot now replaces `turn_baseline` with `{error, ownership_unknown: true, owned, owned_fingerprints}` (`runtime/bin/boss-lib.sh:1915-1930`); `dirty_guard_check_and_pause` checks `.active.turn_baseline.error` first and pauses `snapshot_error` with the diagnostic (`runtime/bin/boss-run.sh:44-50`); the marker is cleared only when a later non-exempt working-tree snapshot succeeds and is empty (`boss-lib.sh:1906-1913`). Fixture 12b (`tests/run.sh:1452-1495`) reproduces the finish failure, a resume and an operator edit, and asserts no adoption/commit; most of its checks fail the pre-fix code (which kept the normal pre-turn baseline and adopted both `op.txt` and `src.txt` on resume). Residual: the marker clears only when the non-exempt tree is completely clean, so a transient snapshot failure with pre-existing owned edits requires the operator to commit/stash before resume; that is fail-closed, not a data-safety bug.
- **12.2 (P3) duplicate `paused paused on resume`:** fixed. The resume call now passes `on resume` (`runtime/bin/boss-run.sh:240`), `pause_change` adds the single `paused ` prefix (`boss-run.sh:35`), and the suite asserts both the intended phrase and the absence of `paused paused` (`tests/run.sh:1247-1248`).
- **12.3 (P3) `__snapshot_error__` sentinel collision:** fixed. `worker_dirty_snapshot_json` now returns `{"ok":true,"paths":{...}}` or `{"ok":false,"error":"..."}` (`boss-lib.sh:1740-1811`); all callers (`dirty_unowned_paths_json`, `state_begin_worker_turn`, `state_finish_worker_turn`) test `.ok` and extract `.paths`/`.error`; no remaining `__snapshot_error__` references exist in runtime code. Fixture 12a (`tests/run.sh:1437-1450`) with an untracked file literally named `__snapshot_error__` asserts `dirty_workspace`, no error field, path reported; the old sentinel fails outcome/error/path checks.

## Assertion audit (new/changed tests)

| New/changed checks | What can fail them | Remaining gaps |
| --- | --- | --- |
| 12a snapshot-name (`tests/run.sh:1437-1450`): outcome `dirty_workspace`, no error field, active null, not archived, path reported, file kept | Old sentinel produced `snapshot_error` and an SHA-1 error field, so outcome/error/path fail old code; file/active/archived checks are guards | Does not check the reported path is the exact file key beyond `index`; does not test a dirty file named `ok` or `paths` (wrapper makes those safe) |
| 12b finish-snap (`tests/run.sh:1452-1495`): first run outcome `snapshot_error`, active kept, not archived, error/ownership marker, worker edit not adopted; resume after operator edit pauses `snapshot_error`, diagnostic `ownership unknown`, edit kept/not adopted, nothing merged/on branch | Old code left the normal baseline, so the marker/ownership assertions fail and the resume run adopts/archives both edits (outcome/diagnostic/merge/branch checks fail) | Does not test marker clearing after a clean tree; does not cover a marker with pre-existing owned paths; the PATH git wrapper fails every argument called `status`, broader than the snapshot helper |
| Resume journal wording (`tests/run.sh:1247-1248`): contains `paused on resume: unrelated ...`, excludes `paused paused` | The exclusion fails the old duplicate wording; the contains assertion alone would pass old code | Does not assert the snapshot-error journal wording variant |
| Whole suite | Existing lifecycle/guard tests all pass; no test asserts worker tab cleanup | No assertion on `tab close` calls (the stub only logs them), so the apply-tab leak above is uncaught; no invalid numeric-env fixture |

## Validation notes

- `./tests/run.sh`: **481 passed, 0 failed** (openspec CLI present, so the real archive dry-run block ran; final archived specs `boss-autonomous-loop boss-project-config boss-skill codex-native-runner`).
- `openspec validate --all --strict`: **14 passed, 0 failed** (1 pre-existing INFO on active `runner-model-selection` acp-runner MODIFIED targeting a missing requirement).
- `bash -n runtime/bin/* install.sh scripts/*.sh tests/run.sh`: clean; `python3 -m py_compile runtime/lib/*.py`: clean (`__pycache__` removed); `shellcheck -S warning runtime/bin/* install.sh tests/run.sh`: clean; `scripts/runtime-manifest.sh --verify`: 11 files match; `scripts/gen-commands.sh --check`: current; `git diff --check cc58c27..HEAD`: clean.
- `scripts/check-generated.sh` fails in this environment because the installed openspec 2.4.1 would add `.agents/...` and rewrite the instruction files; this change touches none of those files, so it is pre-existing tool-version drift, not a change finding.
- Probes were run in temporary projects and removed; the repository working tree was clean before writing these files.

## Minor observations (not separate findings)

- Long-standing accepted gaps remain from earlier rounds: `README.md:1` is still titled `# vision-skill`; `boss doctor --fix` is parsed and ignored (`runtime/bin/boss-doctor.sh:21`); `boss run` accepts and ignores `--json` (always emits JSON); `README.md:134` documents and `boss-lib.sh:333` validates a runner `commit` policy that no runtime code reads (`compose_apply_prompt` always says do not commit); `ensure_project_ignores` (`boss-lib.sh:1254-1261`) appends without ensuring a trailing newline; malformed `models` shapes still bypass validation because the jq program ends with `2>/dev/null || true` (`boss-lib.sh:388-405`); `suite_lock_state_json` calls `suite_lock_enabled_for ""` so doctor ignores project `[tests] suite_lock = false`; `boss queue next` selects an active item before pending (`boss_state.py:132-139`); `review_worker_turn` overwrites `.last_review` after `verify_worker_model` without `effort_status` (`boss-review.sh:98-122`); active changes `artifact-writing-rules`, `plan-model-triangle`, `runner-model-selection` and `test-timeout-budget` keep deltas targeting retired capabilities.
- `git_unrelated_dirty_paths` (`boss-lib.sh:1721-1738`) is unused dead code after the dirty guard moved to `dirty_guard_result_json`.
- Round-6 marker resolution: because the marker clears only on an empty non-exempt tree and guards pause before any worker turn, an operator whose tree holds pre-existing owned edits after a transient snapshot error must commit/stash them and rerun before ownership is considered known again; this is conservative and fail-closed, so not reported as a finding.
