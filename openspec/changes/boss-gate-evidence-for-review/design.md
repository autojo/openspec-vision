# Design

## Context

See `proposal.md` for motivation. Today the runtime stores each test gate
result in `.boss/state.json` as `last_test` (and `active.last_test`) with
`result`, `ok`, `command`, `root`, `log`, `timeout_s`, `exit_code`, `count`,
`executed`, `passed`, `failed` and `lock`. After a green gate the commit phase
creates the change commit, and the review phase composes the prompt through
`review_prompt_for` in `runtime/bin/boss-lib.sh` with only change/SHA/file
paths. The prompt says nothing about tests, so reviewers follow project
`AGENTS.md` and rerun the full suite.

The apply, test-fix and review-fix prompts already carry
`acceptance_suite_instruction`, which tells workers the runtime owns the
acceptance gate and they may run focused diagnostics. The review prompt is the
missing piece, together with binding the stored gate result to the exact commit
under review.

## Goals / Non-Goals

**Goals:**

- Carry verified gate evidence from the test gate through commit to the review
  prompt, bound to the reviewed SHA.
- Make the review prompt's prohibition on rerunning the full configured suite
  explicit and resistant to conflicting project instructions.
- Keep the reviewer's independent value: diff/spec review, evidence plausibility,
  targeted diagnostics, mutations and non-suite gates such as typecheck, lint
  and build.
- No `boss.toml` schema change; one configured acceptance command remains.

**Non-Goals:**

- Moving typecheck, lint or build into the runtime gate.
- Adding multiple named gates or per-change gate configuration.
- Runtime-side rejection of a clean review verdict produced without evidence
  (the prompt instructs a finding; manual review of older commits stays
  possible).
- Editing consumer-project `AGENTS.md` files as part of this repository's
  change; those are follow-up edits in the consumer repositories.

## Decisions

### Bind gate evidence with `tested_sha` at commit time

When the commit phase creates the commit from the passing gate result, add
`tested_sha = <new commit sha>` and `tested_at` to the stored `last_test` object
(and its `active.last_test` mirror) without changing the existing gate fields.
The gate result otherwise stays the shape produced by `test_gate_execute`.

Alternative considered: record the worktree tree hash before the gate and compare
it to the commit tree. That is stricter but adds another state field and git
plumbing for no practical benefit here: the runtime commits immediately after
the green gate without running another writer. Stamping the tested result with
the resulting commit SHA makes the binding explicit and easy to assert.

### Read evidence through one helper and pass it into the review prompt

Add a small helper in `runtime/bin/boss-lib.sh`, for example
`review_gate_evidence_for <project> <sha>`, that emits either the compact
evidence object or nothing. It returns evidence only when `last_test.result` is
`pass`, `last_test.tested_sha` equals the review SHA, and the recorded change
matches when present. `review_worker_turn` passes that evidence into
`review_prompt_for`.

`review_prompt_for` keeps its existing opening line
`Independently review the committed OpenSpec change ...` so existing worker
stubs and expectations continue to match. It then prints either:

- the verified evidence: result, executed test count, configured command and
  log path, plus the instruction that the runtime owns the full configured
  suite and it must not be rerun; or
- a statement that no verified passing gate evidence exists for this SHA and
  that the reviewer must report that as a finding instead of running the full
  suite.

Both variants include the same reviewer scope: do not edit code, do not rerun
the full configured suite even if project `AGENTS.md` or task lists ask for it;
read the committed diff, proposal/spec/design/tasks, tests and gate log; run
only targeted diagnostics or mutations for the changed area; typecheck, lint
and build remain allowed because the runtime gate does not run them.

Alternative considered: only change `README.md`/`SKILL.md` and project docs.
That leaves the runtime prompt silent and lets every new project's `AGENTS.md`
reintroduce the repeated suite. Injecting the runtime-owned evidence into the
prompt is the only place that controls all review starts.

Alternative considered: add a `[review] rerun_tests = false` switch to
`boss.toml`. Unnecessary: the runtime gate is already mandatory for every
change, so repeating it can never add authoritative information for the same
SHA. Keeping the config surface unchanged avoids validation, doctor and spec
churn.

### Prompt-level reviewer rule, not a new runtime gate

The runtime does not parse the reviewer's transcript to verify that it avoided
the suite, and does not fail a review merely because gate evidence was absent.
The requirement is expressed in the prompt and skill so the reviewer behaves
correctly; existing stubs and manual `boss review` flows keep working. A
reviewer that finds no matching evidence reports a finding, which the normal
review loop sends back to the apply worker.

## Risks / Trade-offs

- **[Reviewer ignores the prompt and follows a conflicting project `AGENTS.md`]**
  → The review prompt explicitly states that the runtime boundary overrides
  project text, the boss skill repeats the rule, and consumer projects such as
  Komcierge should align their `AGENTS.md`/task templates as a follow-up.
- **[Stale gate result from an earlier commit is shown as verified]**
  → Evidence is emitted only when `tested_sha` matches the reviewed SHA; a
  missing or mismatched binding produces the explicit "no verified gate
  evidence" prompt variant.
- **[Review loses an independent execution check]** → The runtime gate still
  executes the full suite once per tested commit with a positive count; the
  reviewer still runs targeted tests, mutations and the non-suite gates, and
  inspects the gate log. This replaces duplicate execution with diff/spec
  review and plausibility checking.
- **[Crash or resume between test and commit]**
  → The stamp is applied in the commit phase after the commit exists; a resumed
  commit reuses the stored passing result and stamps the same way. If a manual
  review runs on a commit without a stamp, the prompt correctly requests a
  finding rather than falsely claiming a verified pass.

## Migration Plan

No persisted format migration is needed; `tested_sha` is an optional field on
`last_test`. Existing projects keep their `boss.toml`, and a review started
before the next gate/commit simply receives the no-evidence prompt variant.
Update `boss/SKILL.md`, `README.md`, `CHANGELOG.md`, `BOSS_VERSION` and
`runtime/MANIFEST.sha256` together with the runtime and tests.
