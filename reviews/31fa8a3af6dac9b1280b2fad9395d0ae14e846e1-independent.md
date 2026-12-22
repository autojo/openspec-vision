# Independent review by DeepSeek V4.1 Flash 1214 - not a verdict

Reviewed `31fa8a3af6dac9b1280b2fad9395d0ae14e846e1` against parent
`ec9b1b013c9490c742bb75b5a2d7dc72967e4dd0`, reading the committed diff, the
`boss-opencode-settle-history` proposal, design, spec delta, tasks, the
`tests/run.sh` changes, README, `boss/SKILL.md`, CHANGELOG,
`runtime/MANIFEST.sha256` and the host `/home/ps/.config/opencode/AGENTS.md`.
There is no repository-local `AGENTS.md`; the host pre-commit `osv-scanner`
rule is commit-time and does not apply to this read-only review. I made no
code or repository edits; probes ran in temporary directories and the only
files written are these two review files.

> 🧠 **From Hindsight memory (Conventions and patterns)** — the project's
> review convention is to consume the runtime test-gate evidence bound to the
> tested commit rather than re-running the ~40-minute suite, reviewers report
> missing gate evidence as a finding, test expectations move together with
> version bumps, and tight timing assumptions in regressions have repeatedly
> been treated as review findings.

## Findings (most severe first)

### 1. P2 — Terminal-session fallback can settle on a previous turn's idle marker when preprompt idle waiting consumed the prompt-start time

`runtime/bin/boss-lib.sh:2250-2256`, `runtime/bin/boss-lib.sh:2575-2590`,
`runtime/bin/boss-apply.sh:164,313,388,438`,
`runtime/bin/boss-review.sh:139`

The fallback accepts settlement when `outcome == succeeded`, the session is
inactive with zero jobs, `idle >= busy`, and `time.idle >= start_ms`
(`boss-lib.sh:2250-2256`). `start_ms` is `prompt_start` captured by the callers
*before* `send_prompt` runs. For OpenCode, `send_prompt` first waits in
`wait_opencode_idle_boundary` (`boss-lib.sh:2575-2590`) for a busy session to
reach an idle boundary and only then sends the prompt. If that preflight wait
actually waits, the previous turn's idle timestamp is **after**
`prompt_start_ms` but **before** the new prompt is delivered.

Whenever the new prompt's user message is not yet visible in the history API
(the fallback branch itself requires `delivered != true`), the previous
turn's detail state (`outcome: succeeded`, `idle >= busy`, active=false,
jobs=0) satisfies every fallback condition, and two polls can settle the new
prompt before its own turn is visible or running. That is exactly the
"False settle from a succeeded prior turn" risk that `design.md:91-93` says is
"explicitly rejected", and it violates the spec's pre-prompt-idle fail-closed
scenario. Capture the prompt-start timestamp after the preprompt idle
boundary (or use a send timestamp produced by `send_prompt`) for evidence and
fallback, and add a regression where the session is busy during preflight and
becomes idle while preflight waits.

### 2. P3 — Early-stop pagination treats a message without a timestamp as a covered window and masks truncation as `history_capped=false`

`runtime/bin/boss-lib.sh:1919-1927`

The early-stop check computes `ms` with a `0` fallback
(`(.time.created // .time.updated // .created // 0)`) and stops the page walk
when any collected message satisfies `ms <= $start`. A transcript object
without a timestamp therefore yields `ms=0 <= prompt_start` and ends pagination
after the first page even when the current prompt tag is on a later page. A
probe with page 1
`[{"id":"a1","type":"assistant","text":"work"},{"id":"a2","type":"assistant","time":{"created":9000},"text":"work"}]`
and page 2 containing the current user prompt `tag-current` at 5000 returned:

`{"delivered":false,"pages_read":1,"message_count":2,"history_capped":false}`

That reproduces the original "delivery evidence reported missing" failure and
reports `history_capped=false`, hiding the truncation. Require a positive
timestamp (`(ms) > 0 and (ms) <= $start`) or restrict the time branch to user
messages, and add a fixture with a timestamp-less record.

