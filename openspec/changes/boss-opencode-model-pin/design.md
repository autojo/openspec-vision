# Design

## Context

The apply worker starts as `opencode mini --model
deepseek/deepseek-flash#max`, but `runner_tab_args` only encodes `#effort`
into the initial launch argument. `ensure_role_worker` reuses a live tab
when the runner config fingerprint and liveness match, and `send_prompt`
waits for idle then calls `herdr agent prompt` without checking or restoring
the live session model. When OpenCode restarts/updates, the TUI reconnects
with its default selection and emits `model-switched` (`max` -> no variant)
before the next user message; all following assistant messages record
`variant: default`.

`boss_model.py:opencode_session` runs `opencode api get /api/session/<id>`
and only unwraps `.result`; real OpenCode v2 returns `.data`. The adapter
therefore finds no top-level model and returns `unverifiable` ("the OpenCode
session record names no model"). `model_name` also drops `providerID`, and
effort reads top-level `variant`/`usage.variant` instead of nested
`info.model.variant` or assistant message records. Because status is always
`unverifiable`, the existing `model.status == "mismatch"` checks in
`boss-run.sh` can never fire for OpenCode.

Observed: vision-skill `ses_d63025781ffektEaBXwmt8ixIr` started with
`--model deepseek/deepseek-flash#max` at 10:03, OpenCode updated 2.6.1 ->
2.6.6 and restarted, and the test-fix prompt at 11:14:44 emitted
`model-switched` from `max` to default; every assistant message afterward had
`variant: default`. The same pattern occurred for Komcierge review-fix and
the earlier vision-skill change after the same restart. Whoop4All started a
fresh worker after the restart and stayed at `max`, confirming restart plus
reuse is the trigger.

## Goals / Non-Goals

**Goals:**

- Every OpenCode prompt runs at the runner's declared model/effort or does
  not run.
- Verification parses real v2 session/message records and detects both model
  and effort drift.
- Reuse after restart is safe and auditable; drift pauses as `model_mismatch`
  with declared/actual evidence.

**Non-Goals:**

- No `boss.toml` schema or runner-config-fingerprint changes.
- No change to Codex/Claude runners or queue/review semantics.
- No automatic switching to a different model; declared configuration wins.

## Decisions

### Pin before prompt, not just at tab start

Add one OpenCode prompt-preparation helper used by every prompt path (initial
apply, test-fix, review-fix, review/plan reuse). It derives the declared
ModelRef (`providerID`, `id`, `variant = runner.variant or runner.effort`)
and checks live session detail via the v2-aware adapter. If the live
model/variant differs, restore it through the OpenCode session model API
(`POST /api/session/<id>/model` with the declared ref) before delivery and
re-read to confirm. If the model cannot be read, pinned or confirmed, fail
closed before prompting with `model_mismatch`/`prompt_failed` including
declared/actual values; no prompt is delivered at wrong effort.

To prevent the mini TUI's submit-time `switchModel` from reverting the pin,
deliver through the OpenCode API prompt endpoint after pinning (preserving
the delivery tag/nonce and idempotent request id) or otherwise prove the
delivery path cannot emit another `model-switched` event; the implementation
must verify the chosen path against the OpenCode API and tests.

Alternative considered: restart the worker tab whenever drift is seen.
Rejected as slower and because the TUI selection can still reset on a later
server reconnect; restoring via API is deterministic and testable.

### Fix the v2 verification adapter

`boss_model.py:opencode_session` should unwrap `.data` first, then `.result`,
then flat JSON (matching the shell helper `opencode_api_get_json`). Model
name canonicalization uses `providerID/id` when provider is present and
accepts legacy `provider/model` strings. Effort reads
`info.model.variant`, falling back to the latest assistant message's
`model.variant` (and legacy top-level `variant`/usage fields). Explicit
`variant: "default"` is a real value and mismatches declared `max`. Model and
effort status are reported independently; missing records stay
`unverifiable`, never confirmed.

### Post-turn enforcement and evidence

After every OpenCode turn, verification runs through the fixed adapter and
the existing mismatch path pauses with `model_mismatch`, recording declared
model/effort, actual model/effort, session id and `model-switched` evidence in
state/journal/operator request. The pin helper records pre-prompt pin actions
(checked, restored, confirmed) in journal and worker state so a restart or
reuse event is inspectable. Existing `runner_config_fingerprint` is unchanged
because drift is runtime session state, not configuration.

### Tests

Extend the OpenCode test stub to serve v2 `{"data": ...}` responses and
`api post` for model pin/prompt. Add fixtures for:
- v2 confirmed model/effort (`max`),
- v2 default variant mismatch and `model-switched` message evidence,
- legacy flat and missing record behavior,
- reused session resetting to default after a restart on both test-fix and
  review-fix paths, asserting pin precedes prompt,
- pin failure failing closed with no prompt and a named mismatch/request,
- post-turn mismatch pausing before the next phase.

## Risks / Trade-offs

- **[API endpoint differences across OpenCode versions]** → Tests cover the
  supported v2 API; if pinning/API prompt is unavailable, Boss fails closed
  before delivering at the wrong effort rather than silently downgrading.
- **[Extra API call before each prompt]** → One session detail read and,
  normally, no write; pin only when drift is observed.
- **[Reviewer/plan workers use the shared path]** → All OpenCode prompt paths
  get the same guarantee; tests cover apply, test-fix, review-fix and review.
- **[Legacy fixtures in existing tests]** → The adapter accepts legacy flat
  and `.result` shapes, so old fixtures continue to pass while new v2
  coverage is added.
