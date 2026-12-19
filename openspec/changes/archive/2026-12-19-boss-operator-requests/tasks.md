# Tasks

## 1. Operator request state, CLI and visibility

- [x] 1.1 Add the persisted `pending_request`/`last_request`/`budget_overrides`
      state shape and a request-creation helper with a monotonic, restart-safe
      request id; create one request with tailored context/choices for every
      actionable pause (`tests_failed`, `review_findings`, `prompt_failed`,
      `worker_settle_unavailable`, `worker_settle_timeout`, `model_mismatch`,
      `dirty_workspace`, `snapshot_error`, `archive_failed`,
      `artifacts_missing`, `review_unverifiable`) and none for quota wait,
      `boss stop`, `no_next_change` or normal phase transitions; verify with
      `tests/run.sh` regressions for each covered stop, non-actionable states
      and repeated read-only status without duplicate requests
- [x] 1.2 Add `boss request [--project] [--json]` and `boss answer <id> <choice>
      [--extra-rounds <n>] [--project] [--json]` with choice validation per
      stop kind, positive-integer extra validation, atomic recording without
      starting a run or touching `boss.toml`, named errors
      (`request_not_found`, `no_pending_request`, `invalid_request_choice`,
      `invalid_extra_rounds`, `request_already_answered`) and idempotent
      repetition of the same answer; verify valid, missing, invalid, repeated,
      conflicting and stale-id answers in `tests/run.sh` and that state is
      unchanged on rejection
- [x] 1.3 Expose the pending request, effective limits and budget overrides in
      `boss status` (text and JSON), `boss run --json`, journal entries and a
      readable run notice, and add the new verbs to `boss --help`; verify
      status/run/journal/help output contains the request id, kind, reason,
      choices, exact answer/resume commands and base/effective limits, and
      document the request/answer surface in `README.md`

## 2. Request lifecycle with run, resume and stop

- [x] 2.1 Make plain `boss run` with a pending request (answered or
      unanswered) do no work and return paused with outcome
      `pending_operator_request` plus the request, without re-running a gate or
      review, resetting counters or changing work state; verify existing
      non-pending runs are unchanged and pending runs leave gate/worker counts
      and `pending_fix` untouched
- [x] 2.2 Consume requests on explicit `boss resume`: `continue` resets the
      window and dispatches stored `pending_fix` without re-gating or
      re-reviewing; `continue-extra` applies the per-occurrence override and
      dispatches stored `pending_fix`; `retry` clears the request and resumes
      the paused phase; `inspect` clears the request, records it and leaves the
      loop paused with outcome `operator_inspect`; an unanswered explicit
      resume records the default (`continue` for budget, `retry` otherwise,
      source `resume`) and preserves the old one-command behaviour; verify all
      paths and a new dirty-guard pause creating a new request id in
      `tests/run.sh`
- [x] 2.3 Make `boss stop` cancel a pending request without starting work or
      losing the active change/pending fix state, suppress request creation
      when stop wins a boundary race, and verify pending request and answer
      survive process exit/restart with the same id while a stale answer cannot
      match a newer request; document the lifecycle in `README.md` and verify
      it with restart, stop and stale-id regressions

## 3. Per-occurrence budget continuation

- [x] 3.1 Implement `continue` and `continue-extra --extra-rounds <n>` window
      semantics: `continue` clears any override and resets the counter/window;
      `continue-extra` keeps the counter, raises the reached window limit by
      exactly `n` rounds for that occurrence, records base/extra/effective and
      request id, and grants `n` further rounds before the next pause; verify
      exact exhausted-then-extra round counts for test-fix and review budgets
      in `tests/run.sh`
- [x] 3.2 Expire overrides when their window ends (green gate, commit, clean
      review, archive, new change, fresh `continue`, `inspect`, cancelled
      stop), reset to configured base for later windows/changes, keep
      `boss.toml` byte-identical and environment overrides process-local, and
      report base/extra/effective limits plus override source in status,
      journal and run JSON; verify all expiry paths, config immutability and
      next-pause base limits with regression tests
- [x] 3.3 Document per-occurrence continuation, its expiry and the unchanged
      operator-owned `boss.toml` in `README.md` and add the release entry to
      `CHANGELOG.md`; verify the documented commands match the implemented CLI

## 4. Skill procedure and release metadata

- [x] 4.1 Update `boss/SKILL.md` to present pending requests with stop kind,
      reason, all tailored choices and exact `boss answer`/`boss resume`
      commands, wait for the operator's own decision, never auto-answer or
      auto-resume, never edit `[limits]` in `boss.toml` to unblock one
      occurrence, and explain that extra rounds apply only to the current
      window; add skill/spec regression checks in `tests/run.sh` for the
      required wording and absence of auto-answer or config-edit instructions
- [x] 4.2 Bump `BOSS_VERSION`, update `CHANGELOG.md` release metadata and
      regenerate `runtime/MANIFEST.sha256` with `./scripts/runtime-manifest.sh
      --write`; verify `./scripts/runtime-manifest.sh --verify` and
      `./scripts/gen-commands.sh --check` pass

## 5. Integration verification

- [x] 5.1 Run `bash -n` on changed runtime scripts, `shellcheck -S warning`
      on changed runtime files, `git diff --check`, `openspec validate --all
      --strict`, and the full `./tests/run.sh` synchronously on a frozen tree;
      verify all checks pass and report the executed test count

## Workflow follow-up

- Install the updated runtime only from the merged base after review.
- Decide separately whether komcierge's raised `max_apply_fix_rounds = 10` is
  restored to the configured base now that per-occurrence extra budget is
  available; do not edit the live `boss.toml` from this change.
