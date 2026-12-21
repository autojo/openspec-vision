# Spec Delta

## ADDED Requirements

### Requirement: Claude Code OpenSpec command spellings

For `kind = "claude"`, runtime apply templates, explore prompts and plan prompts SHALL use `/openspec-apply-change`, `/openspec-explore` and `/openspec-propose`. Claude prompts SHALL reject `/opsx:` spellings, and Codex and OpenCode spellings SHALL remain unchanged.

#### Scenario: Claude default apply template

- **WHEN** the runtime resolves a default apply template for a Claude runner without a configured `apply` value
- **THEN** the template is `/openspec-apply-change {change}`

#### Scenario: Claude explore and propose prompt

- **WHEN** the runtime composes an explore or plan prompt for a Claude runner
- **THEN** it names `/openspec-explore` for exploration and `/openspec-propose` for creating artifacts

#### Scenario: Wrong Claude spelling rejected

- **WHEN** a Claude plan prompt begins with `/opsx:explore` or `/opsx:propose`
- **THEN** plan start fails with `plan_prompt_engine` and starts no worker

#### Scenario: Other engine spellings unchanged

- **WHEN** the runtime resolves Codex or OpenCode apply, explore or propose spellings
- **THEN** it keeps `$openspec-*` for Codex and `/opsx-*` for OpenCode as before
