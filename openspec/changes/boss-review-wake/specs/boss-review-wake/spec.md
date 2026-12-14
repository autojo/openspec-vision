# Spec Delta

## Purpose

Defines the independent review tab's one-shot wake, idempotent reuse while the
reviewer is working, and the explicit model-vendor lookup for independence.

## ADDED Requirements

### Requirement: Review start arms a one-shot wake

`boss review start` SHALL arm a one-shot waiter for the review round with the
dispatcher identity, reviewed SHA, report paths and role `review`, and SHALL
wake the Explorer once when the review settles with the verdict and review file.

#### Scenario: Review finished wakes once

- **WHEN** the review tab writes the verdict file and settles
- **THEN** the Explorer receives one wake naming the verdict and the review file

#### Scenario: Wake status is reported

- **WHEN** the review start returns
- **THEN** its JSON reports `wake: "armed"` when the waiter is running, or
  `wake: "none"` with a warning when no waiter could be armed

#### Scenario: No second wake for the same round

- **WHEN** the reviewer settles again without a new round
- **THEN** the waiter exits after its single wake

### Requirement: Reuse is idempotent while the reviewer is working

A second `boss review start` while the reviewer is `working` SHALL return
`status: "reused"` and SHALL NOT send the prompt again. A start after the
reviewer settles SHALL prompt the same session for the next round.

#### Scenario: Double call while working

- **WHEN** `boss review start` is called twice within seconds
- **THEN** the second call sends no prompt and keeps the existing waiter

#### Scenario: Next round after idle

- **WHEN** the review settled and the apply has a fix
- **THEN** `boss review start` prompts the same session for the new SHA

### Requirement: Review vendor needs an explicit model map

The review independence check SHALL use the explicit `[models.X].vendor` map;
a missing vendor SHALL be reported as `unknown_vendor`, never inferred from the
provider or model prefix.

#### Scenario: DeepSeek vendor is configured

- **WHEN** the review runner uses `deepseek/deepseek-flash` and
  `[models."deepseek/deepseek-flash"].vendor = "deepseek"`
- **THEN** the vendor lookup names DeepSeek, and against the DeepSeek apply it
  reports the same-vendor gap rather than independent

#### Scenario: Missing vendor is a gap

- **WHEN** the model has no `vendor` entry
- **THEN** the result reports `unknown_vendor` instead of calling the review
  independent

### Requirement: The DeepSeek review runner is documented

The repository documentation SHALL give a native DeepSeek review tab runner
with its `[roles.review]` entry and `vendor = "deepseek"`, without editing the
operator's `boss.toml`.

#### Scenario: Review example is documented

- **WHEN** the operator reads the review configuration section
- **THEN** it names `review-deepseek-tab` with `kind = "opencode"`,
  `model = "deepseek/deepseek-flash"`, `variant = "max"` and
  `vendor = "deepseek"`
