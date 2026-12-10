# Spec Delta

## ADDED Requirements

### Requirement: Charter names the independent-review model

Phase P5 SHALL name the independent-review model in `## Runner Policy`: the
`second_review` role, on another vendor than the model that applies the change.
If no runner of another vendor exists, the charter SHALL record the gap and
SHALL NOT present the review as independent.

#### Scenario: Another vendor available

- **WHEN** the charter lists a `second_review` runner whose vendor differs from
  the applying model
- **THEN** `## Runner Policy` names that runner and its model, such as
  `openai/gpt-6.2-sol` against a DeepSeek apply

#### Scenario: No other vendor

- **WHEN** no runner of another allowed vendor exists
- **THEN** the charter records the gap and the run does not label the review
  independent

### Requirement: The shared run carries the review loop

The vision skill's shared RUN block SHALL carry the same independent-review
loop as the boss skill: after the Explorer's review and the commit, before
`boss finish` and any deploy, with the finding fixed by the applying agent, the
same reviewer session re-checking, the other model reported, and the review file
committed on the apply branch before the worktree is removed.

#### Scenario: Loop present in the shared block

- **WHEN** the vision skill's shared RUN block is read
- **THEN** it describes the independent review, who fixes a finding and that the
  reviewer session stays open until it reports nothing left
