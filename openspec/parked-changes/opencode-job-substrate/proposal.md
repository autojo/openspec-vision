# Proposal

## Why

The boss runtime is built around Herdr: it needs panes and tabs to start an
agent, a waiter and `herdr agent prompt` to wake the boss, and an ACP supervisor
to drive OpenCode headlessly. That substrate is large (about 12.8k lines, with
208 Herdr call sites and a 2.8k-line ACP supervisor) and it is where the recent
failure modes lived: stale tabs, lost ACP readers and wakes that depended on a
pane still existing.

OpenCode now offers the pieces the boss actually needs: persistent sessions
(`opencode run --session`), a model per session (`--model`), an agent role
(`--agent`), a background server, and a worktree per session. A small job layer
can run apply and review as independent OpenCode sessions, pin their models and
wake the boss by continuing its own session (`$OPENCODE_SESSION_ID`). This
change builds that substrate. It is the first of three slices that replace the
Herdr/Claude boss with an OpenCode-only proxy; this slice does not yet remove
the old runtime.

## What Changes

- Add a `boss job` command family for independent OpenCode work:
  - `start` creates a worktree, starts an `opencode run --session` job with a
    pinned role/model, records state and spawns a detached waiter;
  - `status` reports phase, session ids, worktree, model and reviewed SHA;
  - `collect` returns the job's structured result (JSON), not prose;
  - `cancel` stops a job and its waiter without deleting its session or
    worktree.
- Add a per-job state file (change, role, phase, session id, worktree, branch,
  base/reviewed SHA, model, round, waiter pid). It survives a boss restart and
  is the only source the boss reads for routing.
- Create the worktree deterministically (`boss/<change>`) and start the session
  in it; do not rely on `opencode run --worktree` for the path.
- Add a detached waiter that watches the job and wakes the boss through
  `opencode run --session "$OPENCODE_SESSION_ID"`, so Herdr is not needed for
  the wake.
- Define the job result contract as JSON on stdout and in the state: a job ends
  `end_turn`, `failed` or `cancelled`, and a review job carries a machine
  readable verdict for the later review loop.
- Pin roles to full model selectors (`provider/model#variant`) in
  configuration: `plan` (strong, own interactive session), `boss` (fixed),
  `apply` (DeepSeek) and `review` (GPT Sol, read-only). The variant is the
  reasoning effort, for example `openai/gpt-6.2-sol#max`; an unknown variant
  fails the start instead of silently using another effort.
- Add `boss plan start` for the planning role: it starts an interactive
  OpenCode session with the plan selector, without a worktree, so the vision
  skill writes the OpenSpec artifacts and hands the change to the boss. The
  boss itself never plans.
- Cover the substrate with regression tests in a temporary HOME using a stub
  `opencode`, and document the commands and state fields.

This change does not yet rewire the vision/boss skills, remove Claude or Herdr,
or install a replacement runtime. Those are the follow-up changes
`opencode-apply-review-loop` and `opencode-only-cutover`.

## Capabilities

### New Capabilities

- `boss-jobs`: the lifecycle of an independent OpenCode job and the shared role
  selectors: start, state, waiter/wake, status, collect, cancel, model/variant
  and worktree pinning, the planning-session start, and the structured result
  contract.

### Modified Capabilities

None. The existing runner, worktree and skill requirements keep their current
behaviour until the cutover change; this slice adds the substrate alongside
them.

## Impact

- New `runtime/bin/boss-jobs.sh` (or an equivalent module) and its dispatch
  entry in `runtime/bin/boss`; `commands/commands.tsv` and the generated
  wrappers, including `boss plan start`.
- New job state directory under the existing boss state root, plus a small
  `[jobs]`/model-role configuration section.
- `tests/run.sh` gains a stub `opencode` that records `run` arguments and can
  simulate a turn ending; no real model call is made in tests.
- README and the boss skill document `boss job`, the state file, the role
  models and the wake path.
- No dependency on Herdr, ACP or Claude is added; the old path stays intact.
