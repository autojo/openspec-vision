# Spec Delta

## Purpose

Defines ACP supervisor and temp-file hygiene in the test suite and the doctor
report for orphans and stale temp files.

## ADDED Requirements

### Requirement: Tests reap their ACP supervisors

The test suite SHALL terminate every ACP supervisor it starts and SHALL remove
its temp files on success and failure, leaving no `boss_acp.py` process from
the test run.

#### Scenario: Suite exits cleanly

- **WHEN** `tests/run.sh` finishes, pass or fail
- **THEN** no ACP supervisor started by the suite is still alive

#### Scenario: No temp file left

- **WHEN** the suite finishes
- **THEN** no zero-byte `applies/*.acp.*.tmp` file from a test remains

### Requirement: Doctor reports orphaned supervisors and stale temp files

`boss doctor` SHALL report ACP supervisors whose state is missing and whose cwd
is a test temp directory, and zero-byte `applies/*.acp.*.tmp` files. It SHALL
NOT report or touch a supervisor with a live apply state.

#### Scenario: Orphan is reported

- **WHEN** a `boss_acp.py` process has no live apply state and a `/tmp/tmp.*` cwd
- **THEN** `boss doctor` warns with the pid and command

#### Scenario: Live apply is not flagged

- **WHEN** an ACP supervisor has a live apply state
- **THEN** `boss doctor` leaves it alone

### Requirement: Stale temp cleanup is safe

`boss doctor --fix` SHALL remove only zero-byte `applies/*.acp.*.tmp` files and
SHALL NOT delete state, sockets or supervisors of live applies.

#### Scenario: Zero-byte temp removed

- **WHEN** a zero-byte `*.acp.*.tmp` file exists in the applies directory
- **THEN** `--fix` removes it and reports the removal
