# Proposal

## Why

Claude Code workers receive the wrong OpenSpec command spelling from Boss.
The runtime's Claude defaults and generated `boss.toml` template emit
`/opsx:apply`, `/opsx:explore` and `/opsx:propose`, but the installed Claude
Code skills are named `/openspec-apply-change`, `/openspec-explore` and
`/openspec-propose`. In `whoop4all`, the `band-fast-sync` apply worker was
started with `/opsx:apply band-fast-sync`; Claude Code did not load the
OpenSpec apply skill and only saw the surrounding prose. Because the wrong
spelling is also in the default template and `boss init`, every new Claude
runner configured by the operator inherits the same mistake.

## What Changes

- Correct the Claude Code OpenSpec command spellings used by default in
  runtime prompt generation, apply templates and plan prompts:
  `/openspec-apply-change`, `/openspec-explore` and `/openspec-propose`.
- Correct the `boss init` template for Claude runners to use
  `/openspec-apply-change {change}`.
- Keep the Codex (`$openspec-explore`, `$openspec-propose`,
  `$openspec-apply-change`) and OpenCode (`/opsx-*`) spellings unchanged.
- Update the plan-prompt spelling gate so Claude prompts reject `/opsx:`
  spellings and accept the installed `/openspec-*` names.
- Add a read-only `boss doctor` warning when a Claude runner's `apply`
  template uses a legacy `/opsx:` spelling or does not mention
  `openspec-apply-change`; custom templates warn unless they include the
  skill name, without modifying the operator-owned `boss.toml`.
- Update README, `boss/SKILL.md`, `CHANGELOG.md`, tests and the runtime
  manifest for the corrected spellings.
- Append quota-pause journal entries before exposing `waiting_quota` state in
  `runtime/bin/boss-run.sh`, keeping state and journal diagnostics consistent.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `boss-autonomous-loop`: Claude Code OpenSpec explore, propose and apply
  command spellings and prompt spelling validation are corrected to the
  installed skill names.
- `boss-project-config`: `boss doctor` warns read-only about a Claude runner
  whose apply template uses an unknown OpenSpec skill spelling; the generated
  template uses the correct Claude spelling.

## Impact

`runtime/bin/boss-lib.sh`, `runtime/bin/boss-doctor.sh`,
`runtime/bin/boss-run.sh`, `tests/run.sh`, `README.md`, `boss/SKILL.md`,
`CHANGELOG.md` and `runtime/MANIFEST.sha256`.
Existing project `boss.toml` files are operator-owned and are not rewritten
automatically; the change documents the required whoop4all-style update.
