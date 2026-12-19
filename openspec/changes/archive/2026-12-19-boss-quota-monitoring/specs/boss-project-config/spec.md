# Spec Delta

## MODIFIED Requirements

### Requirement: Slim project configuration schema

The project `boss.toml` SHALL contain only the project's roles, runners, minimal
model/provider/cost metadata, test command, optional review configuration and
optional `[quota]` thresholds/poll settings. Global defaults, project
registries, nested profile/agent tables and mission configuration SHALL NOT be
required or accepted as the old global layout.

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

## ADDED Requirements

### Requirement: Quota configuration validation

The project config validator SHALL accept only an optional `[quota]` table with
`enabled`, `five_hour_stop_percent`, `week_stop_percent`, `poll_s` and optional
`claude`/`codex` override tables containing the same numeric settings. Invalid
percentages or non-positive poll intervals SHALL fail with a named
configuration error.

#### Scenario: Defaults when omitted

- **WHEN** the project has no `[quota]` table
- **THEN** quota monitoring uses the 90%/97% defaults and the default poll interval

#### Scenario: Invalid threshold rejected

- **WHEN** a quota threshold is outside 1..100 or not an integer
- **THEN** config validation rejects the project file with a named quota-config error

#### Scenario: Malformed quota table rejected

- **WHEN** `[quota]` or a per-harness quota table has a non-table or unknown shape
- **THEN** config validation rejects the project file instead of silently ignoring quota settings
