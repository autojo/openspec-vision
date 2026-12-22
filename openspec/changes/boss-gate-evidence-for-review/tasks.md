# Tasks

## 1. Bind gate evidence to the committed SHA

- [ ] 1.1 In `runtime/bin/boss-run.sh`, stamp the passing `last_test` result (and the `active.last_test` mirror) with `tested_sha` set to the new commit SHA and `tested_at` after `git_commit_all` succeeds; verify with a regression test that after the serial lifecycle `.boss/state.json` has `.last_test.result == "pass"` and `.last_test.tested_sha == HEAD`.
- [ ] 1.2 Add a `review_gate_evidence_for <project> <sha>` helper in `runtime/bin/boss-lib.sh` that returns compact evidence only when `last_test.result == "pass"`, `tested_sha` matches the SHA, and the recorded change matches; verify with tests for matching, wrong-SHA and missing-result cases.
- [ ] 1.3 Ensure the helper preserves the existing gate fields (`result`, `count`, `command`, `log`, `failed`) and emits nothing for a non-pass or stale result; verify the JSON shape in `tests/run.sh`.

## 2. Scope the review prompt to gate evidence

- [ ] 2.1 Extend `review_prompt_for` to accept optional gate evidence and keep the existing `Independently review the committed OpenSpec change ...` opening line; verify existing review stub expectations still pass.
- [ ] 2.2 Print verified evidence in the review prompt: result, executed test count, configured command, log path and reviewed SHA; verify with a prompt unit test that all fields appear when evidence is supplied.
- [ ] 2.3 Add the reviewer scope rule to the prompt: do not edit code, do not rerun the full configured suite even if project `AGENTS.md` or task lists demand it, read the committed diff/specs/tests and gate log, and use only targeted diagnostics, mutations, typecheck/lint/build; verify the prompt test checks the prohibition and targeted-checks wording.
- [ ] 2.4 For a SHA without matching verified evidence, print the no-evidence variant instructing the reviewer to report a finding instead of running the full suite; verify with a prompt test that the no-evidence wording appears only in that case.
- [ ] 2.5 Wire `review_worker_turn` in `runtime/bin/boss-review.sh` to pass `review_gate_evidence_for` output into `review_prompt_for`; verify with shell/Python smoke checks that the call signature and prompt generation succeed for the existing review flow.

## 3. Update skill, docs and release metadata

- [ ] 3.1 Update `boss/SKILL.md` to state that the runtime gate is the single full acceptance-suite run per tested commit, the reviewer consumes gate evidence plus targeted checks/mutations, and project instructions demanding the full suite from workers or reviewers do not override that boundary; verify with a grep test in `tests/run.sh`.
- [ ] 3.2 Update `README.md` review and serial-lifecycle sections with the same contract and the new `tested_sha` evidence binding; verify with a README content check in `tests/run.sh`.
- [ ] 3.3 Update `CHANGELOG.md`, bump `BOSS_VERSION` in `runtime/bin/boss-lib.sh` to the next minor version, update the version assertion in `tests/run.sh`, and regenerate `runtime/MANIFEST.sha256`; verify `./scripts/runtime-manifest.sh --verify` and `./scripts/gen-commands.sh --check` pass.

## 4. Integration verification

- [ ] 4.1 Run the focused prompt/gate-evidence regression slice in `tests/run.sh` and confirm all new checks pass with no skipped reviewer-prompt assertions.
- [ ] 4.2 Run `bash -n` on changed shell files, `shellcheck -S warning` on them, `git diff --check`, and `openspec validate --all --strict`; confirm no errors.
- [ ] 4.3 Run the configured runtime acceptance gate (`./tests/run.sh` or `boss test`) and confirm it passes with a positive executed test count.

## Workflow follow-up

- After installing the updated runtime, align the Komcierge project `AGENTS.md` and change task templates so apply workers and reviewers are told to rely on the runtime gate evidence and focused diagnostics instead of rerunning the full suite.
