# Tasks

## 1. Role runners

- [x] 1.1 Add `[roles]` resolution for `plan`, `apply`, `review` and `boss`
      (explicit `--runner`, change/mission bullet, role default, global
      default) and verify with tests for all four orderings
- [x] 1.2 Add the same-vendor review gap check (resolved review vendor versus
      resolved apply vendor) and verify the result reports a gap instead of an
      independent review
- [x] 1.3 Document `[roles]` with the plan/apply/review/boss snippet in
      `README.md` and verify a test pins the exact snippet and the resolution
      order

## 2. Engine adapters

- [x] 2.1 Add the engine adapter for `opencode` (`opencode mini --model
      <model>#<variant> --agent <agent> --prompt <text>`) and `claude`
      (`claude --model --effort --permission-mode --settings <text>`) and
      verify the argv with a fake Herdr log
- [x] 2.2 Add the per-engine OpenSpec command spelling map (`/opsx-*` versus
      `/opsx:*`) and verify each engine and an unknown engine that must fail
- [x] 2.3 Document the V2 constraint (shared daemon ignores `OPENCODE_CONFIG*`,
      only `--standalone` honours it) and the spike result in `README.md`, and
      verify the text is present

## 3. Plan tab

- [x] 3.1 Convert `boss plan start` to create a tab in the Explorer workspace,
      start `plan-<scope>` with the plan runner, wait for readiness and send the
      prompt; verify with a fake Herdr log that no `opencode run` and no
      `--agent` subagent is started
- [x] 3.2 Verify the tab uses the project as `--cwd` and the Explorer workspace,
      and that a call outside Herdr fails with `not_in_herdr` without creating a
      tab
- [x] 3.3 Build the plan prompt with the engine spelling, explore first and
      propose after exploration; verify both spellings and the order in tests
- [x] 3.4 Update the `boss plan start` usage, skill text and README, and verify
      the help output and the installed skill name `--runner`

## 4. Review tab

- [x] 4.1 Add `boss review start <change>` that reuses a living
      `review-<change>` agent or creates the tab in the apply/worktree
      workspace; verify create and reuse with a fake Herdr log and no
      `boss job` start
- [x] 4.2 Keep the OpenCode `boss-review` read-only profile and add the Claude
      review settings file (`defaultMode: dontAsk`, read-only tools, project
      test command, `Edit(reviews/**)`/`Write(reviews/**)`); verify the runner
      passes `--settings` and the file denies code edits
- [x] 4.3 Close the `review-<change>` tab from `boss finish` (in addition to the
      apply tab) and verify the tab is gone after a worktree and a project
      finish
- [x] 4.4 Replace the review-subagent wording in `boss/SKILL.md` and the shared
      vision block with the review tab and verify the shared block stays
      identical

## 5. Prompt delivery

- [x] 5.1 Change `send_prompt` to verify a stalled prompt against the pane
      output or the agent state before retrying; verify a fast delivered turn is
      not sent twice and an undelivered prompt is retried
- [x] 5.2 Document the delivery check next to the runner notes and verify a test
      pins the new behaviour

## 6. Cheap Explorer

- [x] 6.1 State in the boss skill that the Explorer runs on the cheap boss
      runner, plans with `boss plan start` and reviews in its own tab; verify
      the needles and the shared vision block
- [x] 6.2 Let `boss session` use the `[roles.boss]` runner by default (native
      only) and verify the resolved runner in a test, including the
      `acp_session_unsupported` refusal

## 7. Integration

- [x] 7.1 Run `./tests/run.sh` and `openspec validate --all --strict`, set the
      version and changelog, run `./install.sh`, and verify the installed skills,
      agents and review settings match the source
- [x] 7.2 Verify the README, the boss/vision skill and the design agree on the
      role defaults, the workspace placement and the Opus quota caveat

## 8. Independent review findings

- [x] 8.1 P1: `engine_start_args` failures are swallowed by process substitution
      and both callers create a tab before validating. Capture and check the
      validation first; verify a refused Claude permission mode and an
      unsupported engine start zero tabs and return the error.
- [x] 8.2 P1: the review role does not enforce read-only. Require the
      `boss-review` profile for OpenCode, validate the Claude settings file and
      path, narrow the shell allowlist so `openspec` cannot change the tree, and
      verify a code edit is denied while both review files are written.
- [x] 8.3 P1: review reuse can report a same-vendor session as independent.
      Record the apply model/vendor and the actual reviewer runner, refuse a
      conflicting `--runner` on reuse or start a new reviewer, and verify the
      result reflects the live session, not the request.
- [x] 8.4 P1: review cleanup can close another project's tab. Scope the named
      agent and label match by project/workspace, use the matched pane, honor
      `--project` in `review_locate`, and verify an unrelated reviewer stays
      open and a failed close is not reported as closed.
