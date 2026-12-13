# Spec Delta

## ADDED Requirements

### Requirement: Shared run names the provider triangle

The shared run procedure SHALL name the provider triangle: plan on GPT-6.2 Sol
at xhigh in the plan tab, apply on DeepSeek, review on another vendor than the
apply (for example Claude Opus 5 at xhigh). A review and the apply by the same
vendor SHALL be reported as
a gap, not as an independent review. The additive job API keeps its own
`[jobs]` selectors.

#### Scenario: Shared block carries the triangle

- **WHEN** the shared run block is read
- **THEN** it names the plan, apply and review vendors and the xhigh efforts

#### Scenario: Same-vendor review and apply

- **WHEN** the review and apply models share a vendor
- **THEN** the run reports the gap instead of claiming independence
