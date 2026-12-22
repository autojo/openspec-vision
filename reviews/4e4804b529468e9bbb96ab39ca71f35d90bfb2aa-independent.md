# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `4e4804b529468e9bbb96ab39ca71f35d90bfb2aa` against parent `846f5a77f99425b14ef8a058d80affcb9b62229c`, reading the review-fix diff, the `boss-codex-settle-guard` proposal, design, spec deltas, tasks, `review-findings.md`, README, CHANGELOG, `boss/SKILL.md`, the updated tests, `runtime/MANIFEST.sha256` and `/home/ps/.config/opencode/AGENTS.md`. There is no repository-local `AGENTS.md`; the host file's pre-commit `osv-scanner` rule is commit-time and does not apply to this read-only review. I made no code or repository edits; probes ran in temporary directories outside the repository, and the only files written are these two review files.

> 🧠 **From Hindsight memory (Conventions and patterns)** — the runtime gate evidence is bound to the tested commit and reviewers consume it instead of repeating the full suite; timing-sensitive tests can fail under load; the CI matrix is Linux-only (BSD `sed -i` is deliberately left unfixed).

## Round-1 finding verification

1. **P1 — Default two-second quiet window pauses a late-writing Codex worker early: mostly addressed, residual default-deadline gap.** The default quiet window is now 15000 ms (`runtime/bin/boss-lib.sh:35,2650,2792,3044`), and `guard_plan_artifacts` keeps a Codex guard looping until the bounded deadline instead of breaking on the first quiet window (`runtime/bin/boss-lib.sh:2870-2884`). The new `artifact-guard-gap` regression (`tests/run.sh:6185-6225`) verifies a 0.8 s gap with a 200 ms quiet window and a 4 s guard timeout, and `artifact-guard-claude` (`6227-6268`) verifies non-Codex activity. However, the fixed default deadline still cuts off the documented multi-minute writes (see finding 1 below).
2. **P2 — Non-Codex guards bypassed activity: addressed.** `effective_quiet=0` for non-Codex was removed; all kinds now use `BOSS_CODEX_SETTLE_QUIET_MS` and project/Herde activity (`runtime/bin/boss-lib.sh:2814,2852-2895`). The Claude activity test fails against the old early-pause behavior and passes now.
3. **P2 — Unreadable-evidence fallback settled while Herdr reported working: addressed.** The fallback branch now requires `herdr_terminal=1` (`runtime/bin/boss-lib.sh:2715`); `codex-unreadable-working` (`tests/run.sh:6041-6064`) verifies timeout/request/active change when the status file says working.
4. **P3 — Turn-start fallback used a field never written: addressed as specified.** `guard_plan_artifacts` now takes the max of the settle diagnostic and `.workers.plan.started_ms` / `.plan_worker.started_ms` (`runtime/bin/boss-lib.sh:2807-2813`); `artifact-guard-late`, `artifact-guard-extend` and `artifact-guard-gap` assert the `started_ms` fallback and the gap test also verifies an old 2020 dirty file is ignored. (Residual note below on reused non-Codex workers.)
5. **P3 — OpenCode race fix out of scope and untested: addressed.** The proposal, Impact, design Non-Goals and CHANGELOG now declare the running-job floor race fix in scope, and `tests/run.sh:5536-5572` adds a fake-clock deterministic regression that returns 1 on the old post-read floor timestamp and 0 on the new poll-start timestamp.
6. **P3 — Stuck-worker regression load-sensitive: addressed.** The fixture now keeps appending token events until the test creates the stop file after `run_boss` returns (`tests/run.sh:6075-6096`) with timeout 1000 ms and quiet 500 ms, so polling delay can no longer convert the stuck timeout into a quiet settle.
7. **P3 — Task 2.5 unchecked and count unreported: task check addressed; final gate count still missing from the Verification block** (see finding 2 below).
8. **P3 — Unrelated OpenSpec changes committed: addressed by scope note.** The proposal now has a Scope note (`proposal.md:65-72`) naming `boss-agent-event-supervision`, the three pending change directories and queue entries as pre-existing planning artifacts outside this change; they remain in history as documented.

## Findings (most severe first)

### 1. P2 — Default guard deadline still ends before the documented late-artifact writes complete
`runtime/bin/boss-lib.sh:2875` (deadline branch; defaults at `:35,37`; design Context at `design.md:8-14`; tests at `tests/run.sh:6185-6225`)

Codex guards now wait until the fixed deadline `start_ms + BOSS_ARTIFACT_GUARD_TIMEOUT_MS` (default 180000 ms) and then break without extending the deadline for ongoing activity. The design Context still cites Komcierge as pause at 01:10:57 with artifacts written 01:13:44-01:16:43 (167-346 s later; tasks at 337 s) and count-the-ascent as pause at 20:14:52 with files 20:17-20:21 (128-368 s later).

