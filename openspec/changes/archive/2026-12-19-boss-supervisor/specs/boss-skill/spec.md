# Spec Delta

## ADDED Requirements

### Requirement: Supervised foreground operation in the boss skill

The boss skill SHALL document `boss supervise --project <path>` as the
long-lived foreground entry point started once in a persistent Herdr tab, the
automatic continuation after an operator answer or quota wait, and the clean
`boss stop` exit. It SHALL distinguish it from one-shot `boss run` and manual
`boss dispatch`, and SHALL NOT tell the operator to repeatedly re-trigger the
loop while a supervisor is healthy.

#### Scenario: Skill explains autonomous startup once

- **WHEN** the operator asks how to keep a project running without repeated triggers
- **THEN** the skill directs them to start `boss supervise --project <path>` once in a persistent foreground tab and explains that child loops, operator answers, quota resets and new queued work continue automatically

#### Scenario: Skill explains answer continuation

- **WHEN** a pending operator request is answered while a supervisor is running
- **THEN** the skill explains that `boss answer` records the decision and the healthy supervisor consumes it automatically without a separate `boss resume`

#### Scenario: Skill explains stop and manual dispatch boundaries

- **WHEN** the operator asks how to stop the supervisor or uses `boss dispatch`
- **THEN** the skill states that `boss stop` ends both child and supervisor, and that `boss dispatch` is only a one-shot manual apply start rather than a persistent loop
