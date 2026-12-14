# Tasks

## 1. Dirty gates

- [ ] 1.1 Add the boss-owned path filter and apply it to the `plan` dirty mode
      and the finish base check; verify journal/lessons are ignored while other
      `openspec/` paths still block
- [ ] 1.2 Verify `boss plan commit` still stages and commits the journal and
      lessons paths
- [ ] 1.3 Add tests for a journal entry before worktree dispatch and before
      `boss finish --discard`, plus a non-journal openspec edit that still
      blocks; run `./tests/run.sh` and `openspec validate --all --strict`
- [ ] 1.4 Document the boss-owned files in README; verify the text names both
      paths and `plan commit` as the commit path
