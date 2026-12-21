# Proposal

## Why

In Komcierge, Boss declared an OpenCode apply turn settled while the worker's own full test suite was still running. It then sent a fix prompt into a busy OpenCode execution and waited until the two-hour settle timeout because the execution's `busy` timestamp never advanced past the prompt start. The concurrent worker suite and Boss test gate also collided on the fixed test container because the project had `suite_lock = false`.

## What Changes

- Replace the OpenCode settle check `busy >= prompt_start && idle >= busy` with turn-based evidence: a delivered prompt, a subsequent idle marker, no active execution, and no running background jobs for the session.
- Prevent sending a new Boss prompt into an already busy OpenCode execution; wait for a clean idle boundary or fail explicitly instead of steering into the old turn.
- Treat running OpenCode background jobs as not settled even when the execution's `time.idle` is already current. Wait for a subsequent idle boundary or report a clear timeout.
- Make the runtime own the acceptance suite: apply, test-fix and review-fix prompts stop requiring the worker to run the full configured suite, while focused diagnostics remain allowed. The project's `suite_lock` setting stays operator-owned and is not rewritten.
- Add regression coverage for a background job outliving an execution, a prompt steered into a busy session, a stale idle marker before prompt delivery, and a clean prompt-then-idle turn.

## Capabilities

### New Capabilities

### Modified Capabilities

- `boss-autonomous-loop`: OpenCode worker settlement uses delivered-prompt and idle/job evidence instead of raw session timestamps; acceptance test ownership stays with the runtime and worker prompts no longer require the full suite.

## Impact

- Boss runtime prompt composition and OpenCode session polling in `runtime/bin/boss-lib.sh`.
- Apply, test-fix, review-fix and run flow tests in `tests/run.sh`.
- OpenCode session API usage (`/api/session/:id`, `/api/session/active`, `/api/session/:id/message`, `/api/experimental/job`).
- Project documentation and generated runtime manifest.
- Project-local `boss.toml` files remain untouched; Komcierge's `suite_lock = false` is an independent operator setting that this change does not rewrite.
