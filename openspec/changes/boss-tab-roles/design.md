# Design

## Context

See `proposal.md` for the motivation. The runtime already builds Herdr tabs for
an apply (`dispatch_change`) and can start a native agent in a pane
(`start_herdr_agent`), wait for readiness and send a verified prompt. ACP
remains the pinned transport for DeepSeek and GPT applies. `boss plan start`
still launches a headless `opencode run --agent boss-plan`, and the independent
review is still an OpenCode job. The spike for this change showed that
`opencode mini` is recognised by Herdr as an interactive agent and accepts
`--model provider/model#variant`; Claude Code is recognised as well and accepts
`--model` and `--effort`.

## Goals / Non-Goals

**Goals:**

- One runner per role (`plan`, `apply`, `review`, optional `boss`) with a
  per-change override.
- Plan and independent review as interactive Herdr tabs, never in the Explorer
  seat and never as a headless job.
- The same review tab and session serves the fix round.
- A read-only boundary for the review on both engines.
- No duplicate prompt when a fast model answers before Herdr sees `working`.

**Non-Goals:**

- Replacing ACP for DeepSeek or GPT applies.
- Automatic model escalation; the plan or the operator pins the runner.
- Changing worktree, locking or `max_parallel` behaviour.
- Removing the additive `boss job` command; only the skill stops using it.

## Decisions

### 1. `[roles]` selects a runner, not a provider/model selector

Add a `[roles]` table whose entries name runners:

```toml
[roles]
plan = "plan-gpt"          # opencode mini, GPT-6.2 Sol #xhigh
apply = "opencode-deepseek" # ACP, DeepSeek #max
review = "review-gpt"      # opencode mini, boss-review
boss = "opencode"          # native, cheap model for `boss session`
```

`resolve_runner` keeps its current order (`--runner`, change/mission bullet,
default). The role default is used when neither is present, except apply, whose
existing default remains. The role entry names a runner so engine, model,
effort, args, policy and apply template stay in one place.

*Alternative rejected:* new `[roles.*]` selector/agent fields duplicate
`[jobs]` and separate the model from the runner that actually applies it.

*Alternative rejected:* reusing `[jobs]` for tabs keeps the OpenCode-only
selector shape and cannot express a Claude runner.

### 2. Plan tab is created in the Explorer's workspace

`boss plan start <scope>` requires `HERDR_ENV=1`, resolves the plan runner,
creates a tab with `herdr tab create --workspace "$BOSS_CALLER_WORKSPACE" --cwd
"$project"`, starts `plan-<scope>` with the runner, waits for readiness, sends
the plan prompt and returns the ids. It writes no state file and starts no
waiter: the tab is the plan session, and the operator talks to it. The Explorer
reads `openspec status` later and never plans in its own seat.

*Alternative rejected:* a detached plan state with a waiter would wake the boss
on every plan question, not only when the plan is done.

*Alternative rejected:* keeping the headless session as a fallback hides the
plan from the operator and reintroduces the subagent.

### 3. Review tab reuses one session across fix rounds

`boss review start <change>` resolves the apply workspace (project checkout or
worktree), looks for a living `review-<change>` agent there and prompts it
again; otherwise it creates the tab, starts the review runner and sends the
first review prompt. The review session stays open until `boss finish` closes
the workspace. The command records no job state; the deterministic
`boss review <change>` check stays unchanged and separate.

*Alternative rejected:* a new job state duplicates the apply state and still
needs a headless process.

### 4. Engine adapters and command spelling

The runner `kind` selects the adapter:

| kind | start command | command spelling |
| --- | --- | --- |
| `opencode` | `opencode mini --model <model>#<variant> --agent <agent> --prompt <text>` | `/opsx-explore`, `/opsx-propose`, `/opsx-apply` |
| `claude` | `claude --model <model> --effort <effort> --permission-mode <mode> <text>` | `/opsx:explore`, `/opsx:propose`, `/opsx:apply` |