- [x] 8.5 P2: an earlier review round can satisfy prompt delivery for a new
      round. Correlate the stalled delivery with the current submission (unique
      nonce or state/pane change), test a stale previous-round pane and a
      timeout, and keep retries inside the remaining budget.
- [x] 8.6 P2: runner precedence and defaults diverge from the published
      contract. Make manual dispatch read the change's `runner:` bullet, give a
      fresh config the DeepSeek apply default, use distinct fixture runners, and
      document the tab fields (`variant`/`model#variant`; native `args` ignored).
- [x] 8.7 P2: a custom planning prompt can skip the exploration gate. Keep the
      engine-specific explore and the settle-before-propose envelope
      runtime-owned, reject a misleading prefix or a bare propose mention, fix
      the Claude example spelling, and test both engines.
- [x] 8.8 P2: archiving the change breaks the suite because tests read the
      active `design.md` unconditionally. Locate the active or archived file or
      assert a durable contract, and verify the tests pass after an archive
      simulation.
- [x] 8.9 P2: the vision charter and pending planning specs still point at
      `[jobs.plan]`/`second_review` and the old plan selector. Supersede the
      planning/charter text while keeping the job API, and make the Opus-quota
      wording match what the tab commands actually report.

- [x] 8.10 Do not run `./install.sh` from the unmerged worktree: it overwrites
      the live runtime with the branch code and reverted the ACP prompt during
      this run. Installation is the Explorer's step from the merged base.
      Verify the task list and the skill say so.

## 9. Second independent review findings

- [x] 9.1 P1: merge the current base `13d9251` into this branch (resolved and staged; the Explorer commits the merge), resolve the
      changelog, skill-version, manifest, `boss-lib.sh` and test-version
      conflicts, keep 1.7.0 plus the ACP CLI prompt and its assertions,
      regenerate the manifest, and run the suite on the combined tree.
- [x] 9.2 P1: the review role still permits writes outside `reviews/`. Replace
      the OpenCode broad shell allow with an allowlist of read-only commands,
      make the Claude validator reject extra Edit/Write rules outside
      `reviews/`, isolate test writes, and verify an edit and a shell write to a
      source file are denied while both review files are writable.
- [x] 9.3 P1: a stale sidecar can certify a replacement reviewer. Bind reuse to
      the recorded pane, tab, workspace and session, not just the agent name;
      normalize `model#variant` before catalog lookup; leave independence
      unverified when the apply model is unknown; test a replaced pane, a
      changed apply config and the same vendor through distinct providers.
- [x] 9.4 P1: finish can still close another project's review tab through the
      label branch. Verify checkout and caller ownership there too, keep the
      sidecar and warn when a close fails, and test two same-label projects in
      one workspace plus a failed close.
- [x] 9.5 P2: plan and review submit their first prompt in startup argv before
      the readiness gate. Wait for readiness before the prompt or use
      engine-specific startup evidence; test a boot dialog, a valid first turn
      still working at the wait, and actual command expansion on both engines.
- [x] 9.6 P2: the documented Claude settings path with `~` fails validation.
      Expand `~`, resolve the path once to an absolute file, pass that exact
      file, and test the documented TOML value and a relative path.
- [x] 9.7 P2: stale text or an unrelated sequence change can still hide a
      dropped prompt. Use request-specific evidence with a pre-send snapshot or
      nonce, keep the RPC and retry inside the remaining budget, and test an
      unchanged pane with the previous SHA, an unrelated sequence increment and
      budget exhaustion.
- [x] 9.8 P2: manual dispatch ignores runner bullets in a configured mission
      directory and picks the first of conflicting declarations. Use
      `[missions].dir`, define the conflict resolution, document the bullet
      scope, and test a configured directory and four distinct
      explicit/bullet/role/global values.
- [x] 9.9 P2: custom planning input can still put propose before the gate.
      Trim and match tokens before the prefix checks, reject a leading-space or
      malformed propose, keep operator context out of the workflow commands,
      and show per-engine examples; test malformed prefixes and embedded
      proposes.
- [x] 9.10 P2: the old README plan recipe and the active model-triangle specs
      still prescribe `[jobs.plan]`, `second_review` and an ACP `plan-gpt` that
      the tab adapter rejects. Update the recipe to `[roles]`, supersede the
      triangle selectors and the job-substrate design's session-ID claim while
      preserving the job API, and test the published TOML through the tab
      command.
- [x] 9.11 P2: the suite still reads the active `opencode-job-substrate` and
      `plan-model-triangle` directories unconditionally. Resolve active or
      archived paths, simulate both archives, and keep the assertions stable.

## Workflow follow-up

- Archive the change after the review passes and the branch is merged.
