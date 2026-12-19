# Design

## Context

See `proposal.md` - Why. The observed failure sequence was:

1. `save-the-fuel-plan-in-the-account` had an OpenCode apply worker whose
   `.workers.apply.session_id` was `null` and whose `session_source` was unset.
   Herdr reports the OpenCode tab as `agent_status: idle` even while
   `opencode mini` is working.
2. `worker_opencode_session_id` therefore returned empty and
   `wait_worker_settle` used `herdr agent wait --until idle`, which returned
   immediately. The boss started the full test gate seconds after sending a
   review-fix prompt while the apply worker was still editing files, and
   recorded `owned_paths: []` before those edits landed.
3. The raced gates failed, consumed the cumulative `apply_fix_rounds` (3) and
   later caused an immediate `tests_failed` pause at the first real failing
   gate of a new cycle. The empty ownership snapshot caused `dirty_workspace`
   on resume.
4. At review round 5 the runtime paused with `review_findings` before sending
   the findings to the apply worker. Resuming re-reviewed the same SHA as round
   6, and with the default cap would have paused again immediately.
5. `send_prompt`'s OpenCode branch rejected Herdr's `agent_prompt_stalled`
   immediately, although the same prompt had often arrived and started a turn.
6. `verify_worker_model` updated `.worker` regardless of whether `.worker`
   pointed at the role being verified; after review creation, apply
   verification overwrote the review worker's model and later session updates
   targeted the wrong worker record.

`boss.toml` has no round-budget configuration; the only workaround was to
launch `boss run` with `BOSS_MAX_REVIEW_ROUNDS` and
`BOSS_MAX_APPLY_FIX_ROUNDS` environment variables.

## Goals / Non-Goals

**Goals:**

- Never advance an OpenCode worker turn to the next prompt or test gate until
  the turn's OpenCode session timing record has settled.
- Record and backfill the OpenCode session id so model verification and status
  have the real session id.
- Make prompt delivery tolerate OpenCode's idle Herdr status without masking a
  genuinely lost prompt.
- Make test-fix and review budgets window-based, configurable in `boss.toml`,
  and resumable without re-reviewing the same SHA or immediately re-pausing.
- Preserve hard stops for genuinely repeated failures and report them clearly.
- Keep the existing stub-based tests runnable without a real OpenCode server.

**Non-Goals:**

- No changes to komcierge source, tests, config or git state.
- No removal of the review/test hard stops or making the loop infinite without
  operator control.
- No change to the project test command, timeout or suite-lock policy.
- No new runner kind or transport; native Herdr tabs remain the only workers.
- No automatic editing of a live `boss.toml`.

## Decisions

### 1. OpenCode session resolution is a worker invariant, not a start-time race

`start_worker_tab` snapshots `opencode session list --format json` before the
tab and compares it after start, but currently retries only five times at 0.1 s
and never retries on reuse. Replace that with a bounded resolver that can run:

- right after starting the tab (longer, still bounded polling),
- when `ensure_role_worker` reuses an existing OpenCode worker whose session id
  is missing,
- after a prompt is accepted (the session may only appear in the list once the
  turn starts).

The resolver matches a session for the worker's cwd created or updated at/after
the worker start/prompt start, persists `session_id` and
`session_source = "opencode"` in `.workers.<role>`, and keeps `null` only when
the OpenCode CLI/server is genuinely unavailable (stub/test environments).
Alternative considered: keep relying on Herdr `agent_session`; Herdr does not
expose one for OpenCode mini in the observed version.

### 2. Settlement waits on OpenCode timing, with no idle fallback for real OpenCode

`wait_worker_settle` for `kind = opencode` SHALL require the OpenCode API
timing record (`busy >= prompt_start_ms` and `idle >= busy`) whenever a session
id is known or resolvable. For a real OpenCode runtime, an empty session id or
unreadable session record SHALL NOT fall back to Herdr's immediate `idle`
result; the runtime pauses with a named failure
(`worker_settle_unavailable` or the existing `prompt_failed` path) and keeps
state inspectable. The Herdr fallback remains only for stubs where no OpenCode
API/session exists.

To avoid a stale successful read on a fast turn, pass the prompt start time
into the settle wait rather than only subtracting a fixed 5 s from now, and
require either `busy >= prompt_start` or a new idle timestamp after the prompt.
Polling remains on the API detail call; `opencode session list` is not called
on every poll.

### 3. Ownership is finalized after the true settle

`state_begin_worker_turn` stays before the prompt. `state_finish_worker_turn`
runs only after `wait_worker_settle` returns (including failed settle/prompt
paths), so files edited during the turn are recorded in `owned_paths` and
`owned_fingerprints`. A prompt that fails after baseline creation still calls
finish before pausing. This is the contract that makes a later `boss resume`
pass the dirty guard instead of reporting `dirty_workspace`.

### 4. OpenCode prompt-stalled is a delivery hint, not immediate failure

The OpenCode branch of `send_prompt` submits without `--wait` and currently
returns `prompt_failed` on any non-zero Herdr result. Extend it to share the
generic grace logic when the error is `agent_prompt_stalled` or `timeout`:
watch up to `BOSS_AGENT_PROMPT_GRACE_MS` for the delivery tag in the visible
pane or for the worker's OpenCode session timing/turn to advance. Treat the
prompt as accepted only when one of those confirms arrival; otherwise call
`prompt_error_json` and return 1 so the caller finishes ownership and pauses
with `prompt_failed`. Never resend the prompt during this grace check.

