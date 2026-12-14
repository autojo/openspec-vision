# Proposal

## Why

The Explorer must not switch a runner to another transport or engine on its own
when a start fails. There is also no way to encode the operator rule "only
DeepSeek and only the OpenCode engine": a runner with another engine or a
different model is accepted by dispatch. The skill's "Model errors" section
forbids overriding a runner but does not forbid creating a replacement runner.

## What Changes

- Add `[models.X].engines` to restrict which engines may run a model; engine is
  the runner `kind` for native tabs and the command basename for ACP.
- Check the engine at dispatch, plan start, review start and session start;
  return `engine_not_allowed` naming the model, runner and allowed engines.
- Document the rule example
  `[models."deepseek/deepseek-flash"].engines = ["opencode"]` and the DeepSeek
  runners; no live `boss.toml` edit.
- Extend "Model errors": diagnose first; never create a replacement runner on
  another transport or engine, and never switch runner/model without explicit
  operator OK; journal and hand the decision over.

## Capabilities

### New Capabilities

- `boss-engine-policy`: per-model allowed engines and the role-start check.

### Modified Capabilities

- `boss-skill`: the model-error rule forbids autonomous replacement runners and
  requires operator approval for an engine or runner switch.

## Impact

`runtime/bin/boss-lib.sh`, `runtime/bin/boss-apply.sh`, `runtime/bin/boss-jobs.sh`,
`runtime/bin/boss-review.sh`, `runtime/bin/boss` (session), `tests/run.sh`,
`boss/SKILL.md`, `vision/SKILL.md` (shared block), `README.md`.
