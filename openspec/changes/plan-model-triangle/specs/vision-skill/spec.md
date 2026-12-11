# Spec Delta

## ADDED Requirements

### Requirement: Planning model is a strong outside vendor

The plan phase SHALL plan on a strong model of another vendor than the apply
model, and the review SHALL use a third vendor. The default triangle is
`openai/gpt-6.2-sol#xhigh` for plan, DeepSeek for apply, and
`claude-agent/claude-opus-5#xhigh` for review. The plan role SHALL be documented
with `[jobs.plan]` (`selector = "openai/gpt-6.2-sol#xhigh"`,
`agent = "boss-plan"`) and `[model_roles] plan`.

#### Scenario: Planning uses the plan selector

- **WHEN** the skill plans a feature
- **THEN** the plan role uses `openai/gpt-6.2-sol#xhigh` and the `boss-plan`
  agent, not the apply model

#### Scenario: Plan and review share a vendor

- **WHEN** the configured plan and review models come from the same vendor
- **THEN** the skill reports the planning/review gap instead of calling the
  review independent

### Requirement: Plan role snippet is documented

The repository SHALL document the `[jobs.plan]`, `[runners.plan-gpt]` and
`[model_roles] plan` snippet in `README.md` and the skill text because it ships
no `boss.toml` template. It SHALL NOT edit the operator's
`~/.config/openspec-boss/boss.toml`.

#### Scenario: Operator applies the snippet

- **WHEN** the operator reads the plan-role documentation
- **THEN** it contains the exact `[jobs.plan]` selector and agent and the
  `[model_roles] plan` mapping to `plan-gpt`
