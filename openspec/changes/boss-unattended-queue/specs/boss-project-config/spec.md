# Spec Delta

## ADDED Requirements

### Requirement: Project policy for unattended budget continuation

Project configuration SHALL accept optional non-negative integer allowances `[unattended].extra_test_fix_windows` and `[unattended].extra_review_windows`, defaulting to zero. A queue run SHALL apply these allowances independently per active change. Boss SHALL validate the values and preserve the operator-owned project config.

#### Scenario: An existing config has no unattended policy

- **WHEN** a project starts a queue run with an existing config that omits one or both options
- **THEN** each omitted allowance is zero and existing base limits still apply

#### Scenario: A configured allowance is change-local

- **WHEN** a project authorizes one extra test-fix window and zero extra review windows
- **THEN** each queued change can use at most one automatic test-fix continuation and no automatic review continuation
- **AND** a later change starts with its own configured allowance

#### Scenario: Invalid allowance is rejected

- **WHEN** an allowance is negative, fractional or otherwise invalid
- **THEN** configuration validation reports the relevant key and the queue run fails before starting work
