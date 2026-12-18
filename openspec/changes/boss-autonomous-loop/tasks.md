# Tasks

## 1. Project configuration

- [ ] 1.1 Replace global `boss.toml` resolution with project-root discovery
      (`--project <path>`, current checkout or Git root), remove the global
      `[projects]` registry and reject a missing project config without falling
      back to another file; verify with temporary projects and a junk global
      config fixture that the project file alone decides runners.
- [ ] 1.2 Define and validate the slim project schema (`roles`, runner
      definitions, minimal model metadata, test command/timeout, optional review
      runner), reject the old global-only tables, keep the file operator-owned
      and add a doctor warning when `boss.toml` is tracked by Git; verify schema
      unit tests, existing-file immutability and a tracked-config doctor warning.
- [ ] 1.3 Update the installer/template and README for project-local ignored
      config generation, verify generated config resolves a Codex/Claude/OpenCode
      role in a temporary project, and document that no global `boss.toml` is
      created or read.

## 2. Loop state, queue and visibility

- [ ] 2.1 Add the project queue (`openspec/queue.md`), optional short goal
      (`openspec/goal.md`) and `.boss/` ignored state (`state.json`,
      `journal.md`); verify backlog priority, goal-derived next change and
      visible status updates in a temporary project.
- [ ] 2.2 Add the project-scoped run lock and a `boss stop` request that stops
      at the next safe boundary, leaves branch/queue/state inspectable, and
      resumes the same active change after a simulated crash/restart without
      creating a duplicate; verify stop/resume/crash fixtures and lock conflict.
- [ ] 2.3 Add the `boss status`/queue/journal views showing active change,
      phase, branch, worker, last test/review result and the next queued or
      derived change; verify JSON and text output from seeded temporary state.

## 3. Native Herdr workers and model verification

- [ ] 3.1 Unify Codex, Claude Code and OpenCode role starts on the native Herdr
      tab path (`--kind <harness>`) with project-config runner arguments; verify
      apply, review and `boss session` starts for all three harness kinds in the
      Herdr stub.
- [ ] 3.2 Verify declared model/effort after the first answer through the
      harness session record or OpenCode API, reporting
      `confirmed`/`mismatch`/`unverifiable` without fabricating confirmation;
      verify readable, missing, unknown and mismatch fixtures for all three
      harnesses.
- [ ] 3.3 Remove the ACP transport, supervisor, sockets, permissions ledger,
      pre-prompt model gate and ACP-only config paths; verify no runtime module
      starts an ACP process and the full suite has no ACP supervisor leftovers.

## 4. Serial change lifecycle

- [ ] 4.1 Implement exploration and apply orchestration for exactly one active
      change in the project checkout on a `boss/<change>` branch, with no
      worktree creation and no second active change; verify exploration writes
      change artifacts before apply and a second dispatch is refused/queued.
- [ ] 4.2 Implement the hard test gate from the project config: require a
      positive test count and return failed/timeout/zero-test results to the
      apply worker instead of archiving; verify green, failing, timeout and
      zero-test fixtures.
- [ ] 4.3 Implement the optional review stage: run only when a review runner is
      configured, send findings back to the active apply worker and repeat
      until clean; verify configured review loop, finding fix round and
      review-disabled fast path.
- [ ] 4.4 Implement commit, OpenSpec archive, fast-forward/merge to the base
      branch, branch cleanup and queue/journal continuation, updating status
      after every archived change and stopping when the operator requests it or
      no next change can be derived; verify with a temporary Git project through
      two archived changes and a stop.

## 5. Remove obsolete surfaces and simplify the skill

- [ ] 5.1 Remove worktrees, parallel missions, slots and mission/queue conflict
      machinery from runtime, commands and wrappers; verify removed command
      entry points fail cleanly or disappear and no worktree is created by the
      new loop.
- [ ] 5.2 Replace `boss/SKILL.md` and `vision/SKILL.md` with one small `boss`
      skill covering goal/queue, per-change exploration, native workers, tests,
      optional review, archive and stop/recovery, with the evidence/reporting
      rules inline; verify the skill drift test is replaced by a single-skill
      check and the documented loop matches the runtime help.
- [ ] 5.3 Remove the ACP, worktree, parallel-mission and vision-planning specs
      and update the remaining specs per the deltas; verify
      `openspec validate --all --strict` passes and no active spec claims ACP,
      worktrees, parallel missions or a vision skill remains.

## 6. Integration and rollout

- [ ] 6.1 Update `install.sh`, command wrapper generation, README, CHANGELOG,
      `BOSS_VERSION`, the version expectation and `runtime/MANIFEST.sha256` for
      the single-skill/project-config/native-tab surface; verify manifest
      `--verify`, generated-wrapper check and installer in a temporary HOME.
- [ ] 6.2 Run shell/Python syntax checks, `shellcheck -S warning`,
      `git diff --check`, `openspec validate --all --strict` and the full test
      suite (through the locked test command), verifying zero failures and no
      leftover worker/test processes.
- [ ] 6.3 Triage the existing active changes: park/supersede changes that only
      serve ACP, worktrees, vision or parallel missions, and document which
      independent changes remain relevant; verify `openspec list` shows a
      consistent open-change set.

## Workflow follow-up

- After independent review and merge, run `./install.sh` from the merged base,
  verify installed version/skills and native Herdr worker starts, and archive
  this change.
- Leave the operator's existing global `boss.toml` untouched; create project
  `boss.toml` files only when the operator requests them.
