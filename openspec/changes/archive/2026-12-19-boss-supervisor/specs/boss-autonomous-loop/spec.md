# Spec Delta

## ADDED Requirements

### Requirement: Worker reuse follows current runner configuration

When reusing an existing worker tab, the runtime SHALL compare the stored
worker runner configuration with the project's current runner definition. It
SHALL reuse the tab only when kind, model, effort, variant, agent, profile,
args, env and role-relevant native settings are unchanged; otherwise it SHALL
close the stale tab and start a fresh worker tab for the current runner.

#### Scenario: Changed runner configuration restarts the tab

- **WHEN** `boss.toml` changes the model, effort, args, env or another native runner setting for a live worker's role
- **THEN** the next worker turn closes the stale tab and starts a new tab with the current runner configuration before prompting

#### Scenario: Unchanged runner reuses the tab

- **WHEN** the stored worker runner configuration matches the current project runner definition
- **THEN** the existing live tab is reused without creating a duplicate worker

### Requirement: Transient worker startup retries before pausing

Worker tab start and readiness failures such as `agent_pane_busy`, a Herdr
`agent_not_ready` result or a readiness-status timeout SHALL be cleaned up and
retried a bounded number of times with backoff before the turn surfaces
`prompt_failed` and any operator request. No prompt SHALL be sent to a tab
whose start did not become ready.

#### Scenario: Readiness timeout succeeds on retry

- **WHEN** the first worker tab readiness wait times out but a later attempt becomes ready
- **THEN** the failed tab is closed, the retry starts a fresh tab, the prompt is sent once to the ready worker, and the loop continues without a prompt failure

#### Scenario: All startup attempts fail

- **WHEN** every bounded worker startup attempt fails
- **THEN** the runtime reports the final `agent_not_ready` cause, sends no prompt, and follows the existing `prompt_failed`/operator-request pause path

### Requirement: Manual dispatch is distinct from supervised operation

`boss dispatch` SHALL remain a one-shot manual apply start that does not by
itself run tests, commit, review, archive, or supervise later phases. Its
output and documentation SHALL make the manual state explicit and name
`boss supervise` or `boss run` as the autonomous entry points.

#### Scenario: Dispatch output marks manual start

- **WHEN** the operator runs `boss dispatch <change>`
- **THEN** the result reports that the apply start is manual/unsupervised and does not claim a persistent boss loop is running

#### Scenario: Documentation directs persistent operation

- **WHEN** the boss skill or README describes autonomous long-running operation
- **THEN** it directs the operator to `boss supervise` (or a foreground `boss run` when a one-shot loop is desired) rather than implying `boss dispatch` stays alive
