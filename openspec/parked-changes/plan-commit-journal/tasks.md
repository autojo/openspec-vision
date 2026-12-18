# Tasks

## 1. Commit the journal with the plan

- [x] 1.1 Add `openspec/journal.md` to `plan_paths_for` when the file exists,
      without adding any path outside `openspec/`. Verifizieren: a temp project
      with a journal-only dirty base returns `status: committed` and a commit
      id, and `git status --porcelain -- openspec/journal.md` is empty.
- [x] 1.2 Add the regression to `tests/run.sh`: after the first plan commit,
      append a journal line, run `boss plan commit`, assert the journal is in
      the commit and the plan tree is clean; keep the code-dirty case green.
      Verifizieren: the test passes and fails when the journal path is removed
      from `plan_paths_for`.
- [x] 1.3 Run `./tests/run.sh`, `openspec validate plan-commit-journal
      --strict` and `./install.sh` against a temporary HOME. Verifizieren: suite
      green, validate zero, installer test green.

## Workflow follow-up

- Archive this change after the review and the suite are green.
- After this, plan `boss-run-frictions` for the remaining four operator
  frictions; do not mix them into this change.
