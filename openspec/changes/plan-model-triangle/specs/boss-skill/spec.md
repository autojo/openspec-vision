# Spec Delta

## ADDED Requirements

### Requirement: Shared run names the provider triangle

The shared run procedure SHALL name the provider triangle: plan on GPT-6.2 Sol
at xhigh, apply on DeepSeek, review on a third vendor (Claude Opus 5 at xhigh).
A plan and a review by the same vendor SHALL be reported as a gap, not as an
independent review.

#### Scenario: Shared block carries the triangle

- **WHEN** the shared run block is read
- **THEN** it names the plan, apply and review vendors and the xhigh efforts

#### Scenario: Same-vendor plan and review

- **WHEN** the plan and review models share a vendor
- **THEN** the run reports the gap instead of claiming independence
