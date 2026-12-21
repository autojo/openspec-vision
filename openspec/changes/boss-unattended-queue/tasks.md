# Tasks

## 1. Project ownership and safe shutdown

- [x] 1.1 Change supervisor admission in `runtime/bin/boss-supervisor.sh` to probe the project run lock before spawning and handle a structured `run_locked` race as the same wait. Add a held-lock regression in `tests/run.sh` that verifies one wait transition, zero repeated child starts while held, an unchanged retry budget and one child after release.
- [x] 1.2 Make supervisor shutdown in `boss-supervisor.sh` and `boss-run.sh` record stop intent, expose `stopping` and wait for the child's safe boundary. Use the same path for signals and `boss stop`. Extend existing stop tests to assert no restarted child, no premature stopped result and preserved checkout state.
- [x] 1.3 Make the acceptance test controller in `runtime/bin/boss-lib.sh` track its operation and process group, cancel its own suite wait, and settle owned processes before releasing locks. Reconcile interrupted attempts on restart before a new test starts. Use short fixtures to test interruption during a live suite, stopping behind a foreign suite lock, surviving descendants, stale state, and an overlapping restart. Verify the foreign holder is unaffected and an interrupted attempt never satisfies the archive gate.
- [x] 1.4 Update the README and CLI stop result guidance for stopping, lock ownership and terminal outcomes. Verify text and JSON match the observed states from the stop and contention tests.

## 2. Queue-only execution and supervised startup

- [x] 2.1 Carry a queue-only mode and current run identity through `boss-supervisor.sh` and both branch paths into `boss-run.sh`. Keep durable archived progress across child replacement, suppress goal derivation in this mode and finish visibly after the last eligible item. Test ordered archival of two changes, an already empty queue, a project with an existing goal, and resuming a previously active change in queue mode. Keep the existing foreground supervisor idle-watching test passing.
- [x] 2.2 Route `boss queue run` through the queue command in `runtime/bin/boss-status.sh` and add it to CLI help and README. Use the existing supervisor lock and a bounded startup handshake with a detached project supervisor. Verify concurrent starts, caller exit during work, existing foreground and continuous owners, stale state, startup failure and a start racing with stop.
- [x] 2.3 Preserve the queue run's identity and mode while waiting for an existing operator request and after consuming an explicit answer. Verify in the supervisor harness that repeated starts show the same request, one answer starts one child and the run can still finish as queue-only.

## 3. Live status and Boss skill

- [x] 3.1 Publish live operation data from the runtime-owned test gate to text and JSON status in `boss-status.sh`. Verify suite-lock wait names the holder, elapsed test time advances after acquisition, the current log differs from `last_test`, and the timeout excludes lock wait. Keep pass, failure, timeout and zero-test acceptance fixtures passing.
- [x] 3.2 Create and reuse a no-focus Herdr status tab with the current project activity, queue progress and live test log from the same status projection. Verify tab ID and label, wait and terminal displays, reopening the view without starting new work, and the CLI status fallback when the pane is unavailable. Document the status tab behavior in the README.
- [x] 3.3 Rewrite the start of `boss/SKILL.md` around the natural-language queue request, confirmed startup and useful blocker reporting. Update `commands/commands.tsv` and regenerate wrappers as needed. Verify the documented request invokes `boss queue run`, shows an existing run without relaunching it and does not ask the operator to start a separate supervisor.

## 4. Review and budget continuation

- [x] 4.1 Persist and consume the verified pending review result across a quota wait in `boss-review.sh` and `boss-run.sh`. Exercise the Komcierge sequence with fixtures for findings and clean verdicts at a quota reset, including restart during the wait. Verify one review prompt per accepted attempt, one verdict consumption, and a fresh review for stale commit or reviewer identity. Keep the archived Codex model-drift regression passing.
- [x] 4.2 Parse the optional project allowances in the existing configuration layer and document them in the README and Boss skill. Verify default zeros, independent explicit values and rejection of invalid input before launch. Verify the project's config remains byte-identical across continuation.
- [x] 4.3 Apply the allowance in the test-fix and review budget branches with the existing pending work. Persist consumption across restarts without fabricating an operator answer. Test no repeated test or review before sending the saved work, one grant per exhaustion, no reset on retry or a green gate within the same change, fresh allowances for the next change, and a single operator request after exhaustion. Keep the explicit manual answer paths passing.

## 5. End-to-end verification

- [ ] 5.1 In disposable projects, use the natural-language invocation from fresh OpenCode, Claude Code and Codex sessions. Verify that closing the initiating chat during a deliberately slow suite leaves the Herdr view and runtime working, a repeat request identifies the same run, and two eligible changes archive in order to a visible queue-drained result.
- [x] 5.2 Reproduce the Komcierge stop and restart sequence with a separate project holding the suite lock. Verify visible holder and wait phases, no duplicate test group or failure spam, and a confirmed stop or a single safe continuation with final gate evidence.
- [x] 5.3 Run `./tests/run.sh`, `./scripts/check-generated.sh`, `./scripts/runtime-manifest.sh --verify`, strict OpenSpec validation and `git diff --check` after updating release metadata and the runtime manifest. Record the results of the CLI and live harness checks.

## Verification

- The complete Boss regression suite passed with 1,616 checks and zero failures in an isolated copy of the release. The wrapper and manifest checks, ShellCheck, strict validation of this change, and `git diff --check` passed.
- The OpenSpec generated-instruction check reports a local-to-shared skill migration with CLI 2.4.1. The check also reports the migration on a clean copy of the base revision.
- The real Herdr 0.9.5 server test used an isolated socket and disposable project. It verified live test output, reconnection to the same run and tab, and the final archived count. The complete natural-language smoke across fresh OpenCode, Claude Code and Codex chats in task 5.1 remains open.
- After installation, the same real Herdr test passed with the installed Boss 2.6.0 and OpenSpec 2.4.1.
