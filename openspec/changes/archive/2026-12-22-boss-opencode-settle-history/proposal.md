# Proposal

## Why

Long OpenCode worker turns keep stalling Boss for the full two-hour
settlement timeout even when the worker has finished successfully. In
Whoop4All and Komcierge, a session with `outcome: succeeded`, `active: false`,
zero running jobs and a post-prompt idle timestamp was reported as
`delivered=false` simply because `opencode_session_messages_json` reads only
the API's default newest 50 messages; the user prompt carrying the delivery
tag had fallen out of that window. Boss then waited until
`worker_settle_timeout` and paused for an operator request despite completed
work. While waiting, `settle_diagnostic` stays empty and status only shows the
running phase, so the operator cannot see that the worker is already idle,
succeeded and inactive, or why Boss is still waiting.

## What Changes

- Read OpenCode session message history completely enough to find the
  delivered prompt and post-delivery idle marker, using the API's maximum
  page limit and cursor pagination instead of the default 50-message window.
- Add a bounded completion fallback: when a bound session reports
  `outcome: succeeded`, is inactive, has zero running jobs and its idle marker
  is at/after the prompt start, settle the turn and record the fallback
  evidence rather than waiting two hours.
- Keep busy sessions, running background jobs, pre-prompt idle markers and
  unreadable evidence on the existing fail-closed paths.
- Record which evidence path settled the turn (paginated delivery evidence or
  terminal-session fallback) in `settle_diagnostic`/journal and expose the
  live settle evidence while waiting (delivered flag, message count/pages,
  session idle/outcome, active/jobs) in state/status/journal so a stuck wait
  is diagnosable before the timeout.
- Add regressions for >50 and >200 message sessions, active jobs, unreadable
  evidence and live status diagnostics while waiting.
- Update docs, version and manifest.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `boss-autonomous-loop`: OpenCode worker settlement reads paginated message
  history and tolerates an unprovable delivery window only when the bound
  session has completed successfully and is idle with no running jobs.

## Impact

`runtime/bin/boss-lib.sh`, `runtime/bin/boss-status.sh`, `runtime/bin/boss-apply.sh`,
`runtime/bin/boss-review.sh`, `tests/run.sh`, `README.md`, `boss/SKILL.md`,
`CHANGELOG.md`, `BOSS_VERSION` and `runtime/MANIFEST.sha256`. No
`boss.toml`, runner, queue or OpenSpec artifact-format changes.
