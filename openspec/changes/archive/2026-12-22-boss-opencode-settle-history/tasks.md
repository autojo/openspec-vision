# Tasks

## 1. Paginated OpenCode message history

- [x] 1.1 Update `opencode_session_messages_json` in
      `runtime/bin/boss-lib.sh` to request `limit=200` and follow the API
      cursor across bounded pages, deduplicating by message id and preserving
      the existing array return shape for stubs; verify short sessions still
      work with one page and a page failure returns unreadable evidence
- [x] 1.2 Add regression fixtures for a >50-message session where the prompt
      is older than the first page and a >200-message session spanning
      multiple cursor pages; verify `opencode_session_turn_evidence_json`
      finds `delivered=true`, the post-delivery idle marker and settles
- [x] 1.3 Bound the page walk with a safety cap and record `message_count`,
      `pages_read` and `history_capped` in settle diagnostics where available;
      verify the cap is reported rather than silently truncating evidence

## 2. Terminal-session fallback

- [x] 2.1 Extend `wait_opencode_settle` to allow the terminal-session
      fallback only when session detail has a terminal succeeded/idle state
      after `prompt_start`, `idle >= busy`, active=false and running jobs=0,
      using the same two-confirmation polling; verify fallback diagnostics and
      journal identify the evidence path
- [x] 2.2 Keep busy sessions, running background jobs, pre-prompt idle
      markers and unreadable session/job/active evidence on the existing
      fail-closed paths; verify no settlement or timeout bypass occurs
- [x] 2.3 Add end-to-end regressions (including the Komcierge/Whoop4All
      long-session pattern) showing the turn settles instead of waiting for
      `worker_settle_timeout`, while genuine timeout/unreadable cases remain
      unchanged
- [x] 2.4 Persist a bounded live `settle_diagnostic` while waiting (delivered,
      message count/pages, active, jobs, idle/outcome, elapsed) and expose it
      in `boss status`/JSON and journal; verify a long wait shows the diagnostic
      before timeout/pause and successful settlement clears it
- [x] 2.5 Update `README.md` and `boss/SKILL.md` settlement documentation;
      verify the documented rule matches the new helper, fallback and live
      diagnostic behavior

## 3. Release and integration gate

- [x] 3.1 Update `CHANGELOG.md`, bump `BOSS_VERSION` and regenerate
      `runtime/MANIFEST.sha256`; verify `./scripts/runtime-manifest.sh --verify`,
      `bash -n`, `shellcheck -S warning`, `git diff --check` and
      `openspec validate --all --strict`
- [x] 3.2 Run the full suite synchronously through
      `boss run-locked --project /home/ps/work/vision-skill -- bash -lc './tests/run.sh'`
      with the tree frozen and report the executed test count and result

## Verification

- Runtime acceptance gate for `boss-opencode-settle-history` reviewed commit
  `8d5337d` (`boss-opencode-settle-history-test-I6fGqeYb`,
  2026-12-22T16:29:15, exit_code 0): **2004 passed, 0 failed**; log
  `/home/ps/.local/state/openspec-boss/logs/boss-opencode-settle-history-test-I6fGqeYb`.
- Review-fix focused diagnostics: paginated history **33/33**, paged and
  fallback e2e **22/22**, fallback rejection and preflight-idle **21/21**,
  live diagnostics **18/18**.
- Static checks: `./scripts/runtime-manifest.sh --verify` **15 files OK**;
  `bash -n`, `shellcheck -S warning` and `git diff --check` clean;
  `openspec validate --all --strict` **20 passed, 0 failed**.

## Workflow follow-up

- Archive the change after review requirements are satisfied.
- Verify the archived specs and runtime manifest.