### 5. Worker state updates are scoped by role

`verify_worker_model` already receives `$role`; update
`.workers[$role]` and update the legacy `.worker` pointer only when it points to
that role (or set `.worker` to the role's worker record on reuse). Session id
backfills follow the same rule. `ensure_role_worker` on reuse updates the
role's stored worker metadata and sets `.worker` to that role rather than
leaving it on whichever worker was created last.

### 6. Budgets are window-based and configurable

Add optional `[limits]` to the project config validator:

- `max_apply_fix_rounds` positive integer default 3,
- `max_review_rounds` positive integer default 5.

Environment variables `BOSS_MAX_APPLY_FIX_ROUNDS` and
`BOSS_MAX_REVIEW_ROUNDS` continue to override the resolved project values for
one process. Unknown keys, non-tables and invalid integers fail with a named
`invalid_limits_config` error. Resolved defaults are surfaced like `[quota]`
in config output/doctor/status; `boss init` may include commented defaults.
No live `boss.toml` is rewritten.

State semantics:

- `apply_fix_rounds` counts consecutive failed test-fix attempts in the current
  budget window. Reset it to 0 after a green gate and after commit/new
  change/archive/dispatch. The limit check remains before dispatching the next
  fix, so reaching the limit after N failed fix attempts pauses with
  `tests_failed` and preserves the test result.
- Review rounds count reviews of distinct committed SHAs in the current budget
  window. Keep a monotonically increasing `last_review.round` for reporting if
  useful, but compare the window's distinct-commit count (or reviewed SHA set
  reset per window) against `max_review_rounds`. Repeating a review for the same
  SHA does not consume another round.
- Store pending findings/failure in state (`last_result` already carries them;
  add an explicit pending action flag or reuse `last_result.status` plus the
  current SHA) so a paused `review_findings` at the limit can resume directly.
- A budget window starts at change start or when an explicit operator resume
  clears a budget pause. On resume from `review_findings`, skip the reviewer,
  send the stored findings to the apply worker, and continue to test/commit/
  review with a fresh window. On resume from `tests_failed`, skip re-running
  the gate first and send the stored failure to the apply worker with a fresh
  test-fix window. Crash/restart recovery while not paused resumes normally
  without granting a new window. Journal the reset and the new effective limits.
- Genuine hard stops stay: if a fresh window reaches the limit again, pause
  again with the same status.

Alternative considered: reset budgets on every `boss resume`; rejected because
it also resets crash recovery and makes the limit meaningless. Scoping reset to
an explicit resume from a budget stop keeps ordinary crash recovery and still
lets an operator nudge a paused loop.

### 7. Reporting and compatibility

Journal lines, `boss status` and `boss run --json` report effective limits and
current window counters (`apply_fix_rounds`, review window rounds). Existing
states without the new fields default to zero counts and read still. Existing
environment variables remain supported and documented as process overrides.
Version and manifest follow the repository convention (`BOSS_VERSION` bump,
`runtime/MANIFEST.sha256` regenerated during implementation).

## Risks / Trade-offs

- **`opencode session list` can be slow or return many sessions.** -> Bound the
  resolver with `run_with_deadline`, match by cwd and worker start/prompt time,
  and call the list only for resolution/backfill, not on every poll.
- **A quick OpenCode turn may finish before the first timing poll.** -> Pass
  the prompt start timestamp into settle and accept a turn whose busy/idle
  timestamps advanced after that point, not merely an old idle record.
- **Existing tests use Herdr/OpenCode stubs without an API.** -> Keep a stub
  fallback only when the OpenCode session list/API is unavailable, and add
  explicit stubs for the real path (session list appears late, session busy
  then idle, stalled prompt with delivery tag, unresolved session pause).
- **Explicit resume grants a new budget window.** -> This is deliberate and
  recorded in the journal; repeated windows still hard-stop at the configured
  limit, and komet/config visibility shows the counters.
- **Monotonic `last_review.round` vs window count can confuse reports.** ->
  Report both the total round label and the current window count/limit in
  status/journal; tests assert the distinction.
- **komcierge still has an application/test problem in its own change.** ->
  This change fixes the boss stopping behavior; komcierge's failing test and
  app code remain the komcierge apply worker's work after the runtime is fixed.

## Migration Plan

1. Implement session resolution/backfill, settlement, prompt-grace and
   role-scoped state updates with stub regression tests.
2. Add `[limits]` parsing/validation/resolution and window/budget semantics
   with regression tests for reset, distinct SHA counting and resume paths.
3. Update journal/status/run JSON, README, CHANGELOG, `boss/SKILL.md`, bump
   `BOSS_VERSION` and regenerate `runtime/MANIFEST.sha256`.
4. Run the repository checks per convention (`bash -n`, `shellcheck`,
   `./scripts/runtime-manifest.sh --verify`, `openspec validate --all --strict`,
   `./tests/run.sh`) during implementation; no live komcierge `boss.toml` edit
   or boss restart is part of this change.
5. Operator follow-up after install: optionally add `[limits]` to komcierge's
   `boss.toml` if a larger budget window is desired, then resume komcierge.
