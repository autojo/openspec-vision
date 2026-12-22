# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `846f5a77f99425b14ef8a058d80affcb9b62229c` against parent `504f891`, reading the `boss-codex-settle-guard` proposal, design, spec delta, tasks, README, CHANGELOG, `boss/SKILL.md`, the committed diff, the updated tests, `runtime/MANIFEST.sha256`, the runtime gate evidence and `/home/ps/.config/opencode/AGENTS.md`. There is no repository-local `AGENTS.md`; the host file's pre-commit `osv-scanner` rule is commit-time and does not apply to this read-only review. I made no code or repository edits; probes ran in temporary directories outside the repository, and the only files written are these two review files.

> 🧠 **From Hindsight memory (Conventions and patterns)** — the runtime test gate result is bound to the tested commit and reviewers consume that evidence instead of repeating the full suite; the CI matrix is Linux-only (so BSD `sed -i` is deliberately left unfixed); timing-sensitive tests can fail under load.

## Findings (most severe first)

### 1. P1 — Default two-second quiet window still pauses a late-writing Codex worker early
`runtime/bin/boss-lib.sh:2866` (default at `:35`; settle loop at `:2725`; design at `design.md:89-92`; tests at `tests/run.sh:5919-5944,6039-6048`)

Both the Codex settle loop and `guard_plan_artifacts` consider a worker quiet after only `BOSS_CODEX_SETTLE_QUIET_MS` (default 2000 ms) without session or project activity. The guard breaks with `artifacts_missing` as soon as `quiet_for >= effective_quiet`, long before `BOSS_ARTIFACT_GUARD_TIMEOUT_MS` (default 180000 ms) is reached.

The motivating Komcierge case paused at 01:10:57 while the next artifact appeared at 01:13:44, a gap of about 167 seconds; the proposal cites a second case with a ~2-3 minute gap. A Codex rollout/tool pause longer than two seconds (model latency, a tool command, or a long generation between records) reproduces the original premature `artifacts_missing` pause almost immediately.

Probe: with a quiet window of 300 ms and late artifacts written at 4 s, `guard_plan_artifacts` returned rc=2/`artifacts_missing` before the files appeared (the same happened with a readable session file whose last record was older than the quiet window). With defaults, the pause would still happen a few seconds after early idle rather than after the 180 s guard deadline.

The new tests all keep activity gaps (0.15-0.35 s) smaller than the configured quiet window (250-1500 ms) and never exercise a gap longer than the quiet window, despite the design claiming tests cover a simulated several-minute late write. The guard needs a meaningful default quiet/stabilization window (or must not pause on a short quiet gap before a substantial portion of the guard deadline), plus a regression with a gap longer than the quiet window.

### 2. P2 — Non-Codex plan workers bypass the guard's activity window entirely
`runtime/bin/boss-lib.sh:2810` (break at `:2866-2869`; spec at `openspec/changes/boss-codex-settle-guard/specs/boss-autonomous-loop/spec.md:7,19-22`; design at `design.md:76-78`; README at `README.md:328`)

`effective_quiet=0` for every `kind` other than `codex`, so on the first poll where Herdr is not `working`, `quiet_for >= effective_quiet` is already true and the guard pauses with `artifacts_missing` even while `project_turn_activity_json` sees artifact or file writes arriving right now. That is the case for a Claude/OpenCode plan worker whose Herdr state is idle while its artifacts are still being written (only Herdr `working` prevents the pause).

Probe: a `kind=claude` guard with artifacts written at 250 ms intervals returned rc=2, `outcome=artifacts_missing`, while the recorded guard evidence showed `project_readable=true` and `artifacts.ready=false`.

This contradicts the added `boss-autonomous-loop` requirement and "Active worker extends the guard only within bounds" scenario, and task 2.1's "poll while worker activity or artifact writes continue". The design note and README explicitly narrow the fast path to non-Codex workers, but the spec delta does not. Either honor project activity for all kinds, or narrow the spec and tasks to Codex explicitly.

### 3. P2 — Unreadable-evidence fallback settles even while Herdr reports working
`runtime/bin/boss-lib.sh:2715` (state handling at `:2665-2672,2695-2698`)

`state = working` sets `herdr_terminal=0` and `active=true`, but the unreadable-evidence branch at `2715-2718` returns `rc=0` with `reason=herdr_fallback` before checking `herdr_terminal`. The `turn_complete` and `quiet` branches are guarded by `herdr_terminal=1`; only the fallback path can report a worker settled while the observed Herdr state is non-terminal.

The supported fallback environments (no readable Codex session store) can therefore advance a Codex turn while the worker has flipped back to `working` after an early idle signal. Callers other than explore (apply, review, manual dispatch) trust a zero return to advance; even in explore the later guard only masks this when artifacts are still incomplete. Fallback should preserve the terminal state/timeout semantics and not settle a working state.

### 4. P3 — Artifact guard reads a turn-start state field that is never written
`runtime/bin/boss-lib.sh:2807` (`runtime/bin/boss-apply.sh:32`; tests at `tests/run.sh:6038,6075`)

The fallback `.workers.plan.turn_started_ms` is never written; the worker record uses `.workers.plan.started_ms`. `prompt_start_ms` is only available in `.settle_diagnostic` for Codex; OpenCode clears `settle_diagnostic` on success (`boss-lib.sh:2954-2956,2979-2981`) and Claude has none, so the guard gets `prompt_start=0` for those workers. `project_turn_activity_json` then skips its `since_ms > 0` filter and reports unrelated dirty paths as worker activity; for a Codex turn with a missing diagnostic, `read_codex_settle_evidence` would skip the timestamp filter and accept an old `turn_complete` marker or scan all sessions. The direct guard tests seed `settle_diagnostic.prompt_start_ms: 0` explicitly, masking this.

