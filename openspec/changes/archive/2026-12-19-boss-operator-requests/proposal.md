# Proposal

## Why

When the boss hits an operator-actionable stop it currently pauses and sits
silently. In komcierge's `save-the-fuel-plan-in-the-account`, the loop paused
with `tests_failed` and reason `Budgetfenster test-fix 5/3 ausgeschöpft
(max_apply_fix_rounds=3)`. The operator raised `max_apply_fix_rounds` to 10 in
the project `boss.toml` to unblock it, but a permanent global limit increase
hides the next change that takes many rounds and permanently weakens a real
hard stop.

The runtime already has everything needed for a small operator decision
surface: persistent `.boss/state.json`, `.boss/journal.md`, `boss status`,
`boss stop`/`resume`, the project run lock and a `boss` skill that reports to
the operator. It lacks a durable request asking the operator how to proceed
when a stop needs a decision, and a way to grant extra budget for one
occurrence without editing `[limits]` in `boss.toml`.

## What Changes

- When the loop pauses on an operator-actionable stop, persist a visible
  operator request in `.boss/state.json` with a stable id, stop kind, active
  change, phase, reason, stop-specific context and tailored choices, and record
  it in `.boss/journal.md` and the `boss run` output. `boss status` and
  `boss request` show the pending request and the exact answer commands.
- Cover the budget pauses `tests_failed` and `review_findings` with choices
  `continue` (fresh budget window at the effective configured limits),
  `continue-extra --extra-rounds <n>` (add `n` rounds to the current budget
  window for this occurrence only) and `inspect` (remain paused for
  inspection).
- Cover other actionable hard stops (`prompt_failed`,
  `worker_settle_unavailable`, `worker_settle_timeout`, `model_mismatch`,
  `dirty_workspace`, `snapshot_error`, `archive_failed`, `artifacts_missing`,
  `review_unverifiable`) with `retry` (retry the paused phase after fixing the
  cause) and `inspect`. Quota waits, operator stops and normal autonomous work
  do not create requests.
- Add `boss request` (read the pending request) and `boss answer <id> <choice>
  [--extra-rounds <n>]` (validate and record the operator's decision
  atomically; idempotent for an identical repeat, rejected when conflicting or
  stale). No runtime path auto-answers a request.
- Consume the decision on the next explicit `boss resume`: budget
  `continue`/`continue-extra` starts the stored pending fix under the resolved
  window without re-running the gate or review; `retry` resumes the paused
  phase; `inspect` leaves the loop paused. Plain `boss run` with an unresolved
  request does not start or re-run work and returns `pending_operator_request`.
- Implement per-occurrence budget overrides in state only: `continue-extra`
  raises the reached window's limit by `n` rounds for that occurrence and is
  cleared when the window ends or a budget pause is answered with `continue` or
  `inspect`. `boss.toml` and environment variables are never modified, the
  configured `[limits]` stay the base for every project and change, and status,
  journal and run JSON report base, extra and effective limits and the
  request id.
- Preserve existing behaviour: explicit `boss resume` on an unanswered request
  records the stop's default decision (`continue` for a budget pause, `retry`
  for another actionable stop) and continues exactly as before; `boss stop`
  cancels a pending request and honours the stop; serialization, one active
  change, gitignored project-local config, suite-lock policy and quota
  waiting stay unchanged. Normal autonomous work still runs without approval.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `boss-autonomous-loop`: durable operator requests on actionable stops,
  request/answer lifecycle and idempotency, per-occurrence budget continuation
  without modifying `boss.toml`, and stop/resume interaction with pending
  requests.
- `boss-skill`: the skill presents a pending operator request and its choices
  to the operator, waits for the operator's decision and never answers for the
  operator.

## Impact

`runtime/bin/boss-lib.sh`, `runtime/bin/boss-run.sh`,
`runtime/bin/boss-status.sh`, `runtime/bin/boss` (and optionally a
`runtime/bin/boss-request.sh` module for the new verbs), `tests/run.sh`,
`boss/SKILL.md`, `README.md`, `CHANGELOG.md`, `BOSS_VERSION` and
`runtime/MANIFEST.sha256`. No change to the `boss.toml` schema, no live
`boss.toml` edit, and no komcierge files, runtime processes or git state are
touched by this change.
