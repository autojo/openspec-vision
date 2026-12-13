# Spec Delta

## ADDED Requirements

### Requirement: Planning runner is a strong outside vendor

The plan phase SHALL plan on a strong model of another vendor than the apply
model, and the review SHALL use a third vendor. The default triangle is
`openai/gpt-6.2-sol` at `variant = "xhigh"` for plan, DeepSeek for apply, and
`claude-agent/claude-opus-5#xhigh` for review. The plan role SHALL be documented
with `[roles] plan = "plan-gpt"` and the tab runner fields (`kind`, `model`,
`variant`, `agent`); the additive job API keeps `[jobs.plan]`.

#### Scenario: Planning uses the plan tab runner

- **WHEN** the skill plans a feature
- **THEN** the plan tab uses `openai/gpt-6.2-sol` at xhigh and the `boss-plan`
  profile, not the apply model

#### Scenario: Review shares the apply vendor

- **WHEN** the configured review and apply models come from the same vendor
- **THEN** the skill reports the gap instead of calling the review independent
  (a plan and the review sharing a vendor is a planning choice, not the
  independent-review check)

### Requirement: Plan role snippet is documented

The repository SHALL document the `[roles] plan`, `[runners.plan-gpt]` and
`[jobs.plan]` (job API) snippet in `README.md` and the skill text because it
ships no `boss.toml` template. It SHALL NOT edit the operator's
`~/.config/openspec-boss/boss.toml`.

#### Scenario: Operator applies the snippet

- **WHEN** the operator reads the plan-role documentation
- **THEN** it contains the `[roles] plan` mapping to `plan-gpt`, the native
  `plan-gpt` runner fields and the separate `[jobs.plan]` selector
