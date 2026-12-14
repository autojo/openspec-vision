# Spec Delta

## Purpose

Defines named plan, apply and review agents and per-session profiles so several
agents can coexist and a session can select a model set without editing the
global configuration.

## ADDED Requirements

### Requirement: Named agents per role

The configuration SHALL accept `[agents.<role>.<name>]` entries for `plan`,
`apply` and `review`, each naming a runner and optional tag and agent. Agents
of one role SHALL be able to use different runners, and effective tags SHALL
be canonical and unique within the role.

#### Scenario: Two planners and two reviewers configured

- **WHEN** the config defines `plan.deepseek`, `plan.gpt`, `review.claude` and
  `review.deepseek`
- **THEN** each resolves to its own runner, tag and optional agent

#### Scenario: Unknown agent name

- **WHEN** a profile names an agent that is not defined for that role
- **THEN** the command fails with a clear error before creating a tab or state

#### Scenario: Unusable or duplicate tags

- **WHEN** an agent tag has no usable characters after normalization or two
  agents of one role share an effective tag
- **THEN** the config fails with a clear tag error before any command side
  effect

#### Scenario: Agent overrides on apply and Claude tabs

- **WHEN** an apply agent or a Claude plan/review agent sets `agent`
- **THEN** the native start arguments carry `--agent <profile>`
- **WHEN** an OpenCode review requests an agent other than `boss-review`
- **THEN** the start is refused with `review_agent_invalid`

#### Scenario: Explicit runner tag validation

- **WHEN** an explicit `--runner` names a non-canonical tag or a tag already
  used by a configured agent of that role
- **THEN** plan or review start fails before creating a tab or sidecar

### Requirement: A session selects a profile without editing boss.toml

`[profiles.<name>]` SHALL map roles to named agents. A session SHALL select a
profile via `--profile`, `BOSS_PROFILE`, or `boss session --profile`;
resolution order SHALL be explicit `--runner`, change/mission bullet, profile
agent, `[roles]`, then `default`. Invalid profiles or config SHALL fail before
any claim, journal or state write.

#### Scenario: DeepSeek-only session

- **WHEN** a session selects `--profile deepseek` with plan, apply and review
  mapped to DeepSeek agents
- **THEN** every role resolves to DeepSeek and the global `[roles]` stays
  unchanged for other sessions

#### Scenario: Explicit runner still wins

- **WHEN** a profile is active and `--runner` names another runner
- **THEN** the explicit runner is used for that command

#### Scenario: Mission profile flag scope

- **WHEN** `--profile` is passed to a `boss mission` action other than `next`
- **THEN** the command fails with a usage error naming `boss mission next`

#### Scenario: Explicit profile wins over the environment

- **WHEN** `--profile` and `BOSS_PROFILE` name different profiles
- **THEN** the explicit `--profile` is selected

#### Scenario: Status shows the profile

- **WHEN** `boss status --json` runs in a profiled session
- **THEN** it reports the profile and the resolved agent for each role
- **WHEN** text `boss status` runs in a profiled session
- **THEN** it prints each resolved agent name, tag when distinct, and runner

#### Scenario: Status with no applies

- **WHEN** `boss status --json` runs in a profiled session with no recorded
  applies
- **THEN** the JSON is an object reporting the profile and resolved agents with
  an empty `applies` array

#### Scenario: Unknown profile before side effects

- **WHEN** dispatch, retrigger, resume or mission next receives an unknown
  profile, including on a path that would return early
- **THEN** it fails with `unknown_profile` before claiming the boss, writing a
  journal or event, or mutating state

#### Scenario: Profile against a recorded runner

- **WHEN** retrigger or resume selects a profile that resolves apply to a
  different runner than the state records
- **THEN** it fails with `profile_runner_conflict` before any side effect
- **WHEN** the profile resolves the recorded runner
- **THEN** the recorded runner is kept

### Requirement: Tagged planner identities

A plan start with a tagged agent SHALL use the agent tag in the tab label,
agent name and plan sidecar (`plan-<tag>--<scope>`), so two planners for the
same scope keep separate tabs and can run concurrently and a tagged identity
cannot collide with an untagged scope.

#### Scenario: Two planners on one scope

- **WHEN** two different plan agents start the same scope
- **THEN** they create two distinct tabs and no agent name collision

#### Scenario: Tagged and untagged identities are distinct

- **WHEN** a tagged planner uses tag `foo` on scope `bar` and an untagged
  planner uses scope `foo-bar`
- **THEN** their agent names and sidecars are distinct

### Requirement: Tagged reviewer identities and report files

A review start with a tagged agent SHALL key its tab, sidecar, wake and report
files by the tag (`review-<tag>--<change>`,
`reviews/<sha>-independent-<tag>.json`/`.md`), so two reviewers of the same
change do not overwrite each other.

#### Scenario: Two reviewers on one change

- **WHEN** `review.claude` and `review.deepseek` both review the same change
- **THEN** each has its own tab, sidecar, wake and report files

#### Scenario: Partial review-tab close failure

- **WHEN** finish or park closes two reviewer tabs and one close fails while
  its tab still exists
- **THEN** the closed tab's sidecar is removed and only the unclosed tab keeps
  its sidecar; a verifiably dead tab also drops its sidecar

#### Scenario: Untagged compatibility

- **WHEN** a start has no agent tag
- **THEN** the previous untagged names remain in use and existing state reads
  unchanged

### Requirement: Existing roles and runners remain compatible

The change SHALL keep `[roles]`, existing runner names and `--runner` working;
selecting a profile SHALL NOT modify the global configuration or the
`[roles]` defaults.

#### Scenario: Existing session unaffected

- **WHEN** another session runs without a profile while this session uses one
- **THEN** the other session resolves the unchanged `[roles]` and default
