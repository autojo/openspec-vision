# Tasks

## 1. Foreground supervisor command, lock and state

- [x] 1.1 Add `boss supervise [--project <path>]` with `runtime/bin/boss-supervisor.sh`, module loading/help wiring and foreground lifecycle: dedicated `.boss/supervisor.lock` and `.boss/supervisor.json` state, named `supervisor_locked` refusal, stale-lock/PID recovery, explicit-start stop-marker cleanup and journal/log start records; verify with `tests/run.sh` fixtures for start, second-supervisor refusal, stale lock recovery and `boss --help`
- [x] 1.2 Integrate the supervisor state with `boss status` (text and JSON), including live/stale PID reporting, child/wait/idle/backoff/failed state and waiting request id; verify status output in `tests/run.sh` for live, exited and stale supervisor states
- [x] 1.3 Make `boss stop` write `.boss/supervisor.stop` when a supervisor is active, stop an active child at its safe boundary, cancel a pending request when only the supervisor waits, and exit both child and supervisor without restart; verify stop during child run, waiting-for-answer and idle-wait in `tests/run.sh`

## 2. Child orchestration, automatic continuation and retries

- [x] 2.1 Implement child execution and result parsing in `boss supervise`: read state and launch `boss run --json`, `boss resume --json` when `pending_request` is answered, or no child when a request is unanswered; capture bounded stderr/log, parse last JSON result, and map `stopped`, `operator_inspect`, waiting-request, idle and failure outcomes; verify child-selection and outcome mapping with deterministic stub/live fixtures in `tests/run.sh`
- [x] 2.2 Implement automatic continuation after `boss answer`: poll waiting state, detect an answered request, launch exactly one `boss resume` for that request id without invoking `boss answer` or choosing a choice, preserve same request id across restarts and exit cleanly on `operator_inspect`; verify answer-triggered auto-resume, duplicate-poll safety, never-auto-answer and inspect-exit in `tests/run.sh`
- [x] 2.3 Implement idle queue/goal watching and crash retry/backoff: stay alive quietly when no next change exists, start `boss run` when new queue/goal work appears, retry child crashes/nonzero/missing JSON with configurable exponential backoff and retry cap, treat `run_locked` as temporary lock wait, and mark supervisor `failed` after the cap; verify idle pickup/no journal spam, backoff attempts, retry-cap failure and `run_locked` wait in `tests/run.sh`

## 3. Worker configuration reuse and startup retries

- [x] 3.1 Add a canonical runner `config_fingerprint` to recorded workers and compare it in `ensure_role_worker` so changed kind/model/effort/variant/agent/profile/args/env restarts the worker tab while unchanged config reuses it; verify changed-effort/model restart, unchanged reuse, and missing-fingerprint legacy restart in `tests/run.sh`
- [x] 3.2 Retry worker tab start and readiness failures (`agent_pane_busy`, `agent_not_ready`, readiness-status timeout) a bounded number of times with failed-tab cleanup and backoff before surfacing `prompt_failed`; ensure no prompt is sent to an unready tab; verify retry-success-single-prompt, all-attempts-fail named error, and no-prompt-before-ready in `tests/run.sh`

## 4. Dispatch boundary, skill and documentation

- [x] 4.1 Mark `boss dispatch` results as manual/unsupervised (`manual: true`, `supervised: false`, hint to `boss supervise`/`boss run`) without changing its one-shot behavior; verify dispatch JSON and docs wording in `tests/run.sh`
- [x] 4.2 Update `boss/SKILL.md` to document `boss supervise --project <path>` as the long-lived foreground entry point in a persistent Herdr tab, automatic continuation after answers/quota/idle work, `boss stop` stopping supervisor and child, and the difference from one-shot `boss run`/manual `boss dispatch`; add skill wording assertions in `tests/run.sh`
- [x] 4.3 Add `supervise` to `commands/commands.tsv` and regenerate command wrappers, document supervisor usage/state/stop/retry behavior in `README.md`, add the release entry to `CHANGELOG.md`, bump `BOSS_VERSION` after the pending `boss-operator-requests` version, and regenerate `runtime/MANIFEST.sha256` including `boss-supervisor.sh`; verify `./scripts/runtime-manifest.sh --verify`, `./scripts/gen-commands.sh --check`, installer includes the module and generated wrappers are current

## 5. Integration verification

- [x] 5.1 Run `bash -n` on changed runtime/installer/test scripts, `shellcheck -S warning` on changed runtime files, `git diff --check`, `openspec validate --all --strict`, and the full `./tests/run.sh` synchronously on the combined tree; verify all checks pass and report the executed test count

## Workflow follow-up

- Merge/integrate after `boss-operator-requests` is complete and reviewed; keep the `boss-operator-requests` answer contract unchanged.
- Install the updated runtime only from the merged base after review.
- Do not edit live project `boss.toml` files or install a systemd service from this change; the supervisor is started explicitly as a foreground command.
