# Design

## Context

The supervisor (`runtime/bin/boss-supervisor.sh`) already sees every loop
boundary and persists status/journal/operator requests, but it only writes
those local artifacts. The chat-facing boss skill is invoked only when the
operator opens a session. `roles.boss` exists as a configurable runner and
`boss session` can start it, but no code wakes it on events. The existing
specs say no runtime path may answer a request for the operator; that rule
must be relaxed only for an explicitly configured, audited autonomous policy.

Observed failures motivate autonomous recovery: Komcierge's
`artifacts_missing` at 01:10:57 after the Codex plan worker wrote all
artifacts from 01:13:44 to 01:16:43, and the older analogous
`count-the-ascent-the-way-komoot-does` pause.

## Goals / Non-Goals

**Goals:**

- Persist a single durable transition feed and show recent/unread events in
  Boss views and an optional operator notifier.
- Let a configured `roles.boss` agent receive decision events and make
  bounded, evidence-based autonomous decisions with full audit trail.
- Keep deterministic runtime behavior safe when the agent is absent, busy,
  failing or capped, falling back to existing operator requests.

**Non-Goals:**

- No daemon, external message broker or new global config.
- No replacement of the deterministic supervisor/run loop by an LLM loop.
- No autonomous bypass of hard test gates, model verification, stop requests
  or operator-owned `boss.toml` edits.
- No automatic answering by the chat-facing skill or by `boss answer` itself.

## Decisions

### Event stream and schema

Add a small event helper (shared by run and supervisor) that appends JSONL
records to `.boss/events.jsonl` using an atomic append and a dedupe key based
on transition identity (type, change, phase, outcome, request id, commit/archive
marker). Event fields: `id`, `at`, `type`, `source` (`run` or `supervisor`),
`change`, `phase`, `outcome`, `request_id`, `summary`, `data`. The writer is
called at the existing journal transition points; tests assert one event per
transition and no events for repeated polling.

Event types map to meaningful boundaries only: `change-started`,
`exploration-skipped`, `exploration-complete`, `apply-settled`,
`test-gate-passed`, `test-gate-failed`, `review-clean`, `review-findings`,
`change-archived`, `request-created`, `request-answered`,
`agent-decision`, `turn-heartbeat`, `model-mismatch`, `quota-wait`,
`quota-resume`, `supervisor-stopped`, `supervisor-failed`,
`queue-drained`.

### Periodic active-turn heartbeat and stall detection

The supervisor/run loop tracks the active child and worker phase. While a
change or worker turn is active, every `[agent] heartbeat_s` seconds (default
600) it emits one `turn-heartbeat` event with a bounded progress snapshot:
change, phase, elapsed time, current state/journal mtimes, current test log
size/mtime and tail summary, suite-lock holder, worker kind/runner/session and
whether the child/worker process is still alive. Heartbeat slots are keyed by
change + phase + slot timestamp/window so repeated polls in the same slot do
not duplicate events, and no heartbeat is emitted while idle, waiting for an
operator request or waiting for quota.

A heartbeat event follows the same event/notifier path and, when agent policy
is enabled, wakes the boss agent with the snapshot and current status so it
can inspect session/pane/log evidence and decide to keep waiting, notify the
operator, retry, stop or escalate before a two-hour settle timeout. Heartbeats
do not interrupt a running worker; they are observation prompts. If no agent
is available or the agent turn is busy, the event remains visible to status
and `notify_command`, and the next heartbeat slot is scheduled without
hot-looping. This restores the old Boss waiter's periodic “check why this is
taking long” behavior as a runtime-owned, cross-project mechanism instead of
an ad-hoc shell loop per project.

### Visibility and notifier

`boss status --json` gains `last_event`, `recent_events` (bounded tail),
`unread_event_count` and `last_event_id`; text status and `queue_watch_render`
show the latest event and unread count plus a short recent feed. A new
`boss events [--tail <n>] [--json] [--ack]` command reads the feed and
advances `.boss/events.seen` to the latest id (`boss events --ack` writes the
cursor; status views are read-only). Generated command wrappers are updated
from `commands/commands.tsv`.

