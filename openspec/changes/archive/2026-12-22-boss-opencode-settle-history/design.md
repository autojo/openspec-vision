# Design

## Context

`opencode_session_messages_json` (`runtime/bin/boss-lib.sh`) calls
`/api/session/<id>/message` without query parameters and requires an array.
The local API returns only the newest 50 messages with a cursor. A long turn
can exceed 50 messages, pushing the original user prompt with its
`Delivery tag` out of the response. `opencode_session_turn_evidence_json` then
finds no matching user message and returns `delivered: false`; `wait_opencode_settle`
requires `delivered = true` and therefore waits until the two-hour timeout
even when the session detail already reports `outcome: succeeded`, inactive
and zero jobs. Observed in Whoop4All at 10:55 after a ~42-minute apply and in
Komcierge at 17:31 after a long apply.

The API rejects `limit > 200` with HTTP 400 and returns a `cursor` object for
older messages. With `?limit=200` the vision-skill 78-message session exposed
the prompt again; the Komcierge session still had more than 200 messages and
needs pagination.

## Goals / Non-Goals

**Goals:**

- Never lose the delivered prompt or idle marker just because a turn has many
  messages.
- Settle a genuinely completed OpenCode session promptly with auditable
  evidence.
- Keep fail-closed behavior for busy, background-job-owning, pre-prompt or
  unreadable sessions.

**Non-Goals:**

- No change to queue, runner, quota or review semantics.
- No unbounded history download for very long sessions; only enough history to
  cover the current turn plus a bounded safety cap.
- No relaxation of settlement evidence for active jobs or unreadable APIs.

## Decisions

### Paginated message history reader

`opencode_session_messages_json` will request the maximum allowed page
(`?limit=200`) and follow the API's cursor for older pages until:
the supplied prompt start/nonce window is covered, the pages are exhausted,
or a bounded page cap (e.g. 20 pages) is reached. The reader deduplicates by
message id and returns messages ordered as the API/evidence expects. A
`messages_limit`/page helper keeps the old API shape for stubs that ignore
query parameters. If a page request fails mid-pagination, return failure
(unreadable evidence) rather than silently using a truncated history.

### Terminal-session fallback

In `wait_opencode_settle`, if `delivered` remains false after history
reading, allow settlement only with all of:

- session detail has a terminal `outcome` (`succeeded` or an explicit
  terminal success marker) and `time.idle` is present and `>= start_ms`
  (prompt start),
- `opencode_session_is_active` says inactive (`rc 1`),
- running job count is 0,
- `time.idle >= time.busy` (the session's last turn is complete),
- readable session detail exists (unreadable remains `unreadable_*`).

Record `delivered_by: "terminal-session"` / a `fallback` flag in
`settle_diagnostic` and journal. Use the same two-confirmation polling as the
normal path so a transient status transition cannot settle twice or early.
Keep the normal delivered-prompt path preferred; the fallback only runs when
delivery cannot be proven after paginated history.

### Diagnostics and tests

Extend diagnostic fields with `delivered_by`, `message_count`, `pages_read`
and `history_capped` where available. While waiting, update the persisted
`settle_diagnostic` on bounded evidence changes or intervals (not every poll)
and expose it through existing `boss status`/JSON fields and journal updates;
clear it on normal settlement. This makes an idle/succeeded session with
`delivered=false` visible before the timeout instead of an empty diagnostic.
Stub tests simulate:
- 60+ messages where the user prompt is on page 2;
- 250+ messages where prompt/idle span pages;
- a succeeded, idle, inactive, zero-job session with no delivery tag;
- active session, running job, stale pre-prompt idle and unreadable API;
- normal short clean turn unchanged.

## Risks / Trade-offs

- **[History fetch cost for very long sessions]** → Bounded page cap and
  early stop once the prompt-start window is covered; normal turns fetch one
  page.
- **[False settle from a succeeded prior turn]** → Fallback requires idle
  timestamp >= current prompt start and idle >= busy; a pre-prompt completed
  turn is explicitly rejected.
- **[API cursor shape changes]** → Reader treats missing/invalid cursor as end
  of history and keeps page failures as unreadable evidence; tests cover
  cursor and single-page responses.
- **[Duplicate settle across quota/restart]** → Existing two-confirmation
  signature and persisted state behavior remain unchanged; fallback uses the
  same confirmation loop.
