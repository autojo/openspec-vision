# Design

## Context

See `proposal.md` - Why. The runtime is a single serial CLI loop: `boss run`
drives one active change until it archives or pauses, persists everything in
`.boss/state.json` and `.boss/journal.md`, and releases the project run lock
when it settles. `boss status`, `boss stop`, `boss resume`, `boss request`
style reads and answers are separate CLI invocations, often started from the
operator's agent session in a Herdr tab; there is no daemon, no inbox or
question service, and no reliable way to type into a Herdr pane.

The pending `boss-loop-resilience` change already stores `pending_fix` for
budget pauses (`tests_failed`, `review_findings`), makes `[limits]` the
project base (`max_apply_fix_rounds` default 3, `max_review_rounds` default 5,
environment overrides per process), and lets an explicit `boss resume` start a
fresh window and dispatch the stored fix directly. This change builds on that
state model instead of replacing it.

## Goals / Non-Goals

**Goals:**

- Make every operator-actionable pause produce one durable, visible request
  with stop-specific choices instead of a silent pause.
- Let the operator choose per occurrence: fresh configured window, extra
  rounds for the current window, retry after fixing a cause, or inspect and
  stop, without editing `boss.toml`.
- Keep answer validation, idempotency, crash/restart persistence and safe
  consumption through `boss resume` and `boss stop`.
- Keep normal autonomous work, quota waits, serialization, one active change,
  project-local gitignored config and suite-lock policy untouched.

**Non-Goals:**

- No daemon, no background watcher, no external chat/webhook integration and
  no new Herdr tab or agent-based question session.
- No `boss.toml` schema change and no automatic edit of any live `boss.toml`
  or environment variable.
- No request for `waiting_quota`, operator `stopped`, `no_next_change` or
  normal phase transitions.
- No change to the test command, timeout, suite lock, model verification or
  review protocol.
- No default `boss run` approval gate for normal changes.

## Decisions

### 1. A pending request is state plus CLI, not a blocking wait

When a pause is actionable, the runtime writes a `pending_request` object into
`.boss/state.json`, appends a journal entry, emits the request in `boss run`
JSON (and a readable notice on stderr) and exposes it through `boss status`
and `boss request`. `boss run` still returns paused with the stop's existing
`outcome` (`tests_failed`, `review_findings`, `dirty_workspace`, ...), now with
`pending_request` populated.

The request is answered out of band with `boss answer <id> <choice>
[--extra-rounds <n>]`, which only validates and records the answer in state,
and is consumed by the next explicit `boss resume`. A plain `boss run` while a
request is pending returns paused with outcome `pending_operator_request` and
does not touch counters, pending fix, gates or workers.

*Alternative rejected:* blocking `boss run` inside the request until an answer
arrives. It has no reliable interactive channel, holds the project run lock
indefinitely, breaks non-interactive automation and changes existing
`boss run`/`resume` semantics. Quota waiting is different: its reset time is
known and needs no human decision. The skill and CLI surfaces are the existing
notification channel; the operator sees the request in the agent session,
`boss status`, `boss request`, the journal and the run output.

### 2. One request shape with tailored choices

State `.pending_request` holds:

```json
{
  "id": "req-<seq>-<epoch>",
  "status": "pending",
  "kind": "tests_failed",
  "change": "save-the-fuel-plan-in-the-account",
  "phase": "test",
  "reason": "test-fix budget window exhausted",
  "created_at": "...",
  "choices": [
    {"id": "continue", "label": "...", "description": "..."},
    {"id": "continue-extra", "label": "...", "description": "...", "requires_extra_rounds": true},
    {"id": "inspect", "label": "...", "description": "..."}
  ],
  "context": {"budget_kind": "test_fix", "counter": 3, "configured_limit": 3, "effective_limit": 3, "extra_rounds": 0, "pending_fix_kind": "tests_failed"},
  "answer": null
}
```

After `boss answer`, `status` becomes `answered` and `answer` records
`{choice, extra_rounds?, source: "answer", answered_at}`. The request id comes
from a persisted monotonic `request_seq` plus a timestamp so ids are never
reused across restarts and a stale answer cannot match a later request. A
single `pending_request` is kept; `last_request` retains the last consumed or
cancelled decision for inspection, while the journal keeps the history.

Actionable kinds are the pauses emitted by `boss run`: `tests_failed`,
`review_findings`, `prompt_failed`, `worker_settle_unavailable`,
`worker_settle_timeout`, `model_mismatch`, `dirty_workspace`, `snapshot_error`,
`archive_failed`, `artifacts_missing` and `review_unverifiable`.

- Budget kinds (`tests_failed`, `review_findings`) offer `continue`,
  `continue-extra` (requires positive `--extra-rounds`) and `inspect`.
  Context carries counter, configured limit, current effective limit, active
  extra and the pending fix kind; for review it also carries the reviewed SHA.
