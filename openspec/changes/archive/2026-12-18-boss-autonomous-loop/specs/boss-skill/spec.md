# Spec Delta

## Purpose

Provide the single self-contained `boss` skill for autonomous OpenSpec work:
goal and visible queue intake, the serial change loop, native Herdr workers,
tests, optional review, archive and stop/recovery, with evidence and reporting
rules inline.

## REMOVED Requirements

### Requirement: Standalone Explorer skill
**Reason**: Replaced by the single boss skill that owns the autonomous loop.
**Migration**: Use the boss skill for goal, queue and change lifecycle; the vision skill no longer exists.

### Requirement: Shared run procedure
**Reason**: Only one boss skill remains, so the duplicated vision/boss shared block and drift mechanism disappear.
**Migration**: The boss skill contains the run procedure directly.

### Requirement: Disjoint skill descriptions
**Reason**: There is no separate vision skill to select against.
**Migration**: Use the single boss skill description.

### Requirement: Worktree-aware run procedure
**Reason**: Worktrees and parallel applies are removed in favour of one change in the project checkout.
**Migration**: Work on `boss/<change>` in the project checkout and update queue/status instead of worktree cleanup.

### Requirement: Parallel slot filling in the run procedure
**Reason**: The autonomous loop runs exactly one active change at a time.
**Migration**: Use the queue order; do not dispatch parallel applies.

### Requirement: Evidence rules for review
**Reason**: Replaced by the simplified evidence requirement for the single boss loop.
**Migration**: Keep the evidence checks under the new boss-skill requirement.

### Requirement: No instructions into a running operation
**Reason**: Retained conceptually in the simplified reporting requirement, but the shared RUN block no longer exists.
**Migration**: Follow the boss skill note not to ask for resources while an operation is running.

### Requirement: Reports separate proof from inference
**Reason**: Replaced by the simplified reporting requirement for the single boss skill.
**Migration**: Keep separating measured facts from inference in the new requirement.

### Requirement: Independent review before deploy
**Reason**: Review becomes an optional configured loop stage rather than a mandatory pre-finish procedure for two skills.
**Migration**: Configure a review runner in the project boss.toml to enable review; otherwise green tests suffice.

### Requirement: A finding goes to the existing apply
**Reason**: The simplified autonomous loop returns findings directly to the active applying worker.
**Migration**: Send findings to the current apply session and repeat the review until clean.

### Requirement: The same reviewer re-reviews until clean
**Reason**: Replaced by the optional review requirement in the autonomous loop spec.
**Migration**: Reuse the configured reviewer for the fix round while the review role is enabled.

### Requirement: The other model is named in the reply
**Reason**: Kept as part of the simplified reporting requirement below.
**Migration**: Name the reviewer model and its findings in the status when a configured review runs.

## ADDED Requirements

### Requirement: Single boss skill

The repository SHALL ship only the `boss` skill for autonomous OpenSpec work;
the `vision` skill, its frontmatter, project-plan procedure and shared RUN block
drift rule SHALL be removed. The boss skill SHALL describe goal/backlog intake,
the visible queue and the serial change loop without loading another skill.

#### Scenario: Single installed skill

- **WHEN** the repository skills are inspected
- **THEN** only `boss` is installed and `vision` is absent

#### Scenario: No shared block drift

- **WHEN** the repository tests inspect the skill files
- **THEN** they no longer expect byte-identical shared blocks in two skills

### Requirement: Autonomous loop procedure

The boss skill SHALL tell the agent to maintain the visible goal/queue/status,
select one active change, run per-change exploration and apply in native Herdr
worker tabs, enforce tests and optional review, archive, and continue until the
operator stops. It SHALL NOT reference missions, parallel slots or worktrees.

#### Scenario: Skill continues autonomously

- **WHEN** a change archives and a next change is available
- **THEN** the skill updates queue and journal and continues without asking for approval

#### Scenario: Skill stops on operator request

- **WHEN** the operator stops the loop
- **THEN** the skill stops starting new work and reports the current state

### Requirement: Evidence rules for acceptance

The boss skill SHALL require a real test count and failing-test evidence before
accepting an apply: a zero-test or count-less success is not a pass, a changed
screen requires all tests that open it, and claims of no change require a
control that can detect a change. Undocumented destructive options require a
scope check or disposable trial.

#### Scenario: Green gate ran nothing

- **WHEN** a test command exits zero without a positive test count
- **THEN** the skill treats the gate as not run

#### Scenario: Changed screen

- **WHEN** an apply changes a screen that other tests also open
- **THEN** the skill requires every test that opens that screen, not only the new tests

### Requirement: Reporting proof and review model

The boss skill SHALL separate measured proof from inference in reports,
correct earlier wrong statements with their consequences, name the configured
review model and findings when a review runs, and forbid asking the operator to
touch a resource while an operation is reading or writing it.

#### Scenario: Review reported to operator

- **WHEN** a configured review runner reviews a change
- **THEN** the status names the reviewer model and reports its findings

#### Scenario: Earlier explanation contradicted

- **WHEN** later evidence contradicts an earlier statement
- **THEN** the next report corrects the statement and updates affected files or tasks
