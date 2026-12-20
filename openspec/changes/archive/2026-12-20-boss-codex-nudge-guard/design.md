# Design

## Context

See `proposal.md` for the incident that motivates this change. The relevant
runtime paths today are:

- `runtime/bin/boss-lib.sh:codex_start_args` builds native Codex start
  arguments from `args`, `model`, `effort`, `profile` and the default bypass
  flag. It never disables Codex's TUI low-credit model nudge, so a Codex tab
  near its 5-hour quota limit can present "Switch to <model> for lower credit
  usage?" and accept that prompt instead of the Herdr-delivered boss prompt.
- `runtime/bin/boss-lib.sh:send_prompt` sends the prompt through Herdr and
  treats `agent_prompt_stalled`/`timeout` as `prompt_failed` after a bounded
  grace check. It does not inspect whether the Codex session's model changed.
- Callers in `runtime/bin/boss-apply.sh`, `runtime/bin/boss-review.sh` and
  `runtime/bin/boss-run.sh` propagate a prompt failure as exit code 1, which
  `pause_worker_turn_failure` maps to the generic `prompt_failed` operator
  request. The existing `verify_worker_model` helper and
  `runtime/bin/boss_model.py native-confirm` already read Codex session and
  thread records read-only and persist `confirmed`/`mismatch`/`unverifiable`.

The existing operator-request mechanism already supports `model_mismatch`
with `retry`/`inspect` choices and keeps `~/.codex/config.toml` and live
`boss.toml` untouched.

## Goals / Non-Goals

**Goals:**

- Stop the Codex low-credit model nudge from intercepting boss-managed Codex
  prompts without changing the operator's global Codex configuration.
- Turn a stalled Codex prompt with a silent model switch into an explicit
  `model_mismatch` stop with the declared and actual model and pane evidence.
- Preserve the no-resend rule and existing `prompt_failed` behavior when there
  is no model drift or the session model cannot be verified.

**Non-Goals:**

- No change to quota thresholds, quota waiting or `boss-quota-monitoring`.
- No automatic model rewriting, automatic operator-request answering, or
  automatic prompt resend.
- No pre-prompt model probe on every turn; only the stalled-prompt path adds
  model-drift diagnosis.
- No global Codex configuration edits and no Komcierge source or `boss.toml`
  changes.

## Decisions

### Suppress the nudge per start invocation

`codex_start_args` will emit
`--config notice.hide_rate_limit_model_nudge=true` by default for every native
Codex start (apply, session, plan and review tabs). A small argument matcher
will detect an explicit `notice.hide_rate_limit_model_nudge` entry in runner
`args`, accepting both `--config key=value` and `-c key=value` spellings (with
or without `=` adjacency), and will skip the default when one is present. This
mirrors the existing bypass-flag precedence rule and never writes
`~/.codex/config.toml`.

Alternative considered: editing `~/.codex/config.toml` once. Rejected because
boss must not touch user configuration and the suppression belongs only to
boss-managed tabs. Alternative considered: always appending the flag even when
`args` sets it explicitly. Rejected because explicit runner arguments are
operator-owned and must not be duplicated or silently overridden.

### Detect model drift after a stalled Codex prompt

Prompt callers will pass the Codex runner context (declared runner JSON, role,
project, session/worker identity) to the failure classification path. When
`send_prompt` reports `agent_prompt_stalled` or `timeout` for a Codex worker,
the runtime will run the existing read-only `boss_model.py native-confirm`
adapter against the bound session (using the existing started-at/session-id
binding) and compare the actual model with the declared model/`expect` globs.
It will return a distinct prompt-failure code (4) only when the adapter reports
`mismatch`; it will never send a second prompt.

`runtime/bin/boss-run.sh:pause_worker_turn_failure` will map code 4 to
`model_mismatch` instead of `prompt_failed`, read the persisted `.model`
object (declared/actual), and build the result/operator-request context with
the declared and actual model, the Herdr delivery error, and a bounded visible
pane tail from the worker pane. The reason will name the model drift and the
operation; journal and supervisor log will carry the same diagnosis. If the
adapter returns `confirmed` or `unverifiable`, the existing `prompt_failed`
path remains unchanged.

Alternative considered: retrying the stalled Codex prompt automatically once
the model switch is noticed. Rejected because prompted-side effects cannot be
proven absent, and the project explicitly never silently resends prompts.
Alternative considered: checking the pane text for the literal "Switch to"
nudge. Rejected because pane rendering is version- and locale-dependent; the
session model record is the authoritative observable.

### Keep existing failure and operator-request contracts

Code 2 (`worker_settle_unavailable`) and code 3 (`worker_settle_timeout`)
remain unchanged. Code 1 maps to `prompt_failed` as before. The new code 4 uses
the existing `model_mismatch` operator request with its `retry`/`inspect`
choices; `boss answer` and `boss resume` semantics do not change. Existing
confirmed-model checks after a successful turn stay in place.

## Risks / Trade-offs

- **Version risk in the Codex config key** → The key is the documented
  `notice.hide_rate_limit_model_nudge` TOML path; add a start-arguments test
  that asserts the exact flag and keep the model-drift detection as a
  defense-in-depth fallback if a future Codex release ignores or renames the
  setting.
- **Adapter cannot read the session record** → Treat as `unverifiable` and
  fall back to `prompt_failed`; do not fabricate a mismatch.
- **Explicit runner `args` disable the suppression** → Preserve the explicit
  operator setting; the stalled-prompt drift guard still turns the resulting
  switch into a clear `model_mismatch` stop instead of a silent generic
  failure.
- **Extra pane read and session read on failure** → Both are bounded and only
  run on an already-failed prompt path, never on the normal success path.

## Migration Plan

No data migration is needed. Existing tabs may have been started before the
new default; they keep working, and a future stalled prompt on such a tab is
still classified by the new drift guard. New tabs started by the updated
runtime carry the nudge suppression. Rollback is a revert of the runtime,
tests, docs and manifest changes; no project state schema changes are needed.
