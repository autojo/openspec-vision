# Spec Delta

## ADDED Requirements

### Requirement: Agent and notification policy configuration

The project `boss.toml` SHALL accept an optional `[agent]` table with `enabled` (boolean), `max_auto_retries` (positive integer, default 2), `max_auto_extra_rounds` (non-negative integer, default 2) and `notify_command` (string command, optional). Agent policy SHALL be enabled by default only when `roles.boss` is configured; explicit `enabled = false` disables autonomous decisions. Unknown keys, wrong types or invalid limits SHALL fail with a named configuration error.

#### Scenario: Defaults when agent table omitted

- **WHEN** a project configures `roles.boss` and omits `[agent]`
- **THEN** autonomous policy is enabled with two retries and two extra rounds per budget occurrence, and no notifier runs

#### Scenario: Disable autonomous decisions

- **WHEN** the project sets `[agent] enabled = false`
- **THEN** no boss-agent decision is recorded and decision events keep the existing operator-request flow

#### Scenario: Invalid agent settings rejected

- **WHEN** `[agent]` has a negative retry cap, non-integer limit, unknown key or non-boolean `enabled`
- **THEN** configuration validation fails with a named agent-config error without changing project state
