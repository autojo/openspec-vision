# Spec Delta

## Purpose

Defines the dispatch warning when a `--note` contradicts the runner's commit
policy and the result field that exposes the effective policy.

## ADDED Requirements

### Requirement: Dispatch warns when the note contradicts the commit policy

When a runner's `commit` policy is `agent` and the note asks not to commit, or
the policy is `explorer` and the note asks the agent to commit, dispatch SHALL
add a warning naming the runner and the policy.

#### Scenario: Agent runner with a do-not-commit note

- **WHEN** `claude-opus-commit` (`commit = "agent"`) is dispatched with
  `--note "Nicht committen"`
- **THEN** the result warnings include a conflict naming the runner and policy

#### Scenario: Explorer runner with a commit note

- **WHEN** an `explorer` runner is dispatched with a note asking the agent to commit
- **THEN** the result warnings include the opposite conflict

#### Scenario: Matching note is quiet

- **WHEN** the note agrees with the policy
- **THEN** no commit-policy warning is added

### Requirement: Dispatch result exposes the commit policy

The dispatch result JSON SHALL include `commit_policy` with the same value the
apply state records.

#### Scenario: Policy field present

- **WHEN** a dispatch starts or returns an already-running apply
- **THEN** the JSON contains `commit_policy` (`agent` or `explorer`)
