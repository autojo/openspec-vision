# Design

## Context

See `proposal.md`. The 14/15 December 2026 incident exposed five independent
gaps that compounded each other:

- `finish --discard` and green cleanup swallow every error:
  `runtime/bin/boss-run.sh:630-636` (discard) and `:816-823` (green) use
  `|| true` on Herdr removal, `git worktree remove`, `branch -D`, `rm -rf`
  and `rmdir`, then delete the state and unconditionally report
  `removed: true` (`boss-run.sh:643-648`, `:825-834`). `herdr_worktree_remove`
  always returns success (`boss-lib.sh:682-690`) and the failed-dispatch
  rollback does the same (`boss-lib.sh:855-875`). Doctor's merged cleanup also
  ignores errors (`boss-doctor.sh:132-141`).
- Stopping only signals the direct process. `acp_stop_supervisor` sends the
  control command, returns on `.ok`, or sends a single `kill` to the supervisor
  with no wait, escalation or tree scan (`boss-lib.sh:4180-4196`).
  `kill_waiter` sends one TERM without waiting (`boss-lib.sh:3979-3987`).
  The supervisor spawns the ACP child without its own process group or session
  (`runtime/lib/boss_acp.py:107-121`, `:2326-2366`) and `stop_child` /
  `request_stop` terminate or kill only `self.proc`
  (`boss_acp.py:2368-2391`, `:2196-2211`, `:2547-2550`). The observed
  `opencode-pty` daemon and the `./tests/run.sh` shells had a different session
  id from the supervisor and were reparented, so they survived both the
  supervisor's exit and `herdr tab close`.
- Failed dispatch cleanup (`boss-lib.sh:376-401`) kills only the recorded
  supervisor pid with TERM/KILL and then deletes state; its children are
  never reaped. `start_acp_supervisor` uses `nohup` without a new session or
  marker (`boss-apply.sh:825-846`), and native tab creation passes only the
  runner environment (`boss-apply.sh:1228-1236`).
- There is no orphan reaper for apply leftovers. Doctor only warns about
  worktrees under `$BOSS_WORKTREES_DIR` with no state
  (`boss-doctor.sh:147-176`) and leaves the worktree on the floor. Its only
  process kill is a plain `kill` of `waiter_pid` for a stale state with both
  worktree and branch gone (`boss-doctor.sh:86-104`). `boss status` shows no
  owned-process or cleanup-failure state.
- OpenCode sessions outlive their owner. Apply ACP state records
  `.acp.session_id` (`boss_acp.py:1085-1089`, `boss-apply.sh:1320-1334`) but
  finish/discard delete the state without touching the session store. Review
  sidecars record `session_id` (`boss-review.sh:674,712`); plan sidecars do
  not (`boss-jobs.sh:633-645`). The observed ghost sessions had title
  `Boss engine policy apply workflow`, a `directory` under
  `$BOSS_STATE_DIR/worktrees/.../boss-engine-policy` that no longer existed,
  and were still updating after the apply was discarded. Two application
  sessions were deleted manually with `opencode session delete`.
- The test suite can leave `./tests/run.sh` running in the background after an
  apply turn; `boss-acp-hygiene` observed the same pattern for test fixtures,
  and `boss-suite-lock` adds the shared suite lock and `boss test` entry point.

Useful existing patterns: `run_with_deadline` already starts a command with
`start_new_session=True` and escalates `killpg` from TERM to KILL
(`boss-lib.sh:3851-3883`); `detach_waiter` already tries `setsid`
(`boss-lib.sh:3989-4004`); doctor already knows the project hash and worktree
path (`boss-lib.sh:590-600`, `:2498`). `boss-acp-hygiene` owns test-fixture
traps, orphaned test `boss_acp.py` supervisors and zero-byte
`applies/*.acp.*.tmp` cleanup (`boss_acp.py:231` writes those temps); this
change does not duplicate those checks.

## Goals / Non-Goals

