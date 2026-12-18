# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `339b2a18bf4b5d0e9f34cab8795571a0f5d6809b` (the round-2 fix commit for `boss-autonomous-loop`) against base `cc58c27`, including the full committed change (`57866b7..339b2a1`), the round-1 and round-2 reviews, proposal, design, all spec deltas and resulting main specs, `tasks.md`, `tests/run.sh`, `boss/SKILL.md`, README, CHANGELOG, installer/wrappers, and all runtime shell/Python modules. There is no repository-local `AGENTS.md`; I read `/home/ps/.config/opencode/AGENTS.md` (its commit-time `osv-scanner` rule does not apply to this read-only review). I made no code edits or commits; probes ran in temporary projects and were removed; the working tree was clean before writing these review files.

## Findings

### P2 - Crash during an active apply leaves the change's own uncommitted work unowned, so resume pauses with `dirty_workspace` instead of resuming the change
`runtime/bin/boss-run.sh:190`, `runtime/bin/boss-run.sh:377`, `runtime/bin/boss-apply.sh:233`, `runtime/bin/boss-lib.sh:1745-1769`, `tests/run.sh:1086-1102`

- The round-2 resume guard compares dirty paths against `.active.owned_paths`, but `state_refresh_owned_paths` is only called after a worker turn returns. A SIGKILL while the apply worker is editing tracked files therefore leaves `owned_paths: []` while the working tree is dirty.
- Reproduced on a clean temporary Git project with a tracked `src.txt`: started `boss run --once` with `HERDR_APPLY_EDIT_FILE=src.txt HERDR_APPLY_SLEEP_S=5`, killed it with `-9` once `phase == apply` and `src.txt` contained `worker-edit`. State was `{"active_change":"crash-dirty","phase":"apply","owned":[]}`, and the next `boss run --once --json` returned `outcome: dirty_workspace`, `active_change: crash-dirty`, `archived: 0`, `last_result: {"status":"dirty_workspace","paths":["src.txt"]}`.
- That contradicts the `boss-autonomous-loop` Stop and crash recovery scenario ("reads the persisted state and resumes that change at its recorded phase") and README's crash-recoverable promise. Resuming the active change now requires manually committing or stashing its work or hand-editing state.
- The crash fixture (`tests/run.sh:1086-1102`) only crashes during a sleep and never writes a tracked file, so it cannot fail on this regression.

### P2 - `state_refresh_owned_paths` adopts unrelated operator files into `owned_paths`, so a later resume or commit silently commits them
`runtime/bin/boss-lib.sh:1761-1769`, `runtime/bin/boss-run.sh:40`, `runtime/bin/boss-run.sh:397`, `tests/run.sh:1208`

- `state_refresh_owned_paths` snapshots every non-exempt dirty path from `git_unrelated_dirty_paths` and adds it to `.active.owned_paths` at each call (after apply/test/fix turns and in `honor_stop`). Any unrelated operator file created while a worker or test runs, or before `boss stop`, is reclassified as the active change's own work.
- Reproduced: on a project with tracked `src.txt`, ran the loop with a 3s test command and `HERDR_APPLY_EDIT_FILE=src.txt`; while `phase == test` created untracked `operator.txt` with `operator pre-stop edit`; called `boss stop` and waited for pause. State became `owned: ["operator.txt","src.txt"]`. After `boss run --once --json`, `outcome` was `finished`, `archived` was 1, `git show master:operator.txt` returned `operator pre-stop edit`, and the apply commit contained `operator.txt`.
- Round-2 task 8.2 required excluding only the active change's own recorded work; this still sweeps unrelated edits into the base branch. Do not adopt arbitrary dirty paths at refresh/stop time (attribute only paths actually changed by the worker turn, or require explicit adoption), and add a fixture that creates the operator file before stop/test completion rather than after `boss stop` (`tests/run.sh:1208` creates it after the stop completes).

