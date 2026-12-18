# codex-native-runner Specification

## Purpose

Run Codex CLI as a native Herdr runner alongside Claude Code and OpenCode, with
apply/session/tab starts, bypass mode, engine spellings, model pinning and
honest policy/doctor reporting.

## Requirements

### Requirement: Native Codex runner transport

The runtime SHALL support `kind = "codex"` as a Herdr-native runner for apply,
`boss session`, plan tabs and review tabs. Every native Codex start SHALL pass
`--kind codex` to Herdr and SHALL NOT use the ACP transport.

#### Scenario: Codex apply dispatches natively

- **WHEN** a change is dispatched with a runner whose `kind` is `codex`
- **THEN** the runtime starts the Herdr agent with `--kind codex`

#### Scenario: Codex role tabs start natively

- **WHEN** `boss plan start` or `boss review start` resolves a runner whose
  `kind` is `codex`
- **THEN** the role tab is created and started with Herdr kind `codex`

#### Scenario: Codex session starts natively

- **WHEN** `boss session` resolves a runner whose `kind` is `codex`
- **THEN** it creates a native Codex tab through Herdr

### Requirement: Codex start arguments

For `kind = "codex"`, the runtime SHALL map `model` to `--model <value>`,
`effort` to `--config model_reasoning_effort=<value>`, and an optional runner
`profile` to `--profile <value>`. It SHALL refuse duplicate model, effort or
profile flags in explicit `args`.

#### Scenario: Model and effort mapped

- **WHEN** a Codex runner declares `model = "gpt-6.3-astra"` and
  `effort = "high"`
- **THEN** its start arguments include `--model gpt-6.3-astra` and
  `--config model_reasoning_effort=high`

#### Scenario: Optional profile mapped

- **WHEN** a Codex runner declares `profile = "work"`
- **THEN** its native start arguments include `--profile work`

#### Scenario: Duplicate flag refused

- **WHEN** a Codex runner declares `effort` and also passes
  `model_reasoning_effort` in `args`
- **THEN** runner validation fails before any tab or state is created

#### Scenario: Tab adapter uses runner fields

- **WHEN** a Codex plan or review tab starts from a runner with `model` and
  `effort`
- **THEN** the tab's start arguments carry the mapped model and effort without
  requiring them in `args`

### Requirement: Codex bypass mode

Native Codex starts SHALL default to
`--dangerously-bypass-approvals-and-sandbox` for apply, session, plan and
review starts. An explicit sandbox, approval or bypass flag in runner `args`
SHALL take precedence and SHALL NOT be duplicated.

#### Scenario: Default bypass applied

- **WHEN** a Codex runner starts without sandbox or approval flags in `args`
- **THEN** the start arguments include
  `--dangerously-bypass-approvals-and-sandbox`

#### Scenario: Explicit flags take precedence

- **WHEN** a Codex runner's `args` include `--sandbox workspace-write`
- **THEN** the runtime keeps that explicit sandbox flag and does not add the
  default bypass flag

#### Scenario: Bypass is not duplicated

- **WHEN** a Codex runner's `args` already include
  `--dangerously-bypass-approvals-and-sandbox`
- **THEN** the runtime passes it once

### Requirement: Codex engine spellings

The engine adapter SHALL resolve Codex OpenSpec spellings as
`$openspec-explore` and `$openspec-propose`; the existing apply template remains
`$openspec-apply-change {change}`. The plan prompt gate SHALL accept the Codex
explore spelling for a Codex runner and reject `/opsx-` and `/opsx:` spellings.

#### Scenario: Codex explore spelling

- **WHEN** the runtime resolves the explore command for engine `codex`
- **THEN** it returns `$openspec-explore`

#### Scenario: Codex propose spelling

- **WHEN** the runtime resolves the propose command for engine `codex`
- **THEN** it returns `$openspec-propose`

#### Scenario: Wrong spelling rejected

- **WHEN** a Codex plan prompt begins with `/opsx-explore` or `/opsx:explore`
- **THEN** plan start fails with `plan_prompt_engine`

#### Scenario: Plan prompt uses Codex spellings

- **WHEN** a Codex plan tab succeeds
- **THEN** its prompt begins with `$openspec-explore` and names
  `$openspec-propose` for the following step

### Requirement: Codex model pinning and billing

The runtime SHALL treat a native `codex` runner with a declared `model` as
model-pinned and SHALL apply the existing catalog provider and vendor gates.
Subscription-backed models SHALL be usable with `billing = "quota"`; a metered
native Codex runner SHALL remain refused by the late-confirmation gate.

#### Scenario: Codex counts as pinned

- **WHEN** a Codex runner declares `model = "gpt-6.3-astra"`
- **THEN** model checks treat it as pinned and `boss model list` does not report
  it as unpinned

#### Scenario: Provider gate applies

- **WHEN** a Codex model's provider or vendor is not allowed for the project
- **THEN** dispatch applies the existing provider gate

#### Scenario: Subscription quota model dispatches

- **WHEN** a Codex runner uses a catalog entry with `billing = "quota"` and the
  model is accepted at start
- **THEN** dispatch is allowed without a pre-prompt confirmation

#### Scenario: Metered native Codex refused

- **WHEN** a Codex runner declares a catalog model with `billing = "metered"`
- **THEN** dispatch fails with `model_confirmation_late`

### Requirement: Codex model verification status

The runtime SHALL read a Codex session model record when available and report
`confirmed`, `mismatch`, or `unverifiable` consistently with other native
kinds. It SHALL NOT report `confirmed` without a readable session record.

#### Scenario: Readable Codex record confirms

- **WHEN** a Codex session record readable by the runtime names the declared
  model
- **THEN** the model status is reported as confirmed with its source

#### Scenario: Missing record stays unverifiable

- **WHEN** no readable Codex session record is available
- **THEN** the model status is `unverifiable`, not `confirmed`

#### Scenario: Quota apply continues while unverifiable

- **WHEN** a quota Codex apply is unverifiable
- **THEN** the apply continues and status labels the model as unverifiable, not
  as a confirmed fact

### Requirement: Codex policy and doctor boundary

For a Codex runner with deny patterns, policy checking SHALL report the bypass
boundary as unavailable rather than claiming an enforced command deny list.
Doctor SHALL report missing Codex CLI/Herdr integration read-only and SHALL NOT
write or modify `~/.codex/config.toml`.

#### Scenario: Policy reports bypass boundary

- **WHEN** `policy_check` runs for a Codex runner with a non-empty deny list
- **THEN** its status is `unavailable` and its hint names the bypass/command
  deny limitation

#### Scenario: Empty deny list stays off

- **WHEN** a Codex runner has an empty deny list
- **THEN** `policy_check` reports status `off` like other native kinds

#### Scenario: Doctor checks Codex without writing

- **WHEN** `boss doctor` inspects a Codex runner and its Herdr integration
- **THEN** it reports missing prerequisites or an outdated integration read-only
  and never edits `~/.codex/config.toml`

### Requirement: Codex skill and documentation parity

The shared RUN block in `boss/SKILL.md` and `vision/SKILL.md`, README and
CHANGELOG SHALL document Codex as a native runner kind with its engine
spellings, bypass default, `model`/`effort`/`profile` fields and `billing =
"quota"` subscription usage; the two shared blocks SHALL stay byte-identical.

#### Scenario: Shared block names Codex

- **WHEN** the shared RUN block is inspected
- **THEN** it names Codex engine spellings, bypass mode and quota billing

#### Scenario: Shared block stays identical

- **WHEN** the boss and vision skill files are compared
- **THEN** the marked shared blocks are byte-identical
