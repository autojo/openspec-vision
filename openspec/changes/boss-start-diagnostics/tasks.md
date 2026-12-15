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

## 3. Review findings (P2 only)

- [x] 3.1 P2: the start probe reports ok when the runner is blocked without a
      matched Claude dialog; report blocked with the pane tail and no ok
- [x] 3.2 P2: the start probe uses a fresh throwaway cwd that can never satisfy
      the documented folder-trust remedy; run it in a cwd covered by the trust
      rule (project or worktree root, or a temp dir under a trusted root)
- [x] 3.3 P2: the start probe does not retry `agent_pane_busy` on its freshly
      created tab; retry like `start_herdr_agent` and test the busy-then-ready
      path
- [x] 3.4 P2: doctor skips Claude runners that inherit `bypassPermissions` by
      default (no explicit args/permission_mode); include them and test both
      explicit and inherited forms

## Accepted gap (P3)

- `herdr_error_extra` loses the raw error when the Herdr output is valid
  non-object JSON.
