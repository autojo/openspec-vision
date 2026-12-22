# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `320cd47cf8ab853ddfd9aa24b475e928985f110d` against parent `19a281d` (`chore(openspec): archive boss-claude-openspec-spelling`), reading the proposal, design, spec delta, tasks, README, CHANGELOG, `boss/SKILL.md`, the committed diff, the tests and `runtime/MANIFEST.sha256`. There is no repository-local `AGENTS.md`; I read `/home/ps/.config/opencode/AGENTS.md` (its pre-commit `osv-scanner` rule is commit-time and does not apply to this read-only review). I made no code or repository edits; probes ran in temporary files under `/tmp/opencode`, and the only files written are these two review files.

## Findings (most severe first)

### 1. P3 — `boss queue run` does not validate queued runner overrides before launching the supervisor and status tab
`runtime/bin/boss-status.sh:401` (`queue_start`), `:403-409`, `:459`.

`queue_start` calls `resolve_role_runner "$project" apply ""` with no change argument. When there is no active change, that resolves only the project default and never reads the next queued entry's `runners` object; when an active change exists, it validates only the active change. A queued `apply=missing-runner` entry therefore passes `boss queue run`: `start-queue` launches the supervisor, `queue-view` opens the Herdr status tab, and only the later supervisor child `boss run` fails with `unknown_runner` (with supervisor retries). That contradicts `design.md` Goals ("Validate unknown runners before any branch, tab or worker is created"), the README/CHANGELOG wording ("before creating a branch, tab or worker"), and the spec scenario that says the runtime fails early and starts no branch, tab or worker for that change. The tests only exercise `boss run --once`, not `boss queue run`.

### 2. P3 — `boss queue set` drops existing role overrides on one-cell table rows
`runtime/lib/boss_state.py:171-200` (specifically `:188-196`).

`rewrite_table_line` updates `cells[1]` and appends `role_suffix(runners)` only inside `if len(cells) >= 2`. `parse_line` accepts one-column table rows (`len(cells) >= 1`), for example `| single [apply=claude] |`. A probe with `queue-set ... single - review=codex` returned JSON with `runners: {apply: claude, review: codex}` but rewrote the line to `| single|`; `queue-list` then exposed no runners at all, losing both the existing apply override and the newly set review override. The spec requirement says `boss queue set` preserves existing overrides and renders the canonical suffix rather than dropping it. The tests cover only two/three-cell table rows.

### 3. P3 — Status updates can round-trip to the wrong status when a preserved description contains a status word
`runtime/lib/boss_state.py:132-139` and `:236-250`.

The change now preserves unrelated description text after the status, but `parse_line` scans the entire rest of the line and gives `done|archived|complete` precedence over `active`. Probe: `boss queue set note-change --status active` on

```markdown
- [ ] note-change — pending — operator note: done later [apply=claude-core]
```

writes

```markdown
- [ ] note-change — active — operator note: done later [apply=claude-core]
```

and `boss queue --json` then reports `status: done`; `queue_next_change` would skip that change. The new tests only use `operator note` with no status keywords, so this preservation/parse interaction is uncovered. The status parser/rewriter should make the status segment authoritative (or otherwise prevent description text from changing the parsed status).

### 4. P3 — `boss review --runner` journals the wrong source for an explicit CLI runner
`runtime/bin/boss-review.sh:136`, `:238-251`.

`cmd_review` accepts `--runner` and resolves it directly at `:238-239`, but `review_worker_turn` calls `runner_source_for "$project" review "$review_runner_name" "$change"` without the explicit flag. `runner_source_for` then compares the selected name to `role_runner_name_and_source`; an explicit `boss review start <change> --runner opencode` against a default review runner `codex` journals `source default`, and an explicit runner matching a queue override journals `source queue` instead of `source cli`. The spec says explicit CLI `--runner` wins and the journal records the chosen runner; the journal should report `cli` for an explicit review invocation.

### 5. P3 — Clear-override scenario conflicts with snapshot immutability for running changes
`openspec/changes/boss-queue-runner-overrides/specs/boss-autonomous-loop/spec.md:24-27`.

