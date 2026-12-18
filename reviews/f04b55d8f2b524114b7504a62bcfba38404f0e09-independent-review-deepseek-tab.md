# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `f04b55d8f2b524114b7504a62bcfba38404f0e09` (the committed change `boss-autonomous-loop`) against base `cc58c27`. I read the proposal, design, spec deltas, the resulting main specs, tasks, the full committed diff, `tests/run.sh`, `boss/SKILL.md`, README, CHANGELOG, install/wrapper scripts, all runtime shell modules and both Python helpers. There is no repository-local `AGENTS.md`; I read `/home/ps/.config/opencode/AGENTS.md` (its pre-commit `osv-scanner` rule is commit-time and not applicable to this read-only review). I made no code edits or commits and removed my temporary probe artifacts; `git status --short` is clean apart from my two review files.

## Findings

### P1 - Archiving this change will fail: deltas are already applied to main specs and removed-target deltas point at deleted specs
`openspec/changes/boss-autonomous-loop/specs/boss-project-config/spec.md:33`, `openspec/changes/boss-autonomous-loop/specs/acp-runner/spec.md:3`, `openspec/specs/boss-project-config/spec.md:33`, `openspec/changes/boss-autonomous-loop/tasks.md:100-104`

- `openspec validate --all --strict` passes with 0 failed but prints archive-refusal INFO lines:
  - `boss-project-config ADDED failed for header "### Requirement: Slim project configuration schema" - already exists` (main `openspec/specs/boss-project-config/spec.md:33` already contains it);
  - `acp-runner: target spec does not exist; only ADDED requirements are allowed for new specs` and the same for `boss-worktrees` (f04b55d deleted those spec directories while the deltas only contain `REMOVED Requirements`).
- Running `openspec archive boss-autonomous-loop --yes` on a temp copy of HEAD aborted with `boss-project-config ADDED failed for header "### Requirement: Slim project configuration schema" - already exists ... Aborted. No files were changed.`
- Main `openspec/specs/codex-native-runner/spec.md` was also edited directly (lines 118-140, 188-203) with no delta under the change, so archive cannot reproduce it.
- The workflow follow-up requires archiving after review and merge (`tasks.md:102`); task 5.3 claims validation covers this. `tests/run.sh:842-849` skips spec validation entirely when `openspec` is absent (the CI tests job installs only shellcheck/jq), so this would not be caught in CI.
- Fix: keep main specs at the pre-change state and let `openspec archive` apply the deltas, or restructure the deltas/change state and add a real archive/dry-run assertion.

### P1 - Goal-derived loop stops after one change and reports `no_next_change` while another change is derived
`runtime/bin/boss-run.sh:500-545`, `runtime/bin/boss_state.py:229-269`, `openspec/specs/boss-autonomous-loop/spec.md:13-17,125-140`

- When a change was derived from the goal and no pending queue item remains, archive sets `stop_after_change=1` and breaks with outcome `no_next_change`, even though `next_change_for` just derived and stored a non-empty next change.
- Reproduced in a temp project containing only `openspec/goal.md`: `boss run` archived `improve-reliability` and returned `{outcome: "no_next_change", status: "idle", next_change: "improve-reliability-2"}`; `boss status` still showed `next_change: improve-reliability-2` and the goal was still present.
- `derived_change` merely slugifies the first goal sentence and appends `-2`, `-3`, ... so it never derives a concrete next gap and never returns empty while a goal exists. The spec says the boss continues until the operator stops it or no concrete next change can be derived.
- `tests/run.sh:741-743` uses `--once` and asserts neither outcome nor continuation. Derive a concrete change (or return empty when exhausted), base the stop condition on `next_after` being empty, and test a goal-only run without `--once`.

### P2 - Model verification fabricates confirmed effort when the session record names no effort
`runtime/bin/boss-lib.sh:1150-1166`, `runtime/lib/boss_model.py:248-255,612-615`

