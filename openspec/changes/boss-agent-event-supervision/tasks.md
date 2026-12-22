# Tasks

## 1. Agent policy configuration and state

- [ ] 1.1 Add optional `[agent]` config validation to `runtime/bin/boss-lib.sh`
      with `enabled`, `max_auto_retries` (default 2),
      `max_auto_extra_rounds` (default 2), `heartbeat_s` (default 600) and
      `notify_command`; verify defaults without a table, default-on only with
      `roles.boss`, explicit disable, custom heartbeat interval and named
      errors for bad keys/types/limits
- [ ] 1.2 Persist and reset autonomous decision counters under
      `.boss/state.json` (`agent_policy`) per change/error kind and per budget
      window; verify status/run JSON report remaining caps and a new change or
      window starts with a fresh allowance
- [ ] 1.3 Document `[agent]` and the autonomous policy in `README.md` and
      `boss/SKILL.md`; verify the docs distinguish the chat skill (waits for
      the operator) from the configured boss-agent policy

## 2. Event stream, visibility and notifier

- [ ] 2.1 Implement a shared event helper that appends deduplicated JSONL
      events to `.boss/events.jsonl` at the meaningful transition points and
      records source, change, phase, outcome, request id and summary; verify
      change archive/start events, repeated poll dedupe and restart behavior
- [ ] 2.2 Add `boss events [--tail] [--json] [--ack]` and expose
      `last_event`, recent events and unread count in `boss status`/JSON and
      the Herdr status tab; update generated commands/wrappers and verify
      `--ack` advances the read cursor
- [ ] 2.3 Invoke an optional `[agent] notify_command` once per meaningful
      event with event JSON on stdin and event/project environment variables
      under a bounded timeout; verify missing/failing notifier logs a warning
      and never blocks loop progress or duplicates on poll
- [ ] 2.4 Add event/status/notifier regressions and documentation updates;
      verify status text/JSON/status-tab output shows the archived→started
      transition and unread count
- [ ] 2.5 Implement the periodic active-turn heartbeat in the supervisor/run
      loop: while a child/worker turn is active and not idle, waiting for a
      request or waiting for quota, emit one deduplicated `turn-heartbeat`
      event per `heartbeat_s` slot with phase, elapsed time, state/journal
      and test-log activity, suite-lock holder and worker/session evidence;
      verify active-turn heartbeat emission, idle/waiting quietness and
      restart-safe slot dedupe
- [ ] 2.6 Route heartbeat events through the same serialized boss-agent
      wakeup/notifier path so the agent can inspect a long or stalled worker
      and keep waiting, notify, retry, stop or escalate before the two-hour
      settle timeout; verify an agent/notifier wakeup per slot, no concurrent
      agent turns, and an unavailable agent still leaves the event visible

## 3. Boss-agent wakeup and bounded autonomous decisions

- [ ] 3.1 Add the serialized boss-agent event handler (reusing `roles.boss`
      worker/tab machinery) that receives event JSON, status/journal context,
      pending request and policy caps and returns a validated decision
      contract; verify unavailable/failed/busy agent turns fall back once to
      the unanswered operator request without duplicate retries
- [ ] 3.2 Enforce the bounded policy before recording an answer: autonomous
      `retry` for `artifacts_missing` only with late-artifact/active-worker
      evidence, one bounded retry for quiet transient prompt/settle failures,
      and `continue`/`continue-extra` within configured extra-round limits;
      verify caps, evidence requirements, no `boss.toml` edit and no gate
      bypass
- [ ] 3.3 Record autonomous decisions with source `boss-agent`, reason,
      evidence and remaining cap in state and journal, emit an
      `agent-decision`/`request-answered` event, and let the supervisor resume
      automatically; verify `boss answer` operator behavior and idempotency
      are unchanged
- [ ] 3.4 Add end-to-end regressions for the Komcierge late-artifacts
      `artifacts_missing` retry, unclear-evidence escalation, budget
      `continue-extra` cap, repeated-failure cap and no-agent fallback; verify
      the modified spec conflict is reflected in runtime tests and docs
- [ ] 3.5 Update `CHANGELOG.md`, bump `BOSS_VERSION` and regenerate
      `runtime/MANIFEST.sha256`; verify manifest, `bash -n`,
      `shellcheck -S warning`, `git diff --check` and
      `openspec validate --all --strict`
- [ ] 3.6 Run the full suite synchronously through
      `boss run-locked --project /home/ps/work/vision-skill -- bash -lc './tests/run.sh'`
      with the tree frozen and report the executed test count and result

## Workflow follow-up

- Archive the change after review requirements are satisfied.
- Verify the archived specs and runtime manifest.
