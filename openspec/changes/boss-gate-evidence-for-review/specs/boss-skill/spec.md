# Spec Delta

## ADDED Requirements

### Requirement: Skill assigns the full acceptance suite to the runtime gate

The boss skill SHALL state that the runtime test gate is the single full
acceptance-suite run per tested commit, and that an independent reviewer uses
the supplied gate evidence plus focused diagnostics and mutations rather than
repeating the full suite. It SHALL state that project text requiring a worker
or reviewer to run the full suite does not override that boundary.

#### Scenario: Skill explains reviewer scope

- **WHEN** the skill describes the independent review step
- **THEN** it states that the reviewer relies on runtime gate evidence and does not repeat the full configured suite

#### Scenario: Conflicting project instructions are addressed

- **WHEN** the skill describes worker and reviewer prompts
- **THEN** it states that project instructions demanding the full suite from a worker or reviewer do not override the runtime gate ownership
