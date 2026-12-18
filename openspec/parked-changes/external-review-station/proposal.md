# Proposal

## Why

`vision/references/external-review.md` describes an external station pass but
does not say which model may run it or that a forced-command SSH key must be
used with `-o IdentitiesOnly=yes`. A weak station model can end up making design
decisions, and ssh can offer an unrestricted agent key first, bypassing the
forced command (files landed in home instead of `eingang/`).

## What Changes

- Add the station profile rule: the station model/effort is named in the
  charter/profile; a weak model builds, tests, photographs and installs only,
  never decides core logic; code comes from a runner.
- Require `-o IdentitiesOnly=yes` for forced-command upload keys and add a
  checklist probe (`ssh -G <host>` shows `identitiesonly yes`).
- Add the checks to the external-review checklist/doctor guidance.

## Capabilities

### New Capabilities

- `external-review-station`: the external station's model boundary and SSH key
  isolation.

### Modified Capabilities

None.

## Impact

`vision/references/external-review.md`, `boss/SKILL.md`/`vision/SKILL.md`
(reference mention), `README.md` and the external-review checklist.
