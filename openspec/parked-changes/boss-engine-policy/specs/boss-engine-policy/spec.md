# Spec Delta

## Purpose

Defines the per-model allowed-engine rule and its enforcement at every role
start, so the DeepSeek model can be restricted to OpenCode.

## ADDED Requirements

### Requirement: A model can restrict its allowed engines

A `[models.X]` entry MAY declare `engines`, a list of engine names. The engine
of a runner SHALL be its `kind` for a native runner and the command basename for
an ACP runner. An absent or empty list SHALL allow any engine.

#### Scenario: DeepSeek restricted to OpenCode

- **WHEN** `[models."deepseek/deepseek-flash"].engines = ["opencode"]` and a
  native runner with `kind = "opencode"` declares the model
- **THEN** the engine check passes

#### Scenario: DeepSeek on another engine rejected

- **WHEN** the same rule is active and a runner with `kind = "claude"` declares
  the model
- **THEN** the start fails with `engine_not_allowed` before a tab or workspace
  is created

#### Scenario: No rule allows any engine

- **WHEN** the model entry has no `engines` field
- **THEN** the start proceeds as before

### Requirement: The engine check runs at every role start

Dispatch, plan start, review start and `boss session` SHALL check the resolved
runner against the model's `engines` before creating a worktree, workspace or
tab, and SHALL include the model, runner, engine and allowed list in the error.

#### Scenario: Dispatch rejects a disallowed engine

- **WHEN** `boss dispatch` resolves a runner whose model disallows its engine
- **THEN** no tab or worktree is created and the error names the rule

#### Scenario: Plan and review reject it too

- **WHEN** `boss plan start` or `boss review start` resolves such a runner
- **THEN** it fails with the same error and creates nothing

### Requirement: The rule is documented without editing the live config

The README and skill SHALL show `[models."deepseek/deepseek-flash"]` with
`vendor = "deepseek"` and `engines = ["opencode"]` and the native DeepSeek
runners, and SHALL state that the operator applies it to `boss.toml`; the
runtime SHALL NOT edit the live file.

#### Scenario: Documented DeepSeek rule

- **WHEN** the operator reads the engine-policy section
- **THEN** it shows the exact `engines = ["opencode"]` entry and the DeepSeek
  runners
