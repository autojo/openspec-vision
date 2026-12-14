# Design

## Context

See `proposal.md`. `runner_commit_block` (`boss-apply.sh:7`) turns `.commit`
into the prompt block. `cmd_dispatch` takes `--note` and `dispatch_change`
composes the prompt. The state records `commit_policy`, but the dispatch result
(`boss-apply.sh:1355-1366`) omits it.

## Goals / Non-Goals

**Goals:** warn on contradiction, expose the policy in JSON.

**Non-Goals:** changing the runner commit policy, rewriting the note, blocking
the dispatch.

## Decisions

### 1. Warning, not refusal

`dispatch_change` adds a warning to the existing `warnings` array when the note
matches the opposite policy. It never changes the note or blocks. *Alternative
rejected:* rejecting the dispatch makes the operator guess which rule wins.

### 2. JSON field

The started/already-running result includes `commit_policy` (the same value the
state stores) so a caller sees the effective policy without reading the state.

### 3. Matching

Case-insensitive phrases: `do not commit`, `don't commit`, `no commit`,
`nicht committen`, `commit your work`, `committe`. The warning names the runner
and policy. False positives are acceptable for a warning.

## Risks / Trade-offs

- A note can phrase the opposite in another language; the warning is best
  effort, the prompt still carries the authoritative commit block.
