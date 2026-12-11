# Proposal

## Why

A real change cycle exposed four frictions that each cost a run and hide the
actual failure:

1. `boss model trial` asks for `--confirm-spend` before almost every dispatch,
   although the mission charter already authorized the spend.
2. A fresh worktree has neither `node_modules` nor `src/generated` (both
   gitignored); every test file is red and `next build` fails while ESLint stays
   green.
3. After every `finish`/`park` the next change needs a `reconcile`; otherwise
   three errors describe the same missing step.
4. Two test runs (apply worktree and review session) share a database and
   destroy each other: 179 red files with foreign-key violations in untouched
   tests.

The common theme is run readiness: authorize once, prepare the worktree, record
the handoff, and serialize the test gate.

## What Changes

- Reuse a valid trial record for the same model and effort, and accept the
  mission's Spending amount as the trial confirmation instead of asking per
  dispatch. A changed model or effort still needs a new trial.
- Add a configured worktree setup step (for example copy/link `node_modules`
  and `src/generated`) that runs before the apply prompt and the test gate; a
  setup failure is a named error, not a cascade of unrelated test failures.
- Make the post-finish/post-park reconcile idempotent: finish/park records the
  handoff, and the next dispatch reports one actionable step if it is still
  needed instead of three errors for the same missing step.
- Add a visible test-gate lock (a `boss gate` command or a lock recorded in the
  apply state and shown by `boss status`) so two test runs cannot use the same
  database concurrently; the second run waits or names the holder.

## Capabilities

### New Capabilities

- `run-readiness`: authorization reuse, worktree preparation, reconcile
  handoff, and a visible serialized test gate.

### Modified Capabilities

None. The existing worktree, model and run requirements keep their current
behaviour until this change lands.

## Impact

- `runtime/bin/boss-apply.sh`, `runtime/bin/boss-model.sh`,
  `runtime/bin/boss-run.sh`, `runtime/bin/boss-status.sh`,
  `runtime/bin/boss-lib.sh`, `tests/run.sh`, README and the skills.
- No real workspace, model or database is needed for the tests: stub commands
  and temporary state roots cover the behaviour.

## Status

Planned, not implemented. The smaller `plan-commit-journal` change was built
first; this change is the second of the C pair.
