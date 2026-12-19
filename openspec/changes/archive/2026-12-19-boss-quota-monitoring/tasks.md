# Tasks

## 1. Read-only quota adapters

- [x] 1.1 Add a read-only quota helper that normalizes Codex session rollout
      `rate_limits` (`primary` 5h, `secondary` week, `used_percent`,
      `resets_at`, reached flags) and Claude statusline state
      (`five_hour`/`seven_day` `used_percentage`/`utilization`, `resets_at`),
      with bounded file reads and test-injectable source paths; verify fixtures
      for both harnesses, missing/malformed windows, expired resets and the
      normalized JSON shape.
- [x] 1.2 Add quota fixture tests proving a past reset time makes a window
      fresh, a missing window is `unknown` (never zero), a malformed/oversized
      source is bounded and unknown, and a limit-reached flag marks the
      provider blocked even without percentages; verify no provider file is
      written or changed by a check.

## 2. Project quota configuration

- [x] 2.1 Extend project `boss.toml` validation and defaults for optional
      `[quota]` (`enabled`, `five_hour_stop_percent` default 90,
      `week_stop_percent` default 97, `poll_s` default 60) plus optional
      `claude`/`codex` override tables; verify defaults, valid overrides and
      named errors for invalid percentages/poll intervals/malformed tables.
- [x] 2.2 Document the `[quota]` schema, defaults and unknown-data behavior in
      `README.md` and the shared project-config section; verify the documented
      keys match the validator and config help output.

## 3. Quota gating in the loop

- [x] 3.1 Add a shared quota eligibility evaluator returning
      eligible/blocked/unknown with blocking windows, thresholds, source,
      observed time and `resume_at` (max reset of blocking windows); verify
      unit fixtures for below-threshold, threshold reached, multiple blocking
      windows, expired reset, explicit limit-reached and unknown data.
- [x] 3.2 Call quota preflight before creating a change branch and before every
      explore/apply/test-fix/review/review-fix worker start, using the runner
      kind of that phase; verify blocked starts create no branch, tab or
      worker, preserve pending queue/active phase, and write `waiting_quota`
      with `resume_at`.
- [x] 3.3 Call quota check after every worker turn settles, after finishing
      worker-turn ownership bookkeeping, before tests/fix rounds/review/commit;
      verify a worker that exhausts quota leaves the phase unchanged, runs no
      tests/fix/commit, and records the pause.

## 4. Waiting, stop and automatic resume

- [x] 4.1 Implement the internal `boss run` wait loop from `waiting_quota`:
      persist state/provider/windows/resume_at/context, sleep in `poll_s`
      chunks (or until reset), honour `boss stop` at the next check, re-probe
      at reset/unknown intervals, journal pause/resume, and continue the same
      active change/phase or next queued change; verify with short-reset fake
      clock fixtures for both interrupted active work and a blocked queued
      start.
- [x] 4.2 Make startup/crash recovery preserve and resume `waiting_quota`
      without duplicating a change or clearing the wait prematurely, and keep
      the project run lock while waiting; verify a kill/restart fixture during
      quota wait resumes the same change/queue position.
- [x] 4.3 Expose quota state in `boss status --json`/text and `boss run --json`
      (provider, windows, thresholds, observed time, source, blocked/unknown,
      `waiting_quota`, `resume_at`), and ensure stopped-while-waiting output
      remains truthful; verify seeded status/run output fixtures and update
      README/status documentation.

## 5. Doctor, skill and legacy hook visibility

- [x] 5.1 Extend `boss doctor` read-only quota checks for configured
      Claude/Codex runners: source availability/shape/freshness, unknown/stale
      warnings, legacy `usage-guard.sh` informational status, never writing
      provider files; verify present/missing/stale source doctor JSON/text
      fixtures and untouched provider files.
- [x] 5.2 Update `boss/SKILL.md` to document quota-aware waiting, `boss stop`
      during wait, unknown-data behavior and no manual resume
      required after reset; verify the skill text names `[quota]`, thresholds,
      `waiting_quota` and automatic resume, and update `README.md`/`CHANGELOG.md`
      for the user-visible behavior.

## 6. Integration and rollout

- [x] 6.1 Regenerate `runtime/MANIFEST.sha256`, update `BOSS_VERSION` and the
      version expectation in `tests/run.sh`, and verify manifest `--verify`,
      wrapper generation check and syntax/static checks (`bash -n`,
      `py_compile`, `shellcheck -S warning`, `git diff --check`).
- [x] 6.2 Run `openspec validate --all --strict` and the full locked test suite
      (`boss test boss-quota-monitoring --project /home/ps/work/vision-skill`),
      verifying zero failures, no background wait/test processes left behind,
      and no changes to global/provider files.
- [x] 6.3 Update the existing Claude `usage-guard.sh` guidance in the README
      migration note (operator retires or narrows the legacy hook once the boss
      guard is active; do not rewrite it from the runtime) and verify the
      documented project `boss.toml` example parses with `boss config-json`.

## Workflow follow-up

- After independent review and merge, run `./install.sh` from the merged base,
  verify installed version/skills and run `boss doctor` on a temporary project
  with stubbed Claude/Codex quota sources, and archive this change.
- Leave provider files and `~/.claude/hooks/usage-guard.sh` untouched unless
  the operator explicitly asks to retire the hook.
