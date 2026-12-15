# Spec Delta

## MODIFIED Requirements

### Requirement: Finish cleanup

Finish SHALL stop the apply's owned process tree, close its worktree tabs,
verify worktree and branch removal, and only then delete the state and report
`removed: true`. `--discard` SHALL verify its backup branch first. On any
removal, backup or process-stop failure finish SHALL keep the state, report the
residual resource and SHALL NOT report `removed: true`. `--keep-worktree` or
`--no-merge` SHALL preserve them for a manual path.

#### Scenario: Cleanup after merge

- **WHEN** finish completes successfully
- **THEN** every apply tab in the worktree workspace is closed, the owned process
  tree is stopped, the worktree is gone from disk and git worktree list, the
  branch is deleted, the state file is gone and the result reports
  `removed: true`

#### Scenario: Stale tab from an earlier dispatch

- **WHEN** the worktree contains a tab whose id is no longer the recorded state
  tab
- **THEN** finish closes it with the rest of the worktree workspace

#### Scenario: Keep worktree

- **WHEN** `--keep-worktree` or `--no-merge` is given
- **THEN** the worktree and branch stay and the command names them

#### Scenario: Removal failure keeps state

- **WHEN** Herdr or git fails to remove the worktree or the branch
- **THEN** finish exits with a cleanup failure, keeps the state and reports the
  residual worktree or branch without reporting or logging `removed`

#### Scenario: Discard verifies backup and removal

- **WHEN** `--discard` cannot create the backup branch or cannot verify that
  the worktree and branch are gone
- **THEN** it reports the failure and keeps the state, with no branch deletion
  when the backup failed
