# Tasks

## 1. OpenCode settlement evidence

- [x] 1.1 Add OpenCode session evidence readers for active sessions, session messages/idle markers, and session-owned running jobs, with bounded deadlines and readable-failure handling. Verify with stub API tests for present, missing, and malformed responses.
- [x] 1.2 Replace timestamp-only settlement with delivered-prompt, post-delivery idle marker, inactive-session, no-running-job, and two-consecutive-poll confirmation; add a preflight idle/job check before sending a new prompt. Verify clean prompt-then-idle settlement and rejection of a stale pre-delivery idle marker.
- [x] 1.3 Keep turns open while a session-owned background job runs and let the job plus subsequent execution reach an idle boundary before settling; verify the background-job-outlives-idle regression and the timeout/unreadable-evidence failure paths.
- [x] 1.4 Handle a prompt delivered into an already busy execution by settling on the post-delivery idle marker without requiring a newer busy timestamp. Verify the steered-prompt regression and confirm no prompt is sent while preflight sees an active session or running job.

## 2. Loop integration and diagnostics

- [x] 2.1 Wire the settlement contract into apply, test-fix, review-fix and exploration turn flows while preserving ownership finalization on prompt or settle failure. Verify late-edit ownership and failure-pause regressions still pass.
- [x] 2.2 Surface unsettled evidence in journal/status/operator-request context and preserve named settle failure outcomes. Verify text and JSON status show the cause without creating duplicate requests.
- [x] 2.3 Extend the OpenCode API stubs for active sessions, background jobs and idle markers, and add regression fixtures for background job outliving execution, steered prompt, stale idle marker and clean turn. Verify each scenario fails under the old timestamp-only criterion and passes with the new contract.

## 3. Runtime-owned acceptance suite

- [x] 3.1 Update apply, test-fix and review-fix prompt composition to allow focused diagnostics without requiring the full configured suite or `boss run-locked` full-suite command. Verify prompt regression tests assert focused-diagnostics wording and no full-suite lock instruction, while runtime test-gate behavior stays unchanged.
- [x] 3.2 Update README and Boss skill guidance for runtime-owned acceptance tests and operator-owned `suite_lock`; verify documentation checks and generated command checks pass. Regenerate `runtime/MANIFEST.sha256` for the changed runtime files.

## 4. Integration verification

- [x] 4.1 Run the full regression suite, ShellCheck, generated-command check, runtime manifest verification, strict OpenSpec validation for this change, and `git diff --check`; record the results in the change verification note.

## Verification

- `./tests/run.sh`: 1660 passed, 0 failed.
- CI ShellCheck command (`shellcheck -S warning runtime/bin/* scripts/*.sh install.sh tests/run.sh`): exit 0.
- `./scripts/gen-commands.sh --check`: command wrappers are current.
- `./scripts/runtime-manifest.sh --verify`: runtime matches the manifest (15 files).
- `openspec validate boss-opencode-settlement --strict --json`: valid, no issues.
- `git diff --check`: clean.
