# Spec Delta

## MODIFIED Requirements

### Requirement: Autonomous loop procedure

The boss skill SHALL delegate the serial change lifecycle to the runtime. It SHALL describe per-change exploration, apply in native Herdr worker tabs, tests, optional review, archive, and progression to the next eligible change. The skill SHALL report queue, goal and status and explain the project budgets and explicit manual resume. It SHALL omit missions, parallel slots and worktrees.

#### Scenario: Skill continues autonomously

- **WHEN** a change archives and a next change is available in the active run mode
- **THEN** the runtime updates the queue and journal and proceeds without requesting approval

#### Scenario: Skill stops on operator request

- **WHEN** the operator asks to stop the loop
- **THEN** the skill invokes `boss stop` and reports the observed stop progress or final result

#### Scenario: Skill explains budget resume

- **WHEN** the agent reports a `tests_failed` or `review_findings` pause
- **THEN** the skill names the effective limit and any pre-authorized windows already used and explains how an explicit resume delivers the pending fix in a fresh window

### Requirement: Operator request handling in the boss skill

The boss skill SHALL report any pending request with its ID, stop kind, reason, tailored choices and exact answer command. It SHALL present an actionable block in an unattended queue run and wait for an operator decision. The agent SHALL preserve the operator's budget configuration and SHALL only record a choice explicitly given by the operator. It SHALL explain the scope of `continue-extra`.

#### Scenario: Skill surfaces the pending request

- **WHEN** `boss run` reports `pending_operator_request` or a project status shows a pending request
- **THEN** the skill reports the request ID, reason and choices and explains the exact next action for the project's current supervision state

#### Scenario: Skill does not answer for the operator

- **WHEN** no operator decision has been given
- **THEN** the agent leaves the request and `boss.toml` untouched and avoids using manual resume to grant continuation

#### Scenario: Skill reports per-occurrence continuation

- **WHEN** the operator chooses a budget continuation
- **THEN** the skill records that answer, lets a healthy supervisor consume it or explicitly resumes an unsupervised run, and explains that extra rounds apply only to the current window

### Requirement: Supervised foreground operation in the boss skill

The boss skill SHALL present supervised queue startup as the default for a queue request. It SHALL document `boss supervise` for explicitly requested continuous queue and goal watching, `boss run` for foreground operation, and `boss dispatch` for manual apply. It SHALL report automatic continuation after quota reset or a recorded answer and SHALL direct stop requests through `boss stop`.

#### Scenario: Skill explains autonomous startup once

- **WHEN** the operator asks how to keep a project running without repeated triggers
- **THEN** the skill explains automatic startup for a queue run and identifies continuous watching as a separate explicit request

#### Scenario: Skill explains answer continuation

- **WHEN** a pending operator request is answered while a supervisor is running
- **THEN** the skill explains that the supervisor consumes the recorded answer automatically

#### Scenario: Skill explains stop and manual dispatch boundaries

- **WHEN** the operator asks how to stop the project or uses `boss dispatch`
- **THEN** the skill explains the relevant behavior of `boss stop` or the one-change manual apply command

## ADDED Requirements

### Requirement: Natural-language queue invocation

When asked to use the Boss skill to work through the queue, the skill SHALL invoke supervised queue startup for the selected project, defaulting to the current project. It SHALL report the returned run state and Herdr location when available. Invoking the skill for this purpose SHALL require neither a separate start instruction nor per-change approval.

#### Scenario: A single request starts a queue run

- **WHEN** a user in a project says “Nutze den Boss-Skill und arbeite die Queue ab” to a fresh OpenCode, Claude Code or Codex session
- **THEN** the skill invokes `boss queue run` and reports the confirmed startup, queue completion, or actionable failure

#### Scenario: Repeat request reports the existing owner

- **WHEN** another session requests the same project's queue while it already runs
- **THEN** the skill reports the existing run and its actual state without launching additional work

#### Scenario: A stale view does not imply progress

- **WHEN** the runtime reports a lock wait, pending decision, unavailable status tab, or failed startup
- **THEN** the skill reports that state with its available evidence
