# Tasks

## 1. OpenCode worker identity and settlement

- [x] 1.1 Replace the brief start-only OpenCode session lookup with a bounded
      session resolver/backfill on start, worker reuse and after prompt
      acceptance; persist `session_id` and `session_source = "opencode"`, and
      verify with stubs where the new session appears late and where a reused
      worker starts with no id (assert state records the id)
- [x] 1.2 Make `wait_worker_settle` for OpenCode require an advancing session
      turn (`busy >= prompt_start`, `idle >= busy`) when the OpenCode session
      API is available, remove the Herdr-idle fallback for real OpenCode,
      pass the prompt start timestamp, and pause with a named result when no
      session can be resolved; verify a stub turn still in progress blocks the
      test gate until idle and an unresolved real session pauses instead of
      advancing
- [x] 1.3 Extend the OpenCode branch of `send_prompt` to inspect the delivery
      tag and session activity during the grace period on
      `agent_prompt_stalled`/`timeout`, accept only confirmed delivery, and
      otherwise return `prompt_failed`; verify accepted-tag, advancing-session
      and lost-prompt cases with one prompt submission each
- [x] 1.4 Scope worker model/session updates and `.worker` pointer changes to
      the role that ran the turn so apply verification cannot overwrite the
      review worker; verify a review-then-apply round preserves the review
      worker model/session/role in state

## 2. Turn ownership and race regressions

- [x] 2.1 Finish the worker ownership snapshot only after settlement (and on
      prompt/settle failure) so late worker edits enter `owned_paths` and
      fingerprints; verify a resumed change with late worker edits does not
      pause with `dirty_workspace`
- [x] 2.2 Add a loop regression where an OpenCode apply worker is still
      editing when the prompt call returns: assert the test gate does not
      start until settlement, all edits are owned, and the run advances only
      after the settled turn
- [x] 2.3 Verify a failed OpenCode prompt finishes the turn baseline before
      pausing with `prompt_failed`, and a subsequent resume passes the dirty
      guard for files changed before the failure

## 3. Project limits configuration

- [x] 3.1 Add optional `[limits]` parsing, defaults
      (`max_apply_fix_rounds = 3`, `max_review_rounds = 5`) and validation
      (positive integers, unknown keys/shape rejected with
      `invalid_limits_config`) and surface resolved limits like quota config;
      verify defaults, valid project values and invalid fixtures in
      `tests/run.sh`
- [x] 3.2 Keep `BOSS_MAX_APPLY_FIX_ROUNDS`/`BOSS_MAX_REVIEW_ROUNDS` as
      per-process overrides over project limits; verify precedence and
      `boss config-json`/doctor/status output
- [x] 3.3 Document `[limits]` in README and the `boss init` template comments
      without modifying any live project `boss.toml`, and verify the template
      still parses

## 4. Resumable budget windows

- [x] 4.1 Make `apply_fix_rounds` count consecutive failed test-fix attempts
      in the current window and reset it after a green gate, commit, new
      change or new budget window; verify a later failing gate after a green
      cycle gets a full fix budget
- [x] 4.2 Count review rounds per distinct reviewed commit/window instead of
      every invocation of the same SHA, retain findings at the limit, and
      verify a repeated review of the same commit does not consume a round or
      immediately pause on resume
- [x] 4.3 Store pending findings/failure and make explicit resume from
      `tests_failed`/`review_findings` start a fresh window and dispatch the
      stored fix prompt directly (no redundant gate or same-SHA review);
      verify resume reaches test, commit and next review, while a fresh window
      reaching the limit again still hard-stops
- [x] 4.4 Report effective limits and window counters in journal, status and
      `boss run --json`, and verify a budget pause names the reached limit and
      counter value

## 5. Documentation and integration gate

- [x] 5.1 Update `boss/SKILL.md` for configurable limits and resumable budget
      pauses, update `CHANGELOG.md`, bump `BOSS_VERSION`, and regenerate
      `runtime/MANIFEST.sha256`; verify `./scripts/runtime-manifest.sh --verify`
      and generated-wrapper checks
- [x] 5.2 Run `bash -n` and `shellcheck -S warning` on changed runtime files,
      `git diff --check`, `openspec validate --all --strict`, and the full
      `./tests/run.sh` synchronously; verify all checks green and report the
      executed test count

## Workflow follow-up

- Install the updated runtime only from the merged base after review.
- Decide the operator's komcierge `[limits]` values separately; do not edit the
  live `boss.toml` from this change.
