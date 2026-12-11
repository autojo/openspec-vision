# Design

## Context

See `proposal.md` - Why. The four frictions were observed in one real change
cycle. The current runtime has a trial gate that compares a model/effort record,
a worktree creation step with no project setup hook, a reconcile command that is
separate from finish/park, and a test gate that runs wherever it is invoked with
no shared lock.

## Goals / Non-Goals

**Goals:**

- One authorization per model/effort, not per dispatch.
- A prepared worktree before tests; a setup failure is named.
- One reconcile action per handoff.
- A visible, serialized test gate.

**Non-Goals:**

- A general package manager or build system. The setup step is a configured
  command; the project decides what to copy or install.
- A new scheduler. The test lock is a small file/dir lock under the existing
  state root.
- Changing the model catalog or billing rules.

## Decisions

### 1. Authorize the trial from the charter, reuse the record

`model_charter_trial_amount` already reads a mission charter. The trial command
uses that amount as the confirmation when present; a valid record for the same
model/effort is reused. The existing stale rules remain: a model or effort
change invalidates the record, because the trial proved that exact
configuration.

*Alternative rejected:* a global "always allow" switch. It would remove the
per-model evidence the trial exists to provide.

### 2. A configured setup command, run once per worktree

Add `[tests.<project>].setup` (or a `[worktrees] setup` key) to the project
config. The worktree dispatch runs it after `git worktree add` and before the
agent prompt; the log is stored next to the job state. A non-zero exit stops the
dispatch with `worktree_setup_failed` and the log, so a missing `node_modules`
does not become 179 red test files.

*Alternative rejected:* copy `node_modules` from the base unconditionally. It is
project-specific and can be huge; a configured command is explicit and
testable.

### 3. Record the reconcile handoff in the state

`finish` and `park` write `reconcile: due` (or `done` when the same run already
reconciled). The next dispatch/status reads it and emits one action. The
existing reconcile command remains the implementation; it is not silently
executed by dispatch.

*Alternative rejected:* auto-run reconcile in dispatch. It can change the plan
and is an Explorer decision, not a mechanical step.

### 4. The test gate lock is a state lock, shown by status

The gate acquires a lock under `$BOSS_STATE_DIR/locks` with the project and a
pid, runs the test command, and releases it. A second gate waits with a short
timeout or reports the holder. `boss status` reads the lock and shows
`test_gate: <pid>`; `boss gate <project>` is the explicit command. This is the
same lock primitive used elsewhere, not a database lock.

*Alternative rejected:* a database advisory lock inside the project. The runtime
does not know the database and the two test runs may use different commands.

## Risks / Trade-offs

- **Setup command is wrong** -> it fails fast with its log; the operator sees
  the actual error instead of test noise.
- **Trial reuse hides a model change** -> the record includes model, effort and
  agent version; any difference reports stale.
- **A stale test lock** -> the existing lock stale rules (dead pid/age) break
  it; status names the holder.
- **Reconcile state and reality diverge** -> the command remains the source of
  truth; the state only suppresses duplicate messages.

## Testing without a real workspace

- Trial: temp config, a temp trial record and a stub model probe; no model call.
- Setup: a temp project whose setup writes a marker; the test asserts the marker
  and a failure path with a log; no node_modules.
- Reconcile: temp state and two dispatches; assert one action.
- Gate: two stub test commands in temp state; assert one waits and `status`
  shows the holder.

## Migration Plan

No data migration. Existing projects without a setup command keep the current
behaviour; the trial reuse starts with the next valid record; finish/park write
the new state field.

## Open Questions

- Which config key is the final home for the setup command: `[tests.<project>]`
  or `[worktrees]`? Both are plausible; decide when implementing.
- Should `boss gate` be a new command or a `--gate` flag on the existing test
  command? The spec allows either; decide at implementation.
