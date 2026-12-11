# Spec Delta

## MODIFIED Requirements

### Requirement: Plan commit before worktree dispatch

The run SHALL commit the planning artifacts to the base branch before the first
worktree apply, and the worktree SHALL start from that commit. A dirty code tree
SHALL block worktree dispatch. The planning artifacts SHALL include the run
journal when `openspec/journal.md` exists, so a journal-only dirty base does not
block the next dispatch.

#### Scenario: Plan committed

- **WHEN** a worktree apply is about to start
- **THEN** `openspec/vision.md`, the mission file, `openspec/journal.md` when it
  exists, and `openspec/changes/` are committed on the base branch first

#### Scenario: Worktree contains the change

- **WHEN** the worktree is created from the plan commit
- **THEN** `openspec/changes/<change>/` is present as a tracked directory

#### Scenario: Dirty code tree blocked

- **WHEN** the base has uncommitted changes outside `openspec/`
- **THEN** worktree dispatch is refused and names the dirty paths
