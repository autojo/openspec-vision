# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `c4e257db1830c596c9117bd63ea3556ad318738c` (the round-4 fix commit for `boss-autonomous-loop`) against base `cc58c27`, including the full committed change (`57866b7..c4e257d`), the round-1 to round-4 reviews, proposal, design, all spec deltas and main specs, `tasks.md`, `tests/run.sh`, `boss/SKILL.md`, README, CHANGELOG, installer/wrappers, and all runtime shell/Python modules. There is no repository-local `AGENTS.md`; I read `/home/ps/.config/opencode/AGENTS.md` (its commit-time `osv-scanner` rule does not apply to this read-only review). I made no code edits or commits; probes ran in temporary directories and were removed; the working tree was clean before writing these review files.

## Findings

### P2 - Dirty-workspace guard now fails open when the working-tree snapshot errors (regression from routing `dirty_unowned_paths_json` through `worker_dirty_snapshot_json`)

`runtime/bin/boss-lib.sh:1744` (also `runtime/bin/boss-lib.sh:1762-1775`, `runtime/bin/boss-run.sh:193`, `runtime/bin/boss-run.sh:228`, `runtime/bin/boss-run.sh:442`, `runtime/bin/boss-run.sh:527`, `tests/run.sh:1318-1344`)

- Round 4 changed `dirty_unowned_paths_json` (`boss-lib.sh:1742-1758`) from `git_unrelated_dirty_paths` to `worker_dirty_snapshot_json` (`boss-lib.sh:1762-1812`). The Python helper runs `git status --porcelain -z` with `text=True` (`boss-lib.sh:1768-1771`), ignores the git return code, and its caller replaces any failure with `{}` via `|| printf '{}'` (`boss-lib.sh:1744`). `dirty_unowned_paths_json` then returns `[]` for that `{}` (`boss-lib.sh:1745-1747`), i.e. "no unowned dirty paths".
- With `-z`, git emits raw filename bytes, so any non-UTF-8 path makes `text=True` raise `UnicodeDecodeError`; a failing `git status` also yields `{}`. Before c4e257d, `git_unrelated_dirty_paths` quoted such paths (`"\377.txt"`) and returned a non-empty list, so the guard paused safely. The round-4 commit therefore turned a previously safe pause into a silent sweep.
- Reproduced on a clean temporary Git project with tracked `$'\xff.txt'`: `dirty_unowned_paths_json` returned `[]` while `git_unrelated_dirty_paths` returned the quoted path, and `git add -A` staged the operator edit. An end-to-end `boss run --once --json` on a project with an uncommitted operator edit to that file returned `{"outcome":"finished","archived":1,"last_test":"pass"}` and merged the operator edit onto `master` (commits `feat(boss): apply probe-change`, `chore(openspec): archive probe-change`).
- The same fail-open now disables the resume guard (`boss-run.sh:193`), the new-change guard (`boss-run.sh:228`), the pre-commit guard (`boss-run.sh:442`) and the pre-archive guard (`boss-run.sh:527`); `boss dispatch` still uses `git_unrelated_dirty_paths` (`boss-apply.sh:167`) and refuses the same project, so the two paths disagree about the same dirty tree.
- The new fixture 10a (`tests/run.sh:1318-1344`) edits ASCII `src.txt` only and cannot catch this.
- Fail closed: check the git/subprocess return status, propagate a snapshot error distinct from `{}` so callers pause with a diagnostic instead of treating it as clean, decode paths without strict UTF-8 (bytes or `surrogateescape`), and add a fixture with a non-UTF-8 dirty path or a simulated snapshot failure.

## Round-4 findings verification

- **10.1 fingerprint worker-owned paths (P2):** fixed for the reported test-gate case. `state_begin_worker_turn` now persists `owned_fingerprints` in the baseline, `state_finish_worker_turn` stores per-path fingerprints for changed paths and only keeps untouched previously-owned paths when baseline, current and previous fingerprints agree (`boss-lib.sh:1842-1862`), and the commit phase clears them (`boss-run.sh:453`). `dirty_unowned_paths_json` treats an owned path whose current fingerprint differs as unowned (`boss-lib.sh:1751-1757`). Fixture 10a appends to the worker-owned tracked file during the test gate and now sees `outcome: dirty_workspace`, phase `commit`, nothing archived and the operator edit absent from the base branch; this fails the old membership-only logic. Residuals: the snapshot fail-open regression above, and baseline-only adoption of changes made during a worker turn or while the boss is dead (accepted residual).
- **10.2 reset all state in `boss dispatch` (P3):** fixed. `cmd_dispatch` now clears `.review_worker`, `.plan_worker`, `.apply_fix_rounds`, `.last_test`, `.last_review`, `.model`, `.derived_from_goal` and initializes `owned_fingerprints: {}` (`boss-apply.sh:202-215`). Fixture 10b runs a change to archive and then `dispatch m2 --no-wait` without deleting `.boss`, asserting pending model in dispatch and status, cleared last test/review/fix rounds/plan/review workers and no stale verification; those assertions fail the old code.
- **10.3 align `verify_worker_model` effort fields (P3):** fixed. State now derives `.model.effort_status` directly from the raw result and sets `effort_confirmed` whenever the raw effort status is `confirmed` (`boss-lib.sh:1164-1165`). The OpenCode mismatch fixture now asserts `effort_status: confirmed` with `effort_confirmed: max` (old code returned null), and the unpinned fixture asserts raw and state `effort_status: unverifiable` plus `effort_confirmed: null` (old state derived `not_declared`).

