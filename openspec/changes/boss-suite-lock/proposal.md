# Proposal

## Why

The Pi crashes under load whenever several boss-managed test suites run at
once. Three paths run tests without knowing about each other: `boss finish`
(merge/base gate), `boss review <change>` (deterministic test run), and the
apply agent itself (raw `./tests/run.sh` or `npx vitest run`). The existing
`lock_acquire` is a mkdir lock that breaks its holder after 60 seconds, so it
cannot guard a 10-30 minute suite. The operator needs one shared suite lock,
with an opt-out for a fast server.

## What Changes

- Add one machine-wide suite lock file (`$BOSS_STATE_DIR/locks/suite.lock`)
  using `flock`; the kernel releases it on crash or reboot. Write holder
  metadata (pid, boot id, project, change, command, started) next to it.
- Add `[tests] suite_lock = true|false` (default true) and the
  `BOSS_SUITE_LOCK=on|off` override (env wins) so a performant server can turn
  the lock off.
- Add `boss test <change> [--project <p>]`: run the configured/detected test
  command in the apply worktree (or project) under the suite lock, stream
  output, return the exit code, and support `--json`.
- Make `boss finish` take the lock before merging and hold it through the
  merge and base test; make `boss review` hold it around its test run. A lock
  timeout returns `suite_busy` without merging or counting as a test timeout.
- Tell apply agents and the Explorer to run tests through `boss test` instead
  of raw test commands; show the lock state and holder in `boss doctor` and
  `boss status`.
- Tests for serialization, opt-out, holder metadata, timeout, crash release
  and the finish-before-merge order.

## Capabilities

### New Capabilities

- `boss-suite-lock`: the shared test lock, its optional opt-out, the `boss
  test` command, and finish/review integration.

### Modified Capabilities

- `boss-skill`: the apply and Explorer procedure names `boss test` as the only
  suite entry point and explains the optional shared lock.

## Impact

`runtime/bin/boss-lib.sh`, `boss-run.sh`, `boss-review.sh`, `boss-apply.sh`,
the command dispatcher/module for `boss test`, `boss-doctor.sh`,
`boss-status.sh`, `tests/run.sh`, `boss/SKILL.md`, `vision/SKILL.md`
(shared block) and `README.md`. No live `boss.toml` edit.
