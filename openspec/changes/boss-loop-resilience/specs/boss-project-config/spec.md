# Spec Delta

## MODIFIED Requirements

### Requirement: Slim project configuration schema

The project `boss.toml` SHALL contain only the project's roles, runners, minimal
model/provider/cost metadata, test command, optional review configuration,
optional `[quota]` thresholds/poll settings and optional `[limits]` round
budgets. Global defaults, project registries, nested profile/agent tables and
mission configuration SHALL NOT be required or accepted as the old global
layout.

#### Scenario: Minimal runner configuration

- **WHEN** a project configures a runner and role for Codex, Claude Code or OpenCode
- **THEN** the runner resolves with its kind, model, effort and start arguments from the project file

#### Scenario: Optional review off

- **WHEN** the project omits a review runner
- **THEN** the configuration is valid and the loop skips independent review

#### Scenario: Test command configured

- **WHEN** the project declares its test command
- **THEN** the autonomous loop uses that command for the hard test gate

#### Scenario: Optional quota thresholds

- **WHEN** a project declares `[quota]` thresholds or per-harness overrides
- **THEN** the configuration is valid and the quota evaluator uses those values instead of the defaults

#### Scenario: Optional loop limits

- **WHEN** a project declares `[limits]` round budgets
- **THEN** the configuration is valid and the loop uses those limits for its budget windows

## ADDED Requirements

### Requirement: Limits configuration validation

The project config validator SHALL accept an optional `[limits]` table with
`max_apply_fix_rounds` and `max_review_rounds`, each a positive integer.
Omitted values SHALL default to 3 test-fix attempts and 5 review rounds, and
the existing `BOSS_MAX_APPLY_FIX_ROUNDS` and `BOSS_MAX_REVIEW_ROUNDS`
environment overrides SHALL win over project configuration.

#### Scenario: Defaults when omitted

- **WHEN** the project has no `[limits]` table
- **THEN** the loop uses 3 test-fix attempts and 5 review rounds per window

#### Scenario: Project limits are used

- **WHEN** the project sets `[limits] max_review_rounds = 20` and
  `max_apply_fix_rounds = 6`
- **THEN** budget windows use 20 review rounds and 6 test-fix attempts without
  environment overrides

#### Scenario: Environment overrides project limits

- **WHEN** the project sets a limit and the matching environment variable is set
- **THEN** the environment value is effective for that process

#### Scenario: Invalid limits rejected

- **WHEN** a limit is not an integer or is less than 1, or `[limits]` contains
  an unknown key or non-table shape
- **THEN** config validation rejects the project file with a named config error