## Assertion audit (new/changed tests)

| New/changed checks | What can fail them | Remaining gaps |
| --- | --- | --- |
| OpenCode confirmed `effort_confirmed` = `max` (`tests/run.sh:852`) | State effort field on the confirmed path | Old code also passed (status was confirmed); guard only. |
| OpenCode mismatch `effort_confirmed` = `max` and raw effort = `max` (`tests/run.sh:909-910`) | `effort_confirmed` at model mismatch | Fails old code (was null). Raw `.effort` was already `max` before; guard. |
| Unpinned state/raw `effort_status` = `unverifiable`, `effort_confirmed` null (`tests/run.sh:947-949`) | State derivation for unpinned runner | Fails old code on state `effort_status` (was `not_declared`); the raw and null checks are guards. |
| 10a owned edit during test gate (`tests/run.sh:1318-1344`) | Fingerprint persisted, dirty guard on changed owned file, no archive, base untouched | ASCII path only (misses fail-open regression above); `wait_for` result is not checked and relies on a 3s sleep, so a >5s startup would fail spuriously. |
| 10b dispatch-after-archive reset (`tests/run.sh:1346-1379`) | Reset of model/last_test/last_review/plan_worker/fix rounds/derived flag and status fallbacks | Does not assert `.workers` cleared (old) or `.next_change`; model pending check requires `--no-wait` behavior; covers the reported stale-confirmed case. |

## Validation notes

- `./tests/run.sh`: **441 passed, 0 failed** (openspec CLI 2.4.1 present, so the real archive dry-run block ran; final archived specs `boss-autonomous-loop boss-project-config boss-skill codex-native-runner`).
- `openspec validate --all --strict`: **14 passed, 0 failed** (1 INFO on active `runner-model-selection`).
- `bash -n runtime/bin/* install.sh scripts/*.sh tests/run.sh`: clean; `python3 -m py_compile runtime/lib/*.py`: clean; `shellcheck -S warning`: clean; `scripts/runtime-manifest.sh --verify`: 11 files match; `scripts/gen-commands.sh --check`: current; `git diff --check cc58c27..HEAD`: clean.
- `scripts/check-generated.sh` fails in this environment because the installed openspec 2.4.1 would rewrite the 1.15-era `.opencode`/`.claude` instruction files; the change touches no `.opencode`/`.claude`/`.agents` files, so this is pre-existing tool-version drift, not a change finding.
- Probes were run in temporary directories and removed; the repository working tree was clean before writing these files.

## Minor observations (not separate findings)

- `ensure_project_ignores` (`boss-lib.sh:1254-1261`) still appends without ensuring a trailing newline, so a `.gitignore` lacking a final newline becomes e.g. `dist.boss/\nboss.toml\n` and both the user's last rule and the new `.boss/` ignore are broken. Long-standing minor gap, previously noted.
- Crash recovery still attributes any working-tree change made during the worker turn or while the boss was dead to the worker (`state_finish_worker_turn` compares only the pre-turn baseline with the resumed tree).
- `review_worker_turn` (`boss-review.sh`) overwrites `.last_review` after `verify_worker_model` without `effort_status`, so only `.model`/`model_verification` carry effort status for review; minor inconsistency.
- Long-standing accepted gaps remain: README line 1 is still titled `# vision-skill`; `README.md:134` documents the `commit` runner policy while `compose_apply_prompt` always says "do not commit" (there is an open `boss-commit-note-policy` change for this); `boss doctor --fix` is accepted and ignored (`boss-doctor.sh:21`, advertised in usage/README); active changes `artifact-writing-rules`, `plan-model-triangle`, `runner-model-selection` and `test-timeout-budget` keep deltas targeting retired capabilities (`vision-skill`, `acp-runner`, `boss-worktrees`), so archiving them after this change archives will need cleanup; `boss run --json` accepts and ignores `--json` (always emits JSON).