With the defaults, `wait_codex_settle_evidence` settles after 15 s of quiet at about 01:11:12, and the guard deadline is 01:14:12 — 195 s after the pause. By 01:14:12 only `.openspec.yaml` (not a required artifact) and `proposal.md` (01:14:00) exist; specs, design and tasks are still being written until 01:16:43. `quiet_for` is about 12 s (<15 s), so the deadline takes the `worker_settle_timeout` branch at `:2879-2881` and `boss-run.sh` creates an operator request while the worker still writes. If the gap before the deadline exceeds 15 s, the same deadline instead produces `artifacts_missing`. In both cases the exact motivating incident still pauses early by default; the documented `count-the-ascent` case is also longer than the 195 s budget.

The new `artifact-guard-gap` regression only covers a 0.8 s gap with a 4 s guard timeout (scale-equivalent to 15 s quiet and 75 s guard, not the documented 180 s/337 s span), and activity does not extend the deadline. Either raise/derive the default guard deadline to cover the cited window (at least the ~6 minute Komcierge span from pause) or let the deadline extend while activity continues up to a bounded cap, and add a regression where activity continues past the initial deadline.

### 2. P3 — Verification block cites the parent commit's gate count, not this commit's 1905-test gate
`openspec/changes/boss-codex-settle-guard/tasks.md:56`

The Verification block cites only the runtime gate for `846f5a7` (`boss-codex-settle-guard-test-EAqiijys`, **1890 passed, 0 failed**) plus focused diagnostics; the commit message has no executed count. The gate that accepted the reviewed commit `4e4804b` ran at 12:50:34: `.boss/journal.md` records `test gate for boss-codex-settle-guard: pass (executed 1905)` immediately before the 12:50:34 commit, `.boss/test-operation.json` has `exit_code: 0`, and `/home/ps/.local/state/openspec-boss/logs/boss-codex-settle-guard-test-EaygppID` ends with `1905 passed, 0 failed` (1890 + 15 new assertions: 1 race, 1 default-quiet, 4 unreadable-working, 5 gap, 3 claude guard, 1 prompt-start). Update the Verification section to cite the final commit's full-suite count and log (or clearly label the 1890 run as the parent commit's evidence) so task 2.5's report matches the reviewed tree.

## Spec coverage, wording and residual observations

The runtime changes otherwise match the updated spec deltas and docs: Codex settle evidence, diagnostics/journal fields, fallback terminal-only semantics, generic guard quiet handling, `artifact_guard` evidence in state/journal/status/request context, complete-prewritten-change skip and version `2.10.0`/manifest are consistent. The OpenCode race fix is now declared in scope and deterministically tested.

Residual, non-blocking observations:

- `README.md:326`, `CHANGELOG.md:17` and `design.md:79` say the guard honors "project/session activity for every worker kind"; the guard only reads session evidence for `kind=codex`, while non-Codex kinds use Herdr state plus project file activity. This is defensible because OpenCode settlement is handled in `wait_worker_settle`, but the wording could name the Codex session reader explicitly.
- For OpenCode success, `settle_diagnostic` is cleared (`boss-lib.sh:2954-2956,2979-2981`) and Claude has no settle diagnostic, so the guard's `prompt_start` fallback is `.workers.plan.started_ms` (worker tab creation, `boss-apply.sh:32`), not the current prompt start when a plan worker tab is reused across changes. `project_turn_activity_json` can therefore list unrelated dirty files modified since tab creation in `changed_paths`; it does not extend the quiet window unless their mtime is after guard start, so the behavioral impact is limited to evidence attribution.
- The global `export BOSS_CODEX_SETTLE_QUIET_MS=300` in `tests/run.sh:13` makes ordinary fixtures fast, and the explicit default check at `:5951-5953` verifies the 15000 ms value; only the variable default is asserted, not a default-timing integration run.
- `guard_plan_artifacts` still waits the full deadline for a Codex worker that is quiet with a `turn_complete` marker and missing artifacts (a deliberate trade-off, but genuinely broken workers now take the full 180 s before `artifacts_missing`).

## Validation notes

- `scripts/runtime-manifest.sh --verify`: `runtime matches the manifest (15 files)`.
- `bash -n runtime/bin/boss-lib.sh tests/run.sh`: clean; `shellcheck -S warning runtime/bin/boss-lib.sh tests/run.sh`: clean (`rc=0`).
- `git diff --check 846f5a77f99425b14ef8a058d80affcb9b62229c 4e4804b529468e9bbb96ab39ca71f35d90bfb2aa`: clean.
- `openspec validate --all --strict`: `21 passed, 0 failed` (only the pre-existing `acp-runner` and `boss-worktrees` archive advisories).
- Full-suite gate evidence for this exact tree: log `boss-codex-settle-guard-test-EaygppID` ends `1905 passed, 0 failed`; I did not rerun the full suite.
