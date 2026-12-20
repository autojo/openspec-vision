# Tasks

## 1. Codex start nudge suppression

- [x] 1.1 In `runtime/bin/boss-lib.sh:codex_start_args`, add
      `--config notice.hide_rate_limit_model_nudge=true` by default for every
      native Codex start, detect an explicit
      `notice.hide_rate_limit_model_nudge` setting in runner `args` for both
      `--config`/`-c` spellings and skip the default when present without
      duplicating the argument; verify with start-argument tests for apply,
      session, plan and review tabs, explicit `true`/`false` overrides and
      preserved model/effort/bypass arguments
- [x] 1.2 Add a regression assertion that building Codex start arguments never
      edits `~/.codex/config.toml` and that the suppression is scoped to the
      invocation; verify the test passes with an unchanged temporary HOME and
      `codex_start_args` output assertions
- [x] 1.3 Update `README.md` and `boss/SKILL.md` with the default nudge
      suppression, the explicit `args` override rule and the no-user-config-edit
      boundary; verify the documentation names
      `notice.hide_rate_limit_model_nudge` and the documented behavior matches
      the tests

## 2. Stalled Codex prompt model-drift diagnosis

- [x] 2.1 Extend the Codex prompt-failure path (`send_prompt` and its callers in
      `boss-apply.sh`, `boss-review.sh` and `boss-run.sh`) so an
      `agent_prompt_stalled`/`timeout` result runs the existing read-only
      `boss_model.py native-confirm` adapter against the bound session and
      returns a distinct model-drift failure code when the actual model differs
      from the declared runner model; verify a stubbed session-model switch
      yields the distinct code, sends no second prompt and leaves a matching
      session returns the normal prompt-failure code
- [x] 2.2 Map the distinct code in `pause_worker_turn_failure` to
      `model_mismatch`, include declared/actual model, the Herdr delivery error
      and a bounded visible pane tail in the result and operator-request
      context, and record the same diagnosis in the journal and supervisor log;
      verify the operator request has `model_mismatch` kind with `retry`/
      `inspect` choices and the declared/actual model fields
- [x] 2.3 Keep `prompt_failed` unchanged for a stalled Codex prompt with a
      matching model or an unverifiable session record, and keep
      `agent_prompt_stalled`/timeout grace-tag acceptance and `agent_blocked`
      retry behavior unchanged; verify both fallback cases send exactly one
      prompt and still create `prompt_failed`
- [x] 2.4 Update `boss/SKILL.md` and `README.md` to explain the
      `model_mismatch` stalled-prompt diagnosis and that the runtime never
      resends a prompt automatically; verify the docs match the emitted status
      and operator-request fields

## 3. End-to-end regression and release gate

- [x] 3.1 Add an integration regression reproducing the quota-reset review
      case: a Codex worker reports low usage, becomes stalled on the next
      prompt, and its session record now names `gpt-6-luna` instead of the
      declared `gpt-6.2-sol`; verify the loop pauses with `model_mismatch`,
      creates `req-*` with declared/actual model and pane evidence, sends no
      duplicate prompt and preserves the active change/phase for retry
- [x] 3.2 Verify the existing no-drift stalled-prompt integration case still
      pauses with `prompt_failed`, and that explicit Codex args overriding the
      nudge setting are preserved in the end-to-end start path
- [x] 3.3 Update `CHANGELOG.md`, bump `BOSS_VERSION` and regenerate
      `runtime/MANIFEST.sha256`; verify `./scripts/runtime-manifest.sh --verify`,
      `./scripts/check-generated.sh`, `bash -n runtime/bin/*.sh`,
      `shellcheck -S warning runtime/bin/* install.sh tests/run.sh`,
      `git diff --check` and `openspec validate --all --strict`
- [x] 3.4 Run the full suite synchronously through
      `boss run-locked --project /home/ps/work/vision-skill -- bash -lc './tests/run.sh'`
      with the tree frozen and report the executed test count and result

## Workflow follow-up

- Archive the change after review requirements are satisfied.
- Verify the archived specs and generated manifest.
