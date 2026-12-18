# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `c2170f847b2900cf279fd7147509ce00eaea69b9` (the round-2 fix commit for the change `boss-autonomous-loop`) against base `cc58c27`, including the full committed change (`57866b7..c2170f8`), the round-1 review, the proposal, design, all spec deltas and resulting main specs, `tasks.md`, `tests/run.sh`, `boss/SKILL.md`, README, CHANGELOG, installer/wrappers, and all runtime shell and Python modules. There is no repository-local `AGENTS.md`; I read `/home/ps/.config/opencode/AGENTS.md` (its pre-commit `osv-scanner` rule is commit-time and not applicable to this read-only review). I made no code edits or commits; temporary probes were removed and the working tree was clean before writing these review files.

## Findings

### P2 - `boss init` dirties `.gitignore`, so the new dirty-workspace guard pauses the first `boss run`
`runtime/bin/boss-lib.sh:1722`, `runtime/bin/boss-lib.sh:1257-1264`, `runtime/bin/boss:151`, `runtime/bin/boss-run.sh:187-199`

- `boss init` calls `ensure_project_ignores`, which appends `.boss/` and/or `boss.toml` to `.gitignore`. The new `git_unrelated_dirty_paths` filter skips `openspec/*`, `reviews/*`, `.boss/*` and `boss.toml` but not `.gitignore`.
- Reproduced on a clean temporary Git project with a tracked `.gitignore`: after `boss init --project <p>`, the first `boss run --project <p> --once --json` returned `{"status":"paused","outcome":"dirty_workspace", ... "paths":[".gitignore"]}`. It also happens if `.gitignore` was untracked before init.
- The README quickstart presents `boss init` then running the loop and does not mention committing the `.gitignore` change; the operator must make an undocumented extra commit before the loop can start. Exclude the entries written by `ensure_project_ignores` (or `.gitignore` itself) from the dirty guard, or document and test the required commit.

### P2 - Dirty-workspace guard is only checked once per process and skipped for resumed active changes, so unrelated edits can still be committed
`runtime/bin/boss-run.sh:186-200`, `runtime/bin/boss-run.sh:263`, `runtime/bin/boss-lib.sh:1688-1692`

