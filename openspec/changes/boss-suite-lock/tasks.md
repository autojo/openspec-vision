# Tasks

## 1. Lock core

- [x] 1.1 Add `suite_lock_enabled` (config `[tests] suite_lock` default true +
      `BOSS_SUITE_LOCK` env precedence) and `suite_lock_acquire/release` using
      `flock` on `$BOSS_STATE_DIR/locks/suite.lock` with holder metadata and
      `BOSS_SUITE_LOCK_TIMEOUT_S`; verify serialization, holder text, crash
      release and `flock`-missing error
- [x] 1.2 Add the lock state/holder to `boss doctor` and `boss status` and the
      `off`/env override tests; verify no warning for off and visible holder
- [x] 1.3 Update README with the `[tests] suite_lock` key, env override and
      the fast-server example; verify the TOML snippet parses with existing
      `[tests.<project>]` tables

## 2. boss test

- [x] 2.1 Add the `boss test` command: resolve project/change worktree or
      checkout, configured/detected test command, timeout, streaming output,
      exit code and `--json`; verify no Herdr claim and `test_command_missing`
- [x] 2.2 Run it under the suite lock with wait/`suite_busy` semantics and
      release on timeout/failure; verify two concurrent `boss test` runs
      serialize and a disabled lock runs unlocked
- [x] 2.3 Add tests for the command and its JSON/lock fields; run the suite

## 3. Finish and review integration

- [x] 3.1 Make `boss finish` acquire the suite lock before the merge and hold
      it through the base test; verify `suite_busy` does not merge and normal
      finish releases on pass/fail/timeout
- [x] 3.2 Make `boss review` hold the lock around its test run; verify it
      waits for an apply test and releases on failure
- [x] 3.3 Add tests for finish/review lock order, opt-out, and lock wait not
      counting as test timeout; run the suite

## 4. Skill and prompt

- [x] 4.1 Update the apply prompt and the shared skill block to use `boss test
      <change> --project <p>` and to document the opt-out; synchronise
      `boss/SKILL.md` and `vision/SKILL.md`; verify the shared block is
      identical and the drift test passes
- [x] 4.2 Run `./tests/run.sh` synchronously (watch the Pi load) and
      `openspec validate --all --strict`; verify green and update the runtime
      manifest/version notes

## 5. Review findings (P2 only)

- [x] 5.1 P2: a SIGKILL of `boss review`/`boss finish` leaves the suite lock held by
      an orphaned command-substitution subshell that inherited fd 9. Hold the lock
      so no surviving subshell keeps the flock (close the fd in the whole
      substitution chain or hold it in a dedicated `flock` child that dies with
      the suite), and add a crash test that kills a live review/finish during its
      test and verifies the lock is free immediately

## Accepted gaps (P3)

- Killing `boss test` can release the lock while the test process keeps running
  unlocked.
- A `cd` failure can run the test command in the caller's cwd and leaks fd 9.
- `finish --no-merge`/`--discard` on base-checkout applies skips the lock but
  still runs the base test.
- Some added tests cannot fail for the exact held-through-merge/test, real
  crash-release and prompt/skill routing behaviours.
- `boss doctor` reports `suite_lock ok` even when `flock` is missing and the lock
  is enabled.
- The self-lock isolation rule is only in the design, not in user-facing docs.
