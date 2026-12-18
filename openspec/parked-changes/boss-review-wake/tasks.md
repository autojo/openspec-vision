# Tasks

## 1. Review waiter

- [x] 1.1 Add the review sidecar and one-shot waiter: dispatcher fields, role
      `review`, reviewed SHA, report paths, round; verify one wake with verdict
      and file and no second wake for the same round
- [x] 1.2 Add `wake: "armed"|"none"` and the warning line to the review start
      result; verify both outcomes in tests
- [x] 1.3 Update the review prompt to name the verdict/file callback; verify the
      prompt and the handler agree

## 2. Reuse and vendor

- [x] 2.1 Make reuse read the live agent state and skip `send_prompt` while
      `working`; verify a double call sends one prompt and the next round after
      idle prompts the same session
- [x] 2.2 Keep `vendor_for_model` strict and document
      `vendor = "deepseek"` for the review model; verify the documented snippet
      parses and the missing-vendor gap is reported
- [x] 2.3 Add the `review-deepseek-tab` example with `[roles.review]` and
      `vendor = "deepseek"` to README and the skill; verify the exact keys, the
      same-vendor gap note and that no live `boss.toml` is edited


## 3. Skill and tests

- [x] 3.1 Replace the "review start arms no waiter" wording in the shared block
      (S3/S4) and synchronise both skills; verify the drift test and the new
      wording
- [x] 3.2 Add tests for the review wake, idempotent reuse and vendor map; run
      `./tests/run.sh` and `openspec validate --all --strict`; verify all green

## 4. Review findings (P2 only)

- [x] 4.1 P2: a same-SHA next round can take the previous round's verdict file.
      Record a round-start baseline (mtime/existence or round token) and only
      use the fast path for a file newer than it; add a two-round same-SHA test
- [x] 4.2 P2: waiter arming and the one-wake guard are check-then-act. Serialize
      the waiter claim under the sidecar lock, recheck the round before writing
      waiter_pid, reserve wake_round atomically before delivering, and add
      concurrent-start and stale-round-waiter tests

## Accepted gaps (P3)

- A wake-failure fallback notification calls a review wake an apply.
- The review readiness poll can report wake none while the waiter is starting.
- Some next-round/no-live-edit tests do not fail for the exact behaviours.
- The add-to-your-boss.toml review snippet duplicates tables from the reference
  example above it.
