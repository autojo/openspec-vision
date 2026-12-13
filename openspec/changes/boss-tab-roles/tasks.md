# Tasks

## 1. Role runners

- [ ] 1.1 Add `[roles]` resolution for `plan`, `apply`, `review` and `boss`
      (explicit `--runner`, change/mission bullet, role default, global
      default) and verify with tests for all four orderings
- [ ] 1.2 Add the same-vendor review gap check (resolved review vendor versus
      resolved apply vendor) and verify the result reports a gap instead of an
      independent review
- [ ] 1.3 Document `[roles]` with the plan/apply/review/boss snippet in
      `README.md` and verify a test pins the exact snippet and the resolution
      order

## 2. Engine adapters

- [ ] 2.1 Add the engine adapter for `opencode` (`opencode mini --model
      <model>#<variant> --agent <agent> --prompt <text>`) and `claude`
      (`claude --model --effort --permission-mode --settings <text>`) and
      verify the argv with a fake Herdr log
- [ ] 2.2 Add the per-engine OpenSpec command spelling map (`/opsx-*` versus
      `/opsx:*`) and verify each engine and an unknown engine that must fail
- [ ] 2.3 Document the V2 constraint (shared daemon ignores `OPENCODE_CONFIG*`,
      only `--standalone` honours it) and the spike result in `README.md`, and
      verify the text is present

## 3. Plan tab

- [ ] 3.1 Convert `boss plan start` to create a tab in the Explorer workspace,
      start `plan-<scope>` with the plan runner, wait for readiness and send the
      prompt; verify with a fake Herdr log that no `opencode run` and no
      `--agent` subagent is started
- [ ] 3.2 Verify the tab uses the project as `--cwd` and the Explorer workspace,
      and that a call outside Herdr fails with `not_in_herdr` without creating a
      tab
- [ ] 3.3 Build the plan prompt with the engine spelling, explore first and
      propose after exploration; verify both spellings and the order in tests
- [ ] 3.4 Update the `boss plan start` usage, skill text and README, and verify
      the help output and the installed skill name `--runner`

## 4. Review tab

- [ ] 4.1 Add `boss review start <change>` that reuses a living
      `review-<change>` agent or creates the tab in the apply/worktree
      workspace; verify create and reuse with a fake Herdr log and no
      `boss job` start
- [ ] 4.2 Keep the OpenCode `boss-review` read-only profile and add the Claude
      review settings file (`defaultMode: dontAsk`, read-only tools, project
      test command, `Edit(reviews/**)`/`Write(reviews/**)`); verify the runner
      passes `--settings` and the file denies code edits
- [ ] 4.3 Close the `review-<change>` tab from `boss finish` (in addition to the
      apply tab) and verify the tab is gone after a worktree and a project
      finish
- [ ] 4.4 Replace the review-subagent wording in `boss/SKILL.md` and the shared
      vision block with the review tab and verify the shared block stays
      identical

## 5. Prompt delivery

- [ ] 5.1 Change `send_prompt` to verify a stalled prompt against the pane
      output or the agent state before retrying; verify a fast delivered turn is
      not sent twice and an undelivered prompt is retried
- [ ] 5.2 Document the delivery check next to the runner notes and verify a test
      pins the new behaviour

## 6. Cheap Explorer

- [ ] 6.1 State in the boss skill that the Explorer runs on the cheap boss
      runner, plans with `boss plan start` and reviews in its own tab; verify
      the needles and the shared vision block
- [ ] 6.2 Let `boss session` use the `[roles.boss]` runner by default (native
      only) and verify the resolved runner in a test, including the
      `acp_session_unsupported` refusal

## 7. Integration

- [ ] 7.1 Run `./tests/run.sh` and `openspec validate --all --strict`, set the
      version and changelog, run `./install.sh`, and verify the installed skills,
      agents and review settings match the source
- [ ] 7.2 Verify the README, the boss/vision skill and the design agree on the
      role defaults, the workspace placement and the Opus quota caveat

## Workflow follow-up

- Archive the change after the review passes and the branch is merged.
