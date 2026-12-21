# Spec Delta

## MODIFIED Requirements

### Requirement: Goal and visible queue

Boss SHALL keep an optional project goal and a visible ordered queue. Operator-supplied work SHALL take priority over goal-derived work. In a goal-enabled run, Boss SHALL derive and record a small concrete change when the queue is empty and the goal has actionable work. A queue-only run SHALL finish when it has no active or eligible queue item. Valid next changes SHALL start without an approval gate.

#### Scenario: Backlog has priority

- **WHEN** the operator puts an item in the queue and a goal also exists
- **THEN** Boss selects the queued item first

#### Scenario: Goal derives the next change

- **WHEN** a goal-enabled run has an empty queue and an actionable goal
- **THEN** Boss records a small derived change visibly in the queue and starts it

#### Scenario: No approval gate

- **WHEN** Boss has a valid next change
- **THEN** it starts the change without waiting for operator confirmation

#### Scenario: Queue-only run leaves goal work untouched

- **WHEN** a queue-only run completes its final eligible change and a goal exists
- **THEN** it reports queue completion with its archived count and starts no derived change

### Requirement: Archive and continuity

After the gates pass, Boss SHALL commit and archive the change, update the visible queue and journal, and report a short status before advancing. Boss SHALL continue through available work in the selected mode until stopped, blocked or out of work.

#### Scenario: Continue after archive

- **WHEN** a change archives successfully
- **THEN** Boss updates the queue and journal and proceeds to the next eligible change without waiting for approval

#### Scenario: Nothing left to derive

- **WHEN** the queue is empty and no concrete next change can be derived in goal-enabled operation
- **THEN** Boss reports that condition and the continuous supervisor can wait for new work

#### Scenario: Two queued changes finish in order

- **WHEN** a queue run begins with two eligible changes and both pass the required gates
- **THEN** the first archives before the second starts, both are marked done and the terminal result records two completed changes

### Requirement: Resumable test-fix budget

The test-fix budget SHALL count consecutive failed test-fix attempts in the current window and reset after a green gate, commit or new change. On exhaustion Boss SHALL preserve the failure and workspace. It SHALL pause before another attempt unless the unattended policy authorizes a fresh window.

#### Scenario: Green gate resets the counter

- **WHEN** a fix makes the test gate green
- **THEN** the test-fix counter resets so a later failure starts a fresh window

#### Scenario: Limit pauses before another fix

- **WHEN** consecutive failures reach the effective limit and the run has no authorized fresh window
- **THEN** Boss pauses with `tests_failed` before sending another fix prompt

#### Scenario: Resume continues a test-fix pause

- **WHEN** the operator resumes a test-fix budget pause with a fresh window
- **THEN** Boss sends the stored failure to the Apply worker under that window

### Requirement: Resumable review rounds

Review rounds SHALL count distinct reviewed commits within the current budget window. On exhaustion Boss SHALL retain findings before pausing or applying an authorized fresh window. Explicit resume SHALL deliver the stored findings under the chosen budget.

#### Scenario: Same commit is not counted twice

- **WHEN** a review of a commit is repeated within the same window and no new commit exists
- **THEN** Boss attributes the review to the existing count for that commit

#### Scenario: Findings at the limit are preserved

- **WHEN** a review at the limit reports findings
- **THEN** Boss stores them before applying any continuation or pausing

#### Scenario: Resume delivers pending findings

- **WHEN** the operator resumes the budget pause
- **THEN** the Apply worker receives the stored findings under the resolved budget without a redundant review of the same commit

#### Scenario: Review limit still stops repeated findings

- **WHEN** findings reach the effective limit and the run has no authorized fresh window
- **THEN** Boss pauses with `review_findings`

### Requirement: Manual dispatch is distinct from supervised operation

`boss dispatch` SHALL remain a one-shot manual apply start. Its result SHALL identify it as manual and unsupervised. Documentation SHALL direct queue requests to `boss queue run` and name the explicit foreground commands for foreground operation.

#### Scenario: Dispatch output marks manual start

- **WHEN** the operator runs `boss dispatch <change>`
- **THEN** the result marks the start as manual and unsupervised, and the command starts neither a later gate nor a supervisor

#### Scenario: Documentation directs persistent operation

- **WHEN** the skill or README describes automated operation
- **THEN** it distinguishes a supervised queue run, continuous foreground supervision and manual apply

## ADDED Requirements

### Requirement: Live acceptance test activity

Boss SHALL report live suite-lock wait and test execution separately from the last completed gate result. A running gate SHALL expose the active change, start time, elapsed time, timeout and log location before the command returns. A cancelled or unverified gate SHALL be ineligible for commit or archive.

#### Scenario: Another project holds the shared suite lock

- **WHEN** a project starts its test gate while another project owns the suite lock
- **THEN** status names the holder when known and stays in lock wait until acquisition or cancellation
- **AND** the configured test timeout starts when the test command begins

#### Scenario: Slow suite is still running

- **WHEN** a gate runs long enough to inspect through status
- **THEN** the live log identifies the current attempt, its elapsed time advances and the last completed gate is identifiable as historical

#### Scenario: Interrupted gate is recovered safely

- **WHEN** a run is stopped or interrupted after opening a test attempt but before accepting its result
- **THEN** the next run first verifies that the preceding attempt has settled and uses fresh gate evidence before allowing commit or archive

### Requirement: Continuation after quota wait uses a verified review

When a review settles before a post-turn quota wait, Boss SHALL retain any verified result as pending work for the reviewed commit. When quota permits continuation, Boss SHALL consume that result once if it still matches the active change, commit and review requirements. Otherwise Boss SHALL obtain valid review evidence before advancing.

#### Scenario: Komcierge review finishes just before quota blocks

- **WHEN** a configured reviewer has produced a valid findings result for the active commit and the post-turn quota check blocks
- **THEN** Boss waits without advancing and, after quota reset, processes the saved findings without a new review prompt for that commit

#### Scenario: A verified clean review completes before a quota wait

- **WHEN** a clean result remains valid after the quota reset
- **THEN** Boss continues along the clean review path using the saved result

#### Scenario: Pending evidence is stale or unverifiable

- **WHEN** the commit or applicable review identity changes during a wait, or the saved evidence fails review validation
- **THEN** Boss resumes the review path and obtains valid evidence instead of advancing with the saved result

### Requirement: Bounded unattended budget continuation

A queue-only run SHALL use only the project's pre-authorized extra windows for automated continuation. Boss SHALL audit the reason, budget kind, effective limit and consumed allowance. Continuation SHALL preserve the pending fix or findings. Once no allowance remains, Boss SHALL report the existing actionable pause with the cause and available action.

#### Scenario: Pre-authorized window is available

- **WHEN** a queue run reaches its test-fix or review limit and the corresponding allowance is available
- **THEN** Boss consumes one allowance, opens one fresh window of the configured base size and delivers the existing pending work without an operator request

#### Scenario: Extra window survives retries and restarts

- **WHEN** a supervisor retries or restarts after a fresh window was granted for a change
- **THEN** the grant and remaining allowance persist and the same exhaustion event consumes at most one grant

#### Scenario: Allowance exhausted or action outside policy

- **WHEN** an exhausted budget has no allowance, or an actionable non-budget failure such as unrelated edits or model drift stops work
- **THEN** Boss exposes a single unresolved operator request and leaves the active change inspectable
- **AND** Boss does not automatically archive it, skip dependent queue entries, or record an answer on behalf of the operator
