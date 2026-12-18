# Proposal

## Why

`boss.toml` is shared by every boss session. `[roles]` holds one default runner
per role, so a session that must use only DeepSeek cannot express that without
editing the global file and breaking other sessions that use their own
planners, reviewers and apply runners. Multiple runners already exist, but
there is no first-class way to have several named plan, apply and review
agents, select a set per session, or run two reviewers for the same change:
the review tab is keyed only by the change (`review-<change>`), and switching
its runner on reuse is refused.

The first change therefore introduces named role agents and a per-session
profile, keeping the existing global `[roles]` defaults untouched.

## What Changes

- Add named agents per role (`[agents.plan.<name>]`, `[agents.apply.<name>]`,
  `[agents.review.<name>]`) that reference a runner and optional overrides.
- Add `[profiles.<name>]` mapping each role to a named agent; a session selects
  a profile via `BOSS_PROFILE`, `--profile`, or `boss session --profile` without
  editing `boss.toml`.
- Resolution order: explicit `--runner`, change/mission `runner:` bullet, the
  selected profile's agent for the role, `[roles]`, then `default`.
- Key plan and review tabs, sidecars and report files by the agent tag so two
  planners can plan the same scope and two reviewers can review the same change
  with distinct files and wakes (`plan-<tag>-<scope>`, `review-<tag>-<change>`,
  `reviews/<sha>-independent-<tag>`).
- Keep `[roles]`, existing runner names and `--runner` fully compatible.
- Document the DeepSeek-only profile as an example; the change does not edit
  the operator's live `boss.toml`.

## Capabilities

### New Capabilities

- `boss-role-agents`: named role agents, session profiles, and per-agent tab
  and review-file identities.

### Modified Capabilities

- `boss-skill`: the procedure names profile selection and multiple reviewers.

## Impact

`runtime/bin/boss`, `boss-lib.sh`, `boss-apply.sh`, `boss-jobs.sh`,
`boss-review.sh`, `boss-run.sh`, `tests/run.sh`, `boss/SKILL.md`,
`vision/SKILL.md` (shared block) and `README.md`.
