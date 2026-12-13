# Design

## Context

See `proposal.md` - Why. The current boss runs applies in Herdr panes or under
an ACP supervisor; the boss is woken by `herdr agent prompt`. This change adds a
second, smaller path beside the old one.

OpenCode already provides the substrate:

```
opencode run --session <id> --model <provider/model> --agent <name> \
             --format json --archived [directory]
opencode session list|export
opencode api ...
```

`OPENCODE_SESSION_ID` is present in the boss's shell environment, so a detached
process can continue the boss session. `opencode session list` shows top-level
sessions, which is what `opencode run --session` creates. The boss is an
OpenCode agent with a fixed model.

OpenCode expresses reasoning effort as a model variant: `opencode run --model
openai/gpt-6.2-sol#max`. The variant must be pinned on the session, agent or job;
the root `model` default does not retain it. GPT-6.2 Sol offers `low`, `medium`,
`high`, `xhigh` and `max`; an unknown variant is a model-resolution error.

## Goals / Non-Goals

**Goals:**

- One job primitive that both apply and review use, with pinned role, model,
  worktree and session id.
- Durable state and a wake that does not need Herdr.
- A structured result the boss can route without interpreting prose.
- A path that later lets the cutover change remove Herdr, ACP and Claude.

**Non-Goals:**

- Rewiring the vision/boss skills or removing the old runtime in this change.
- The apply/review retry loop itself; this change only provides jobs and their
  results. That loop is `opencode-apply-review-loop`.
- Parallel scheduling beyond keeping the existing `max_parallel`/`touches`
  semantics untouched.
- A new review verdict format beyond the minimum the loop needs.

## Decisions

### 1. Independent OpenCode sessions, not harness subagents

A job is an `opencode run --session` session, not the harness `subagent` tool.
The CLI gives an explicit model (`--model`), an agent role (`--agent`), a
top-level session that can be listed, exported and resumed, and a background
server that outlives the boss turn. A harness subagent is a child of the boss
session, has no worktree/model contract and is not listed by
`opencode session list`; it is a good fit for a short interactive review, not
for an hours-long apply.

*Alternative rejected:* the harness `subagent` tool for both roles (wake is
native, but the apply is tied to the boss session and cannot pin a worktree or
model reliably).

### 2. The CLI owns the worktree; `opencode run --worktree` is not used

`opencode run --worktree` creates a worktree, but the job layer needs a known
path, branch, base SHA and cleanup semantics (`boss/<change>`, `park/...`,
`finish --discard`). The job start therefore creates or reuses the worktree with
the existing git/worktree helpers and starts the session with that directory as
its working directory.

*Alternative rejected:* let `opencode run --worktree` create it and read the path
back from session metadata; that adds an API dependency for a deterministic git
operation.

### 3. State is a per-job JSON file under the existing state root

The state carries change, role, phase, session id, worktree, branch, base SHA,
model, round and waiter pid. Writes use a process-unique temp file and the
existing lock pattern. The boss reads only this file (and the structured
result), never the session transcript.

*Alternative rejected:* derive state from `opencode session list`; it does not
carry the change, role, worktree or reviewed SHA.

### 4. The wake is a detached waiter that continues the boss session

`start` spawns a waiter which waits for the job process to exit (or the session
to report a stop), writes the result, then runs:

```
opencode run --session "$BOSS_SESSION_ID" \
  --prompt "Job <id> for <change> settled: boss job status <id>"
```

with retry/backoff and a wake event in the job state. This replaces
`herdr agent prompt` with the OpenCode session store. The waiter is deliberately
small and observable; it is not a scheduler.

*Alternative rejected:* a harness subagent as the waiter (does not exist outside
the boss turn), or a plugin (deferred until the waiter path is proven).

### 5. Roles map to full model selectors, and review is read-only