**Goals:** every apply owns a debuggable, attributable process tree and session
set; every removal/stop is verified and truthfully reported; doctor/status
surface leftovers; doctor `--fix` safely reaps dead boss-owned leftovers; ghost
OpenCode sessions are deleted only when no live owner remains.

**Non-Goals:** adding another suite lock or throttling arbitrary host processes
(`boss-suite-lock`); reworking ACP protocol semantics; cleaning test-only
fixtures or `.acp.*.tmp` files (`boss-acp-hygiene`); deleting worktrees or
sessions that still have an open/kept apply or a live tab; touching another
project's worktrees, branches, processes or sessions; automatic deletion of
unrecorded user sessions in the base checkout.

## Decisions

### 1. Apply ownership marker and session history

Record a per-apply ownership record in the state, e.g.
`ownership: {token, sessions: [{id, role, recorded_at}]}` plus the existing
`.acp.session_id`/`.acp.apply_root`. Generate the token once at dispatch and
keep it across retrigger/resume; a new dispatch gets a new token. Export
`BOSS_APPLY_TOKEN=<token>` to the supervisor environment in
`start_acp_supervisor` and to the Herdr pane (`herdr tab create --env`) for
native applies, after runner env so it cannot be overridden. The engine's
`OPENCODE_SESSION_ID` identifies the session; use recorded session ids for
session-store cleanup and `BOSS_APPLY_TOKEN` for process ownership.

Why: the incident's PTY daemon had its own session and was reparented to init,
so `ppid`/`pgrp`/`sid` scans from the supervisor cannot find it. Environment
is inherited across `setsid`, PTY daemons and ACP servers; the probe of the
live incident showed `BOSS_LOG_FILE` and `OPENCODE_SESSION_ID` surviving in
the pty daemon and test shells. The marker is narrower than matching process
names: it is unique per apply and safe across other projects and sessions.

For the ACP supervisor itself, start it in its own session (`setsid`/Python
`os.setsid` + `exec`) so its session/group is entirely owned; the supervisor
spawns the ACP child with `start_new_session=True`. Record the supervisor pid
and child pid (`acp.child_pid`) for legacy states and descendant fallback.
Native apply tabs get the marker via tab env; the waiter inherits it through
the state or env and is stopped by pid after verification.

Sessions: record every apply session id created or resumed (including a
replacement after `restart_session`), native apply session id read from
`herdr agent get` (`agent_session.value // agent_session.id`), review sidecar
`session_id` (already recorded) and plan sidecar `session_id` (new, read the
same way at plan start). Store them in the state/sidecar; never rely on the
session title.

### 2. One process-tree reaper, shared by shell and supervisor

Add a small Python helper (e.g. `runtime/lib/boss_process.py` and/or shell entry
in `boss-lib.sh`) implementing `list_owned`/`reap_owned`:

- Discover candidates by: (a) environment marker match from `/proc/*/environ`
  on Linux, with `ps eww`/`ps -E` fallback where `/proc` is unavailable; (b)
  recursive descendants of recorded supervisor/child pids (legacy states);
  (c) for legacy ghost cleanup only, processes whose cwd is inside a recorded
  boss worktree path or whose `OPENCODE_SESSION_ID` matches a recorded ghost
  session id.
- Exclude the current reaper process, its ancestors, the caller's pane/Explorer
  process tree, and any process whose marker belongs to a different apply. For
  sessions/groups, collect all members first: signal the group/session with
  TERM (then KILL after a bounded grace, default 5 s, configurable) only when
  every live member is owned and the group is not a shared daemon/session;
  otherwise signal owned member pids individually. Never signal a shared
  OpenCode/PTY daemon that has unrelated members.
- Poll for disappearance up to the grace; re-scan to catch children spawned
  during shutdown; return structured JSON `{stopped, survivors:[{pid,cmd}],
  skipped_shared:[...], owned_count}`. Callers report failure if `survivors`
  is non-empty.

Integration:

