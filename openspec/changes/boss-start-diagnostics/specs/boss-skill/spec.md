# Spec Delta

## ADDED Requirements

### Requirement: Start failures list their causes and diagnose the pane first

The shared run procedure SHALL replace the quota-only explanation with a list
of `agent_not_ready` causes: exhausted weekly quota, bypass-permissions dialog,
folder-trust dialog, missing binary or authentication. It SHALL tell the
Explorer to read the pane and the dialog remedy before retrying.

#### Scenario: Multiple causes named

- **WHEN** a native Claude start fails with `agent_not_ready`
- **THEN** the procedure says to read the pane tail and check quota, dialogs,
  binary and authentication before any retry

#### Scenario: No automatic confirmation

- **WHEN** the pane shows the bypass or trust dialog
- **THEN** the procedure says to change the setting or trust entry, not to
  confirm it automatically