- Other actionable kinds offer `retry` and `inspect`. `context` carries the
  relevant subset of `last_result` (dirty paths, mismatch model/message, worker
  failure/phase, archive error, missing artifact flags, review verdict) and a
  stop-specific description explains what must be fixed before `retry`.
- `reason` is the human reason recorded at pause; `change` and `phase` bind
  the request to the occurrence.

### 3. Answer validation and idempotency

`boss answer` acquires no project run lock; it validates against the current
`pending_request` and writes through the existing atomic `state_update` helper
(plain reads of state by `boss status`/`boss request` stay read-only).

- Missing/already-consumed id -> `request_not_found`; no pending request ->
  `no_pending_request`.
- Choice not in the request's choice list, or `--extra-rounds` supplied for a
  choice that does not take it -> `invalid_request_choice`.
- `continue-extra` without `--extra-rounds` or with a non-integer, zero or
  negative value -> `invalid_extra_rounds`.
- Same answer repeated for an already answered request returns success with
  `already_answered: true` and does not change the stored answer; a different
  choice or extra value fails with `request_already_answered`.
- Every rejection leaves state byte-for-byte unchanged (no partial update).

The answer records the decision only. It never starts a run, never edits
`boss.toml`, never changes `[limits]` and never calls `boss resume`. The skill
is explicitly forbidden from answering for the operator.

### 4. Per-occurrence budget override lives in state and expires with the window

Base limits remain `config_limits_json`: project `[limits]` with the existing
environment overrides, unchanged. State adds `budget_overrides` keyed by
budget kind:

```json
{"tests_failed": {"extra_rounds": 2, "base_limit": 3, "effective_limit": 5, "request_id": "req-...", "updated_at": "..."}}
```

Effective limit for a kind is `base_limit + extra_rounds` when an override is
active, otherwise the base limit. The loop uses the effective values in its
pause checks and journal text.

- `continue`: reset the relevant window (`apply_fix_rounds = 0` or
  `review_window_shas = []`), delete any override for that kind, copy the
  stored `pending_fix` into `resume_dispatch`, clear the request and continue.
  Effective limit equals the configured base.
- `continue-extra N`: do **not** reset the window counter/reviewed SHAs. Keep
  the reached limit as the base for this occurrence and set the override's
  effective limit to `reached_effective_limit + N` (accumulating `extra_rounds`
  if the same window was extended earlier), bind it to the answering request
  id, copy the stored `pending_fix` into `resume_dispatch`, clear the request
  and continue. The window has `N` further rounds before it pauses again.
- `inspect`: clear the request (and the override for that kind), record the
  decision, leave the loop paused with outcome `operator_inspect` and start no
  work.
- `retry`: clear the request, record the decision and resume the existing
  paused phase unchanged.

Override expiry: a test-fix override is cleared when the test-fix window ends
(green test gate, commit, new change, archive, fresh `continue`, `inspect` or
cancelled stop); a review override is cleared when the review window ends
(clean review, archive, new change, fresh `continue`, `inspect` or cancelled
stop). When a window reaches its (possibly extended) limit again, the new
request shows the configured base and the current effective limit; answering
`continue` resets to base and answering `continue-extra` adds to the reached
effective limit for that same window. New changes always start with no
override and base limits.

*Alternative rejected:* writing `max_apply_fix_rounds` or `max_review_rounds`
in `boss.toml` or exporting env vars from `boss answer`. That permanently
inflates the configured limit, hides future long changes and violates the
operator-owned, gitignored config contract. *Alternative rejected:* resetting
the counter and using an absolute limit for `continue-extra`; that silently
gives more than the requested extra rounds and makes `N` ambiguous. Keeping
the counter and adding exactly `N` rounds is the least surprising meaning of
"extra for this window".

### 5. Resume, plain run and stop lifecycle

- **Plain `boss run`** (`BOSS_EXPLICIT_RESUME` unset): after acquiring the run
  lock and reading state, if `pending_request` exists (answered or not), do no
  work at all - no ownership/dirty mutation, no gate, no worker, no counter
  reset, no pause clearing - and return the normal paused JSON with status
  `paused`, the stored state, `pending_request` and outcome
  `pending_operator_request`. If no request exists, behaviour is unchanged.
- **Explicit `boss resume`**: before the dirty guard, resolve a pending
  request. If unanswered, record the default decision with source `resume`
  (`continue` for budget kinds, `retry` otherwise) so the old one-command
  resume contract keeps working. If the answered/recorded choice is `inspect`,
  consume it, leave the loop paused and return outcome `operator_inspect`. For
  `retry`, consume and clear the request, then continue into the normal resume
  path (including the dirty guard, which may create a new request if the
  workspace is still dirty). For `continue`/`continue-extra`, apply the window
  state and `resume_dispatch` atomically with clearing the request, then
  continue the loop so the stored failure/findings go directly to the apply
  worker without re-running the gate or reviewing the same commit. If a dirty
  guard then pauses again, that is a new actionable stop with a new request id.
