# Proposal

## Why

Boss sometimes treats a Codex plan worker as settled while the worker is still
writing. In Komcierge, exploration started at 01:10:09 and Boss paused with
`artifacts_missing` at 01:10:57, but the worker wrote `.openspec.yaml`,
`proposal.md`, specs, `design.md` and `tasks.md` between 01:13:44 and
01:16:43. The same pattern had already occurred with
`count-the-ascent-the-way-komoot-does` (pause at 20:14:52, artifacts at
20:17-20:21). Herdr's idle/done signal alone is not reliable evidence that a
Codex worker has finished writing.

## What Changes

- Add a Codex-aware settlement guard before Boss trusts a Codex worker's
  idle/done signal, using bounded session/activity evidence rather than a
  single Herdr state transition (for example recent Codex session rollout
  activity, pane/output evidence and file-change activity in the project).
- When an explore worker appears settled but the required artifacts are not
  yet present, do not immediately pause with `artifacts_missing`: confirm the
  worker is genuinely quiet, allow a bounded stabilization window while
  activity continues and artifacts appear, and continue exploration/apply when
  the artifacts become complete.
- If the worker remains active or writes late artifacts after a provisional
  check, record the evidence and keep waiting/advance instead of creating a
  premature operator request.
- If the worker is genuinely finished and artifacts remain incomplete or
  missing after the bounded guard, preserve the existing `artifacts_missing`
  pause and operator request with evidence.
- Keep the guard bounded so a stuck or crashed worker still times out and
  never loops forever; extend the guard deadline while activity or artifact
  writes continue up to a bounded cap that covers the documented multi-minute
  late-write window; cover non-explore Codex worker turns where the same
  early-idle pattern can cause premature advancement if evidence is available.
- Fix the OpenCode settlement running-job floor timestamp race surfaced by the
  acceptance gate by capturing the poll timestamp before reading job/evidence
  state, and cover it with a deterministic regression; this is an in-scope
  correctness fix, not an OpenCode policy change.
- Add regression tests reproducing early idle followed by late artifact writes,
  quiet gaps longer than the quiet window, non-Codex worker activity,
  unreadable-evidence working state, a crashed/truly incomplete worker, and a
  normal quick settle; update docs, version and manifest.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `codex-native-runner`: Codex worker settlement requires activity/turn
  completion evidence beyond a single Herdr idle signal, with bounded waiting
  and diagnostics.
- `boss-autonomous-loop`: exploration does not pause with `artifacts_missing`
  while the plan worker is still active or late artifacts are arriving within
  the bounded guard.

## Impact

`runtime/bin/boss-lib.sh` (Codex settle wait/evidence, generic explore artifact
guard and the OpenCode running-job floor race fix),
`runtime/bin/boss-run.sh` (explore artifact check/guard),
`runtime/lib/boss_model.py` or a bounded Codex session reader if reused,
`tests/run.sh`, `README.md`, `boss/SKILL.md`, `CHANGELOG.md`, `BOSS_VERSION`
and `runtime/MANIFEST.sha256`.

## Scope note

The apply commit for this change also carried pre-existing operator/boss
planning artifacts outside this change: the `boss-agent-event-supervision`
proposal/design/spec/task updates, new pending change directories
`boss-opencode-settle-history`, `boss-opencode-model-pin` and
`boss-gate-evidence-for-review`, and their `openspec/queue.md` entries. Those
are not part of this change's runtime behavior and should be reviewed or split
out separately; this change does not edit or remove them.
