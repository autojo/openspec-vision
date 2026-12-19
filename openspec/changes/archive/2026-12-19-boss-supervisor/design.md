# Design

## Context

See `proposal.md` - Why. The runtime is a foreground serial CLI:
`boss run` owns one active change until it archives or pauses, persists state
in `.boss/state.json` and `.boss/journal.md`, and releases `.boss/run.lock`
when it exits. `boss-operator-requests` adds persisted `pending_request`,
`answer`, `budget_overrides` and `resume_dispatch` state plus `boss request`
and `boss answer`, but deliberately has no background watcher; `boss answer`
only records a decision. The operator starts commands from a persistent Herdr
tab (`boss-w9t`, `boss` etc.).

Observed failure modes that motivate this change:

- `boss run` exits on every actionable stop (`archive_failed`,
  `artifacts_missing`, `model_mismatch`, `prompt_failed`, ...), leaving no
  process to continue.
- `boss dispatch --no-wait` starts one apply prompt and returns without
  advancing tests/review/archive; the project state can look active while no
  loop process exists.
- A reused Codex review tab started with an old effort (`xhigh`) after
  `boss.toml` changed to `high`; verification then paused with
  `model_mismatch`.
- Starting a fresh review tab timed out in `herdr agent wait --until idle`
  (`agent_not_ready`), which became an immediate `prompt_failed` pause.
- `boss run` is not a daemon and there is no systemd unit; a restart or
  terminal close stops it until the operator starts it again.

## Goals / Non-Goals

**Goals:**

- A single long-lived foreground `boss supervise --project <path>` process
  that owns the child lifecycle, waits for answers, auto-continues, retries
  transient failures, and watches idle work until `boss stop`.
- No manual `boss resume` after an operator answer while the supervisor is
  running; no duplicate child or request.
- Clear status/journal observability and safe stop/lock behavior.
- Make worker tabs follow current runner configuration and survive transient
  startup timeouts without an operator pause.
- Keep the existing one-shot `boss run`, `boss resume`, `boss answer`, project
  config, suite lock and state schema backward compatible.

**Non-Goals:**

- No systemd service, daemonization, autostart after reboot, external
  chat/webhook integration or new Herdr question tab.
- No automatic answer to an operator request and no silent budget change;
  `boss.toml` remains operator-owned.
- No change to worktrees, parallel changes, ACP, test command or review
  protocol.
- No change to live Komcierge files/config during implementation.

## Decisions

### 1. Foreground supervisor as a separate process layer

`boss supervise [--project <path>]` runs in the foreground until stopped and
uses its own lock `.boss/supervisor.lock` (flock with a PID-directory fallback
matching the project run-lock pattern) and state file
`.boss/supervisor.json`. It must not hold `.boss/run.lock` itself; each child
`boss run`/`boss resume` acquires that lock normally. This keeps `boss run`
and manual CLI commands unchanged and avoids two processes owning the loop
lock.

Supervisor start:

- refuses with named `supervisor_locked` when another live supervisor owns
  the lock/state;
- recovers a stale lock/state when the recorded PID is dead;
- clears a stale `.boss/supervisor.stop` marker on an explicit operator start,
  just as `boss run` clears a previous stop marker;
- writes `status: "running"`, PID, timestamps and logs start to the journal
  and a bounded `.boss/supervisor.log`;
- traps `INT`/`TERM` to request the same clean stop as `boss stop`.

A single supervisor process covers one project; two projects may run two
supervisors independently.

### 2. Child invocation and outcome handling

Before spawning a child, the supervisor reads `.boss/state.json`:

- If `pending_request` exists and has an `answer` (`status == "answered"`),
  run `boss resume --project <path> --json` so the recorded decision is
  consumed.
- If `pending_request` exists without an answer, do not spawn a child; enter
  `waiting_request` and poll state until answered, cancelled or stopped.
- Otherwise, if there is an active change or queued/goal-derived work, run
  `boss run --project <path> --json`.
- Otherwise remain in `idle` and poll until work appears or stop arrives.

The child command is the same runtime `boss` executable/module context (derive
its path from the running `boss` script, not a hard-coded user path). Capture
stdout to a temporary file, parse the last complete JSON object, and append
bounded stderr diagnostics to `.boss/supervisor.log`; never let child stderr
unboundedly grow supervisor output. A child result maps as follows:

| Child result | Supervisor action |
| --- | --- |
| exit 0 + outcome `stopped` | record stopped, exit 0 |
| exit 0 + outcome `operator_inspect` | record inspect, exit 0, preserve paused state |
| exit 0 + state has unanswered `pending_request` or outcome `pending_operator_request` | set `waiting_request` with request id and poll |
| exit 0 + unanswered request created by an actionable stop | same wait; no automatic answer |
| exit 0 + outcome `no_next_change`/`finished`/idle | set `idle`, reset crash retry counter, poll for new work |
| exit 0 + awaited answered request cannot be consumed / missing result | treat as child failure (backoff/retry) |
| nonzero exit, killed, or no valid JSON result | increment crash retry attempt, exponential backoff, retry until cap |
| stdout/stderr contains `run_locked` (manual boss holds lock) | do not fight for lock; treat as temporary lock wait with poll/backoff and no failure |

