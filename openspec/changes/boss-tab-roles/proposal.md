# Proposal

## Why

The Explorer decides what to build, checks the diff and coordinates the run –
that work does not need an expensive model. Planning and the independent review
do: they carry the design decisions and the blind-spot check. Today both run as
headless OpenCode sessions (`boss plan start`, `boss job --role review`). They
are invisible, depend on the shared OpenCode server, pin the model only through
`[jobs]`, and cannot be addressed like an agent in a tab. An Anthropic model
through OpenCode is also slower and more expensive than Claude Code on the
existing subscription.

A spike confirmed the alternative: `opencode mini` is a full interactive Herdr
agent and accepts `--model provider/model#variant` (DeepSeek `#max`, GPT-6.2 Sol
`#xhigh`); Claude Code also runs as a Herdr agent. The planner and the reviewer
can therefore be real tabs while the boss stays cheap.

## What Changes

- **The boss stays cheap.** The Explorer runs on DeepSeek and neither plans nor
  reviews in its own seat; planning and the independent review each get their
  own tab.
- **Plan tab.** `boss plan start` creates a tab in the boss workspace, starts
  `plan-<change>` with the plan runner (`opencode mini` or `claude`) and sends
  `/opsx-explore …` followed by `/opsx-propose …`. No headless `opencode run`,
  no `--agent` subagent.
- **Review tab.** A new start path creates a review tab, starts
  `review-<change>` read-only (OpenCode `boss-review` or Claude with a read-only
  tool policy), and keeps the session open for the second round. The Explorer no
  longer uses `boss job --role review`.
- **Role runners.** `[roles.plan|apply|review]` selects a runner per role;
  apply defaults to DeepSeek, plan to GPT-6.2 Sol or Claude Opus, and review to
  a vendor other than the applying one. `runner:` in a change or mission bullet
  and `--runner` override it per run.
- **Engine spelling.** The prompt uses the engine's real OpenSpec command
  spelling (`/opsx-explore` on OpenCode, `/opsx:explore` on Claude Code).
- **Workspace.** The plan tab lives in the boss workspace; apply and review
  live in the apply or worktree workspace. `max_parallel = 4` and the worktree
  isolation stay unchanged.
- **Prompt delivery.** A `agent_prompt_stalled` on a very fast turn is checked
  against the pane output before a retry, so a prompt is never sent twice.

The existing additive `boss job` path stays for compatibility but is no longer
used by the skill for planning or review.

## Capabilities

### New Capabilities

- `boss-agent-tabs`: role runners for plan, apply and review, their Herdr tab
  lifecycles, workspace placement, per-engine command spelling and prompt
  delivery.

### Modified Capabilities

- `boss-skill`: the Explorer remains the cheap coordinator; planning and the
  independent review run in their own tabs instead of the Explorer seat or a
  subagent.

## Impact

- `runtime/bin/boss-jobs.sh` (plan start), `boss-apply.sh`/`boss-review.sh`
  (review start), `boss-lib.sh` (runner and prompt helpers),
  `config/opencode/agents/`, `install.sh`, `boss/SKILL.md`, `vision/SKILL.md`
  (shared block), `README.md`, `tests/run.sh`.
- No edit to the operator's `boss.toml`; the change ships the defaults and the
  documentation, the live file stays operator-owned.
