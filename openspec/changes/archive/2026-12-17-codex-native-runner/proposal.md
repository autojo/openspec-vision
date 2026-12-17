# Proposal

## Why

Codex CLI is installed and logged in with a ChatGPT subscription, and Herdr
already supports `--kind codex`, but the boss runtime only knows partial Codex
hooks. Codex is absent from the engine spellings, plan/review tab adapters and
start arguments, is not treated as a model-pinnable native runner, has no
bypass/policy/doctor handling, and the installer does not install Herdr's Codex
integration. A Codex runner therefore fails with `unknown_engine` or starts
unpinned and without the requested bypass mode.

## What Changes

- Add full native parity for `kind = "codex"` alongside `kind = "claude"`:
  apply, `boss session`, plan tab and review tab start through Herdr with
  `--kind codex`.
- Map runner fields to Codex flags: `model` to `--model`, `effort` to
  `--config model_reasoning_effort=<level>`, optional `profile` to
  `--profile`, and default Codex to bypass mode with
  `--dangerously-bypass-approvals-and-sandbox`. Explicit sandbox/approval flags
  in `args` take precedence.
- Add Codex OpenSpec spellings (`$openspec-explore`, `$openspec-propose`,
  `$openspec-apply-change`) to engine resolution and plan-prompt validation.
- Count `codex` as model-pinnable and run the provider/vendor gate through the
  model catalog. Subscription models are documented as `billing = "quota"`;
  native Codex model confirmation reads Codex session data when readable and
  otherwise reports `unverifiable` without blocking a quota/free dispatch.
- Make policy and doctor honest about Codex bypass mode: there is no
  `--disallowedTools` equivalent, so `policy_check` reports the bypass boundary
  instead of claiming an enforced command deny list.
- Install and verify `herdr integration install codex` in `install.sh` when
  Herdr is available.
- Update the shared RUN block in `boss/SKILL.md` and `vision/SKILL.md`, README,
  CHANGELOG, runtime manifest, version and the regression suite. Existing tests
  that assert Codex is an unknown engine become parity tests.

Out of scope: editing the shared `~/.config/openspec-boss/boss.toml` or adding
live Codex runner entries for any session; this change provides runtime support
only.

## Capabilities

### New Capabilities

- `codex-native-runner`: native Codex runner operations (start arguments,
  bypass mode, model/effort/profile mapping, engine spellings, plan/review tabs,
  model pinning/confirmation, policy/doctor visibility).

### Modified Capabilities

- `vision-skill`: the Herdr integration installation requirement also covers
  Codex.

## Impact

Affected runtime files: `runtime/bin/boss-lib.sh`, `runtime/bin/boss`,
`runtime/bin/boss-apply.sh`, `runtime/bin/boss-doctor.sh`,
`runtime/lib/boss_model.py`, `runtime/bin/boss-test.sh` only where shared
runner helpers require it, `install.sh`, `runtime/MANIFEST.sha256`,
`tests/run.sh`, `README.md`, `CHANGELOG.md`, `boss/SKILL.md` and
`vision/SKILL.md`. No live `boss.toml` changes and no new external dependency;
Codex CLI and its Herdr integration are operator prerequisites.
