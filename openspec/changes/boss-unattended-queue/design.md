# Design

## Context

The project already has a serial loop in `boss-run.sh`, a foreground supervisor in `boss-supervisor.sh`, and project-local state under `.boss/`. The supervisor buffers each child's output until it exits. In the lock contention path it launches a child before finding `run_locked`, and writes generic child failure lines before classifying the wait. The test gate in `boss-lib.sh` allocates its log after acquiring the shared suite lock and returns its result after the suite exits. The loop publishes that result in `last_test`.

The Komcierge incident exposed the difference between supervisor exit and test settlement. The supervisor reported stop at 09:53:35, while the suite that started at 09:45:58 produced a green summary at 10:02:54. During that interval the replacement logged 345 project-lock refusals. The observable overlap is established. The exact process that retained the lock was unavailable from the logs. The next run also waited on the suite lock held by another project before its test started at 10:12:34.

The Codex nudge guard is now archived in the repository. The Komcierge run used the earlier installed runtime. The loop still has a separate replay issue. `review_worker_turn` persists a verdict before the post-turn quota gate, and `cmd_run` re-enters the review phase after quota resets. The new flow needs to carry the already settled verdict across that boundary.

## Goals / Non-Goals

**Goals**

- Represent ownership, active operation and final outcome independently. A chat, tab or lock record alone cannot prove progress or completion.
- Reuse serial checkout ownership, suite locking, native worker verification and the existing answer interface.
- Keep state for existing projects readable, including when a previous run ended with a stale supervisor record.

**Scope boundaries**

- Per-project queue supervision is the scope of this change. Machine-wide queue discovery, login services and restart across reboot as a service are separate design decisions.
- The runtime owns the acceptance suite. Apply workers can run focused diagnostics using the existing lock-aware commands within their native environments.

## Decisions

### Start through the queue command

Add `boss queue run [--project <path>] [--json]` to the existing queue CLI and make it the Boss skill's documented action for the natural-language request. Resolve the canonical project and inspect project and supervisor ownership. If work is already running, return its actual owner, mode and state. A legacy foreground run or continuous supervisor keeps its current mode until it ends.

Start queue supervision using the existing orchestration in a detached process with project-local output and an explicit `queue` mode. Reuse the installed Bash runtime and Python dependency for launch isolation and argument-safe process creation. Keep one readiness identity per start attempt and let the existing supervisor lock arbitrate concurrent starts. A losing request reads the winner's state. The launcher waits only for a bounded, matching readiness signal or a recorded terminal result. Report `starting` only with evidence of a live matching startup and report startup errors with diagnostics.

Put the lock owner and run identity into the handshake before starting workers. Serialize startup with stop through the project state so an older start cannot clear a newer stop request. A later explicit queue start can resume a stopped project at its recorded safe phase. An unresolved operator request still requires its recorded answer or an explicit operator action.

Pass queue-only mode through both fresh and resumed children. The loop keeps handling the current queue until the next eligible item is absent, rechecks pending state at the terminal boundary and records `queue_drained` with that run's archived count. A subsequent addition after completion is eligible on the next explicit run. `boss supervise` continues to provide continuous foreground watching. The earlier central Boss session is evidence for one convenient entry point with automatic ownership, while a global coordinator would require a project registry and host-wide lifecycle.

### Wait on the held lock and finish a real shutdown

Check the project run lock before spawning. A race at acquisition is recognized from the structured `run_locked` error and enters the same wait path. Publish lock owner metadata when available, log one entry when contention begins and retry the lock probe with the existing stop-aware wait. Keep a second project command from treating contention as a worker failure or spending its crash retry budget.

Use the same shutdown protocol for `boss stop` and supervisor interruption. Persist the stop intent and publish `stopping` before waiting. A wait for another project's suite lock is cancellable and leaves that holder alone. A running acceptance command uses a tracked process group and a controller that owns the suite lock through shutdown. Send termination to the owned operation, allow bounded cleanup and reap the group before marking it settled. Keep existing safe boundaries for commit, archive and merge. Report cancellation separately from test failure and release the owned locks before reporting stopped.

