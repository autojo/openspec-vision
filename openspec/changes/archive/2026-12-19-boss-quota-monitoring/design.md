# Design

## Context

See `proposal.md` for motivation. The current boss loop in
`runtime/bin/boss-run.sh` starts native Herdr workers for plan, apply, review
and fix phases without consulting provider quota. Two read-only provider quota
signals already exist on this machine:

- Codex session rollouts under `~/.codex/sessions/**/*.jsonl` contain
  `event_msg.payload.info.rate_limits` with `primary` (300 minutes, 5h) and
  `secondary` (10080 minutes, week), each carrying `used_percent` and
  `resets_at`, plus `plan_type` and `rate_limit_reached_type`.
- The Claude statusline hook `~/.claude/hooks/usage-statusline.sh` writes the
  harness-provided `rate_limits` (for example `five_hour` and `seven_day`,
  each with `used_percentage`/`utilization` and `resets_at`) to
  `~/.claude/state/rate-limits.json` with an `at` timestamp.

The old Claude `usage-guard.sh` hook only matches old command names
(`boss dispatch|retrigger|resume|deploy.sh`) and cannot pause/resume the new
`boss run` loop; the quota logic belongs in the boss runtime so it works for
both harnesses and for queued changes.

## Goals / Non-Goals

**Goals:**

- Read provider quota safely and normalize both harnesses into one shape.
- Block starts/resume with a configurable safety buffer, wait inside `boss run`
  until reset, and resume the same active change/phase or queued change.
- Persist waiting state across crashes/restarts, honour `boss stop`, and make
  quota visible through status, run JSON, journal and doctor.
- Keep unknown/missing quota data non-deadlocking with a visible warning.

**Non-Goals:**

- Monitoring OpenCode/DeepSeek API cost or enforcing a spend budget.
- Writing provider quota files or changing Claude's global hooks automatically.
- External schedulers, daemons or systemd units; `boss run` owns the wait.
- Cross-project provider locks; each project's `boss run` evaluates the shared
  provider readings independently for now.
- Predicting future burn rate; only observed window usage and reset times are
  used.

## Decisions

### 1. Provider adapters and normalized quota result

Add a small read-only helper (either a new `runtime/lib/boss_quota.py` or a
subcommand of `boss_model.py`; implementation keeps it separate from model
verification) used by runtime scripts. It accepts test-injectable paths
(`BOSS_CODEX_SESSIONS_DIR`, `BOSS_CLAUDE_RATE_LIMITS_FILE`) and prints one JSON
object per check:

```json
{
  "checked_at": "...",
  "providers": {
    "codex": {
      "status": "ok|blocked|unknown",
      "source": "path",
      "observed_at": "...",
      "windows": {
        "five_hour": {"used_percent": 41, "window_minutes": 300, "resets_at": 1797616631, "remaining_percent": 59},
        "week": {"used_percent": 30, "window_minutes": 10080, "resets_at": 1798167318, "remaining_percent": 70}
      }
    },
    "claude": {"status": "blocked", "windows": {"week": {"used_percent": 100, "resets_at": 1797793200, "remaining_percent": 0}}}
  }
}
```

- Codex adapter scans the newest `.jsonl` rollout(s) under the sessions root
  with bounds (file count, bytes and lines), reading the last valid
  `rate_limits` record. Windows are normalized from `primary` (5h) and
  `secondary` (week) by `window_minutes`; missing/unparseable data becomes
  `unknown`.
- Claude adapter reads the rate-limits JSON file. It accepts
  `used_percentage`/`utilization` and `resets_at`, maps `five_hour`/`seven_day`
  (also tolerating `five_hour`/`weekly` aliases) and treats missing windows as
  unknown rather than zero.
- For a window whose `resets_at` is in the past, the recorded usage is treated
  as reset/fresh (`used_percent = 0`). If a future `resets_at` exists, the last
  observed usage remains a conservative lower bound even when the source file
  is old; if no reset time and no recent observation exists, the provider is
  `unknown`.
- A provider-level `rate_limit_reached_type` (non-null) or equivalent reached
  flag marks the provider blocked even when percentages are missing.
- Provider state is never written; only project `.boss/state.json` caches the
  evaluated result/decision.

*Alternative rejected:* scraping pane text for quota messages. It is brittle
and locale/version dependent; reuse the structured harness signals first, with
statusline state as the Claude source.

### 2. Threshold semantics and defaults

Config lives under optional `[quota]` in project `boss.toml`:

```toml
[quota]
enabled = true
five_hour_stop_percent = 90
week_stop_percent = 97
poll_s = 60

[quota.claude]   # optional overrides; same keys as numeric settings
week_stop_percent = 97
[quota.codex]
five_hour_stop_percent = 90
```

Validation accepts integer percentages in `1..100`, positive integer `poll_s`
and boolean `enabled`; invalid values fail with a named quota config error.
Defaults preserve the operator's existing hook rule (5h at 90%, week at 97%).
A provider is blocked when any observable window has `used_percent >=` its
threshold and the window has not reset. If multiple windows block, the wait
target is the latest of their reset times (waiting until all blocking windows
are fresh). `unknown` is eligible with a warning; OpenCode/other kinds are not
quota-monitored.

