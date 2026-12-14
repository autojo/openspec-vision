# Spec Delta

## ADDED Requirements

### Requirement: Model errors forbid autonomous runner replacement

The shared run procedure's model-error section SHALL require the Explorer to
diagnose a start or model failure first and SHALL forbid adding or changing a
runner, switching transport or engine, or substituting a model without explicit
operator approval. It SHALL say to journal the failure and hand the decision to
the operator.

#### Scenario: No replacement runner on a start failure

- **WHEN** a runner start fails with `agent_not_ready` or another model error
- **THEN** the procedure forbids creating an ACP or other replacement runner
  without the operator's explicit OK

#### Scenario: Operator rule in config

- **WHEN** the operator requires DeepSeek only over OpenCode
- **THEN** the procedure points to
  `[models."deepseek/deepseek-flash"].engines = ["opencode"]` and the
  `engine_not_allowed` error
