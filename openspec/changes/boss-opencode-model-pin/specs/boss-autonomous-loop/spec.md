# Spec Delta

## ADDED Requirements

### Requirement: OpenCode prompt model and effort pin

Before sending any prompt to an OpenCode worker, the runtime SHALL verify the session's live model and effort variant against the declared runner (`providerID/id` and `variant`/`effort`). When a reused session has drifted, the runtime SHALL restore the declared pin before delivery and SHALL NOT deliver a prompt at the wrong effort; unpinned runners remain unverifiable.

#### Scenario: Reused session reset to default is re-pinned

- **WHEN** an OpenCode apply session previously running `max` has drifted to variant `default` after a restart and receives a test-fix or review-fix prompt
- **THEN** Boss restores the declared `max` pin before delivering the prompt and records the pin action and evidence

#### Scenario: Pin failure fails closed

- **WHEN** the declared model/effort cannot be restored or verified before a prompt
- **THEN** Boss sends no prompt at the wrong effort and pauses with `model_mismatch` or `prompt_failed` naming declared and actual model/effort

#### Scenario: Unpinned runner stays unverifiable

- **WHEN** an OpenCode runner has no declared effort/model pin
- **THEN** pinning is skipped and model status remains `unverifiable`, never fabricated `confirmed`

### Requirement: OpenCode v2 model verification records

The OpenCode model adapter SHALL accept v2 `{"data": ...}` responses as well as legacy `.result` and flat shapes, canonicalize model names as `providerID/id`, read effort from nested `model.variant` with message-record fallback, and treat explicit `default` as a real effort value. Missing records SHALL remain `unverifiable`.

#### Scenario: v2 confirmed record matches declared model and effort

- **WHEN** session detail returns `data.model` with `providerID=deepseek`, `id=deepseek-flash`, `variant=max`
- **THEN** verification reports `confirmed` with canonical model `deepseek/deepseek-flash` and effort `max`

#### Scenario: v2 default variant is a mismatch

- **WHEN** the declared effort is `max` and the v2 record or latest assistant message reports `variant=default`
- **THEN** verification reports `mismatch` with actual effort `default` and does not report confirmed

#### Scenario: Legacy flat record is accepted

- **WHEN** a legacy flat confirmation fixture with the declared model and effort is supplied
- **THEN** verification accepts the fixture and reports the same confirmed model/effort result

#### Scenario: Missing record stays unverifiable

- **WHEN** no readable OpenCode model record exists for the session
- **THEN** verification reports `unverifiable`, not `confirmed` or `mismatch`

### Requirement: OpenCode effort drift pauses after verification

After every OpenCode worker turn and before advancing, the runtime SHALL run model/effort verification and pause with `model_mismatch` when model or effort differs from the declared runner, recording declared/actual model and effort in state, journal and operator request. A post-turn mismatch SHALL NOT silently continue the next phase.

#### Scenario: Post-turn default effort pauses

- **WHEN** an OpenCode worker completes a turn whose session record reports effort `default` while the runner declares `max`
- **THEN** Boss records `model_mismatch` with `effort_status=mismatch`, creates the operator request and does not advance to tests/commit/review

#### Scenario: Prompt-path re-pin prevents drift

- **WHEN** a review-fix prompt is sent through the shared prompt path after a prior drift
- **THEN** the pin-before-prompt check and post-turn verification both use the v2 adapter and the turn either runs at `max` or is stopped before delivery
