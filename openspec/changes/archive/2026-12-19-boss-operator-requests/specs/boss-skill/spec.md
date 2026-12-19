# Spec Delta

## ADDED Requirements

### Requirement: Operator request handling in the boss skill

The boss skill SHALL instruct the agent to present a pending operator request
with its stop kind, reason, tailored choices and exact `boss answer`/`boss
resume` commands whenever `boss run`, `boss status` or `boss request` reports
one, and to wait for the operator's own decision. The skill SHALL NOT choose or
answer a request on the operator's behalf, SHALL NOT edit `[limits]` in
`boss.toml` to unblock an occurrence, and SHALL explain that `continue-extra`
applies only to the current window.

#### Scenario: Skill surfaces the pending request

- **WHEN** `boss run` ends with `pending_operator_request` or `boss status` shows a pending request
- **THEN** the skill reports the request id, stop kind, reason and every offered choice to the operator and asks which choice to record

#### Scenario: Skill does not answer for the operator

- **WHEN** no operator decision has been given
- **THEN** the skill runs neither `boss answer` nor `boss resume` to continue the paused loop and does not edit `boss.toml`

#### Scenario: Skill reports per-occurrence continuation

- **WHEN** the operator chooses a budget continuation
- **THEN** the skill records that exact answer and resumes, and reports that any extra rounds apply only to this window and not to later changes or projects
