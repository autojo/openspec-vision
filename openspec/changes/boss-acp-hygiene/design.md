# Design

## Context

See `proposal.md`. `pgrep -af boss_acp.py` on 14.12. showed 91 processes from
tests, with paths under `/tmp/tmp.*` and the removed `boss-tab-roles` worktree;
`applies/6f34b479…-boss-tab-roles.json.acp.3315195.tmp` is a zero-byte leftover.

## Goals / Non-Goals

**Goals:** the test suite leaves no supervisor; doctor can identify and report
orphans; current leftovers are removed safely.

**Non-Goals:** killing live apply supervisors; changing ACP protocol behavior;
deleting state files of finished applies.

## Decisions

### 1. Test trap

Every fixture that starts `boss_acp.py` records its pid and kills it
(TERM, then KILL after a short wait) and removes its temp state/dir in an EXIT
trap. The suite asserts a zero count of supervisors whose cwd is the test temp
root (or whose parent is the test). *Alternative rejected:* relying on the
supervisor's own orphan detection; it does not run in the test fixture.

### 2. Doctor detection

`boss doctor` lists `boss_acp.py` processes and flags those whose state file is
missing or whose cwd is a `/tmp/` test directory, plus zero-byte
`applies/*.acp.*.tmp` files. It only reports; `--fix` removes stale `.tmp`
files and kills processes whose state file is absent and cwd is a temp dir, never
one with a live apply state.

### 3. One-time cleanup

The rollout task kills the 91 current orphans after verifying all have temp
paths/PPID 1 and removes the zero-byte tmp file.

## Risks / Trade-offs

- A real apply running from `/tmp` could match; the doctor guard requires no
  live state for its change and a temp cwd under `/tmp/tmp.*`.
- Killing a test supervisor that is still running the test is avoided by the
  trap order (run after the test child exits).
