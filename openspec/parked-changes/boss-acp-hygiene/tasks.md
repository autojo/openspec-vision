# Tasks

## 1. Test trap

- [ ] 1.1 Add an EXIT trap to the ACP test fixtures that kills each started
      supervisor and removes its temp state/dir; verify a failure path also
      reaps them
- [ ] 1.2 Assert at the end of the suite that no `boss_acp.py` from the test
      temp root is alive; run the suite twice and verify the count stays at zero

## 2. Doctor and cleanup

- [ ] 2.1 Add the orphan/stale-temp doctor check with the live-state guard;
      verify a seeded orphan warns and a live apply is untouched
- [ ] 2.2 Add the safe `--fix` cleanup of zero-byte `*.acp.*.tmp` files;
      verify only stale temp files are removed
- [ ] 2.3 One-time rollout: kill the current orphaned supervisors whose cwd is
      a temp path/PPID 1 and remove the zero-byte tmp file; verify the counts
      are zero and no live apply state was touched
- [ ] 2.4 Document the doctor checks and test cleanup in README; run
      `./tests/run.sh` and `openspec validate --all --strict`; verify green
