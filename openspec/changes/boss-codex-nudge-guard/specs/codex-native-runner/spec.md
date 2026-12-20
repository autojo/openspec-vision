# Spec Delta

## ADDED Requirements

### Requirement: Codex rate-limit nudge suppression

Every native Codex start SHALL pass
`--config notice.hide_rate_limit_model_nudge=true` by default so boss-managed
tabs do not show Codex's low-credit model-switch nudge. The runtime SHALL NOT
modify `~/.codex/config.toml`, and an explicit
`notice.hide_rate_limit_model_nudge` setting in runner `args` SHALL take
precedence without being duplicated.

#### Scenario: Default start suppresses the nudge

- **WHEN** a Codex runner starts without an explicit
  `notice.hide_rate_limit_model_nudge` setting in `args`
- **THEN** its start arguments include
  `--config notice.hide_rate_limit_model_nudge=true` alongside the mapped
  model, effort and bypass default

#### Scenario: Explicit nudge setting takes precedence

- **WHEN** a Codex runner's `args` already set
  `notice.hide_rate_limit_model_nudge`
- **THEN** the runtime keeps that explicit setting and does not add a second
  `notice.hide_rate_limit_model_nudge` argument

#### Scenario: User Codex configuration stays untouched

- **WHEN** the runtime starts a Codex apply, session, plan or review tab
- **THEN** `~/.codex/config.toml` is unchanged and the nudge suppression is
  scoped to the boss-managed start invocation
