# Design

## Context

`openspec/queue.md` is the visible operator input for changes. Today
`runtime/lib/boss_state.py` parses only `change` and `status` from Markdown
list or table rows, and `cmd_queue_set` rewrites a matched row as
`- [ ] <change> — <status>`, dropping any extra text. Role resolution in
`boss-lib.sh` uses `config.json .roles.<role>` or falls back to the apply
runner for plan/boss. The queue cannot carry a runner choice per change.

In `whoop4all`, every queued change already had complete artifacts and would
skip exploration; all would inherit `roles.apply = "opencode"` (DeepSeek)
even though `claude-core` exists for band/core work.

## Goals / Non-Goals

**Goals:**

- Let a queue entry name optional `plan`, `apply` and `review` runners.
- Make the effective runner deterministic and visible for every phase.
- Keep the queue file human-readable and safe across status edits.
- Validate unknown runners before any branch, tab or worker is created.

**Non-Goals:**

- No per-change model/effort override separate from a named runner.
- No new queue storage format or database.
- No support for per-change `boss` role override in this change.
- No automatic runner selection based on change content.

## Decisions

### Queue annotation syntax

A trailing bracketed block carries role overrides:

```markdown
- [ ] band-fast-sync — pending [apply=claude-core]
- [ ] polar-sdk-9-1 — pending [plan=claude apply=claude-core review=claude]
- [ ] signal-processing — pending [apply=opencode]
```

The parser extracts only a bracketed block at the end of an entry containing
one or more of `plan=`, `apply=`, `review=` with a non-whitespace runner
name. Parsed queue items gain an optional `runners` object in `boss queue
--json`; all other text remains the existing freeform description and status
source. A malformed bracketed role block is left as description and produces
no override rather than changing status parsing. `boss queue add` accepts
`--plan`, `--apply`, `--review`; `boss queue set` preserves existing overrides
when flags are omitted, changes roles given a runner name, clears a role with
`none` for pending changes (an active change keeps its snapshot), and always
re-renders the canonical suffix in `plan,apply,review` order after the status
rather than dropping it.

Alternative considered: a separate `runners` field in `.openspec.yaml`.
Rejected because the operator wants the mapping visible in the ordered queue
and queue entries are copied/edited by hand.

Alternative considered: using `--runner` on every `boss run`. Rejected
because it is process-global, easy to forget in a supervised queue and cannot
choose different runners for plan, apply and review per change.

### Precedence and snapshot

Resolution per role:

```text
explicit CLI --runner (where supported)
        > active change snapshot
        > queue entry override for that change
        > boss.toml [roles]
```

At the moment a change starts, the run loop reads the queue entry's
`runners` object, validates each named runner through the normal runner
resolution (including existence in `[runners]`), and stores it in state as
`change_runners` (with the change name and source). If an older paused change
has no snapshot, the first resume after this change builds the snapshot from
the queue entry before resolving any role. The snapshot is cleared when the
change is archived or a different change starts. This prevents a queue edit
or `boss queue set` from silently switching the model of a running change.

`resolve_role_runner` is extended to consult the active snapshot for
`plan`/`apply`/`review` unless an explicit CLI runner was passed. The `boss`
role stays project-global. Validation failures use the existing named
`unknown_runner`/config error shape and happen before write/tab work.

### Visibility

`boss status`/`status --json` expose `effective_runners` (role -> runner and
source: cli, queue-snapshot, default) for the active change and the next queue
entry's overrides. The journal records the selected runner when a worker
starts (or notes that exploration was skipped and apply uses its effective
runner). `boss run --json` includes the effective runner per role in its
result. `boss doctor` validates queue override names read-only so a typo is
visible before the change starts.

## Risks / Trade-offs

- **[Freeform descriptions containing `[apply=x]`]** → Only a trailing bracket
  block with supported role keys is treated as metadata; ordinary prose stays
  untouched. Tests cover descriptions that merely mention brackets.
- **[Snapshot ignores later operator fix]** → Changing a running change's
  runner requires stopping it or editing state through supported commands;
  this is intentional to avoid mid-change model switches. The next change
  reads the updated queue entry.
- **[Bracketed metadata in table rows]** → The extractor runs on the full line
  before status parsing so both list and table layouts work; tests cover both.
