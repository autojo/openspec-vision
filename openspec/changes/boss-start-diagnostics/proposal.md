# Proposal

## Why

A native Claude runner started with `--permission-mode bypassPermissions` fails
with `agent_not_ready` when the one-time "Claude Code running in Bypass
Permissions mode" warning (or a "Do you trust this folder?" prompt for a new
worktree) is open. `start_herdr_agent` discards the raw Herdr error, the pane
tail can be empty, and the skill mentions only the weekly quota as a cause.
`boss doctor` has no native Claude settings/trust checks and `boss model check`
for a native runner only checks that the command is on PATH.

## What Changes

- Read the pane before closing a failed start and return both the pane tail and
  the raw Herdr error; recognise the bypass and trust dialogs and name the
  remedy (`skipDangerousModePermissionPrompt` in `~/.claude/settings.json`,
  `hasTrustDialogAccepted` for the project/worktree root in `~/.claude.json`).
  Never auto-confirm.
- `boss doctor` checks each native Claude runner with bypassPermissions for the
  settings flag and trust of the project and worktree root; read-only warnings.
- `boss model check <runner> --start` optionally starts the runner in a
  throwaway tab, reports ready/blocked/dialog/tail and closes the tab.
- Replace the quota-only sentence in the skill with a diagnostic list and the
  rule to read the pane first.

## Capabilities

### New Capabilities

- `boss-start-diagnostics`: start failure evidence, known Claude start dialogs,
  doctor checks and the optional native start probe.

### Modified Capabilities

- `boss-skill`: the start-failure section lists the causes and the pane-first
  diagnosis.

## Impact

`runtime/bin/boss-apply.sh`, `runtime/bin/boss-lib.sh`,
`runtime/bin/boss-doctor.sh`, `runtime/bin/boss-model.sh`, `tests/run.sh`,
`boss/SKILL.md`, `vision/SKILL.md` (shared block) and `README.md`.
