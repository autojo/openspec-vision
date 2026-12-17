# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `42911c3adeb8c0502e07419f9c175de5f8630c2b` (the completed change `codex-native-runner`) against base `91fae32`, including the round-1 fix commit. I read the proposal, design, both spec deltas, tasks, the full committed diff, `tests/run.sh`, README, CHANGELOG, `install.sh`, the shared RUN blocks, and the runtime files. There is no repository-local `AGENTS.md`; I read `/home/ps/.config/opencode/AGENTS.md` (its pre-commit `osv-scanner` rule is a commit-time requirement and not applicable to this read-only review). I made no code edits or commits and removed my own temporary probe artifacts.

## Findings

None.

All five findings from the round-1 DeepSeek review are fixed in the committed code:

1. **Attached short sandbox/approval values (was P2).** `runtime/bin/boss-lib.sh:1734-1745` now recognises `-s<mode>` / `-a<policy>` (plus the existing exact, `=` and long forms) in `codex_args_have_bypass_control`; builder tests at `tests/run.sh:12244-12253` prove `-sread-only` and `-anever` are kept without appending `--dangerously-bypass-approvals-and-sandbox`.
2. **Attached short duplicate flags (was P3).** `runtime/bin/boss:251-287` now refuses `-m<model>`, `-c<key=value>` (including attached `model_reasoning_effort`) and `-p<profile>` in `resolve_runner`; config fixtures at `tests/run.sh:12213-12223` fail with `invalid_runner_model` before any tab.
3. **Codex record adapter hardening (was P3).** `runtime/lib/boss_model.py:355-387` binds by exact rollout stem/suffix or verified metadata ids (`codex_file_ids`), not a basename substring; `runtime/lib/boss_model.py:480-489` treats a missing/unparseable SQLite timestamp as not matching `since`. Regression tests at `tests/run.sh:12384-12404` and `12443-12455` are non-vacuous: the old code would return `confirmed` for both fixtures.
4. **Doctor bypass wording (was P3).** `runtime/bin/boss-doctor.sh:683-692` distinguishes an explicit `--dangerously-bypass-approvals-and-sandbox` from explicit sandbox/approval flags; tests at `tests/run.sh:12543-12553` assert the explicit-bypass wording and that it is no longer called "overrides Codex bypass mode".
5. **Documentation drift (was P3).** `README.md:1814` names the Codex JSONL rollout and thread-state adapters, and `runtime/lib/boss_model.py:10-17` documents `[--codex-dir <dir>]` and `BOSS_CODEX_SESSIONS_DIR`; checks at `tests/run.sh:12571-12577` enforce both.

## Assertion audit

| New/changed checks | What can fail them; remaining gaps |
| --- | --- |
| Duplicate fixtures (`tests/run.sh:12180-12223`) | Separated, equals and attached short forms are each exercised and must fail with `invalid_runner_model` with no tab created. A broken matcher would let dispatch start and fail both assertions. Only one attached form per flag is tested; `-m=`, `-c=`, `-p=` attached-equals are handled by the matcher but not separately fixtured. |
| Shared builder (`12225-12263`) | Exact argv proves model/effort/profile mapping, role-tab equality, explicit sandbox/short/approval/approve-for-me precedence and no duplicate bypass. Attached short forms are exact-output checked before their negative check, so they cannot pass on empty output. The `--ask-for-approval` / `--approve-for-me` negative checks alone would pass on empty output, but the shared builder has separate non-empty exact assertions. |
| Apply/session/plan/review starts (`12264-12305`, `12480-12505`) | `--kind codex` plus mapped flags are asserted in the fake Herdr start logs; plan/review prompts contain explore and propose in order. The plan test checks containment of `$openspec-explore codex plan`, not that the prompt *begins* with it (the code prints it first); this predates the fix round. |
| Provider/vendor/quota/metered (`12300-12335`) | Provider and vendor rejections, quota dispatch, `model_confirmation_late` with no tab, pinning and `model list` are asserted against real CLI output. |
| Record adapter (`12337-12455`) | Confirmed/mismatch/effort/model/tokens 15=10+5, newest fallback, missing session, empty/unknown store, SQLite confirmed/source, missing-timestamp unverifiable, basename-substring negative and metadata-id positive are exercised. The suffix-only positive path is not isolated: every positive fixture also has matching metadata, so a regression in suffix matching alone would not fail a test. |
| Quota waiter (`12457-12477`) | Real waiter run with 5s deadline and 1s confirm timeout; asserts `unverifiable`, `confirmed: null` and no `esc` interrupt. Only reachable if the native-confirm path actually ran. |
| Policy/doctor/docs (`12479-12585`) | Policy unavailable/off, doctor CLI present/missing, integration current/stale/unknown, bypass warn/ok, explicit sandbox vs explicit bypass wording, text output and untouched `~/.codex/config.toml` sentinel are asserted. README table/skill checks are supplemented by the existing byte-identical shared-block drift test. |

## Validation notes

- `bash -n` on the changed shell files (`runtime/bin/boss`, `boss-lib.sh`, `boss-doctor.sh`, `install.sh`) and `python3 -m py_compile runtime/lib/boss_model.py`: clean.
- `shellcheck -S warning` on those shell files: clean.
- `git diff --check 91fae32..HEAD`: clean.
- `./scripts/runtime-manifest.sh --verify`: 16 files match; `openspec validate --all --strict`: 25 passed, 0 failed (one pre-existing informational archive note for `acp-runner`).
- Shared `<!-- shared:run:begin -->` block is byte-identical between `vision/SKILL.md` and `boss/SKILL.md` (70733 bytes each).
- The new codex test block (`tests/run.sh:12138-12610`) was extracted with the shared setup/helpers and run in isolation against the committed tree: **136 passed, 0 failed**.
- Read-only probes against the real Codex CLI 0.178 and `~/.codex` data: `codex -sread-only`, `codex -anever`, `codex -mgpt-6.3-astra`, `codex -cmodel_reasoning_effort=low`, `codex -pwork`, combined mapped flags and `--config model_reasoning_effort=high --version` all parse (exit 0); the adapter confirms the real latest rollout and SQLite thread with `--since`, and the Herdr codex hook (installed into a temporary HOME only) reports Codex's `session_id`, matching the rollout UUID suffix used by the adapter.
- A temporary-HOME probe of `herdr integration install codex` confirmed the hook and `hooks.json`/`config.toml` setup; no real `~/.codex` file was modified by this review.

## Minor observations (not findings)

- `tests/run.sh:7837` checks `$openspec-explore codex plan` by containment rather than prefix; a prompt regression that prepended text would pass. The implementation is correct (`runtime/bin/boss-lib.sh:2230`).
- `CHANGELOG.md:13` says "Duplicate model, effort, reasoning or profile flags"; "reasoning" here refers to `model_reasoning_effort` and is understandable but slightly imprecise.
- Both skill frontmatter versions remain `1.10.0` while runtime/CHANGELOG are `1.13.0`; this drift predates the change and was already noted in round 1.
- `runtime/lib/boss_model.py:39` still imports `sqlite3` unconditionally (pre-existing round-1 observation); a Python without `_sqlite3` would degrade all adapters to `unverifiable`.
