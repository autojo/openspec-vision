# Spec Delta

## ADDED Requirements

### Requirement: Operator request on actionable pauses

When the loop pauses on an operator-actionable stop, the runtime SHALL persist one pending request in project state and show it in the journal, `boss status`, `boss request` and `boss run` output. The request SHALL carry id, stop kind, active change, phase, reason, stop-specific context and choices. Quota waits, operator stops, `no_next_change` and normal autonomous work SHALL NOT create a request.

#### Scenario: Budget pause creates a request

- **WHEN** the test-fix or review budget window is exhausted and the loop pauses
- **THEN** state records a pending operator request naming the stop kind, active change, phase, reached window counter and effective limit, and the journal and run output show the request id and choices

#### Scenario: Non-budget actionable stop creates a request

- **WHEN** the loop pauses with `dirty_workspace`, `model_mismatch`, `prompt_failed`, `worker_settle_unavailable`, `worker_settle_timeout`, `archive_failed`, `artifacts_missing`, `review_unverifiable` or `snapshot_error`
- **THEN** state records a pending operator request with the stop context and tailored choices

#### Scenario: Non-actionable states create no request

- **WHEN** the loop waits for quota, honours `boss stop`, reports `no_next_change`, or advances normal explore/apply/test/review/archive work
- **THEN** no operator request is created

#### Scenario: Repeated status does not duplicate the request

- **WHEN** an actionable stop is already pending and status or request views are read
- **THEN** the same request id and choices remain and no second request is created

### Requirement: Tailored operator request choices

A budget-pause request SHALL offer `continue` (fresh window at configured limits), `continue-extra` with a positive `--extra-rounds` value (extra rounds for this occurrence) and `inspect` (stay paused). Other actionable requests SHALL offer `retry` and `inspect`. Each choice SHALL include a stop-specific description, and the request SHALL name the `boss answer` command and that `boss resume` consumes it.

#### Scenario: Test-fix budget choices

- **WHEN** the operator views a `tests_failed` request
- **THEN** the choices are `continue`, `continue-extra` with `--extra-rounds <n>` and `inspect`, and the request names the configured and reached limits

#### Scenario: Review budget choices

- **WHEN** the operator views a `review_findings` request
- **THEN** the choices are `continue`, `continue-extra` with `--extra-rounds <n>` and `inspect`, and the request names the configured and reached review limits

#### Scenario: Dirty workspace choices

- **WHEN** the operator views a `dirty_workspace` request
- **THEN** the choices are `retry` after cleaning or committing the listed unrelated paths and `inspect`, and the request includes the dirty paths

#### Scenario: Model mismatch and prompt failure choices

- **WHEN** the operator views a `model_mismatch`, `prompt_failed` or worker-settle request
- **THEN** the choices are `retry` after fixing the cause and `inspect`, and the request includes the stop reason and phase

### Requirement: Operator request answer interface

The runtime SHALL provide `boss request` to read the pending request and `boss answer <request-id> <choice> [--extra-rounds <n>]` to validate and record the operator's decision without starting a run or modifying `boss.toml`. Invalid or conflicting answers SHALL fail with named errors and leave state unchanged; repeating the same answer SHALL succeed idempotently. No runtime path SHALL answer for the operator.

#### Scenario: Answer is recorded

- **WHEN** the operator runs `boss answer <id> continue` for a pending budget request
- **THEN** state records the answer with its source and does not publish another change or start work until `boss resume`

#### Scenario: Extra rounds are validated

- **WHEN** the operator runs `boss answer <id> continue-extra` without `--extra-rounds` or with `0`, a negative value or a non-integer
- **THEN** the command fails with `invalid_extra_rounds` and leaves the pending request unchanged

#### Scenario: Answer is idempotent

- **WHEN** the operator repeats the same answer for the same pending request
- **THEN** the command succeeds without changing the recorded decision, while a different answer fails with `request_already_answered`

#### Scenario: Stale request id is rejected