Persist the current test attempt and lifecycle identity before execution, including the owning run and process identity when known. On unexpected termination, reconcile that record and the locks before resuming the phase. Use OS-backed lock state and verify process identity before acting on a recorded PID. If the owner cannot establish settlement safely, show an actionable recovery state and leave the checkout protected. Manual runs use the same test and lock lifecycle.

### Publish the active operation

Extend the existing state and status projection with a run identity, mode and archived count, plus a current operation in a separate field from `last_test`. Cover project-lock wait, suite-lock wait, running test, stopping, quota, operator request, backoff, terminal failure and queue completion. A test attempt has a log path before execution, a separate lock-wait timestamp, a start time only on execution, and the configured deadline. Place output in the original runtime log so parsing, status and the tab agree on the evidence. Keep the existing positive-count and exit-code checks. Interrupted or unaccepted attempts get a fresh gate on continuation.

Create one Herdr status tab per active project run with the existing workspace lookup and tab creation. Start a terminal status and log-tail view with Herdr's ordinary pane command and reuse the same status projection as `boss status --json`. Use a readable tab label and show phase transitions and the current test output without stealing focus. The view can close independently of supervision. Reconnect or recreate it on a later queue invocation. A view failure is visible in the startup status and the CLI remains the source of state. Use tab labels and terminal output as the baseline integration. Herdr agent activity represents the harness session, while the project activity is measured by Boss.

### Carry an accepted review through quota and budget boundaries

After settlement, persist a pending review result keyed to the active change, commit, applicable reviewer configuration, verified model/session and verdict evidence. Consume it only after the quota gate permits progress and only if it still passes existing review validation. Reuse the normal clean or finding handlers. Persist the next action while consuming the checkpoint so a restart can distinguish a pending result from a result already acted on. If a Fix prompt's delivery is ambiguous, keep the evidence and use the existing settlement or actionable failure path. The model-drift diagnostics from the archived Codex guard remain the authority for a mismatched session.

Use optional project keys `[unattended].extra_test_fix_windows` and `[unattended].extra_review_windows`. Each defaults to zero. Snapshot validated allowances on activation of a change in queue mode and persist consumed counts with that change across phase retries, green gates, repeated invocations and restarts. On exhaustion, save the pending result and atomically grant one fresh base-sized window if eligible. Record the grant with its kind, scope and reason. When an allowance runs out, publish one existing operator request and let the supervisor consume any eventual explicit answer. An existing unanswered request is preserved when a queue run starts. Apply the allowance as a runtime policy decision with its own audit source. The operator-request record continues to represent actual operator decisions.

## Risks / Trade-offs

- A live process may outlast its supervisor. Verified ownership, a cancellable suite wait and a durable attempt record make recovery explicit before the next gate can start.
- A new client can encounter a foreground owner made by an older entry point. Returning the owner's real mode avoids silently changing its goal or lifetime.
- A closed or incompatible Herdr status pane reduces visibility. Check the installed CLI behavior and keep text and JSON status available independently.
- A project can spend more time on repeated review or test fixes when it grants extra windows. Persisted per-change counters and a zero-window default bound that cost.

## Migration Plan

1. Add read-compatible state fields and preserve the current foreground command contracts. Treat pre-existing state without a current operation record as historical evidence and validate ownership with existing locks.
2. Verify startup, stop, quota resume and state compatibility with disposable projects and the repository's existing stub harness. Verify the Herdr view and the natural-language entry in OpenCode, Claude Code and Codex with an intentionally slow deterministic suite.
3. Roll out the manifest and generated help with the runtime. An existing project can use its current `boss.toml`. A rollback should follow a confirmed stop so a process launched by one runtime version has finished before the other takes ownership.