Use `.workers.plan.started_ms` or pass the turn start explicitly; test with an old diagnostic and an unrelated dirty file.

### 5. P3 — OpenCode settlement modification is outside the change's Non-Goals and has no regression test
`runtime/bin/boss-lib.sh:2096` (`design.md:29`; `CHANGELOG.md:27`; tests at `tests/run.sh:5521-5528`)

`wait_opencode_settle` now captures `now` at the start of each poll and assigns `job_floor="$now"` instead of reading `now_ms()` after the evidence reads. This changes OpenCode settlement, while `design.md:29` explicitly lists "No change to OpenCode session settlement or Claude-specific behavior" under Non-Goals, and the proposal, spec delta, tasks and impact do not mention it. `CHANGELOG.md:27` documents the race fix, but no new test isolates it: the existing `opencode-job-outlives` fixture writes a fresh idle marker after the job clears, so it passes with the old `job_floor` code as well. Either declare and test the change in scope or revert it.

### 6. P3 — Stuck-worker settle regression is load-sensitive and can return quiet instead of timeout
`tests/run.sh:6015` (timeout/quiet settings at `:6018-6020`; code order at `runtime/bin/boss-lib.sh:2725-2733`)

The stuck hook emits token events every 100 ms for 1.2 s, while `BOSS_AGENT_SETTLE_TIMEOUT_MS=800` and `BOSS_CODEX_SETTLE_QUIET_MS=300`. `wait_codex_settle_evidence` checks quiet before the deadline, and each poll spawns the Python session reader, the Python/git project scanner and many jq processes (measured at roughly 0.5-1 s per iteration even unloaded). If one poll starts after about 1.5 s, the last record is at 1.2 s, `quiet_for` is at least 300 ms and the loop returns `reason=quiet rc=0` before checking the expired deadline; the test then reaches `artifacts_missing` instead of the expected `worker_settle_timeout`. Keep activity running beyond timeout plus quiet plus poll slack, or widen the test margins.

### 7. P3 — Task 2.5 remains unchecked and the executed test count is not reported
`openspec/changes/boss-codex-settle-guard/tasks.md:37`

Task 2.5 (full suite through `boss run-locked ...` with the tree frozen, reporting the count and result) is still unchecked and there is no Verification block. The runtime gate for this exact commit did pass 1890 tests: `.boss/journal.md:97` records `test gate for boss-codex-settle-guard: pass (executed 1890)`, `.boss/test-operation.json` has exit_code 0, and `/home/ps/.local/state/openspec-boss/logs/boss-codex-settle-guard-test-EAqiijys` ends with `1890 passed, 0 failed`. The committed tasks/commit message do not report it, unlike prior changes that checked the equivalent task and added a Verification section.

### 8. P3 — Apply commit also contains unrelated OpenSpec proposals and spec edits
`openspec/queue.md:9` (also `openspec/changes/boss-opencode-settle-history/`, `openspec/changes/boss-opencode-model-pin/`, `openspec/changes/boss-gate-evidence-for-review/`, and `openspec/changes/boss-agent-event-supervision/`)

Besides the `boss-codex-settle-guard` changes, this commit adds three complete pending change directories and rewrites `boss-agent-event-supervision`'s design, proposal, specs and tasks to add heartbeat requirements, plus their queue entries. None is named in `boss-codex-settle-guard`'s proposal, design, tasks or Impact. These are unreviewed scope additions in an apply commit for an unrelated change and should be split out or explicitly scoped.

## Spec coverage, wording and validation notes

The core implementation covers the requested mechanisms in outline: Codex evidence is read from a bounded rollout tail and project activity, diagnostics are persisted in `settle_diagnostic` and journal, an explore guard is wired into `boss-run.sh` with `artifact_guard` state/request evidence, stuck/active paths end in `worker_settle_timeout`, version `2.10.0` is consistent across `BOSS_VERSION`, `boss/SKILL.md`, `CHANGELOG.md` and the tests, and complete prewritten changes still skip exploration. The findings above are the substantive gaps; the tests do exercise many happy and failure paths, but the motivating multi-minute gap, non-Codex late writes, wrong prompt-start fallback and the load-sensitive stuck timeout are not covered.

Validation performed:
- `scripts/runtime-manifest.sh --verify`: `runtime matches the manifest (15 files)`.
- `bash -n` on `runtime/bin/boss-lib.sh`, `runtime/bin/boss-run.sh`, `runtime/bin/boss-status.sh` and `tests/run.sh`: clean.
- `shellcheck -S warning` on the changed runtime shell files plus `tests/run.sh` and `install.sh`: clean (`rc=0`).
- `./scripts/gen-commands.sh --check`: `command wrappers are current`.
- Python compile of `runtime/lib/boss_model.py`: clean (bytecode removed; no repository changes).
- `git diff --check 504f891 846f5a7`: clean.
- `openspec validate --all --strict`: `21 passed, 0 failed` (only the pre-existing `acp-runner` and `boss-worktrees` archive advisories).
- Gate evidence for this exact tree: log `boss-codex-settle-guard-test-EAqiijys` ends `1890 passed, 0 failed`; I did not rerun the full suite. Targeted probes in temporary directories under `/tmp` reproduced the quiet-gap pause, the non-Codex guard pause and the status rendering with `artifact_guard`.
