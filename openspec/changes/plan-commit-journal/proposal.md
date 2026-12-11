# Proposal

## Why

`boss plan commit` stages `openspec/vision.md`, the mission files and
`openspec/changes/`, but not `openspec/journal.md`. A run writes the journal
between planning and dispatch; `boss plan commit` then reports
`{"commit": null, "paths": []}` and leaves the journal dirty. The next dispatch
sees it as a dirty plan and refuses with `plan_uncommitted`, pointing back at
the command that just did nothing.

The journal is part of the planning/run record on the base branch. It must be
committed with the plan, not treated as code dirt.

## What Changes

- Add `openspec/journal.md` to the plan pathspecs when the file exists.
- Keep code paths outside the commit; a dirty code tree still blocks dispatch.
- Add a regression: a journal-only dirty base becomes clean after
  `boss plan commit`, and the command returns the commit.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `boss-worktrees`: the plan-commit requirement names the journal among the
  planning artifacts committed before a worktree dispatch.

## Impact

- `runtime/bin/boss-apply.sh` (`plan_paths_for`), `tests/run.sh`.
- No change to worktree creation, merge or review.
