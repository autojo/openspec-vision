# Design

## Context

See `proposal.md` for motivation. On the current `main` revision,
`tests/run.sh` is 6,869 lines: a preamble with helpers and stub commands
(through the `tests` marker around line 583), followed by 146 `new_stub_state`
blocks and about 1,889 checks. It makes roughly 343 `boss` invocations, 50
explicit `sleep`s, and 109 `wait_for`/`wait_bounded` calls, all sequentially in
one temporary tree.

The preamble already isolates most fixtures per block through `new_stub_state`,
but several pieces are shared across blocks:

- `TMP`, `BIN`, `HOMEDIR`, and `STATE` are global, including the shared
  `suite.lock` files used by live-suite and foreign-suite tests.
- One block references `$TMP/run-queue-launch/wait-suite` from another block
  (`tests/run.sh:5014`).
- Quota blocks share `QSTUB`, `QCFG`, `QNOW`, and helper functions such as
  `quota_py`, `quota_boss`, `write_quota_cfg`, and `quota_hook_export`.
- The supervisor section defines a shared `SUP_GATE` script used by several
  blocks; other helper functions (`reset_project_branch`,
  `run_dispatch_model`, `runner_fp`, `oc_paged_project`) are defined in the
  middle of the file near their first use.

CI has one `tests` job with a 30-minute timeout; the full suite is close to or
above that budget, and every local gate pays the full sequential runtime.

## Goals / Non-Goals

**Goals:**

- Split the suite into shared harness plus independent, topic-oriented case
  files without changing any existing assertion or test behavior.
- Keep `./tests/run.sh` and its output/exit contract stable for the boss test
  gate and CI annotations.
- Support `--only`, `--list`, `--jobs`/`BOSS_TEST_JOBS`, and default two-worker
  local execution.
- Isolate every case's `TMP`, `HOME`, `STATE`, and `BIN` so concurrent runs and
  lock tests cannot interfere.
- Run balanced case groups as separate CI matrix jobs.

**Non-Goals:**

- Rewriting individual tests or replacing time-based polls with event-driven
  synchronization (a possible follow-up).
- Optimizing the runtime or stub command implementations.
- Changing the boss test gate, `[tests]` configuration, or suite-lock
  semantics.
- Parallelizing inside a single CI shard job; shards run one case at a time.

## Decisions

### Case layout and shared harness

Create `tests/lib.sh` with the current preamble, helpers, and stub writers,
parameterized by an environment-provided case root. Move helpers needed across
topics into `tests/lib.sh` or a small `tests/lib-quota.sh`; keep shared fixture
setup in helper functions rather than relying on variables left by an earlier
block. Organize the tests into topic case files under `tests/cases/`, grouped
by the existing numbered sections (for example config/status, workers/models,
lifecycle, dirty guards, surfaces, quota, requests/budgets, supervisor/queue,
OpenCode settlement, and Codex guard). Each case file sources `tests/lib.sh`
and ends by writing its `PASS`/`FAIL` counts to a result file.

Alternative considered: keeping one file and adding `if` guards around every
block. Rejected because it keeps the 7,000-line file and makes extraction and
focused selection brittle. Alternative: separate complete scripts with copied
preamble. Rejected because stubs and helpers would drift.

### Orchestrator and result protocol

`tests/run.sh` becomes a small orchestrator. With no selection it discovers
all `tests/cases/*.sh` in deterministic order; `--only` filters by case name
(file basename without `.sh`), and `--list` prints names and exits. The
orchestrator invokes each case in a fresh bash process with its own
`mktemp -d` root (and `HOME`, `STATE`, `BIN` beneath it), redirects the case's
merged stdout/stderr to a per-case log, and reads the case result file after
the process exits.

Case output is buffered per case and flushed atomically when that case
finishes, so lines from parallel cases never interleave. `FAIL: <name>` lines
stay in their case's output, preserving the CI context window around the first
failure. The orchestrator sums counts from all executed cases and prints the
same final `<passed> passed, <failed> failed` line. A case with a missing or
malformed result file, or a non-zero exit with zero failures, is counted as a
failure and reported with a diagnostic line.

