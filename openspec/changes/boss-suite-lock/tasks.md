# Tasks

## 1. Lock core

- [ ] 1.1 Add `suite_lock_enabled` (config `[tests] suite_lock` default true +
      `BOSS_SUITE_LOCK` env precedence) and `suite_lock_acquire/release` using
      `flock` on `$BOSS_STATE_DIR/locks/suite.lock` with holder metadata and
      `BOSS_SUITE_LOCK_TIMEOUT_S`; verify serialization, holder text, crash
      release and `flock`-missing error
- [ ] 1.2 Add the lock state/holder to `boss doctor` and `boss status` and the
      `off`/env override tests; verify no warning for off and visible holder
- [ ] 1.3 Update README with the `[tests] suite_lock` key, env override and
      the fast-server example; verify the TOML snippet parses with existing
      `[tests.<project>]` tables

## 2. boss test

- [ ] 2.1 Add the `boss test` command: resolve project/change worktree or
      checkout, configured/detected test command, timeout, streaming output,
      exit code and `--json`; verify no Herdr claim and `test_command_missing`
- [ ] 2.2 Run it under the suite lock with wait/`suite_busy` semantics and
      release on timeout/failure; verify two concurrent `boss test` runs
      serialize and a disabled lock runs unlocked
- [ ] 2.3 Add tests for the command and its JSON/lock fields; run the suite

## 3. Finish and review integration

- [ ] 3.1 Make `boss finish` acquire the suite lock before the merge and hold
      it through the base test; verify `suite_busy` does not merge and normal
      finish releases on pass/fail/timeout
- [ ] 3.2 Make `boss review` hold the lock around its test run; verify it
      waits for an apply test and releases on failure
- [ ] 3.3 Add tests for finish/review lock order, opt-out, and lock wait not
      counting as test timeout; run the suite

## 4. Skill and prompt

- [ ] 4.1 Update the apply prompt and the shared skill block to use `boss test
      <change> --project <p>` and to document the opt-out; synchronise
      `boss/SKILL.md` and `vision/SKILL.md`; verify the shared block is
      identical and the drift test passes
- [ ] 4.2 Run `./tests/run.sh` synchronously (watch the Pi load) and
      `openspec validate --all --strict`; verify green and update the runtime
      manifest/version notes
