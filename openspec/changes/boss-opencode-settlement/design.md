# Design

## Context

`wait_opencode_settle` currently accepts a turn as settled when `time.busy >= prompt_start` and `time.idle >= time.busy`. In OpenCode 2.6.1 these fields track execution boundaries, not the whole deliverable turn. OpenCode also treats a prompt sent while the session is busy as steering into the same turn, so no new execution-started timestamp appears.

The Komcierge incident exposed both failure modes: a worker-run full suite outlived the execution's idle transition, and a later fix prompt was sent into a busy execution so the busy timestamp could never reach the required prompt start. The project also disabled the shared suite lock, allowing the worker's full suite and Boss's gate to run concurrently against the same fixed test container.

## Goals / Non-Goals

**Goals:**

- Settle OpenCode turns from observable delivery and completion evidence, not from a prompt-start timestamp comparison.
- Never advance to a test gate or next prompt while the session is active or owns a running background job.
- Keep the runtime authoritative for the configured acceptance suite and remove duplicate full-suite work from worker prompts.
- Preserve the existing explicit failure paths and operator-visible diagnostics when settlement evidence cannot be read.

**Non-Goals:**

- No automatic editing of `boss.toml` or of a project's `suite_lock` setting.
- No new runner kind, transport or persistent state schema.
- No change to the runtime test gate's positive-count, timeout or suite-lock semantics.
- No change to komcierge source, tests, configuration or git state.

## Decisions

### 1. Settlement is a delivered prompt plus a post-delivery idle boundary

Before prompting, Boss checks that the OpenCode session is idle and has no running background job. After sending the prompt, Boss detects the prompt's existing delivery tag in the session history, then waits for all of:

- an idle marker created after that delivery,
- the session absent from `/api/session/active`,
- no running background job owned by the session,
- two consecutive polls confirming the same settled state, to close read races.

The `busy >= prompt_start` condition is removed. A prompt that was steered into an already busy turn can therefore settle on the later post-delivery idle marker, while a stale idle marker from before delivery cannot settle a new prompt.

Alternatives considered:

- **Keep timestamp comparison with a grace window.** Rejected: a background job can end long after any plausible grace window, and a steered prompt never produces the required busy timestamp.
- **Use only `herdr agent wait`.** Rejected: OpenCode mini reports Herdr idle while working, which was the original reason for the OpenCode-specific path.

### 2. Background jobs keep a turn open

A session-owned running background job makes settlement false even when `time.idle >= time.busy`. When such a job exists, Boss keeps waiting for the job to finish and for the resulting execution to reach its own idle boundary, within the existing settle timeout. If the job or session never settles, Boss pauses through the existing worker-settle timeout path instead of advancing.

The runtime reads running jobs from the OpenCode job query for the session. If a real OpenCode runtime cannot expose readable completion evidence, Boss fails with a named settle failure rather than falling back to timestamps or Herdr idle. The Herdr fallback remains only for stubs without an OpenCode server.

### 3. Runtime owns the acceptance suite

Apply, test-fix and review-fix prompts stop embedding the full configured test command through `boss run-locked`. They may mention focused diagnostics for the changed area, but the runtime's own test gate is the only acceptance run. This matches the queue design principle that the runtime owns the acceptance suite and keeps the worker turn short enough for reliable settlement.

The project's `suite_lock` setting stays operator-owned. The runtime does not rewrite it, but it no longer creates a duplicate full-suite run that would collide when the lock is disabled. Projects that want serialized worker diagnostics can still enable the lock.

Alternatives considered:

- **Keep the full worker suite and require `suite_lock = true`.** Rejected: it duplicates the same full suite twice per change, lengthens every worker turn, and couples settlement reliability to an operator setting.

### 4. Tests model the real OpenCode evidence

The OpenCode API stubs gain configurable active-session, background-job and session-event fixtures, covering:

- a background job that outlives execution idle,
- a prompt delivered into a busy session with an older busy timestamp and a later idle marker,
- a stale idle marker from before prompt delivery,
- a clean prompt followed by active work, idle marker and no jobs.

Existing tests that only drive `time.busy`/`time.idle` remain supported through the stub path, while real-runtime settlement tests use the new evidence.

## Risks / Trade-offs

- **Experimental OpenCode job endpoint changes** → Probe the response shape and fail closed with a named settle failure when a real runtime cannot provide readable evidence.
- **Legitimate long-running worker job** → Keep the existing settle timeout and operator request path; status/journal name the unsettled evidence so the operator can inspect it.
- **Removing the full suite from worker prompts changes worker behavior** → Keep focused diagnostics permitted and update the autonomous-loop spec, README and generated runtime manifest together.
- **Polling multiple endpoints increases API load** → Poll with the existing settle interval and short deadlines; stop as soon as settled or failed.
- **Stale state from earlier runs has no event cursor** → Resolve the idle marker relative to the current prompt's delivery time/nonce rather than an assumed starting sequence.

## Migration Plan

1. Update settlement helpers and prompt composition in the runtime, keeping the existing state format and error outcomes.
2. Update OpenCode API stubs and add the four regression scenarios; run the full regression suite, shell checks, manifest verification and strict OpenSpec validation.
3. Update README and generated runtime metadata. Roll back by reverting the runtime version; no persisted state migration is required.

## Open Questions

- A lingering background job can reuse `worker_settle_timeout`; a dedicated outcome or request reason can be decided during implementation without changing the settlement contract.
