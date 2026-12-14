# Proposal

## Why

The test suite leaves about 90 orphaned `boss_acp.py` supervisors (PPID 1,
`/tmp/tmp.*` worktrees) and a zero-byte `applies/*.tmp` file behind. They
consume CPU/memory and make doctor/status noisy; the runtime has no check for
them.

## What Changes

- Make test fixtures terminate the fake ACP supervisors and remove their temp
  files in a trap, including on failure.
- `boss doctor` reports orphaned `boss_acp.py` processes whose cwd/state is a
  test temp directory and stale `applies/*.tmp` files; it never touches a
  supervisor with a live apply state.
- Clean up the existing orphans and the stale temp file as a one-time rollout.
- Tests verify no supervisor survives the suite and doctor warns about a seeded
  orphan.

## Capabilities

### New Capabilities

- `boss-acp-hygiene`: ACP supervisor and temp-file cleanup in tests and doctor.

### Modified Capabilities

None.

## Impact

`tests/run.sh`, `runtime/bin/boss-doctor.sh`, `runtime/bin/boss-acp`/the ACP
supervisor fixtures, `README.md`.
