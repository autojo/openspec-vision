# Spec Delta

## Purpose

Defines the external review station's model boundary and the SSH key isolation
required for forced-command uploads.

## ADDED Requirements

### Requirement: The station model is named and limited to build and report work

The station profile or charter SHALL name the model and effort used on the
external station. A weak station model SHALL only build, test, photograph and
install; it SHALL NOT decide core logic or author code changes, which come from
a runner.

#### Scenario: Station profile names the model

- **WHEN** an external station pass is planned
- **THEN** the charter or station profile names the station model and effort

#### Scenario: Core logic stays with a runner

- **WHEN** the station finds a failing test that needs a code change
- **THEN** the checklist says to report the failure and have a runner make the
  change, not the station model

### Requirement: Forced-command SSH uses IdentitiesOnly

Every SSH upload or command using a forced-command key SHALL pass
`-o IdentitiesOnly=yes` with the explicit key, and the checklist SHALL check
`ssh -G <host>` and the landing path before trusting an upload.

#### Scenario: Identity isolation is verified

- **WHEN** the station checklist runs before an upload
- **THEN** `ssh -G <host>` shows `identitiesonly yes` and the explicit key is
  the only identity offered

#### Scenario: Wrong landing path stops the upload

- **WHEN** files land in the remote home instead of the configured `eingang/`
  directory
- **THEN** the upload is treated as failed and the key isolation is reviewed
