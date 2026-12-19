# Proposal

## Why

The current autonomous loop is a single foreground `boss run` process. Every
hard or operator-actionable stop ends that process, so a project stays paused
until the operator manually starts `boss run`/`boss resume` again. Real runs
showed the cost: a completed apply job idle after `boss dispatch --no-wait`,
`archive_failed` and `artifacts_missing` pauses needing manual resumes, a
review worker tab start timing out with `agent_not_ready`, and a stale worker
tab produced by a changed runner configuration ending in `model_mismatch`.
Operator requests are planned as durable state plus `boss answer`, but
`boss answer` only records the decision; nothing consumes it automatically.

The immediate follow-on change adds a long-lived foreground `boss supervise`
command per project. One supervisor stays alive across child `boss run`
processes, automatically continues after quota waits and operator answers,
retries transient failures with bounded backoff, watches an empty queue, and
stops cleanly on `boss stop`. It runs once in a persistent Herdr tab; no
systemd service or daemon installation is part of this change.

## What Changes

- Add `boss supervise [--project <path>]` as a foreground supervisor per
  project with its own lock and persistent supervisor state. It refuses a
  second supervisor, spawns and monitors the existing `boss run`/`boss resume`
  child loop, and exits cleanly on `boss stop` or operator `inspect`.
- Read the persisted operator request and answer state between child runs:
  wait without spawning work while a request is unanswered, and invoke
  `boss resume` automatically once `boss answer` records a decision. Never
  answer an operator request on the operator's behalf.
- Keep the supervisor alive when there is no next change and watch for newly
  queued or goal-derived work, starting the next child run without a manual
  trigger. Retry child crashes/nonzero exits with bounded exponential backoff
  and surface a failed supervisor state after the retry cap.
- Expose supervisor state in `boss status`/JSON, the journal and supervisor
  log; `boss stop` stops both child and supervisor; stale supervisor locks and
  stop markers are handled safely.
- Make worker tab reuse compare the stored runner configuration with the
  current `boss.toml` runner and restart the tab when model, effort, args, env
  or another native runner setting changed.
- Retry transient worker tab start/readiness failures (`agent_pane_busy`,
  Herdr `agent_not_ready`/readiness timeout) a bounded number of times with
  cleanup and backoff before the existing `prompt_failed` pause/operator
  request path.
- Clarify that `boss dispatch` is a one-shot manual apply command, not a
  running autonomous loop; its output/docs point to `boss supervise` for
  persistent operation.
- Update the boss skill, README, command wrappers, changelog, version and
  runtime manifest; add regression coverage for supervisor lifecycle,
  automatic answer continuation, retry/backoff, stop/status and worker
  restart behavior.

## Capabilities

### New Capabilities

- `boss-supervisor`: foreground per-project supervisor lifecycle, locks and
  state, child `boss run`/`boss resume` orchestration, automatic continuation
  after operator answers, idle queue watching, bounded transient retries,
  `boss stop` integration and status/journal observability.

### Modified Capabilities

- `boss-autonomous-loop`: worker tabs follow the current runner configuration
  and transient worker-start failures retry before pausing; manual dispatch is
  distinct from supervised autonomy.
- `boss-skill`: documents the foreground `boss supervise` entry point,
  automatic continuation after an operator answer, and its difference from a
  one-shot `boss run`/`boss dispatch`.

## Impact

`runtime/bin/boss`, new `runtime/bin/boss-supervisor.sh`, `runtime/bin/boss-lib.sh`,
`runtime/bin/boss-run.sh`, `runtime/bin/boss-status.sh`,
`runtime/bin/boss-apply.sh`, `install.sh`, `commands/commands.tsv` and generated
wrappers, `tests/run.sh`, `boss/SKILL.md`, `README.md`, `CHANGELOG.md`,
`BOSS_VERSION` and `runtime/MANIFEST.sha256`. This change builds on the pending
`boss-operator-requests` and `boss-loop-resilience` runtime state. It does not
add a daemon/systemd service, change live project `boss.toml` files, alter
Komcierge application code or change existing one-shot `boss run` behavior.
