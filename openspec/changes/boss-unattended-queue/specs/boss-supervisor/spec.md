# Spec Delta

## MODIFIED Requirements

### Requirement: Foreground supervisor lifecycle

`boss supervise` SHALL remain a long-lived foreground command for continuous watching. All supervisor modes SHALL share one project lock and persisted status. The supervisor SHALL start the existing run or resume lifecycle as needed. A second explicit foreground supervisor SHALL return `supervisor_locked`. Boss SHALL require no separately installed daemon or systemd service.

#### Scenario: Foreground supervisor starts

- **WHEN** the operator starts `boss supervise --project <path>` with no other supervisor running
- **THEN** it records a running supervisor state and PID, owns the supervisor lock and drives the project loop from its foreground process

#### Scenario: Second supervisor is refused

- **WHEN** a supervisor is already running for the project and another `boss supervise` is started
- **THEN** the second process fails with `supervisor_locked` without changing state, starting a child or taking the held lock

#### Scenario: Stale supervisor lock is recovered

- **WHEN** the previous supervisor died and its recorded state remains
- **THEN** a new `boss supervise` distinguishes the stale record from live ownership, acquires the available supervisor lock and starts safely

### Requirement: Supervisor idle watching and bounded retries

The continuous supervisor SHALL watch for queue or goal work while idle. The queue-run supervisor SHALL finish when the runtime reports its queue drained. Both modes SHALL retry transient child failures with bounded backoff and a configurable retry cap. Project lock contention SHALL be observable as a wait and SHALL consume no failure attempts.

#### Scenario: New queue work is picked up automatically

- **WHEN** the continuous supervisor is idle and the operator adds queued or goal work
- **THEN** it notices the new work and starts the next child automatically

#### Scenario: Child crash is retried with backoff

- **WHEN** a child fails transiently, exits nonzero unexpectedly or returns no valid result
- **THEN** the supervisor records the failure and waits for the configured backoff before retrying

#### Scenario: Retry cap fails the supervisor

- **WHEN** unexpected child failures exhaust the configured retry budget
- **THEN** the supervisor records a failed state and the last error and exits nonzero

#### Scenario: Idle wait stays quiet

- **WHEN** the continuous supervisor has no next change for many poll intervals
- **THEN** it starts no children and logs the transition into idle once

#### Scenario: Project run lock stays held after interruption

- **WHEN** the supervisor observes a held project run lock, including after a child reports a lock race
- **THEN** status shows the lock wait and the owner when known, the journal records one transition for that wait, and the supervisor refrains from launching more children while the lock stays held
- **AND** when the lock becomes available, the supervisor reconciles the recorded operation before resuming the project once

### Requirement: Supervisor stop, status and observability

`boss stop` SHALL prevent the supervisor from starting another child and request a safe stop of current work. Boss SHALL report stopping until the owned operation and its processes have settled and relevant locks are released. Text and JSON status and the journal SHALL report ownership, waiting states, retries and final stop or failure outcomes.

#### Scenario: Stop while child is running

- **WHEN** the operator runs `boss stop` while the supervisor has an active child
- **THEN** the child stops at a safe boundary, the supervisor starts no new child and the terminal result leaves the active change inspectable

#### Scenario: Stop while supervisor waits for an answer or idle work

- **WHEN** the operator runs `boss stop` while the supervisor is waiting for an answer or queued work
- **THEN** the supervisor exits promptly, records the stopped state and starts no work

#### Scenario: Status exposes supervisor state

- **WHEN** the operator reads `boss status` or `boss status --json` while a supervisor is active or after it exits
- **THEN** the output reports the actual supervisor status, PID when known, child or wait state, pending request ID and retry or failure details

#### Scenario: Restart sees stale supervisor state

- **WHEN** a new status read or start encounters an exited supervisor with a stale running record
- **THEN** status distinguishes the stale record from a live supervisor and a start reconciles any outstanding operation or lock before proceeding

#### Scenario: Stop during suite-lock wait

- **WHEN** the current test gate is waiting for a shared suite lock owned by another run and the operator stops the project
- **THEN** Boss cancels its own wait promptly, leaves the holder alone, and reports stopped after releasing the project run lock

#### Scenario: Stop or interruption during a live test

- **WHEN** the supervisor receives a stop request or is interrupted during a running test
- **THEN** Boss keeps the operation visible until the test process and owned descendants have settled, then records an interrupted gate and releases its locks before completing the stop
- **AND** an overlapping startup reports the stopping or lock-wait state and launches no duplicate test

## ADDED Requirements

### Requirement: Automatic supervised queue startup

`boss queue run` SHALL start or find one queue-run supervisor per project and return its verified state after a bounded startup handshake. The run SHALL outlive the invoking CLI and initiating chat. A repeat invocation SHALL return the current owner and mode, preserving that owner's actual progress. A startup failure SHALL report the cause.

#### Scenario: No manual supervisor is required

- **WHEN** the operator starts a queue run for a project with an eligible change and no current owner
- **THEN** Boss starts project supervision automatically, returns its confirmed run identity and begins work

#### Scenario: Initiating chat closes

- **WHEN** the starting CLI exits and the operator closes its chat during a two-change queue run
- **THEN** supervision continues through both changes

#### Scenario: Concurrent invocations converge

- **WHEN** two sessions start the same project's queue simultaneously
- **THEN** at most one supervisor and work child start and both commands identify the same owner or its recorded result

#### Scenario: A legacy owner is already working

- **WHEN** an independently started foreground run or continuous supervisor already owns the project at invocation
- **THEN** the command reports the existing mode and progress with no takeover or duplicate work

### Requirement: Live Herdr queue status

Boss SHALL expose the same live project activity through a dedicated Herdr status tab and text and JSON status. The view SHALL show the active change and phase, queue progress, current activity and relevant wait or terminal details. If the tab is unavailable, Boss SHALL report that fact and keep project status readable.

#### Scenario: Slow test is visible during the run

- **WHEN** a test runs after the Apply tab has settled
- **THEN** the status tab shows that tests are running, their elapsed time and timeout, and live log output or its location

#### Scenario: Wait and finish have distinct states

- **WHEN** the run waits for a lock, quota reset or operator decision, stops, fails, or exhausts the queue
- **THEN** the view shows the corresponding reason, reset time or request when applicable, or the final outcome and completed count

#### Scenario: Herdr status tab can be reopened

- **WHEN** the status view closes while the runtime is live and a later queue invocation finds it
- **THEN** the invocation restores a view when Herdr permits it and reconnects to the existing run
