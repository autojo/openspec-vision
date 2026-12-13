# Spec Delta

## ADDED Requirements

### Requirement: Cheap Explorer plans and reviews in tabs

The boss skill SHALL state that the Explorer runs on the configured cheap boss
runner and that planning and the independent review run in their own Herdr
tabs, never in the Explorer's seat. A larger change SHALL be planned with
`boss plan start`, whose prompt begins with the engine's explore command.

#### Scenario: Boss runs on the cheap runner

- **WHEN** the operator starts the Explorer
- **THEN** the skill names the cheap boss runner and does not pin a plan or
  review model on the Explorer session

#### Scenario: Planning is not done in the Explorer seat

- **WHEN** a larger change needs exploration
- **THEN** the Explorer starts `boss plan start` instead of thinking through the
  design questions itself

#### Scenario: Review is not done in the Explorer seat

- **WHEN** the independent review runs
- **THEN** it runs in its own tab and the Explorer only reads its report

## MODIFIED Requirements

### Requirement: Independent review before deploy

After the Explorer's review passes and the change's work is committed, and
before the change is finished or anything is deployed to dev or production, the
shared RUN procedure SHALL run one independent review on a model of another
vendor than the applying model. It SHALL run in its own Herdr tab and SHALL
judge the committed diff, arithmetic, spec coverage, user-visible wording and
whether each test could fail.

#### Scenario: Review runs after the commit and before finish

- **WHEN** the Explorer's review passes and the reviewed work is committed
- **THEN** the independent review runs before `boss finish` and before any
  deploy to dev or production

#### Scenario: Reviewer reads the change and never writes code

- **WHEN** the independent review runs
- **THEN** it reads the committed diff, the change's proposal, specs, design and
  tasks, the tests and the project's `AGENTS.md`, and it never edits code and
  never commits

#### Scenario: Review file

- **WHEN** the independent review has finished
- **THEN** it has written `reviews/<sha>-independent.md`, beginning with
  `# Independent review by <model> - not a verdict`

#### Scenario: Review file survives finish

- **WHEN** the review file exists and `boss finish` removes the worktree
- **THEN** the Explorer has committed the file on the apply branch with the fix
  or in its own `docs(review)` commit, so the cleanup does not discard it

#### Scenario: Review runs in its own tab

- **WHEN** the independent review starts
- **THEN** it runs as an agent in its own Herdr tab, not as a subagent and not
  in the Explorer's session
