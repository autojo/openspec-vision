# Spec Delta

## Purpose

Defines the boss-owned journal and lessons files that do not block plan,
worktree or finish dirty checks.

## ADDED Requirements

### Requirement: Boss-owned journal files do not block the dirty gates

`openspec/journal.md` and `openspec/lessons.md` SHALL be excluded from the
plan-uncommitted check, the worktree-dispatch base check and the finish base
check, while every other `openspec/` and code change keeps blocking. `boss plan
commit` SHALL still include them.

#### Scenario: Journal after plan does not block worktree dispatch

- **WHEN** `boss journal` wrote an entry after the plan commit and a worktree
  apply is dispatched
- **THEN** the dispatch proceeds and no `plan_uncommitted` is returned

#### Scenario: Journal does not block finish --discard

- **WHEN** only `openspec/journal.md` is modified in the base checkout and the
  Explorer runs `boss finish <change> --discard`
- **THEN** the base check passes and the finish proceeds

#### Scenario: Other openspec changes still block

- **WHEN** a proposal, spec, design or task file is uncommitted
- **THEN** the gate still refuses as before

#### Scenario: Plan commit includes the journal

- **WHEN** `boss plan commit` runs with a journal edit present
- **THEN** the journal is committed with the plan paths
