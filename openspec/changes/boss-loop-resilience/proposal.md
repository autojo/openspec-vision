# Proposal

## Why

The autonomous loop stops too often on a real long-running change. In
komcierge's `save-the-fuel-plan-in-the-account`, boss alternated between
`review_findings` at the five-round review cap and `tests_failed` at the
three-fix cap, plus `dirty_workspace` on resume, so the operator had to restart
it repeatedly and finally raise both limits through environment variables.

The underlying runtime defects make those hard stops fire far more often than
intended:

- An OpenCode apply worker is recorded without its OpenCode session id, because
  discovery after tab start retries only briefly and is never backfilled when
  the worker is reused. `wait_worker_settle` then falls back to Herdr's agent
  status, which OpenCode mini keeps at `idle` while it is still working. Boss
  therefore advances to the test gate while the apply worker is still editing
  or running tests; the resulting false red gates consume fix rounds, and the
  ownership snapshot misses the later edits so a resume hits `dirty_workspace`.
- The test-fix budget is cumulative for the whole change and is never reset by
  a green gate or commit, so after earlier failures exhaust it a later first
  failure pauses before any fix prompt is sent. The review round is derived from
  the last stored round on every review invocation, including a re-review of
  the same commit after resume, and the limit check pauses before pending
  findings are returned to the worker. Resuming with the default limits then
  immediately pauses again at the same SHA or the same red workspace.
- OpenCode prompt delivery treats Herdr's `agent_prompt_stalled` response as a
  failure without checking whether the prompt arrived or the OpenCode session
  started, adding recurring `prompt_failed` stops.
- Worker model/session updates are not role-scoped: `.worker` can point at the
  review worker while an apply verification overwrites its model and session.
- Both hard limits are environment-only (`BOSS_MAX_APPLY_FIX_ROUNDS`,
  `BOSS_MAX_REVIEW_ROUNDS`) and cannot be configured in the project's
  operator-owned `boss.toml`.

## What Changes

- Resolve and persist the OpenCode worker session id on start and backfill it
  on reuse or after the first prompt; wait on the OpenCode session timing
  record before advancing past an OpenCode turn instead of trusting Herdr's
  idle status. Never advance a phase while the apply worker is still running.
- Treat an OpenCode `agent_prompt_stalled` response as accepted only after a
  bounded grace check confirms the delivery tag or an advancing session turn;
  otherwise pause with `prompt_failed` and a finished ownership snapshot.
- Keep worker model, session and `.worker` pointer updates role-scoped so an
  apply turn cannot corrupt the review worker record (and vice versa).
- Add a validated optional `[limits]` table to the project `boss.toml` with
  `max_apply_fix_rounds` (default 3) and `max_review_rounds` (default 5); the
  existing environment variables keep overriding project config.
- Make round budgets window-based and resumable: the test-fix counter resets
  after a green gate or commit and counts consecutive failed attempts within
  the current budget window; review rounds count distinct reviewed commits, and
  a resume from a budget pause delivers the stored findings or test failure to
  the apply worker under a fresh window instead of re-reviewing the same SHA or
  re-running the gate with an exhausted counter and pausing again.
- Keep genuine hard stops (`tests_failed`, `review_findings`, `prompt_failed`,
  `dirty_workspace`, `model_mismatch`, quota wait, operator stop) and report
  effective limits and window counters in journal, status and run JSON.
- Update runtime docs, changelog, the `boss` skill and regression tests.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `boss-autonomous-loop`: worker turn settlement and session identity,
  OpenCode prompt-delivery tolerance, role-scoped worker state, and resumable
  test-fix and review round budgets.
- `boss-project-config`: optional `[limits]` configuration, validation,
  defaults and environment override precedence.
- `boss-skill`: the autonomous loop procedure documents configurable limits and
  how an explicit resume continues a budget pause.

## Impact

`runtime/bin/boss-lib.sh`, `runtime/bin/boss-apply.sh`, `runtime/bin/boss-run.sh`,
`runtime/bin/boss-review.sh`, `runtime/bin/boss-status.sh`, `runtime/bin/boss`,
`tests/run.sh`, `boss/SKILL.md`, `README.md`, `CHANGELOG.md`,
`BOSS_VERSION` and `runtime/MANIFEST.sha256`. No komcierge files, live
`boss.toml`, test command or application/test code are changed by this change.
