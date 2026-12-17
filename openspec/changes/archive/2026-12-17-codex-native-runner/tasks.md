# Tasks

## 1. Codex runner validation and start arguments

- [x] 1.1 Extend `resolve_runner` to validate Codex `model`, `effort` and
      optional `profile`, rejecting duplicate model/effort/profile flags in
      `args` (`--model`/`-m`, `model_reasoning_effort` in `--config`/`-c`,
      `--profile`/`-p`); verify with config fixtures for each duplicate error
      and a clean Codex runner.
- [x] 1.2 Add one shared Codex start-argument builder used by
      `runner_args_of` and the role-tab adapter: map `model` to `--model`,
      `effort` to `--config model_reasoning_effort=<value>`, `profile` to
      `--profile`; pass explicit `args`; add
      `--dangerously-bypass-approvals-and-sandbox` unless explicit sandbox,
      approval or bypass flags exist, and never duplicate it. Verify with tests
      for default bypass, explicit precedence, no-duplicate, model/effort and
      profile mapping.
- [x] 1.3 Wire Codex native apply/session starts through the shared builder in
      `boss-apply.sh`/`boss-run.sh` and verify the fake Herdr start log contains
      `--kind codex` plus the expected flags.
- [x] 1.4 Document the Codex runner fields (`model`, `effort`, `profile`,
      bypass default) in `README.md` and verify the field table names them.

## 2. Codex engine spellings and role tabs

- [x] 2.1 Extend `engine_command` for `codex`: `explore` ->
      `$openspec-explore`, `propose` -> `$openspec-propose`; keep the existing
      `codex` apply template. Verify unit tests for both spellings and an
      unknown Codex command error.
- [x] 2.2 Extend `engine_start_args` with a Codex plan/review tab adapter using
      the shared start-argument builder (model, effort, profile, bypass default)
      and no ACP; verify tab start argv and the existing ACP-plan refusal still
      holds.
- [x] 2.3 Extend `plan_prompt_for` with explicit per-engine accepted/rejected
      spellings: Codex accepts `$openspec-explore` and names
      `$openspec-propose`, rejects `/opsx-explore`, `/opsx:explore`,
      `/opsx-propose` and `/opsx:propose` with `plan_prompt_engine`; verify with
      plan-start tests and replace the old tests that expected Codex to fail
      with `unknown_engine`.
- [x] 2.4 Update the shared RUN block in `vision/SKILL.md` with Codex engine
      spellings and synchronise `boss/SKILL.md` byte-for-byte; verify the
      shared-block drift test and README spelling text.

## 3. Codex model gate and verification

- [x] 3.1 Treat native `codex` as model-pinnable in `model_runner_pinned` and
      `model_pinned_runners`; verify `boss status`/model checks do not report a
      declared Codex model as unpinned and the existing provider/vendor gate
      still applies.
- [x] 3.2 Verify `billing = "quota"` Codex models dispatch without a pre-prompt
      confirmation while a `billing = "metered"` Codex model is still refused
      with `model_confirmation_late`; add regression tests for both.
- [x] 3.3 Add a bounded read-only Codex session-record adapter to
      `runtime/lib/boss_model.py` (with a test-injectable session path and
      Herdr session id binding) that reads model/effort when readable and
      reports `confirmed`/`mismatch`; otherwise report `unverifiable` without
      fabricating confirmation. Verify with unit fixtures for confirmed,
      mismatch, missing/unknown record and a quota apply staying unverifiable.
- [x] 3.4 Document Codex subscription billing (`billing = "quota"`), native
      model verification status, and the no-fabricated-confirmation rule in
      `README.md` and the shared RUN block; verify both skill blocks remain
      identical.

## 4. Policy, doctor, installer and release metadata

- [x] 4.1 Make `policy_check` report an empty Codex deny list as `off` and a
      non-empty Codex deny list as `unavailable` with a hint naming bypass mode
      and the missing command-pattern deny list; verify tests for both and that
      no Codex case reports `enforced`.
- [x] 4.2 Extend `boss doctor` with read-only Codex checks: runner binary on
      PATH, Herdr `codex` integration current/unknown, and bypass-boundary
      notes; never write `~/.codex/config.toml`. Verify doctor JSON/text tests
      with present, missing and stale Codex integration.
- [x] 4.3 Extend `install.sh` to install/update `herdr integration install
      codex` with the existing tools and verify `codex: current`; add installer
      tests for refreshed, stale-codex failure and unchanged OpenCode/Claude
      behavior.
- [x] 4.4 Update README, CHANGELOG, the shared skill block's policy/doctor
      wording, `BOSS_VERSION`, the version expectation in `tests/run.sh` and
      regenerate `runtime/MANIFEST.sha256` (and include the new test/manifest
      artifacts); verify manifest `--verify` and docs-only checks pass.

## 5. Integration verification

- [x] 5.1 Run `bash -n` on changed shell files, `python3 -m py_compile` on
      changed Python files, `shellcheck -S warning` on changed runtime files
      and `git diff --check`; verify all are clean.
- [x] 5.2 Run `openspec validate --all --strict` and verify 0 failures.
- [x] 5.3 Run the full `./tests/run.sh` (or `boss test --project
      /home/ps/work/vision-skill`) on the frozen tree and verify 0 failures,
      including all Codex parity and regression tests.

## 6. Independent review round 1 fixes

Review: `reviews/d3613ac74f95ec1a6675208118c1d9f33c691d19-independent-review-deepseek-tab.md`
(verdict `findings`: one P2, four P3).

- [x] 6.1 (P2) Recognise attached short Codex sandbox/approval values
      (`-s<mode>`, `-a<policy>`) in `codex_args_have_bypass_control` so explicit
      operator flags win and the default bypass flag is not appended; add
      builder tests for attached short forms.
- [x] 6.2 (P3) Extend duplicate model/effort/profile validation in
      `resolve_runner` to Codex attached short values (`-m<model>`,
      `-c<key=value>`, `-p<profile>`) and add config fixtures for each.
- [x] 6.3 (P3) Harden the Codex record adapter: with no session id, treat a
      missing/unparseable SQLite timestamp as not matching `since`; bind a
      session id to an exact rollout id/suffix or verified `codex_file_ids`
      rather than a basename substring; add regression tests for both.
- [x] 6.4 (P3) Fix the doctor Codex bypass-boundary wording so an explicit
      `--dangerously-bypass-approvals-and-sandbox` is not reported as
      overriding bypass mode; add a test for the explicit-bypass wording.
- [x] 6.5 (P3) Document the Codex JSONL/thread-state adapters in the README
      repository layout and `--codex-dir`/`BOSS_CODEX_SESSIONS_DIR` in the
      `boss_model.py` usage header.
- [x] 6.6 Run syntax checks, `shellcheck -S warning`, `git diff --check`,
      `openspec validate --all --strict`, manifest regeneration/verification
      and the full suite through `boss test codex-native-runner --project
      /home/ps/work/vision-skill`; commit all fixes.

## Workflow follow-up

- After review and merge, run `./install.sh` from the merged base and verify
  Codex Herdr integration plus installed skills; archive this change when the
  review requirements are satisfied.
