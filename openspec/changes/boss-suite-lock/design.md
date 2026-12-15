# Design

## Context

See `proposal.md`. `finish_run_test` (`boss-run.sh:479`) and `boss review`
(`boss-review.sh:867`) both call `test_gate_run` (`boss-lib.sh:3917`), which
runs the command with `run_with_deadline` and captures a log. Apply agents run
tests directly from their shell. `lock_acquire` (`boss-lib.sh:217`) is a
mkdir lock with `BOSS_LOCK_STALE_S=60` and is not usable for long suites.
`flock` is present on the Pi (util-linux 2.41.5); macOS support was dropped.

## Goals / Non-Goals

**Goals:** one suite at a time on the host by default; an explicit opt-out per
config or environment; crash-safe release; a single `boss test` entry point;
no lock wait counted as test failure.

**Non-Goals:** throttling non-boss processes; changing per-test parallelism
inside a suite; locking individual projects separately by default; editing the
live `boss.toml`.

## Decisions

### 1. One `flock` file, not the mkdir state lock

`$BOSS_STATE_DIR/locks/suite.lock` is opened on a file descriptor and held with
`flock -w <wait>`. The kernel releases it on process exit, crash or reboot, so
there is no stale-time break and no PID reuse problem. While held, the holder
writes JSON metadata into the file (pid, boot id, project, change, command,
started_at); waiters read it for the "waiting for suite lock held by ..."
message. If `flock` is missing while the lock is enabled, the command fails
with `suite_lock_unavailable` (the operator can set the lock off).

*Alternative rejected:* reusing `lock_acquire`; 60 s stale would break a live
suite and a busy loop wastes CPU. *Alternative rejected:* a database/semaphore
daemon; a file lock is enough.

### 2. Default on, opt-out env and config

`[tests] suite_lock = true` is the default. `false` disables it; the env
`BOSS_SUITE_LOCK=off|0` disables and `on|1` enables for one process, winning
over the config. When off, no lock file is opened and no wait occurs; all other
behavior is unchanged. `boss doctor` and `boss status` show `suite_lock: on|off`
and the current holder when on. No warning is emitted for off; it is an
operator choice for a fast host.

### 3. `boss test` is the suite entry point

`boss test [<change>] [--project <name|path>] [--json]` resolves the project;
with a change whose state has a live worktree, it runs there, otherwise in the
project checkout. It picks `config_test_command` or `detect_test_command`,
acquires the suite lock, runs the command with the project's
`timeout_s` (and streams stdout/stderr), releases, and exits with the test
result (0 pass, 1 fail, 124 timeout). `--json` returns result, command, root,
log, timeout and lock information. It needs no Herdr claim, so an ACP apply
child or a plain shell can call it. A missing test command returns
`test_command_missing`.

### 4. Finish locks before merge; review locks around its test

`boss finish` acquires the suite lock **before** merging so another finish
cannot move the base while this one waits/runs; it holds it through the merge
and the base test and releases on every exit. `boss review` acquires it around
its deterministic test run. Lock wait uses `BOSS_SUITE_LOCK_TIMEOUT_S` (default
3600); on timeout the command returns `suite_busy` (finish does not merge,
review does not mark tests failed) and leaves state untouched. Test timeout
semantics stay as today and do not include the lock wait.

### 5. Prompt and skill route tests through `boss test`

The apply prompt and the shared skill tell the agent to run
`boss test <change> --project <project>` instead of a raw test command; the
Explorer uses the same for its own runs. The apply's worktree test command and
the finish/review gates now share the lock. Test fixtures that invoke `boss`
use isolated `BOSS_STATE_DIR` values, so the suite's own tests do not contend
with the real lock; a test never runs under the real state directory.

## Risks / Trade-offs

- A raw `./tests/run.sh` outside boss still bypasses the lock; the skill and
  prompt cover boss agents and the Explorer, and the operator can use `boss
  test`. A project-level suite could additionally call `flock`, but that is not
  generic.
- Waiting for the lock serializes work on a slow host; holder metadata and the
  wait message make the wait visible. A fast server sets the lock off.
- If `flock` is absent and the lock is enabled, tests fail with a clear error
  instead of silently running unlocked.
- A suite that itself invokes `boss test` with the real state dir would block
  on its own lock; test fixtures isolate the state dir and the command
  documents the isolation requirement.
