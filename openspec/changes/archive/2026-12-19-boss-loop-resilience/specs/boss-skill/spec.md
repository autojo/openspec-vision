# Spec Delta

## MODIFIED Requirements

### Requirement: Autonomous loop procedure

The boss skill SHALL tell the agent to maintain the visible goal/queue/status,
select one active change, run per-change exploration and apply in native Herdr
worker tabs, enforce tests and optional review, archive, and continue until the
operator stops. It SHALL NOT reference missions, parallel slots or worktrees. It
SHALL name the project `[limits]` budgets and explain that an explicit resume
continues a budget pause with a fresh window.

#### Scenario: Skill continues autonomously

- **WHEN** a change archives and a next change is available
- **THEN** the skill updates queue and journal and continues without asking for approval

#### Scenario: Skill stops on operator request

- **WHEN** the operator stops the loop
- **THEN** the skill stops starting new work and reports the current state

#### Scenario: Skill explains budget resume

- **WHEN** the agent reports a `tests_failed` or `review_findings` pause
- **THEN** the skill names the effective limit and says that an explicit resume
  continues the pending fix in a fresh budget window