Configuration names the roles and maps each to a full selector
(`provider/model#variant`): `plan` (strong, own interactive session), `boss`
(fixed orchestration model), `apply` (DeepSeek) and one or more review roles.
This setup uses `review` = Claude Opus 5 at xhigh and `review-gpt` = GPT-6.2 Sol
at xhigh; each keeps its own state, so both can review the same commit. The
variant is the reasoning effort, for example
`claude-agent/claude-opus-5#xhigh`. `boss job start --role` resolves the selector
and the OpenCode agent; `boss plan start` resolves the plan selector. The review agent
denies edits to code and to files outside `reviews/`, allows its own review
file under `reviews/`, and allows the read-only commands it needs (`git diff`,
reading files, tests). A same-vendor review is not independent; the loop change
enforces the gap rule.

The selector is passed verbatim to `opencode run --model`, stored in the job or
plan state, and shown by status. An unknown variant fails at model resolution;
the CLI does not fall back. Pinning on the agent is possible and is the
fallback when a session is started outside the job CLI.

*Alternative rejected:* a single model with role prompts; it cannot enforce the
vendor separation, the read-only boundary or the effort. *Alternative
rejected:* a root `model` default with a separate `--effort` flag; OpenCode
does not have one and the root default drops the variant.

### 6. Planning runs in a tab, not a job

Planning is a conversation: the user talks to the plan tab, the session writes
`openspec/changes/...`, and the result is a committed plan. It therefore does
not use the job waiter or a worktree. `boss plan start <scope>` creates a
`plan-<scope>` Herdr tab in the Explorer's workspace with the `[roles.plan]`
runner, sends the explore-then-propose prompt and returns the pane/tab IDs; the
user continues there. The job API keeps its own apply/review roles and session
ids separately. The boss reads the resulting `openspec status` later and never
plans.

*Alternative rejected:* run planning as a job with a waiter; it would force the
user to talk to the job through the boss and hide the plan session.

### 7. The result contract is JSON

The job writes a JSON object with `status` (`end_turn`, `failed`, `cancelled`),
`session_id`, `model`, `worktree`, `stop_reason`, usage if available, and for
reviews `verdict` (`clean`/`findings`) plus `review_file`. The human-readable
review is a Markdown file; the boss only reads the JSON.

*Alternative rejected:* parse a Markdown verdict line; brittle and invites the
boss to read the review.

## Risks / Trade-offs

- **`opencode run` may block until the turn ends** → the CLI starts it detached
  and the waiter owns the lifecycle; the boss never blocks on it. Verify with a
  spike before implementation.
- **Self-prompt while the boss is busy** → the waiter retries with backoff and
  the result remains in state; a later `boss job status` reconciles.
- **A session can be orphaned** → the session id and worktree stay in state;
  `cancel` and a doctor check can report it. No automatic deletion in v1.
- **Cost of a wrong model or effort** → selectors are pinned per role and
  checked before the first prompt; a missing model or variant fails the start,
  not a silent fallback. `#max` raises reasoning tokens and cost.
- **The variant is not always visible in session metadata** → the state records
  the requested selector and the CLI is the authority; the spike checks what the
  session export exposes.
- **Two orchestration paths during the rebuild** → this path is additive and
  unused by the skills until the cutover; the old path keeps working.

## Migration Plan

1. This change adds the `boss job` substrate beside the current runtime.
2. `opencode-apply-review-loop` builds the apply -> review -> fix -> re-review
   loop on it and the new skills use it.
3. `opencode-only-cutover` removes Herdr/ACP/Claude, switches the installer and
   archives the old path.

Rollback: the new command is additive; deleting its state and reverting the
commit restores the old path. The old runtime is not modified.

## Spike results

- `opencode run --session <boss>` accepts a new prompt while the boss session
  is running it; the session export contained the prompt and the call returned
  0. The waiter still retries a failed call, because a busy turn can delay it.
- The `opencode run` process writes `step_finish` (reason, cost, tokens) to its
  JSON stream before it exits. The waiter waits for the process and reads that
  final event; the session export is not needed for settle detection.
- The installed `boss-review` agent refused a source-file edit and wrote
  `reviews/spike.md`; reads and shell commands stayed available.
- `--model` wins over an agent-pinned variant: an agent with
  `openai/gpt-6.2-sol#high` plus `--model openai/gpt-6.2-sol#max` exported
  `variant: "max"`. The session export exposes the effective variant, so the
  job's selector is auditable.
