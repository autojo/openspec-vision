# Spec Delta

## Purpose

Selects the engine and model for the plan, apply and review roles and runs each
role in its own Herdr tab with the right workspace, command spelling and
delivery checks.

## ADDED Requirements

### Requirement: Role runners select the engine per role

The runtime SHALL resolve a runner for each role in this order: an explicit
`--runner`, a `runner:` bullet in the change or mission, then the role default
from `[roles]`. The apply default SHALL be the cheap DeepSeek runner. The review
runner SHALL use a different model vendor than the resolved apply runner; a
same-vendor review SHALL be reported as a gap and SHALL NOT be called
independent.

#### Scenario: Default apply runner

- **WHEN** a dispatch names no runner and the change declares none
- **THEN** the apply uses the `[roles.apply]` runner, which defaults to DeepSeek

#### Scenario: Change bullet overrides the default

- **WHEN** a change or mission bullet declares `runner: claude-opus` and no
  `--runner` is given
- **THEN** that change uses `claude-opus` for its apply

#### Scenario: Explicit runner wins

- **WHEN** the operator passes `--runner gpt`
- **THEN** the dispatch uses `gpt` even if the change declares another runner

#### Scenario: Same-vendor review is a gap

- **WHEN** the resolved review runner uses the same vendor as the resolved apply
  runner
- **THEN** the result reports the review as a gap and does not call it
  independent

### Requirement: Plan starts in its own Herdr tab

`boss plan start <scope>` SHALL create a Herdr tab in the boss workspace, start
an agent named `plan-<scope>` with the resolved plan runner, and send the
planning prompt there. It SHALL NOT start a headless OpenCode session.

#### Scenario: Plan tab in the boss workspace

- **WHEN** the Explorer runs `boss plan start` inside Herdr
- **THEN** the runtime creates a tab in the Explorer's workspace and starts the
  plan agent there with the plan runner

#### Scenario: No headless plan session

- **WHEN** a plan starts
- **THEN** no `opencode run` session and no `--agent` subagent is created

#### Scenario: Outside Herdr

- **WHEN** `boss plan start` runs outside a Herdr pane
- **THEN** it fails with `not_in_herdr` and creates nothing

### Requirement: Plan prompt explores before it proposes

The plan prompt SHALL begin with the engine's explore command, SHALL settle the
open questions with the operator, and SHALL name the propose command only for
the step after the exploration is complete.

#### Scenario: Explore first

- **WHEN** the plan agent receives the prompt
- **THEN** the first instruction is the explore command for the change scope

#### Scenario: Propose after exploration

- **WHEN** the exploration has settled the open questions
- **THEN** the prompt instructs the agent to run the propose command and write
  the artifacts

### Requirement: Review starts in its own Herdr tab

A review start SHALL create a Herdr tab in the apply or worktree workspace,
start `review-<change>` with the review runner, and keep the session open for
re-review. It SHALL NOT create a headless job or a subagent.

#### Scenario: Review tab beside the apply

- **WHEN** the Explorer starts the independent review
- **THEN** the runtime creates a review tab in the workspace of the reviewed
  apply and starts the review agent there

#### Scenario: Same session re-reviews

- **WHEN** the apply has fixed a finding
- **THEN** the Explorer prompts the same review agent again instead of starting
  a new session

#### Scenario: No headless review

- **WHEN** a review starts
- **THEN** no `boss job --role review` and no OpenCode subagent is created

### Requirement: Review tab is read-only for code

The review agent SHALL be read-only for code and may write only under
`reviews/`. An OpenCode review SHALL use the `boss-review` profile; a Claude
review SHALL use a tool policy that denies edits outside `reviews/`.

#### Scenario: Code edit is denied

- **WHEN** the review agent tries to edit or write a code file
- **THEN** the tool call is denied

#### Scenario: Review file is allowed

- **WHEN** the review agent writes `reviews/<sha>-independent.md`
- **THEN** the write is allowed

### Requirement: Engine command spelling

The runtime SHALL map the runner engine to its OpenSpec command spelling:
OpenCode uses `/opsx-explore`, `/opsx-propose` and `/opsx-apply`; Claude Code
uses `/opsx:explore`, `/opsx:propose` and `/opsx:apply`. An unknown engine SHALL
fail instead of guessing a spelling.

#### Scenario: OpenCode spelling

- **WHEN** the plan or apply runner uses OpenCode
- **THEN** the prompt uses the dash spelling for the OpenSpec commands

#### Scenario: Claude Code spelling

- **WHEN** the plan or apply runner uses Claude Code
- **THEN** the prompt uses the colon spelling for the OpenSpec commands

#### Scenario: Unknown engine

- **WHEN** a runner names an engine with no known command spelling
- **THEN** the start fails instead of sending a guessed command

### Requirement: Workspace placement keeps parallelism

The plan tab SHALL be created in the boss workspace. Apply and review tabs SHALL
use the apply workspace, the project checkout or the worktree workspace, and a
worktree apply SHALL keep its own workspace so `max_parallel` remains available.

#### Scenario: Plan stays with the boss

- **WHEN** the plan tab is created
- **THEN** it lives in the Explorer's workspace, not in a worktree workspace

#### Scenario: Worktree apply keeps its workspace

- **WHEN** an apply runs in a worktree
- **THEN** its tab and review tab use that worktree's workspace

#### Scenario: Parallel applies still start

- **WHEN** `max_parallel` is greater than one and two changes are dispatched
- **THEN** each worktree apply has its own workspace and neither blocks the
  other

### Requirement: Prompt delivery is verified before retry

When a Herdr prompt returns `agent_prompt_stalled` or a timeout, the runtime
SHALL check the pane output and the agent session before resending. If the
prompt was delivered, it SHALL NOT send it again.

#### Scenario: Fast turn was delivered

- **WHEN** the agent answered so quickly that Herdr missed the working state
- **THEN** the runtime records the prompt as delivered and does not resend it

#### Scenario: Prompt was not delivered

- **WHEN** the pane shows no trace of the prompt and the agent is still idle
- **THEN** the runtime retries the prompt within its budget
