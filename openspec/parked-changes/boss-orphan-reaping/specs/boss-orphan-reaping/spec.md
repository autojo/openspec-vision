# Spec Delta

## Purpose

Prevent and safely clean up leftover apply resources: process trees, worktrees,
branches, git metadata, background test suites and ghost OpenCode sessions, with
verified reporting and without touching live applies or other projects.

## ADDED Requirements

### Requirement: Apply ownership marker

Every apply SHALL record a unique ownership marker in its state and export it to
its supervisor, agent tab and all descendants, so processes and sessions that
detach into new sessions or PTY daemons remain attributable to that apply
without matching generic process or daemon names.

#### Scenario: Marker is inherited by detached children

- **WHEN** an apply supervisor or native tab starts and spawns a child that
  creates a new session or PTY daemon
- **THEN** that child and its descendants carry the apply's ownership marker

#### Scenario: Marker is stable across retrigger and resume

- **WHEN** an existing apply is retriggered or resumed
- **THEN** its processes remain attributable to the same apply ownership record

#### Scenario: Legacy state without a marker

- **WHEN** an old apply state has no ownership marker
- **THEN** cleanup falls back to its recorded supervisor/child pids and its
  recorded boss worktree path without matching unrelated processes

### Requirement: Apply process-tree termination

Stopping an apply, its ACP supervisor, a native apply tab or the boss waiter
SHALL terminate the complete process tree owned by that apply, including
detached test shells and PTY children, using SIGTERM, a bounded wait and
SIGKILL escalation; process groups or sessions SHALL be signalled only when all
their members are owned, and the runtime SHALL verify termination and report
survivors instead of claiming success.

#### Scenario: Lingering test child is stopped

- **WHEN** an apply owns a detached test shell or PTY child that outlived its
  turn and the apply is stopped, finished, discarded or rolled back
- **THEN** the child is terminated and no owned process for the apply remains

#### Scenario: Shared daemon is untouched

- **WHEN** an owned process shares a process group or session with an unrelated
  process or a shared OpenCode daemon
- **THEN** only the owned member processes are terminated and the shared daemon
  stays alive

#### Scenario: Supervisor shutdown stops descendants

- **WHEN** an ACP supervisor receives finish, stop or its shutdown budget
  expires
- **THEN** it terminates its child tree, including detached descendants, and
  records any process it could not stop

#### Scenario: Failed dispatch rolls back its tree

- **WHEN** a dispatch fails after starting a supervisor or tab
- **THEN** the failed apply's process tree is stopped and verified gone before
  its state and worktree are removed

#### Scenario: Undetected survivor is reported

- **WHEN** an owned process cannot be terminated within the bounded escalation
- **THEN** the stop reports the surviving pids and does not report cleanup as
  complete

### Requirement: Verified finish cleanup

Finish cleanup paths (`--discard`, green cleanup, failed-dispatch rollback and
`doctor --fix` merged cleanup) SHALL remove the worktree and branch without
swallowing errors, verify that the path, git worktree registration and branch
ref are gone, verify any discard backup branch before deleting anything, and
delete the apply state only after every cleanup step succeeds.

#### Scenario: Discard succeeds with a backup

- **WHEN** `boss finish --discard` runs on a clean worktree
- **THEN** the worktree, branch and state are gone, the backup branch exists
  and the result reports `removed: true` with `status: "discarded"`

#### Scenario: Worktree removal fails

- **WHEN** Herdr or git cannot remove the worktree
- **THEN** finish returns a cleanup failure, keeps the state, reports the
  residual worktree and never returns `removed: true` or logs `removed`

#### Scenario: Branch removal fails

- **WHEN** the worktree is gone but the branch cannot be deleted
- **THEN** finish keeps the state and reports the branch as still present

#### Scenario: Discard backup fails

- **WHEN** the backup branch cannot be created for `--discard`
- **THEN** finish deletes neither the worktree nor the branch and keeps the
  state

#### Scenario: Cleanup can be retried

- **WHEN** a failed cleanup is retried with finish or `doctor --fix` after the
  obstacle is removed
- **THEN** the remaining cleanup succeeds and only verified removal is reported

### Requirement: Safe orphan reaping

`boss doctor` SHALL report boss-owned leftover worktrees, branches, processes,
stale git worktree registrations and cleanup-incomplete apply states, and
`boss doctor --fix` SHALL reap only provably boss-owned leftovers with no live
owning state, preserving unmerged or dirty work in a backup branch or patch
before removal; live applies, kept unmerged worktrees, other projects and
unrelated processes SHALL NOT be touched.

#### Scenario: Orphan worktree is reported and reaped

- **WHEN** a directory under the boss worktree root has no apply state and its
  branch matches `boss/<change>`
- **THEN** doctor warns and `--fix` backs up the branch and work content, removes
  the worktree and branch, and reports what it removed

#### Scenario: Dirty orphan work is preserved

- **WHEN** an orphaned boss worktree has uncommitted changes
- **THEN** `--fix` saves a backup branch or patch before removal, or keeps the
  worktree and reports why it could not be preserved

#### Scenario: Live or kept apply is untouched

