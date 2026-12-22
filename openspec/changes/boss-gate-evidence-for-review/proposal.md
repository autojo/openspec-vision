# Proposal

## Why

The runtime test gate already runs the full configured acceptance suite once
per tested change, but the reviewer is not told about that result and has no
scope boundary against repeating it. In Komcierge the reviewer therefore runs
the full `npm test` suite, `tsc`, `eslint`, `next build` and its own mutation
after the runtime gate already ran the same full suite on the same commit. Each
full suite takes roughly 19–25 minutes on the Pi, so every review round adds
another full suite run for no new information and makes review rounds about
twice as slow as they need to be.

The same gap appears in the apply phase when project-level `AGENTS.md` or
`tasks.md` instructions tell the worker to run the full gates even though the
runtime prompt says the runtime owns the acceptance gate. The contract needs to
be explicit in the runtime prompt: the runtime gate is the single authoritative
full-suite run, and the reviewer consumes its evidence plus targeted checks
instead of re-executing the suite.

## What Changes

- Bind each successful runtime test gate result to the commit it tested, so the
  review phase can distinguish verified evidence for the current SHA from a
  stale gate result.
- Include the verified gate evidence in the review prompt: result, test count,
  command, log path and tested SHA.
- Instruct the reviewer explicitly not to rerun the full configured suite,
  regardless of project `AGENTS.md` or task wording; the reviewer focuses on
  diff, spec, tests, evidence plausibility, targeted diagnostics and mutations.
- When no verified gate evidence exists for the reviewed SHA, instruct the
  reviewer to report that as a finding instead of rerunning the full suite.
- Keep the apply, test-fix and review-fix prompts' existing rule that workers
  run only focused diagnostics and leave the full suite to the runtime gate,
  and make the reviewer scope consistent with it.
- Update `boss/SKILL.md`, `README.md`, the affected specs and regression tests.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `boss-autonomous-loop`: the test gate result is bound to the tested commit
  and supplied as evidence to independent review; the reviewer does not
  rerun the full configured suite and reports missing verified evidence as a
  finding.
- `boss-skill`: the skill documents that the runtime gate is the single full
  acceptance-suite run and that reviewers rely on gate evidence plus targeted
  checks instead of repeating the full suite.

## Impact

`runtime/bin/boss-lib.sh`, `runtime/bin/boss-run.sh`,
`runtime/bin/boss-review.sh` as needed, `tests/run.sh`, `README.md`,
`boss/SKILL.md`, `CHANGELOG.md`, `BOSS_VERSION` and
`runtime/MANIFEST.sha256`. No change to `boss.toml`, runner configuration,
OpenSpec artifact format or the single-command `[tests]` gate schema.

Consumer projects such as Komcierge whose `AGENTS.md` or task templates still
require the apply worker or reviewer to run the full gates are follow-up
documentation edits in those projects; the runtime prompt makes the gate
ownership explicit so the full suite is not repeated even before those project
documents are aligned.