- `verify_worker_model` sets `effort_confirmed` to the declared effort whenever status is `confirmed` and the record has no `effort`. Claude transcripts return `effort: None`; OpenCode sessions without a variant do too.
- Reproduced with a claude runner `model = "claude-opus-5-5"`, `effort = "high"` and a transcript containing only `message.model`: dispatch reported `status: "confirmed"`, `effort_confirmed: "high"`, although the record never named an effort.
- `confirm()` only compares effort when the record provides one, so missing effort is treated as a match and then promoted to confirmed. This contradicts design decision 3 (`design.md:78-87,128-135`) and the CHANGELOG promise not to fabricate confirmation. Only confirm effort when the record names it, and add a missing-effort fixture.

### P2 - Unpinned runners are reported as model-confirmed, and `boss init` generates unpinned runners
`runtime/lib/boss_model.py:595-597`, `runtime/bin/boss-lib.sh:1133,1152-1156`, `runtime/bin/boss:125-139`

- `confirm()` returns the record unchanged when `declared` is falsy (line 596), so any readable session record for a runner without `model` yields status `confirmed` with `.confirmed` set to the observed model.
- Reproduced with a claude runner that declares no model: dispatch JSON reported `status: "confirmed"`, `declared: ""`, `confirmed: "some-other-model"`, while `boss model list` correctly reports `pinned: false`.
- `boss init` writes runners with only `kind` and `apply` (no `model`/`effort`), so this is the default experience for a freshly initialized project and defeats the model-pinning guardrail; `boss model check` calls the same runner unpinned while dispatch says confirmed.
- Report `unverifiable`/unpinned and leave `.confirmed` null when no model is declared, and have `boss init` write model/effort or `boss doctor` warn.

### P2 - Non-flock run lock uses a different path, so `boss stop` silently fails where flock is absent
`runtime/bin/boss-lib.sh:1320-1352`, `runtime/bin/boss-run.sh:64-77`

- `run_lock_acquire`'s fallback creates `.boss/run.lock.d` and writes `$d/pid`, but `run_lock_held` checks only `.boss/run.lock` and returns 1 immediately when `flock` is absent (and returns 0 whenever the file exists without checking the pid).
- On a system without `flock` (the fallback exists for stock macOS), `boss stop` sees `held=false`, removes the stop file it just wrote and sets `stop_requested=false`, so a running loop never sees the stop and continues. The Linux test suite only exercises the flock path.
- Probe `.boss/run.lock.d` plus pid liveness in fallback mode (and use one lock path for both modes), and test stop without flock.

### P2 - A failed `openspec archive` is silently converted into a manual directory move and reported as archived
`runtime/bin/boss-run.sh:122-137`

- `archive_change_and_merge` runs `openspec archive "$change" --yes`; on any nonzero return it only logs (line 126) and then `mv`s the active directory into `openspec/changes/archive`, commits, merges and reports `status: "archived"`.
- Invalid deltas, validation errors or a broken CLI therefore produce a fake archive with main specs untouched. In this repository the delta refuses to archive (finding 1), so the loop would silently move the change instead.
- The test `openspec` stub always exits 0, so this path is never exercised. Prefer pausing with `archive_failed` unless an explicit fallback is requested, and add a failing-openspec fixture.

### P2 - Project run lock is not taken by dispatch, review or test, so they can race the loop
`runtime/bin/boss-apply.sh:130-237`, `runtime/bin/boss-review.sh:134-189`, `runtime/bin/boss-test.sh:5-42`, `runtime/bin/boss-run.sh:197,504-522`

- Only `cmd_run`/`cmd_resume` acquire the project run lock. `cmd_dispatch`, `cmd_review` and `cmd_test` mutate `.boss/state.json` or the queue and start workers without it.
- `cmd_dispatch`'s active-change refusal reads state without the lock while a loop clears/sets active around archive, so a dispatch can interleave and create two active changes or parallel workers, contradicting design decision 4 (`design.md:107-108`) and the one-active-change requirement. `tests/run.sh:745-755` only checks run-vs-run.
- Acquire the project lock in every state-mutating command (or route them through one locked helper) and test dispatch/review/test concurrency.

### P2 - Status reports the active change as `next_change` when no other queue item is pending
`runtime/bin/boss-status.sh:18-26`, `runtime/bin/boss-run.sh:260-285,519`

