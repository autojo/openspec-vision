# Spec Delta

## ADDED Requirements

### Requirement: Agent policy configuration

The project `boss.toml` SHALL accept an optional `[agent]` table with `enabled`, `max_auto_retries` (default 2), `max_auto_extra_rounds` (default 2), `heartbeat_s` (default 600) and optional `notify_command`. Agent policy SHALL be enabled by default only when `roles.boss` is configured; explicit `enabled = false` disables autonomous decisions.

#### Scenario: Defaults when agent table omitted

- **WHEN** a project configures `roles.boss` and omits `[agent]`
- **THEN** autonomous policy is enabled with two retries, two extra rounds per budget occurrence, a 600-second heartbeat interval, and no notifier runs

#### Scenario: Heartbeat interval is configurable

- **WHEN** the project sets `[agent] heartbeat_s = 300`
- **THEN** active-turn heartbeat events use a 300-second slot interval

#### Scenario: Disable autonomous decisions

- **WHEN** the project sets `[agent] enabled = false`
- **THEN** no boss-agent decision is recorded and decision events keep the existing operator-request flow

### Requirement: Agent configuration validation

Invalid types, unknown keys or invalid limits in `[agent]` SHALL fail with a named agent-config error without changing project state.

#### Scenario: Invalid agent settings rejected

- **WHEN** `[agent]` has a negative retry cap, non-integer limit, unknown key or non-boolean `enabled`
- **THEN** configuration validation fails with a named agent-config error without changing project state
