# Proposal

## Why

`boss journal` writes `openspec/journal.md` in the project checkout. The plan
dirty check and the finish base check treat every `openspec/*` change as a
foreign edit, so a journal entry blocks worktree dispatch (`plan_uncommitted`)
and `boss finish --discard` (`base_dirty`) even though the journal is the boss's
own bookkeeping.

## What Changes

- Treat `openspec/journal.md` and `openspec/lessons.md` as boss-owned: exclude
  them from the plan dirty gate, the worktree-dispatch base check and the finish
  base check; `boss plan commit` still includes them when committing artifacts.
- Keep every other `openspec/` and code change blocking as before.
- Tests for journal entry before worktree dispatch and before `finish --discard`.

## Capabilities

### New Capabilities

- `boss-journal-gate`: boss-owned journal and lessons files in dirty checks.

### Modified Capabilities

None.

## Impact

`runtime/bin/boss-apply.sh` (`git_dirty_paths`), `runtime/bin/boss-run.sh`
(finish base check), `tests/run.sh` and `README.md`.
