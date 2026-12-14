# Design

## Context

See `proposal.md`. `role_runner_name` (`runtime/bin/boss:277`) reads
`--runner`, the caller bullet, `[roles]`, then `default`. Plan tabs are
`plan-<scope>`, review tabs `review-<change>`, and `review_state_file_for`
is keyed by project and change only. `boss session` resolves `[roles].boss`.
The global file is operator-owned and shared.

## Goals / Non-Goals

**Goals:** several named agents per role; per-session profile selection with no
global edit; distinct plan/review identities and files; full compatibility.

**Non-Goals:** changing runner engines/models; editing the live `boss.toml`;
changing the apply worktree/parallel model; replacing `[roles]`.

## Decisions

### 1. Agents and profiles

```toml
[agents.plan.deepseek]
runner = "plan-deepseek-tab"

[agents.plan.gpt]
runner = "plan-gpt-tab"

[agents.review.claude]
runner = "review-claude"

[agents.review.deepseek]
runner = "review-deepseek-tab"

[agents.apply.deepseek]
runner = "opencode-deepseek"

[profiles.deepseek]
plan = "deepseek"
review = "deepseek"
apply = "deepseek"
```

An agent entry may also carry a `tag` (default: its key) and an `agent`
override (the OpenCode/Claude agent used in the tab). A profile is selected by
`--profile <name>` on a command, `BOSS_PROFILE`, or `boss session --profile`;
when no profile is selected, `[roles]` applies as before. Resolution becomes:
explicit `--runner` > change/mission bullet > profile agent > `[roles]` >
`default`.

*Alternative rejected:* editing the one global `[roles]` per session; it races
other sessions and was already reverted once. *Alternative rejected:* only
`--runner` per command; it cannot carry a session-wide DeepSeek-only rule or
name multiple reviewers cleanly.

### 2. Tagged plan and review identities

The selected agent's tag prefixes the tab and sidecar identities:
`plan-<tag>-<scope>` and `review-<tag>-<change>`; the review report files
become `reviews/<sha>-independent-<tag>.json`/`.md`, and the sidecar is keyed
by project, change and tag. Two agents of the same role can therefore work on
the same change concurrently; `/opsx-*` prompts and wake sidecars carry the
tag. `--runner` without a profile uses the runner name as the tag. Existing
untagged state keys stay readable; a start without a tag keeps the old names.

*Alternative rejected:* one review tab per change and overwriting the report;
the operator asked for multiple reviewers, and the earlier Claude/DeepSeek pair
would erase each other's files.

### 3. Apply agents

Apply already supports multiple runners via `runner:` and `--runner`; the
profile adds the per-session default. The worktree state stays keyed by change;
a second apply agent for the same change still requires finish/retrigger, not
a parallel apply.

### 4. Session profile

`boss session --profile <name>` records the profile in the session environment
(`BOSS_PROFILE`) for the tab it starts; ordinary commands accept `--profile` or
the environment. `boss status` shows the active profile and resolved role
agents. A profile name that is not defined fails with a clear error before any
side effect.

## Risks / Trade-offs

- Profile selection via environment can leak into child shells; `--profile`
  wins and the resolved profile is shown by status.
- Tagged file names change the review report path; the skill and wake messages
  name the exact files, and the untagged path remains for agents without a tag.
- Two planners on the same scope create two tabs; workspace/tab names must be
  unique and the operator picks the result. Apply parallelism is unchanged.

## Migration Plan

1. Add config parsing for `[agents]`/`[profiles]`, resolution and status.
2. Add tagged plan/review identities and sidecars with compatibility fallback.
3. Update the shared skill block and README examples (including a
   DeepSeek-only profile), without touching the live `boss.toml`.
4. Install and run the suite.
