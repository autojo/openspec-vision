# Design

## Context

`boss-run.sh` currently enters the `explore` branch and unconditionally runs
`quota_preflight_for_runner` and `run_exploration` before checking
`artifacts_ready`. `artifacts_ready` in `boss-apply.sh` already defines the
project's complete artifact set: `proposal.md`, `design.md`, `tasks.md` and
at least one `specs/**/*.md` file or `specs.md`. The same check is used after
exploration to gate entry into apply.

When an operator authors those artifacts before queueing a change, the planner
has nothing useful to do. In the Komcierge `personalise-the-sweat-rate-from-a-test`
case, a planner ran against already-present artifacts, produced no write in
the observed run and left an `artifacts_missing` operator request.

## Goals / Non-Goals

**Goals:**

- Skip the plan worker and plan quota preflight when complete artifacts are
  already present for the active change.
- Advance a skipped change directly to `apply` and leave a visible journal
  entry.
- Make the skip work for both a new queued change and a resumed
  `artifacts_missing` pause after artifacts were supplied.

**Non-Goals:**

- No change to the artifact format or to `artifacts_ready`'s definition of
  completeness.
- No automatic deletion, archival or creation of user-authored changes.
- No change to normal exploration when any required artifact is missing.
- No change to apply/test/review/archive phases.

## Decisions

### Precheck at the top of the explore branch

In the `explore)` case of `boss-run.sh`, before `quota_preflight_for_runner`
for the plan runner, call `artifacts_ready "$project" "$active"`. If it returns
true:

1. Journal `exploration skipped for <change>: change artifacts already present`.
2. Set state phase to `apply` via `set_state_phase` and record a short
   `last_result` such as `{status: "exploration_skipped", change: ...}`.
3. `continue` the loop so the existing apply branch starts normally.

This placement means no plan worker tab is opened, no plan prompt is sent and
a blocked plan-runner quota cannot hold up apply even when the apply runner is
eligible. Incomplete artifacts fall through to the unchanged preflight and
exploration path.

Alternative considered: adding an explicit `--skip-explore` flag or queue
marker. Rejected because the presence of complete artifacts is already the
observable condition and avoids new configuration state that could drift from
the files on disk.

Alternative considered: only skipping for freshly queued changes. Rejected
because the common recovery path is an `artifacts_missing` pause whose request
is answered with `retry` after the operator writes the files; the resumed
`explore` phase must make the same decision.

### Keep the existing completeness definition

The precheck reuses `artifacts_ready` exactly so both the skip and the
post-exploration gate agree on what complete means. A later strengthening of
artifact validation would apply to both paths together rather than creating a
second predicate.

## Risks / Trade-offs

- **[Empty placeholder files count as present]** → This matches the existing
  post-exploration gate; the apply worker can still edit artifacts per the
  fluid OpenSpec workflow, and tests cover missing versus present artifacts.
- **[A stale complete artifact directory suppresses needed planning]** → The
  same directory would already pass the post-exploration gate; users who want
  fresh planning should remove or update the stale artifacts before queueing.
- **[Existing paused `artifacts_missing` request]** → The operator still
  answers the request with `retry`; the next run observes the now-complete
  artifacts and skips exploration. No request is answered automatically.