The mapping lives next to `apply_template_for`, so a new engine cannot silently
inherit the wrong spelling. An engine without a mapping fails before a tab is
created. `opencode mini` is chosen over the full TUI because the TUI cannot pin
a model per session on V2 (the shared daemon ignores `OPENCODE_CONFIG*`; only
`--standalone` honours it).

*Alternative rejected:* `opencode run` for the plan is not interactive.

*Alternative rejected:* per-tab `OPENCODE_CONFIG` with `--standalone` starts a
private server per tab and loses the shared session store.

### 5. Read-only review per engine

The OpenCode review uses the existing `boss-review` agent profile, which denies
code edits and allows `reviews/**`. Claude Code has no OpenCode agent profile,
so a review runner installs a settings file with `defaultMode: "dontAsk"` and an
allowlist: read-only tools, read-only git/openspec commands, `Edit(reviews/**)`
and `Write(reviews/**)`. Project test scripts are not allowed because they can
write; everything else is denied. The runner passes it with `--settings`.

*Alternative rejected:* `--disallowedTools Edit,Write` blocks the review file as
well and cannot allow a path.

### 6. Prompt delivery is confirmed from the pane

`send_prompt` currently retries on `agent_prompt_stalled`. The spike showed a
fast DeepSeek turn answering in under a second while Herdr still reported the
stall, so a blind retry would send the prompt twice. The new check reads the
pane output and looks for the prompt's first line or a short delivery marker,
and treats a match, or an agent state that left `idle`, as delivered. Only an
unchanged pane and an `idle` agent trigger the retry.

*Alternative rejected:* dropping `--wait` loses the blocked/working signal the
apply path relies on.

### 7. Workspace placement

Plan tabs go to the Explorer's workspace. Apply tabs keep their current
project/worktree workspace. Review tabs use the apply's workspace so they see
the same tree and disappear with `boss finish`. `assert_workspace_free` stays
unchanged: only `apply-*` agents occupy a slot, so a plan tab next to the boss
never blocks a dispatch and worktree applies keep four parallel slots.

### 8. Compatibility

`boss plan start` drops `--selector` and `--agent`; `--runner` replaces them.
The additive `boss job` command, `[jobs]` and the `boss-plan` profile remain for
compatibility, but the skill no longer starts a job for plan or review. The
live `boss.toml` is operator-owned; the change ships documentation and tests,
not an edit to the live file.

## Risks / Trade-offs

- **Claude weekly quota** → the review/plan runner is selectable, so GPT remains
  available. If the quota is exhausted the tab start fails with `agent_not_ready`
  and the pane tail, or the quota message stays visible in the tab; the runtime
  does not detect quota itself and starts no plan or review turn.
- **`opencode mini` UI differs from the full TUI** → Herdr detection is the
  dependency verified by the spike; a failed `agent start` closes the tab and
  reports the engine instead of falling back silently.
- **Claude settings syntax varies by version** → the review start verifies the
  settings file is accepted; a rejected settings file fails the start, it does
  not run an unrestricted review.
- **Fast-model double prompt** → the pane check above; a review of the change
  must include a test with a fake fast turn.
- **Plan tab in a different project workspace** → the tab is created in the
  boss workspace with `--cwd` on the project; Herdr permits an arbitrary cwd per
  tab. If that ever fails, the command reports it instead of creating a
  workspace.

## Migration Plan

1. Add `[roles]` resolution and the engine/spelling helpers.
2. Convert `boss plan start` to the tab path; update its usage and tests.
3. Add `boss review start`; update the skill's independent-review step.
4. Install the Claude review settings file.
5. Update skill text, README and tests; run the suite and `install.sh`.
6. Operator optionally adds `[roles]` to the live `boss.toml`; the code works
   with the existing `default` runner until then.

Rollback: `boss plan start` becomes tab-only, so reverting this change is a
git revert of the runtime and skill commit. The additive `boss job` path stays
in the runtime and is unaffected.
