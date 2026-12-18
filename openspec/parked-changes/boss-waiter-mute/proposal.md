# Proposal

## Why

After a `model_mismatch` wake the native apply waiter is permanently muted:
`boss-waiter` keeps `.model.mismatch_reported=true`, so every later settle is
discarded, including the settle after `boss retrigger`. The first mismatch was a
false alarm because the `[models.*] expect` alias pattern is documented but never
evaluated, and a Claude transcript is chosen by newest file since the dispatch
instead of the Herdr agent session. A nameless Explorer pane also breaks the
wake-target metadata. The Explorer is told `boss wait` proves a wake will come,
which is not true.

## What Changes

- Reset `mismatch_reported` when a new working phase starts after the report, and
  clear the model flags on `boss retrigger` while re-evaluating the gate when the
  runner model changed.
- Evaluate `[models.*].expect` globs in the native confirmation and bind the
  Claude transcript to the Herdr agent session.
- Show a `muted` waiter state in `boss status` and `boss wait`; `boss wait`
  acknowledges the flag so the next settle wakes.
- Make the wake-target metadata tolerate a nameless Explorer, fall back to the
  pane in `boss_wakeup_check`, and report a nameless Explorer in `boss doctor`.
- Update the shared skill text: `boss wait` proves the process lives, config
  changes do not reach a running apply, and one `herdr agent wait` is allowed
  when the waiter is muted.
- Add the rollout note for restarting running waiters after the fix.

## Capabilities

### New Capabilities

- `boss-waiter`: native waiter model confirmation, mismatch mute state and
  wake-target metadata.

### Modified Capabilities

- `boss-skill`: the shared procedure states what `boss wait` proves, that a
  config change needs a new dispatch, and the one-wait exception.

## Impact

`runtime/bin/boss-waiter`, `runtime/bin/boss-run.sh`,
`runtime/bin/boss-lib.sh`, `runtime/lib/boss_model.py`, `tests/run.sh`,
`boss/SKILL.md`, `vision/SKILL.md` (the marked shared block) and `README.md`.
