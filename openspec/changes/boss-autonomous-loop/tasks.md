# Tasks

## 1. Project configuration

- [x] 1.1 Replace global `boss.toml` resolution with project-root discovery
      (`--project <path>`, current checkout or Git root), remove the global
      `[projects]` registry and reject a missing project config without falling
      back to another file; verify with temporary projects and a junk global
      config fixture that the project file alone decides runners.
- [x] 1.2 Define and validate the slim project schema (`roles`, runner
      definitions, minimal model metadata, test command/timeout, optional review
      runner), reject the old global-only tables, keep the file operator-owned
      and add a doctor warning when `boss.toml` is tracked by Git; verify schema
      unit tests, existing-file immutability and a tracked-config doctor warning.
- [x] 1.3 Update the installer/template and README for project-local ignored
      config generation, verify generated config resolves a Codex/Claude/OpenCode
      role in a temporary project, and document that no global `boss.toml` is
      created or read.

## 2. Loop state, queue and visibility

- [x] 2.1 Add the project queue (`openspec/queue.md`), optional short goal
      (`openspec/goal.md`) and `.boss/` ignored state (`state.json`,
      `journal.md`); verify backlog priority, goal-derived next change and
      visible status updates in a temporary project.
- [x] 2.2 Add the project-scoped run lock and a `boss stop` request that stops
      at the next safe boundary, leaves branch/queue/state inspectable, and
      resumes the same active change after a simulated crash/restart without
      creating a duplicate; verify stop/resume/crash fixtures and lock conflict.
- [x] 2.3 Add the `boss status`/queue/journal views showing active change,
      phase, branch, worker, last test/review result and the next queued or
      derived change; verify JSON and text output from seeded temporary state.

## 3. Native Herdr workers and model verification

- [x] 3.1 Unify Codex, Claude Code and OpenCode role starts on the native Herdr
      tab path (`--kind <harness>`) with project-config runner arguments; verify
      apply, review and `boss session` starts for all three harness kinds in the
      Herdr stub.
- [x] 3.2 Verify declared model/effort after the first answer through the
      harness session record or OpenCode API, reporting
      `confirmed`/`mismatch`/`unverifiable` without fabricating confirmation;
      verify readable, missing, unknown and mismatch fixtures for all three
      harnesses.
- [x] 3.3 Remove the ACP transport, supervisor, sockets, permissions ledger,
      pre-prompt model gate and ACP-only config paths; verify no runtime module
      starts an ACP process and the full suite has no ACP supervisor leftovers.

## 4. Serial change lifecycle

- [x] 4.1 Implement exploration and apply orchestration for exactly one active
      change in the project checkout on a `boss/<change>` branch, with no
      worktree creation and no second active change; verify exploration writes
      change artifacts before apply and a second dispatch is refused/queued.
- [x] 4.2 Implement the hard test gate from the project config: require a
      positive test count and return failed/timeout/zero-test results to the
      apply worker instead of archiving; verify green, failing, timeout and
      zero-test fixtures.
- [x] 4.3 Implement the optional review stage: run only when a review runner is
      configured, send findings back to the active apply worker and repeat
      until clean; verify configured review loop, finding fix round and
      review-disabled fast path.
- [x] 4.4 Implement commit, OpenSpec archive, fast-forward/merge to the base
      branch, branch cleanup and queue/journal continuation, updating status
      after every archived change and stopping when the operator requests it or
      no next change can be derived; verify with a temporary Git project through
      two archived changes and a stop.

## 5. Remove obsolete surfaces and simplify the skill

- [x] 5.1 Remove worktrees, parallel missions, slots and mission/queue conflict
      machinery from runtime, commands and wrappers; verify removed command
      entry points fail cleanly or disappear and no worktree is created by the
      new loop.
- [x] 5.2 Replace `boss/SKILL.md` and `vision/SKILL.md` with one small `boss`
      skill covering goal/queue, per-change exploration, native workers, tests,
      optional review, archive and stop/recovery, with the evidence/reporting
      rules inline; verify the skill drift test is replaced by a single-skill
      check and the documented loop matches the runtime help.