- `boss_acp.py`: `spawn_agent_process` gets an optional `start_new_session`
  (true for the apply child; probe keeps its own cleanup); `stop_child` sends
  TERM to the process group when owned, waits, KILLs the group, and reaps
  marker descendants; `request_stop` schedules the same asynchronous cleanup
  instead of only `proc.terminate()`; `cleanup()` reaps owned descendants
  before marking phase closed and records `survivors` in state/log. On a
  failed, timed-out or cancelled turn, the supervisor reaps owned descendants
  that outlived the turn (excluding the ACP child/its ancestor chain so the
  session can continue when healthy; if it cannot isolate them it stops the
  child and restarts on the next prompt) and records any unkillable survivors.
- `acp_stop_supervisor` sends `finish`/control, waits for the supervisor pid to
  disappear with a bounded timeout, falls back to TERM then KILL, then calls
  `reap_owned` for remaining token processes and returns the verification
  result. Callers (finish, discard, park, doctor) must treat survivors as a
  cleanup failure rather than ignoring the stop.
- `kill_waiter` sends TERM, waits briefly, KILLs if still alive and verifies no
  waiter remains. `die_json` failed-dispatch rollback stops the failed
  supervisor tree and reaps its marker before removing state/worktree/tab;
  `BOSS_KEEP_FAILED_TAB` keeps its existing keep-on-unknown behavior.
- Tab-close paths for stopping (finish/discard, stale dispatch tab cleanup,
  park, native interrupt) call the reaper for the apply's owned tree where the
  apply is ending; `interrupt`/`park` of an ACP apply do not delete the recorded
  session id because resume/retrigger needs it, but any detached test/PTY
  children from the cancelled turn are reaped.
- An apply whose normal turn ended with a background suite still alive is
  reported (`status` shows leftover owned processes) and reaped by the next
  stop/finish/discard/park/rollback or `doctor --fix`; the apply prompt adds a
  synchronous-tests/no-background-processes sentence. No new lock is added;
  `boss-suite-lock` owns the shared lock and `boss test` prompt wording.

### 3. Verified worktree and branch removal

Replace the duplicated `|| true` blocks with one helper, e.g.
`boss_worktree_remove_verified <project> <worktree> <branch> <workspace>` in
`boss-lib.sh`, used by discard, green finish, failed-dispatch rollback and
doctor's merged cleanup. It:

1. Stops the apply's owned process tree first and refuses to proceed on
   survivors.
2. Calls Herdr removal capturing output, then `git worktree remove --force`
   (and targeted metadata cleanup / a second force path for locked worktrees),
   then verifies the directory is absent, the path is no longer listed by
   `git worktree list --porcelain`, and only then deletes the branch. Any
   `rm -rf` fallback is allowed only for the canonical
   `$BOSS_WORKTREES_DIR/<sha1(project)>/<normalize(change)>` path and after
   verifying the git common dir is that project; never `rm -rf` an arbitrary
   path.
3. Deletes the branch with `git branch -D`, checks `git rev-parse --verify
   refs/heads/<branch>` fails, and verifies the git worktree registration is
   gone. Never runs repo-wide `git worktree prune` when it could drop other
   projects' registrations; stale admin dirs are removed only when their
   `gitdir` points into this project's boss worktree root.
4. Returns structured facts `{worktree_removed, branch_removed,
   worktree_present, branch_present, herdr_removed, detail}`; the caller
   deletes the state only when all are true.

For `--discard`, create the backup branch `park/<change>-<timestamp>` and
verify the ref exists and points at the discarded head before any removal; if
backup fails, remove nothing and keep state. On any removal failure keep the
state with a `cleanup` record (`state: "incomplete"`, residuals, last error)
so `boss finish` or `doctor --fix` can retry idempotently; return a cleanup
error (`cleanup_failed`/`worktree_cleanup_failed`) and never emit
`removed: true` or the "removed" log line. Green finish that already merged
keeps its merge state and can be retried safely.

### 4. Doctor orphan reaping and status visibility

Add an apply-leftovers doctor check (separate from worktree state warnings)
that enumerates:

- orphan worktrees under `$BOSS_WORKTREES_DIR/$hash/*` with no state file;
- orphan `boss/<change>` branches with no live state/worktree (only when the
  branch can be attributed to this project's boss worktree naming and is not
  checked out);
