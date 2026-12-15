# Tasks

## 1. Ownership marker and process-tree teardown

- [ ] 1.1 Add a per-apply ownership token and session history to dispatch,
      retrigger and resume state (ACP `.acp.session_id` plus native/review/plan
      session ids), export `BOSS_APPLY_TOKEN` to the supervisor env and Herdr
      tab env, and launch the ACP supervisor in its own session; verify the
      token is stable across retrigger/resume, a new dispatch gets a new token,
      and a spawned child sees the marker in its environment
- [ ] 1.2 Add a shared process reaper (Python helper plus shell wrapper) that
      lists marker-owned processes and recorded descendants, finds detached
      setsid/PTY children, signals TERM then KILL after a bounded grace, only
      kills a process group/session when every member is owned, never kills
      shared daemons or other apply/caller processes, and returns structured
      survivor results; verify with tests for a detached child, a shared daemon
      left alive, a simulated unkillable survivor and an unrelated project
      process
- [ ] 1.3 Integrate the reaper with `boss_acp.py` (spawn child with
      `start_new_session`, `stop_child`, `request_stop`, `cleanup`, and
      failed/cancelled/timed-out turn cleanup), `acp_stop_supervisor`
      (wait/verify/TERM/KILL), `kill_waiter` (wait/escalate), failed-dispatch
      rollback in `die_json`, and stopping tab-close paths for finish/discard,
      park and native interrupt; verify supervisor shutdown stops a detached
      test/PTY child within the budget, survivors are reported as a failure,
      failed dispatch leaves no owned process and live/other applies survive
- [ ] 1.4 Keep the ownership and stop behavior out of `boss-acp-hygiene`'s
      test-fixture/temp-file scope; verify no test fixture assumes the old
      single-pid kill and no `.acp.*.tmp` cleanup is duplicated in this change

## 2. Verified finish cleanup and reporting

- [ ] 2.1 Add a verified worktree/branch removal helper in `boss-lib.sh`:
      stop owned processes first, capture Herdr/git errors, use only canonical
      boss worktree paths for any `rm -rf`, remove only targeted stale git
      worktree metadata (never a global prune), verify directory absence,
      `git worktree list --porcelain` and branch-ref absence, and return
      `{worktree_removed, branch_removed, worktree_present, branch_present,
      detail}`; verify a fake Herdr/git removal failure returns the residual
      facts instead of success
- [ ] 2.2 Make `--discard` verify its `park/<change>-<ts>` backup branch exists
      before deleting anything; on backup/removal/verification failure keep the
      state, write `.cleanup` residuals, return `cleanup_failed`, and never
      emit `removed: true` or the "removed" log; verify discard backup failure
      deletes nothing, worktree failure keeps state, branch failure keeps state,
      and retry converges; keep the existing discard happy-path assertions green
- [ ] 2.3 Route green finish cleanup, failed-dispatch rollback
      (`worktree_cleanup_failed`) and `doctor --fix` merged cleanup through the
      verified helper, keeping state on failure; verify merged green cleanup
      removes path, registration and branch only after verified success and a
      retry after an injected failure succeeds

## 3. Safe orphan reaping and leftover visibility

- [ ] 3.1 Add an apply-leftovers doctor check and status fields reporting
      lingering owned processes, orphan worktrees/branches/processes, stale
      boss worktree registrations and cleanup-incomplete states; verify a live
      apply with a lingering suite shows under status and is not flagged as an
      orphan, while a process whose state is gone is reported with pid, command
      and ownership evidence
- [ ] 3.2 Implement safe `boss doctor --fix` reaping: verify canonical path,
      project hash/common dir and `boss/<change>` naming, back up unmerged/dirty
      orphan work before removal (or keep and report when backup fails), remove
      only this project's boss-owned worktrees/branches/stale admin dirs,
      terminate only orphaned process trees, retry cleanup-incomplete merged
      states, and never touch live applies, kept unmerged worktrees or another
      project; verify seeded orphan worktree/branch/process/metadata and dirty
      WIP are preserved/reaped, live/kept/other-project cases are untouched,
      zero-byte temp files remain delegated to `boss-acp-hygiene`, and a second
      `--fix` is idempotent

## 4. Ghost OpenCode session cleanup

- [ ] 4.1 Record session ids for ACP and native applies (including session
      restart history), review tabs and plan tabs; add an OpenCode session
      helper that lists sessions (`opencode session list --format json`), aborts
      (`opencode api post /api/session/<id>/abort`) and deletes
      (`opencode session delete <id>`) a recorded id, verifies absence, and
      returns failures; call it on finish/discard and permanent review/plan
      sidecar removal while preserving sessions for park/interrupt; verify with
      the fake opencode that finish/discard deletes recorded sessions, review
      and plan sidecar removal deletes its session, deletion failure keeps the
      state/sidecar record and reports it, and a live apply/review/plan session
      is never deleted
- [ ] 4.2 Add doctor ghost detection and `--fix` cleanup: list sessions once,
      flag sessions whose directory is a missing boss worktree or whose owning
      state/sidecar is stale/discarded/finished or whose tab is permanently
      gone, build a live-owner index (open states, live tabs/sidecars, caller
      session), stop orphaned session processes using `OPENCODE_SESSION_ID`,
      then abort/delete only unowned boss-owned ghosts and verify absence; verify
      a seeded missing-worktree ghost is detected and deleted, a live/current
      session and an unrelated base-project session are preserved, another
      project is untouched, and abort/delete failure stays visible across
      doctor runs

## 5. Background tests, prompt, docs and verification

- [ ] 5.1 Add the synchronous-tests/no-background-processes sentence to the
      ACP and native apply prompts and, coordinated with `boss-suite-lock`'s
      shared-procedure edit (no duplicated lock wording), the shared skill
      block; reap owned background test shells on failed/cancelled turns and at
      stop/finish/discard/park/rollback; verify prompt tests, the skill drift
      check and a seeded background suite are killed at finish without adding a
      second suite lock
- [ ] 5.2 Document the ownership/cleanup behavior, verified removal errors,
      doctor/status leftovers, safe `--fix` rules and ghost session cleanup in
      `README.md` and `CHANGELOG.md`, explicitly noting `boss-acp-hygiene`
      remains the owner of test fixtures/stale temp files and `boss-suite-lock`
      the owner of the suite lock; verify the documented behavior matches the
      implemented error names and options
- [ ] 5.3 Regenerate `runtime/MANIFEST.sha256`, bump the runtime version/changelog
      if required by the release convention, and run the final gate:
      `bash -n` on changed runtime scripts, `python3 -m py_compile` on changed
      Python files, `shellcheck -S warning` on changed runtime files,
      `git diff --check`, `openspec validate --all --strict`, and one
      synchronous `./tests/run.sh` on the frozen tree; verify all pass

## Workflow follow-up

- After implementation and review, archive the change once no later change
  depends on the spec deltas.
