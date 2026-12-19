# boss-project-config Specification

## Purpose

Defines the single per-project `boss.toml`: discovery in the project root without
a global config registry, slim operator-owned schema, isolation from other
projects, and validation of missing or tracked configuration.

## Requirements

### Requirement: Project-local configuration only

Each project SHALL use its own gitignored `boss.toml` at the project root as
its only boss configuration. The runtime SHALL NOT read or write a global
`~/.config/openspec-boss/boss.toml`, a global project registry, or shared
runner definitions from another project.

#### Scenario: Resolve from project root

- **WHEN** a boss command runs inside a project or with `--project <path>`
- **THEN** it reads that project's root `boss.toml`

#### Scenario: No global config

- **WHEN** a project has no `boss.toml`
- **THEN** the runtime reports a project-config error instead of falling back to a global boss.toml or another project's config

#### Scenario: Isolation between projects

- **WHEN** one project's operator edits its `boss.toml`
- **THEN** boss commands in another project see no change to their runners, roles or models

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

### Requirement: Project configuration is operator-owned

The runtime SHALL treat the project `boss.toml` as operator-owned: it MAY
create a template when explicitly asked or report how to create one, but it
SHALL NOT modify an existing file during normal runs. `boss doctor` SHALL warn
when `boss.toml` is tracked by Git rather than ignored.

#### Scenario: Existing config is not rewritten

- **WHEN** a project already has a `boss.toml`
- **THEN** a boss run does not modify it

#### Scenario: Tracked config warning

- **WHEN** `boss.toml` is tracked by Git in the project
- **THEN** doctor warns that the project-local config should be gitignored

### Requirement: Project identity without a registry

Project identity SHALL be derived from the project path or Git repository root,
not from a `[projects]` table. Named lookup through a global config SHALL NOT
be required; commands SHALL accept the project path or use the current project.

#### Scenario: Current directory project

- **WHEN** the operator runs a boss command inside a project checkout
- **THEN** the project is resolved from that checkout or its Git root

#### Scenario: Explicit path project

- **WHEN** the operator passes `--project /path/to/project`
- **THEN** the runtime resolves that path's root `boss.toml` and project state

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
