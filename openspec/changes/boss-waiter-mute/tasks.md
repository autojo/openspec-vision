# Tasks

## 1. Waiter state

- [x] 1.1 Clear `model.mismatch_reported` at the start of a new working phase
      in `boss-waiter`, and verify a second settle wakes after a mismatch while
      the same turn still does not double-wake
- [x] 1.2 Add `muted` to `boss status`/`boss wait` and make `boss wait` clear
      the flag; verify status is read-only and the next settle wakes
- [x] 1.3 Add the retrigger reset (`mismatch_reported`, `stop_reason`,
      `last_state=retriggered`) with gate re-evaluation when the runner model
      changed; verify a corrected runner leads to a pending confirmation

## 2. Model confirmation

- [x] 2.1 Evaluate `expect` globs in `boss_model.py:confirm` and record the
      matched id; verify the Opus alias confirms and an unmatched model still
      mismatches
- [x] 2.2 Pass the Herdr agent session id into `read_claude_record` and prefer
      the matching transcript; verify a newer unrelated transcript is ignored
      and the fallback still works without a session id
- [x] 2.3 Document `vendor`/`expect` in the model config and add the native
      Claude full-id rule to `README.md`; verify the documented snippet parses

## 3. Wake target

- [x] 3.1 Make `boss_target_meta` emit `name: null` and keep wake-event JSON
      valid for a nameless agent; verify `boss_record_wake_event` with a
      nameless Explorer
- [x] 3.2 Add the pane fallback to `boss_wakeup_check` and a doctor check for a
      nameless Explorer; verify the doctor warning and reachable result
- [x] 3.3 Update the test fixture for a nameless Explorer and the wake path;
      verify the new tests pass

## 4. Skill and rollout

- [x] 4.1 Update the shared block in `vision/SKILL.md` (S1/S2/S5 and the
      transition rule) and synchronise `boss/SKILL.md`; verify the shared block
      is identical and the drift test passes
- [x] 4.2 Add the rollout note: after installing, restart running native
      waiters or let the operator finish/retrigger them; verify the README and
      the release note name the step
- [x] 4.3 Run `./tests/run.sh` and `openspec validate --all --strict`; verify
      all tests pass and the manifest matches

## 6. Review findings (P2 only)

- [x] 6.1 P2: a changed-model retrigger must merge declaration/catalog fields into
      the existing `.model` object and preserve `cost_usd`, `tokens`, `seen`,
      `warning_80` and warning timestamps; test that usage survives a changed
      model retrigger
- [x] 6.2 P2: for a live ACP apply, a changed-model retrigger must not pretend
      to change the supervisor model. Restrict the gate update to native applies
      and return explicit new-dispatch guidance for live ACP (or reconfigure the
      supervisor); test a live ACP changed-model retrigger
- [x] 6.3 P2: the nameless Explorer fallback must use the boss/dispatcher
      workspace (or the recorded `.boss_pane`), not the worktree workspace;
      fix the doctor fallback key and test a worktree state

## Accepted gaps (P3)

- README, shared skill and CHANGELOG wording for the changed-model retrigger
  remains slightly stale.
- The skill frontmatter version stays 1.8.0 while the runtime is 1.8.1; a
  packaging version bump follows with the next release.
- Some retrigger tests do not fail for the exact usage/live-ACP regressions;
  the P2 tests in group 6 cover the new behaviour.
- The spec scenario says `project: null` while the implementation uses
  `name: null`.
- The session-bound Claude transcript lookup scans all transcripts per poll; it
  is dormant because no Claude runner is configured.
