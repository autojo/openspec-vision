# Spec Delta

## Purpose

Defines how a failed native start reports its pane evidence and known Claude
dialogs, how doctor checks the bypass and trust settings, and the optional real
start probe.

## ADDED Requirements

### Requirement: A failed start returns pane evidence and the raw error

When a native runner start or readiness wait fails, the runtime SHALL read the
pane before closing the tab and SHALL include the pane tail and the raw Herdr
error in the `agent_not_ready` result.

#### Scenario: Blocked start returns the dialog

- **WHEN** `herdr agent start` returns a blocked/not-ready error
- **THEN** the error JSON carries the pane tail and the raw Herdr code/message

#### Scenario: Empty pane still carries the raw error

- **WHEN** the pane read returns nothing
- **THEN** the result still carries the raw Herdr error and a non-empty explanation

### Requirement: Known Claude start dialogs name the remedy

The runtime SHALL recognise the bypass-permissions warning and the folder-trust
dialog in the pane text and SHALL name the remedy setting or `~/.claude.json`
entry; it SHALL NOT send keys to confirm either dialog.

#### Scenario: Bypass warning

- **WHEN** the pane shows "Bypass Permissions mode"
- **THEN** the result names `skipDangerousModePermissionPrompt` in
  `~/.claude/settings.json` and sends no keys

#### Scenario: Trust dialog

- **WHEN** the pane shows "Do you trust the files in this folder?"
- **THEN** the result names trust for the project or worktree root in
  `~/.claude.json` and sends no keys

### Requirement: Doctor checks Claude bypass and trust settings

`boss doctor` SHALL check every native Claude runner that is configured and
uses `bypassPermissions` for the bypass warning setting and the project/worktree
root trust, and SHALL report missing entries as warnings without editing the
files.

#### Scenario: Warning when the setting is missing

- **WHEN** the Claude bypass runner is configured and
  `skipDangerousModePermissionPrompt` is not true
- **THEN** `boss doctor` warns with the file and key to set

#### Scenario: Trust is checked for the root

- **WHEN** the worktree or project root has no trusted entry
- **THEN** `boss doctor` warns with the path and entry to set

### Requirement: Optional native start probe

`boss model check <runner> --start` SHALL start the native runner in a
throwaway tab, report ready, blocked or failed with the pane tail and argv,
and close the tab; it SHALL send no prompt.

#### Scenario: Start probe reaches ready

- **WHEN** the native runner starts ready
- **THEN** the check reports `ok` and closes the throwaway tab

#### Scenario: Start probe is blocked

- **WHEN** a start dialog blocks the runner
- **THEN** the check reports `blocked` with the pane tail and remedy and closes
  the tab
