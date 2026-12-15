# Spec Delta

## ADDED Requirements

### Requirement: Tests run through boss test under the shared lock

The shared run procedure SHALL tell the apply agent and the Explorer to run the
project test command through `boss test <change> --project <p>` instead of a
raw test command, and SHALL explain that boss agents share the suite lock
unless the operator switched it off for a fast host.

#### Scenario: Apply uses boss test

- **WHEN** an apply agent needs to run the project tests
- **THEN** the procedure says to call `boss test` for its change and project,
  not to run `./tests/run.sh` or another raw command

#### Scenario: Explorer uses boss test

- **WHEN** the Explorer runs a suite manually
- **THEN** the procedure says to use `boss test` so it shares the lock with
  apply agents and finish

#### Scenario: Opt-out is documented

- **WHEN** the operator runs on a fast server
- **THEN** the procedure names `[tests] suite_lock = false` and
  `BOSS_SUITE_LOCK=off` as the opt-out
