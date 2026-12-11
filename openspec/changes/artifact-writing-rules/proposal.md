# Proposal

## Why

In five changes about a nutrition planner, roughly a third of the findings came
from the artifacts rather than from the code: an impossible promise ("every GPX
reports at least 90% of its raw sum" from 200 clean 2.9 m rollers), a copied
redirect that looped for a valid session without an athlete row, a navigation
entry whose page rendered no bar, a delta set that only added rules while three
older deltas still demanded "without login", and tests that checked a hint's
presence instead of the planner's absence, a fixture that stopped holding its
bug, and a card that recomputed its own number.

The planner and reviewer need a small, written contract that makes these gaps
visible before implementation and in review.

## What Changes

- Add a "Writing the artifacts" section to the shared run block with exactly
  five rules and one sentence of rationale from the findings for each:
  1. Only promise what the code can deliver; every SHALL names the implementing
     file(s) and the test that fails when it is removed.
  2. Write the unhappy paths as scenarios: no session, no data, broken link,
     empty input, missing row, offline.
  3. Say where the change lives: every requirement names the page, route or
     component that must render or call it.
  4. One statement, one file: docs and comments must match the code, and the
     design lists the text files whose statement changes.
  5. Accept at the level the driver sees: check the page or route, and the
     absence, not only a unit or a presence.
- Add three questions to the independent-review task: follow every link and
  button to its target and say what a user sees; name the older deltas or rules
  that the change supersedes; and name the mutation that makes each new
  assertion fail.
- Add the same content to `README.md` and the boss/vision skill text, with
  `vision/SKILL.md` as the authored copy and `boss/SKILL.md` re-synchronised by
  the drift command.
- Add regression checks that pin each rule and question, plus a mutation check
  per rule: remove its paragraph from a temporary copy and verify the matching
  assertion fails.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `boss-skill`: the shared run procedure carries the five artifact rules and
  the three review questions.
- `vision-skill`: planning and running apply the same shared rules and
  questions.

## Impact

- `vision/SKILL.md` (authored), `boss/SKILL.md` (re-synchronised), `README.md`
  and `tests/run.sh`. No runtime behaviour changes.
