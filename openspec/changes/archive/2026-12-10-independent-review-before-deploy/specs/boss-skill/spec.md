# Spec Delta

## ADDED Requirements

### Requirement: Independent review before deploy

After the Explorer's review passes and the change's work is committed, and
before the change is finished or anything is deployed to dev or production, the
shared RUN procedure SHALL run one independent review on a model of another
vendor than the applying model. It SHALL run as a subagent and SHALL judge the
committed diff, arithmetic, spec coverage, user-visible wording and whether each
test could fail.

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

### Requirement: A finding goes to the existing apply

A finding from the independent review SHALL be written into the change's
`tasks.md` and fixed by the applying agent through `boss retrigger`. The
Explorer SHALL NOT fix it by hand, and SHALL NOT start a fresh dispatch for it.

#### Scenario: Finding fixed by the applying agent

- **WHEN** the independent review reports a finding
- **THEN** the Explorer writes it into `tasks.md` and retriggers the same apply
  session

#### Scenario: No hand fix and no fresh dispatch

- **WHEN** a finding needs a code change
- **THEN** neither the Explorer nor a newly dispatched agent makes it

### Requirement: The same reviewer re-reviews until clean

The independent reviewer's session SHALL stay open and SHALL be asked again
after the fix, so it sees its own earlier findings. The change SHALL NOT be
finished or deployed until that session reports nothing left.

#### Scenario: Re-review in the same session

- **WHEN** the apply agent has fixed a finding
- **THEN** the same reviewer session reviews the new commit and its own earlier
  findings

#### Scenario: Deploy waits for a clean review

- **WHEN** the reviewer still reports a finding
- **THEN** `boss finish` and the deploy wait for another fix and re-review

### Requirement: The other model is named in the reply

Whenever the independent review uses a model of another vendor, in particular
an OpenAI model, the Explorer SHALL report it to the operator in the reply -
which model, what for, and what it found - and not only in the review file.

#### Scenario: Model reported

- **WHEN** a review on `openai/gpt-6.2-sol` or another outside-vendor model has
  run
- **THEN** the Explorer's reply names the model, its purpose and its findings

#### Scenario: Same vendor is not independent

- **WHEN** no `second_review` runner of another vendor exists
- **THEN** the Explorer reports the gap and does not call the review independent