- [x] 5.3 Remove the ACP, worktree, parallel-mission and vision-planning specs
      and update the remaining specs per the deltas; verify
      `openspec validate --all --strict` passes and no active spec claims ACP,
      worktrees, parallel missions or a vision skill remains.

## 6. Integration and rollout

- [x] 6.1 Update `install.sh`, command wrapper generation, README, CHANGELOG,
      `BOSS_VERSION`, the version expectation and `runtime/MANIFEST.sha256` for
      the single-skill/project-config/native-tab surface; verify manifest
      `--verify`, generated-wrapper check and installer in a temporary HOME.
- [x] 6.2 Run shell/Python syntax checks, `shellcheck -S warning`,
      `git diff --check`, `openspec validate --all --strict` and the full test
      suite (through the locked test command), verifying zero failures and no
      leftover worker/test processes.
- [x] 6.3 Triage the existing active changes: park/supersede changes that only
      serve ACP, worktrees, vision or parallel missions, and document which
      independent changes remain relevant; verify `openspec list` shows a
      consistent open-change set.

## 7. Independent review round 1 fixes

Review: `reviews/f04b55d8f2b524114b7504a62bcfba38404f0e09-independent-review-deepseek-tab.md`
(verdict `findings`: 2 P1, 8 P2; P3 findings are accepted gaps for this round).

- [x] 7.1 (P1) Make the change archives cleanly: keep main specs at their
      pre-change state (or restructure deltas) so `openspec archive
      boss-autonomous-loop --yes` applies every spec add/modify/remove,
      including codex-native-runner changes; add a real archive dry-run/test
      assertion to `tests/run.sh` even when openspec is absent in CI.
- [x] 7.2 (P1) Fix goal-derived loop continuation: do not stop with
      `no_next_change` while a concrete next change was just derived/stored;
      derive a concrete change (or return empty when exhausted), make the stop
      condition depend on no next change, and test a goal-only run without
      `--once`.
- [x] 7.3 (P2) Stop fabricating confirmed effort in `verify_worker_model`: only
      set `effort_confirmed` when the session record names an effort; otherwise
      report null/unverifiable and add a missing-effort fixture.
- [x] 7.4 (P2) Do not report an unpinned runner as model-confirmed: return
      unverifiable/explicit unpinned with `.confirmed` null when no model is
      declared; make `boss init` generate pinned runners or warn, and test both.
- [x] 7.5 (P2) Fix the non-flock run-lock fallback so `run_lock_held` uses the
      same path/liveness check as acquire and `boss stop` works without flock;
      add a no-flock stop fixture.
- [x] 7.6 (P2) Remove the silent archive fallback: a failing
      `openspec archive` must pause/report `archive_failed` and keep the active
      change directory rather than moving it and reporting archived; add a
      failing-openspec fixture.
- [x] 7.7 (P2) Take the project run lock in every state-mutating command
      (`dispatch`, `review`, `test`) as well as `run`/`resume`, or route them
      through one locked helper, and test dispatch/review/test concurrency
      against an active change.
- [x] 7.8 (P2) Clear/recompute `.next_change` when a change starts and exclude
      the active change from status fallback so status never reports the active
      change as next; add an active-change status assertion.
- [x] 7.9 (P2) Resolve the stale `codex-native-runner` requirements: implement
      vendor/billing reporting, policy_check output, provider gate and diagnostics
      or remove those requirements through a proper spec delta; add tests for
      every requirement that remains.
- [x] 7.10 Run syntax checks, `shellcheck -S warning`, `git diff --check`,
      manifest verify, `openspec validate --all --strict`, the archive
      dry-run/check and the full suite through `boss test
      boss-autonomous-loop --project /home/ps/work/vision-skill`; commit all
      fixes.

## 8. Independent review round 2 fixes

Review: `reviews/c2170f847b2900cf279fd7147509ce00eaea69b9-independent-review-deepseek-tab.md`
(verdict `findings`: 2 P2, 4 P3).

