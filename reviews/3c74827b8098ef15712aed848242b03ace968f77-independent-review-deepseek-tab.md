# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `3c74827b8098ef15712aed848242b03ace968f77` (the round-3 fix commit for `boss-autonomous-loop`) against base `cc58c27`, including the full committed change (`57866b7..3c74827`), the round-1 to round-3 reviews, proposal, design, all spec deltas and resulting main specs, `tasks.md`, `tests/run.sh`, `boss/SKILL.md`, README, CHANGELOG, installer/wrappers, and all runtime shell/Python modules. There is no repository-local `AGENTS.md`; I read `/home/ps/.config/opencode/AGENTS.md` (its commit-time `osv-scanner` rule does not apply to this read-only review). I made no code edits or commits; probes ran in temporary projects and were removed; the working tree was clean before writing these review files.

## Findings

### P2 - Operator edits to a worker-owned file before the commit are still swept into the apply commit and base branch
`runtime/bin/boss-lib.sh:1752` (also `runtime/bin/boss-lib.sh:1842`, `runtime/bin/boss-run.sh:442-453`, `tests/run.sh:1293-1310`)

- `dirty_unowned_paths_json` exempts dirty paths by path membership in `.active.owned_paths` only, and `state_finish_worker_turn` records only paths, never a fingerprint of the worker's output. Once a worker touches a file (for example tracked `src.txt`), any later content change to that path before the commit - including an operator edit during the test gate - passes the commit and archive guards.
- Reproduced on a clean temporary Git project with tracked `src.txt`, `HERDR_APPLY_EDIT_FILE=src.txt` and test command `sleep 3; echo 2 passed, 0 failed`: once `phase == test`, appending `operator mid test edit` to `src.txt` left the run finishing with `outcome: finished`, `archived: 1`, and `git show master:src.txt` containing `base / worker-edit / operator mid test edit`.
- That is the same silent-sweep class as the round-2/3 P2 findings and contradicts task 9.3's goal that later operator edits to previously touched files are not swept into a commit. The new post-commit fixture (`tests/run.sh:1293-1310`) only edits the file after commit, during review, so it cannot catch this pre-commit case.
- Store a fingerprint per owned path in `state_finish_worker_turn` and have `dirty_unowned_paths_json` treat an owned path whose current fingerprint differs from the worker-turn fingerprint as unowned (or require explicit adoption), and add a fixture that edits an owned file during the test gate.
- Related accepted residual: because crash recovery compares only the pre-turn baseline with the resumed tree, files edited during the worker turn or while the boss was dead are also adopted as worker-owned work.

### P3 - `boss dispatch` does not reset previous change state, so `dispatch --no-wait` and `status` report a stale confirmed model and last results
`runtime/bin/boss-apply.sh:190-210`, `runtime/bin/boss-apply.sh:248`, `runtime/bin/boss-run.sh:281-308`

- `cmd_dispatch` resets `.workers`, `.worker`, `.next_change` and `.active`, but not `.model`, `.last_test`, `.last_review`, `.apply_fix_rounds`, `.plan_worker`, `.review_worker` or `.derived_from_goal`, unlike `cmd_run`'s new-change reset.
- A completed/archived change leaves `.model`, `.last_test` and `.last_review` behind, and the dispatch output prefers that stale state (`model: ($state.model // $w.model)`).
- Reproduced: dispatched and archived `m1` with a readable Codex record (`.model.status: confirmed`), then `boss dispatch m2 --runner codex --no-wait`. The dispatch JSON reports `model.status: confirmed`, `model.actual: gpt-6.2-sol`, while `worker_model.status: pending` and `model_verification: null`. `boss status --json` also reports the old `model.status: confirmed` and `last_test.result: pass` for the new active change. With a different `--runner`, the previous harness's confirmed model is reported for the new worker.
- That contradicts the model-verification promise not to report confirmed without a readable record and leaves status attributing the previous change's test/review to the new one. Clear those fields the same way `cmd_run` does (at minimum `.model`, `.last_test`, `.last_review`) and add a dispatch-after-archive fixture that does not delete `.boss` first.

