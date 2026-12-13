# Design

## Context

See `proposal.md` - Why. The tab path reads `[roles.plan]` for `boss plan
start`; the additive job API keeps `[jobs.plan]` for `boss job`. The mission
path reads `[roles]` and a runner. The repository ships no `boss.toml`
template, so a role default that is not documented is invisible to the
operator.

The five nutrition-planner changes were planned by DeepSeek, applied by
DeepSeek and reviewed by GPT Sol/Opus. The planning gaps (an impossible GPX
promise, a redirect loop, an invisible navigation entry) survived because the
plan and the review reasoned from the same assumptions.

## Goals / Non-Goals

**Goals:**

- A written, testable rule for the three roles and their vendors.
- An exact, copyable snippet for `[roles] plan`, the `plan-gpt` runner, and the
  additive `[jobs.plan]` selector kept for the job API.
- No edit to the operator's `boss.toml`.

**Non-Goals:**

- Changing the job runtime; the selectors already work.
- Enforcing the triangle in code. This is a planning/review rule and a
  documentation contract; a same-vendor setup is reported, not silently refused.
- A boss.toml template in this change.

## Decisions

### 1. Plan on GPT-6.2 Sol at xhigh, review on Opus

The planner and the reviewer must not share the apply model. GPT-6.2 Sol at
xhigh is the strong planning model; DeepSeek stays the applier; Claude Opus 5 at
xhigh is the third-vendor reviewer. The existing `boss-review` agent works for
Opus; `boss-plan` is the planning agent.

*Alternative rejected:* plan and review on the same strong model. It is cheaper
but shares the blind spot this change exists to remove; the rule therefore
reports that setup as a gap.

### 2. Documentation is the contract because no template exists

The repository has `config/opencode/agents/` but no `boss.toml` template. A
template would be a new distribution artefact and would still need an operator
merge. The snippet in README and the skill is the smallest honest delivery; a
test pins its exact selectors so it cannot drift.

*Alternative rejected:* ship a `boss.toml` example that the installer copies.
That would overwrite or merge operator configuration and is outside the
installer's ownership model.

### 3. The rule lives in the shared block

`vision/SKILL.md` is the authored copy; `boss/SKILL.md` is regenerated from it
with the drift test's awk command. The model triangle applies to a mission run
and to a single change, so it belongs in the shared text, not in a vision-only
paragraph.

## Risks / Trade-offs

- **The operator ignores the snippet** -> the test and the skill text name the
  exact keys; the run reports a same-vendor plan/review as a gap.
- **A quota model is used for planning** -> GPT-6.2 Sol is quota-backed here;
  the existing model catalog and limits still apply.
- **Docs drift** -> the drift test and the documentation test both pin the
  text.

## Migration Plan

Apply the snippet to `~/.config/openspec-boss/boss.toml` manually. Existing
runners keep working; no migration of state or sessions is needed.

## Open Questions

None. The provider choices are decided: GPT plan, DeepSeek apply, Opus review.
