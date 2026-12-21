# Spec Delta

## MODIFIED Requirements

### Requirement: OpenCode worker settlement and prompt delivery

The runtime SHALL record and backfill an OpenCode worker's session id, confirm the session is idle before sending a Boss prompt, and treat a turn as settled only after the prompt was delivered, an idle marker occurred after delivery, the session is not active, and no session-owned background job is still running. Herdr's `idle` status alone SHALL NOT count as settled, and an `agent_prompt_stalled` response SHALL be verified before `prompt_failed`.

#### Scenario: Session id is backfilled

- **WHEN** a reused OpenCode worker has no recorded session id but the OpenCode session list shows its session for the project directory
- **THEN** the runtime stores the session id and uses the OpenCode session APIs for the turn instead of the Herdr fallback

#### Scenario: Busy session waits before a new prompt

- **WHEN** Boss prepares to send a prompt and the OpenCode session is active or owns a running background job
- **THEN** Boss waits for an idle boundary without steering the prompt into the ongoing turn, or pauses with a named worker-settle failure if no boundary arrives in time

#### Scenario: Turn settles before the test gate

- **WHEN** an OpenCode apply worker is still editing, running tests, or has a session-owned background job running
- **THEN** the boss waits for that session turn to finish before it starts the test gate or sends the next prompt

#### Scenario: Background job outlives an execution

- **WHEN** the execution's idle timestamp is current but a background job owned by the session is still running
- **THEN** the turn is not settled; Boss waits for the job and a subsequent idle marker, or times out with a named failure

#### Scenario: Steered prompt settles on a post-delivery idle marker

- **WHEN** the prompt was delivered while the session was already busy with an older busy timestamp and an idle marker occurs after that delivery
- **THEN** the turn settles even though the busy timestamp is older than the prompt start

#### Scenario: Stale idle marker does not settle

- **WHEN** the only idle marker predates delivery of the current prompt and no idle marker occurs afterward
- **THEN** Boss does not treat the turn as settled

#### Scenario: Stalled prompt response is verified

- **WHEN** Herdr returns `agent_prompt_stalled` for an OpenCode prompt
- **THEN** the runtime accepts the prompt only after the delivery tag is visible or the session turn advances within the grace period, and otherwise pauses with `prompt_failed` after finishing the ownership snapshot

#### Scenario: Session cannot be resolved

- **WHEN** a real OpenCode worker turn cannot be bound to a readable session and no safe settle signal exists
- **THEN** the boss pauses with a named result instead of advancing to the next phase while the worker may still be running

## ADDED Requirements

### Requirement: Runtime owns the acceptance suite

For every change, the runtime SHALL own execution of the configured acceptance suite. Apply, test-fix and review-fix prompts SHALL NOT require the worker to run the full configured suite, while focused diagnostics remain allowed. The project's suite-lock setting SHALL remain operator-owned and SHALL NOT be rewritten by the runtime.

#### Scenario: Apply prompt does not require the full suite

- **WHEN** Boss composes an apply, test-fix or review-fix prompt for a project with a configured test command
- **THEN** the prompt permits focused diagnostics but does not instruct the worker to run the full configured suite through the lock command

#### Scenario: Focused diagnostics remain allowed

- **WHEN** an apply worker runs targeted checks for the changed area
- **THEN** the runtime still accepts the worker turn and determines acceptance with its own test gate and positive executed-test count

#### Scenario: Project suite-lock setting is untouched

- **WHEN** a project has `suite_lock = false` or `suite_lock = true` in `boss.toml`
- **THEN** the runtime preserves that setting unchanged while avoiding a duplicate worker-run full suite
