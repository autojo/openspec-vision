# Design

## Context

See `proposal.md` for motivation. The current repository has a large boss
runtime split across ACP supervisors, worktrees, missions, profiles and two
skills sharing a long RUN block. The new design keeps the proven pieces that
describe user-visible behavior (OpenSpec artifacts, tests, optional review,
crash recovery, status) and removes the transports/configuration surfaces that
caused cross-session interference and made the system hard to understand.

The target operator experience is: put a short goal or backlog in the project,
start the boss, and let it work through visible changes one at a time until it
is stopped. The boss must remain understandable from `queue`, `status` and the
journal, even after a reboot on a weak Pi.

## Goals / Non-Goals

**Goals:**

- A single boss skill and one serial change loop with no global config.
- Codex, Claude Code and OpenCode workers all started identically as native
  Herdr tabs.
- Project-local, gitignored configuration and project-local recoverable state.
- Tests as a hard gate; optional configured review; archive and visible
  continuation.
- Work in the project checkout on `boss/<change>`, with no worktree/merge
  cleanup machine.

**Non-Goals:**

- Parallel applies, multi-change missions, or distributed workers.
- Automatic budget stopping; the operator's stop is authoritative, while usage
  and cost remain visible in status/journal.
- Preserving ACP permissions/supervisor behavior or pre-prompt confirmation.
- Editing the operator's existing global `boss.toml`; the new runtime ignores
  it and project files are created/configured separately.

## Decisions

### 1. One serial loop in the project checkout

The boss keeps exactly one active change and works directly in the project
checkout on a `boss/<change>` branch. After tests and optional review pass, it
commits and archives the change on that branch, then merges/fast-forwards the
operator's base branch, deletes the change branch, updates queue/journal and
continues.

*Alternative rejected:* retaining worktrees. Worktrees required setup commands
for gitignored dependencies, duplicate Herdr workspaces and a separate
merge/cleanup lifecycle; the autonomous loop never runs two changes at once, so
git branches in the checkout provide the recovery benefit without that machine.

### 2. Project-local ignored configuration

`boss.toml` lives at the project root and is gitignored. Project identity is
the checkout or Git root, or an explicit `--project <path>`; there is no
`[projects]` registry and no global `boss.toml` fallback. Because there are no
worktrees, every command runs against the same root config. The file is
operator-owned: normal runs never rewrite it, and doctor warns if it is tracked.
The schema contains only:

- roles (`plan`/`apply`/`review`/`boss` as needed),
- runner definitions (harness kind, model, effort, optional args),
- minimal model/provider/billing metadata needed for verification/visibility,
- test command (and optional timeout),
- optional review runner (its absence disables the review stage).

*Alternative rejected:* keeping a small global defaults file. Even a small
shared file became a mutation point across projects; built-in runtime defaults
cover machine-independent defaults, and project values are explicit.

### 3. Native Herdr workers, no ACP

Codex, Claude Code and OpenCode are started through the same native Herdr tab
path with `--kind <harness>`. The ACP supervisor, sockets, heartbeat, permission
ledger and structured handshake are removed. A worker is prompted through the
Herdr tab and observed through Herdr agent state plus a simple waiter/status
loop. Model/effort are pinned in runner args and verified after the first
answer from the harness session record or OpenCode API; unreadable records are
reported `unverifiable`, never fabricated `confirmed`.

The old metered pre-prompt refusal is intentionally relaxed for these native
tabs: explicit runner model arguments plus after-answer verification replace
the ACP pre-prompt handshake for DeepSeek/OpenCode. A mismatch is reported and
stops the current turn for operator inspection rather than silently switching
models.

*Alternative rejected:* keeping ACP only for OpenCode/DeepSeek. It preserves
the largest custom transport and two code paths for one user-visible workflow;
the user explicitly chose native tabs and accepted after-answer verification.

### 4. Goal, visible queue, and state

