# Design

## Context

See `proposal.md`. `start_herdr_agent` keeps only `.error.code`;
`die_json` reads the pane before closing but gets no raw error and has no dialog
knowledge. `await_runner_ready` waits for `idle` before the dialog handler, so a
blocking dialog times out. `doctor_check_acp_runners` covers ACP only;
`model_check_json` for native returns "command on PATH".

## Goals / Non-Goals

**Goals:** an actionable `agent_not_ready` error, a read-only doctor warning,
and an opt-in real start probe that never sends a prompt.

**Non-Goals:** automatically confirming dialogs; changing `~/.claude*`; probing
metered models with a prompt.

## Decisions

### 1. Failure evidence and dialog diagnosis

`start_herdr_agent` keeps the raw `herdr agent start` JSON and passes it to
`die_json` as an extra field; `die_json` always includes the pane tail when the
pane exists. A small matcher maps known pane text to a remedy:

- "Bypass Permissions mode" -> set `skipDangerousModePermissionPrompt = true`
  in `~/.claude/settings.json`.
- "Do you trust the files in this folder?" -> trust the project or worktree
  root (`hasTrustDialogAccepted`) in `~/.claude.json`.

The runtime reports; it never sends keys for these dialogs. The generic
`dialog_match`/`dialog_keys` runner field stays for other dialogs.

### 2. Doctor checks are read-only

For each native `kind = "claude"` runner whose args or `permission_mode` use
`bypassPermissions`, `boss doctor` reads `~/.claude/settings.json` and
`~/.claude.json` with `jq` and adds warnings (not failures) when the flag or
the project/worktree-root trust is missing. Paths are expanded from `$HOME`.

### 3. `model check --start`

A new `--start` flag creates a tab in the current workspace with a throwaway
cwd, starts the native runner, waits briefly for ready/blocked, reads the pane,
closes the tab and returns `status: ok|blocked|fail`, `dialog`, `pane_tail` and
`argv`. It sends no prompt, so no model spend. Without `--start`, the current
PATH check stays.

### 4. Skill text

The shared procedure replaces "the tab start fails with agent_not_ready" with a
list: quota, bypass dialog, trust dialog, missing binary/auth; always read the
pane/Dialog remedy first. The vision block is synchronised.

## Risks / Trade-offs

- Reading `~/.claude.json` can be large; use `jq` and cap the reported values.
- Claude dialog text can change; an unknown dialog still returns the pane tail
  so the operator can act.
- `--start` briefly opens a tab and may show a dialog; it closes the tab after
  reading and never confirms.

## Migration Plan

1. Add the diagnostics, doctor checks and `--start` probe with tests.
2. Update the shared skill text and README.
3. Install; run `boss doctor` to see the new warnings.
