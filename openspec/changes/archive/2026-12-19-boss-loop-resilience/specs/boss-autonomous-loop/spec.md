# Spec Delta

## MODIFIED Requirements

### Requirement: Native Herdr worker tabs

Codex, Claude Code and OpenCode SHALL each run as a native Herdr tab. The
runtime SHALL NOT use ACP or an ACP supervisor. Model verification for a runner
SHALL happen after the first answer from the harness session record or API,
and SHALL NOT be reported as confirmed without a readable record.

#### Scenario: Native worker start

- **WHEN** the boss starts an apply or review worker for a supported harness
- **THEN** the worker runs in a native Herdr tab for that harness with no ACP supervisor

#### Scenario: Missing record

- **WHEN** the worker session record cannot be read after the first answer
- **THEN** the model status is `unverifiable`, not `confirmed`

### Requirement: Optional independent review

When the project configuration defines a review runner, the boss SHALL run an
independent review of the committed change after green tests and before
archive. Review findings SHALL go back to the applying worker and the review
SHALL repeat until clean or the configured review limit is reached. When no
review runner is configured, green tests SHALL be sufficient to archive.

#### Scenario: Configured review finds an issue

- **WHEN** a configured review runner reports a finding
- **THEN** the finding is sent to the applying worker and the change is reviewed again after the fix

#### Scenario: Review omitted

- **WHEN** the project has no configured review runner and tests are green
- **THEN** the boss proceeds to archive without an independent review

## ADDED Requirements

### Requirement: OpenCode worker settlement and prompt delivery

The runtime SHALL record an OpenCode worker's OpenCode session id, backfill it
when a reused worker lacks one, and wait on that session's timing record before
advancing past a worker turn. Herdr's `idle` status alone SHALL NOT count as
settled for an OpenCode worker, and an `agent_prompt_stalled` response SHALL be
retried or verified by delivery tag or session activity before it is reported
as `prompt_failed`.

#### Scenario: Session id is backfilled

- **WHEN** a reused OpenCode worker has no recorded session id but the OpenCode
  session list shows its session for the project directory
- **THEN** the runtime stores the session id and uses the session timing API
  for the turn instead of the Herdr fallback

#### Scenario: Turn settles before the test gate

- **WHEN** an OpenCode apply worker is still editing or running tests
- **THEN** the boss waits for that session turn to finish before it starts the
  test gate or sends the next prompt

#### Scenario: Stalled prompt response is verified

- **WHEN** Herdr returns `agent_prompt_stalled` for an OpenCode prompt
- **THEN** the runtime accepts the prompt only after the delivery tag is
  visible or the session turn advances within the grace period, and otherwise
  pauses with `prompt_failed` after finishing the ownership snapshot

#### Scenario: Session cannot be resolved

- **WHEN** a real OpenCode worker turn cannot be bound to a readable session
  and no safe settle signal exists
- **THEN** the boss pauses with a named result instead of advancing to the
  next phase while the worker may still be running

### Requirement: Worker ownership follows the settled turn

The ownership snapshot for a worker turn SHALL be finished only after the
worker has actually settled, so edits made during that turn are recorded in
the active change's owned paths and fingerprints. A failed prompt or settle
SHALL finish the snapshot before pausing.

#### Scenario: Late worker edits stay owned

- **WHEN** an apply worker edits files after a prompt was accepted and before
  it settles
- **THEN** `state_finish_worker_turn` records those paths as owned and a later
  resume does not pause with `dirty_workspace` for them

#### Scenario: Prompt failure preserves ownership

- **WHEN** prompt delivery fails after the turn baseline was recorded
- **THEN** the runtime finishes the worker turn before pausing with
  `prompt_failed`

### Requirement: Worker model and session state are role-scoped

Model verification and session updates SHALL update the record of the worker
role that ran the turn. They SHALL NOT overwrite another role's worker record
or point `.worker` at one role while storing another role's model or session.

#### Scenario: Apply verification leaves review intact

- **WHEN** an apply prompt finishes and model verification runs
- **THEN** the apply worker's model/session is updated and the recorded review
  worker model, session and role remain unchanged

### Requirement: Resumable test-fix budget

The test-fix budget SHALL count consecutive failed test-fix attempts within the
current budget window. It SHALL reset after a green test gate, a commit or a new
change. When the limit is reached the boss SHALL pause with `tests_failed`
before sending another fix prompt, preserving the failure and the workspace.

#### Scenario: Green gate resets the counter

- **WHEN** a change previously failed the gate, then a fix attempt makes the
  gate green
- **THEN** the test-fix counter is reset so a later failure starts a fresh budget

#### Scenario: Limit pauses before another fix

- **WHEN** consecutive failed test-fix attempts reach the effective limit
- **THEN** the boss pauses with `tests_failed` without sending another fix prompt

#### Scenario: Resume continues a test-fix pause

- **WHEN** the operator resumes a loop paused with `tests_failed`
- **THEN** the boss starts a fresh budget window and sends the stored test
  failure to the apply worker instead of re-running the gate and pausing again
  with an exhausted counter

### Requirement: Resumable review rounds

Review rounds SHALL be counted per reviewed commit and budget window, not per
review invocation on the same commit. When a review reports findings at the
limit, the boss SHALL retain those findings and pause with `review_findings`
without losing the pending fix work. An explicit resume SHALL deliver the
stored findings to the apply worker under a fresh budget window rather than
re-reviewing the same commit and pausing again immediately.

#### Scenario: Same commit is not counted twice

- **WHEN** a review of a commit is repeated without a new commit
- **THEN** it does not consume another review round or trigger an immediate
  limit pause on resume

#### Scenario: Findings at the limit are preserved

- **WHEN** the review limit is reached with findings
- **THEN** the boss records the findings and pauses with `review_findings`

#### Scenario: Resume delivers pending findings

- **WHEN** the operator resumes a loop paused with `review_findings`
- **THEN** the apply worker receives the stored findings under a fresh budget
  window and the loop continues to test, commit and review

#### Scenario: Review limit still stops repeated findings

- **WHEN** finding rounds in the current window reach the effective review
  limit again after a resume
- **THEN** the boss pauses again with `review_findings`

### Requirement: Budget stops report limits and window counters

Journal, status and `boss run --json` output SHALL report the effective
test-fix and review limits and the current window counters so an operator can
tell an intended hard stop from a runtime failure.

#### Scenario: Budget stop is visible

- **WHEN** the boss pauses with `tests_failed` or `review_findings`
- **THEN** the journal and status name the effective limit that was reached
  and the counter value