### P2 - `owned_paths` is append-only and never cleared after commit, so later operator edits to previously touched files are committed silently
`runtime/bin/boss-lib.sh:1766`, `runtime/bin/boss-run.sh:452-462`, `runtime/bin/boss-run.sh:529-537`

- `state_refresh_owned_paths` unions new paths into `.active.owned_paths`; neither the commit phase nor the archive phase ever clears or replaces the list. Once a file was changed by any worker turn, any later operator edit to that path is exempt from every `dirty_unowned_paths_json` guard for the rest of the change.
- Reproduced with a review-enabled project whose first apply edited and committed `src.txt`: during the second test round (after review findings and the apply fix), I wrote `operator late edit` to `src.txt`; state still had `owned_paths: ["src.txt"]`, the run finished `archived: 1`, `git show master:src.txt` was `operator late edit`, and no `dirty_workspace` pause occurred. The archive merged the operator edit into the base branch.
- Reset `owned_paths` to the current worker-dirty set after each turn and clear it when a commit succeeds (or compare against the committed tree), and add a post-commit stale-ownership fixture.

### P3 - Exploration gate still accepts a change without `design.md` though the spec requires exploration to create proposal, specs, design and tasks
`runtime/bin/boss-apply.sh:294-314`, `openspec/changes/boss-autonomous-loop/specs/boss-autonomous-loop/spec.md:51-61`, `tests/run.sh:218`

- `artifacts_ready` checks only `proposal.md`, `tasks.md` and `specs/*.md`/`specs.md`; `artifacts_ready_json.ready` is `$proposal and $specs and $tasks` even though it computes `$design`.
- The `boss-autonomous-loop` Per-change exploration requirement requires proposal, specs, design and tasks, and the boss skill and README say the same. The stub always writes `design.md` (`tests/run.sh:218`), so no test catches a plan worker that omits it. Require `design.md` in both checks, or explicitly document it as optional and update the spec and skill. (Previously noted as an accepted gap in round 1; still open.)

### P3 - `confirm` reports `effort_status: mismatch` on a model mismatch even when the recorded effort matches the declaration
`runtime/lib/boss_model.py:620`

- When the recorded model differs, the early return sets `effort_status = "mismatch" if effort_declared and effort is not None else "unverifiable"` without comparing `effort` with `effort_declared`.
- A record with declared model `gpt-6.2-sol`/effort `high` but actual model `other-model`/effort `high` yields raw `model_verification.effort_status: "mismatch"` although the effort matched; state-level `.model.effort_status` is separately re-derived as unverifiable, so the output contradicts itself.
- Compute the effort status independently of the model status and assert it in the mismatch fixtures.

### P3 - New dirty-guard fixtures do not exercise the failure modes they are named for
`tests/run.sh:1086-1102`, `tests/run.sh:1172-1186`, `tests/run.sh:1188-1220`

- The "dirty second" fixture creates its operator file after the first `boss run --max-changes 1` has exited, so it starts a fresh run with no active change rather than a second change inside one running loop.
- The "resumed dirty" fixture creates `operator.txt` only after `boss stop` has completed, so `state_refresh_owned_paths` never sees it at stop time and the adoption bug above is missed.
- The crash fixture never sets `HERDR_APPLY_EDIT_FILE`, so it does not leave tracked dirty work on crash; there is also no stale-ownership fixture. Add cases that edit during a multi-change run, create unrelated files before stop/test completion, crash after a worker edit, and edit a previously worker-owned file after commit.

## Round-2 findings verification

