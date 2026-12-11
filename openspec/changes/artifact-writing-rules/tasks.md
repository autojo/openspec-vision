# Tasks

## 1. Shared artifact rules

- [x] 1.1 Add the "Writing the artifacts" section to the shared block in
      `vision/SKILL.md` with exactly five rules and one rationale sentence per
      rule from the findings. Verifizieren: the block contains the five rule
      headings and their reasons, and no other copy exists.
- [x] 1.2 Re-synchronise `boss/SKILL.md` with the drift test's awk command.
      Verifizieren: the extracted blocks are byte-identical and have one
      begin/end marker each.

## 2. Review questions

- [x] 2.1 Add the three review questions to the independent-review task in the
      shared block: follow every link/button to its target, name the older
      deltas that must be superseded, and name the mutation per new assertion.
      Verifizieren: the block names all three questions.
- [x] 2.2 Re-synchronise `boss/SKILL.md` again. Verifizieren: drift test green.

## 3. Documentation

- [x] 3.1 Add a README section with the five rules and the three questions.
      Verifizieren: the README contains each rule heading and each question.

## 4. Tests with mutations

- [x] 4.1 Add a contract check to `tests/run.sh` for each rule and question in
      both skill copies and the README. Verifizieren: the check passes on the
      real files.
- [x] 4.2 Add one mutation per rule and question: copy `vision/SKILL.md`, remove
      the paragraph or bullet that carries the unique phrase, and run the same
      assertion against the copy. Verifizieren: each mutation makes exactly its
      assertion fail; the suite reports the mutation as passed.
- [x] 4.3 Extend the temporary-HOME installer test to assert both installed
      skills contain the new rules and questions. Verifizieren: the installer
      test passes and no real HOME file is written.

## 5. Gates

- [x] 5.1 Run `./tests/run.sh` and `./install.sh` against a temporary HOME.
      Verifizieren: suite green, installer test green, installed skills contain
      the text.
- [x] 5.2 Run `openspec validate artifact-writing-rules --strict` and
      `openspec validate --all --strict`. Verifizieren: both exit zero.

## Workflow follow-up

- Archive this change after the review and the suite are green.
