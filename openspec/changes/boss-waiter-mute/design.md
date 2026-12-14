# Design

## Context

See `proposal.md`. The waiter (`runtime/bin/boss-waiter`) loops on Herdr agent
states. `model_confirm_native` sets `mismatch_reported=true` and wakes once; on
every later settle it returns 1 without a report. `cmd_retrigger` only clears
`interrupted`. `boss_model.py:confirm` compares the model name exactly, and
`read_claude_record` picks the newest transcript since `started_at`.

## Goals / Non-Goals

**Goals:** a new working phase after a mismatch produces a wake; a retrigger
with a changed declared model re-evaluates the gate; a nameless Explorer does
not break the wake event; the skill no longer promises a wake from `boss wait`.

**Non-Goals:** changing how ACP waiters wake; auto-confirming start dialogs;
rewriting the model-selection history.

## Decisions

### 1. Reset the mute on activity, not on every settle

At the "activity after report" step (`boss-waiter`, where `st` becomes
`working` or `unknown`), clear `.model.mismatch_reported` before waiting for the
next settle. The guard at the top of `model_confirm_native` then only prevents a
second wake for the same turn. *Alternative rejected:* clearing on every
`update_state` would re-wake for a still-matching mismatch.

### 2. Retrigger clears the model report and re-evaluates the gate

`cmd_retrigger` deletes `mismatch_reported`, `stop_reason`, and resets
`last_state=retriggered`. If the runner configuration names a different model
than the state's `declared`, re-run `model_gate_dispatch`, update
`declared`/`expect`/`status=pending`, so a corrected `boss.toml` reaches the
next turn. *Alternative rejected:* editing the frozen state by hand.

### 3. `expect` globs and session-bound transcripts

`boss_model.py:confirm` accepts a model matching any `expect` glob (fnmatch)
as the declared model; the message records the matched id. The waiter passes the
Herdr `agent_session` id to `read_claude_record`, which prefers the transcript
whose session id matches; newest-since is the fallback only when no session
exists. *Alternative rejected:* relaxing the comparison to a prefix.

### 4. Muted state is visible and acknowledged

`boss status` and `boss wait` report `muted` when the flag is set. `boss wait
<change>` clears the flag and prints the state; a later settle wakes normally.
*Alternative rejected:* silently clearing in `boss status` (read-only commands
must not change state).

### 5. Wake target metadata is total

`boss_target_meta` emits `name: null` for a nameless agent, and
`boss_record_wake_event` never passes an empty/invalid object to `jq`.
`boss_wakeup_check` falls back to the pane behind the registry when the name is
missing; `boss doctor` reports a nameless Explorer pane.

## Risks / Trade-offs

- Clearing on activity can produce one wake per new turn after a repeat
  mismatch; that is intentional (the operator must decide).
- Transcript session matching depends on the Herdr agent session record; when
  it is absent the fallback keeps the old newest-since behaviour.
- Retrigger gate re-evaluation may read a new runner not yet on PATH; the gate
  reports that as the normal model error.

## Migration Plan

1. Land the waiter/model/lib changes and tests.
2. Run the suite; install.
3. Restart running waiters for affected native applies (the installer leaves
   waiters untouched), or finish/retrigger them; document the rollout.

## Open Questions

None.
