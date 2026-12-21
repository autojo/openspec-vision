# Spec Delta

## ADDED Requirements

### Requirement: Claude apply command doctor warning

`boss doctor` SHALL warn read-only when a Claude runner's `apply` template does not name the installed `openspec-apply-change` skill, and `boss init` SHALL emit `apply = "/openspec-apply-change {change}"` for Claude. The runtime SHALL NOT modify an existing project `boss.toml`.

#### Scenario: Legacy Claude spelling is reported

- **WHEN** `boss doctor` inspects a Claude runner whose `apply` template begins with `/opsx:apply`
- **THEN** it reports a warning naming the runner, the template and `/openspec-apply-change`, without modifying `boss.toml`

#### Scenario: Correct Claude template is accepted

- **WHEN** a Claude runner's `apply` template uses `/openspec-apply-change {change}`
- **THEN** the Claude apply-command check reports ok

#### Scenario: Generated template uses Claude skill name

- **WHEN** `boss init` generates a project configuration with a Claude runner
- **THEN** the generated runner uses `apply = "/openspec-apply-change {change}"`