- stale git worktree registrations whose gitdir points into this project's
  boss worktree root and whose directory is missing;
- processes owned by a dead/finished/discarded apply (marker without live
  state, legacy cwd in an orphaned boss worktree, or recorded dead supervisor
  tree);
- apply states with `cleanup.state = incomplete`.

`doctor --fix` is safe and idempotent:

- Before removing an orphan worktree/branch, create a backup branch
  `park/<change>-reaped-<timestamp>` at its branch head when it has commits not
  reachable from base, and preserve dirty/untracked work either as a backup
  commit on that branch or a patch/archive under `$BOSS_STATE_DIR/reaped/`;
  if preservation fails, keep the worktree and report why.
- Verify canonical path, project hash, git common dir and branch prefix; never
  touch worktrees referenced by any state (including kept/unmerged states) or
  belonging to another project. Remove the worktree/branch with the verified
  helper and report every removed item.
- Terminate only orphaned owned process trees with the reaper; skip any whose
  apply state is live. Never match by generic name; keep a shared daemon alive.
- Retry incomplete cleanup states whose worktree/branch are provably done,
  and remove targeted stale registrations without a global prune.
- Leave zero-byte `applies/*.acp.*.tmp` and test `boss_acp.py` orphans to
  `boss-acp-hygiene`.

`boss status` (per apply and aggregate) reports `processes_owned` (owned
process count/commands) and `cleanup` failure details from the state; it stays
read-only. `boss doctor` reports the same leftovers with pid/command/cwd/path
evidence and no warning for a process owned by a live state.

### 5. Ghost OpenCode session lifecycle

OpenCode v2.5.1 provides:
`opencode session list --format json [-n N]` returning top-level sessions with
`id`, `title`, `created`, `updated`, `projectId` and `directory`;
`opencode session delete <id>` deleting the session and its child sessions;
and `opencode api post /api/session/<id>/abort` (probe: endpoint exists and
returns 404 `SessionNotFoundError` for an unknown id). The session's
`directory` is the decisive ownership fact (it is the apply worktree for
apply/review sessions and the base project for plan tabs). Existing session
processes also carry `OPENCODE_SESSION_ID=<id>` in their environment; use that
to stop legacy process trees before deleting their session.

New helper operations in `boss-lib.sh`:

- `opencode_apply_sessions_cleanup <state-file>` aborts each recorded session
  id (`opencode api post /api/session/<id>/abort`), deletes it with
  `opencode session delete <id>`, runs from the owning project directory (or
  base root for missing worktree) and verifies the id is absent from
  `opencode session list --format json` (or API get returns not found). Only
  OpenCode-backed records are targeted. Before cleanup, stop the owned process
  tree. Return structured results; if abort/delete/verification fails, keep the
  state (or sidecar/session tombstone) with the surviving id and report a
  cleanup failure.
- Call it on apply finish (green/keep/no-merge as finished), discard, and
  review/plan permanent tab closure/sidecar removal. Park and interrupt keep
  the recorded session (they preserve state for resume/retrigger) and are not
  ghosts as long as their state exists. Review keep-sidecar behavior for
  reused rounds is preserved; only remove the session when the sidecar/tab is
  permanently removed.
- Record the native apply session id and plan-tab session id at start
  (`herdr agent get ... agent_session.value // id`) and append to the session
  history so session restarts do not lose the old id.

Doctor ghost detection:

- List sessions once (`opencode session list --format json`, bounded; no
  network beyond the shared server; failure warns and does not mutate).
- Candidate if: (a) `directory` is under `$BOSS_STATE_DIR/worktrees/` (or a
  recorded boss worktree path) and the path does not exist; (b) the session id
  is recorded in a state/sidecar whose owner is discarded/finished/stale and
  has no live apply/tab; (c) a plan/review sidecar has no live tab/pane/agent
  (verify with `herdr tab get`/`agent get`/sidecar state) and its session is
  not the current live session; or (d) the session directory is a
  boss-worktree path with no owning state. Report id, title, directory and
  reason.