- **`boss stop`**: while a run holds the lock, `stop_requested` is honoured at
  the next safe boundary and suppresses request creation for that stop; while
  paused (no run lock), it cancels a pending request (`pending_request` moved
  to `last_request` with resolution `stop_cancelled`, journal entry), leaves
  `pending_fix` and active state intact, and starts nothing. A later explicit
  `boss resume` still sees the preserved budget pause and starts a fresh
  window as before.
- **Crash/restart**: the request lives in `.boss/state.json`; status and
  `boss request` show it unchanged after restart, plain `boss run` still
  returns `pending_operator_request`, and `boss resume` consumes it once. The
  state update that clears the request also records any override and
  `resume_dispatch`, so a crash after consumption resumes the same window
  without creating a duplicate request or losing the extra budget.

### 6. Visibility and commands

- `boss request [--project <path>] [--json]`: read-only view of the pending
  request (or `{pending_request: null}`); text mode prints id, kind, change,
  phase, reason, choices and exact commands.
- `boss answer <id> <choice> [--extra-rounds <n>] [--project <path>] [--json]`:
  validates and records; output includes the updated request, choice, source
  and `already_answered`. Added to `boss --help`, README and skill docs.
- `boss status`: adds `pending_request` (and `effective_limits`/
  `budget_overrides`) to JSON and prints a clear operator-request block with
  choices, active budget override and answer/resume command.
- `boss run --json` and `boss status --json`: keep `limits` as the configured
  base, add `effective_limits`, `budget_overrides` and `pending_request`;
  `budgets.max_apply_fix_rounds`/`max_review_rounds` report effective values so
  counters compare against what the loop actually enforces.
- Journal: one line when a request is created (id, kind, change, phase,
  reason, choices, answer command), one when answered, one when consumed,
  cancelled or stopped, and one when a per-occurrence override is set, applied
  or cleared (base, extra, effective, request id).
- Implementation can add a small `boss-request.sh` sourced module for the
  `request`/`answer` verbs and shared request helpers, or place them in the
  existing `boss-status.sh`/`boss-run.sh` split; the public contract is the CLI
  and state shape above. No new runtime dependency, external integration or
  config key is introduced.

## Risks / Trade-offs

- **A stale answer could target a newer request.** -> Request ids include a
  monotonic persisted sequence and `boss answer` only accepts the exact
  current `pending_request.id`; consumed ids in `last_request` fail with
  `request_not_found`.
- **Concurrent answer and status/run access.** -> Answer and consumption use
  the existing atomic `state_update` lock; status/request are read-only;
  resume/run still hold the project run lock.
- **A crash between recording and consuming an answer.** -> The answer stays
  in `pending_request`; the next explicit resume consumes it once. The state
  that clears the request is written together with the override and
  `resume_dispatch`.
- **Per-occurrence extra looks like a hidden limit increase.** -> Status,
  journal and run JSON always print configured base, extra and effective limits
  with the request id; overrides expire with the window and new changes/stop
  reset them; `boss.toml` is never edited.
- **Plain `boss run` no longer re-runs a gate while a request is pending.** ->
  This is intentional: re-running would burn rounds or re-pause silently. The
  pending request blocks work until `boss answer`/`boss resume`; the existing
  budget regression that expected a re-gated run is updated to the new
  contract.
- **The operator is not watching the terminal.** -> The request remains
  durable in state/journal and appears in `boss status`/`boss request`; the
  boss skill surfaces it in the agent session. The loop stays safely paused
  until answered, never auto-answered.
- **Asking for every actionable stop could be noisy.** -> Only hard stops
  create requests; normal explore/apply/test/review/commit/archive, quota
  waiting and intentional stop remain autonomous, and one request is reused
  until resolved.

## Migration Plan

1. Add the request/answer state model, request helper, CLI verbs and
   status/run/journal/effective-limit reporting on top of the existing
   `pending_fix`/`resume_dispatch` fields; states without the new fields map to
   `pending_request: null`, no overrides and base limits.
2. Create requests at every actionable pause site and wire plain-run blocking,
   explicit-resume consumption, inspect/retry/continue paths, extra-budget
   expiry and stop cancellation.
3. Add regression coverage in `tests/run.sh` for all covered stops, choice
   validation/idempotency/stale ids, fresh vs extra budgets, `boss.toml`
   immutability, expiry, plain-run blocking, resume defaults, inspect, stop,
   restart persistence and skill rules.
4. Update `boss/SKILL.md`, `README.md`, `CHANGELOG.md`, bump `BOSS_VERSION`
   and regenerate `runtime/MANIFEST.sha256` per repository convention; run
   `bash -n`, `shellcheck`, manifest/generator checks,
   `openspec validate --all --strict` and the synchronous test suite.
5. No live project config migration: existing paused budget states still
   resume as before. Operators may restore a previously raised `[limits]` value
   after the runtime with per-occurrence extra budget is installed, but that
   is a separate operator decision and not part of this change.
