# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `f354e0f3daaa821e152f0aaa11389cf1f8a3e021` (the round-7 fix commit for `boss-autonomous-loop`) against base `cc58c27`, including the full committed change (`57866b7..f354e0f`), the round-1 to round-7 reviews, proposal, design, all spec deltas and main specs, `tasks.md`, `tests/run.sh`, `boss/SKILL.md`, README, CHANGELOG, installer/wrappers, and the runtime shell/Python modules. There is no repository-local `AGENTS.md`; I read `/home/ps/.config/opencode/AGENTS.md` (its commit-time `osv-scanner` rule does not apply to this read-only review). I made no code edits or commits; probes ran in temporary directories and were removed; the working tree was clean before writing these review files.

## Findings

None.

## Round-7 finding verification

- **13.1 (P3) worker tab cleanup:** fixed. `close_worker_tabs` (`runtime/bin/boss-lib.sh:1103-1118`) now flattens every object value in `.workers` (`.tab_id`), plus the existing `.worker`, `.active.worker`, `.review_worker` and `.plan_worker` fallbacks, filters to non-empty string ids, deduplicates with `unique` and closes each tab once. It still runs after `archive_change_and_merge` succeeds and before the archive state reset (`runtime/bin/boss-run.sh:570` vs `574-592`), so the active change's apply tab is present in `.workers.apply` when queried and is closed exactly once; the leaked apply tab and double-closed review tab from round 7 no longer occur. The new loop assertions (`tests/run.sh:981-985`) check 3 `tab create` lines, exactly one close for `tab-plan-loop-change`, `tab-loop-change` and `tab-review-loop-change`, and 3 total closes. The old code passed only the total-close count and fails both the apply-tab and review-tab exact-count checks (0 and 2 instead of 1 each), so the fixture is non-vacuous.
- **13.2 (P3) `BOSS_TEST_TIMEOUT_S` validation:** fixed. `config_test_timeout` (`runtime/bin/boss-lib.sh:420-431`) now applies the same digit-only/positive-integer rule to the environment override as to `tests.timeout_s` and rejects malformed values with `invalid_test_timeout` and "BOSS_TEST_TIMEOUT_S must be a positive integer number of seconds" before the value reaches `jq --argjson` (`runtime/bin/boss-lib.sh:1627,1640-1650`). Valid `7` returns `pass` with `timeout_s: 7`; `abc`, `0`, `-5` and `1.5` exit 1 with the `invalid_test_timeout` token and the env-var name (`tests/run.sh:1034-1045`). The old code would return a jq failure/empty output for `abc`, accepted `0`/`1.5`, and failed the token/exit assertions.

## Assertion audit (new/changed tests)

| New/changed checks | What can fail them | Remaining gaps |
| --- | --- | --- |
| Loop tab lifecycle (`tests/run.sh:981-985`): 3 creates, per-tab closes each 1, total 3 | Any leak of the apply tab, double close of the review tab, missing plan close, or extra create/close fails an exact count; the pre-fix code fails the apply/review checks | Does not assert tab-close ordering or that a review-disabled run closes its plan/apply tabs, though the same `.workers` loop covers both |
| `BOSS_TEST_TIMEOUT_S` fixtures (`tests/run.sh:1034-1045`): valid `7` result/timeout; `abc`, `0`, `-5`, `1.5` reject with token/message | A non-positive or non-integer override that reaches jq/timeout either exits 0/another code or lacks `invalid_test_timeout`; pre-fix code fails the bad-override rc/token checks (and accepts `0`/`1.5`) | Does not assert the error is clean JSON on stderr without stdout noise, nor the `boss run` path with a malformed override (that path reports `test_gate_failed` after the same validation); leading-zero digits are not fixtured |

## Validation notes

- `./tests/run.sh`: **500 passed, 0 failed** (openspec CLI present, so the real archive dry-run block ran and the final archived spec set assertion was evaluated).
- `openspec validate --all --strict`: **14 passed, 0 failed** (1 pre-existing INFO on active `runner-model-selection` acp-runner MODIFIED targeting a missing requirement).
- `bash -n runtime/bin/* install.sh scripts/*.sh tests/run.sh`: clean; `python3 -m py_compile runtime/lib/*.py`: clean (`__pycache__` removed); `shellcheck -S warning runtime/bin/* install.sh tests/run.sh`: clean; `scripts/runtime-manifest.sh --verify`: 11 files match; `scripts/gen-commands.sh --check`: current; `git diff --check 57866b7..HEAD`: clean.
- Probes were run in temporary directories and removed; the repository working tree was clean before writing these files.

## Minor observations (not findings)

- Long-standing accepted gaps remain from earlier rounds: `README.md:1` is still titled `# vision-skill`; `boss doctor --fix` is parsed and ignored (`runtime/bin/boss-doctor.sh:21`); `README.md` documents a runner `commit` policy that no runtime code reads; `boss run --json` accepts and ignores `--json` (always emits JSON); `ensure_project_ignores` appends without ensuring a trailing newline; malformed non-object `models` shapes can still bypass validation because the jq program ends with `2>/dev/null || true` (`runtime/bin/boss-lib.sh:390-405`); `suite_lock_state_json` checks doctor's project-agnostic suite lock state rather than the project's `[tests] suite_lock`; `boss queue next` selects an active item before pending (`runtime/lib/boss_state.py:132-139`); `review_worker_turn` overwrites `.last_review` after `verify_worker_model` without `effort_status` (`runtime/bin/boss-review.sh:98-122`); `review_read_verdict` accepts a candidate JSON with a missing/empty `reviewed_sha` (`runtime/bin/boss-review.sh:29-52`).
- `BOSS_TEST_TIMEOUT_S` values with leading zeros and an 8/9 digit (for example `08`) are rejected by bash's integer test while `07` is accepted and normalized to `7` by jq; this is an environment-override edge case, not a contract regression (the TOML schema already rejects non-positive/non-integer `timeout_s`).
- Active changes `artifact-writing-rules`, `plan-model-triangle`, `runner-model-selection` and `test-timeout-budget` keep deltas targeting retired capabilities; their pre-existing validate INFO notes remain after this change archives.