- [x] 8.1 (P2) Treat the `.gitignore` lines written by `ensure_project_ignores`
      as boss-owned by the dirty-workspace guard (or document/test a commit
      after init) so `boss init` followed by `boss run` does not immediately
      pause with `dirty_workspace`; add an init-then-run fixture.
- [x] 8.2 (P2) Run the dirty-workspace guard before every new change branch and
      for resumed active changes (excluding only the active change's own
      recorded work) so unrelated operator edits cannot be swept into an
      apply/archive commit; add dirty-second-change and resumed-change fixtures.
- [x] 8.3 (P3) Include provider, vendor and billing metadata in the default
      `boss model check` text output as well as JSON, and test the text output.
- [x] 8.4 (P3) Update the `boss-skill` main spec Purpose so after archive it no
      longer claims vision, missions or a shared run procedure, and assert the
      archived Purpose in the archive dry-run test.
- [x] 8.5 (P3) Exclude the active change from the `boss run --json` next-change
      fallback on paused/stopped/archive_failed outcomes, and assert a paused
      outcome never reports active_change == next_change.
- [x] 8.6 (P3) Isolate the OpenCode exact-effort start-log assertion per role so
      it proves apply/session (and plan/review) map `#effort` correctly, then
      run syntax checks, shellcheck, manifest verify, validate, archive
      dry-run/check and the full suite through `boss test
      boss-autonomous-loop --project /home/ps/work/vision-skill`; commit all
      fixes.

## 9. Independent review round 3 fixes

Review: `reviews/339b2a18bf4b5d0e9f34cab8795571a0f5d6809b-independent-review-deepseek-tab.md`
(verdict `findings`: 3 P2, 3 P3).

- [x] 9.1 (P2) Make crash recovery own the active change's own uncommitted
      work: record/adopt the active change's worker edits across a crash (baseline
      snapshot plus worker-turn diffs or an explicit resume-own-work path) so a
      SIGKILL during apply does not resume with `dirty_workspace`; add a crash
      fixture with a tracked worker edit.
- [x] 9.2 (P2) Stop `state_refresh_owned_paths` adopting unrelated operator
      files into `owned_paths` at refresh/stop time: attribute only paths
      actually changed by the worker turn (or require explicit adoption), and
      add a fixture creating an untracked operator file before test completion
      and `boss stop`.
- [x] 9.3 (P2) Replace append-only `owned_paths`: reset it to the current
      worker-dirty set after each turn and clear it when a commit succeeds (or
      compare against the committed tree) so later operator edits to previously
      touched files are not swept into a commit; add a post-commit
      stale-ownership fixture.
- [x] 9.4 (P3) Require `design.md` in both exploration artifact checks
      (`artifacts_ready` and `artifacts_ready_json.ready`) or document it as
      optional in spec/skill; add a missing-design fixture.
- [x] 9.5 (P3) Compute model `effort_status` independently of model mismatch in
      `confirm()` and assert it in mismatch fixtures.
- [x] 9.6 (P3) Strengthen dirty-guard fixtures to cover edits during a
      multi-change run, unrelated files created before stop/test completion,
      crash after a worker edit, and edits to previously worker-owned files
      after a commit; then run syntax checks, shellcheck, manifest verify,
      validate, archive dry-run/check and full suite through `boss test
      boss-autonomous-loop --project /home/ps/work/vision-skill`; commit all
      fixes.

## 10. Independent review round 4 fixes

Review: `reviews/3c74827b8098ef15712aed848242b03ace968f77-independent-review-deepseek-tab.md`
(verdict `findings`: 1 P2, 2 P3).

- [x] 10.1 (P2) Fingerprint worker-owned paths: store a content fingerprint per
      path in `state_finish_worker_turn` and have `dirty_unowned_paths_json`
      treat an owned path whose current fingerprint differs from the
      worker-turn fingerprint as unowned (or require explicit adoption), so an
      operator edit during the test gate is not swept into the apply commit;
      add a fixture editing an owned file during the test gate.
