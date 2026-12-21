# Tasks

## 1. Codex settle evidence and timeout

- [ ] 1.1 Extend `wait_worker_settle` / Codex settle handling in
      `runtime/bin/boss-lib.sh` to require bounded quiet/complete evidence from
      readable Codex session and project activity after Herdr reports terminal,
      falling back to existing behavior when no evidence is readable; verify
      the evidence fields are recorded in `settle_diagnostic` and journal
- [ ] 1.2 Add configurable bounded quiet/guard timeout knobs and preserve the
      existing settle-timeout outcome when activity continues to the deadline;
      verify a stuck worker ends in the named timeout instead of waiting forever
- [ ] 1.3 Add regressions simulating early Herdr idle followed by late
      writes/artifacts, a genuinely quiet turn, unreadable Codex session
      evidence and a stuck worker; verify old behavior fails the early-idle
      test and new behavior waits correctly

## 2. Bounded artifact guard in explore

- [ ] 2.1 Add a bounded artifact guard in the `explore` branch of
      `runtime/bin/boss-run.sh` after plan-worker settle: poll while worker
      activity or artifact writes continue, advance to apply when
      `artifacts_ready` becomes true, and pause with `artifacts_missing` only
      after the worker is quiet and artifacts remain incomplete
- [ ] 2.2 Record artifact mtimes, worker activity evidence and guard outcome
      in state/journal and keep the guard bounded so a stuck worker reaches
      the existing settle timeout; verify the active change remains
      inspectable on both outcomes
- [ ] 2.3 Add regressions for late artifact writes avoiding a premature
      `artifacts_missing`, a genuinely missing worker still pausing, an active
      worker extending only within bounds, and the timeout path; verify the
      explore-skip behavior still advances complete prewritten changes
- [ ] 2.4 Update `README.md`, `boss/SKILL.md` and `CHANGELOG.md`, bump
      `BOSS_VERSION` and regenerate `runtime/MANIFEST.sha256`; verify manifest,
      `bash -n`, `shellcheck -S warning`, `git diff --check` and
      `openspec validate --all --strict`
- [ ] 2.5 Run the full suite synchronously through
      `boss run-locked --project /home/ps/work/vision-skill -- bash -lc './tests/run.sh'`
      with the tree frozen and report the executed test count and result

## Workflow follow-up

- Archive the change after review requirements are satisfied.
- Verify the archived specs and runtime manifest.
