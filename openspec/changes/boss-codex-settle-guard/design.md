# Design

## Context

`wait_worker_settle` in `runtime/bin/boss-lib.sh` has explicit session-based
settlement evidence for `kind = "opencode"` but only Herdr's
`agent wait --until idle --until done --until blocked` plus polling
`agent_state_of` for Codex (and Claude). In Komcierge the Codex plan worker
was considered settled after 48 seconds and Boss created `artifacts_missing`
at 01:10:57, while the worker kept writing artifacts until 01:16:43
(`.openspec.yaml` 01:13:44, `proposal.md` 01:14:00, specs 01:14:30-01:16:43,
`design.md` 01:15:52, `tasks.md` 01:16:34). The same early-pause pattern
occurred for `count-the-ascent-the-way-komoot-does` (pause 20:14:52, files
20:17-20:21).

## Goals / Non-Goals

**Goals:**

- Stop trusting a single Codex Herdr idle/done signal as proof the turn is
  finished when readable activity says otherwise.
- Wait bounded but long enough for late artifact writes and continue directly
  when artifacts become complete instead of pausing falsely.
- Preserve the existing `artifacts_missing` and settle-timeout behavior for
  genuinely broken or stuck workers.

**Non-Goals:**

- No change to Claude-specific behavior, and no OpenCode settlement policy
  change beyond fixing the running-job floor timestamp race surfaced by the
  acceptance gate.
- No unbounded wait for a crashed worker.
- No automatic editing or invention of missing artifacts.

## Decisions

### Evidence sources for Codex settle

For `kind = "codex"`, after Herdr reports idle/done/blocked, the runtime
enters a bounded verification loop using the best readable evidence already
available on this host:

1. The bound Codex session rollout record (the existing bounded Codex session
   reader used for model verification): last record timestamp/type and turn
   completion indicators where present.
2. Project file activity relevant to the change/worker turn: modification
   times of change artifacts and files changed since the prompt start.
3. Herdr agent state and pane output as fallback.

Settlement is confirmed only after the Herdr-reported state remains terminal
and the readable activity evidence has been quiet for a configured quiet
window (`BOSS_CODEX_SETTLE_QUIET_MS`, default 15000 ms) or a clear
turn-complete session record is seen. If activity keeps appearing, the loop
keeps waiting until the existing settle timeout
(`BOSS_AGENT_SETTLE_TIMEOUT_MS`) and pauses with the existing timeout outcome.
If no evidence source is readable, behavior falls back to the existing Herdr
result only once Herdr is actually terminal, so an unreadable session store
cannot settle a worker that is still working.

The observed evidence (source, last activity timestamp, quiet duration,
whether a session record was readable) is recorded in `settle_diagnostic`
and journal so a future early-idle event is diagnosable.

### Bounded artifact guard after explore settle

In the `explore` branch of `boss-run.sh`, after the plan worker returns and
before `pause_change ... artifacts_missing`, run a bounded
`guard_plan_artifacts` check. While the worker still shows activity or new
artifact files appear and the deadline has not passed, it polls at a short
interval. It succeeds immediately when `artifacts_ready` becomes true and
advances to apply with the normal `exploration complete` journal line. It
creates `artifacts_missing` only when the worker is quiet and artifacts remain
incomplete/missing at the guard check, and it records the artifact listing
with mtimes and the worker activity summary. The guard deadline is bounded
(e.g. `BOSS_ARTIFACT_GUARD_TIMEOUT_MS`, default a few minutes) and reuses the
settle timeout when the worker never becomes quiet, so stuck workers still end
in a named timeout outcome and no infinite wait is possible.

The guard is generic over worker kinds and honors project/session activity
for all of them: artifact writes and recent file changes reset the quiet
window for every worker kind. Codex workers wait through the full bounded
stabilization window before an `artifacts_missing` pause because Codex rollout
tool calls can have quiet gaps longer than the quiet window; non-Codex workers
may pause once they have been genuinely quiet for the configured window.
While activity or artifact writes continue, the guard deadline slides forward
by `BOSS_ARTIFACT_GUARD_TIMEOUT_MS` up to the bounded cap
`BOSS_ARTIFACT_GUARD_MAX_TIMEOUT_MS` (default four times the initial timeout,
720000 ms), so the documented multi-minute late-artifact span remains inside
the guard while a stuck worker still reaches a named timeout at the cap. The
turn start is taken from the newer of the Codex settle diagnostic and the
worker's recorded `started_ms`, so an old diagnostic or unrelated old dirty
file cannot be counted as current turn activity.

### Interaction with agent recovery

The deterministic guard prevents the common false pause before any request is
created. The separate boss-agent event policy remains a safety net for
ambiguous cases and can retry an `artifacts_missing` request when late
artifacts or worker activity are observed after the pause.

## Risks / Trade-offs

- **[Late-write window longer than a short quiet window]** → Codex session
  rollout activity is checked as well as file changes; while the worker keeps
  writing the guard continues, and the Codex artifact guard does not pause
  before its bounded stabilization deadline, and activity slides that deadline
  forward up to the bounded cap. A configurable quiet window, initial deadline
  and cap bound the wait, and tests cover gaps longer than the quiet window as
  well as activity continuing past the initial deadline.
- **[Stale or unrelated file activity]** → Activity is scoped to the worker
  turn/prompt start and the active change's artifact/test paths; unrelated
  project edits do not extend the wait forever.
- **[True missing artifacts delayed]** → A genuinely failed worker delays a
  pause only by the quiet/guard window; default values stay bounded and are
  overridable for tests/operators.
- **[Unreadable Codex session store]** → Falls back to Herdr behavior plus
  bounded artifact guard, so no new hard dependency on a session file format.
