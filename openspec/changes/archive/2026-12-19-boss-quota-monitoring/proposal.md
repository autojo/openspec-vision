# Proposal

## Why

The autonomous boss can start Claude Code or Codex workers when a subscription
quota window (five-hour or weekly) is already exhausted or nearly empty. A
worker then stops early, while the loop may continue into tests or fix rounds
or wait for a manual `boss resume`. The runtime needs to see provider quota,
keep a safety buffer, pause the active change or queued start, and continue
automatically after the quota resets.

## What Changes

- Add read-only quota adapters for the two subscription harnesses:
  - Codex: latest session rollout `rate_limits` (`primary` 5h and `secondary`
    weekly windows with `used_percent`, `resets_at` and reached/unlimited state).
  - Claude Code: the existing `~/.claude/state/rate-limits.json` statusline
    state (`five_hour` and `seven_day` windows with usage and reset times).
- Add an optional slim `[quota]` table to the project `boss.toml` with
  configurable stop thresholds (default 90% for the 5h window and 97% for the
  weekly window) and poll interval. Unknown or missing quota data allows work
  with a visible warning rather than deadlocking the project.
- Before starting a change or any explore/apply/review/fix worker, check the
  quota for that runner's harness; if a window is blocked, do not create/start
  work and enter `waiting_quota` with the reset time.
- After every worker turn, check quota again before advancing; a blocked
  result keeps the active change and phase intact, runs no tests/fix rounds or
  commit, and waits for the reset.
- `boss run` itself waits and polls until the reset (checking `boss stop`), then
  resumes the same active change/phase or next queued change automatically.
  Persist the waiting state so a restarted `boss run` resumes waiting after a
  crash/reboot.
- Show quota state, blocking window, threshold and `resume_at` in
  `boss status`, `boss run --json` and the journal; let `boss doctor` report
  quota source availability/freshness.

## Capabilities

### New Capabilities

- `boss-quota-monitoring`: provider quota adapters, threshold evaluation,
  preflight checks, `waiting_quota` pause/wait/resume behavior, and quota
  visibility in status, run output, journal and doctor.

### Modified Capabilities

- `boss-project-config`: accept and validate the optional `[quota]` table
  (thresholds, enable switch, poll interval, optional per-harness overrides).
- `boss-autonomous-loop`: the loop waits for quota reset instead of requiring
  manual resume, preserves the active phase or queued start, and continues
  automatically after reset.

## Impact

`runtime/bin/boss-lib.sh`, `runtime/bin/boss-run.sh`,
`runtime/bin/boss-status.sh`, `runtime/bin/boss-doctor.sh`,
`runtime/lib/boss_model.py` (or a small quota helper), `boss/SKILL.md`,
`README.md`, `CHANGELOG.md`, `runtime/MANIFEST.sha256`, and `tests/run.sh`.
Provider quota files are read-only; the runtime never writes provider state
and does not change `~/.claude/hooks/usage-guard.sh` automatically (doctor
reports its status; operators may retire the old hook).
