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
- [x] 4.2 Keep the OpenCode `boss-review` profile; the review prompt asks the
      reviewer not to edit code. (Superseded by 10.1: the runtime keeps no
      write policy or settings file.)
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
      agents and review profile match the source (no review settings file)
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

## 10. Operator scope change

- [x] 10.1 Remove the read-only review requirement: delete the Claude review
      settings file, the installer step and the enforcement tests from the
      change and the runtime. The review prompt may still ask the agent not to
      edit code, but the runtime does not enforce it. Update the proposal,
      design and `boss-agent-tabs` delta so no read-only requirement remains.
- [x] 10.2 Drop macOS support: remove `macos-latest` from the CI matrix and
      the macOS comments, do not fix the BSD `sed -i` finding, and verify the
      workflow still runs the suite on Linux.
- [x] 10.3 Fix the remaining round-3 identity findings: reuse requires a
      positive live session match, a missing or changed session is a visible
      gap and sends no prompt; vendor certification uses confirmed or
      authoritative model identity and a real vendor map, never an unpinned
      declaration or a provider string. Verify a replaced pane, a missing
      session, an unpinned apply and the same vendor behind two providers.
- [x] 10.4 Fix the cleanup ownership finding: close only tabs recorded for this
      apply's checkout, exclude the whole caller tab, prefer the verified
      caller over the inherited pane, and keep the ownership record when a
      close fails. Verify a nested checkout, two same-label projects and a
      caller in a non-first pane.
- [x] 10.5 Fix the delivery and budget findings: correlate delivery with this
      submission, bound every probe and recompute the RPC timeout immediately
      before sending, and test a wrapped/absent echo, an old marker with
      unrelated output and a controlled remaining budget.
- [x] 10.6 Reject an explicit `start = "acp"` transport for a plan or review
      tab instead of silently starting native `mini`; verify the error and that
      no tab is created.
- [x] 10.7 Fix the surviving wording and recipe findings: one bullet/vendor
      rule per seat, supersede the old triangle scenario, and have the README
      add the `plan` key to the existing `[roles]` table plus a separate runner
      table instead of appending a second `[roles]`. Verify the published TOML
      through the tab command.
- [x] 10.8 Run `./tests/run.sh` synchronously and `openspec validate --all
      --strict`, mark 10.1-10.8, and report. Do not run `./install.sh`.

## 11. Final P1 fixes

- [x] 11.1 Delivery: retry only on positive evidence of rejection. On a stall
      or timeout with an unchanged pane and an idle agent, report
      `prompt_delivery_unknown`, keep the tab and send nothing again; on a
      working state that predates the submission, also report ambiguity. Test a
      fast accepted turn with no echo, a dropped prompt to an already-working
      agent and the ambiguous timeout.
- [x] 11.2 Independence: certify the review from the actual per-round model
      identity, not the configured runner or a stale `confirmed` value. Use the
      ACP actual model on a mismatch and the reviewer model stored at start;
      when it is unknown, report an unknown gap. Test a stale confirmation with
      a different actual model and a reused session with a changed model.
- [x] 11.3 Finish: carry the whole verified caller tab through the finish and
      workspace-removal sweep, not just the first pane or the inherited pane.
      Refuse to remove a workspace that contains the caller tab. Test a caller
      in a second split and a failed pane listing.

## Accepted gaps (operator scope)

The remaining round-4 P2 findings are accepted and not fixed in this change:

- A fresh generated config defaults to the metered DeepSeek ACP runner without
  its catalog entry, spend limit or trial; the operator adds the `[models]`
  entry before the first metered dispatch.
- A session ID that arrives after the first review prompt can leave the
  reviewer `unverified`; the operator closes and restarts the review tab.
- The prompt preflight probes can exceed a very small shared budget; the
  default 90 s budget is unaffected.
- A startup dialog that hides the ready marker may fail before its handler; the
  operator answers it in the tab.
- The retained `boss job` reviewer now relies on its prompt, not a permission
  boundary; the job API stays additive.
- Vision P2 plans in its own session while the boss plan tab is the boss route;
  the two planning workflows are documented separately.
- The scope assertions read the active `boss-agent-tabs` delta; archiving this
  change moves the file and needs a follow-up test update.

## 12. Final data-safety and CI fixes

- [x] 12.1 P1: an ambiguous native dispatch can delete a live worktree. Make
      `die_json` honour `BOSS_KEEP_FAILED_TAB` before any worktree rollback or
      state deletion, and test a native worktree dispatch whose prompt delivery
      is unknown: one submission, no tab close, no worktree remove, no state
      delete.
- [x] 12.2 P1: finish can still close the caller's tab through the
      recorded-tab fallback when the first pane lookup fails. Resolve one
      caller-tab ID before any close and use it for the fallback; refuse when it
      is unknown. Test a transient lookup failure followed by a successful list
      with the caller on the recorded apply tab, including `--no-merge` and
      `--keep-worktree`.
- [x] 12.3 P2: three test invocations use `HERDR_PANE_ID= ` and fail ShellCheck
      SC1007. Quote the empty assignments and run `shellcheck -S warning
      runtime/bin/* install.sh tests/run.sh` besides the suite.

## Accepted gaps (operator scope)

The remaining round-5 P1s are accepted and not fixed in this change: a reused
review is certified from its launch request rather than a live model readback;
an older ACP `actual` model can survive a reconfirmation and certify the wrong
apply round; and a zero-exit `agent prompt` can count a prior turn as delivery.
These need model/session readback that Herdr does not expose today; the operator
closes and restarts a review tab after changing its model, and an ambiguous
prompt is retriggered manually. The earlier accepted P2 gaps stay as listed
above.

## Workflow follow-up

- Archive the change after the review passes and the branch is merged.