`inspect` is an explicit operator decision to leave the project paused; the
supervisor exits cleanly instead of spinning. A later explicit
`boss supervise` start is a new operator action. `boss stop` also stops the
supervisor; it is never confused with `inspect`.

Wait/idle polling uses a configurable interval (default 1 s, env/test
overridable) and checks `.boss/supervisor.stop`, `.boss/state.json` and the
queue/goal inputs. Waiting/idle logs one transition line, not one per poll.
When the stop marker appears, the supervisor does not spawn another child; if
a child is active it waits for the child's safe boundary (and forwards a stop
request through the existing `boss stop` path).

### 3. Automatic continuation after `boss answer`

`boss answer` keeps its existing contract: it validates and records the
decision in state, without starting a child itself. The supervisor's poll
loop is the consumer:

1. Observe `pending_request.status == "answered"` (or `.answer != null`).
2. Record that the answer was detected and launch `boss resume --project
   <path> --json` exactly once for that request id.
3. `boss resume` consumes the answer through the existing
   `operator_request_resolve_on_resume` path, including `continue`,
   `continue-extra`, `retry`, `inspect`, overrides and `resume_dispatch`.
4. If the resume pauses again, the next request is handled normally; if it
   produces a new pending request id, the old id cannot be reused.

The supervisor never invokes `boss answer`, never picks a choice, and never
runs `boss resume` for an unanswered request. A process crash between answer
detection and child launch is safe: the answer remains in state, and a
restarted supervisor sees the same `answered` request and consumes it once.

### 4. Bounded transient retries and idle work detection

Supervisor retry parameters are per-process environment overrides with safe
defaults, not new project `boss.toml` schema:

- `BOSS_SUPERVISOR_POLL_MS` (default `1000`),
- `BOSS_SUPERVISOR_RETRY_BASE_MS` (default `1000`),
- `BOSS_SUPERVISOR_RETRY_MAX_MS` (default `60000`),
- `BOSS_SUPERVISOR_MAX_RETRIES` (default `5`).

Consecutive child crash/nonzero/missing-JSON failures increment the attempt
counter and sleep `min(base * 2^(attempt-1), max)`. Any valid child result
that is not a crash resets the counter. Once attempts exceed the cap, set
supervisor `status: "failed"`, record last error and exit nonzero instead of
looping forever. `run_locked` is a temporary lock wait and does not consume
the retry cap.

Idle detection should use the runtime's own read-only helpers:
`queue_next_change`/`goal_derived_change` or active change state, with no
state mutation. If queue/goal/state has no work, do not call `boss run`
repeatedly (which would append journal lines and spawn short-lived children);
sleep until state/queue/goal changes or stop. A newly added queue item or
derived goal starts the next child automatically.

### 5. Stop/status/state contract

`boss stop`:

- If a supervisor is active, write `.boss/supervisor.stop` in addition to the
  existing run-lock/stop-request behavior.
- If a child `boss run` holds `.boss/run.lock`, preserve existing
  `stop_requested` handling; the child honors it at a safe boundary and exits
  with `stopped`; the supervisor sees the stop marker and exits without
  restarting.
- If only the supervisor is waiting for an answer or idle (no run lock),
  cancel a pending request exactly as the existing `boss stop` behavior does,
  write the stop marker, and let the supervisor poll exit.
- The supervisor exits 0 for an operator stop and clears/records the marker
  so a later explicit `boss supervise` start is clean.

Supervisor state `.boss/supervisor.json`:

```json
{
  "status": "running|waiting_request|idle|backoff|failed|stopped",
  "pid": 12345,
  "started_at": "...",
  "updated_at": "...",
  "child_pid": null,
  "child_outcome": null,
  "child_exit_code": null,
  "waiting_request_id": null,
  "retry_attempt": 0,
  "next_retry_at": null,
  "last_error": null,
  "stop_reason": null
}
```

`boss status` and `boss status --json` add a `supervisor` object plus a
readable line; a dead PID is reported as stale/not running (and may be
cleaned only by explicit status? keep status read-only). `boss supervise`
writes journal transitions: supervisor started, child outcome, waiting for
request, answer detected/auto-resume, idle, retry scheduled/failed, stopped,
inspect. Journal lines are one per transition, not per poll.

### 6. Worker tab reuse and startup resilience