### 3. P3 — Live-diagnostic regression is load-sensitive and its `wait_for_bg` condition also matches the timeout diagnostic

`tests/run.sh:6021,6026-6041`

With `BOSS_AGENT_SETTLE_TIMEOUT_MS=3000` (`tests/run.sh:6021`), the state first
satisfies the `wait_for_bg` condition about 0.5 s into the settle wait (loop
poll sleep 0.5 s). The test then runs seven jq checks and two full
`boss status` invocations (`tests/run.sh:6029-6040`). I measured on an idle
host that state visibility to the status-text snapshot takes ~1.9 s (about
2.4 s of the 3 s wait; each temp-project `boss status` takes ~0.9–1.1 s),
leaving under 0.6 s before the timeout path overwrites
`settle_diagnostic.reason` with `timeout`. That would fail the
`reason=unsettled` assertion at `tests/run.sh:6041` under modest load. The
`wait_for_bg` condition at `tests/run.sh:6027` also does not require
`reason == "unsettled"`/`settled == false`, so the timeout diagnostic satisfies
it too; a regression that stops persisting the live diagnostic is only caught
by the tight race assertions. Raise the settle timeout (e.g. 10 s) and add
`.settle_diagnostic.reason == "unsettled"` and `.settled == false` to the wait
condition.

### 4. P3 — Task 3.2 remains unchecked and the executed test count/result is not reported in the change

`openspec/changes/boss-opencode-settle-history/tasks.md:46-48`

Task 3.2 still reads `- [ ] 3.2 Run the full suite synchronously ... and
report the executed test count and result`, and `tasks.md` has no Verification
section. The runtime gate for this exact commit ran before the commit:
`.boss/journal.md` records `test gate for boss-opencode-settle-history: pass
(executed 1995)` at 15:26:57, `.boss/test-operation.json` has `exit_code: 0`,
and `/home/ps/.local/state/openspec-boss/logs/boss-opencode-settle-history-test-4rigSJWv`
ends `1995 passed, 0 failed`. Check 3.2 and add the Verification note with the
count, log path and static-check results, as prior changes did.

### 5. P3 — Docs claim `history_capped` is shown in the queue status tab, but the queue tab renderer omits it

`runtime/bin/boss-status.sh:390-394`, `README.md:320-323`,
`boss/SKILL.md:198-201`, `CHANGELOG.md:18-21`

The docs say the live settle diagnostic is exposed in status (text and JSON),
the queue status tab and the journal with `history_capped`. `queue_watch_render`
prints outcome, messages, pages and `elapsed_ms`, but not `history_capped`
(status text/JSON and the journal do include it). Add `history_capped` to the
queue tab line (and consider `delivered_by`/`fallback` if the docs are meant
to cover the whole evidence set) or scope the wording to the surfaces that
actually show it.

### 6. P3 — Proposal Impact omits the modified `runtime/bin/boss-status.sh`

`openspec/changes/boss-opencode-settle-history/proposal.md:49-53`

The Impact list names `runtime/bin/boss-lib.sh`, `tests/run.sh`, README,
`boss/SKILL.md`, CHANGELOG, `BOSS_VERSION` and the manifest, but the committed
diff also modifies `runtime/bin/boss-status.sh` for the new status/queue-tab
fields. Add it to the Impact list.

## Spec coverage, arithmetic and test audit

- Paginated history: `opencode_session_messages_collect_json`
  (`boss-lib.sh:1876-1941`) requests `limit=200` (clamped), follows
  `cursor.next`, deduplicates by message id while preserving newest-first
  order, stops when the prompt tag or a `<= start` timestamp is seen, caps at
  20 pages by default, and fails closed on any unreadable page. `opencode_session_messages_json`
  preserves the array return shape. Arithmetic for `pages_read`/
  `history_capped` matches the 78/250/cap fixtures (2/2/false, 2/2/false,
  2/20/true respectively).
