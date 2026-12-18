# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `8e7e696f09c4e4f18c3a41a8b6a64f51bdf49d95` (the round-5 fix commit for `boss-autonomous-loop`) against base `cc58c27`, including the full committed change (`57866b7..8e7e696`), the round-1 to round-5 reviews, proposal, design, all spec deltas and main specs, `tasks.md`, `tests/run.sh`, `boss/SKILL.md`, README, CHANGELOG, installer/wrappers, and the runtime shell/Python modules. There is no repository-local `AGENTS.md`; I read `/home/ps/.config/opencode/AGENTS.md` (its commit-time `osv-scanner` rule does not apply to this read-only review). I made no code edits or commits; probes ran in temporary directories and were removed; the working tree was clean before writing these review files.

## Findings

### P2 - Snapshot failure in `state_finish_worker_turn` leaves a stale adoptable baseline, so a later resume attributes operator edits to the worker and commits them

`runtime/bin/boss-lib.sh:1911-1914` (also `runtime/bin/boss-lib.sh:1882-1891`, `1894-1899`, `runtime/bin/boss-run.sh:227`, `runtime/bin/boss-run.sh:468-476`, `tests/run.sh:1397-1430`)

- Round 5 changed `state_finish_worker_turn` so that when the current working-tree snapshot errors, it returns without clearing `.active.turn_baseline` (`boss-lib.sh:1911-1914`), with the comment that snapshot errors are left fail-closed (`1894-1899`). The baseline kept is the ordinary pre-turn baseline `{dirty, owned, owned_fingerprints}` written by `state_begin_worker_turn` (`boss-lib.sh:1882-1891`).
- The run continues after the failed finish. The pre-commit/pre-archive guard then either pauses with `snapshot_error` (snapshot still failing) or with `dirty_workspace` (snapshot recovered; the worker's edits are not in `owned_paths` because finish failed to attribute them).
- On the next `boss run`/`boss resume`, `cmd_run` calls `state_finish_worker_turn` at `runtime/bin/boss-run.sh:227` before the resume guard. With git working again, that stale baseline compares the current tree with the pre-turn tree and records **every** path changed since then as worker-owned. Any operator edit made while the run was paused is therefore adopted into `.active.owned_paths`, the guard sees it as owned, and `git_commit_all` (`boss-run.sh:468-476`) commits and merges it.
- Reproduced in temporary projects:
  1. With a baseline `{dirty:{}, owned:[], owned_fingerprints:{}}` and worker edit to `src.txt`, calling `state_finish_worker_turn` with a PATH wrapper whose `git status` exits 1 left `.active.turn_baseline` intact. After adding an operator edit to `op.txt` and restoring git, the next `state_finish_worker_turn` wrote `owned_paths:["op.txt","src.txt"]` and fingerprints for both.
  2. From that resulting active state, `boss run --once --json` returned `outcome:finished`, `archived:1`, and `git show master:op.txt` returned `operator-edit`; both the worker and operator edits were committed and merged.
- Round-5 fixture 11j (`tests/run.sh:1397-1430`) only covers the no-active-change guard and `boss dispatch`; it has no worker-turn begin/finish snapshot failure and no resume of an active change, so it cannot catch this. A failed finish snapshot should not leave a baseline that a later resume will adopt: mark it as an error/ownership-unknown baseline (as `state_begin_worker_turn` does at `boss-lib.sh:1867-1880`) and make guards pause diagnostically until the operator resolves it; add a fixture with a finish snapshot failure, a pause, an operator edit and a resume.

### P3 - Resume pause journals the duplicate wording "paused paused on resume"

`runtime/bin/boss-run.sh:234` (also `runtime/bin/boss-run.sh:35`, `53`, `68`)

- `cmd_run` passes the context `"paused on resume"` to `dirty_guard_check_and_pause` at `boss-run.sh:234`. For an active change the helper calls `pause_change` (`boss-run.sh:53`, `68`), and `pause_change` itself prefixes the journal line with `"paused "` (`boss-run.sh:35`).
- Reproduced in a temporary project with an active change and an operator edit; `.boss/journal.md` contained:
  `paused paused on resume: unrelated uncommitted files in the checkout; active change c1 phase test`
  The snapshot-error variant has the same duplicate prefix (`paused paused on resume: working-tree snapshot failed: ...`). The previous initial-resume journal line was `paused on resume: ...`.
- Pass a context without the leading `paused` (for example `on resume`) or make `pause_change` not add the prefix when the caller already supplies one.

### P3 - The snapshot error sentinel collides with a legitimate dirty file named `__snapshot_error__`

`runtime/bin/boss-lib.sh:1751-1752` (also `boss-lib.sh:1787-1802`, `1824`, `1867`, `1912`)

- `worker_dirty_snapshot_json` returns a successful snapshot as a map of dirty path to fingerprint and returns a snapshot error as an object with the same key namespace (`{"__snapshot_error__": "..."}`). Callers detect an error only with `has("__snapshot_error__")` (`boss-lib.sh:1824`, `1867`, `1912`).
- A project with a dirty or untracked file literally named `__snapshot_error__` produces a successful snapshot `{"__snapshot_error__":"<sha1>"}` that is treated as an error. Reproduced with an untracked `__snapshot_error__` file: `boss run --once --json` returned `outcome:snapshot_error` and `last_result.error` was the file's SHA-1 `6fcf9dfbd479ed82697fee719b9f8c610a11ff2a` instead of a diagnostic, blocking the loop while that file is dirty.
- This fails closed, but the diagnostic is misleading and the project cannot run until the file is handled. Use a wrapper object (for example `{ok:true,paths:{...}}` vs `{error:...}`) or otherwise separate status from path keys.

## Round-5 finding verification

- **11.1 (P2) fail-open snapshot handling:** fixed for the guard call sites. `worker_dirty_snapshot_json` (`boss-lib.sh:1745-1812`) now checks the Python/git return codes, catches `OSError`, emits an error object on failure, decodes paths with `surrogateescape`, and validates the output as an object. `dirty_unowned_paths_json` (`1817-1841`) propagates `{"snapshot_error": ...}`; `dirty_guard_result_json` (`1845-1859`) types the result; `dirty_guard_check_and_pause` (`boss-run.sh:41-77`) pauses with `snapshot_error` and the diagnostic; `cmd_dispatch` (`boss-apply.sh:166-181`) uses the same guard and fails with `snapshot_error`; all four guards in `cmd_run` use it. The non-UTF-8 path is now reported instead of treating the tree as clean. The stale-baseline issue above is a remaining fail-open path around a different snapshot caller (`state_finish_worker_turn`).
- **Non-UTF-8 diagnostic precision:** jq converts the escaped lone surrogate emitted by Python (`\udcff`) to U+FFFD when parsing, so the reported path is `\uFFFD.txt` rather than the real byte name; fixture 11j only asserts `paths | length > 0`. This is a diagnostic precision limit, not a fail-open; two distinct non-UTF-8 byte names that map to the same U+FFFD key could also collide if their contents are identical.

## Assertion audit (new/changed tests)

| New/changed checks | What can fail them | Remaining gaps |
| --- | --- | --- |
| 11j non-UTF-8 dirty path (`tests/run.sh:1384-1395`): `outcome` dirty_workspace, active null, archived 0, paths non-empty, bytes kept | Old code raised `UnicodeDecodeError` under `text=True`, returned `{}` and proceeded to archive, so outcome/active/archived fail old code; path check catches an empty diagnostic; bytes check is a guard | Only checks `paths` length, not the exact path; does not assert a `dirty_workspace` pause on resume/commit/archive |
| 11j snapshot failure run (`tests/run.sh:1397-1426`): outcome snapshot_error, status paused, paused true, active null, archived 0, last_result status/error text, journal phrase, no change branch, queue pending | Old code ignored `git status` return code and treated `{}` as clean, so it would start/archive and fail outcome/status/active/archived/branch/queue checks; error/journal checks verify diagnostic propagation | Does not check `boss run` exit code; only the no-active-change path, not active resume/commit/archive or worker-turn snapshots |
| 11j dispatch snapshot failure (`tests/run.sh:1427-1430`): rc 1, `snapshot_error` token, git stderr text | Old dispatch used `git_unrelated_dirty_paths`, which suppressed the failing `git status`, saw no paths and proceeded with rc 0, so all three checks fail old code | Does not assert the dispatch JSON error shape/extra field |
| Existing lifecycle/dirty-guard fixtures (`tests/run.sh:1040-1380`) | Cover stop/resume/crash, dirty second change, resumed dirty, crash dirty, multi-change, stale ownership, owned edit during test gate, dispatch reset | No snapshot-failure fixture with an active change or worker turn; this is why the P2 above is uncaught |

## Validation notes

- `./tests/run.sh`: **459 passed, 0 failed** (openspec CLI present, so the real archive dry-run block ran; final archived specs `boss-autonomous-loop boss-project-config boss-skill codex-native-runner`).
- `openspec validate --all --strict`: **14 passed, 0 failed** (1 INFO on active `runner-model-selection` acp-runner MODIFIED delta targeting a missing requirement; pre-existing).
- `bash -n runtime/bin/* install.sh scripts/*.sh tests/run.sh`: clean; `python3 -m py_compile runtime/lib/*.py`: clean; `shellcheck -S warning`: clean; `scripts/runtime-manifest.sh --verify`: 11 files match; `scripts/gen-commands.sh --check`: current; `git diff --check cc58c27..HEAD`: clean.
- `scripts/check-generated.sh` fails in this environment because the installed openspec 2.4.1 would rewrite the 1.15-era `.opencode`/`.claude` instruction files (and add `.agents`); this change touches none of those files, so it is pre-existing tool-version drift, not a change finding.

## Minor observations (not separate findings)

- Long-standing accepted gaps remain from earlier rounds: README line 1 is still titled `# vision-skill`; `boss doctor --fix` is parsed and ignored (advertised in usage/README); `boss run` accepts and ignores `--json` (always emits JSON); `ensure_project_ignores` appends without ensuring a trailing newline; active changes `artifact-writing-rules`, `plan-model-triangle`, `runner-model-selection` and `test-timeout-budget` keep deltas targeting retired capabilities.
- `git_unrelated_dirty_paths` (`boss-lib.sh:1725-1738`) is now unused dead code after routing dispatch through `dirty_guard_result_json`.
- `review_worker_turn` (`boss-review.sh`) still overwrites `.last_review` after `verify_worker_model` without `effort_status`, so only `.model`/`model_verification` carry effort status for review.
- Crash-recovery residual remains accepted: a baseline captured before a worker turn attributes working-tree changes made during that turn or while the boss was dead to the worker.
- The snapshot failure fixtures rely on the `git` PATH wrapper matching the literal argument `status`; any future git call that uses `status` during the failure window is also failed, making the test slightly broader than the intended `worker_dirty_snapshot_json` path.
