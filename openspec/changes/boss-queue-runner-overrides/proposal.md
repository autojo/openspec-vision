# Proposal

## Why

Runner roles are currently project-global (`[roles]` in `boss.toml`). When a
queued change needs a different planner, executor or reviewer, the operator
must edit the project-wide role default and hope no other change needs the
previous runner. In `whoop4all`, `band-fast-sync` skipped exploration because
its artifacts were complete and started apply with the global
`roles.apply = "opencode"` (DeepSeek), even though the project defines and
intends `claude-core` (Opus) for band/core code. The queue is the visible
input for changes, but it cannot express per-change runner intent.

## What Changes

- Extend `openspec/queue.md` entries with optional per-role runner overrides
  for `plan`, `apply` and `review`, while remaining parseable with ordinary
  Markdown list/table entries and ordinary change descriptions.
- Add `boss queue add <change>` flags `--plan <runner>`, `--apply <runner>`
  and `--review <runner>` (and a matching way to update/remove overrides)
  that render the overrides visibly on the queue entry.
- Resolve effective role runners with precedence: explicit CLI `--runner` >
  the active change's per-entry override > project `[roles]` defaults.
- Snapshot the active change's overrides into `.boss/state.json` when the
  change starts so later queue edits, status rewrites or queue removal cannot
  change a running change's runners.
- Preserve overrides when `boss queue set` changes an entry's status and
  report the effective runner per role in journal, `boss status` and
  `boss run --json`.
- Validate override runner names against `[runners]` before starting work and
  fail with a named configuration error instead of starting a tab with an
  unknown runner.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `boss-autonomous-loop`: queue entries may carry per-change plan/apply/review
  runner overrides with documented precedence, state snapshotting, metadata
  preservation and visibility.

## Impact

`runtime/lib/boss_state.py`, `runtime/bin/boss-lib.sh`,
`runtime/bin/boss-run.sh`, `runtime/bin/boss-status.sh`,
`runtime/bin/boss-supervisor.sh` as needed, `tests/run.sh`, `README.md`,
`boss/SKILL.md`, `CHANGELOG.md` and `runtime/MANIFEST.sha256`. The queue file
format stays human-readable Markdown; existing entries without overrides keep
working unchanged.
