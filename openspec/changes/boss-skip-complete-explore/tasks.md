# Tasks

## 1. Explore precheck

- [x] 1.1 In `runtime/bin/boss-run.sh` `explore)` branch, check
      `artifacts_ready "$project" "$active"` before the plan-runner quota
      preflight and `run_exploration`; when ready, journal the skip, set phase
      `apply`, record a visible `exploration_skipped` result and continue to
      the apply branch. Verify with a stub project whose change already has
      proposal/specs/design/tasks that no plan tab or plan prompt is created
      and apply starts; verify an incomplete change still runs the planner
- [x] 1.2 Add a regression for a paused `artifacts_missing` request: start
      with missing artifacts, create them while paused, answer `retry` and
      resume; verify the planner is skipped, apply starts, and the existing
      `artifacts_missing` pause still occurs when artifacts remain missing
- [x] 1.3 Add a regression where the plan runner quota is blocked but the
      apply runner is not: with complete prewritten artifacts the run skips
      the plan quota wait and reaches apply, while an incomplete change still
      blocks on the plan quota gate. Verify the journal does not claim a
      planner ran and queue/journal state stays consistent

## 2. Documentation and release gate

- [x] 2.1 Update `README.md` and `boss/SKILL.md` per-change loop text to
      explain that exploration is skipped when complete artifacts already
      exist, while incomplete artifacts still require planning; verify the
      docs match the journal result and tests
- [x] 2.2 Update `CHANGELOG.md`, bump `BOSS_VERSION` and regenerate
      `runtime/MANIFEST.sha256`; verify `./scripts/runtime-manifest.sh --verify`,
      `bash -n runtime/bin/*.sh tests/run.sh`,
      `shellcheck -S warning runtime/bin/*.sh install.sh tests/run.sh`,
      `git diff --check` and `openspec validate --all --strict`
- [x] 2.3 Run the full suite synchronously through
      `boss run-locked --project /home/ps/work/vision-skill -- bash -lc './tests/run.sh'`
      with the tree frozen and report the executed test count and result

## Workflow follow-up

- Archive the change after review requirements are satisfied.
- Verify the archived specs and runtime manifest.
