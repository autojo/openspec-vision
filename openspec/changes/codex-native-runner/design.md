# Design

## Context

See `proposal.md` for motivation. The existing runtime has native-runner
special cases for `claude` and `opencode` in `runtime/bin/boss-lib.sh` and
`runtime/bin/boss`, while `codex` is only recognised by generated-config
detection, `apply_template_for` and the process-reaper marker list. Herdr
supports `--kind codex`, and the local Codex CLI uses OpenAI's ChatGPT
subscription (`billing = "quota"`); its interactive flags are `--model`,
`--config model_reasoning_effort=<level>`, `--profile`, and
`--dangerously-bypass-approvals-and-sandbox`. The shared `boss.toml` is not
changed by this design; operators supply their own Codex runner entries.

## Goals / Non-Goals

**Goals:**

- Make `kind = "codex"` a complete native runner for apply, session, plan and
  review tabs, matching the role-tab and model-gate behavior of `claude`.
- Keep one argument-building path for Codex so apply/session and tab adapters
  cannot drift, including explicit-`args` precedence and bypass default.
- Keep model, policy and doctor reports factual: subscription models are quota,
  unreadable session records are `unverifiable`, and bypass mode has no
  command-pattern deny enforcement.

**Non-Goals:**

- Adding Codex runner entries or model catalog rows to
  `~/.config/openspec-boss/boss.toml`, or editing `~/.codex/config.toml`.
- Adding an ACP transport for Codex (`codex acp` is not part of the supported
  runner surface).
- Adding Codex command wrappers or changing the OpenCode/Claude wrapper layout.
- Changing the policy model for OpenCode, Claude or ACP runners.

## Decisions

### 1. One Codex start-argument builder

Add a shared helper for Codex native start arguments used by both
`runner_args_of` (apply/session) and `engine_start_args` (plan/review tabs):

- `model` maps to `--model <value>`;
- `effort` maps to `--config model_reasoning_effort=<value>` (Codex 0.178 has
  no `--effort` flag);
- optional `profile` maps to `--profile <value>`;
- existing runner `args` are passed through;
- `--dangerously-bypass-approvals-and-sandbox` is added unless `args` already
  contains an approval/sandbox control flag (`--dangerously-bypass-approvals-
  and-sandbox`, `--sandbox`/`-s`, `--ask-for-approval`/`-a`, or
  `--approve-for-me`), so explicit operator flags win and no flag repeats.

`resolve_runner` rejects a Codex runner that declares `model`, `effort` or
`profile` and also sets the corresponding flag in `args`. The existing
`--model`/`-m` and `--effort` duplicate checks are extended with
`model_reasoning_effort` in `-c`/`--config` and `-p`/`--profile`.
*Alternative rejected:* separate builder code in `runner_args_of` and
`engine_start_args`; that is how the Claude/OpenCode adapters already diverge
in subtle ways and would make bypass precedence easy to miss in one path.

### 2. Engine spellings and plan-prompt gate

`engine_command codex explore|propose` returns `$openspec-explore` and
`$openspec-propose`; the existing `apply_template_for codex` already returns
`$openspec-apply-change {change}`. `plan_prompt_for` gets an explicit
per-engine accepted spelling and a list of rejected foreign spellings,
including `/opsx-explore`, `/opsx:explore`, `/opsx-propose` and
`/opsx:propose` for Codex. The plan tab adapter for Codex calls the same
start-argument builder and does not require `args` for model/effort.

*Alternative rejected:* treating all non-OpenCode engines as `/opsx:`; Codex
uses skill-invocation spellings and would otherwise reject its own prompt or
accept the wrong one.

### 3. Model pinning and verification

`model_runner_pinned` and `model_pinned_runners` recognise native `codex`
alongside `claude` and ACP. Provider/vendor and catalog checks are unchanged.
A `billing = "quota"` Codex model is allowed through the native late-
confirmation gate; a `billing = "metered"` Codex model remains refused with
`model_confirmation_late` because Codex native has no pre-prompt confirmation.

For verification, `runtime/lib/boss_model.py` gains a read-only Codex adapter
that looks for the Codex thread/session record and reads its declared model
(and effort when present) after the first answer, using the Herdr agent session
id when available. The adapter is bounded and version-tolerant: if the Codex
session store cannot be read or has a different shape, it returns
`unverifiable` and never fabricates `confirmed`. The session path is
overridable for tests, matching the existing `BOSS_CLAUDE_PROJECTS_DIR`
injection point.

### 4. Policy and doctor honesty

Bypass mode is deliberately accepted by the operator, but Codex has no
`--disallowedTools` equivalent. `policy_check` returns status `off` for an
empty deny list (existing behavior), and for a non-empty Codex deny list
returns `unavailable` with a hint naming bypass mode and the absence of a
command-pattern deny list; it never reports `enforced`. Doctor reports missing
Codex CLI/Herdr integration and bypass-boundary notes read-only and never
writes `~/.codex/config.toml`.

### 5. Herdr integration installation

`install.sh` adds `codex` to the existing `opencode claude` integration loop,
runs `herdr integration install codex`, and verifies `codex: current` alongside
the existing OpenCode check. Existing install tests keep the Claude path
lenient and cover the Codex current/stale cases.

### 6. Documentation and versioning

The shared RUN block is edited once in `vision/SKILL.md` and synchronised
byte-for-byte into `boss/SKILL.md`; it documents Codex spellings, bypass
default, `model`/`effort`/`profile`, and subscription `billing = "quota"`.
README, CHANGELOG, `runtime/MANIFEST.sha256` and the version expectation move
together. Existing tests that assert Codex is `unknown_engine` are replaced by
Codex parity tests; no live configuration file is touched.

## Risks / Trade-offs

- **Codex bypass flag is broad:** it bypasses approvals and sandbox. The
  operator explicitly requested bypass mode; doctor and policy text name the
  boundary, and explicit `args` can override it per runner.
- **No command-pattern deny for Codex:** only the charter bounds Codex applies;
  `policy_check` reports `unavailable` instead of pretending enforcement.
- **Codex session format may change:** the verification adapter is read-only
  and falls back to `unverifiable`; quota applies continue, while metered
  native Codex remains refused by the existing gate.
- **Codex app-server daemon/shared CLI behavior:** `--dangerously-bypass-
  approvals-and-sandbox` is passed per invocation; operators can add flags such
  as `--no-daemon` in explicit `args` if their Codex version needs isolation.
- **TUI dialog differences:** Codex start failures may differ from Claude's
  dialogs; dispatch diagnostics retain `pane_tail` and raw Herdr errors, and
  doctor does not auto-confirm anything.

## Migration Plan

1. Extend validation, the shared Codex argument builder, engine spellings and
   plan-prompt checks; add unit tests for mapped flags, bypass precedence and
   duplicate rejection.
2. Add Codex model pinning/gate support, the read-only verification adapter
   (or its `unverifiable` fallback), policy reporting, doctor checks and
   installer integration.
3. Update the shared skill block, README, CHANGELOG, manifest and version;
   replace old `unknown_engine` Codex test expectations with parity tests.
4. Run the full regression suite and manifest validation before commit.
   Rollback is removal of the Codex branches; existing non-Codex runners and
   all unchanged configs remain unaffected.
