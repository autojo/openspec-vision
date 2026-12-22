# Proposal

## Why

The regression suite is a single ~6,900-line script that runs 146 test blocks
and about 1,900 checks sequentially in one temporary tree. A full run takes
well over half an hour, the 30-minute CI timeout is tight, and there is no
supported way to run only a relevant part of the suite. Most blocks are already
isolated and spend much of their time waiting on stubs and polling, so running
independent groups concurrently can shorten both local gate runs and CI without
changing what is tested.

## What Changes

- Split the monolithic `tests/run.sh` into a shared harness (`tests/lib.sh`)
  and topic-oriented case files under `tests/cases/`.
- Keep `./tests/run.sh` as the single entry point with the existing result
  contract (`FAIL: <name>` lines and the final `N passed, M failed` summary).
- Run all cases in parallel by default with two workers when at least two CPUs
  are available; add `--jobs N`, `BOSS_TEST_JOBS`, `--only <case...>`, and
  `--list` for explicit control and focused iteration.
- Give every case its own `TMP`, `HOME`, `STATE`, and stub `BIN` directory so
  lock, quota, supervisor, and Git fixtures cannot collide across workers.
- Add a CI matrix that runs balanced case groups as separate jobs while keeping
  the existing failure annotations and summary contract.
- Update the static checks to cover the new test harness and case files.

## Capabilities

### New Capabilities

- `test-suite-execution`: the regression-suite entry point, focused case
  selection, parallel worker execution, per-case isolation, aggregated result
  reporting, and CI shard execution.

### Modified Capabilities

None.

## Impact

- Tests: `tests/run.sh` becomes the orchestrator; new `tests/lib.sh` and
  `tests/cases/*.sh` hold the shared harness and the existing blocks unchanged
  in behavior.
- CI: `.github/workflows/ci.yml` gains a test matrix and checks the new files.
- Runtime, install script, command wrappers, and runtime manifest are
  unchanged; the boss test gate continues to run `./tests/run.sh`.