### P3 - `verify_worker_model` still emits contradictory effort fields for model-mismatch and unpinned runners
`runtime/bin/boss-lib.sh:1164-1168`, `runtime/bin/boss-lib.sh:1136-1139`, `runtime/lib/boss_model.py:591-596`, `runtime/lib/boss_model.py:666-668`, `tests/run.sh:899-907`, `tests/run.sh:923-945`

- Round 3 made `effort_status` independent of model status, but `effort_confirmed` is still gated on `$r.status == "confirmed"` (`boss-lib.sh:1164`). With the OpenCode mismatch fixture (API model `other/model`, variant `max`; declared `deepseek/deepseek-flash`, effort `max`; `tests/run.sh:901-907`) the dispatch JSON has `.model.status: mismatch`, `.model.effort_status: confirmed`, `.model.effort_actual: max`, but `.model.effort_confirmed: null`; raw `.model_verification.effort_status` is `confirmed`.
- Separately, for an unpinned runner with no effort declared (`tests/run.sh:923-945`), the raw verification result hardcodes `effort_status: unverifiable` (`boss-lib.sh:1136-1139`, `boss_model.py:666-668`) while the state jq re-derives `.model.effort_status` as `not_declared` from `$effort`/`$r.effort` (`boss-lib.sh:1165-1168`). A probe returned `.model_verification.effort_status: unverifiable` and `.model.effort_status: not_declared` in the same dispatch JSON.
- The new tests assert only `.effort_status` on the OpenCode mismatch fixture and do not assert effort_status on the unpinned fixture.
- Derive the state effort status from the raw result (or align the unpinned wording), set `effort_confirmed` whenever effort status is confirmed, and assert both fields.

## Round-3 findings verification

- **9.1 crash recovery owns worker edits (P2):** fixed for the reported SIGKILL-during-apply case; `state_begin_worker_turn` persists `turn_baseline` before `send_prompt` and `cmd_run` calls `state_finish_worker_turn` at startup. New fixture 11g kills after a tracked `src.txt` edit and resumes to `finished` with the edit merged. Residual: baseline-only attribution adopts changes made during the turn or while the boss was dead (see minor observations).
- **9.2 no adoption at stop/refresh (P2):** fixed; `state_refresh_owned_paths` is removed and `honor_stop` no longer snapshots dirty paths. Fixture 11f now creates `operator.txt` during the test phase before `boss stop` and asserts it is not adopted.
- **9.3 reset/clear `owned_paths` (P2):** fixed for post-commit stale ownership (`owned_paths` reset per turn and cleared after commit; fixture 11i fails the old code and passes). Residual before commit remains as the P2 finding above: same-turn content edits to an owned path during the test gate are still swept.
- **9.4 require `design.md` (P3):** fixed in both `artifacts_ready` and `artifacts_ready_json.ready`; fixture 9b (`HERDR_NO_DESIGN=1`) verifies `artifacts_missing`, phase `explore`, `ready=false`, no apply prompt, nothing archived.
- **9.5 independent `effort_status` (P3):** fixed in `confirm()`/`verify_worker_model` for model mismatch with matching effort (opencode pair at `tests/run.sh:906-907` would fail the old code), but the remaining contradictions above are a P3 finding.
- **9.6 stronger fixtures (P3):** 11f updated; 11g crash with worker edit, 11h mid-run operator file during the first change's test gate, 11i post-commit operator edit added; all pass and catch the pre-fix behavior they target. Gaps: during-test same-file edit, dispatch-after-archive stale state, unpinned effort assertion.

## Assertion audit (new/changed tests)

