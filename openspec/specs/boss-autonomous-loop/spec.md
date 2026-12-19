# boss-autonomous-loop Specification

## Purpose

Defines the single autonomous boss loop: a durable goal and visible queue,
one active OpenSpec change at a time, native harness worker tabs, test and optional
review gates, archiving, and crash-recoverable stop/resume behavior.

## Requirements

### Requirement: Goal and visible queue

The boss SHALL keep an optional short goal and a visible change queue for the
project. Operator-supplied backlog items SHALL take priority over changes the
boss derives from the goal. When the queue is empty and a goal exists, the boss
SHALL derive the next small change, record it visibly, and continue without an
approval gate until the operator stops it.

#### Scenario: Backlog has priority

- **WHEN** the operator puts an item in the queue and a goal also exists
- **THEN** the boss picks the queued item before deriving any new change

#### Scenario: Goal derives the next change

- **WHEN** the queue is empty but a goal is present
- **THEN** the boss records a small derived change visibly in the queue and starts it

#### Scenario: No approval gate

- **WHEN** the boss has a valid next change
- **THEN** it starts the change without waiting for operator confirmation

### Requirement: One active change at a time

The boss SHALL work on exactly one active change at a time in the project
checkout on a `boss/<change>` branch. The lifecycle SHALL run per-change
exploration, apply, tests, optional review and archival before the next change
starts. Parallel applies and worktrees SHALL NOT be used.

#### Scenario: Serial lifecycle

- **WHEN** one change is active
- **THEN** no second change is dispatched or applied until the active change is archived or stopped

#### Scenario: Project checkout on a change branch

- **WHEN** an apply starts
- **THEN** it runs in the project checkout on a `boss/<change>` branch, without creating a worktree

### Requirement: Per-change exploration

Before applying a change, the boss SHALL explore the change in the current
project context and create or update its proposal, specs, design and tasks.
It SHALL NOT require or create a global `vision.md`, milestone plan or mission
document.

#### Scenario: Fresh exploration per change

- **WHEN** the boss starts a change from the queue or goal
- **THEN** it runs an exploration for that change and writes its OpenSpec artifacts before apply starts

#### Scenario: No vision master plan

- **WHEN** a change runs
- **THEN** it does not read or require `openspec/vision.md` or milestone phases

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

### Requirement: Test gate before archive

The boss SHALL run the project's configured tests for every change and SHALL
NOT archive a change unless the test gate passes with at least one executed
test. A failing or zero-test gate SHALL return to the applying worker with the
log or failure summary instead of archiving.

#### Scenario: Green test gate

- **WHEN** the configured tests pass with a positive test count
- **THEN** the change may proceed to review or archive

#### Scenario: Red test gate

- **WHEN** the configured tests fail
- **THEN** the boss keeps the change active, gives the failure to the applying worker, and does not archive it

#### Scenario: No tests executed

- **WHEN** the test command exits zero without executing tests or without a count
- **THEN** the boss treats the gate as not passed

### Requirement: Optional independent review

When the project configuration defines a review runner, the boss SHALL run an
independent review of the committed change after green tests and before
archive. Review findings SHALL go back to the applying worker; the review SHALL
repeat until clean. When no review runner is configured, green tests SHALL be
sufficient to archive.

#### Scenario: Configured review finds an issue

- **WHEN** a configured review runner reports a finding
- **THEN** the finding is sent to the applying worker and the change is reviewed again after the fix

#### Scenario: Review omitted

- **WHEN** the project has no configured review runner and tests are green
- **THEN** the boss proceeds to archive without an independent review

### Requirement: Archive and continuity

After the gates pass, the boss SHALL commit the work, archive the change,
update the visible queue and journal, and report a short status before starting
the next change. The loop SHALL continue until the operator stops it or no
concrete next change can be derived.

#### Scenario: Continue after archive

- **WHEN** a change is archived successfully
- **THEN** the boss updates queue and journal and proceeds to the next change without waiting for approval

#### Scenario: Nothing left to derive

- **WHEN** the queue is empty and no concrete next change can be derived from the goal
- **THEN** the boss reports that state and waits for operator input or stop

### Requirement: Stop and crash recovery

The boss SHALL persist the active change, phase, branch, worker and last result
in a small project-local state directory so a restart resumes the active change
instead of creating a duplicate change. The operator SHALL be able to stop the
loop at any time, and a stopped or restarted boss SHALL remain inspectable
through queue, status and journal.

#### Scenario: Resume after crash

- **WHEN** the boss process dies while a change is active and starts again
- **THEN** it reads the persisted state and resumes that change at its recorded phase

#### Scenario: Operator stop

- **WHEN** the operator sends the stop instruction
- **THEN** the boss stops starting new work and records the paused state and active change

### Requirement: Quota-aware waiting and automatic resume

When quota gating blocks a worker start or a post-turn check, `boss run` SHALL
wait inside the same run until the blocking quota resets, checking for an
operator stop while waiting, and SHALL then continue the same active change and
phase or the next queued change. It SHALL NOT require a manual `boss resume`
for a quota reset and SHALL NOT create a duplicate change.

#### Scenario: Active change interrupted by quota resumes

- **WHEN** an active change is paused in `waiting_quota` during explore, apply or review
- **THEN** after the blocking quota resets `boss run` continues the same branch, change and phase automatically

#### Scenario: Queued change blocked by quota starts later

- **WHEN** the next queued change could not start because quota was blocked
- **THEN** after reset `boss run` starts that same queued change without losing its queue position

#### Scenario: Stop during a quota wait

- **WHEN** the operator requests `boss stop` while `boss run` is waiting for quota
- **THEN** the run stops at the next check interval and leaves the waiting state inspectable

#### Scenario: Restart during a quota wait

- **WHEN** the boss process dies or the machine restarts while waiting for quota
- **THEN** the next `boss run` reads the persisted waiting state and resumes waiting or continues after the recorded reset time

#### Scenario: No duplicate work while waiting

- **WHEN** quota is blocked before a change or phase starts
- **THEN** the loop does not create a second branch, worker tab or duplicate active change
