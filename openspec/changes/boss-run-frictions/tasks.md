# Tasks

## 1. Trial authorization

- [ ] 1.1 Reuse a valid trial record for the same model and effort; use the
      mission's Spending amount as the confirmation for a needed trial.
      Verifizieren: a temp config and record dispatch without a second prompt;
      a changed effort still reports a stale trial.
- [ ] 1.2 Add a regression for the reuse and the changed-effort path with a
      stub model probe; no real model call.

## 2. Worktree setup

- [ ] 2.1 Add a configured setup command to the project config and run it after
      worktree creation, before the apply prompt and tests. Verifizieren: a temp
      project's setup writes a marker before the test stub runs.
- [ ] 2.2 On setup failure, stop with `worktree_setup_failed` and the log; no
      test result. Verifizieren: a failing setup leaves no test pass/fail and
      names the log.

## 3. Reconcile handoff

- [ ] 3.1 Record `reconcile: due|done` in finish and park, and emit at most one
      reconcile action on the next dispatch/status. Verifizieren: temp state
      with finish then dispatch produces one action, not three.
- [ ] 3.2 Keep the reconcile command as the only thing that changes the plan;
      dispatch does not auto-run it. Verifizieren: the handoff state is read but
      no reconcile event is written by dispatch.

## 4. Test gate lock

- [ ] 4.1 Add a per-project test-gate lock under the state root; a second gate
      waits with a short timeout or names the holder. Verifizieren: two stub
      test commands run serially and the second reports/waits.
- [ ] 4.2 Show the lock and pid in `boss status`; add `boss gate <project>` (or
      the chosen flag) and document it. Verifizieren: status names the holder
      while the stub test sleeps.

## 5. Gates and docs

- [ ] 5.1 Document the setup key, the trial reuse, the reconcile handoff and the
      gate lock in README and the skills. Verifizieren: the documented keys and
      commands match the code.
- [ ] 5.2 Run `./tests/run.sh`, `openspec validate boss-run-frictions --strict`
      and `./install.sh` against a temporary HOME. Verifizieren: suite green,
      validate zero, installer green.

## Workflow follow-up

- Archive this change after the review and the suite are green.
- If the implementation grows, split the worktree setup and the test gate into
  their own change before starting; do not mix them into one uncontrolled edit.
