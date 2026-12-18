# Design

## Context

See `proposal.md`. `model_gate_dispatch` checks pinning, catalog, provider and
limits, but no engine/model rule. `resolve_role_runner` resolves any runner for
plan/review/session. The live `[models."opus"]` has no vendor/engines entry.

## Goals / Non-Goals

**Goals:** reject a model on a disallowed engine before any tab/workspace; make
the DeepSeek-only/OpenCode rule expressible in `boss.toml`; state the no-switch
rule in the skill.

**Non-Goals:** editing the operator's `boss.toml`; enforcing engine rules for
the compatibility `boss job` path beyond what dispatch already checks; model
readback.

## Decisions

### 1. `engines` on the model entry

```toml
[models."deepseek/deepseek-flash"]
provider = "deepseek"
vendor = "deepseek"
billing = "metered"
limit_usd = 1.00
limit_tokens = 3000000
engines = ["opencode"]
```

The engine is `runner.kind` for a native runner, and the first word of `runner.command`
(e.g. `opencode`) for an ACP runner. An absent or empty `engines` list means any
engine. A model matches by its catalog key (with `#variant` stripped) or by an
`expect` glob. *Alternative rejected:* a separate `[engine_policy]` table; the
model entry already owns the model's provider/vendor.

### 2. Check at every role start

`model_engine_check <runner> <config>` runs in `model_gate_dispatch`, plan
start, review start and `boss session` before a tab or workspace is created.
It dies with `engine_not_allowed` and an extra JSON naming the model, runner,
engine and allowed list. Unknown model or no rule passes.

### 3. Skill rule

"Model errors" adds: diagnose first; never add or edit a runner, never switch
transport or engine, and never substitute a model without explicit operator
approval; journal the failure and hand the decision over. The shared block is
synchronised. The DeepSeek-only/OpenCode rule is an example of the config rule.

## Risks / Trade-offs

- Existing configs without `engines` keep working (any engine).
- A model alias matched by `expect` needs the rule on the alias entry; the doc
  shows the DeepSeek entry.
- The check is additive to the model gate; an unpinned native runner without a
  model cannot be checked and is already a warning/error by policy.

## Migration Plan

1. Add the engine lookup and checks with tests.
2. Update README/skill examples and the shared block.
3. Operators add `engines`/`vendor` to their live `boss.toml`.
