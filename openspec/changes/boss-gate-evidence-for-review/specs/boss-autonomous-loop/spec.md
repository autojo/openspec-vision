# Spec Delta

## ADDED Requirements

### Requirement: Test gate evidence bound to the reviewed commit

The boss SHALL bind a passing acceptance test gate result to the commit created
from the tested work and SHALL supply that evidence to independent review for
the same SHA. The evidence SHALL identify the result, executed test count,
configured command and log path. A gate result without a matching tested commit
SHALL NOT be presented as verified evidence for review.

#### Scenario: Passing gate is bound to the new commit

- **WHEN** the acceptance test gate passes and the boss commits the tested work
- **THEN** the recorded gate evidence carries the new commit SHA as its tested commit

#### Scenario: Review receives verified gate evidence

- **WHEN** review starts for a commit with matching passing gate evidence
- **THEN** the review prompt contains the result, executed test count, configured command and log path for that SHA

#### Scenario: Stale gate result is not verified evidence

- **WHEN** review starts for a SHA whose gate evidence belongs to another commit or is missing
- **THEN** the review prompt does not present that result as verified evidence for the reviewed SHA

### Requirement: Reviewer relies on gate evidence without rerunning the full suite

The boss SHALL instruct an independent reviewer not to rerun the full
configured acceptance suite, regardless of project instructions such as
`AGENTS.md` or task lists. The reviewer SHALL focus on the committed diff,
specs, tests, targeted diagnostics, mutations and the plausibility of the
supplied gate evidence. When verified passing gate evidence for the reviewed
SHA is missing, the reviewer SHALL report a finding instead of rerunning the
full suite.

#### Scenario: Reviewer prompt forbids repeating the full suite

- **WHEN** the boss composes a review prompt after a passing test gate
- **THEN** the prompt forbids rerunning the full configured suite and lists the verified gate evidence

#### Scenario: Reviewer prompt overrides conflicting project instructions

- **WHEN** a project `AGENTS.md` or task list tells the reviewer to run the full suite
- **THEN** the review prompt still scopes the reviewer to gate evidence, diff review and targeted checks

#### Scenario: Missing verified gate evidence becomes a finding

- **WHEN** the reviewed SHA has no matching verified passing gate evidence
- **THEN** the review prompt tells the reviewer to report that as a finding rather than rerun the full suite