- The dirty check runs only before the outer loop when `.active_change` is empty. It is not repeated before the next change branch is created inside the multi-change loop (`boss-run.sh:263`), and line 187 explicitly skips it whenever an active change is recorded.
- `git_commit_all` still runs `git add -A` for everything except `.boss` and `boss.toml` (`boss-lib.sh:1688-1692`). An operator edit made while a long multi-change run is active, or while the loop is paused/crashed with a recorded active change, is therefore still swept into the next apply/archive commit and merged into the base branch. The guard should run before each new change branch (allowing only the recorded active change's own partial work to resume) and have a fixture for that case.

### P3 - `boss model check` default output does not report provider, vendor or billing metadata
`runtime/bin/boss-model.sh:97`, `openspec/changes/boss-autonomous-loop/specs/codex-native-runner/spec.md:32-37`

- The new `Codex model pinning and metadata` delta requires both `boss model list` and `boss model check` to report the runner's `[models]` provider, vendor and billing metadata.
- The JSON output now contains all three fields, but default text output at `boss-model.sh:97` prints only `runner: codex (ok)` (verified with a temp project whose `gpt-6.2-sol` entry has provider/vendor/billing; `boss model list` text does show `(quota, openai/openai)`). The new tests assert only `--json`.
- Either print the metadata in the human output or narrow the spec scenario to JSON output.

### P3 - Archiving the change leaves a stale `boss-skill` Purpose that still claims vision, missions and a shared run procedure
`openspec/specs/boss-skill/spec.md:3-6`, `openspec/changes/boss-autonomous-loop/specs/boss-skill/spec.md:1`, `openspec/changes/boss-autonomous-loop/tasks.md:75-83`

- The `boss-skill` delta replaces all requirements and adds the new ones, but it has no `## Purpose` section, so `openspec archive boss-autonomous-loop --yes` preserves the pre-change Purpose unchanged.
- Verified with a temp copy of `openspec`: after archive, `openspec/specs/boss-skill/spec.md:3-6` still says "runs OpenSpec changes and missions ... shipped from the same repository as the vision skill and driven by one shared run procedure." That contradicts the new Single boss skill requirement, task 5.2/5.3's claim that no active spec retains the vision skill or missions, and the removed shared RUN block. Include a Purpose update in the archive flow and assert it in the archive dry-run test.

### P3 - `boss run --json` can still report the active change as `next_change` on paused/stopped/archive_failed outcomes
`runtime/bin/boss-run.sh:567-568`, `runtime/bin/boss-lib.sh:1271-1274`, `runtime/bin/boss-status.sh:22-27`

- Starting a change clears `.next_change`. Pause paths (`tests_failed`, `model_mismatch`, `artifacts_missing`, `review_findings`, `archive_failed`) and `honor_stop` leave it unset. The final output fallback calls `next_change_for`, which calls `queue_next_change`; `boss_state.py`'s `queue-next` checks `active` before `pending`, so when the queue entry is still active it returns the active change itself.
- `boss status --json` was fixed to exclude the active change, but `boss run --json` can still emit `active_change: "x"` and `next_change: "x"` (for example after a failed test gate or archive failure). Exclude the active change from the run output fallback and add an assertion for a paused outcome.

### P3 - The OpenCode exact-effort assertion is satisfied by an earlier review start and does not test the apply/session mapping fix
`tests/run.sh:694`, `tests/run.sh:679`

- `check_contains "workers: opencode model arg exact with effort" "--model deepseek/deepseek-flash#max" "$starts"` checks the aggregate start log. The same test block already started an OpenCode review worker at line 679, and pre-fix `runner_tab_args` appended `#effort` for review/plan roles, so this assertion would have passed even if apply/session still dropped the suffix.
- Isolate the start log per role or parse entries by role, and assert apply, session, plan and review mapping so the fix is actually covered.

## Round-1 findings verification

All P1 and listed P2 findings from the round-1 review were addressed in `c2170f8`:

- **7.1 Archive compatibility (P1):** main specs are back to their pre-change state; `.openspec.yaml` declares `retire_capabilities: true`; `openspec validate --all --strict` passes 14/14 (one unrelated INFO from active `runner-model-selection`); a temp-copy `openspec archive boss-autonomous-loop --yes --json` succeeds (rc 0) and leaves exactly `boss-autonomous-loop boss-project-config boss-skill codex-native-runner`; `tests/run.sh` now runs a structural delta check unconditionally and a real archive dry-run when `openspec` is present. Residual stale Purpose noted above.
- **7.2 Goal continuation (P1):** `derived_change` returns empty once the slug (or numbered variant) already exists; the `stop_after_change` contradiction is removed; goal-only run without `--once` archives one change and ends `no_next_change` with null `next_change`, and `--once` reports `finished`. One caveat: a goal is considered exhausted after a single slug-derived change; the skill wording still says "derive one small concrete gap", which is a wording limitation rather than a state inconsistency.
- **7.3 Effort fabrication (P2):** `confirm` and `verify_worker_model` set `effort_confirmed` only when the record names an effort; missing-effort fixtures for Codex and Claude pass (`effort_status: unverifiable`, `effort_confirmed: null`). Minor: raw adapter output in `model_verification` can label `effort_status: mismatch` on a model mismatch even when the effort matches (`runtime/lib/boss_model.py:620`), while state re-derives `unverifiable`.
- **7.4 Unpinned runner (P2):** unpinned runners return `unverifiable`, `unpinned: true`, `confirmed: null`; `boss init` warns on stderr, returns `pinned: false` with a warning and commented model/effort fields; fixtures pass.
- **7.5 No-flock lock (P2):** `run_lock_held` now checks `.boss/run.lock.d/pid` and liveness; no-flock status sees held, `boss stop` reaches the loop, and resume removes the lock dir. Minor edge: a lock dir with a missing or non-numeric `pid` is no longer reclaimed and waits 20 iterations before `run_locked` (`runtime/bin/boss-lib.sh:1338-1351`).
- **7.6 Failed archive (P2):** `archive_change_and_merge` returns failure instead of moving the directory; the loop pauses with `outcome: archive_failed`, keeps active change/phase/branch and directory; failing-openspec fixture passes.
- **7.7 Project run lock (P2):** `dispatch`, `review` and `test` acquire the project lock; the EXIT trap releases on normal exit; concurrency tests pass. `resume` delegates to the locked `cmd_run`.
- **7.8 Status next_change (P2):** start clears `.next_change`; status excludes the active change; active-change assertion passes. Residual run-output issue noted above.
- **7.9 Codex spec/runtime (P2):** the stale `codex-native-runner` requirements are replaced through a proper delta (old three removed, new metadata/doctor/docs requirements added; archive output verified); vendor is now reported by model list/check JSON and state; doctor checks CLI, integration, bypass warning and read-only behavior; tests cover those paths. Residual text output gap noted above.

## Assertion audit (new/changed tests)

| New/changed checks | What can fail them | Remaining gaps |
| --- | --- | --- |
| Archive compatibility (`tests/run.sh:1152-1236`) | Structural delta checker fails on removed-not-present, added-duplicate, modified-scenario mismatch, full-removal without `retire_capabilities`; real archive dry-run (when CLI present) fails on rc, `.archive.change`, final spec set and codex requirement content | Structural checker cannot verify actual archive behavior without the CLI; neither check asserts the archived `boss-skill` Purpose (stale, finding above). `tests/run.sh:1180-1185` hardcodes final spec set but not full content. |
| `boss init` warnings (`tests/run.sh:579-593`) | Created status, pinned false, warnings JSON, stderr text, template comment, config validation and roles are all asserted against real output | No test runs `boss init` followed by `boss run`, which would expose the `.gitignore` dirty guard regression. |
| Codex doctor/model metadata (`tests/run.sh:702-747, 840-856`) | Bypass warn/ok hints, config.toml sentinel unchanged, stale/unknown integration fail, missing CLI fail, duplicate bypass count, explicit sandbox precedence, model list/check JSON provider/vendor/billing and pinned status | Model check text output is not asserted (finding above); `model list` text output not asserted; missing-CLI test shares `make_noflock_path`, so it could break if runtime gains an unlinked tool. |
| Model verification (`tests/run.sh:748-878`) | Confirmed/mismatch/unknown/missing for Codex, Claude, OpenCode; missing-effort Codex/Claude; unpinned dispatch; effort_confirmed/effort null; mismatch `.actual` | OpenCode missing-variant effort not separately fixtured; raw `model_verification.effort_status` mismatch wording not checked. |
| Goal, serial, stop/lock/archive/dirty (`tests/run.sh:950-1110`) | Goal-only no-`--once` outcome/next/status/queue; serial next_change; lock refusals for dispatch/review/test; no-flock status/stop/resume; archive failure; dirty start and dispatch | No test for dirty state during a second change or on resume; no test for dirty start with only `boss init`'s `.gitignore` change; run JSON `next_change` on paused outcomes not asserted; no-flock stop-marker check races the 2s stub sleep on a very slow host. |
| Workers/opencode effort (`tests/run.sh:662-694`) | `--kind` values, codex model/effort/profile/bypass, claude model, opencode exact suffix in aggregate log | The exact suffix assertion at line 694 is satisfied by the earlier review start (finding above), so it would not fail if apply/session still dropped effort. |
| Specs/skill/docs (`tests/run.sh:1125-1190`) | Removed commands/files; skill strings; README/CHANGELOG phrases; delta shape; real archive | Skill/docs checks are substring-only; archived Purpose not checked; no assertion that Codex bypass wording appears in SKILL.md despite the spec scenario (it does appear in the file). |

## Validation notes

- `./tests/run.sh`: **335 passed, 0 failed**.
- `openspec validate --all --strict`: **14 passed, 0 failed** (one INFO line for the unrelated active change `runner-model-selection` referencing a non-existent `acp-runner` requirement).
- Temp-copy `openspec archive boss-autonomous-loop --yes --json`: rc 0; final specs `boss-autonomous-loop boss-project-config boss-skill codex-native-runner`; revealed the stale `boss-skill` Purpose above.
- `bash -n` on runtime/install/scripts/tests: clean.
- `python3 -m py_compile` on `boss_model.py` and `boss_state.py`: clean (generated `__pycache__` removed).
- `shellcheck -S warning` on `runtime/bin/boss`, `runtime/bin/*.sh`, `scripts/*.sh`, `install.sh`, `tests/run.sh`: clean.
- `scripts/runtime-manifest.sh --verify`: runtime matches manifest (11 files); `scripts/gen-commands.sh --check`: wrappers current.
- `git diff --check cc58c27..HEAD`: clean.
- `scripts/check-generated.sh` fails in this environment because the installed `openspec` 2.4.1 would regenerate `.agents`/`.opencode` instruction files; this is pre-existing/environmental (the original commit and CI without the CLI are unaffected) and not caused by this change.

## Minor observations (not separate findings)

- Round-1 P3 accepted gaps remain: runner `commit` field documented/validated but ignored; `artifacts_ready` does not require `design.md`; `boss review` suppresses missing/invalid config as review-disabled; malformed `models` shapes still pass validation because jq errors are swallowed; `wait_worker_settle` returns success on unreadable agent state and callers ignore failure; `boss queue next` still selects active before pending; `boss doctor --fix` remains a no-op; `CHANGELOG.md:1` still puts `## 2.0.0` before `# Changelog`.
- Triage coherence: `openspec/parked-changes/README.md` retains `runner-model-selection` as relevant, but its active delta still contains `specs/acp-runner/spec.md` with `MODIFIED` requirement `Permission store validation`, which does not exist in the pre-archive `acp-runner` spec and cannot apply once `acp-runner` is retired by this change.
- `git_unrelated_dirty_paths` also exempts `reviews/*` although its comment lists only `openspec/`, `.boss/`, `boss.toml`; this allows operator edits in `reviews/` to be committed into a change.
- Goal derivation now declares a goal exhausted after one slug-derived change even though the goal remains and `boss/SKILL.md` says "derive one small concrete gap"; acceptable under the round-1 "or return empty when exhausted" option, but worth revisiting for real multi-step goals.
