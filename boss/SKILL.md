---
name: boss
description: Runs the autonomous OpenSpec change loop for a project from a short goal and visible queue. Use when the operator wants the boss to explore, apply, test, optionally review, commit and archive one small change at a time until stopped.
allowed-tools: Bash(openspec:*), Bash(boss:*)
license: MIT
metadata:
  version: "2.2.0"
---

# Boss – autonomous OpenSpec change loop

The boss owns one project at a time. Its inputs are the project's gitignored
`boss.toml`, the optional short `openspec/goal.md` and the visible ordered
`openspec/queue.md`. Work happens directly in the project checkout on a
`boss/<change>` branch, one active change at a time.

## Configuration

Each project has its own `boss.toml` at the project root. It is operator-owned
and gitignored; the runtime never rewrites an existing file. There is no
global `boss.toml`: create the project file with `boss init --project <path>`
or write it yourself with `[roles]`, `[runners.<name>]`, minimal `[models]`
metadata, `[tests]` command/timeout, an optional review role, an optional
`[quota]` table and an optional `[limits]` table. Do not edit `boss.toml`
during a change; `boss doctor` warns when it is tracked by Git.

The optional `[limits]` table sets `max_apply_fix_rounds` (default 3
consecutive failed test-fix attempts per window) and `max_review_rounds`
(default 5 distinct reviewed commits per window). Environment overrides
`BOSS_MAX_APPLY_FIX_ROUNDS` and `BOSS_MAX_REVIEW_ROUNDS` win for one process.
`boss status`, `boss run --json` and the journal report effective limits and
window counters; a budget pause names the reached limit and counter.

The optional `[quota]` table configures subscription quota monitoring for
Claude Code and Codex runners: `enabled` (default true), thresholds
`five_hour_stop_percent` (default 90) and `week_stop_percent` (default 97),
`poll_s` (default 60) and optional `[quota.claude]` / `[quota.codex]` threshold
overrides. A provider is blocked at or above a threshold before resets or when
it reports a reached limit. Missing or malformed quota data, and windows
without a reset time whose observation is stale, are `unknown`: work is
allowed with a visible warning in status, journal and doctor, never treated as
zero and never deadlocking the project. A stale observation with a future
reset time keeps the conservative observed usage as a lower bound and warns
while work may continue; a missing window is unknown, never zero.

Every worker is a native Herdr tab started with `--kind codex`, `--kind claude`
or `--kind opencode` from the project runner definition. Runner arguments carry the declared model, effort and optional args:
for Codex, `model` maps to `--model <value>`, `effort` to `--config
model_reasoning_effort=<value>` and `profile` to `--profile <value>`; native
Codex starts default to `--dangerously-bypass-approvals-and-sandbox` unless
explicit sandbox or approval flags are present. Codex OpenSpec spellings are
`$openspec-explore`, `$openspec-propose` and
`$openspec-apply-change {change}`. Quota models use `billing = "quota"` in
`[models]`.

After the first answer the boss reads the harness session record or OpenCode
API and reports the model status as `confirmed`, `mismatch` or `unverifiable`.
Never report `confirmed` without a readable record; a missing record is
`unverifiable`, never fabricated `confirmed`. A mismatch pauses the turn for
operator inspection. One boundary remains honest: for a Codex runner the
`command-pattern deny list` is not enforced under bypass mode, and `boss
doctor` reports that limit without ever writing `~/.codex/config.toml`.

## Goal and queue

- `openspec/goal.md` is an optional short stable goal. It is not a master plan.
- `openspec/queue.md` is the visible ordered list of changes with status.
- Operator queue items have priority. When the queue is empty and a goal
  exists, derive one small concrete gap from the goal, record it visibly in
  the queue, and start it without an approval gate.
- Maintain `.boss/state.json` and `.boss/journal.md` through the runtime; keep
  `boss status`, the queue and the journal truthful after every change.

## Per-change loop

For the active change the runtime runs:

1. **Explore** — a plan worker inspects the project context and writes or
   updates the change's `proposal.md`, `design.md`, `specs/` and `tasks.md`
   before apply starts. Do not require a master plan, milestone phases or a
   separate planning document.
2. **Apply** — the apply worker in the project checkout on `boss/<change>`
   follows the OpenSpec apply workflow.
3. **Tests** — run the configured project test command. The gate is hard: it
   must pass with a positive executed test count. A failing, timed-out or
   zero-test/unnamed-count result goes back to the applying worker with the log
   or failure summary and is never archived.
4. **Commit and optional review** — commit the tested work. If `boss.toml`
   configures a review runner, run it on the committed change; send findings
   back to the same applying worker and repeat tests, commit and review until
   clean. With no review runner configured, green tests are sufficient.
5. **Archive and continue** — archive the change, fast-forward/merge it into
   the base branch, delete the change branch, update queue and journal, and
   start the next change without asking for approval. Stop when the operator
   requests it or no next concrete change can be derived.

## Stop, resume, recovery and quota waiting

Request a stop with `boss stop`; the loop honours it at the next safe boundary
and never in the middle of a commit, archive or merge. The paused state keeps
the active change, phase, branch, queue and journal inspectable. A crash or
restart reads `.boss/state.json`, checks the recorded branch, and resumes the
same active change at its recorded phase instead of creating a duplicate. A
project-scoped run lock prevents two boss processes from driving one project.

For OpenCode workers the runtime records and backfills the OpenCode session id
and waits on that session's timing record before advancing; Herdr's `idle`
status alone is not a settlement signal for a real OpenCode runtime. If the
worker cannot be bound to a readable session, pause with
`worker_settle_unavailable` instead of starting the test gate concurrently.
Stub environments without an OpenCode session API keep the Herdr fallback.

An explicit `boss resume` from a `tests_failed` or `review_findings` budget
pause starts a fresh budget window and sends the stored failure or findings to
the apply worker without re-running the gate or re-reviewing the same commit.
Reaching the limit again in that fresh window pauses again; ordinary crash
recovery does not grant a fresh window.

Quota gating runs before every worker start (including before a change branch
is created) and after every worker turn settles, using the phase's runner kind
for Claude Code and Codex. A blocked check records `waiting_quota` with the
provider, blocking window, threshold and `resume_at`, creates no duplicate
branch/tab/worker, preserves the active phase or pending queue position, and
runs no tests, fix rounds, review or commit while blocked. `boss run` waits
inside the same run for the reset and automatically resumes the same active
change/phase or next queued change; no manual `boss resume` is required after a
quota reset. `boss stop` during a wait ends it at the next check interval and
leaves the waiting state inspectable for the next run. Unknown quota data warns
and allows work rather than blocking; provider files and the legacy Claude
`usage-guard.sh` hook are never modified by the runtime.

## Evidence rules for acceptance

- A test command that exits zero with zero executed tests or without a test
  count is not a pass; treat the gate as not run.
- A claim that nothing changed requires a control that can detect a change.
- When a change touches a screen or surface that other tests also open, require
  every test that opens it, not only the new tests.
- When a destructive or overwrite option's scope is undocumented, check the
  scope or try it on a disposable target before real data.
- Failing-test evidence and the real executed test count belong in the report.

## Reporting rules

- Separate measured proof from inference; say what was read or run and what
  was inferred.
- When later evidence contradicts an earlier statement, correct it in the next
  report and update the files or tasks that carried the old explanation.
- When a configured review runs, name the reviewer model and report its
  findings to the operator.
- Never ask the operator to touch a resource while an operation is reading or
  writing it; name what must stay untouched and until when.