Worker records gain a canonical runner `config_fingerprint` derived from the
current `runner` JSON fields that affect the native process (`kind`, `model`,
`effort`, `variant`, `agent`, `profile`, `permission_mode`, `settings`,
`args`, `env`, and any other runner launch fields excluding purely prompt
fields if safe; use canonical sorted JSON + existing `sha1_hex`). Include the
fingerprint in new worker records; records from older state without one are
treated as configuration-unknown and restarted once.

`ensure_role_worker` reuses a live tab only when runner name, kind and
fingerprint match; otherwise it closes the old tab and starts a fresh one,
updating the role record and `.worker` pointer through the existing
role-scoped helpers. This prevents an old effort/model tab from being reused
and failing model verification after `boss.toml` changes.

`start_worker_tab` (or a wrapper around the attempt) retries the complete tab
create/start/readiness sequence on `agent_pane_busy`, `agent_not_ready` and
readiness timeouts, closing the failed tab before each retry. Defaults:
`BOSS_WORKER_START_RETRIES=2` (up to 3 attempts), backoff
`BOSS_WORKER_START_RETRY_MS=1000`; a final failure still reports
`agent_not_ready` with the last Herdr error/pane tail and sends no prompt, so
the existing `prompt_failed`/operator-request path handles it once. Existing
`agent_pane_busy` retry semantics remain compatible.

### 7. Dispatch boundary and docs

`boss dispatch` remains a one-shot manual command and does not start or
pretend to start a supervisor. Its JSON adds `"manual": true` and
`"supervised": false` (plus a short hint) and `boss --help`, README and
`boss/SKILL.md` name `boss supervise` as the persistent foreground entry
point. `boss dispatch` still does not run tests, commit, review or archive by
itself; operators needing unattended progress use `boss run`/`boss supervise`.

Add `supervise` to `commands/commands.tsv` and regenerate the Claude/OpenCode
command wrappers. `install.sh` already installs runtime `boss-*.sh` modules;
ensure `boss-supervisor.sh` is included in its explicit file list if needed,
and regenerate `runtime/MANIFEST.sha256`. Bump `BOSS_VERSION` from the
current release (after `boss-operator-requests` lands) to the next minor
version and record the release in `CHANGELOG.md`.

### 8. Compatibility and dependency on operator requests

This change builds on `boss-operator-requests` (`pending_request`, `answer`,
`budget_overrides`, `resume_dispatch`, `boss resume` consumption) and
`boss-loop-resilience` (`[limits]`, session settlement). It assumes those are
merged/installed before or together with this change; tests should exercise
the combined runtime. If `pending_request` is absent in an existing paused
state, the supervisor behaves like a child crash/retry cap path rather than
inventing a request or hot-looping.

## Risks / Trade-offs

- **Foreground process dies on terminal close/reboot** -> The operator runs
  it once in a persistent Herdr tab; systemd/autostart is explicitly deferred
  to a later change.
- **Polling interval delays answer continuation** -> Default 1 s polling is
  simple and dependency-free; configurable for tests and operators.
- **State/child race around stop or answer** -> Read/validate state under
  the existing state lock helpers; the supervisor checks stop before spawning,
  and `boss stop` writes the persistent marker before/while stopping the
  child; tests cover stop during waiting, child run, and idle.
- **Retry storms after a programming/config error** -> Bounded exponential
  backoff, retry cap and failed supervisor status; no child spawning while
  waiting for a request or idle.
- **Worker restart loses harness conversation continuity** -> A changed
  model/effort/args requires a new native process; unchanged configs still
  reuse the tab. The existing role-scoped session/model verification remains
  the contract.
- **Startup retry adds latency on a genuinely broken harness** -> Bounded
  attempts with cleanup and short backoff; final error preserves the last
  observable cause and prompt is never sent to an unready pane.
- **Manual `boss run` running concurrently** -> Child `run_locked` is treated
  as temporary lock wait/retry, never as parallel execution; one project run
  lock remains authoritative.

## Migration Plan

1. Implement supervisor state/lock/command and `boss stop`/`boss status`
   integration with unit/integration tests in `tests/run.sh`.
2. Implement child invocation, answer wake, idle watch, crash retry/backoff
   and stop handling with stub fixtures that exercise child outcomes and state
   files.
3. Implement runner-config fingerprint reuse and worker-start retry with stub
   Herdr fixtures for stale config and readiness timeout/all-failed cases.
4. Add `supervise` command wrapper/docs/skill/changelog/version/manifest and
   dispatch boundary output.
5. Run `bash -n`, `shellcheck -S warning`, `git diff --check`,
   `./scripts/runtime-manifest.sh --verify`, `./scripts/gen-commands.sh --check`,
   `openspec validate --all --strict`, and the full `./tests/run.sh`
   synchronously.
6. Install the runtime only after review/merge; no live project config edit is
   part of this change.
