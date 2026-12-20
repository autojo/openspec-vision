# Proposal

## Why

On 20 December 2026 the Komcierge boss stopped in review round 5 on a Codex
worker even though the review prompt was supposed to resume after the 5-hour
quota reset. Codex's TUI showed its built-in low-credit nudge ("Switch to
gpt-6-luna for lower credit usage?") while the session was near its quota
limit. When the boss sent the review prompt through Herdr (`herdr agent prompt`,
which pastes the prompt and presses Enter), the session applied
`thread_settings_applied` for `gpt-6-luna` instead of starting a review turn:
no user message or turn was recorded, the model silently drifted from the
declared `gpt-6.2-sol`, and Herdr returned `agent_prompt_stalled`. The boss
could only pause with a generic `prompt_failed` operator request, hiding that
the worker's model had changed and forcing the operator to diagnose the stop
manually.

The runtime does not disable Codex's rate-limit model nudge on boss-managed
tabs, and a stalled Codex prompt does not check whether the session's model
drifted away from the declared runner model before reporting a generic prompt
failure. Both gaps must close so a routine quota reset cannot silently switch
the worker model or swallow the next prompt.

## What Changes

- Native Codex starts (apply, session, plan and review tabs) pass
  `--config notice.hide_rate_limit_model_nudge=true` by default so Codex does
  not present its low-credit model-switch nudge on boss-managed tabs. An
  explicit `notice.hide_rate_limit_model_nudge` setting in runner `args` takes
  precedence and is not duplicated; `~/.codex/config.toml` is never modified.
- When a Codex prompt submission returns `agent_prompt_stalled`/`timeout`, the
  runtime checks the bound Codex session's actual model against the declared
  runner model before reporting `prompt_failed`. If the model drifted, the loop
  pauses with a named `model_mismatch` stop and operator request that reports
  declared and actual model, does not resend the prompt, and records the pane
  evidence in journal/supervisor diagnostics.
- Keep the existing no-silent-resend rule and the existing quota wait/resume
  flow; a stalled prompt without model drift still pauses with `prompt_failed`.
- Add regression coverage for default start arguments, explicit override
  precedence, model-drift detection after a stalled Codex prompt, and the
  unchanged non-drift prompt-failure path; update the `boss` skill, README,
  CHANGELOG, version and runtime manifest as needed.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `codex-native-runner`: Codex start arguments suppress the low-credit
  rate-limit model nudge by default without editing user configuration.
- `boss-autonomous-loop`: a stalled Codex prompt whose session model drifted
  from the declared runner model pauses with `model_mismatch` and a clear
  operator request instead of a generic `prompt_failed`.

## Impact

`runtime/bin/boss-lib.sh`, `runtime/bin/boss-run.sh`,
`runtime/bin/boss-apply.sh`, `runtime/bin/boss-review.sh`,
`runtime/bin/boss-doctor.sh` (if diagnostics change), `tests/run.sh`,
`boss/SKILL.md`, `README.md`, `CHANGELOG.md`, `BOSS_VERSION` and
`runtime/MANIFEST.sha256`. No Komcierge source files, live `boss.toml`,
`~/.codex/config.toml` or application code are changed by this change.