- **8.1 `.gitignore`/init-then-run (P2):** fixed for the reported flow; `ensure_project_ignores` lines are excluded, and the new init-run fixture passes. Residual: excluding all of `.gitignore` (`boss-lib.sh:1737`) also silently commits unrelated operator `.gitignore` edits during a change.
- **8.2 dirty guard before every new change / on resume (P2):** partially fixed; the guard now runs before each new change and on resume, but the three findings above show the ownership tracking is both over-adopting and never expiring.
- **8.3 model check text metadata (P3):** fixed and asserted (`provider=`, `vendor=`, `billing=`).
- **8.4 boss-skill Purpose (P3):** fixed in the main spec and asserted; note that `openspec archive` does not apply a delta `## Purpose` (verified in a temp copy with the old Purpose: archive left it unchanged), so the updated main spec, not the new delta Purpose, is what makes the archived result correct.
- **8.5 `next_change` excludes active (P3):** fixed for gate/stop/archive-failed; assertions added and passing.
- **8.6 OpenCode effort role isolation (P3):** fixed; session/plan/review/apply start logs are isolated and assert `--model deepseek/deepseek-flash#max`.

## Assertion audit (new/changed tests)

| New/changed checks | What can fail them | Remaining gaps |
| --- | --- | --- |
| Init-then-run (`tests/run.sh:621-642`) | Init wrote gitignore, porcelain shows modified `.gitignore`, outcome finished, one archived, gitignore present on base | Does not cover an unrelated `.gitignore` edit being silently committed. |
| Dirty-second (`tests/run.sh:1172-1186`) | Outcome dirty_workspace, no archive, active null, file kept, no branch, queue item pending | Starts a fresh run after the first ended; does not test mid-run operator edits in one loop. |
| Resumed-dirty (`tests/run.sh:1188-1220`) | Owned path recorded, unrelated edit pauses, resume archives and merges own work | Creates operator file after stop; misses pre-stop adoption; no crash-mid-worker case. |
| Model check text (`tests/run.sh:907-910`) | Provider/vendor/billing substrings in text output | Does not assert exit status or full line shape; fine for the requirement. |
| `next_change` paused assertions (`tests/run.sh:990,1074,1142`) | Paused/stopped/archive-failed output null or pending-excluding-active | Does not cover a stale `.next_change` value from state. |
| Role-isolated OpenCode starts (`tests/run.sh:698-740`) | Per-role logs assert `--kind opencode` and exact `#max` model | Does not exercise `variant` overriding `effort` or model already containing `#`. |

## Validation notes

- `./tests/run.sh`: **380 passed, 0 failed**.
- `openspec validate --all --strict`: **14 passed, 0 failed** (one INFO for unrelated active `runner-model-selection`: `acp-runner MODIFIED ... Permission store validation - not found`).
- Temp-copy `openspec archive boss-autonomous-loop --yes --json`: rc 0; final specs `boss-autonomous-loop boss-project-config boss-skill codex-native-runner`.
- `bash -n` runtime/install/scripts/tests: clean; `python3 -m py_compile` both Python modules: clean; `shellcheck -S warning`: clean; `scripts/runtime-manifest.sh --verify`: 11 files match; `scripts/gen-commands.sh --check`: current; `git diff --check cc58c27..HEAD`: clean.

## Minor observations (not separate findings)

- Previously accepted round-1 gaps remain: `README.md:134` documents `commit` as `explorer`/`agent`, validated in `boss-lib.sh:333` but ignored by `compose_apply_prompt` (which always says do not commit); `boss doctor --fix` is accepted and ignored; `boss queue next` (`boss_state.py:132-139`) still picks an active item before pending; malformed config shapes can still bypass validation because `validate_config_json` swallows jq errors (`boss-lib.sh:405`).
- `ensure_project_ignores` (`boss-lib.sh:1262-1263`) appends `.boss/` and `boss.toml` without ensuring the existing `.gitignore` ends in a newline, so an existing last line without a newline is concatenated.
- Triage coherence: `openspec/parked-changes/README.md` keeps `runner-model-selection` as relevant, but its `specs/acp-runner/spec.md` and other deltas still target retired capabilities; after this archive, archiving that change would refuse (`acp-runner: target spec does not exist`).
- Goal derivation still treats a goal as exhausted after one slug-derived change while `boss/SKILL.md:49` says "derive one small concrete gap"; accepted under the round-1 "or return empty when exhausted" option.
