# Proposal

## Why

The Explorer's own review is a single reader with nothing behind it: the same
session that planned the change reads the diff, runs the gates and decides that
it is good. A mistake the Explorer is blind to therefore reaches dev and
production unchallenged. In practice a second model of another vendor has caught
budget arithmetic, spec gaps and tests that could not fail, in code the first
review had already passed.

The operator now runs that second review by hand on every change before deploy
(komcierge, 2026-12-10). It is not written down in the skills, so a run does not
carry it and a new session does not know the loop.

## What Changes

- Add one independent review to the shared RUN procedure, after the Explorer's
  review and the commit, before `boss finish` and before any deploy to dev or
  production. It runs as a subagent on a model of another vendor than the
  applying model (the `second_review` role, for example `openai/gpt-6.2-sol`
  against a DeepSeek apply).
- The reviewer reads the committed diff, the change's
  proposal/specs/design/tasks, the tests and the project's `AGENTS.md`, judges
  arithmetic, spec coverage, user-visible wording and whether each test could
  fail, and writes `reviews/<sha>-independent.md` starting with
  `# Independent review by <model> - not a verdict`. It never edits code and
  never commits.
- A finding is written into the change's `tasks.md` and fixed by the existing
  apply agent through `boss retrigger`; never by hand in the Explorer session
  and never by a fresh dispatch.
- The reviewer session stays open and is asked again after the fix, so it sees
  its own earlier findings. Finish and deploy only when it reports nothing left.
- The use of the other model is reported to the operator in the reply - which
  model, what for, what it found - not only in the file.
- The mission charter guidance names the review model in `## Runner Policy`, so
  a planned run has the model before the first dispatch.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `boss-skill`: the shared RUN procedure gains the independent review loop
  before finish and deploy.
- `vision-skill`: the charter guidance names the independent-review model and
  the shared block carries the same loop.

## Impact

- Skill text: `vision/SKILL.md` and `boss/SKILL.md` (one shared block, kept
  byte-identical) and `README.md`.
- Tests: a regression in `tests/run.sh` that both skill copies and the README
  carry the rule, next to the existing shared-block drift test.
- Runtime: none. No command, config key or state field changes; the loop uses
  the existing subagent, `boss retrigger` and `boss review`.
- Configuration: a project that wants the review needs a `[model_roles]
  second_review` runner on another vendor. Without one, the Explorer reports
  the gap and does not label the review independent.
- Out of scope: a new `boss` command that starts or records the review, and a
  machine-readable review report.
