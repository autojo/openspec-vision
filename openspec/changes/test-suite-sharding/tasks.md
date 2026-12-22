# Tasks

## 1. Extract shared harness and cases

- [x] 1.1 Create `tests/lib.sh` from the `tests/run.sh` preamble, helper
      functions, and stub commands, parameterized by a per-case root. Verify
      `bash -n tests/lib.sh`, `shellcheck -S warning tests/lib.sh`, and that a
      trivial case can source it and create isolated `TMP`/`HOME`/`STATE`/`BIN`
      directories.
- [x] 1.2 Move shared helpers and fixtures out of the test bodies
      (`reset_project_branch`, `run_dispatch_model`, quota helpers and
      `QSTUB`/`QCFG`/`QNOW` setup, `SUP_GATE`, `runner_fp`, and
      `oc_paged_project`) and resolve the `run-queue-launch/wait-suite`
      cross-reference into a self-contained helper. Verify no case references
      another case's `$TMP/run-*` directory.
- [x] 1.3 Split the existing 146 blocks into topic case files under
      `tests/cases/` without changing assertions or behavior. Record the
      baseline check count of the unmodified suite, then verify every case
      passes `bash -n` and the sequential full run reports the same passed
      check count with zero failures.
- [x] 1.4 Make `tests/run.sh` sequentially dispatch all discovered cases using
      per-case result files while preserving `FAIL: <name>` lines and the final
      `<passed> passed, <failed> failed` summary. Verify `./tests/run.sh` exits
      0 on the full suite and exits non-zero when a case reports a failure.

## 2. Orchestrator options, isolation, and parallel workers

- [x] 2.1 Implement per-case isolation and cleanup: fresh process root,
      `HOME`, `STATE`, and `BIN`, per-case merged log, process-group
      termination, temporary-tree removal on success or failure, and explicit
      failure accounting for missing/malformed result files. Verify with
      fixture cases that one failing/crashing case still lets the others finish
      and that no temporary tree or background process remains.
- [x] 2.2 Implement `--only <case...>`, `--list`, `--jobs N`,
      `BOSS_TEST_JOBS`, and the internal `BOSS_TEST_CASES_DIR` override, with
      CLI precedence over environment, positive-integer validation before any
      case starts, unknown case rejection, and default worker count 2 on
      multi-CPU hosts and 1 on single-CPU hosts. Verify all options and invalid
      values with fixture cases.
- [x] 2.3 Implement worker scheduling and atomic per-case output flushing so
      at most `N` cases run concurrently, output from parallel cases never
      interleaves, and totals aggregate independently of completion order.
      Verify with fixture cases that mixed pass/fail results produce the
      correct summary and exit status in varying completion orders.
- [x] 2.4 Add orchestrator self-test coverage to the regression suite using
      fixture cases under `BOSS_TEST_CASES_DIR`, covering selection, invalid
      options, missing summaries, isolation, and parallel totals. Verify the
      full suite executes the self-tests and they pass with `--jobs 1` and
      `--jobs 2`.
- [x] 2.5 Document `./tests/run.sh`, `--only`, `--list`, `--jobs`,
      `BOSS_TEST_JOBS`, and `--jobs 1` as the timing-debug fallback in
      `README.md`. Verify the documented commands run as written.

## 3. CI shards and static checks

- [x] 3.1 Update the CI static checks to include `tests/lib.sh` and
      `tests/cases/*.sh` in bash syntax and shellcheck steps. Verify the
      commands pass locally.
- [x] 3.2 Split the CI `tests` job into balanced shard jobs whose selections
      cover every case, with each shard running `./tests/run.sh --jobs 1 --only
      <cases>` and keeping the existing `FAIL: <name>` annotation handling.
      Verify the union of shard selections equals `./tests/run.sh --list` and
      that each shard command exits 0 on a green tree.
- [x] 3.3 Verify the workflow YAML is valid and that a forced failing check in
      one shard still produces the error annotation and surrounding context
      output locally using the same annotation script.

## 4. Integration verification

- [x] 4.1 Run the full `./tests/run.sh` with default jobs and with `--jobs 1`;
      verify both exit 0, report the same check count as the pre-sharding
      baseline, and leave no orphaned test processes or temporary directories.
- [x] 4.2 Measure and record default-job versus `--jobs 1` wall-clock time and
      verify the focused `--only` run completes without executing unselected
      cases.
- [x] 4.3 Run `bash -n` and `shellcheck -S warning` over the changed test
      files, `git diff --check`, `./scripts/runtime-manifest.sh --verify`,
      `./scripts/gen-commands.sh --check`, `./scripts/check-generated.sh`, and
      `openspec validate --all --strict`; verify all exit 0.

## Workflow follow-up

- Archive the change after review and a green full suite.
- Verify the archived `test-suite-execution` spec and report the final check
  count.

## Verification

- Pre-sharding baseline of the unmodified suite: `2004 passed, 0 failed`
  (exit 0, log `/tmp/opencode/baseline.log`).
- Full `./tests/run.sh` with default workers (`--jobs 2` on this 4-CPU host):
  `2066 passed, 0 failed` in 1163s (19m 23s); includes 62 new orchestrator
  self-test checks.
- Full `./tests/run.sh --jobs 1`: `2066 passed, 0 failed` in 1535s
  (25m 35s); both full runs left no `boss-test-case.*` directories or case
  processes behind.
- CI shard commands (`--jobs 1 --only ...`): shard-1 `488 passed, 0 failed`
  (675s), shard-2 `553 passed, 0 failed` (642s), shard-3 `481 passed, 0 failed`
  (918s), shard-4 `544 passed, 0 failed` (699s); union equals `--list` (20
  cases) and totals sum to 2066.
- Focused `./tests/run.sh --only config-status --jobs 1`: `86 passed, 0 failed`;
  `--list`, `--only`, `BOSS_TEST_JOBS`, and `--jobs 1` behavior covered by the
  orchestrator self-test case and exercised directly.
- Static checks: `bash -n` and `shellcheck -S warning` over changed test/script
  files pass; `git diff --check` clean; `./scripts/runtime-manifest.sh --verify`
  reports 15 files OK; `./scripts/gen-commands.sh --check` and
  `./scripts/check-generated.sh` pass; `./scripts/check-test-shards.sh` reports
  20 cases covered; `openspec validate --all --strict` passes 20/0; workflow
  YAML valid (`yamllint -d relaxed` exits 0); forced failing shard produced
  `::error::` and `::notice::ctx:` annotations via
  `scripts/ci-test-annotations.sh`.
