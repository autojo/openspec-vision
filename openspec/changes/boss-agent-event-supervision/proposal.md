# Proposal

## Why

The supervisor sees every loop transition but only writes state, journal and
log; the boss agent (`roles.boss`) is never told about them. Operators miss
change starts, completions and blockers unless they poll `boss status`, and
recoverable failures wait for manual answers. Two Komcierge examples show the
cost: an `artifacts_missing` pause was caused by a worker that wrote its
artifacts minutes later, and earlier similar pauses required manual retries.
The operator wants the boss agent to receive meaningful status events, act on
routine/blocker decisions itself under bounded policy, and surface a current
message feed in Boss.

## What Changes

- Emit durable, structured transition events (`.boss/events.jsonl`) for
  meaningful loop boundaries: change started, exploration skipped/complete,
  apply settled, test gate result, review result, archived, budget pause,
  operator request, model mismatch, quota wait/resume, supervisor stop/failure
  and queue drained.
- Show the latest event, recent transition feed and unread marker/summary in
  `boss status`, `boss status --json`, the Herdr status tab and a `boss events`
  view, with an optional configurable notifier command for operator push.
- Wake the configured `roles.boss` agent at decision-worthy events with the
  event JSON, current status and bounded policy context; when no boss agent is
  configured or available, keep the existing operator-request flow.
- Add a periodic active-turn heartbeat/watchdog: while a child or worker turn
  runs, emit progress snapshots (state, journal/test log activity, suite lock,
  worker/session state, elapsed time) and wake the boss agent or notifier so
  long or stalled turns are inspected and acted on instead of waiting silently
  until the two-hour settle timeout.
- Allow the boss agent to make bounded autonomous decisions and record them as
  audited `source = "boss-agent"` answers/decisions: retry transient
  `artifacts_missing` only with evidence of late artifacts or an active worker,
  retry transient prompt/settle failures after confirming the worker is quiet,
  and continue exhausted budget windows with `continue` or bounded
  `continue-extra` within configured policy.
- Enforce caps, evidence requirements and escalation: maximum autonomous
  retries per change/error, maximum extra rounds per window, no `boss.toml`
  edits, no bypass of hard test/model gates, and escalation to a normal
  operator request when evidence is unclear or a cap is reached.
- Update the conflicting existing spec wording ("No runtime path SHALL answer
  for the operator") to distinguish the operator-facing skill/manual path from
  an explicitly configured autonomous boss-agent policy.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `boss-supervisor`: structured transition events, periodic active-turn
  heartbeats, agent wakeups at decision boundaries and long-running turns,
  operator-visible event feed/notifications and audited autonomous decisions.
- `boss-autonomous-loop`: runtime and boss-agent request-answer semantics with
  bounded, evidence-based autonomous policy and escalation.
- `boss-project-config`: optional agent/notification policy configuration in
  the project `boss.toml` with validation and operator ownership.

## Impact

`runtime/bin/boss-supervisor.sh`, `runtime/bin/boss-run.sh`,
`runtime/bin/boss-lib.sh`, `runtime/bin/boss-status.sh`,
`runtime/bin/boss-request.sh`, `runtime/bin/boss-doctor.sh` as needed,
possibly a new runtime helper/event module, `tests/run.sh`, `README.md`,
`boss/SKILL.md`, `CHANGELOG.md`, `BOSS_VERSION` and
`runtime/MANIFEST.sha256`. Existing projects without a `roles.boss` runner or
agent policy keep the manual operator-request behavior.
