---
name: boss
description: Runs the autonomous OpenSpec change loop for a project from a short goal and visible queue. Use when the operator wants the boss to explore, apply, test, optionally review, commit and archive one small change at a time until stopped.
allowed-tools: Bash(openspec:*), Bash(boss:*)
license: MIT
metadata:
  version: "2.4.0"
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
`BOSS_MAX_APPLY_FIX_ROUNDS` and `BOSS_MAX_REVIEW_ROUNDS` win for one process
only. `boss status`, `boss run --json` and the journal report base and
effective limits and window counters; a budget pause names the reached limit
and counter and records an operator request. Per-occurrence extra rounds never
change `[limits]` in `boss.toml`.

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
Codex starts default to `--config notice.hide_rate_limit_model_nudge=true` (an
explicit `notice.hide_rate_limit_model_nudge` in runner `args` takes precedence
and is not duplicated) and to
`--dangerously-bypass-approvals-and-sandbox` unless explicit sandbox or
approval flags are present. Never edit `~/.codex/config.toml`. Codex OpenSpec
spellings are `$openspec-explore`, `$openspec-propose` and
`$openspec-apply-change {change}`. Quota models use `billing = "quota"` in
`[models]`.

After the first answer the boss reads the harness session record or OpenCode
API and reports the model status as `confirmed`, `mismatch` or `unverifiable`.
Never report `confirmed` without a readable record; a missing record is
`unverifiable`, never fabricated `confirmed`. A mismatch pauses the turn for
operator inspection. When a Codex prompt returns `agent_prompt_stalled` or
times out, the boss compares the bound session's latest model setting with the
declared runner model: a drift pauses with `model_mismatch`, records declared
and actual model, the Herdr delivery error and a bounded pane tail in the
operator request and journal, and never resends the prompt automatically; a
matching or unverifiable record keeps the normal `prompt_failed` path. One
boundary remains honest: for a Codex runner the `command-pattern deny list` is
not enforced under bypass mode, and `boss doctor` reports that limit without
ever writing `~/.codex/config.toml`.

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

## Supervised foreground operation

Start `boss supervise --project <path>` once in a persistent Herdr tab when a
project should keep working without repeated manual triggers. The long-lived
foreground supervisor stays alive across child `boss run`/`boss resume`
processes: it waits for quota resets, watches the visible queue and goal while
idle, retries transient child crashes with bounded backoff, and automatically
continues after an operator answer is recorded with `boss answer`. While a
healthy supervisor is running, do not repeatedly rerun `boss run` or
`boss resume`; the supervisor detects the recorded answer and consumes it
itself without a manual `boss resume`. A pending unanswered request still waits
for the operator's own decision; the supervisor never answers it.

`boss stop` stops both the child loop and the supervisor and prevents restart;
use it when the operator wants the project to stop. `boss run` remains a
foreground one-shot loop, and `boss dispatch` is a one-shot manual apply start
that does not supervise later phases. Use `boss supervise` for unattended
progress and report its status, waiting request, retries or clean stop from the
journal and `boss status`.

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

## Operator requests

When `boss run`, `boss status` or `boss request` reports a pending operator request,
present the request id, stop kind, reason and all tailored choices to the
operator together with the exact `boss answer <id> <choice>
[--extra-rounds <n>]` and `boss resume` commands. Wait for the operator's own decision.

- Never answer a request on the operator's behalf, and never choose or record
  a default without the operator's own decision.
- Never modify `[limits]` in `boss.toml` to unblock one occurrence; keep the
  operator-owned configuration and environment untouched.
- Budget pauses (`tests_failed`, `review_findings`) offer `continue` (fresh
  configured window), `continue-extra --extra-rounds <n>` (exactly n extra
  rounds for this occurrence) and `inspect` (stay paused). Extra rounds from
  `continue-extra` apply only for the current window, never to later changes,
  later windows or other projects.
- Other actionable stops (`prompt_failed`, `worker_settle_unavailable`,
  `worker_settle_timeout`, `model_mismatch`, `dirty_workspace`,
  `snapshot_error`, `archive_failed`, `artifacts_missing`,
  `review_unverifiable`) offer `retry` and `inspect`.
- `boss answer` validates and records the decision atomically without starting
  work or changing `boss.toml`. An explicit `boss resume` consumes the recorded
  answer: `continue` and `continue-extra` dispatch the stored failure or
  findings without re-running the gate or re-reviewing the same commit, `retry`
  resumes the paused phase, and `inspect` leaves the loop paused with outcome
  `operator_inspect`. Without a recorded answer, explicit `boss resume` records
  the stop's default (`continue` for a budget pause, `retry` otherwise, source
  `resume`).
- Plain `boss run` with an open request (answered or unanswered) does no work
  and returns paused with outcome `pending_operator_request`; it does not
  re-run a gate or review, reset counters or change pending state.
- `boss stop` cancels an open request and leaves the active change and stored
  pending fix inspectable. Per-occurrence overrides expire with their window
  (green test, commit, clean review, archive, new change, fresh continue,
  inspect or stop). Status, journal and run JSON report base, extra and
  effective limits with the request id.

A budget `continue` starts a fresh configured window and sends the stored
failure or findings to the apply worker without re-running the gate or
re-reviewing the same commit; reaching the limit again pauses with a new
request id. Ordinary crash recovery does not grant a fresh window.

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
