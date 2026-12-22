# Spec Delta

## ADDED Requirements

### Requirement: Bounded artifact guard before artifacts_missing

After a plan worker settles, if required artifacts are not yet present, the runtime SHALL check worker activity and allow a bounded stabilization window while activity or artifact writes continue. It SHALL pause with `artifacts_missing` only after the worker is genuinely quiet and artifacts remain incomplete or missing, and the guard SHALL be bounded so a stuck worker still reaches the existing settle timeout.

#### Scenario: Late artifacts avoid premature pause

- **WHEN** a Codex plan worker settles early but writes the required artifacts during the bounded guard window, including after a quiet gap longer than the quiet window
- **THEN** the runtime waits for the artifacts, records that exploration completed, and advances to apply without creating `artifacts_missing`

#### Scenario: Genuinely missing artifacts still pause

- **WHEN** the plan worker is quiet after the bounded guard and required artifacts are still incomplete or missing
- **THEN** the runtime pauses with `artifacts_missing` and creates the existing operator request with the artifact evidence

#### Scenario: Active worker extends the guard only within bounds

- **WHEN** the plan worker remains active or keeps writing during the stabilization window
- **THEN** the runtime waits while the bounded deadline allows and never creates an artifact-missing request while the worker is still active

#### Scenario: Stuck worker reaches timeout

- **WHEN** the worker does not become quiet before the guard deadline
- **THEN** the runtime ends with the existing settle-timeout outcome, preserving the worker evidence and active change