*Alternative rejected:* hard-coded thresholds only. The operator may want a
different reserve per project/harness, and the existing 90/97 rule should be
overridable without editing runtime code.

### 3. Preflight and post-turn gating in the loop

The quota check runs at every boundary where a worker could start:

- Before creating a branch/change for the next queue item (plan runner).
- Before `run_exploration` (plan runner).
- Before `run_apply_prompt` for apply, test-fix and review-fix (apply runner).
- Before `review_worker_turn` (review runner).
- After every worker turn settles (same runner) before advancing phase. The
  worker-turn ownership bookkeeping (`state_finish_worker_turn`) runs first, so
  partial worker edits remain attributable; then a blocked quota prevents
  tests, fix rounds, review, commit or archive and leaves the phase unchanged.

Callers share one helper returning eligible/blocked/unknown plus the normalized
quota object and `resume_at`. On blocked, the loop writes a `waiting_quota`
record into `.boss/state.json` and enters the wait loop; on a pre-start block it
creates no branch/tab/worker. `pending` queue items stay pending; an active
change keeps its branch/phase/dirty ownership.

### 4. Internal wait in `boss run`

`boss run` itself waits, with no external daemon:

1. On a blocked check, write state
   `status = "waiting_quota"`, `paused = true`, `pause_reason =
   "quota_exhausted"`, `quota_wait = {provider, blocking_windows, resume_at,
   started_at, context, phase/change}` and journal the pause.
2. Sleep in checks of `min(poll_s, time until resume_at)` while periodically
   checking `.boss/stop`. A stop request ends the wait cleanly at the next
   check, marks `stopped`/`paused` state and exits the loop without losing the
   active change or queue.
3. When the reset time has passed (or each poll while reset time is unknown /
   the provider is unknown), re-run the quota adapter. Once eligible, clear the
   wait record, journal the resume, set status back to running and continue the
   same phase/change or next queue item. The run lock stays held while waiting.
4. On startup, `cmd_run` must not blindly clear a persisted `waiting_quota`
   state. It checks current quota; if still blocked it waits again using the
   persisted change/phase/queue, otherwise it resumes immediately. This makes a
   crash or Pi reboot recoverable by the next `boss run`.

If a worker turn was interrupted by quota, the resume prompt includes a short
note that the previous turn ended due to quota and to continue the existing
change/phase; no new change or branch is created. If more than one window is
blocked or only one is observable, the wait target follows the evaluation
above.

*Alternative rejected:* exiting immediately and relying on cron/systemd to call
`boss run` at `resume_at`. It adds an external service and platform-specific
wiring; the operator selected `boss run` as the waiting owner. The persisted
state still makes an external restart safe if the process dies.

### 5. Visibility, config and doctor

- `boss status --json` gains a `quota` object (provider snapshots, thresholds,
  blocked/unknown state, `resume_at`, `waiting_quota` fields) and text lines
  such as `quota codex: ok (5h 41%, week 30%)` and
  `quota wait: claude week 100% until ...`.
- `boss run --json` includes quota status/wait fields, including when stopped
  during a wait.
- Journal records both pause and resume events with provider, window,
  percentage, threshold and reset/source.
- `boss doctor` inspects the applicable provider sources read-only, checks
  availability/shape/freshness, warns when a Claude/Codex runner has unknown or
  stale quota data, and reports the old `usage-guard.sh` only as informational
  legacy status (never rewrites it).
- Config validation adds the optional `[quota]` table and rejects legacy or
  malformed quota fields.

## Risks / Trade-offs

- **Claude statusline state can be missing/stale** -> treat missing windows as
  unknown, doctor warns, and use reset times when present; a Claude turn can
  still hit a limit and be observed as blocked after the turn if the statusline
  updates, with statusline refresh interval kept short by the harness.
- **A worker can still exhaust quota mid-turn after a passing preflight** ->
  post-turn quota check prevents tests/fix/commit, preserves work, and waits
  for reset; the operator sees `waiting_quota` rather than silent retries.
- **Unknown quota data could let work start near a limit** -> visible
  `unknown` warning in status/journal/doctor and conservative future-reset
  usage; the operator can lower thresholds or disable quota monitoring.
- **Weekly waits keep a `boss run` process sleeping for days** -> wait checks
  `boss stop` on the configured poll interval; state persists across restarts,
  and the run lock prevents a second loop from touching the project.
- **Provider quota is account-wide across projects** -> each project evaluates
  the same read-only source; a provider-level lock/scheduler is deliberately
  out of scope for this change.
- **Claude statusline payload can omit one window** -> adapters never infer zero
  for a missing window; only an expired `resets_at` makes a window fresh.

## Migration Plan

1. Add the quota adapter helper and normalize Codex/Claude fixtures (including
   missing/expired/malformed windows and limit-reached flags).
2. Extend project config validation and defaults for `[quota]`.
3. Add preflight and post-turn quota checks to the loop phases and fix paths.
4. Add the `waiting_quota` state, wait/poll/stop handling, crash resume and
   journal/status/run JSON fields.
5. Update doctor, skill, README and CHANGELOG; run strict OpenSpec validation
   and the full test suite including fake-clock quota wait/resume fixtures.
6. Roll out by running `boss doctor --project <project>` to inspect sources;
   leave Claude's legacy `usage-guard.sh` untouched for the operator to retire
   manually once the boss guard is active.
