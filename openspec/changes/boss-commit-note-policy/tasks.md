# Tasks

## 1. Warning and JSON

- [ ] 1.1 Add the note/policy phrase check in `dispatch_change` and append the
      warning to `warnings`; verify both directions and a quiet matching note
- [ ] 1.2 Add `commit_policy` to the started and already-running result JSON;
      verify the field matches the state
- [ ] 1.3 Document the warning and the commit policy field in the dispatch
      section of README and the skill; verify the text
- [ ] 1.4 Add tests and run `./tests/run.sh` and
      `openspec validate --all --strict`; verify green
