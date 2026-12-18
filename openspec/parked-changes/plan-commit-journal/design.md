# Design

## Context

See `proposal.md` - Why. `plan_paths_for` in `boss-apply.sh` returns
`openspec/vision.md`, `openspec/missions` and `openspec/changes` when present.
`cmd_plan` stages exactly those paths and commits them. `git_dirty_paths plan`
selects every `openspec/*` path for the dispatch gate, so the uncommitted
journal is seen as plan dirt even though `plan commit` cannot stage it.

## Goals / Non-Goals

**Goals:**

- A journal-only dirty base is committed by `boss plan commit` and no longer
  blocks dispatch.
- Code paths remain outside the commit.

**Non-Goals:**

- Auto-committing the journal from `dispatch`; the operator still decides when
  to commit the plan.
- Changing what the journal contains or when it is written.
- Removing the dirty-plan gate.

## Decisions

### 1. Add the journal to the plan paths, not the code paths

The journal records the autonomous decisions of the run and lives under
`openspec/`; it is a planning/run artifact. Adding it to `plan_paths_for` makes
the existing `cmd_plan` commit it with the same command and keeps the
`git_dirty_paths plan` gate meaningful: after a successful plan commit, the
plan tree is truly clean.

*Alternative rejected:* exclude `openspec/journal.md` from the dispatch dirty
check. That would let a dispatch start on an uncommitted journal and lose the
run record from the worktree's base.

### 2. The no-op answer stays honest

If no tracked plan path is dirty, `plan commit` still returns `status: clean`
and `commit: null`; that is a true no-op, not the journal case. The regression
uses a journal-only dirty base so it tests the reported failure, not a
generic status.

## Risks / Trade-offs

- **A journal line produced by a parallel apply** -> the plan commit includes
  it with the other plan artifacts; the existing lock/journal behavior is
  unchanged.
- **The operator wanted the journal uncommitted** -> the journal is part of
  `openspec/`, and the dispatch gate already treats it as plan dirt; committing
  it is the only coherent state.

## Migration Plan

No migration. The next `boss plan commit` after this change commits the journal;
existing journals are unaffected.

## Open Questions

None.
