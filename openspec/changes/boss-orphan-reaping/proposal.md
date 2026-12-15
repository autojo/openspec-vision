# Proposal

## Why

On 14/15 December 2026 `boss finish --discard --force` for `boss-engine-policy`
reported `worktree removed` while the worktree and branch stayed behind, an
OpenCode PTY daemon kept `./tests/run.sh` running in that worktree, and two
ghost OpenCode sessions with the removed worktree as their directory kept
showing up as an active apply. The runtime swallows removal errors, stops only
direct child processes, and has no actor that removes an apply's leftover
worktrees, branches, processes or sessions safely.

## What Changes

- Give every apply a recorded ownership marker inherited by its supervisor,
  agent, PTY daemon and test children. Stopping an apply, supervisor or tab
  terminates the whole owned process tree (TERM, bounded wait, KILL), verifies
  it is gone, and reports survivors instead of claiming success. Process
  groups/sessions are killed only when every member is owned; shared daemons
  and other applies' processes are never touched.
- Make `boss finish` removal paths (`--discard`, green cleanup, stale
  `doctor --fix` cleanup, failed-dispatch rollback) verify worktree and branch
  removal instead of using `|| true`. A discard verifies its backup branch
  before deleting anything. State is retained and a cleanup failure is
  reported (no `removed: true`, no "removed" log) until removal is verified;
  the operation is retryable.
- Record apply, review and plan-tab session ids and make lifecycle cleanup
  abort/delete the corresponding OpenCode sessions after their owner is
  finished or discarded. `boss doctor` detects ghost sessions whose directory,
  worktree or owning state is gone, and `boss doctor --fix` aborts and deletes
  them only when no live apply, tab or sidecar still owns them.
- Extend `boss doctor` (and `boss status` for live applies) to detect orphaned
  boss-owned worktrees, branches, process trees, git worktree metadata,
  cleanup-incomplete states and ghost sessions. `--fix` reaps only provably
  boss-owned leftovers, preserving unmerged/dirty work in a `park/` backup
  before removal, verifying the base project and canonical boss-worktree path,
  and never touching live applies, kept unmerged worktrees or other projects.
- Prevent background suites from outliving an apply: the apply prompt says to
  run tests synchronously and not leave background processes, while the
  runtime makes cleanup reliable on failed/cancelled turns and every stop,
  finish, discard, park and rollback path. This change adds no test lock;
  `boss-suite-lock` remains the owner of suite serialisation and `boss test`.
- Add regression tests for simulated lingering/PTY children, failed worktree
  and branch removal, discard reporting and backup safety, safe orphan
  reaping, live-owner guards, and ghost OpenCode session detection/deletion.

## Capabilities

### New Capabilities

- `boss-orphan-reaping`: apply ownership and process-tree teardown, verified
  worktree/branch cleanup and reporting, safe orphan reaping, background test
  process lifecycle, and ghost OpenCode session cleanup.

### Modified Capabilities

- `boss-worktrees`: finish/discard cleanup verifies worktree, branch and backup
  removal, keeps state on failure, and never reports a false `removed`.
- `acp-runner`: the ACP supervisor terminates its complete owned process tree
  and its session-store entry is cleaned up after finish/discard.

## Impact

`runtime/bin/boss-lib.sh`, `boss-apply.sh`, `boss-run.sh`, `boss-review.sh`,
`boss-jobs.sh`, `boss-doctor.sh`, `boss-status.sh`, `runtime/lib/boss_acp.py`,
possibly a shared process-reaping helper, `tests/run.sh`, the apply prompt and
`README.md`/`CHANGELOG.md`. No change to `boss.toml`, no new suite lock and no
manual cleanup of live applies. Related changes: `boss-acp-hygiene` owns test
fixture traps, orphaned test supervisors and zero-byte
`applies/*.acp.*.tmp` cleanup; `boss-suite-lock` owns the shared suite lock
and `boss test`. This change references both and does not duplicate them.
