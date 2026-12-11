# Design

## Context

See `proposal.md` - Why. The five nutrition-planner changes produced about 33
findings; roughly a third were artifact gaps, a third missing tests and a third
real implementation errors. The existing shared run block already carries the
evidence rules for review; it has no rules for writing the artifacts in the
first place and no instruction to follow a link or to name a superseded delta.

`vision/SKILL.md` is the authored copy; `boss/SKILL.md` is regenerated from it
by the drift test's awk command. Both installed skill copies are tested by the
suite and by a temporary-HOME install.

## Goals / Non-Goals

**Goals:**

- Five short rules, each with one sentence tied to an observed failure, in the
  shared block.
- Three review questions that would have caught the navigation and delta
  findings.
- Mutation checks that remove each rule/question from a temporary copy and show
  the corresponding assertion fails.
- One source of truth; both skill copies and README carry the text.

**Non-Goals:**

- A linter that parses arbitrary OpenSpec artifacts. The rules are a written
  contract enforced by review and by the skill tests, not a general validator.
- Changing the runtime or the OpenSpec schema.
- Replacing the existing evidence rules; these rules sit beside them.

## Decisions

### 1. Rules in the shared block, not in a separate document

The planner and the reviewer are the same session in different phases; a
separate document would drift. The shared block is already byte-identical in
both skills and guarded by the drift test, so the rules get that protection for
free.

*Alternative rejected:* a new checklist skill. It would add a load step and a
second copy to keep in sync.

### 2. Each rule names its failure sentence

A rule without a reason becomes boilerplate. Each of the five rules carries one
sentence from the findings: the impossible 90% GPX promise, the redirect loop,
the invisible navigation entry, the contradictory deltas, and the
presence-only/self-recomputing tests. The sentence makes the rule reviewable.

### 3. Review questions are questions, not checks

The three questions are written as questions the reviewer must answer in its
report: follow every link and button, name superseded deltas, and name the
mutation per new assertion. A question is harder to skip than a checkbox and
fits the existing independent-review task.

### 4. Mutation tests remove the paragraph, then run the same assertion

The suite cannot prove that a sentence is meaningful by grepping it. For each
rule and question the test copies `vision/SKILL.md`, removes the paragraph or
bullet that carries the unique phrase, and runs the same `grep -F` assertion
against the copy. The test passes only when the assertion fails on the mutated
copy.

*Alternative rejected:* a second hand-written "negative test" for each rule; it
would not be tied to the real text.

### 5. README carries the rules for the operator

The README is the entry point for a human setting up the skills. It gets a
short section with the five rules and the three questions, while the full
sentences live in the skill. The suite pins the README phrases.

## Risks / Trade-offs

- **The section becomes long** -> five short rules and one sentence each; the
  review questions are three bullets.
- **Mutation tests couple to exact phrases** -> the phrases are deliberate and
  checked in both skill copies; a wording change must update the test with the
  text, which is the intended review surface.
- **The rules are still prose** -> they are paired with the existing evidence
  rules and the review questions; the tests make their presence a gate.

## Migration Plan

Edit `vision/SKILL.md`, re-synchronise `boss/SKILL.md` with the drift command,
add the README section, then run the suite and a temporary-HOME install.

## Open Questions

None.
