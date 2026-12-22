# Tasks

## 1. Queue format and CLI

- [x] 1.1 Extend `runtime/lib/boss_state.py` to parse an optional trailing
      `[plan=... apply=... review=...]` role block on queue list and table
      entries without changing change name, status or freeform description
      parsing; verify `boss queue --json` exposes the parsed `runners` object
      and ordinary bracket prose is not misread as overrides
- [x] 1.2 Extend `boss queue add` with `--plan`, `--apply` and `--review` and
      `boss queue set` with role updates and `none` to clear while preserving
      omitted overrides on status rewrites; verify the canonical suffix is
      rendered visibly and unrelated text survives the rewrite
- [x] 1.3 Update `boss/SKILL.md` and `README.md` with the queue annotation
      syntax, CLI flags and precedence; verify documented examples parse and
      match the JSON output

## 2. Runner resolution, snapshot and visibility

- [x] 2.1 Extend role resolution in `runtime/bin/boss-lib.sh` and
      `runtime/bin/boss-run.sh` for precedence explicit CLI `--runner` >
      active change snapshot > queue entry override > project `[roles]`;
      verify apply, plan and review each select the expected runner
- [x] 2.2 Snapshot validated overrides into `.boss/state.json` when a change
      starts (and on first resume of an older active change), clear them on
      archive/new change, and validate unknown runner names before any branch,
      tab or worker starts; verify unknown runner fails with `unknown_runner`
- [x] 2.3 Expose effective runners and their sources in `boss status`,
      `boss status --json`, `boss run --json` and phase-start journal lines;
      verify a `band-fast-sync`-style complete-artifact change with
      `apply=claude-core` skips exploration and starts apply with
      `claude-core` rather than the global `opencode` default
- [x] 2.4 Add `boss doctor` validation of queue override runner names
      read-only and regressions covering precedence, snapshot immutability,
      status preservation, table/list parsing and unknown runner; verify tests
      fail against the old behavior and pass after the change
- [x] 2.5 Update `CHANGELOG.md`, bump `BOSS_VERSION` and regenerate
      `runtime/MANIFEST.sha256`; verify manifest, `bash -n`,
      `shellcheck -S warning`, `git diff --check` and
      `openspec validate --all --strict`
- [x] 2.6 Run the full suite synchronously through
      `boss run-locked --project /home/ps/work/vision-skill -- bash -lc './tests/run.sh'`
      with the tree frozen and report the executed test count and result

## Verification

- The boss runtime acceptance gate for commit `320cd47` executed the full
  suite: **1827 passed, 0 failed** (log
  `/home/ps/.local/state/openspec-boss/logs/boss-queue-runner-overrides-test-XpDTR5oq`).
  The following review-fix commit adds regressions for `boss queue run`
  override validation, one-column table rows, status-word round-tripping,
  explicit review runner source and invalid status values; the next runtime
  gate reruns the full suite.

## Workflow follow-up

- Archive the change after review requirements are satisfied.
- Verify the archived specs and runtime manifest.