For orchestrator self-tests, an internal `BOSS_TEST_CASES_DIR` override may
point discovery at a temporary fixture directory; it defaults to `tests/cases`
and does not change the public CLI.

Alternative considered: parsing stdout for counts. Rejected because test output
contains arbitrary text and stub errors; an explicit result file is
unambiguous.

### Worker scheduling

Default jobs are `2` when the detected CPU count is at least two, otherwise
`1`. CPU count uses portable probes (`getconf _NPROCESSORS_ONLN`, `nproc`,
`sysctl -n hw.ncpu`) with fallback to `2` if detection fails. Precedence is
`--jobs N` > `BOSS_TEST_JOBS` > default. Positive-integer validation happens
before any case starts.

The scheduler starts at most `jobs` case processes at a time and waits for
slots without requiring bash 4-only `wait -n`; a portable polling/wait loop
keeps compatibility with the project's bash style. Each case runs in its own
process group so a failing or stuck case can be terminated with its children,
and its temporary tree is removed. No case may rely on another case's files.

### CI matrix

Replace the single `tests` job with a matrix of balanced shard definitions
(for example four groups mapping the case names to shards). Each job runs
`./tests/run.sh --jobs 1 --only <cases-in-this-shard>` on a separate runner and
keeps the existing failure-annotation script. A small check in CI ensures the
union of shard selections covers all discoverable cases, so adding a case
cannot silently leave it out of CI. Inside a shard, cases run sequentially to
avoid load-sensitive timing flakes on a shared runner.

Alternative considered: running `--jobs 4 ./tests/run.sh` in one CI job.
Rejected because one runner has fewer CPUs and timing tests are sensitive to
parallel load; separate jobs also give cleaner failure attribution.

### Local default policy

Local default is two workers to cut gate time without saturating the shared
host. `--jobs 1` remains the deterministic fallback for reproducing timing
failures; `--jobs N` allows faster runs on quiet machines.

## Risks / Trade-offs

- **Shared fixture drift during extraction** → Move shared setup into explicit
  helpers, keep assertions unchanged, and verify the full-suite check count
  matches the baseline after extraction before enabling parallel defaults.
- **Timing tests become flaky under parallel load** → Default to two workers
  only, isolate all host state per case, keep CI shards sequential internally,
  and document `--jobs 1` as the reproduction path.
- **Background processes leak on case failure** → Run cases in their own
  process groups and have the orchestrator terminate and reap the group on
  non-zero/timeout; keep each case's cleanup trap.
- **Output contract breaks CI annotations or boss count parsing** → Preserve
  `FAIL: <name>`, exact final summary wording, and per-case context flushing;
  cover both pass/fail and missing-summary paths in the harness tests.
- **CI shard list omits a new case** → Add a coverage check that compares the
  union of shard case names with `./tests/run.sh --list`.
- **Bash portability** → Keep the orchestrator compatible with the existing
  shell style; avoid `wait -n` and other bash 4-only constructs in shared code.
- **Extraction is a large mechanical change** → Do it in stages (harness,
  cases, orchestrator sequential, then parallel/filter, then CI) and run the
  full suite green at each stage.

## Migration Plan

1. Extract `tests/lib.sh` and create case files while keeping `./tests/run.sh`
   sequentially driving them; confirm the check count is unchanged.
2. Add the orchestrator options, result protocol, isolation, and default
   two-worker scheduling.
3. Update CI static checks and split the test job into the shard matrix; add
   the shard-coverage check.
4. Verify with `./tests/run.sh`, `--jobs 1`, `--only`, missing-summary path,
   shellcheck, `bash -n`, and the existing static checks.

Rollback is a normal revert of the test harness, CI workflow, and any file
list changes; runtime files are not touched.
