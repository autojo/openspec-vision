# Proposal

## Why

After the first review/test-fix round, an OpenCode apply worker in
vision-skill switched from the declared `deepseek/deepseek-flash#max` effort
to `DeepSeek V4.1 Flash 1214 · Default` without Boss noticing. The cause is
two-fold: a reused OpenCode session loses its `variant: max` selection after
an OpenCode server restart/update (the TUI reconnects with its default model
and emits a `model-switched` message on the next prompt), and Boss's OpenCode
model verification adapter does not unwrap the real v2 `{"data": ...}`
response, so it reports `unverifiable` with "names no model" instead of
detecting the drift.

The same `max -> default` switch was observed in vision-skill test-fix and
Komcierge review-fix sessions after the OpenCode 2.6.1 -> 2.6.6 restart on
2026-12-22; all subsequent turns in those sessions ran at default effort.

## What Changes

- Re-assert the runner's declared OpenCode model and effort variant before
  every prompt to an OpenCode worker (initial apply, test-fix, review-fix,
  review rounds and plan reuse), restoring the pin through the OpenCode API
  when a reused session has drifted and failing closed if it cannot be pinned
  or verified.
- Ensure the prompt delivery path cannot silently override the pinned model
  (prefer the API prompt path or verify the TUI submit cannot emit another
  `model-switched` event before delivery).
- Fix `boss_model.py` to understand OpenCode v2 responses: unwrap `.data` and
  legacy `.result`/flat shapes, canonicalize model refs as
  `providerID/id`, read nested `model.variant` with message-record fallback,
  and treat explicit `default` as an effort value.
- Report model and effort mismatches independently after each OpenCode turn,
  record declared/actual values and pause with `model_mismatch` instead of
  `unverifiable`; missing records stay `unverifiable`.
- Extend the OpenCode test stub and add regressions for v2 responses,
  `model-switched` evidence, reused sessions resetting to default after a
  restart, test-fix/review-fix pin-before-prompt ordering, and verification
  catching remaining drift.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `boss-autonomous-loop`: OpenCode prompts are model/effort-pinned and
  verified against v2 session records; drift pauses as `model_mismatch`.

## Impact

`runtime/lib/boss_model.py`, `runtime/bin/boss-lib.sh`,
`runtime/bin/boss-apply.sh`, `runtime/bin/boss-review.sh`,
`runtime/bin/boss-run.sh`, the OpenCode stub and tests in `tests/run.sh`,
`README.md`, `boss/SKILL.md`, `CHANGELOG.md`, `BOSS_VERSION` and
`runtime/MANIFEST.sha256`. No `boss.toml` schema change and no change to runner
config fingerprints, queue format or review semantics.