The `Clear an override` scenario says `boss queue set <change> --apply none` removes the apply override and the role falls back to the project default, without qualifying the change state. The design and implementation intentionally keep an active change's snapshot authoritative (`ensure_active_change_runners_snapshot`, `role_runner_name_and_source`), so clearing the queue override for a running change does not fall back to the project default; it only does so for a pending/not-started change (the test clears `cli-added`, which is pending). Scope this scenario/requirement to a pending change or state the active-snapshot exception explicitly so archiving does not leave a spec contradicting the snapshot requirement.

### 6. P3 — Task 2.6 is left unchecked and the executed test count/result is not reported in the change artifacts
`openspec/changes/boss-queue-runner-overrides/tasks.md:41-43`.

Task 2.6 still reads `- [ ] 2.6 Run the full suite synchronously through boss run-locked ... and report the executed test count and result`, and no executed count or result appears in `tasks.md`, `CHANGELOG.md` or the commit message. The actual gate did run before this commit: `.boss/journal.md` records `test gate for boss-queue-runner-overrides: pass (executed 1827)` at 09:15:31, and `/home/ps/.local/state/openspec-boss/logs/boss-queue-runner-overrides-test-XpDTR5oq` ends `1827 passed, 0 failed`. Check task 2.6 and add the Verification note (count and log path) to the change artifacts, as the archived spelling change did.

### 7. P3 — `boss queue set` writes unrecognized `--status` values verbatim into `queue.md`
`runtime/lib/boss_state.py:370-372`, `:386`, `:401`; `runtime/bin/boss-status.sh:435-440`.

The old `cmd_queue_set` normalized any status other than `done`/`active` to `pending`; the new `status_explicit` path passes the raw status into `rewrite_queue_line` and returns it in the result JSON. The usage documents `--status pending|done|active`, but neither `cmd_queue` nor `cmd_queue_set` validates the value. Probe: `queue-set ... foo bogus` wrote `- [ ] foo — bogus` and returned `{"change": "foo", "status": "bogus", "updated": true}`. Validate the status (usage error) or normalize unknown values to `pending`, and add a regression for invalid status.

## Other observations (non-blocking)

- `boss queue add <existing> --apply x` still returns `added: false` and ignores the role flags (`runtime/lib/boss_state.py:336-341`); only the CHANGELOG/README direct operators to `boss queue set` for updates, but the add behavior is not documented.
- `design.md`'s Visibility section lists effective-runner sources as `cli, queue-snapshot, default`, omitting the `queue` source that the implementation, README and tests use for un-snapshotted/next queued entries.
- Explicit CLI precedence is tested only through the direct helper (`role_runner_name_and_source`/`resolve_role_runner`) in `tests/run.sh:5751-5757`, not through a `boss run --runner` invocation or an explicit `boss review --runner` journal test (which would have caught finding 4).
- The queue-removal snapshot scenario in the spec is not tested (only queue edit), and plan/review override use is tested only through resolver helpers, not an integration run.
- Standalone `boss plan start --runner` starts a plan worker without journaling the selected runner/source; the journal visibility requirement is exercised only in the run loop.

## Validation notes

- `scripts/runtime-manifest.sh --verify`: `runtime matches the manifest (15 files)`.
- `bash -n` on all changed shell files and `runtime/bin/boss`: clean.
- `shellcheck -S warning` on the changed runtime shell files: clean.
- `git diff --check 320cd47^ 320cd47`: clean.
- `openspec validate --all --strict`: `19 passed, 0 failed` (pre-existing archive advisories for `acp-runner` and `boss-worktrees` only).
- Full-suite evidence for this exact tree: the runtime gate log `/home/ps/.local/state/openspec-boss/logs/boss-queue-runner-overrides-test-XpDTR5oq` ends `1827 passed, 0 failed` (journal `test gate for boss-queue-runner-overrides: pass (executed 1827)` before commit `320cd47`). I also started a local `./tests/run.sh` rerun and terminated it early once the recorded gate for the same tree was confirmed; no `FAIL` lines were observed before stopping.
- Behavioral probes in `/tmp/opencode` confirmed findings 2, 3 and 7; the resolver/tests and manifest checks otherwise matched the committed artifacts.
