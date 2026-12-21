# Tasks

## 1. Claude Code spellings and prompt gate

- [x] 1.1 Correct the Claude entries in `runtime/bin/boss-lib.sh`
      (`apply_template_for`, `engine_command`, `plan_prompt_for`) so explore,
      propose and apply use `/openspec-explore`, `/openspec-propose` and
      `/openspec-apply-change`; verify with `tests/run.sh` prompt/template
      assertions and new regressions that Codex and OpenCode spellings stay
      unchanged
- [x] 1.2 Update the plan-prompt validation for Claude to reject
      `/opsx:explore`, `/opsx:propose` and `/opsx-apply` spellings with
      `plan_prompt_engine`; verify the failing prompt starts no worker and
      records the expected error
- [x] 1.3 Correct the `boss init`/test fixture Claude template to
      `apply = "/openspec-apply-change {change}"`; verify a generated config
      contains the corrected template and no `/opsx:apply` Claude default
- [x] 1.4 Update `README.md` and `boss/SKILL.md` to document the engine
      spellings table including Claude and Codex/OpenCode; verify the docs no
      longer contain a Claude `/opsx:apply` example

## 2. Doctor warning and integration

- [x] 2.1 Add a read-only `boss doctor` check for Claude runners whose
      `apply` template uses a legacy `/opsx:` spelling or lacks
      `openspec-apply-change`; verify it warns with the runner and expected
      command and leaves `boss.toml` byte-identical
- [x] 2.2 Add doctor regressions for a legacy Claude template, a valid
      `/openspec-apply-change {change}` template and a custom template; verify
      the warning is advisory and a valid template reports ok
- [x] 2.3 Update `CHANGELOG.md`, bump `BOSS_VERSION` and regenerate
      `runtime/MANIFEST.sha256`; verify manifest, `bash -n`,
      `shellcheck -S warning`, `git diff --check` and
      `openspec validate --all --strict`
- [x] 2.4 Run the full suite synchronously through
      `boss run-locked --project /home/ps/work/vision-skill -- bash -lc './tests/run.sh'`
      with the tree frozen and report the executed test count and result
- [x] 2.5 Append the quota-pause journal entry before exposing `waiting_quota`
      state in `runtime/bin/boss-run.sh`; assert the ordering directly in
      `tests/run.sh`

## Verification

- The worker deferred the direct `boss run-locked` run because the boss runtime
  owns the acceptance test gate. The runtime gate for commit `0859dee`
  executed the full suite after the operator raised `tests.timeout_s` to 1800:
  **1768 passed, 0 failed**
  (log `/home/ps/.local/state/openspec-boss/logs/boss-claude-openspec-spelling-test-tbfltasQ`).
  The following review-fix commit adds a direct quota-ordering assertion and
  version parser guards; the next runtime gate reruns the full suite.

## Workflow follow-up

- Archive the change after review requirements are satisfied.
- Verify the archived specs and runtime manifest.