- [x] 10.2 (P3) Reset all previous change state in `boss dispatch` (`.model`,
      `.last_test`, `.last_review`, `.apply_fix_rounds`, `.plan_worker`,
      `.review_worker`, `.derived_from_goal`) the same way `cmd_run` does, and
      add a dispatch-after-archive fixture that does not delete `.boss`.
- [x] 10.3 (P3) Align `verify_worker_model` effort fields: set
      `effort_confirmed` whenever effort status is confirmed and derive the
      state effort status consistently with the raw result for mismatch and
      unpinned runners; assert both fields in fixture tests, then run syntax
      checks, shellcheck, manifest verify, validate, archive dry-run/check and
      the full suite through `boss test boss-autonomous-loop --project
      /home/ps/work/vision-skill`; commit all fixes.

## 11. Independent review round 5 fixes

Review: `reviews/c4e257db1830c596c9117bd63ea3556ad318738c-independent-review-deepseek-tab.md`
(verdict `findings`: 1 P2).

- [x] 11.1 (P2) Stop the dirty-workspace guard failing open when the working-tree
      snapshot errors: check git/subprocess return codes and propagate an error
      sentinel so callers pause with a diagnostic instead of treating `{}` as
      clean; decode snapshot paths without strict UTF-8 (bytes/surrogateescape)
      so non-UTF-8 dirty paths are still reported; add a fixture with a
      non-UTF-8 dirty path or simulated snapshot failure, then run syntax
      checks, shellcheck, manifest verify, validate, archive dry-run/check and
      the full suite through `boss test boss-autonomous-loop --project
      /home/ps/work/vision-skill`; commit all fixes.

## 12. Independent review round 6 fixes

Review: `reviews/8e7e696f09c4e4f18c3a41a8b6a64f51bdf49d95-independent-review-deepseek-tab.md`
(verdict `findings`: 1 P2, 2 P3).

- [x] 12.1 (P2) Do not leave a stale adoptable `turn_baseline` when
      `state_finish_worker_turn` hits a snapshot error: replace it with an
      error/ownership-unknown marker and make guards pause with a diagnostic
      until resolved; add a fixture with a snapshot failure during a worker
      turn followed by a resume and an operator edit proving the edit is not
      adopted/committed.
- [x] 12.2 (P3) Fix the duplicate resume-pause journal wording (`paused paused
      on resume`) by passing a context without the leading `paused`, and assert
      the journal text in a test.
- [x] 12.3 (P3) Replace the `__snapshot_error__` path-key sentinel with a
      wrapper shape (`{ok:true,paths:{...}}` vs error) or non-path key so a
      legitimate dirty file with that name does not trigger snapshot_error; add
      a fixture with such a file dirty, then run syntax checks, shellcheck,
      manifest verify, validate, archive dry-run/check and the full suite
      through `boss test boss-autonomous-loop --project
      /home/ps/work/vision-skill`; commit all fixes.

## 13. Independent review round 7 fixes

Review: `reviews/533440cf476b80fce4d5983d0e704ca486796a40-independent-review-deepseek-tab.md`
(verdict `findings`: 2 P3, no P1/P2).

- [x] 13.1 (P3) Close every started worker tab after archive by iterating all
      values of `.workers` (deduplicating tab ids) rather than only `.worker`,
      `.review_worker` and `.plan_worker`; add an assertion that every started
      worker tab (including apply in a review-enabled change) is closed exactly
      once.
- [x] 13.2 (P3) Validate `BOSS_TEST_TIMEOUT_S` with the same positive-integer
      rule as `tests.timeout_s` and reject a malformed override with
      `invalid_test_timeout` instead of passing it to `jq --argjson`; add a
      malformed-override fixture, then run syntax checks, shellcheck, manifest
      verify, validate, archive dry-run/check and the full suite through `boss
      test boss-autonomous-loop --project /home/ps/work/vision-skill`; commit
      all fixes.

## Workflow follow-up

- After independent review and merge, run `./install.sh` from the merged base,
  verify installed version/skills and native Herdr worker starts, and archive
  this change.
- Leave the operator's existing global `boss.toml` untouched; create project
  `boss.toml` files only when the operator requests them.
