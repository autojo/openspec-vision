# Tasks

## 1. Codex settle evidence and timeout

- [x] 1.1 Extend `wait_worker_settle` / Codex settle handling in
      `runtime/bin/boss-lib.sh` to require bounded quiet/complete evidence from
      readable Codex session and project activity after Herdr reports terminal,
      falling back to existing behavior when no evidence is readable; verify
      the evidence fields are recorded in `settle_diagnostic` and journal
- [x] 1.2 Add configurable bounded quiet/guard timeout knobs and preserve the
      existing settle-timeout outcome when activity continues to the deadline;
      verify a stuck worker ends in the named timeout instead of waiting forever
- [x] 1.3 Add regressions simulating early Herdr idle followed by late
      writes/artifacts, a genuinely quiet turn, unreadable Codex session
      evidence and a stuck worker; verify old behavior fails the early-idle
      test and new behavior waits correctly

## 2. Bounded artifact guard in explore

- [x] 2.1 Add a bounded artifact guard in the `explore` branch of
      `runtime/bin/boss-run.sh` after plan-worker settle: poll while worker
      activity or artifact writes continue, advance to apply when
      `artifacts_ready` becomes true, and pause with `artifacts_missing` only
      after the worker is quiet and artifacts remain incomplete
- [x] 2.2 Record artifact mtimes, worker activity evidence and guard outcome
      in state/journal and keep the guard bounded so a stuck worker reaches
      the existing settle timeout; verify the active change remains
      inspectable on both outcomes
- [x] 2.3 Add regressions for late artifact writes avoiding a premature
      `artifacts_missing`, a genuinely missing worker still pausing, an active
      worker extending only within bounds, and the timeout path; verify the
      explore-skip behavior still advances complete prewritten changes
- [x] 2.4 Update `README.md`, `boss/SKILL.md` and `CHANGELOG.md`, bump
      `BOSS_VERSION` and regenerate `runtime/MANIFEST.sha256`; verify manifest,
      `bash -n`, `shellcheck -S warning`, `git diff --check` and
      `openspec validate --all --strict`
- [x] 2.5 Run the full suite synchronously through
      `boss run-locked --project /home/ps/work/vision-skill -- bash -lc './tests/run.sh'`
      with the tree frozen and report the executed test count and result

## 3. Review fixes

- [x] 3.1 Raise the default Codex quiet window, make the Codex artifact guard
      wait through its bounded stabilization deadline (covering gaps longer
      than the quiet window), honor project activity for all worker kinds,
      keep unreadable-evidence fallback terminal-only and use the worker
      `started_ms` fallback for the turn start
- [x] 3.2 Declare and deterministically test the OpenCode running-job floor
      timestamp race fix in scope, and harden the stuck-worker regression
      margins so activity outlives the timeout plus quiet/poll slack
- [x] 3.3 Explicitly scope the unrelated pre-existing OpenSpec proposals/queue
      edits in the apply commit and record verification
- [x] 3.4 Slide the artifact-guard deadline forward while activity or artifact
      writes continue, bounded by `BOSS_ARTIFACT_GUARD_MAX_TIMEOUT_MS` (default
      four times the initial timeout) covering the documented multi-minute
      late-write spans, and add a regression for activity continuing past the
      initial deadline

## Verification

- Parent commit `846f5a7` runtime acceptance gate
  (`boss-codex-settle-guard-test-EAqiijys`): **1890 passed, 0 failed**.
- Reviewed commit `4e4804b` runtime acceptance gate
  (`boss-codex-settle-guard-test-EaygppID`, 2026-12-22T12:50:34,
  `.boss/test-operation.json` exit_code 0): **1905 passed, 0 failed**.
- Review-fix focused diagnostics: Codex settlement / artifact-guard regression
  section **62 passed, 0 failed**; deterministic OpenCode running-job floor
  race regression **1 passed, 0 failed**; `openspec validate --all --strict`
  **21 passed, 0 failed**; runtime manifest **15 files verified**; `bash -n`,
  `shellcheck -S warning` and `git diff --check` clean; round-2 deadline
  extension and bounded-timeout regressions: **13 passed, 0 failed**.

## Workflow follow-up

- Archive the change after review requirements are satisfied.
- Verify the archived specs and runtime manifest.
