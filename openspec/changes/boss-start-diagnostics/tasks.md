# Tasks

## 1. Start failure evidence

- [x] 1.1 Keep the raw `herdr agent start` error in `start_herdr_agent` and pass
      it to `die_json` with the pane tail; verify a blocked start returns both
      and a tab is closed after reading
- [x] 1.2 Add the bypass/trust dialog matcher with the remedy text and no
      key-sending; verify both dialogs produce the named remedy
- [x] 1.3 Update the shared skill text to the cause list and pane-first
      diagnosis, synchronise both skills; verify the drift test

## 2. Doctor and model check

- [x] 2.1 Add native Claude doctor checks for
      `skipDangerousModePermissionPrompt` and project/worktree trust; verify
      warnings without modifying `~/.claude*`
- [x] 2.2 Add `boss model check --start` throwaway-tab probe returning
      ready/blocked/fail, tail and argv, closing the tab and sending no prompt;
      verify with a fake Herdr log
- [x] 2.3 Document the doctor checks, the `--start` probe and the Claude
      settings/trust remedies in README; verify the exact keys and paths
- [x] 2.4 Add tests and run `./tests/run.sh` and
      `openspec validate --all --strict`; verify all green