The durable operator inputs are `openspec/goal.md` (optional, short) and
`openspec/queue.md` (visible ordered changes with status). Operator backlog
items take priority; when the queue is empty the boss's exploration appends
one small derived change for the next concrete gap against the goal. The active
change, phase, branch, worker and last result live in `.boss/state.json`;
`.boss/journal.md` records the human-readable history. Both are ignored.

The boss continues after a short status report until `boss stop` requests a
pause. Stop is honoured at the next safe boundary (never in the middle of a
commit/archive operation), records a paused state and leaves the active branch
and queue inspectable. After a process or machine restart, the next boss start
reads `.boss/state.json`, checks the recorded branch/worker, and resumes the
same change instead of creating another one. A simple project-scoped run lock
prevents two boss processes from driving the same project simultaneously.

### 5. Per-change lifecycle and gates

For each active change the loop runs:

1. exploration of the current project context and creation/update of the
   change's OpenSpec proposal/specs/design/tasks;
2. apply in the configured worker tab;
3. the configured test command in the project checkout; a failed, timeout or
   zero-test result returns to the apply worker;
4. optional review in a configured reviewer tab: findings are written to the
   active change and returned to the apply worker, repeating until clean;
5. commit, archive, merge to the base branch and update queue/journal.

The old mission/vision phase model, parallel slot allocator, worktree manager,
and shared vision/boss RUN block are removed. The boss skill becomes a thin
operating procedure over this loop; shared evidence and reporting rules move
into it directly.

### 6. Model and permission boundary

Model pinning remains a guardrail: runners declare model/effort explicitly and
the configured harness starts with those flags; after-answer verification
reports confirmed/mismatch/unverifiable. The runtime does not claim a policy
deny list it cannot enforce; bypass/auto modes are documented as the actual
harness boundary. Cost/usage is shown in status and journal for the operator's
decisions, without an automatic stop gate.

## Risks / Trade-offs

- **Herdr/TUI prompt timing is less deterministic than ACP** -> keep prompt
  delivery checks and a single active worker; persist the phase before sending
  so a retry is explicit, and surface stalled delivery as a named pause instead
  of guessing.
- **After-answer model verification cannot prevent a wrong first answer** ->
  pin the model explicitly in start arguments and record mismatches immediately;
  the operator can stop/inspect.
- **Working directly in the project checkout can leave a dirty tree on crash**
  -> the change branch and `.boss/state.json` are the recovery source; resume
  checks the branch and working tree before continuing, and stop at a safe
  boundary rather than discarding work.
- **Autonomy can run for a long time** -> stop command, visible queue/journal,
  and one active project lock keep state bounded and inspectable.
- **Deleting old code/specs may lose useful operational knowledge** ->
  migrate the evidence/reporting rules into the boss skill and preserve the
  OpenSpec archive/history before removing obsolete runtime paths.
- **Existing active changes may conflict with the new architecture** -> triage
  ACP/worktree/vision-only changes as parked/superseded during migration;
  retain independent fixes only where they still apply to the slim runtime.

## Migration Plan

1. Add project-config resolution and validation, with a template generator for
   `boss.toml` and doctor warning for tracked config.
2. Add the serial loop state/queue/journal and stop/resume/project lock, using
   git branches in the project checkout.
3. Switch Codex/Claude/OpenCode role starts and model verification to the
   unified Herdr-native worker path; remove ACP runtime, supervisor, sockets and
   wrappers.
4. Remove worktree, parallel mission, vision skill, shared RUN block and mission
   runtime paths; replace `vision/SKILL.md`/`boss/SKILL.md` with one small
   `boss` skill and update commands/installer/tests/README/CHANGELOG/MANIFEST.
5. Update specs for the new capabilities and remove obsolete requirements;
   validate strict OpenSpec specs and run the full suite in a temporary project
   with stub Codex/Claude/OpenCode and Herdr commands.
6. Install from the merged base; leave the operator's existing global
   `boss.toml` untouched for manual removal and add project `boss.toml` files
   only when requested.
