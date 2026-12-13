# Proposal

## Why

Planning, applying and reviewing currently share a model too often: DeepSeek
plans, DeepSeek applies, and GPT or Opus reviews. When the planner and the
reviewer are the same model they share the same blind spots, and a promise the
planner could not keep (for example "every GPX reports at least 90% of its raw
sum") passes the review because both models reason about it the same way. In
five real changes about a nutrition planner, roughly a third of the findings
originated in the planning artifacts.

The role configuration already supports a separate plan selector. What is
missing is the pinned default and the written rule: plan on a strong model of a
second vendor, apply on DeepSeek, review on another vendor than the apply.

## What Changes

- Document the plan role as `openai/gpt-6.2-sol` at `variant = "xhigh"` with
  the `boss-plan` profile: `[roles] plan = "plan-gpt"` plus the tab runner
  fields. The additive job API keeps `[jobs.plan]` separately.
- Document a native `[runners.plan-gpt]` OpenCode tab runner (`kind`,
  `model`, `variant`, `agent`) so the plan tab can use the model.
- Add the provider rule to the shared run procedure: plan on GPT-6.2 Sol at
  xhigh, apply on DeepSeek, review on another vendor than the apply. A review
  and the apply by the same vendor are reported as a gap rather than called
  independent; a plan and the review sharing a vendor is a planning choice.
- Add the snippet to `README.md` and the boss/vision skill text. The repository
  ships no `boss.toml` template; the operator applies the snippet to
  `~/.config/openspec-boss/boss.toml`. The real file is not touched.
- Add a regression test that pins the `[roles] plan` mapping, the native runner
  fields, the separate `[jobs.plan]` API and the shared rule.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `vision-skill`: the plan phase names the plan model and the provider triangle.
- `boss-skill`: the shared run procedure names the triangle and the gap when
  review and apply share a vendor.

## Impact

- `vision/SKILL.md` (authored), `boss/SKILL.md` (re-synchronised by the drift
  command), `README.md`, and `tests/run.sh`.
- No runtime behaviour changes and no edit to the operator's `boss.toml`.
