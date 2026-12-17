# Spec Delta

## MODIFIED Requirements

### Requirement: Herdr integration
The installer SHALL install or update the Herdr integration for `opencode`,
`claude` and `codex` when `herdr` is available, and SHALL fail with a clear
update hint when the `opencode` or `codex` integration is not current.

#### Scenario: Integration refreshed
- **WHEN** the Herdr integration for `opencode`, `claude` or `codex` is missing or outdated
- **THEN** the installer installs the current integration for that tool

#### Scenario: Codex integration not current
- **WHEN** the Herdr codex integration remains stale after installation
- **THEN** the installer exits non-zero and names the update hint
