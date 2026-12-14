# Design

## Context

See `proposal.md`. The checklist lives in `vision/references/external-review.md`
and is referenced from the shared skill block. There is no runtime station
registry; the station is described in the mission charter.

## Goals / Non-Goals

**Goals:** a clear station model boundary and a portable SSH key-isolation check.

**Non-Goals:** adding a station registry to boss; changing SSH configs.

## Decisions

### 1. Station model belongs in the charter

The charter/station profile names the model and effort (for example a small
model at low effort). The station role is build/test/photograph/install; it must not
decide architecture, specs or core logic. Code changes come from a runner; the
station reports failures with logs. *Alternative rejected:* letting the station
fix code; it is an external, untrusted-ish environment and has no review.

### 2. IdentitiesOnly for forced-command keys

Every SSH upload/call using a forced-command key uses
`ssh -o IdentitiesOnly=yes -i <key> ...`; the checklist verifies
`ssh -G <host> | grep -i '^identitiesonly yes'` before uploading and checks the
destination path (`eingang/`). A failure means no upload.

### 3. Checklist and doctor guidance

Add the two items to the external-review checklist; the skill reference points
to them. A station check script can reuse the same `ssh -G` probe; no new boss
doctor station check without a station registry.

## Risks / Trade-offs

- `ssh -G` prints configuration only; it does not prove the server-side forced
  command. The checklist still verifies the landing path.
- A station model can still write code if the operator allows it; the rule is a
  workflow contract, not a sandbox.