- **WHEN** a worktree or process belongs to a live apply state or a kept
  unmerged state
- **THEN** doctor reports any issue but `--fix` does not remove or kill it

#### Scenario: Another project is untouched

- **WHEN** a worktree, branch or process belongs to a different project
- **THEN** the current project's doctor and `--fix` do not touch it

#### Scenario: Stale registration is removed narrowly

- **WHEN** git records a missing worktree whose gitdir points into the boss
  worktree root for this project
- **THEN** `--fix` removes only that boss-owned registration and never prunes
  other projects' registrations

#### Scenario: Reaping is idempotent

- **WHEN** `boss doctor --fix` runs again after a successful reap
- **THEN** it reports no orphan for that worktree, branch or process and makes
  no further removal

### Requirement: Leftover visibility in status and doctor

`boss status` SHALL report an open apply's lingering owned processes and any
incomplete cleanup state, and `boss doctor` SHALL report orphaned owned
processes whose apply state is missing, finished or discarded without flagging
a process owned by a live apply.

#### Scenario: Live apply has a lingering suite

- **WHEN** an open apply owns a process that outlived its turn
- **THEN** `boss status` names the process count or command and `boss doctor`
  does not classify that process as an orphan

#### Scenario: State is gone but process remains

- **WHEN** an owned process or a process with its cwd in a boss worktree has no
  live apply state
- **THEN** `boss doctor` warns with its pid, command and ownership evidence and
  `--fix` terminates only that orphaned tree

### Requirement: Ghost OpenCode session cleanup

The runtime SHALL record every apply, review-tab and plan-tab OpenCode session
id and, when the owning apply is finished or discarded or the owning
review/plan tab or sidecar is permanently closed or removed, SHALL abort and
delete that session after stopping its process tree, verify it is gone from the
session store, and report a failure without dropping the record.

#### Scenario: Finish or discard deletes apply sessions

- **WHEN** an OpenCode-backed apply with one or more recorded session ids is
  finished or discarded
- **THEN** each recorded session is aborted and deleted and verified absent
  before cleanup reports success

#### Scenario: Review and plan session removal

- **WHEN** a review or plan tab sidecar is permanently removed after its tab is
  closed
- **THEN** the recorded session id is aborted and deleted and a deletion
  failure keeps the sidecar or a retryable record

#### Scenario: Session deletion fails

- **WHEN** the session store refuses a delete
- **THEN** cleanup reports the surviving session id and keeps the state or
  record for a later retry instead of forgetting it

#### Scenario: Live session is untouched

- **WHEN** an apply, review or plan session still has a live apply state, live
  tab/sidecar or live agent using it
- **THEN** finish, doctor and `--fix` leave that session alone

### Requirement: Ghost OpenCode session detection and reaping

`boss doctor` SHALL detect boss-owned ghost OpenCode sessions whose recorded
session directory is a missing boss worktree, whose owning apply state or
sidecar is gone or discarded/finished, or whose tab is permanently gone;
`boss doctor --fix` SHALL abort and delete only ghosts with no live apply, tab,
sidecar or process owner, verifying the session id and directory against boss
state paths before acting.

#### Scenario: Removed worktree session is detected

- **WHEN** an OpenCode session's directory is under the boss worktree root and
  no longer exists
- **THEN** `boss doctor` reports the session id, title and missing directory

#### Scenario: Ghost session is reaped

- **WHEN** `boss doctor --fix` finds a ghost session with no live owner
- **THEN** it aborts and deletes the session and reports the deletion

#### Scenario: Live or unrelated session is preserved

- **WHEN** a session has a live owning state, live tab or sidecar, or belongs
  to an unrecorded user session in the base project
- **THEN** it is not reported as a ghost and is not deleted

#### Scenario: Abort or delete failure stays visible

- **WHEN** a ghost session cannot be aborted or deleted
- **THEN** `--fix` reports the failure and the next doctor still detects it

### Requirement: Background test-process lifecycle

The apply prompt SHALL tell apply agents to run tests synchronously and not
leave background test processes; the runtime SHALL make an apply own any test
shell it starts and SHALL reap lingering owned test processes on a
failed/cancelled turn and on stop, finish, discard, park and rollback. Suite
serialisation SHALL remain owned by `boss-suite-lock` and `boss test`.

#### Scenario: Prompt forbids detached tests

- **WHEN** an ACP or native apply prompt is composed
- **THEN** it tells the agent to run tests synchronously through the configured
  test entry point and not leave a background test process

#### Scenario: Failed turn reaps its test shell

- **WHEN** a turn fails, times out or is cancelled after leaving a detached
  test shell
- **THEN** the supervisor terminates that owned test tree before reporting the
  settled state

#### Scenario: Idle leftover is reaped at finish

- **WHEN** a background suite still runs after a normal turn and the Explorer
  parks, interrupts, finishes or discards the apply
- **THEN** the suite's owned process tree is terminated before the worktree is
  removed or the state is updated

#### Scenario: No duplicate suite lock

- **WHEN** this change adds test-process ownership
- **THEN** it introduces no additional suite lock and leaves suite
  serialisation to `boss-suite-lock`
