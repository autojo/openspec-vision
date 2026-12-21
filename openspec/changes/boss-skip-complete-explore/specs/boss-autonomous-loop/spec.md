# Spec Delta

## MODIFIED Requirements

### Requirement: Per-change exploration

Before applying a change, the boss SHALL check whether the active change
already has complete OpenSpec artifacts (proposal, specs, design, tasks).
When present, it SHALL skip exploration, record the skip in the journal and
advance directly to apply without starting a plan worker or plan quota check.
Otherwise it SHALL explore the change and create or update its artifacts. It
SHALL NOT require a global `vision.md`, milestone or mission document.

#### Scenario: Fresh exploration per change

- **WHEN** the boss starts a change from the queue or goal and its artifacts are incomplete or missing
- **THEN** it runs an exploration for that change and writes its OpenSpec artifacts before apply starts

#### Scenario: Complete prewritten change skips exploration

- **WHEN** a queued or goal-derived change already has proposal, specs, design and tasks artifacts
- **THEN** the boss skips the exploration worker and plan quota check, records the skip in the journal and advances directly to apply

#### Scenario: Incomplete prewritten change still explores

- **WHEN** a queued change has only some of the proposal, specs, design or tasks artifacts
- **THEN** the boss runs exploration as before and pauses with `artifacts_missing` when the artifacts remain incomplete

#### Scenario: Resumed artifacts-missing change skips after artifacts arrive

- **WHEN** an `artifacts_missing` pause is retried after the operator supplied the complete artifacts
- **THEN** the resumed explore phase skips the planner and starts apply

#### Scenario: No vision master plan

- **WHEN** a change runs
- **THEN** it does not read or require `openspec/vision.md` or milestone phases