- Terminal fallback conditions in `wait_opencode_settle` match the spec
  (`active_rc == 1`, `job_count == 0`, `outcome == succeeded`, `idle > 0`,
  `idle >= start_ms`, `idle >= busy`, delivered path preferred, same
  two-confirmation signature loop) except for the preprompt-wait timestamp gap
  in Finding 1.
- Live diagnostics: the wait loop persists state on the first poll, on
  evidence-signature changes, or after `BOSS_OPENCODE_SETTLE_DIAGNOSTIC_INTERVAL_MS`
  (default 5 s, `boss-lib.sh:2296-2308`), exposes the fields in status
  text/JSON and the queue tab (`boss-status.sh:236-249,390-394`), journals
  them, clears on the delivered path and records settled fallback evidence
  (`boss-lib.sh:2079-2090`). This matches the spec's "cleared or marked
  settled" scenario and the README description apart from Finding 5.
- Tests: the new 36b block contains 85 assertions; an isolated run of the
  committed block passed 85/0 (and the live test passed 3/3 standalone). The
  78/250 tests fail if pagination regresses (they assert `delivered_by=tag`,
  `messages=78/250 pages=2`, journal path and cursor log), the cap test fails
  if the page cap or `history_capped` is wrong, page-failure tests fail if a
  failed page is silently truncated, and the fallback/rejection tests fail if
  the active/job/pre-prompt-idle/failed/unreadable guards are removed. The
  live-diagnostic test's timing weakness is Finding 3.
- Test gap (non-blocking): `tasks.md:7` and `design.md:46` state deduplication
  by message id, but no fixture contains duplicate ids across pages; removing
  the `seen` map would not fail a test.

## Validation notes

- `bash -n runtime/bin/boss-lib.sh runtime/bin/boss-status.sh tests/run.sh`:
  clean.
- `shellcheck -S warning runtime/bin/boss-lib.sh runtime/bin/boss-status.sh tests/run.sh`:
  exit 0.
- `./scripts/runtime-manifest.sh --verify`: `runtime matches the manifest
  (15 files)`; `./scripts/gen-commands.sh --check`: wrappers current.
- `git diff --check ec9b1b0..31fa8a3`: clean.
- `openspec validate --all --strict`: `20 passed, 0 failed` (only the
  pre-existing `acp-runner`/`boss-worktrees` archive advisories).
- Gate evidence for this exact tree: journal
  `test gate for boss-opencode-settle-history: pass (executed 1995)` at
  15:26:57, `.boss/test-operation.json` `exit_code: 0`, log
  `boss-opencode-settle-history-test-4rigSJWv` ending `1995 passed, 0 failed`.
  I did not re-run the full suite.

## Non-blocking observations

- The tests-only `wait_bounded` raise from 25 s to 60 s in the unrelated queue
  drain test (`tests/run.sh:4948`) fixed the one failed gate run
  (`boss-opencode-settle-history-test-fgOMowQe`, 5 queue-drain failures) but is
  not mentioned in the proposal, tasks or CHANGELOG.
- Live persistence appends a journal line on every evidence-signature change,
  including `message_count`/`pages_read` growth, bypassing the configured
  interval; a long active session with many new messages can write state and a
  journal line on every 0.5 s poll (could be rate-limited).
- For sessions whose prompt lies beyond the 20-page cap, every 0.5 s settle
  poll re-fetches all 20 pages and re-deduplicates up to 4000 messages; this
  is bounded but potentially heavy during a two-hour wait.
- `order=desc` is sent on the first page only and is not mentioned in the
  design; subsequent cursor requests send `limit` + `cursor` only. Confirm
  against the real API that the cursor carries ordering context.
- `design.md:57-58` mentions "`succeeded` or an explicit terminal success
  marker", while the implementation and proposal/spec accept only the literal
  `succeeded`; align the design wording.
- `tasks.md:35` says successful settlement "clears" the live diagnostic, while
  the fallback deliberately records it as `settled=true` (`boss-lib.sh:2079-2090`,
  `tests/run.sh:5901-5910`); the spec scenario, README and SKILL allow either,
  so only the task wording is slightly loose.
