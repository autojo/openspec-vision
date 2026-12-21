# Spec Delta

## MODIFIED Requirements

### Requirement: Operator request answer interface

The runtime SHALL provide `boss request` and `boss answer <request-id> <choice> [--extra-rounds <n>]` to validate and record the operator's decision without starting a run or modifying `boss.toml`. Invalid or conflicting answers SHALL fail with named errors and leave state unchanged; repeats SHALL succeed idempotently. Only an enabled boss-agent policy may answer autonomously, within its evidence and cap rules.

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

#### Scenario: Bounded boss-agent decision is recorded

- **WHEN** an enabled boss-agent policy records a permitted autonomous decision with evidence for a pending request
- **THEN** the answer records source `boss-agent`, the policy reason and evidence without changing `boss.toml`, and the operator-facing chat skill still waits for the operator

## ADDED Requirements

### Requirement: Autonomous retry and artifact evidence

When `roles.boss` is configured and agent policy is enabled, the boss agent MAY record `retry` for an `artifacts_missing` request only with evidence of late artifacts or an active worker, and one bounded `retry` for a quiet transient prompt or settle failure. It SHALL NOT bypass the hard test gate, model verification or stop semantics.

#### Scenario: Late artifacts trigger autonomous retry

- **WHEN** an `artifacts_missing` request exists and the event evidence shows the plan worker wrote artifacts after the pause or artifacts are now complete
- **THEN** the boss agent records `retry` with source `boss-agent` and the evidence, and the resumed loop proceeds without waiting for the operator

#### Scenario: Unclear artifact failure escalates

- **WHEN** an `artifacts_missing` request has no evidence of late writes or active work
- **THEN** the boss agent records no automatic answer and the existing operator request remains pending

#### Scenario: Repeated failure stops automating

- **WHEN** an error kind has reached the configured autonomous retry cap for the active change
- **THEN** the boss agent answers no further occurrence and leaves a normal operator request with the prior decisions in the journal

### Requirement: Autonomous budget continuation

The boss agent MAY answer a `tests_failed` or `review_findings` request with `continue` or `continue-extra` only within the configured autonomous extra-round allowance for the current budget window. Once the allowance is exhausted it SHALL escalate to the operator unchanged.

#### Scenario: Budget cap bounds autonomous continuation

- **WHEN** a `tests_failed` or `review_findings` request can be continued and the configured autonomous extra-round cap allows it
- **THEN** the boss agent may record `continue` or `continue-extra` within that cap, and once the cap is reached it escalates to the operator

#### Scenario: Only the configured window is extended

- **WHEN** the boss agent records `continue-extra` within the allowance
- **THEN** only that occurrence and window receive the extra rounds and later windows start from configured limits

### Requirement: Boss-agent decision audit and fallback

Every autonomous boss-agent decision SHALL be journaled with the event or request id, chosen action, reason, evidence summary and remaining cap. If no boss runner is configured, the agent is unavailable, or policy is disabled, the runtime SHALL preserve the existing pending operator request without answering it.

#### Scenario: Decision is auditable

- **WHEN** the boss agent records an autonomous retry or budget continuation
- **THEN** the journal and state show source `boss-agent`, the request id, the evidence summary and the remaining retry or extra-round allowance

#### Scenario: Agent unavailable keeps request pending

- **WHEN** a decision-worthy pause occurs and `roles.boss` is unset or its agent turn fails
- **THEN** the pending operator request remains unanswered, the failure is journaled and the supervisor does not loop on agent retries
