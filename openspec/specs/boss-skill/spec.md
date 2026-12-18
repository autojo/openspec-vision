# boss-skill Specification

## Purpose

Provide the single self-contained `boss` skill for autonomous OpenSpec work:
goal and visible queue intake, the serial change loop, native Herdr workers,
tests, optional review, archive and stop/recovery, with evidence and reporting
rules inline.

## Requirements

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
