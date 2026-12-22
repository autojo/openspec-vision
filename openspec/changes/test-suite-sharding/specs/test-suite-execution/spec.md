# Spec Delta

## Purpose

Defines how the vision-skill regression suite is invoked, isolated, filtered,
run in parallel, and reported across local gates and CI.

## ADDED Requirements

### Requirement: Single suite entry point with stable result contract
`./tests/run.sh` SHALL remain the single full-suite entry point. It SHALL run
every regression case, print `FAIL: <name>` for each failed check, finish with
a line `<passed> passed, <failed> failed`, and exit zero only when the failed
count is zero.

#### Scenario: Full suite passes
- **WHEN** `./tests/run.sh` runs with every case passing
- **THEN** it prints the final summary with zero failed checks and exits 0

#### Scenario: A check fails
- **WHEN** any case reports a failed check
- **THEN** the output contains its `FAIL: <name>` line, the summary counts it, and the process exits non-zero

### Requirement: Full run preserves existing checks
An unfiltered `./tests/run.sh` invocation SHALL execute all cases extracted
from the previous monolithic suite and SHALL retain every existing regression
check and its assertions.

#### Scenario: Extracted cases cover the previous suite
- **WHEN** the unfiltered suite runs on the same revision
- **THEN** it executes the same checks as the pre-sharding suite and a missing case or check is treated as a failure rather than silently omitted

### Requirement: Focused case selection
The runner SHALL support `--only <case>...` to run only the named cases and
`--list` to print the available case names without running tests. An unknown
case name SHALL be rejected with a non-zero exit and an error naming it before
any case starts.

#### Scenario: Run one selected case
- **WHEN** the runner is invoked with `--only config` and `config` is a known case
- **THEN** only that case executes and its checks are summarized

#### Scenario: Unknown case is rejected
- **WHEN** `--only` names a case that does not exist
- **THEN** the runner exits non-zero, names the unknown case, and executes no case

### Requirement: Parallel worker execution
The runner SHALL execute independent cases concurrently up to the configured
worker count. The default worker count SHALL be two when at least two CPUs are
detected and one on a single-CPU host. A positive `--jobs N` or
`BOSS_TEST_JOBS=N` SHALL override the default, with `--jobs` taking precedence;
an invalid value SHALL fail before any case starts.

#### Scenario: Default uses bounded parallelism
- **WHEN** the suite runs on a host with at least two CPUs and no explicit job count
- **THEN** at most two cases run concurrently

#### Scenario: Explicit job count overrides environment
- **WHEN** `BOSS_TEST_JOBS=4` and `--jobs 1` are both supplied
- **THEN** cases run one at a time

#### Scenario: Invalid job count
- **WHEN** `--jobs` or `BOSS_TEST_JOBS` is zero, negative, or non-numeric
- **THEN** the runner exits non-zero with a message naming the invalid value and runs no case

### Requirement: Per-case isolation and cleanup
Each case SHALL run in a fresh process with its own temporary project root,
`HOME`, boss state directory, and stub command directory. Cases SHALL NOT share
mutable lock, quota, supervisor, or Git fixtures, and temporary directories
and background processes SHALL be cleaned up after the case exits or fails.

#### Scenario: Concurrent cases are isolated
- **WHEN** two cases run in parallel
- **THEN** each observes only its own temporary directories, locks, and stub state

#### Scenario: Failed case cleans up
- **WHEN** a case fails or exits without a valid summary
- **THEN** the runner records a failure, reaps its process group, removes its temporary directory, and continues with remaining cases

### Requirement: Aggregated parallel results
The runner SHALL aggregate passed and failed counts from all executed cases
regardless of completion order, emit each case's captured output without
interleaving lines from different cases, and exit non-zero if any case failed
or failed to report a summary.

#### Scenario: Parallel completion order does not change totals
- **WHEN** cases complete in any order with a mix of passing and failing checks
- **THEN** the final summary equals the sum of all case counts and the exit status reflects any failure

#### Scenario: Missing summary is a failure
- **WHEN** a case exits without emitting its passed and failed counts
- **THEN** the runner records a failure for that case and exits non-zero

### Requirement: CI shard execution
CI SHALL run the regression cases as separate shard jobs containing balanced
case groups, with each job using deterministic sequential execution inside the
shard. Each job SHALL apply the existing `FAIL: <name>` annotation handling to
its own captured output.

#### Scenario: Shards cover the full suite
- **WHEN** the CI test matrix completes successfully
- **THEN** the union of shard case selections covers every case in a full run and each job reports its own summary

#### Scenario: Shard failure is visible
- **WHEN** a check fails inside one shard job
- **THEN** that job exits non-zero and surfaces the `FAIL: <name>` line with its surrounding context
