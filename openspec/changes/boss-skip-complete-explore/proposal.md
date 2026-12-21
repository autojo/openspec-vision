# Proposal

## Why

Operators sometimes author the full OpenSpec change themselves and put it in
the queue. Today the boss still starts the `explore` phase and launches a plan
worker before checking whether the change already has complete artifacts. In
Komcierge the queued `personalise-the-sweat-rate-from-a-test` change already
contained `proposal.md`, `design.md`, `tasks.md` and capability specs, yet the
boss started a planner anyway; the planner produced nothing and the loop
paused with `artifacts_missing`. This wastes worker turns and quota and makes
prewritten changes look broken.

## What Changes

- In the `explore` phase, check whether the active change already has complete
  OpenSpec artifacts before quota preflight and before starting a plan worker.
- When the artifacts are already complete, skip exploration, record the skip
  in the journal, advance directly to `apply` and continue normally.
- When artifacts are incomplete or missing, run exploration as before and
  keep the existing `artifacts_missing` pause behavior.
- Make the skip work for both a newly queued change and a paused
  `artifacts_missing` request that is retried after the operator supplied the
  missing artifacts.
- Document the skip and add regression coverage for complete, incomplete and
  resumed prewritten changes.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `boss-autonomous-loop`: per-change exploration is skipped when the active
  change already has complete proposal, design, specs and tasks artifacts.

## Impact

`runtime/bin/boss-run.sh`, `tests/run.sh`, `README.md`, `boss/SKILL.md`,
`CHANGELOG.md`, `BOSS_VERSION` and `runtime/MANIFEST.sha256` as needed. No
change to OpenSpec artifact format, runner configuration or project files.
