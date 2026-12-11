# Tasks

## 1. Shared rule

- [x] 1.1 Add the provider-triangle rule to the shared run block in
      `vision/SKILL.md`: plan on `openai/gpt-6.2-sol#xhigh`, apply on DeepSeek,
      review on `claude-agent/claude-opus-5#xhigh`; a same-vendor plan/review is
      a gap. Verifizieren: the block contains the three roles and the gap
      sentence, and the drift test passes after syncing `boss/SKILL.md` with
      the awk command.
- [x] 1.2 Name the plan role and its model in the P5 `## Runner Policy`
      guidance, without duplicating the whole run rule. Verifizieren: the
      section names `plan` and `openai/gpt-6.2-sol#xhigh`.
- [x] 1.3 Re-synchronise `boss/SKILL.md` with the drift test's awk command.
      Verifizieren: `diff` of the extracted blocks is empty and the marker
      counts stay one each.

## 2. Configuration snippet

- [x] 2.1 Document the exact snippet in `README.md`: `[jobs.plan]` with
      `selector = "openai/gpt-6.2-sol#xhigh"` and `agent = "boss-plan"`,
      `[runners.plan-gpt]` at `effort = "xhigh"`, and
      `[model_roles] plan = "plan-gpt"`. Verifizieren: the README contains the
      three keys and the exact selector.
- [x] 2.2 Document the same snippet in the boss/vision skill text and state
      that the repository ships no `boss.toml` template, so the operator applies
      it. Verifizieren: the text contains the snippet keys and the no-template
      sentence.
- [x] 2.3 Add a regression check to `tests/run.sh` that pins the snippet in
      README and both skill copies, and the shared triangle sentence.
      Verifizieren: the check passes on the real files and fails when the
      selector string is removed from a temporary copy.

## 3. Gates

- [x] 3.1 Run `./tests/run.sh` and `./install.sh` against a temporary HOME;
      verify the installed skills contain the new text and no real HOME file
      changes. Verifizieren: suite green, installer test green, temporary
      install contains the rule.
- [x] 3.2 Run `openspec validate plan-model-triangle --strict` and
      `openspec validate --all --strict`. Verifizieren: both exit zero.

## Workflow follow-up

- Archive this change after the review and the suite are green.