- Starting a change never clears `.next_change`, which archive set to the following change. `status_build_json` falls back to `state.next_change` when the queue has no other pending entry, so with the active change as the only remaining item it returns the active change itself.
- Reproduced with queued `two-a`/`two-b`: while `two-b` was active, `boss status --json` reported `active_change: "two-b"` and `next_change: "two-b"`.
- Clear/recompute `.next_change` when a change starts, exclude the active change from the state fallback, and add a status assertion during an active change.

### P2 - Codex spec requirements for vendor reporting, `policy_check` and provider gate are no longer implemented
`openspec/specs/codex-native-runner/spec.md:120-140,165-188`, `runtime/bin/boss-model.sh:5-31,70-94`, `runtime/bin/boss-doctor.sh:107-126`

- The spec requires reporting `[models]` provider, **vendor** and billing metadata, but `vendor` is only loaded into runner JSON (`runtime/bin/boss-lib.sh:473-481`) and is never emitted by `boss model list`/`model check`, status or dispatch.
- `policy_check` scenarios require unavailable/off for Codex deny lists, but `policy_check` and runner deny lists were deleted with the old runtime; doctor only emits a bypass warning.
- The "Provider gate applies" scenario remains, although the slim schema has no allowed-providers setting and no dispatch gate exists. The commit edited this spec directly without a change delta.
- Either implement the outputs/gates/diagnostics or remove the obsolete requirements via a proper delta, and test each remaining requirement.

### P3 - `wait_worker_settle` treats an unreadable or stalled worker as settled and callers ignore failure
`runtime/bin/boss-lib.sh:1071-1096`, `runtime/bin/boss-apply.sh:252,271`, `runtime/bin/boss-review.sh:88`

- Returns 0 when `agent_state_of` is empty (lines 1080-1084) and returns 1 after timeout, but `run_exploration`, `run_apply_prompt` and `review_worker_turn` ignore its status. A stalled/unreadable Herdr agent therefore advances to test/commit instead of the named stalled pause promised by `design.md:139-142`. Return nonzero for empty state/timeout and pause in callers; add a stub stall fixture.

### P3 - Exploration gate accepts artifacts without `design.md`
`runtime/bin/boss-apply.sh:280-301`, `openspec/specs/boss-autonomous-loop/spec.md:51-56`

- `artifacts_ready` requires proposal+specs+tasks only; `artifacts_ready_json` computes `design` but excludes it from `ready`. The spec requires exploration to create or update proposal, specs, design and tasks, and the explore prompt asks for `design.md`.
- The test stub always writes `design.md`, and the `HERDR_NO_ARTIFACTS` stub branch is never used. Include design in `ready` and test a missing-artifact pause.

### P3 - `boss review` silently treats missing or invalid project config as review-disabled
`runtime/bin/boss-review.sh:5-9,158`, `runtime/bin/boss-lib.sh:438-442`

- `review_runner_configured` suppresses the `config_json` failure (`2>/dev/null || true`). With no or invalid `boss.toml`, `boss review <change>` prints `review skipped: no review runner configured` and exits 0 instead of the project-config error required by `openspec/specs/boss-project-config/spec.md:23-26`; `boss review start` reports `review_runner_missing`. Validate config first and propagate errors.

### P3 - `boss init` pytest detection has an operator-precedence bug and ignores `pytest.ini`-only projects
`runtime/bin/boss:153`

- `elif [ -f "$project/pytest.ini" ] || [ -f "$project/pyproject.toml" ] && grep -q pytest "$project/pyproject.toml"` parses as `(A || B) && C`. Verified in a temp project with only `pytest.ini`: the generated template had no `[tests]` section, so `boss run` later fails `test_command_missing`. Parenthesize the OR or split the branches and add fixtures.

### P3 - Documented and validated runner `commit` field is ignored
`runtime/bin/boss-lib.sh:333-334,747`, `README.md:131`

- README documents `commit = "explorer" | "agent"` and `validate_config_json` accepts it, but no runtime code reads `runner.commit`; `compose_apply_prompt` always says `Commit policy: do not commit; the boss commits tested work.` The kept active change `boss-commit-note-policy` assumes `commit=agent` works. Honor the field or remove it from schema/docs and retriage that change.

### P3 - Malformed model tables bypass config validation because jq errors are swallowed
`runtime/bin/boss-lib.sh:388-405`