If `[agent] notify_command` is configured, the event helper runs it after
appending the event with a short timeout, the event JSON on stdin and
`BOSS_EVENT_ID`/`BOSS_EVENT_TYPE`/`BOSS_PROJECT` environment variables.
Notifier failures are journaled once as warnings and never block the loop.
The status tab remains the zero-configuration live view.

### Agent wakeup and decision contract

The supervisor notices decision-worthy events (actionable pause/request,
budget exhaustion, model mismatch, repeated failure) while it is waiting or
between children. When agent policy is enabled and `roles.boss` exists, it
runs a serialized helper `boss agent handle <event-id>` (or an internal
`boss process` command) that reuses a boss-role worker tab with the normal
native runner start/settle machinery. The prompt contains the event JSON,
current status/journal excerpt, the pending request, `[agent]` caps and
remaining allowances, and an explicit decision contract:

```json
{"request_id":"req-...","action":"retry|continue|continue-extra|inspect|none",
 "extra_rounds":0,"reason":"...","evidence":["file:line or timestamped fact"]}
```

The helper validates schema, request still current, allowed action, evidence
requirements and caps before recording anything. Only then does it call the
internal answer path with source `boss-agent`, reason and evidence; the
supervisor then resumes the child exactly as for an operator answer. Invalid
or missing output, failed/timed-out agent turn, or no `roles.boss` leaves the
request unanswered and journals one failure. Concurrent decision events are
serialized or coalesced; one agent turn handles at most one pending request.

### Bounded autonomous policy

Config `[agent]` (operator-owned, validated like other config):

- `enabled` — default true when `roles.boss` is configured, explicit false
  disables all autonomous answers.
- `max_auto_retries` — default 2 autonomous retries per change and error kind.
- `max_auto_extra_rounds` — default 2 extra rounds total for a budget window
  occurrence; `continue` resets to configured limits without extra allowance,
  `continue-extra` may add up to the remaining allowance.
- `heartbeat_s` — positive integer seconds between active-turn heartbeat
  events, default 600.
- `notify_command` — optional command for event notifications.

Counters live under `.boss/state.json` (`agent_policy`) and reset when the
change archives, a new change starts, or the budget window ends. Evidence
rules are enforced by the helper/runtime, not just the prompt:

- `artifacts_missing` → `retry` only when artifacts are now complete or event
  evidence shows writes after the pause / worker still active; `artifacts_ready`
  makes the resumed explore skip directly to apply.
- transient `prompt_failed` / `worker_settle_unavailable` /
  `worker_settle_timeout` / `review_unverifiable` → one retry per occurrence
  only after the worker/session evidence shows it is quiet or readable.
- `tests_failed` / `review_findings` → `continue` or `continue-extra` within
  the allowance; no cap bypass.
- anything unclear, destructive, model-mismatch, archive/merge conflict or cap
  reached → no answer, escalate as existing operator request.

The existing requirement "No runtime path SHALL answer for the operator" is
modified to allow only this configured, bounded, audited source; the
operator-facing skill continues to wait for the operator.

## Risks / Trade-offs

- **[Agent misreads evidence]** → Runtime validates allowed action, evidence
  presence and caps; ambiguous cases escalate; every decision is journaled
  with reasons.
- **[Agent cost/latency]** → Wakeups occur at meaningful decision events and
  configured heartbeat slots, use existing runner/tab machinery serially, and
  heartbeat slots are deduplicated; routine transitions stay deterministic and
  token-free. Operators can raise `heartbeat_s` or disable agent policy.
- **[Heartbeat spam on idle or waiting]** → Heartbeats run only while a change
  or worker turn is active; idle, operator-request and quota waiting paths use
  the existing quiet wait behavior.
- **[Notifier command hangs]** → Invoke with a bounded timeout/background
  handling and warning logging; failures never block loop progress.
- **[Event duplication after crash]** → Dedupe keys and persisted events keep
  repeated transitions and restarts from spamming status or the notifier.
- **[Spec conflict with manual behavior]** → Explicitly modify the two
  conflicting requirements; default projects without `roles.boss` keep manual
  requests unchanged.
