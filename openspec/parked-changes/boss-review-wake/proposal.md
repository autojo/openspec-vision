# Proposal

## Why

`boss review start` creates an interactive review tab but arms no waiter and
its prompt names no callback, so no wake arrives when the review ends. The
command output and the skill do not say that. Calling it twice within seconds
returns `status: reused` and sends the prompt a second time. The review vendor
lookup also reads only `[models.X].vendor`, so the DeepSeek review runner
reports `unknown_vendor` unless `vendor = "deepseek"` is set.

## What Changes

- Arm a one-shot review waiter on `boss review start` with a sidecar carrying
  the dispatcher, `role: "review"`, the reviewed SHA and the report path; wake
  the Explorer once with the verdict and review file.
- Until the waiter exists, report `"wake": "none"` and a warning line instead of
  implying a wake.
- Make the reuse path idempotent: while the reviewer is `working`, a second
  start returns `reused` and sends no prompt; a new round after idle still
  prompts.
- Require an explicit `[models.X].vendor` for known vendors; document
  `review-deepseek-tab` (DeepSeek) and its `[roles.review]` entry. A same-vendor
  review is reported as a gap, not called independent.
- Update the skill: review start arms a one-shot wake, call it once per round,
  and read `reviews/<sha>-independent.md` when it wakes.

## Capabilities

### New Capabilities

- `boss-review-wake`: the independent review tab's waiter, idempotent reuse,
  vendor lookup and wake result.

### Modified Capabilities

- `boss-skill`: the review-start procedure says the tab arms one wake and that
  a round is started once.

## Impact

`runtime/bin/boss-review.sh`, `runtime/bin/boss-waiter` (review role),
`runtime/bin/boss-lib.sh`, `tests/run.sh`, `boss/SKILL.md`, `vision/SKILL.md`
(shared block), `README.md` and the `[models]`/`[roles]` documentation.
