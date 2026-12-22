# Spec Delta

## ADDED Requirements

### Requirement: Queue entry runner overrides

Queue entries SHALL support optional per-change `plan`, `apply` and `review` runner overrides carried visibly on the queue line, for example `- [ ] change — pending [apply=claude-core]`. `boss queue add` SHALL accept `--plan`, `--apply` and `--review`, and `boss queue set` SHALL preserve existing overrides and allow changing or clearing them without rewriting unrelated text.

#### Scenario: Queue add records overrides visibly

- **WHEN** the operator runs `boss queue add band-fast-sync --apply claude-core`
- **THEN** the queue line for `band-fast-sync` contains an `apply=claude-core` override and lists `claude-core` in `boss queue --json`

#### Scenario: Status update preserves overrides

- **WHEN** `boss queue set` changes an entry with role overrides from pending to active or done
- **THEN** the entry's role overrides remain intact on the rewritten line

#### Scenario: Manual queue annotation is parsed

- **WHEN** an operator writes `[plan=claude apply=claude-core review=claude]` at the end of a queue entry
- **THEN** the runtime parses those role overrides while keeping the change name and status unchanged

#### Scenario: Clear an override

- **WHEN** the operator clears an override with `boss queue set <change> --apply none` for a pending change
- **THEN** the apply override is removed and the role falls back to the project default
- **AND** an already running change keeps its snapshotted runner until archive or a new change

### Requirement: Runner override precedence and snapshot

Effective role resolution SHALL use precedence explicit CLI `--runner` > active change queue override > project `[roles]` default. When a change starts, the runtime SHALL snapshot its overrides into project state and use that snapshot for later phases and resumes even if the queue entry changes.

#### Scenario: Queue override beats project default

- **WHEN** `boss.toml` sets `roles.apply = "opencode"` and the active queue entry sets `apply=claude-core`
- **THEN** the apply phase uses the `claude-core` runner

#### Scenario: Explicit CLI runner beats queue override

- **WHEN** the operator starts a run with explicit `--runner opencode` while the queue entry sets `apply=claude-core`
- **THEN** apply uses `opencode` for that invocation

#### Scenario: Running change keeps snapshot

- **WHEN** the queue entry is edited or removed after the change has started
- **THEN** subsequent phases and resumes use the runner overrides snapshotted in state at change start

### Requirement: Runner override validation and visibility

The runtime SHALL validate every role override runner name against `[runners]` before starting work and SHALL report the effective runner per role in journal, `boss status` and `boss run --json`. An unknown runner SHALL fail with a named configuration error without starting a worker.

#### Scenario: Unknown override runner fails early

- **WHEN** a queue entry names `apply=missing-runner`
- **THEN** the runtime fails with `unknown_runner` naming `missing-runner` and starts no branch, tab or worker for that change

#### Scenario: Status shows effective runners

- **WHEN** a change runs with plan, apply or review overrides
- **THEN** status and run JSON show the effective runner for each role and the journal records the runner chosen at each phase start
