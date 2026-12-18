# Design

## Context

See `proposal.md`. `git_dirty_paths` (`boss-apply.sh:103-127`) selects
`openspec/*` for `plan` and everything outside it for `code`. `dispatch_change`
uses `plan` for `plan_uncommitted` and `code` for `base_dirty`; finish uses
`all` for the base. `boss journal` (`boss-run.sh:234`) only appends and does
not commit.

## Goals / Non-Goals

**Goals:** a journal/lessons edit never blocks a worktree dispatch or finish.

**Non-Goals:** auto-committing the journal; ignoring other `openspec/` edits
(proposal/specs/tasks must still be committed before a worktree apply).

## Decisions

### 1. One boss-owned filter

Add a helper that removes `openspec/journal.md` and `openspec/lessons.md` from
a path list. Apply it to the `plan` mode of `git_dirty_paths` and to the finish
base check (a new `all` variant or a filter after `all`). The worktree clean
check (`all` inside the worktree) keeps them: the Explorer commits the journal
with the finish/commit flow if it changed in the worktree.

*Alternative rejected:* `boss journal` commits by itself; it would move the base
under a running worktree apply and create conflicts.

### 2. Plan commit remains the commit path

`plan_paths_for` (`boss-apply.sh:130`) still includes `openspec/journal.md`, so
`boss plan commit` commits the journal with the plan artifacts. After that the
base is clean by definition.

### 3. Finish --discard

The base check sees no foreign paths when only the journal is dirty, so
`--discard` proceeds; the journal stays as an uncommitted boss-owned edit or is
committed later by `boss plan commit`.

## Risks / Trade-offs

- A real plan edit to `openspec/journal.md` can be left uncommitted; the journal
  is not a merge input and `boss plan commit` includes it.
- Lessons have the same boss-owned nature; exclude both consistently.
