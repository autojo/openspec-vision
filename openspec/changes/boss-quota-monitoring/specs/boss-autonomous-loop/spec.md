# Spec Delta

## ADDED Requirements

### Requirement: Quota-aware waiting and automatic resume

When quota gating blocks a worker start or a post-turn check, `boss run` SHALL
wait inside the same run until the blocking quota resets, checking for an
operator stop while waiting, and SHALL then continue the same active change and
phase or the next queued change. It SHALL NOT require a manual `boss resume`
for a quota reset and SHALL NOT create a duplicate change.

#### Scenario: Active change interrupted by quota resumes

- **WHEN** an active change is paused in `waiting_quota` during explore, apply or review
- **THEN** after the blocking quota resets `boss run` continues the same branch, change and phase automatically

#### Scenario: Queued change blocked by quota starts later

- **WHEN** the next queued change could not start because quota was blocked
- **THEN** after reset `boss run` starts that same queued change without losing its queue position

#### Scenario: Stop during a quota wait

- **WHEN** the operator requests `boss stop` while `boss run` is waiting for quota
- **THEN** the run stops at the next check interval and leaves the waiting state inspectable

#### Scenario: Restart during a quota wait

- **WHEN** the boss process dies or the machine restarts while waiting for quota
- **THEN** the next `boss run` reads the persisted waiting state and resumes waiting or continues after the recorded reset time

#### Scenario: No duplicate work while waiting

- **WHEN** quota is blocked before a change or phase starts
- **THEN** the loop does not create a second branch, worker tab or duplicate active change
