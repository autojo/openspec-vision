# Tasks

## 1. Ownership marker and process-tree teardown

- [x] 1.1 Add a per-apply ownership token and session history to dispatch,
      retrigger and resume state (ACP `.acp.session_id` plus native/review/plan
      session ids), export `BOSS_APPLY_TOKEN` to the supervisor env and Herdr
      tab env, and launch the ACP supervisor in its own session; verify the
      token is stable across retrigger/resume, a new dispatch gets a new token,
      and a spawned child sees the marker in its environment
- [x] 1.2 Add a shared process reaper (Python helper plus shell wrapper) that
      lists marker-owned processes and recorded descendants, finds detached
      setsid/PTY children, signals TERM then KILL after a bounded grace, only
      kills a process group/session when every member is owned, never kills
      shared daemons or other apply/caller processes, and returns structured
      survivor results; verify with tests for a detached child, a shared daemon
      left alive, a simulated unkillable survivor and an unrelated project
      process
- [x] 1.3 Integrate the reaper with `boss_acp.py` (spawn child with
      `start_new_session`, `stop_child`, `request_stop`, `cleanup`, and
      failed/cancelled/timed-out turn cleanup), `acp_stop_supervisor`
      (wait/verify/TERM/KILL), `kill_waiter` (wait/escalate), failed-dispatch
      rollback in `die_json`, and stopping tab-close paths for finish/discard,
      park and native interrupt; verify supervisor shutdown stops a detached
      test/PTY child within the budget, survivors are reported as a failure,
      failed dispatch leaves no owned process and live/other applies survive
- [x] 1.4 Keep the ownership and stop behavior out of `boss-acp-hygiene`'s
      test-fixture/temp-file scope; verify no test fixture assumes the old
      single-pid kill and no `.acp.*.tmp` cleanup is duplicated in this change

## 2. Verified finish cleanup and reporting

- [x] 2.1 Add a verified worktree/branch removal helper in `boss-lib.sh`:
      stop owned processes first, capture Herdr/git errors, use only canonical
      boss worktree paths for any `rm -rf`, remove only targeted stale git
      worktree metadata (never a global prune), verify directory absence,
      `git worktree list --porcelain` and branch-ref absence, and return
      `{worktree_removed, branch_removed, worktree_present, branch_present,
      detail}`; verify a fake Herdr/git removal failure returns the residual
      facts instead of success
- [x] 2.2 Make `--discard` verify its `park/<change>-<ts>` backup branch exists
      before deleting anything; on backup/removal/verification failure keep the
      state, write `.cleanup` residuals, return `cleanup_failed`, and never
      emit `removed: true` or the "removed" log; verify discard backup failure
      deletes nothing, worktree failure keeps state, branch failure keeps state,
      and retry converges; keep the existing discard happy-path assertions green
- [x] 2.3 Route green finish cleanup, failed-dispatch rollback
      (`worktree_cleanup_failed`) and `doctor --fix` merged cleanup through the
      verified helper, keeping state on failure; verify merged green cleanup
      removes path, registration and branch only after verified success and a
      retry after an injected failure succeeds

## 3. Safe orphan reaping and leftover visibility

- [x] 3.1 Add an apply-leftovers doctor check and status fields reporting
      lingering owned processes, orphan worktrees/branches/processes, stale
      boss worktree registrations and cleanup-incomplete states; verify a live
      apply with a lingering suite shows under status and is not flagged as an
      orphan, while a process whose state is gone is reported with pid, command
      and ownership evidence
- [x] 3.2 Implement safe `boss doctor --fix` reaping: verify canonical path,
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

- [x] 4.1 Record session ids for ACP and native applies (including session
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
- [x] 4.2 Add doctor ghost detection and `--fix` cleanup: list sessions once,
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

- [x] 5.1 Add the synchronous-tests/no-background-processes sentence to the
      ACP and native apply prompts and, coordinated with `boss-suite-lock`'s
      shared-procedure edit (no duplicated lock wording), the shared skill
      block; reap owned background test shells on failed/cancelled turns and at
      stop/finish/discard/park/rollback; verify prompt tests, the skill drift
      check and a seeded background suite are killed at finish without adding a
      second suite lock
- [x] 5.2 Document the ownership/cleanup behavior, verified removal errors,
      doctor/status leftovers, safe `--fix` rules and ghost session cleanup in
      `README.md` and `CHANGELOG.md`, explicitly noting `boss-acp-hygiene`
      remains the owner of test fixtures/stale temp files and `boss-suite-lock`
      the owner of the suite lock; verify the documented behavior matches the
      implemented error names and options
- [x] 5.3 Regenerate `runtime/MANIFEST.sha256`, bump the runtime version/changelog
      if required by the release convention, and run the final gate:
      `bash -n` on changed runtime scripts, `python3 -m py_compile` on changed
      Python files, `shellcheck -S warning` on changed runtime files,
      `git diff --check`, `openspec validate --all --strict`, and one
      synchronous `./tests/run.sh` on the frozen tree; verify all pass

## Workflow follow-up

- After implementation and review, archive the change once no later change
  depends on the spec deltas.

## 6. Review findings (P2 only)

- [x] 6.1 P2: make OpenCode session cleanup idempotent: treat not-found/404 from
      abort or delete as already cleaned, check the session list, and verify
      abort/delete/verify converge on retry; add an unknown-id/retry test
- [x] 6.2 P2: add the documented `ps eww`/`ps -E` fallback to the process reaper
      or fail closed when process discovery is unavailable; never report
      success while killing nothing
- [x] 6.3 P2: a failed dispatch must keep state and report cleanup failure
      whenever `boss_stop_apply_owned` fails, including base-checkout and
      existing-worktree dispatches, not only newly created worktrees
- [x] 6.4 P2: the `rm -rf` fallback must require a non-empty project and worktree
      git common dir that are equal; otherwise keep the directory and report the
      mismatch
- [x] 6.5 P2: ghost-session cleanup must treat an unavailable Herdr as unknown,
      verify tab absence from a readable Herdr list, and never kill/delete a
      live session on a transient query failure
- [x] 6.6 P2: fix the failed-dispatch rollback test so the fake ACP agent
      actually spawns and records the detached child before failing, then assert
      the child is recorded and dead
- [x] 6.7 P2: doctor --fix must mark `cleanup.state = incomplete` (with residual
      and last error) when stop or session cleanup fails so status reports it and
      a retry converges

## Accepted gaps (P3)

- The post-finish survivor assertion passes vacuously after the state is deleted.
- `doctor_orphan_backup_name` checks branch uniqueness in the caller's repo, not
  the project.
- `state_record_session` leaks the state lock when jq fails.
- Native interrupt reaps the token-owned tree without a reliable live-agent
  exclusion.
- Sidecar session cleanup treats a missing engine/runner as OpenCode-backed.
- `plan_state_remove` has no caller; plan sidecar cleanup happens only through
  doctor.
- README says keep-worktree/no-merge finish paths use the verified
  worktree/branch helper.
