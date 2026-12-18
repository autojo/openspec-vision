# Spec Delta

## Purpose

Runs apply and review work as independent OpenCode jobs and starts the
interactive planning session, all with pinned model selectors, durable state, a
detached waiter and a structured result the boss can route without reviewing the
code itself.

## ADDED Requirements

### Requirement: Job start pins role, model and worktree

A job start SHALL create or reuse the change's worktree, start an OpenCode
session through `opencode run --session`, and pin the full model selector
(`provider/model#variant`) named by the job's role. It SHALL record the returned
session id before the first turn can settle.

#### Scenario: New apply job

- **WHEN** the boss starts an apply job for a change
- **THEN** the job has a worktree, a session id and the apply role's model
  selector, and its state phase is running

#### Scenario: Model or session cannot start

- **WHEN** the configured selector, its variant or the session cannot be
  created
- **THEN** the start fails with a named error and leaves no job in a running
  phase

### Requirement: Role selectors pin model and effort

The job configuration SHALL map `plan`, `boss`, `apply` and each review role to
a full model selector (`provider/model#variant`), where the variant is the
reasoning effort. A selector whose variant the model does not offer SHALL fail
the start, and status SHALL show the selector that was used.

#### Scenario: GPT Sol at maximum effort

- **WHEN** the plan or review role is configured as `openai/gpt-6.2-sol#max`
- **THEN** the OpenCode session starts with that selector and the state records
  the variant `max`

#### Scenario: Unknown variant

- **WHEN** a role names a variant the model does not offer
- **THEN** the start fails with a named error instead of falling back to the
  default effort

### Requirement: Review roles keep separate state

The configuration SHALL allow one or more review roles (for example `review`
and `review-gpt`). Each review role SHALL keep its own job state and result, so
two reviewers can review the same commit.

#### Scenario: Two reviewers on one commit

- **WHEN** `review` and `review-gpt` are started for the same change
- **THEN** each role has its own state and result

### Requirement: Planning runs in the plan tab

The `plan` role from `[roles]` SHALL start an interactive Herdr tab with the
resolved plan runner and no worktree. That tab may write `openspec/` and SHALL
NOT implement code; the boss SHALL NOT plan. The additive `boss job` API keeps
its apply/review roles separately.

#### Scenario: Planning session

- **WHEN** the boss starts the planning role
- **THEN** the `plan-<scope>` tab runs on the `[roles.plan]` runner without a
  worktree and may write `openspec/`, while the boss does not plan

### Requirement: Job state is durable

The job state SHALL carry the change, role, phase, session id, worktree,
branch, base SHA, model selector, round and waiter pid, and SHALL remain
readable after the boss session restarts.

#### Scenario: Boss restarts during a job

- **WHEN** the boss reads the job after a restart
- **THEN** status reports the same session id, worktree and phase that the
  start recorded

### Requirement: A settled job wakes the boss

When a job settles, a waiter SHALL record the result and wake the boss by
continuing the boss's own OpenCode session (`opencode run --session
<boss-session-id>`). The wake SHALL NOT depend on Herdr, an ACP supervisor or a
pane.

#### Scenario: Turn ends

- **WHEN** a job reaches `end_turn`
- **THEN** the waiter records the result and wakes the boss once with the
  change and job id

#### Scenario: Boss is not reachable

- **WHEN** the boss session is busy or the wake call fails
- **THEN** the waiter retries with backoff and the result stays readable in the
  job state

### Requirement: Jobs return a structured result

A settled job SHALL record a JSON result with the stop status, session id and
model selector. A review job SHALL additionally carry a machine readable verdict
(`clean` or `findings`) and the path of its review file, so the boss can route
it without reading the review prose.

#### Scenario: Review is clean

- **WHEN** a review job ends with no findings
- **THEN** its result has verdict `clean` and a review file path

#### Scenario: Review has findings

- **WHEN** a review job ends with findings
- **THEN** its result has verdict `findings` and a review file path

### Requirement: Cancel keeps the evidence

Cancel SHALL stop the running turn and the waiter, mark the job cancelled, and
SHALL NOT delete the OpenCode session, the worktree or the job state.

#### Scenario: Cancel a running job

- **WHEN** the boss cancels a job
- **THEN** its phase is cancelled and its worktree and session still exist for
  inspection

### Requirement: The review role cannot edit code

Each review role SHALL start with an OpenCode agent or permission set that
denies editing code and any file outside `reviews/`; it SHALL be allowed to
write its own review file under `reviews/`. The apply role may edit its
worktree.

#### Scenario: Reviewer tries to edit code

- **WHEN** a review job attempts to edit a source file
- **THEN** the action is denied and the job can still report its findings

#### Scenario: Reviewer writes its review

- **WHEN** a review job writes `reviews/<sha>-independent.md`
- **THEN** the write is allowed

### Requirement: The job path does not need Herdr

Start, settle, status and collect SHALL work without Herdr or an ACP
supervisor; only the OpenCode session store and the boss session id are
required.

#### Scenario: No Herdr on PATH

- **WHEN** Herdr is not installed and a job is started and settled
- **THEN** the job reaches `end_turn` and the boss is woken
