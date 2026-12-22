# Spec Delta

## ADDED Requirements

### Requirement: Supervisor resumes after autonomous decision

The supervisor SHALL treat an answer recorded by an enabled boss-agent policy the same as an operator answer and launch one `boss resume` automatically. It SHALL NOT itself answer, choose or alter a request; failures or caps leave the existing unanswered-request wait behavior unchanged.

#### Scenario: Boss-agent decision resumes automatically

- **WHEN** the boss agent records a permitted autonomous answer for the pending request
- **THEN** the supervisor observes the answered request and launches `boss resume` once, without requiring an operator command

#### Scenario: Autonomous answer does not duplicate resume

- **WHEN** the supervisor polls an autonomous answer more than once
- **THEN** it launches at most one child for that decision and does not create a duplicate request, gate run or worker

### Requirement: Meaningful transition event stream

The supervisor SHALL append one durable JSON object per meaningful loop boundary to `.boss/events.jsonl`, including event id, timestamp, source, type, change, phase and outcome when applicable. Meaningful events SHALL include change started, exploration skipped or complete, apply settled, test gate result, review result, archived, budget pause, operator request, model mismatch, quota wait or resume, supervisor stop or failure and queue drained. Repeated polls SHALL NOT create duplicate events.

#### Scenario: Change transition emits events

- **WHEN** a change is archived and the next queued change starts
- **THEN** `.boss/events.jsonl` gains an archived event for the finished change and a change-started event for the next change with timestamps and change names

#### Scenario: Repeated polling stays quiet

- **WHEN** the supervisor polls an unchanged waiting or idle project many times
- **THEN** no duplicate event is appended for the same transition

#### Scenario: Events survive restart

- **WHEN** the supervisor or run process restarts while a change is active
- **THEN** existing events remain readable and no duplicate event is created for an already recorded transition

### Requirement: Periodic active-turn heartbeat

While a change or worker turn is active, the supervisor SHALL emit one `turn-heartbeat` event per configured `heartbeat_s` slot with a bounded progress snapshot (phase, elapsed time, state/journal activity, test log activity, suite lock and worker/session state). Heartbeats SHALL wake the boss agent or notifier like other events, SHALL NOT run while idle, waiting for a request or waiting for quota, and SHALL NOT duplicate within one slot.

#### Scenario: Active long turn emits heartbeat

- **WHEN** an apply or test turn stays active for a configured heartbeat interval
- **THEN** one heartbeat event is appended with elapsed time, phase, log/state activity and worker/session evidence, and the configured boss agent or notifier is invoked once

#### Scenario: Heartbeat lets boss inspect a slow worker

- **WHEN** a worker or test gate runs longer than expected and a heartbeat fires
- **THEN** the boss agent receives the snapshot and may keep waiting, notify the operator, retry, stop or escalate before the settle timeout

#### Scenario: Idle and waiting states stay quiet

- **WHEN** the supervisor is idle, waiting for an unanswered request or waiting for quota
- **THEN** no heartbeat events or agent wakeups are generated

### Requirement: Boss-agent wakeup and fallback

For decision-worthy events (actionable pauses, budget exhaustion, model mismatch, repeated failures and requests), the supervisor SHALL invoke the configured `roles.boss` runner with the event JSON, current status and bounded policy context when agent policy is enabled. Agent wakeup SHALL be bounded and serialized so one event does not spawn concurrent agent turns, and an unavailable or failed agent turn SHALL fall back to the existing unanswered operator request.

#### Scenario: Decision event wakes boss agent

- **WHEN** an enabled project with `roles.boss` records a decision-worthy pause event
- **THEN** the supervisor starts one boss-agent turn with the event id, request context and policy limits, and records the agent's decision or failure

#### Scenario: Concurrent events serialize

- **WHEN** multiple decision events arrive while a boss-agent turn is active
- **THEN** the supervisor queues them in order or coalesces them without starting concurrent boss-agent turns for the same project

#### Scenario: Agent failure falls back

- **WHEN** the boss-agent runner is missing or its turn fails or times out
- **THEN** the pending request stays unanswered, the failure is journaled once, and the supervisor does not hot-loop agent retries

### Requirement: Operator event visibility and notification

`boss status`, `boss status --json`, the Herdr status tab and a `boss events` view SHALL show the latest event, recent transition feed and unread event count; `boss events --ack` SHALL advance the read cursor. If `notify_command` is configured, the runtime SHALL invoke it for meaningful events with the event JSON on stdin and non-blocking failure handling.

#### Scenario: Status shows current transitions

- **WHEN** a change is archived and a new change starts while the operator opens `boss status` or the status tab
- **THEN** the view shows both recent transitions with times and reports how many events are newer than the read cursor

#### Scenario: Notifier receives event

- **WHEN** a meaningful event occurs and `notify_command` is configured
- **THEN** the runtime invokes the command once with the event JSON on stdin and a nonzero or missing notifier only logs a warning

#### Scenario: Acknowledge clears unread count

- **WHEN** the operator runs `boss events --ack`
- **THEN** the read cursor advances to the latest event and status reports zero unread events
