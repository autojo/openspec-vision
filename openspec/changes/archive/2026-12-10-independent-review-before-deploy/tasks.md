# Tasks

## 1. Record the loop in the shared run procedure

- [x] 1.1 Add the independent review to the shared RUN block in
      `vision/SKILL.md`: after the Explorer's review and the commit, before
      `boss finish` and before dev and production; subagent on another vendor
      (the `second_review` role, e.g. `openai/gpt-6.2-sol` against DeepSeek);
      reads the committed diff, proposal/specs/design/tasks, tests and
      `AGENTS.md`; judges arithmetic, spec coverage, user-visible wording and
      whether each test could fail; writes `reviews/<sha>-independent.md`
      starting `# Independent review by <model> - not a verdict`; never edits
      code, never commits. Verify by reading the rendered paragraph and by the
      text assertions in 3.1.
- [x] 1.2 State the finding path: write it into `tasks.md`, `boss retrigger`
      the same apply, never fix by hand and never dispatch afresh. Verify the
      shared block names `boss retrigger` and `tasks.md` in the same paragraph.
- [x] 1.3 State that the reviewer session stays open, is asked again after the
      fix, and that finish and deploy wait until it reports nothing left.
      Verify the block contains the re-review and the waiting condition.
- [x] 1.4 State that the other model is reported in the reply - which model,
      what for, what it found - not only in the file. Verify the block contains
      the reply requirement.
- [x] 1.5 Add one sentence to the P5 `## Runner Policy` guidance naming the
      independent-review model (the `second_review` role on another vendor) and
      the gap when no such runner exists. Verify the sentence is under the
      `## Runner Policy` bullet and not in the run block.

## 2. Keep one source of the shared text

- [x] 2.1 Re-synchronise `boss/SKILL.md` from `vision/SKILL.md` with the
      drift test's own command, so the block is byte-identical. Verify with
      `diff` on the extracted blocks and with the drift test.
- [x] 2.2 Confirm `vision/SKILL.md` and `boss/SKILL.md` still carry exactly one
      begin and one end marker. Verify with the marker counts in test 56.

## 3. Regression and documentation

- [x] 3.1 Add a regression in `tests/run.sh` next to the shared-block drift
      test: both skill files and `README.md` carry the review rule, the review
      file name, the `- not a verdict` heading, `boss retrigger` and the reply
      requirement. Verify the new checks fail when one phrase is removed from a
      skill copy (temporary local edit, restored afterwards) and pass otherwise.
- [x] 3.2 Document the loop in `README.md`: when it runs, the model role, the
      review file, who fixes a finding, the open reviewer session and the
      reply. Verify the README assertions in 3.1.
- [x] 3.3 Run `./tests/run.sh` with no other suite running
      (`pgrep -f "node.*vitest"` is irrelevant here; check no second
      `tests/run.sh`) and confirm all checks pass, including the existing
      shared-block drift test.
- [x] 3.4 Run `openspec validate independent-review-before-deploy --strict` and
      `openspec validate --all --strict`; both exit zero.
- [x] 3.5 Prove the installed skills would carry the text without touching the
      live installation: run `HOME=<temporary dir> ./install.sh` and grep the
      four installed `SKILL.md` copies (opencode and Claude, vision and boss)
      for the review heading. Verify the temporary install contains the text
      and report that the running session's skills were not replaced.
- [x] 3.6 Keep `install.sh` and `boss --version` behaviour intact: the
      installer test inside `./tests/run.sh` stays green and the temporary
      install prints the installed commit. Verify `boss --version` prints
      `e21fb56-dirty` (the checkout) and both `.boss-runtime-commit` and
      `.boss-runtime-origin` exist next to the installed binary.
- [x] 3.7 Make the review file survive `boss finish`: the Explorer commits
      `reviews/<sha>-independent.md` on the apply branch before finish; the
      shared block, README, spec delta and regression check say so. Verify the
      text assertions include "Explorer commits" and the block stays
      byte-identical.

## Workflow follow-up

- Archive the change after the review passes and the suite is green.
- Sync the `boss-skill` and `vision-skill` deltas into the main specs and
  verify `openspec validate --all --strict`.
