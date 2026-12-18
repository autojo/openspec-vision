# Spec Delta

## Purpose

Defines the native apply waiter's model confirmation, mismatch mute state and
wake-target handling so a reported model problem never silences later settles.

## ADDED Requirements

### Requirement: A new working phase clears the mismatch report

After a model-mismatch wake, the waiter SHALL clear
`.model.mismatch_reported` when the agent enters a new working phase, so the
next settled state produces a wake again.

#### Scenario: Second settle wakes after a mismatch

- **WHEN** a model mismatch was reported and the agent later becomes working again
- **THEN** the next idle settle emits the normal settled event and wakes the Explorer

#### Scenario: No duplicate wake for the same turn

- **WHEN** the mismatch is still being reported for the same turn
- **THEN** the waiter does not send a second mismatch wake

### Requirement: Retrigger clears the model report and re-evaluates a changed runner

`boss retrigger` SHALL clear `mismatch_reported` and `stop_reason`, set the
last state to `retriggered`, and when the runner now declares a different model
than the recorded state, SHALL re-run the model gate and update
`declared`/`expect` with `status = "pending"`.

#### Scenario: Retrigger after a corrected boss.toml

- **WHEN** the operator corrects the runner model and runs `boss retrigger`
- **THEN** the state no longer carries the old mismatch report and the next
  turn is confirmed against the new declared model

#### Scenario: Retrigger with unchanged config

- **WHEN** the runner model did not change
- **THEN** the recorded declared model and expect list stay as they were

### Requirement: Expected model aliases are accepted

Native model confirmation SHALL accept an actual model id that matches any
glob in the model's `expect` list as the declared model, and SHALL record the
matched id in the result message.

#### Scenario: Alias matches expect

- **WHEN** the runner declares `opus` and the session record names
  `claude-opus-5-5`, with `expect = ["claude-opus-*"]`
- **THEN** the confirmation is `confirmed`, not `mismatch`

#### Scenario: Unmatched id still mismatches

- **WHEN** the session record names a model that matches no declared id or expect glob
- **THEN** the confirmation stays `mismatch`

### Requirement: Claude transcripts bind to the Herdr agent session

When the Herdr agent exposes a session id, the Claude transcript reader SHALL
use the transcript for that session instead of the newest file since dispatch.

#### Scenario: Session transcript is chosen

- **WHEN** a Claude session id is known and its transcript exists
- **THEN** the reader reads that transcript even if a newer file exists

#### Scenario: No session id fallback

- **WHEN** the agent exposes no session id
- **THEN** the reader keeps the newest transcript since dispatch as a fallback

### Requirement: A muted waiter is visible and acknowledged

`boss status` and `boss wait` SHALL report a waiter as `muted` while
`model.mismatch_reported` is set. `boss wait <change>` SHALL clear the flag so
the next settle wakes; read-only `boss status` SHALL NOT change state.

#### Scenario: Status shows muted

- **WHEN** the state carries `model.mismatch_reported = true`
- **THEN** `boss status <change> --json` reports the waiter as muted

#### Scenario: Wait clears the flag

- **WHEN** the Explorer runs `boss wait <change>`
- **THEN** the flag is cleared and the next settle produces a wake

### Requirement: Wake metadata handles a nameless Explorer

Wake-target metadata SHALL represent a nameless agent as `name: null` and SHALL
never append an empty or invalid wake-event object. `boss_wakeup_check` SHALL
fall back to the pane behind a registry entry, and `boss doctor` SHALL report a
nameless Explorer pane.

#### Scenario: Nameless target still records a wake

- **WHEN** the wake target is alive in Herdr but has no agent name
- **THEN** the wake event is valid JSON with `project: null` fields and the wake
  is delivered through the pane

#### Scenario: Doctor names the nameless Explorer

- **WHEN** the registered boss pane has no Herdr agent name
- **THEN** `boss doctor` reports it instead of claiming the target is unreachable
