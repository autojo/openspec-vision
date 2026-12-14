# Proposal

## Why

A runner with `commit = "agent"` (for example `claude-opus-commit`) receives a
prompt that says "Commit policy: commit your work", while a `--note` can say
"Nicht committen". The two instructions contradict each other and dispatch does
not warn; the dispatch result JSON also does not expose the commit policy.

## What Changes

- Compare the `--note` with the resolved runner's commit policy and add a
  warning when they contradict (agent vs "do not commit"/"nicht committen"/"no
  commit", explorer vs "commit your work").
- Include `commit_policy` in the dispatch result JSON and keep the warning in
  `warnings`.
- Tests for both directions and the JSON field.

## Capabilities

### New Capabilities

- `boss-commit-note-policy`: commit-policy visibility and note conflict
  warning.

### Modified Capabilities

None.

## Impact

`runtime/bin/boss-apply.sh`, `tests/run.sh`, `README.md` and the skill's
dispatch note section.
