# Spec Delta

## ADDED Requirements

### Requirement: The shared procedure explains profiles and multiple agents

The shared run procedure SHALL say that planner, apply and review agents are
named, that a session selects a profile to pin a model set, and that several
planners or reviewers can run for the same change with distinct tab, sidecar
and report identities. It SHALL say that the global `boss.toml` is shared and
must not be edited for one session.

#### Scenario: Session profile named

- **WHEN** the Explorer starts work that must use only one model set
- **THEN** the procedure says to select the profile via `--profile` or
  `BOSS_PROFILE` instead of editing global `[roles]`

#### Scenario: Second reviewer named

- **WHEN** a change is reviewed by more than one agent
- **THEN** the procedure says to start each with its named agent and read each
  tagged report file