| New/changed checks | What can fail them | Remaining gaps |
| --- | --- | --- |
| Model codex mismatch (`tests/run.sh:891-892`) | `effort_status == mismatch` in state and raw | Old code also returned `mismatch` here (model other-model + effort low vs high); does not isolate the independence change. |
| Model claude mismatch (`tests/run.sh:899-900`) | `effort_status == unverifiable` in raw and state | Old code also returned `unverifiable` (missing effort); only an assertion guard. |
| Model opencode mismatch (`tests/run.sh:906-907`) | `effort_status == confirmed` in raw and state | Fails old code, good; does not assert `effort_confirmed` (currently null) or `effort_actual`. |
| Unpinned fixture (`tests/run.sh:940-943`) | `status`, `unpinned`, `confirmed` | Does not assert `.model.effort_status` / `.model_verification.effort_status` (contradict each other). |
| No-design fixture (`tests/run.sh:1020-1032`) | outcome, phase, ready/design false, no apply prompt, no archive | Stub always writes specs/tasks; fine. |
| Crash-dirty (`tests/run.sh:1248-1270`) | baseline persisted, resume finished, archived, merged edit | `crash dirty: turn baseline persisted` (line 1266) is already implied by the `wait_for` condition (baseline is written before `send_prompt`); does not cover crash plus unrelated operator edit. |
| Multi-dirty (`tests/run.sh:1272-1291`) | dirty_workspace, active kept, not archived, operator file kept, no second branch, next item pending | Runs one change then pauses; does not exercise an edit between two changes inside one loop (equivalent top-of-loop guard exists at `boss-run.sh:228`). |
| Stale ownership (`tests/run.sh:1293-1310`) | dirty_workspace at archive, operator edit kept and not on base | Edits after commit only; misses during-test same-file edit (finding P2). |
| Init-then-run (`tests/run.sh:626-647`), resumed-dirty (`tests/run.sh:1213-1246`) | gitignore ignored; pre-stop operator file not adopted; own work resumes | Existing residual: an unrelated `.gitignore` edit is still exempt and committed; operator edit to an owned file before commit not covered. |

## Validation notes

- `./tests/run.sh`: **410 passed, 0 failed**.
- `openspec validate --all --strict`: **14 passed, 0 failed** (1 INFO for active `runner-model-selection`: `acp-runner` delta targets a missing requirement).
- Temp-copy `openspec archive boss-autonomous-loop --yes`: rc 0; final specs `boss-autonomous-loop boss-project-config boss-skill codex-native-runner`; post-archive `openspec validate --all --strict`: 11 passed, 0 failed, 2 INFO for remaining active changes whose deltas target retired `acp-runner`/`boss-worktrees`.
- `bash -n runtime/bin/* install.sh scripts/*.sh tests/run.sh`: clean; `python3 -m py_compile runtime/lib/*.py`: clean; `shellcheck -S warning` runtime/install/scripts/tests: clean; `scripts/runtime-manifest.sh --verify`: 11 files match; `scripts/gen-commands.sh --check`: current; `git diff --check cc58c27..HEAD`: clean.
- Probes were run in temporary projects outside the repository and cleaned up; the repository working tree was clean before writing these files.

## Minor observations (not separate findings)

- Crash recovery adoption is broader than "worker-turn diffs": `state_finish_worker_turn` at `cmd_run` startup marks every path whose fingerprint differs from the pre-turn baseline as owned, so an operator file created/edited during the worker turn or while the boss was dead is adopted and committed. This follows from the baseline+diff approach allowed by task 9.1, but is worth documenting or narrowing.
- `worker_dirty_snapshot_json` (`boss-lib.sh:1765-1773`) uses `text=True` and ignores `git status`'s exit status. A non-UTF-8 path raises an uncaught decode error (falling back to `{}` via the caller) and a failed git call also yields `{}`, dropping existing `owned_paths` on the next `state_finish_worker_turn` and turning own work into `dirty_workspace`.
- Previously accepted round-1/2 gaps remain: README documents `commit` runner policy (`README.md:134`) but `compose_apply_prompt` always says do not commit; `boss doctor --fix` is accepted and ignored (`boss-doctor.sh:21`); `boss queue next` (`boss_state.py:132-139`) still selects an active item before pending; `validate_config_json` swallows jq errors; `ensure_project_ignores` (`boss-lib.sh:1262-1263`) appends without ensuring a trailing newline; `README.md:1` still titles the page `vision-skill`.
- Triage coherence: active changes `artifact-writing-rules`, `plan-model-triangle`, `runner-model-selection` and `test-timeout-budget` keep spec deltas targeting retired capabilities (`vision-skill`, `acp-runner`, `boss-worktrees`); validate passes with INFO but archiving them after this change will refuse. Also noted in previous rounds.
