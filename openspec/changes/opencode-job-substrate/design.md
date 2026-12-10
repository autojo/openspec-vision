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

### 5. Roles map to models, and review is read-only

Configuration names three roles: `boss` (fixed orchestration model), `apply`
(DeepSeek) and `review` (GPT Sol, another vendor). `boss job start --role`
resolves the model and the OpenCode agent. The review agent denies edit/write
and allows the read-only commands it needs (`git diff`, reading files, tests).
A same-vendor review is not independent; the loop change enforces the gap rule.

*Alternative rejected:* a single model with role prompts; it cannot enforce the
vendor separation or the read-only boundary.

### 6. The result contract is JSON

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
- **Cost of a wrong model** → models are pinned per role and checked before the
  first prompt; a missing model fails the start, not a silent fallback.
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

## Open Questions

- Does `opencode run --session <boss>` deliver a prompt to an idle session and
  queue/fail predictably when it is busy? (Spike before the waiter.)
- Is process exit a reliable settle signal, or should the waiter read the
  session's stop state through `opencode session export`/`api`? (Spike.)
- Does an `--agent` with edit/write denied still allow the review to run
  `git diff` and tests? (Spike.)
