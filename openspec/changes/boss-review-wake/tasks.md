# Tasks

## 1. Review waiter

- [ ] 1.1 Add the review sidecar and one-shot waiter: dispatcher fields, role
      `review`, reviewed SHA, report paths, round; verify one wake with verdict
      and file and no second wake for the same round
- [ ] 1.2 Add `wake: "armed"|"none"` and the warning line to the review start
      result; verify both outcomes in tests
- [ ] 1.3 Update the review prompt to name the verdict/file callback; verify the
      prompt and the handler agree

## 2. Reuse and vendor

- [ ] 2.1 Make reuse read the live agent state and skip `send_prompt` while
      `working`; verify a double call sends one prompt and the next round after
      idle prompts the same session
- [ ] 2.2 Keep `vendor_for_model` strict and document
      `vendor = "deepseek"` for the review model; verify the documented snippet
      parses and the missing-vendor gap is reported
- [ ] 2.3 Add the `review-deepseek-tab` example with `[roles.review]` and
      `vendor = "deepseek"` to README and the skill; verify the exact keys, the
      same-vendor gap note and that no live `boss.toml` is edited


## 3. Skill and tests

- [ ] 3.1 Replace the "review start arms no waiter" wording in the shared block
      (S3/S4) and synchronise both skills; verify the drift test and the new
      wording
- [ ] 3.2 Add tests for the review wake, idempotent reuse and vendor map; run
      `./tests/run.sh` and `openspec validate --all --strict`; verify all green