- **WHEN** the operator answers with an id other than the current pending request id or when no request is pending
- **THEN** the command fails with `request_not_found` or `no_pending_request` and leaves state unchanged

#### Scenario: Choice is validated for the stop

- **WHEN** the operator answers a non-budget request with `continue`, a budget request with an unsupported token, or supplies `--extra-rounds` with a choice that does not take it
- **THEN** the command fails with `invalid_request_choice` and leaves the pending request unchanged

### Requirement: Per-occurrence budget continuation

A budget answer SHALL affect only that occurrence and SHALL NOT modify `boss.toml`, environment variables, another project or a later change. `continue` SHALL clear any override and reset the window to configured limits; `continue-extra --extra-rounds <n>` SHALL keep the counter and grant exactly `n` more rounds in this window. Overrides SHALL expire with the window and status, journal and run JSON SHALL report base, extra and effective limits.

#### Scenario: Continue starts a fresh configured window

- **WHEN** the operator answers a `tests_failed` or `review_findings` request with `continue`
- **THEN** the relevant window counter resets, any per-occurrence extra is cleared, the effective limit equals the configured limit, and the stored test failure or findings are dispatched without re-running the gate or review

#### Scenario: Continue-extra adds rounds for this window

- **WHEN** the operator answers a budget request with `continue-extra --extra-rounds 2` while the configured limit is 3 and the window reached 3
- **THEN** the window continues with effective limit 5 without resetting its counter or editing `boss.toml`, the stored pending fix is dispatched, and status and journal report base 3, extra 2, effective 5 and the request id

#### Scenario: Extra budget expires with the window

- **WHEN** a window with a per-occurrence extra ends or reaches its effective limit again
- **THEN** the extra is cleared, no later window or change inherits it, and a new budget pause creates a request based on the configured limits

#### Scenario: Config stays operator-owned

- **WHEN** any operator request is answered with any choice
- **THEN** the project `boss.toml` is unchanged and environment overrides only apply to the process that sets them

### Requirement: Pending request resume, stop and restart semantics

A pending request SHALL persist across restart. Plain `boss run` with an unresolved request SHALL do no work and return paused with outcome `pending_operator_request` and the request. Explicit `boss resume` SHALL consume the decision or record the stop's default (`continue` for budget, `retry` otherwise). `boss stop` SHALL cancel a pending request without starting work. Request ids SHALL be idempotent across restart.

#### Scenario: Plain run surfaces the pending request

- **WHEN** `boss run` starts while an unanswered or answered-but-unconsumed request is pending
- **THEN** it changes no work state, runs no gate or worker and returns paused with outcome `pending_operator_request` and the pending request

#### Scenario: Resume consumes an answered budget decision

- **WHEN** the operator runs `boss resume` after answering `continue` or `continue-extra`
- **THEN** the pending request is cleared with its decision recorded, the stored pending fix is dispatched under the resolved window, and the loop continues or asks again if the window is exhausted again

#### Scenario: Resume consumes an answered retry or inspect

- **WHEN** the operator runs `boss resume` after answering `retry` on a non-budget stop
- **THEN** the pending request is cleared and the paused phase retries; when the answer is `inspect`, the loop stays paused with outcome `operator_inspect`

#### Scenario: Explicit resume preserves old default behaviour

- **WHEN** the operator runs `boss resume` on a pending unanswered budget request
- **THEN** the runtime records source `resume` with choice `continue`, starts a fresh configured window and dispatches the stored fix as before, without requiring a separate `boss answer`

#### Scenario: Stop cancels the request

- **WHEN** the operator runs `boss stop` while a request is pending
- **THEN** the request is cleared or marked cancelled with the stop recorded, the active change and paused state remain inspectable, and no work starts

#### Scenario: Restart keeps one request

- **WHEN** the boss process exits or restarts after a request was created or answered
- **THEN** the same request id, choices and answer remain available, no duplicate request is created, and a stale answer id does not apply to a newer request
