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
override (the native OpenCode/Claude agent profile used in the tab). Tags are
canonical: the effective tag must be lowercase letters, digits, `_` and `-`
without leading, trailing or repeated hyphens, and two agents of one role may
not share a tag. A profile is selected by `--profile <name>` on a command,
`BOSS_PROFILE`, or `boss session --profile`; when no profile is selected,
`[roles]` applies as before. Resolution becomes: explicit `--runner` >
change/mission bullet > profile agent > `[roles]` > `default`.

The `agent` override is honored by the native start paths: plan tabs use it
for OpenCode and Claude (with `--agent`), apply tabs pass it for OpenCode and
Claude, and a Claude review passes it as `--agent`. An OpenCode review always
uses the `boss-review` profile; any other OpenCode review agent is refused with
`review_agent_invalid`. ACP runners keep their own `command`/`model`/`mode`
configuration and ignore the tab agent field.

*Alternative rejected:* editing the one global `[roles]` per session; it races
other sessions and was already reverted once. *Alternative rejected:* only
`--runner` per command; it cannot carry a session-wide DeepSeek-only rule or
name multiple reviewers cleanly.

### 2. Tagged plan and review identities

The selected agent's tag prefixes the tab and sidecar identities with an
unambiguous separator: `plan-<tag>--<scope>` and `review-<tag>--<change>`; the
review report files become `reviews/<sha>-independent-<tag>.json`/`.md`, and
the sidecar is keyed by project, change and tag (`<hash>-<change>--<tag>.json`).
`normalize_name` collapses repeated hyphens, so an untagged `<role>-<scope>`
can never contain `--` and cannot collide with a tagged identity; for example
tag `foo` with scope `bar` is `plan-foo--bar`, never untagged `plan-foo-bar`.
Tags are validated as canonical and unique per role, so case and punctuation
variants cannot merge two reviewers' sidecars or report files. Two agents of
one role can therefore work on the same change concurrently; `/opsx-*` prompts
and wake sidecars carry the tag. An explicit `--runner` always uses the runner
name as its tag; that tag must be canonical and must not equal another
configured agent tag for the role. Existing untagged state keys stay readable;
a start without a tag keeps the old names.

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
agents by name, tag and runner in text and JSON. The aggregate
`boss status --json` is a top-level object with the role
status (`profile`, `agents`, `roles`, ...) and an `applies` array, so the
profile and resolved agents are reported even when no apply exists. During
finish/park each reviewer sidecar is handled independently: a closed or dead
tab drops its own sidecar while only an unclosed tab keeps its ownership
record. A profile
name that is not defined, or a malformed config, fails with a clear error
before any claim, journal write, state write or early return on dispatch,
retrigger, resume and mission next. Retrigger and resume keep the recorded
apply runner: a selected profile that resolves the apply role to another runner
is refused with `profile_runner_conflict` before any side effect instead of
being ignored.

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
