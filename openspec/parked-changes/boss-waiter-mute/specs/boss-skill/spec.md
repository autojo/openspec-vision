# Spec Delta

## ADDED Requirements

### Requirement: The shared procedure explains the muted waiter

The shared run procedure SHALL state that `boss wait` proves the waiter process
lives, not that a wake will arrive; after a model mismatch the waiter may be
muted until the runtime clears the flag or `boss wait` acknowledges it. It SHALL
allow one `herdr agent wait` when a named gap exists, and SHALL state that a
`boss.toml` change does not reach a running apply, so a different declared model
needs a new dispatch.

#### Scenario: Wait does not prove a wake

- **WHEN** the Explorer reads the shared procedure before waiting on a change
- **THEN** it learns that `boss wait` only checks the process and that a muted
  waiter needs the status flag or a new dispatch

#### Scenario: One wait for a named gap

- **WHEN** the status reports a muted waiter or another named delivery gap
- **THEN** the Explorer may run one bounded `herdr agent wait` instead of polling

#### Scenario: Config change needs a new dispatch

- **WHEN** the operator corrects the runner model in `boss.toml`
- **THEN** the skill says the running apply keeps its frozen declaration and a
  new dispatch is required

### Requirement: The shared block states the transition rule

The shared run procedure SHALL give the short transition rule for a muted
waiter: read `model.mismatch_reported` from `boss status --json`, and if it is
true, wait once on the agent pane or hand the decision to the operator.

#### Scenario: Transition rule present

- **WHEN** the Explorer encounters a model mismatch in a running apply
- **THEN** the procedure names the status flag and the single allowed wait
