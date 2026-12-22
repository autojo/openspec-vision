# Tasks

## 1. Fix OpenCode v2 verification

- [ ] 1.1 Update `runtime/lib/boss_model.py` `opencode_session` to unwrap
      OpenCode v2 `.data` and legacy `.result`/flat shapes, canonicalize
      model refs as `providerID/id`, read effort from `model.variant` with
      latest assistant-message fallback, and treat explicit `default` as an
      effort value; verify with unit fixtures for v2 confirmed, legacy flat,
      missing record and default variant
- [ ] 1.2 Extend the OpenCode test stub in `tests/run.sh` to emit v2
      `{"data": ...}` session/message responses and support `api post` for
      model pin/prompt; verify existing tests and new v2 fixtures pass
- [ ] 1.3 Add regressions for v2 model/effort mismatch (`variant=default`),
      `model-switched` message evidence, independent model/effort reporting
      and missing-record `unverifiable` behavior; verify no false confirmed
      status

## 2. Re-pin model/effort before every OpenCode prompt

- [ ] 2.1 Add a shared OpenCode prompt-preparation helper that reads the
      live session model/effort and restores the declared runner pin via the
      OpenCode API before delivery when drifted; verify initial apply,
      test-fix, review-fix, review and plan prompt paths all call it and pin
      failure fails closed without sending a prompt
- [ ] 2.2 Ensure the prompt delivery path cannot revert the pin (API prompt
      after pin or verified equivalent, preserving delivery tag/nonce and
      idempotent retry behavior); verify a simulated restart resetting a
      reused session to default is re-pinned before the next test-fix and
      review-fix prompt and the assistant messages run at `max`
- [ ] 2.3 Record pin checks/restores/confirmations and any drift evidence in
      state/journal; verify post-turn verification pauses with
      `model_mismatch` declaring actual model/effort before tests, commit or
      review advance, and operator request/status show the mismatch
- [ ] 2.4 Add end-to-end regressions for the observed `max -> default`
      restart/reuse sequence and for unpinned runners staying unverified;
      verify no prompt is delivered at default effort when pinning fails

## 3. Documentation, release and integration

- [ ] 3.1 Update `README.md` and `boss/SKILL.md` with the OpenCode
      pin-before-prompt and v2 model/effort verification contract; update
      `CHANGELOG.md`, bump `BOSS_VERSION` and regenerate
      `runtime/MANIFEST.sha256`; verify manifest, `bash -n`,
      `shellcheck -S warning`, `git diff --check` and
      `openspec validate --all --strict`
- [ ] 3.2 Run the full suite synchronously through
      `boss run-locked --project /home/ps/work/vision-skill -- bash -lc './tests/run.sh'`
      with the tree frozen and report the executed test count and result

## Workflow follow-up

- Archive the change after review requirements are satisfied.
- Verify the archived specs and runtime manifest.
