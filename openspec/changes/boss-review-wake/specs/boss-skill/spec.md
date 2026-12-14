# Spec Delta

## ADDED Requirements

### Requirement: The shared procedure describes the review wake

The shared run procedure SHALL state that `boss review start` arms a one-shot
wake, SHALL instruct the Explorer to call it once per round, and SHALL direct the
Explorer to read `reviews/<sha>-independent.md` after the wake. It SHALL keep
that plan start arms no waiter.

#### Scenario: Review start once per round

- **WHEN** the Explorer starts an independent review
- **THEN** the procedure says to call `boss review start` once and wait for its
  wake instead of calling it again while the reviewer is working

#### Scenario: Review wake names the file

- **WHEN** the review wake arrives
- **THEN** the procedure says to read the verdict and the review file before
  deciding on a fix or finish
