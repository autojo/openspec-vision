# Spec Delta

## ADDED Requirements

### Requirement: Stalled Codex prompt model-drift diagnosis

When a Codex prompt submission returns `agent_prompt_stalled` or a timeout, the
runtime SHALL compare the bound Codex session's actual model with the declared
runner model before reporting a prompt failure. If the model drifted, the loop
SHALL pause with `model_mismatch` and an operator request naming the declared
and actual model, SHALL NOT resend the prompt, and SHALL record the pane
evidence in journal and supervisor diagnostics.

#### Scenario: Stalled prompt after a model switch

- **WHEN** Herdr reports `agent_prompt_stalled` for a Codex prompt and the
  bound session now records a different model than the declared runner model
- **THEN** the loop pauses with `model_mismatch`, creates an operator request
  containing the declared and actual model, records the delivery error and pane
  evidence, and sends no second prompt

#### Scenario: Stalled prompt with the declared model

- **WHEN** Herdr reports `agent_prompt_stalled` for a Codex prompt and the
  session model still matches the declared runner model
- **THEN** the loop pauses with `prompt_failed` as before and sends no second
  prompt

#### Scenario: Unverifiable session model stays a prompt failure

- **WHEN** a stalled Codex prompt has no readable session model record
- **THEN** the runtime does not invent a model mismatch and follows the
  existing `prompt_failed` operator-request path
