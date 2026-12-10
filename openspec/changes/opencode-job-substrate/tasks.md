# Tasks

## 1. CLI spikes

- [ ] 1.1 Verify `opencode run --session` creates a top-level session, resumes
      an idle session with a new prompt, and report what happens when the
      session is busy. Verifizieren: a throwaway session shows the new user
      message in `opencode session export`; the busy case is documented.
- [ ] 1.2 Compare settle signals: the `opencode run` process exit versus the
      session stop state from `opencode session export`/`api`. Verifizieren: a
      throwaway run records which signal appears first and is reliable.
- [ ] 1.3 Verify a review agent with code edits denied but `reviews/` writes
      allowed can still run `git diff`, read files and run the project's tests.
      Verifizieren: the code edit fails, the review-file write and the read
      commands succeed.
- [ ] 1.4 Verify model variants: `opencode run --model openai/gpt-6.2-sol#max`
      is accepted, an unknown variant fails, and agent-pinned variants versus
      `--model` precedence is recorded. Verifizieren: the throwaway runs show
      the accepted selector and the failure, and the session export shows which
      variant was effective.

## 2. Job state and command surface

- [ ] 2.1 Add the job module and dispatch: `boss job start|status|collect|cancel`
      appear in `boss --help` and in the generated command wrappers.
      Verifizieren: `boss job --help` lists all four and the wrapper-drift check
      is green.
- [ ] 2.2 Define the per-job state file (change, role, phase, session id,
      worktree, branch, base/reviewed SHA, model selector, round, waiter pid) with a
      process-unique temp write and the existing lock pattern. Verifizieren:
      a state read/write test survives two concurrent writers without corruption.

## 3. Start a job

- [ ] 3.1 Create or reuse the change's worktree and start a session in it with
      the role's model selector and agent; record the session id before the
      first turn.
      Verifizieren: with a stub `opencode`, the recorded argv contains
      `run --session`, `--model openai/gpt-6.2-sol#max` and the worktree
      directory; state phase is running and the selector is stored.
- [ ] 3.2 Fail closed on an unavailable model, missing agent or failed session
      start, with a named error and no running job. Verifizieren: the failure
      cases leave no `running` state and print the error code.

## 4. Waiter and wake

- [ ] 4.1 Start a detached waiter that writes the result and wakes the boss with
      `opencode run --session "$OPENCODE_SESSION_ID"`. Verifizieren: a stub
      records one wake prompt after the job exits, and a failed wake retries with
      backoff while the result stays readable.
- [ ] 4.2 Reconcile after a boss restart: `boss job status` reports the recorded
      session, worktree and phase without starting anything. Verifizieren:
      status after clearing the in-process cache matches the state file.

## 5. Collect, result contract and cancel

- [ ] 5.1 Record a JSON result on settle: status, session id, model, worktree,
      stop reason, usage if available, and for reviews `verdict` plus
      `review_file`. Verifizieren: `boss job collect` returns that object and a
      review without a verdict is rejected.
- [ ] 5.2 Cancel stops the turn and the waiter, marks the job cancelled and
      keeps session, worktree and state. Verifizieren: after cancel the phase is
      cancelled and the worktree and state still exist.

## 6. Roles, selectors and planning

- [ ] 6.1 Map `plan`, `boss`, `apply` and `review` to full selectors and agents
      in the job configuration; plan and review may share `openai/gpt-6.2-sol#max`,
      apply uses DeepSeek, and the review role uses `boss-review` (code edits
      denied, `reviews/` allowed). Verifizieren: `boss job start --role` and
      the plan start pass the expected `--model provider/model#variant`/`--agent`;
      an unknown variant fails; a same-vendor review is reported as a gap rather
      than started as independent.
- [ ] 6.2 Add `boss plan start`: an interactive session on the plan selector
      without a worktree that may write `openspec/` and prints its session id.
      Verifizieren: with a stub `opencode`, the argv has no worktree, uses the
      plan selector and the planning agent, and the command leaves the user a
      resumable session id.
- [ ] 6.3 Document the role mapping, the selector format and the fixed boss
      model. Verifizieren: the documented examples match the config keys and
      the help output.
- [ ] 6.4 Install the OpenCode agent profiles `boss-apply`, `boss-review` and
      `boss-plan` with `install.sh`; the review profile denies code edits and
      allows `reviews/`. Verifizieren: the installer test finds all three files
      in a temporary HOME and the review profile carries the two permission
      rules; `boss job start --role review` passes `--agent boss-review`.

## 7. Documentation

- [ ] 7.1 Document `boss job`, the state fields, the waiter/wake path and the
      result contract in `README.md` and the boss skill. Verifizieren: the
      documented commands appear in the help output and the state field list
      matches the implementation.

## 8. Integration

- [ ] 8.1 Run an end-to-end flow with a stub `opencode`: start the plan
      session, start apply, settle, wake, start review, clean verdict, collect,
      cancel a second job. Verifizieren:
      the sequence creates no Herdr/ACP process and the full suite is green.

## Workflow follow-up

- Archive this change after the review and the suite are green.
- Build `opencode-apply-review-loop` on the substrate, then
  `opencode-only-cutover` to remove Herdr, ACP and Claude and switch the
  installer.
