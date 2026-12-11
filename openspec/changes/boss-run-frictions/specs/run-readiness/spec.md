# Spec Delta

## Purpose

Prepares and protects a run so a dispatch is not blocked by a repeated
authorization, an unprepared worktree, a repeated reconcile, or two test runs
sharing a database.

## ADDED Requirements

### Requirement: Charter amount authorizes a trial

A valid trial record SHALL be reused for the same model and effort. When a
mission's charter authorizes a Spending / API cost amount, `boss model trial`
SHALL accept that amount as the confirmation instead of asking for
`--confirm-spend` on every dispatch. A changed model or effort SHALL require a
new trial.

#### Scenario: Reuse a valid trial

- **WHEN** the model and effort match a valid trial record
- **THEN** dispatch proceeds without a new confirmation

#### Scenario: Charter authorizes the trial

- **WHEN** the mission charter names an amount and the trial is needed
- **THEN** the trial uses that amount without an interactive confirmation

#### Scenario: Model or effort changed

- **WHEN** the model or effort differs from the trial record
- **THEN** the run reports the stale trial and requires a new one

### Requirement: Worktree setup before tests

The run SHALL execute a configured worktree setup step after creating the
worktree and before the apply prompt and the test gate. A setup failure SHALL be
reported as a named error with its log, not as unrelated test failures.

#### Scenario: Generated files and dependencies

- **WHEN** a fresh worktree lacks `node_modules` or `src/generated`
- **THEN** the setup step creates or links them before the tests run

#### Scenario: Setup fails

- **WHEN** the setup command exits non-zero
- **THEN** the dispatch stops with a named setup error and its log, and no test
  result is reported

### Requirement: Reconcile runs once per finish

Finish and park SHALL record the reconcile handoff in the state. The next
dispatch SHALL either see it as done or report one actionable reconcile step;
it SHALL NOT report three errors for the same missing step.

#### Scenario: Handoff recorded

- **WHEN** a change is finished or parked
- **THEN** the state records that a reconcile is due or done

#### Scenario: Next dispatch

- **WHEN** the next change is dispatched after a handoff
- **THEN** it reports at most one reconcile action, not three duplicates

### Requirement: Test gate holds a visible lock

The test gate SHALL hold a per-project lock while its command runs, and the
lock and holder SHALL be visible in `boss status` or through a `boss gate`
command. A second test run SHALL wait or report the holder instead of running
concurrently.

#### Scenario: Second test run

- **WHEN** a second test command starts while the gate lock is held
- **THEN** it waits or names the holder and does not run concurrently

#### Scenario: Lock visible

- **WHEN** the test gate is held
- **THEN** `boss status` or `boss gate` names the lock and pid