- Live guard: collect session ids of all existing non-terminal apply states,
  live review/plan sidecars with live tabs/agents, and the caller's session;
  never delete those. Never touch sessions whose `directory` is not under the
  boss worktree root unless the id is explicitly recorded in a stale boss
  sidecar/state; never infer from a title alone in the base project. Ignore
  other projects' sessions.
- `doctor --fix` runs the abort+delete on each ghost with no live owner,
  verifies absence, reports deletions and failures; on failure the next
  doctor still reports it. Before deletion, stop processes with the matching
  `OPENCODE_SESSION_ID` / marker if they are orphaned.

### 6. Tests to add

Extend `tests/run.sh` fixtures (fake `opencode` gains `session list --format
json`, `session delete`, `api post .../abort`; fake git/herdr can be made to
fail removal) and add contract tests:

- a marker-owned child that calls `setsid` (and a fake PTY daemon shell)
  survives a turn and is killed by finish/discard/stop/doctor; an unrelated
  daemon and a live apply's process survive;
- a simulated worktree removal failure and a simulated branch deletion failure:
  finish returns a cleanup failure, state remains, no `removed: true`/removed
  log, retry succeeds; discard backup failure removes nothing; existing discard
  happy-path assertions remain;
- doctor reports/reaps seeded orphan worktree/branch/process/stale metadata,
  preserves dirty WIP, skips live/kept/other-project cases, and is idempotent;
- finish/discard deletes recorded OpenCode session ids; fake deletion failure
  keeps state and reports; ghost session with missing boss-worktree directory
  is detected/deleted; live tab/sidecar/state and unrelated base sessions are
  preserved; plan and review sidecars record session ids; doctor `--fix`
  failure stays visible.

## Risks / Trade-offs

- Environment scanning permission scope: `/proc/<pid>/environ` is readable for
  own-user processes; other users' processes are unreadable and are excluded.
  On platforms without `/proc`, `ps eww` is a best-effort fallback and the
  repo's documented Linux target remains the full-fidelity path.
- Killing a shared daemon would break other sessions: mitigated by
  all-members-owned group check and by never matching generic `opencode` names;
  survivors are reported rather than escalating beyond owned pids.
- PID reuse: recorded pids are only trusted together with command-line/state
  checks and marker; stale pids are ignored when not matching.
- Deleting a session too early could break resume: park/interrupt keep the
  recorded session; live-state/tab/sidecar guards are checked immediately
  before abort/delete; only permanently gone owners are reaped.
- OpenCode session-list format or server availability may change: detection
  fails closed (warn, no delete) if listing fails; helper parses the documented
  JSON fields defensively and tests pin the fake contract.
- Orphan reaping could destroy user WIP: unmerged/dirty work is backed up
  first; failure to preserve keeps the worktree and reports; canonical path
  and project identity are verified before any removal.
- Overlap with other changes: `boss-acp-hygiene` remains owner of test
  fixtures and `.acp.*.tmp`; `boss-suite-lock` remains owner of the suite lock
  and `boss test` prompt wording. This change only adds the synchronous/no
  background sentence and runtime process ownership/reaping.

## Migration Plan

1. Land the ownership marker, session recording and the shared reaper; legacy
   states without markers use pid/cwd/session-env fallback.
2. Switch finish/discard/rollback/doctor cleanup to the verified helper and
   add cleanup-failure state records; existing kept merged worktrees are
   reaped by `doctor --fix` once.
3. Add doctor/status leftover checks and ghost-session detection/reaping;
   deploy via the normal base-state install and regenerate
   `runtime/MANIFEST.sha256`. Do not auto-delete legacy base-project sessions
   without a record; `doctor --fix` can reap the known missing-worktree ghosts
   after review, and the two engine-policy ghosts already removed manually are
   absent.
4. Run the project suite synchronously in the same turn (coordinating with the
   suite lock change) and `openspec validate --all --strict`; update
   README/CHANGELOG for the new cleanup/doctor behavior.
