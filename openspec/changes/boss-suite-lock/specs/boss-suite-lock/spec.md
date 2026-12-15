# Spec Delta

## Purpose

Defines one shared, optional test-suite lock across all boss agents, the `boss
test` command, and its use by finish and review.

## ADDED Requirements

### Requirement: One shared suite lock guards test runs

The runtime SHALL hold a single host-wide suite lock file
(`$BOSS_STATE_DIR/locks/suite.lock`) while a boss-managed test command runs,
using `flock` so a crash or reboot releases it. Holder metadata SHALL name the
pid, boot id, project, change, command and start time.

#### Scenario: Two suites serialize

- **WHEN** two boss-managed test runs start at the same time
- **THEN** the second waits for the first to release the lock and they do not
  run concurrently

#### Scenario: Crash releases the lock

- **WHEN** the holder dies or the machine reboots
- **THEN** the kernel releases the lock and the next test run proceeds without
  breaking a live holder after a fixed age

#### Scenario: Holder is visible

- **WHEN** a second run waits for the lock
- **THEN** it reports the holder's project, change, pid and start time

### Requirement: The suite lock can be switched off

The suite lock SHALL default to enabled. `[tests] suite_lock = false` SHALL
disable it, and `BOSS_SUITE_LOCK=off|0` SHALL disable it for one process while
`on|1` enables it; the environment SHALL win over the config.

#### Scenario: Config disables the lock

- **WHEN** `[tests] suite_lock = false`
- **THEN** `boss test`, `boss review` and `boss finish` run without opening or
  waiting on the lock file

#### Scenario: Environment overrides config

- **WHEN** the config enables the lock and `BOSS_SUITE_LOCK=off` is set
- **THEN** that process runs unlocked; with config false and `on`, it locks

#### Scenario: State is visible

- **WHEN** `boss doctor` or `boss status` reports the test setup
- **THEN** it shows whether the suite lock is on or off and, when on, the
  current holder

### Requirement: boss test runs the project test command under the lock

`boss test [<change>] [--project <name|path>] [--json]` SHALL resolve the
project, run the configured or detected test command in the change's worktree
or the project checkout, hold the suite lock, stream the output, and return the
test result. It SHALL need no Herdr claim and SHALL fail with
`test_command_missing` when no command is configured or detected.

#### Scenario: Apply worktree test

- **WHEN** an apply agent runs `boss test <change> --project <p>` from its
  worktree
- **THEN** the configured test command runs in that worktree under the lock
  and its output and exit code reach the agent

#### Scenario: JSON result

- **WHEN** `boss test --json` finishes
- **THEN** it returns result, command, root, log path, timeout and lock info

#### Scenario: Lock wait timeout

- **WHEN** the lock is not available within `BOSS_SUITE_LOCK_TIMEOUT_S`
- **THEN** the command returns `suite_busy` and runs no test

### Requirement: Finish locks before the merge

`boss finish` SHALL acquire the suite lock before merging, hold it through the
merge and the base test, and release it on every exit. A lock timeout SHALL
return `suite_busy` without merging or marking a test failure; the lock wait
SHALL NOT count against the test timeout.

#### Scenario: Finish holds the lock across merge and test

- **WHEN** `boss finish` runs with the lock enabled
- **THEN** the lock is taken before the merge and released after the base test

#### Scenario: Busy lock stops before merge

- **WHEN** another suite holds the lock until the wait times out
- **THEN** `boss finish` returns `suite_busy` and the base is not merged

### Requirement: Review test run uses the same lock

`boss review <change>` SHALL hold the suite lock around its deterministic test
run and release it on exit; a lock timeout SHALL report `suite_busy` without
recording a test failure.

#### Scenario: Review waits for an apply test

- **WHEN** an apply test holds the lock and the Explorer runs `boss review`
- **THEN** the review test waits, then runs after the apply releases it

### Requirement: The door is locked but the key is optional

The runtime SHALL keep the existing `test_gate_run` behavior when the lock is
off and SHALL NOT fail a test because of lock state when it is disabled. It
SHALL show a clear `suite_lock_unavailable` error when the lock is enabled and
`flock` is missing.

#### Scenario: Disabled lock keeps old behavior

- **WHEN** the lock is off
- **THEN** tests run as before with no lock file or lock error

#### Scenario: Missing flock

- **WHEN** the lock is on and `flock` is not on PATH
- **THEN** the command fails with `suite_lock_unavailable` before running tests