- The validation jq program ends with `2>/dev/null || true` and the models loop never checks that `.models` is an object. A malformed shape makes jq error, `bad` becomes empty and validation passes: verified `models = "oops"` is accepted by `boss config-json` with rc 0. Add explicit type checks and treat jq failure as `invalid_project_config`; add a fixture.

### P3 - OpenCode effort mapping is inconsistent across roles and untested
`runtime/bin/boss-lib.sh:608-617`

- `runner_tab_args` only appends `#effort` as an OpenCode model variant for `plan`/`review`; for `apply`/`boss` a declared `effort` is silently dropped, while `variant` works for all roles. `tests/run.sh:572` only checks the substring `--model deepseek/deepseek-flash`, which passes with or without `#max`, and no test covers opencode plan/review effort. Map effort consistently or reject/document it, and assert the exact model argument.

### P3 - Several test assertions are vacuous or mislabeled and key spec scenarios have no failing test
`tests/run.sh:380,570,639-644,713-714,842-849`

- Line 570 ("workers: codex bypass or explicit sandbox") re-checks `--model gpt-6.2-sol` already asserted at line 567; bypass default, explicit sandbox precedence and no duplication are never tested.
- Lines 639-644 run an opencode mismatch dispatch **before** the fixture is written, then overwrite `out`; lines 713-714 write a test command that is immediately overwritten.
- Line 380 checks the global-config stub only by substituting `[roles]` on line 1, so modifications elsewhere would pass.
- Lines 842-849 make spec validation vacuous when `openspec` is absent (CI's tests job installs no openspec), calling `ok` twice.
- Missing coverage: codex engine spellings and rejection, duplicate-flag refusal, `HERDR_NO_ARTIFACTS`/`HERDR_NO_VERDICT` branches, model-mismatch pause during a run, goal continuation/`no_next_change`, no-flock stop, archive failure fallback, status `next_change` during an active change, `run-locked`, `queue add/remove` and `model check`.

## Assertion audit

| Test block (`tests/run.sh`) | What can fail it | Gaps / vacuous assertions |
| --- | --- | --- |
| 1 config isolation (`336-380`) | A/B runner+kind checks, missing config error, "does not list other project" via error text | Line 380 only rewrites the first line with `sed`; changes to the rest of the global stub would pass. No edit-A-then-check-B isolation test. |
| 2 schema validation (`382-467`) | Legacy tables, ACP start/fields, duplicate model flag, invalid timeout rejected; optional review omitted/present accepted | Only one duplicate flag form; no profile/effort duplicate, no malformed `models` type, no invalid runner kind/role unknown test. |
| 3 init/doctor (`469-501`) | Created/exists hashes differ; gitignore lines; template kinds; doctor warn/hint; config hash unchanged | Template has no model/effort and no `[models]` block, so no check that generated runners are pinned; only `tests/run.sh` detection tested, not pytest.ini/Makefile branches. |
| 4 queue/goal/status/journal (`503-540`) | Real queue/goal/status JSON and text assertions with seeded state | `queue add/remove/set` commands untested; status during active change with stale `.next_change` untested; `queue next` with an active entry untested. |
| 5 workers/native/ACP removal (`542-576`) | `--kind` values and model/profile args in stub start log; files absent; `grep` for ACP names; removed command fails | Line 570 mislabeled bypass check (re-checks model); bypass/sandbox precedence untested; exact argv not inspected; `review_agent_invalid` gone with no check. |
| 6 model verification (`578-649`) | Confirmed/missing/unknown/mismatch statuses and sources; mismatch `.actual`; model list pinned | OpenCode mismatch first dispatch at 639-640 runs before fixture exists and its output is discarded; no Claude mismatch; no effort assertion (so fabricated `effort_confirmed` and unpinned `confirmed` pass). |
| 7 serial lifecycle (`651-674`) | Full explore→apply→test-fix→review×2→archive/merge/branch cleanup; journal/queue/worktree checks | Review missing verdict untested; `HERDR_NO_ARTIFACTS` untested; exact reviewer model/findings in status not asserted beyond `last_review.result/round`. |
| 8 review disabled (`676-684`) | No review prompt and `last_review.result=skipped` | No missing-config `boss review` check. |
| 9 hard gate (`686-721`) | zero/timeout/red results, active kept, not archived, fix prompt sent, branch kept; `boss test` pass/zero | Timeout branch relies on `sleep 3`/timeout 1; `run-locked` untested; `boss test` timeout/failing direct untested. |
| 10 one active / goal (`723-743`) | Second dispatch refused; derived queue entry present; one archive | Runs with `--once`, so goal continuation and the `no_next_change` contradiction are hidden; same-change dispatch untested. |
| 11 stop/lock/resume/crash (`745-788`) | Lock conflict, paused state/status, queue active kept, resume archives same change/no duplicate, crash restart no duplicate | Only flock path; no-flock stop bug hidden; stop during long worker only; crash during archive/commit/review untested. |
| 12 two changes (`790-802`) | Two archives, outcome no_next_change, branch/base, queue/journal counts, state idle | No status check during the second active change (stale `next_change` bug hidden). |
| 13 removed surfaces/skill/specs (`804-849`) | Removed commands fail; files/dirs absent; skill strings; help commands; openspec validate when available | Variable `$REAL_OPENSPEC` absent in CI makes two checks unconditionally `ok`; skill checks are substring-only; no archive test. |
| 14 version/manifest/wrappers/installer (`851-880`) | Version string, manifest verify, wrappers current, README/CHANGELOG strings, installer install/uninstall in temp HOME | Installer test uses stubs and exercises no real Herdr; no check installed runtime can find `boss_state.py` beyond version (though installed boss uses it). |

## Validation notes

- `bash -n` on `runtime/bin/boss`, `runtime/bin/*.sh`, `install.sh`, `scripts/*.sh`, `tests/run.sh`: clean.
- `python3 -m py_compile` on both helpers: clean (I removed the generated `__pycache__`; repo clean).
- `shellcheck -S warning` on the changed shell files: clean.
- `git diff --check cc58c27..HEAD`: clean.
- `./tests/run.sh`: **220 passed, 0 failed** (it ran under contention for a few minutes, no hang).
- `openspec validate --all --strict`: 12 passed, 0 failed, with the three archive-refusal INFO lines described in finding 1.
- Temp-copy `openspec archive boss-autonomous-loop --yes`: aborted, no files changed.
- Temp repros confirmed: goal-only run outcome `no_next_change` with `next_change: improve-reliability-2`; `boss status` during active `two-b` reporting `next_change: two-b`; Claude transcript without effort producing `effort_confirmed: "high"`; unpinned runner producing `status: "confirmed"` with `confirmed: "some-other-model"`; `models = "oops"` accepted by `config-json`; pytest.ini-only project getting no `[tests]` from `boss init`.

## Minor observations (not separate findings)

- `CHANGELOG.md:1` starts with `## 2.0.0` before `# Changelog` at line 44; the title belongs at the top.
- Triage task 6.3 kept `artifact-writing-rules` as "independently relevant" (`openspec/parked-changes/README.md:34-46`) although its proposal/tasks require the removed `vision/SKILL.md` shared run block (`openspec/changes/artifact-writing-rules/proposal.md:19,36,57`, `tasks.md:6,31`); `boss-suite-lock`, `plan-model-triangle` and `test-timeout-budget` also still mention removed worktrees/shared blocks. The open-change set is not fully coherent.
- `boss doctor --fix` is accepted and listed in README but does nothing (`runtime/bin/boss-doctor.sh:15-25`); either reject it or document it as a no-op legacy flag.
- `suite_lock_state_json` calls `suite_lock_enabled_for ""` (`runtime/bin/boss-lib.sh:1413-1425`), so doctor reports the suite lock as enabled even when the project set `[tests] suite_lock = false`.
- `boss queue next` (`runtime/bin/boss-status.sh:162`) selects `active` before `pending`, so it can print the active change rather than the next queued change.
- On a crash after the change branch was already deleted, `archive_change_and_merge` reports `merged: false` because it only checks branches (`runtime/bin/boss-run.sh:150-165`); audit-only inaccuracy.
- Reused workers do not refresh the `.worker` pointer (`runtime/bin/boss-apply.sh:45-58`), so status can keep naming the previous role's worker after a fix prompt.
- `boss status` text reports `last review: <result> by <declared model>` but does not list finding summaries; only the JSON carries `last_review.findings`.
