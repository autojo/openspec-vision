# Spec Delta

## ADDED Requirements

### Requirement: Artifact writing rules

The shared run procedure SHALL make artifacts testable by five rules:
deliverable promises, unhappy paths as scenarios, the page/route/component that
renders or calls the change, one statement per file, and acceptance at the
driver level including absence. Each rule SHALL carry one sentence from the
observed failures.

#### Scenario: Only deliverable promises

- **WHEN** an artifact states a SHALL
- **THEN** it names the implementing file(s) and the test that fails when the
  behaviour is removed

#### Scenario: Unhappy paths are scenarios

- **WHEN** a function has states such as no session, no data, a broken link,
  empty input, a missing row or offline
- **THEN** each state is a scenario

#### Scenario: Where the change lives

- **WHEN** an artifact adds a page element or a link
- **THEN** it names the page, route or component that must render or call it

#### Scenario: One statement per file

- **WHEN** a design changes a statement in documentation or a comment
- **THEN** it lists the text file whose statement changes and keeps it
  consistent with the code

#### Scenario: Acceptance at the driver level

- **WHEN** a test accepts a new behaviour
- **THEN** it checks the page or route the driver sees, and the absence of the
  removed behaviour, not only a unit or a presence

### Requirement: Review questions for navigation and contradictions

The shared review task SHALL ask the reviewer to follow every link and button to
its target, to name older deltas or rules the change supersedes, and to name the
mutation that makes each new assertion fail.

#### Scenario: Follow a link or button

- **WHEN** a change adds or changes a link or button
- **THEN** the review follows it to the target and states what a user sees on
  press

#### Scenario: Contradictory deltas

- **WHEN** a change adds a rule while an older delta still states the opposite
- **THEN** the review names the older delta that must be superseded

#### Scenario: Mutation per assertion

- **WHEN** a change adds an assertion or a test
- **THEN** the review names the mutation that makes it fail
