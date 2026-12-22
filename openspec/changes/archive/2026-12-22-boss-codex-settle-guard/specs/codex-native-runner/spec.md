# Spec Delta

## ADDED Requirements

### Requirement: Codex worker turn settle evidence

The runtime SHALL NOT treat a Codex worker turn as settled from a single Herdr idle/done transition alone when readable Codex session or project activity shows the turn is still running or writing. It SHALL require a bounded quiet/complete evidence check before advancing or pausing, record the observed evidence in state or journal, and fall back to the existing settle timeout when no readable evidence exists.

#### Scenario: Early idle with ongoing writes does not settle

- **WHEN** Herdr reports idle for a Codex plan worker but readable session or file activity shows the worker is still writing
- **THEN** the runtime keeps waiting within the bounded guard instead of advancing to the artifact check

#### Scenario: Quiet Codex turn settles normally

- **WHEN** a Codex worker finishes and its session and project activity remain quiet through the evidence check
- **THEN** the turn settles and the normal next phase runs

#### Scenario: Unreadable evidence uses existing fallback

- **WHEN** no readable Codex session or activity evidence exists for a worker whose Herdr state is terminal
- **THEN** the runtime uses the existing Herdr fallback and timeout behavior without inventing evidence, and a non-terminal working state still waits or times out instead of settling

#### Scenario: Stuck worker times out

- **WHEN** activity continues or the worker never becomes quiet beyond the bounded guard timeout
- **THEN** the runtime pauses with the existing named settle timeout result and records the evidence
