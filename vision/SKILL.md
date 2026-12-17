---
name: vision
description: Plans a very large software project feature by feature and then runs the resulting work autonomously as ordered version missions. Use when the user wants to plan a large project (roughly 20-50 changes), build a vision, feature map and milestone plan, or run several ordered version missions in one session. For a single change or a small ad-hoc batch without a plan, use the boss skill instead.
allowed-tools: Bash(openspec:*), Bash(boss:*)
license: MIT
metadata:
  version: "1.10.0"
  sharedRun: "shared:run block, identical in vision/SKILL.md and boss/SKILL.md"
---

# Vision – plan a large project, then run it to completion

One skill, two phases. Phase **PLAN** is optional and interactive; it turns a
large project into a vision, a feature map and ordered version milestones, and
creates every feature's change up front. Phase **RUN** is the core: it drives
the resulting changes as autonomous boss missions, one version after another.

Both phases use only the `openspec` and `boss` CLIs. Never load another skill
to complete either phase.

## Phases at a glance

| Phase | When | Mode | Product |
| --- | --- | --- | --- |
| PLAN | Optional, for large projects | Interactive, deep, incremental, resumable | `openspec/vision.md`, missions, changes with all artifacts |
| RUN | Always available; single change or full mission plan | Autonomous, no mid-run stop | Applied, reviewed and finished changes, ordered by version |

Only one phase is active at a time. Do not plan and run in the same step.

**Store selection:** If the work lives in a registered store, run
`openspec store list --json` and append `--store <id>` to the OpenSpec commands
that read or write specs and changes (`new change`, `status`, `instructions`,
`list`, `show`, `validate`, `archive`). Keep the flag for the rest of the
session. Without a store, commands act on the nearest `openspec/` root.

**Project check:** Before the first write (`openspec new change`, creating
`openspec/vision.md` or a mission), run `openspec list --json` and read `root`.
A root object means the project uses OpenSpec. `"root": null` means it does
not: stop and ask the user whether to run `openspec init`, target a store, or
continue without OpenSpec. Never create the root as a side effect.

## Document model

The plan lives in three places:

- `openspec/vision.md` – the vision, goal, non-goals, constraints, domains,
  milestone criteria, feature map, milestone table and plan status.
- `openspec/missions/<version>.md` – one mission per version (`v1.md`, `v2.md`,
  `v3.md`), each with a charter and a `## Changes` list. This is the boss
  mission format; do not invent another one.
- `openspec/changes/<feature>/` – the change for each feature, with all
  schema-required artifacts (proposal, specs, design, tasks).

One version = one milestone = one mission = one autonomous run.

### `openspec/vision.md` structure

```markdown
# Vision

## Vision

<one paragraph: what the product is and why it should exist>

## Goal

<what is true when the whole project is done>

## Non-Goals

- <explicitly out of scope>

## Constraints

- <technical, legal, budget, deadline, platform constraints>

## Domains

| Domain | Purpose | Affected areas |
| --- | --- | --- |
| <domain> | <what it covers> | <modules, services, data> |

## Milestone Criteria

How versions are sliced and what each version must prove.

| Milestone | Theme | Exit criteria |
| --- | --- | --- |
| v1 | <smallest useful product> | <verifiable outcome> |
| v2 | <next capability> | <verifiable outcome> |
| v3 | <completion / scale> | <verifiable outcome> |

## Feature Map

| # | Feature | Change(s) | Milestone (provisional) | State |
| --- | --- | --- | --- | --- |
| 1 | <feature> | <change-name> | v1 | explored |

## Milestones

| Milestone | Mission | Changes |
| --- | --- | --- |
| v1 | v1 | <change-name> |

## Plan-Status

- phase: kickoff | per-feature | charters | final-sort | plan-complete | paused
- current-feature: <feature number or ->
- explored: <feature numbers>
- changes-created: <change names>
- charters-closed: <mission slugs>
- next-action: <the single next step>
- updated: <YYYY-MM-DD>
```

Write the file with this structure during kickoff and update it after every
feature and every charter. `## Plan-Status` is the single source of truth for
resuming; it is not a changelog.

## Phase PLAN

### P1. Kickoff

If `openspec/vision.md` already exists, read it, read `## Plan-Status`, and
resume at `next-action` instead of restarting. Otherwise start the kickoff.

Ask the human, with the tool's question mechanism, before writing anything:

1. **Vision** – what the product is, for whom, and why.
2. **Goal** – what is true when the project is done.
3. **Non-goals** – what is explicitly out of scope.
4. **Constraints** – platform, stack, budget, deadlines, compliance,
   dependencies that may not change.
5. **Domains** – the major areas the work divides into.
6. **Milestone criteria** – how many versions, what each version must prove,
   and the order in which value should arrive.

Ask follow-ups until the answers are stable. Then create
`openspec/vision.md` with the structure above, leaving the feature map empty
and setting `phase: per-feature`, `next-action: explore feature 1`.

Create one mission per version with the boss CLI (it writes the charter
skeleton and never overwrites an existing file):

```bash
boss mission start v1 --project <name|path>
boss mission start v2 --project <name|path>
boss mission start v3 --project <name|path>
```

Use exactly the version slugs from the milestone table. Leave the charter
sections for P5; only record the mission names in `openspec/vision.md`.

### P2. Per-feature deep exploration and change creation

For each feature in the feature map, in order, do **both** halves before
starting the next feature. Never batch the creation at the end.

**P2a. Multi-round exploration.** At least three rounds, each ending with a
short written conclusion in the conversation (and later in the artifacts):

1. **Scope round** – what problem the feature solves, who uses it, observable
   behavior, inputs and outputs, acceptance criteria.
2. **Options round** – at least two viable designs; compare on simplicity,
   reversibility, risk, cost and fit with the constraints; pick one and say
   why the others lost.
3. **Boundary round** – dependencies on other features, data ownership,
   failure modes, migration and compatibility, what is explicitly not part of
   it. Check the existing specs and code read-only for facts.

Ask the human only questions that materially change scope, behavior or
compatibility. Record the answers. Do not create the change while scope,
options or boundaries are still open.

**P2b. Create the change with all artifacts.**

```bash
openspec new change "<change-name>"
openspec status --change "<change-name>" --json
```

Read `artifacts`, `requires` and `planningHome` from the status JSON. Then, in
dependency order, for each artifact the schema requires:

```bash
openspec instructions <artifact-id> --change "<change-name>" --json
```

Use the returned `instruction`, `template`, `rules`, `context`,
`dependencies` and `resolvedOutputPath`. Read the completed dependency files
from disk before writing the next one. Fill the template and write the file to
`resolvedOutputPath`; a glob path means choosing a concrete file under it.
Create all four artifacts for the default `spec-driven` schema:

- `proposal.md` – what and why, including the option chosen in P2a.
- `specs/<capability>/spec.md` – the delta the change must deliver.
- `design.md` – the approach and the rejected alternatives.
- `tasks.md` – implementation steps, verifiable one by one. Mark every task
  that only a human can do with a human marker (default `[Nutzer]` and
  `[human]`, configured in `[missions] human_markers` in `boss.toml`), for
  example `- [ ] 2.1 [Nutzer] Konto verknüpfen …`. Use an external-verification
  marker instead when the agent implements and tests locally but the proof
  comes from outside, such as `[Mac]` for a build station or `[Daten]` for real
  recordings; configure them in `[missions] external_verify_markers`. External
  tasks stay open until that proof exists, but the agent must do the work and
  not stop because of the marker. Put the concrete acceptance criterion in the
  same task line (for example `Prüfen: …`), because the handoff uses it.

For any other schema, create every artifact in the required set (the
`applyRequires` closure), not just the first missing one. Do not copy `context`
or `rules` into the artifact.

When adding a requirement to a spec delta, insert it **after the last scenario
of the preceding requirement**, never between a requirement header and its
scenarios; otherwise the old scenarios move to the new requirement and
`openspec validate` reports a missing scenario. Keep each requirement text
under 500 characters and move value ranges, tables and examples to
`design.md`. Then validate:

```bash
openspec validate "<change-name>"
```

If validation fails, fix the artifacts and rerun it until it passes. Planning
never edits project source code.

**P2c. Provisional milestone assignment.** Add the change to the milestone the
feature belongs to and record it in `openspec/vision.md`:

```bash
boss mission add v1 "<change-name>" --project <name|path>
```

Update the feature-map row (change name, milestone, `state: explored`) and
`## Plan-Status` (`current-feature`, `explored`, `changes-created`,
`next-action`). The assignment is provisional; P6 may re-sort it.

If a feature needs more than one change, repeat P2b/P2c for each change and
list them all in the feature-map row.

### P3. Resume and status updates

Planning is resumable. On every start, before anything else:

1. Run `openspec list --json` and read `root`.
2. If `openspec/vision.md` is missing, begin the kickoff (P1).
3. Otherwise read the file and `## Plan-Status`; resume at `next-action` and
   verify the recorded state against `openspec list --json` and the mission
   files. Reconcile a stale entry to what actually exists, then continue.

Set `phase: paused` and an accurate `next-action` whenever you stop for the
human. Never restart exploration for a feature already recorded as explored
and change-created.

### P4. Final sort before the run

After all features have changes assigned, do exactly one sort pass:

- Re-read all proposals, specs and tasks and the milestone criteria.
- Check dependency order and that each version is a usable slice.
- Declare dependencies on the mission change bullets:
  `- data-pipeline (after: spike-api)`. When a dependent change may
  run while its prerequisite still waits for a human, list that prerequisite
  under `human-ok`:
  `- data-pipeline (after: spike-api; human-ok: spike-api)`.
  A bullet without an annotation keeps the document order. Never declare a
  dependency cycle.
- Assign a runner to every change and write it on the same bullet:
  `- spike-api (runner: claude-opus)`. Resolve each change's task role through
  `[roles]` (`plan`, `apply`, `review`, `boss`); the additive `[jobs]` selectors
  remain only for the job API. Write the resolved runner name, not the role. A
  role without a configured runner is a planning question: ask the operator
  before the charter closes, never resolve it during the run. An existing
  `runner:` bullet the operator chose is kept; report a differing role instead
  of replacing it. Research,
  legal text and evaluations use `claude-sonnet`; licenses, regulatory/legal,
  privacy and other expensive-error domains use `claude-opus`; primarily code
  uses the default runner (no annotation). Apply-only work that suits an ACP
  agent uses an `opencode-*` runner such as `opencode-deepseek`, whose
  permissions come from its `policy` and the global OpenCode configuration;
  the native `opencode` runner stays for `boss session`. An ACP runner cannot
  host `boss session` and is rejected with `acp_session_unsupported`, so a
  change that needs an interactive session keeps a native runner. A change planned as an independent second review gets a
  runner of another model vendor than the change it reviews; record both
  vendors in the charter. If no runner of another allowed vendor exists, report
  the gap and do not label the review independent. A mixed change uses the
  runner of its dominant part or is split into two changes. The runner names
  must exist under `[runners]` in `boss.toml`; `boss mission next` starts the
  change with that runner.
- Assign locks to every change on the same bullet:
  `- spike-api (runner: claude-opus; touches: src/api, deps)`. List the source
  paths or directories the change will edit and the shared resources it uses
  (`deps`, `test-env`, `port:<n>`, `db:<name>`). Use `touches: none` for an
  isolated change; omit `touches:` only while uncertain, which makes the change
  exclusive and serial. Locks match exactly or by path prefix when both sides
  contain `/`, and a missing declaration keeps the change serial. The final
  sort may add or adjust annotations but never rewrites artifacts.
- Move changes between mission change lists only:
  `boss mission add <new-version> <change> --project <p>` and
  `boss mission rm <old-version> <change> --project <p>`.
  Re-add a changed bullet to record its dependency annotation.
- Do **not** rewrite a change's artifacts in this pass. If an artifact is
  genuinely wrong, return to P2 for that feature.
- Update `## Milestones` and the feature map's milestone column.

Then set `phase: charters`, `next-action: close charter v1`.

### P5. Close the charter of every mission

Run this for each mission in version order. Edit
`openspec/missions/<version>.md` and fill every section:

- `## Goal` – what exists when this version is done.
- `## Non-Goals` – what this version explicitly does not do.
- `## Constraints` – technical and process limits that hold during the run.
- `## Build Environment` – where code is built/tested, the Mac/remote station
  and how it receives work.
- `## External Review` – which checks run outside the agent, the external
  station and the reporting format.
- `## Marker Policy` – the human and external-verification markers used here.
- `## Commit Policy` – `explorer` or `agent` and the reason.
- `## Runner Policy` – a table with one row per runner the mission uses:
  runner, model, effort, provider, billing class (`free`, `metered`, `quota`),
  per-apply limit and the data classes that may go to that provider. Every
  metered runner needs a limit and an amount in the Spending / API cost row of
  `## Authorization`; a metered runner without that amount keeps the charter
  gate closed. Name the planning runner as the `plan` role in `[roles]`
  (`plan = "plan-gpt"`); the runner carries `variant = "xhigh"` (or a
  `model#variant` value) and `agent = "boss-plan"` for the plan tab. The
  additive `boss job` API keeps its `[jobs.plan]` selector/agent separately.
  Name the independent-review runner here as the `review` role on another
  vendor than the applying model (for example `review-gpt` on
  `openai/gpt-6.2-sol` against a DeepSeek apply), or record the gap if no such
  runner exists. Use `boss model list` and
  `boss doctor` to check the values against `boss.toml`.
- `## Start` – `start_after: <slug> (waiting_human|done)` when this mission may
  run beside its predecessor; otherwise "independent".
- `## Authorization` – one row per category with `granted`, `denied` or
  `bounded` in the decision cell and a concrete bound in the third cell.
  Prefer `denied` or `bounded` over a broad `granted`. An empty decision cell
  keeps the gate closed. A paid (metered) model and every trial run need their
  own amount here; a metered runner without an amount is not authorized.
- `## Stop Conditions` – normally `mission_complete`, plus the
  `waiting_human` handoff when only marked human tasks remain, plus any red
  line that forces the run to stop.
- Record the human-task markers and the handoff form in `## Constraints`: the
  configured `[missions] human_markers`, that parked changes are handed over
  with their tasks and acceptance criteria, and that the run never waits for
  the human.
- Record the runner assignment rule in `## Constraints`: resolve each change's
  role through `[roles]` for the plan/apply/review tabs (`[jobs]` only for the
  additive job API); `claude-sonnet` for research, legal text and evaluations;
  `claude-opus` for licenses, regulatory/legal, privacy and other high-cost
  error domains; the default runner for code; a second review uses another
  vendor. Name the `[runners]` entries this mission uses. Record the commit
  policy too: `commit = "explorer"` means only the Explorer commits; use
  `commit = "agent"` only when the charter explicitly allows the apply to
  commit.
- `## Open Questions` – every question that could change the assignment while
  the mission runs. Resolve each one and write it as `- [x] <question> ->
  <resolution>`. Do not resolve questions in a way that needs a mid-run answer;
  a question that cannot be settled belongs in a change, not in the run.
- `## Plan` – keep `planning: planned` and `reconcile: explore` (all artifacts
  are already created in Phase PLAN; reconciliation still explores before each
  dispatch). If this mission may start while an earlier one is still parked,
  add `start_after: v1 (waiting_human)` (or `done`); `mission next` returns
  `mission_waiting` until that state is reached.

A charter is closed only when every question is `- [x]`, every
authorization row has a decision, and no metered runner lacks a limit or an
authorization amount. Verify with:

```bash
boss mission status v1 --project <name|path>
```

The status must show the charter gate as open, not `charter_open`. If it still
reports `charter_open`, fix the doc and check again; never dispatch with an
open charter. After all missions are closed, set `phase: plan-complete` and
`next-action: run v1`.

### P6. Hand off to RUN

Summarize for the human: the vision, the feature map, each mission's changes,
and the charter gate state. Then start Phase RUN (below). Do not apply code
during PLAN.

## Phase RUN

<!-- shared:run:begin -->
### Run-only entry

The user may invoke this skill for a single existing change without a plan.
In that case skip PLAN and `openspec/vision.md` entirely:

1. Select the change (`openspec list --json`, or the name the user gave).
2. Check `openspec status --change "<name>" --json`; if required artifacts are
   missing, create them with `openspec instructions` and validate.
3. Ask the open design questions once, with a recommendation each, and wait for
   explicit approval. A pure error fix with one obvious solution needs no
   question – say in one sentence why nothing is open.
4. Run the single-change loop: dispatch, wake, review, fix or finish. No
   mission, no milestone, no final sort.

After the change is finished, stop and offer archiving.

### Mission order

Read the mission files (or `openspec/vision.md` when it exists) and process
missions in version order: **v1 -> v2 -> v3**. Never start a later version while
an earlier one has unfinished changes unless the mission docs explicitly say
they may run in parallel (they normally do not).

For each mission, the loop is:

```text
boss mission next -> dispatch -> wake -> review -> retrigger/finish -> reconcile -> next
```

### Session start

At the start of a RUN session, before the first dispatch:

```bash
boss inbox                         # recover a wake lost earlier
boss wait --all                    # scoped to this project/workspace; --all-projects for all
boss recover                       # after a reboot: heal stale workspaces, restart waiters, report dead ACP applies and retrigger notes
boss doctor --project <name|path>  # read-only preflight; --fix only safe repairs
```

`boss recover` compares each apply/sidecar boot id with the current boot,
heals stale workspace ids, restarts native waiters, marks dead ACP supervisors
and prints the explicit `boss retrigger <change> --note "..."` next step when
the worktree has uncommitted work; it never retriggers or deletes work itself.
The first read-only boss command in a workspace also safely heals a nameless
Explorer pane; `boss doctor` reports stale workspace ids (`workspace_ids`) and
boot mismatches (`boot_recovery`).

Then check the mission charter with `boss mission status <slug> --project <p>`.
If it reports `charter_open`, do not dispatch: resolve the charter first, and
only then continue.

### Named agents and session profiles

Planner, apply and review agents are named in `[agents.<role>.<name>]` and a
profile in `[profiles.<name>]` maps each role to one named agent. The global
`boss.toml` is shared by every session and must not be edited to pin one
session's model set; select a profile with `--profile <name>` or
`BOSS_PROFILE=<name>` instead (and `boss session --profile <name>` exports it
to the tab it starts); `--profile` wins over the environment. Resolution order
is explicit `--runner`, change/mission `runner:` bullet, the profile agent,
`[roles]`, then `default`; selecting a profile never modifies `[roles]`.
`boss status --json` reports the active `profile` and the resolved agent for
each role, including in the aggregate object when no apply is recorded. An
A project can carry its own default profile in table form (a legacy string
project path still works):

```toml
[projects.whoop4all]
path = "~/work/whoop4all"
profile = "w4a"
```

Resolution order is explicit `--runner`, change/mission `runner:` bullet,
explicit `--profile` or `BOSS_PROFILE`, the project default profile, profile
agent, `[roles]`, then `default`; the project profile beats `[roles]` and an
unknown or malformed profile fails before any claim, journal/state write or
early return. Retrigger and resume keep the recorded apply runner and refuse a
profile that resolves apply elsewhere with `profile_runner_conflict`.

An optional `agent` field selects the native OpenCode or Claude agent profile
passed as `--agent`. An OpenCode review must use the `boss-review` profile (any
other OpenCode review agent fails with `review_agent_invalid`); a Claude review
may name a configured Claude profile. An ACP runner ignores the tab `agent`
field. Tags are canonical lowercase letters, digits, `_` and `-`, unique within
a role.

Several planners or reviewers can run for the same scope or change. A named
agent's tag (default: its key) keys the identities: plan tab, agent and sidecar
use `plan-<tag>--<scope>`, review tab, agent and sidecar use
`review-<tag>--<change>`, and review reports are
`reviews/<sha>-independent-<tag>.json` and `.md`. The double-hyphen separator
keeps tagged and untagged identities distinct. An explicit `--runner` uses the
runner name as its tag; that tag must be canonical and must not equal another
agent tag for the same role. Start each reviewer with its named agent
(`--profile <name>`) and read each tagged report file; a start without a tag
keeps the old untagged names and report paths.

```toml
[runners.plan-deepseek-tab]
kind = "opencode"
model = "deepseek/deepseek-flash"
variant = "max"
agent = "boss-plan"

[runners.review-deepseek-tab]
kind = "opencode"
model = "deepseek/deepseek-flash"
variant = "max"
agent = "boss-review"

[runners.deepseek-apply]
start = "acp"
command = "opencode"
model = "deepseek/deepseek-flash"
effort = "max"
mode = ""
policy = "allow"
isolate = false
apply = "/opsx-apply {change}"

[models."deepseek/deepseek-flash"]
provider = "deepseek"
vendor = "deepseek"
billing = "free"

[agents.plan.deepseek]
runner = "plan-deepseek-tab"

[agents.review.deepseek]
runner = "review-deepseek-tab"

[agents.apply.deepseek]
runner = "deepseek-apply"

[profiles.deepseek]
plan = "deepseek"
review = "deepseek"
apply = "deepseek"
```

For a native DeepSeek review tab, add the `[roles.review]` entry, the
`review-deepseek-tab` runner and its explicit model vendor to your own
`boss.toml` (the runtime never edits it):

```toml
[roles]
review = "review-deepseek-tab"

[runners.review-deepseek-tab]
kind = "opencode"
model = "deepseek/deepseek-flash"
variant = "max"
agent = "boss-review"

[models."deepseek/deepseek-flash"]
provider = "deepseek"
vendor = "deepseek"
billing = "free"
```

Without `vendor = "deepseek"` the review vendor lookup reports
`unknown_vendor`; a DeepSeek review against a DeepSeek apply reports
`gap: "same_vendor"` rather than an independent review.

### Codex native runners

`kind = "codex"` is a Herdr-native runner for apply, `boss session`, plan and
review tabs: every start passes `--kind codex` and never uses ACP. The shared
start builder maps `model` to `--model <value>`, `effort` to
`--config model_reasoning_effort=<value>` and optional `profile` to
`--profile <value>`, passes explicit `args`, and adds
`--dangerously-bypass-approvals-and-sandbox` unless `args` already carries an
explicit sandbox, approval or bypass flag (`--sandbox`/`-s`,
`--ask-for-approval`/`-a`, `--approve-for-me` or the bypass flag itself);
explicit flags win and are never duplicated. Runner validation rejects a
duplicate `--model`/`-m`, `--effort` or `model_reasoning_effort` in
`--config`/`-c`, or `--profile`/`-p` flag in `args`.

Codex OpenSpec spellings are `$openspec-explore`, `$openspec-propose` and the
apply template `$openspec-apply-change {change}`. A Codex plan prompt MUST
BEGIN with `$openspec-explore`; `/opsx-explore`, `/opsx:explore`,
`/opsx-propose` and `/opsx:propose` are rejected with `plan_prompt_engine`.

Subscription-backed Codex models use `billing = "quota"`, dispatch without a
pre-prompt confirmation, and are confirmed from the read-only, bounded Codex
session/thread record (bound to the Herdr agent session id when available)
after the first answer. A readable record reports `confirmed` or `mismatch`;
a missing, unreadable or unknown-shape record reports `unverifiable`, never a
fabricated `confirmed`, and a quota apply continues with the model labelled
`unverifiable`. A `billing = "metered"` native Codex model is refused with
`model_confirmation_late`.

Codex has no `--disallowedTools` equivalent or command-pattern deny list:
`policy_check` reports an empty deny list as `off` and a non-empty Codex deny
list as `unavailable` with a hint naming bypass mode and that missing deny
list, never `enforced`. `boss doctor` checks the Codex CLI on `PATH`, the
Herdr `codex` integration (`codex: current`) and the bypass boundary read-only,
and never writes `~/.codex/config.toml`. `./install.sh` installs
`herdr integration install codex` and fails with an update hint when
`codex: current` is not reported.

### OpenCode V1 and V2

Boss detects the installed OpenCode major version and selects the runner mode:

- **V2** runs one shared background server. Boss adds the native `--auto` flag
  when the runner's `args` is absent or empty and does not set
  `OPENCODE_CONFIG_CONTENT`. Never tell an operator to patch a per-tab
  environment on V2: the shared server reads it, so it cannot scope permissions
  to one apply tab.
- **V1** keeps the existing inline permission default when the runner has no
  explicit `env`. Its behavior is unchanged.

Explicit `args` and `env` always win. The dispatch/session JSON and apply state
carry `opencode_version` and `permission_mode` (`auto` on V2, `inline` on V1 or
an unknown version); `boss status` shows both. An unknown version warns and
keeps the legacy V1 path instead of assuming V2.

For V2 troubleshooting, `boss doctor` is the source of truth about
permissions: it reads the effective config with `opencode debug config` (falling
back to `opencode api get /api/config`) and names broad shell/edit/read/
external-directory deny rules or a runner whose explicit `args` omit `--auto`.
If an apply starts but Herdr cannot report its state, run
`herdr integration status` and require `opencode: current`; the installer needs
opencode integration v13 or newer. Re-run `./install.sh` after updating Herdr.

### ACP runners

A runner with `start = "acp"` (`opencode acp`) is driven by the bundled
`boss-acp` supervisor instead of a Herdr-native agent. Dispatch starts the
supervisor detached and creates the tab only as a transcript view; never send
keystrokes to it, never read its pane for state, and do not call
`herdr agent wait` for that apply. `boss status` reports the ACP phase
(`working`, `blocked`, `idle`), the runner, model, mode and last stop reason,
plus `acp.last_update` (the last message text or tool activity, not a streamed
token), `acp.stalled` and `pending_permissions` (every pending request with its
tool-call id, command and options; `pending_permission` is the first entry as a
compatibility alias). The aggregate `boss status` uses the same liveness
rule as the per-apply view (the supervisor pid), so a live supervisor is never
printed as `waiter: DEAD`.

An ACP runner is apply-only: `boss session` rejects it with
`acp_session_unsupported`. There is no hidden native path, and a change that
needs an interactive session belongs to a native runner. The supported knobs
are `command`, `model`, `effort`, `mode`, `policy`, `deny` and `apply`; `args`
and `env` are native-only and have no effect on an ACP child. An OpenCode
runner uses `mode = ""` and `isolate = false`. The supervisor
sets the model first and the effort (ACP category `thought_level`) after it,
reads both back from the returned configuration and sends no prompt until they
match the declared values. It repeats that confirmation before every prompt and
after `session/load`, so a retrigger or resume cannot drift silently.
`boss model check <runner>` probes the same configuration a dispatch uses and
sends no prompt.

Permissions follow the runner policy. `policy = "ask"` leaves an unmatched
request pending and wakes you with `blocked`; every pending request is queued by
tool-call id, so `boss status` may list several. One blocked transition wakes
you once, and that wake names the number of pending requests and their ids.
Answer one with `boss answer <change> <option> --tool-call <id>` (the option
ids and ids are shown by `boss status`), or cancel every queued request with
`boss interrupt <change>`. With exactly one pending request the option alone is
enough; several without an id are refused as `ambiguous_pending`. An applied
`deny` rule rejects a request before the tool runs.

An automatic allow always uses the agent's allow-once option; it never creates a
persistent agent-level grant. If the agent offers none, the request stays
pending and the supervisor logs why. An Explorer `allow_always` answer means
"for this apply": the supervisor stores it in `acp.apply_allows`, sends
allow-once to the agent for every matching request and keeps the grant for the rest of the apply.
Nothing is written to the global agent permission store.

`allow_always` is an agent-level grant in the agent's own model: it applies to
every later session of that agent. The runner maps your answer to the
apply-scoped `acp.apply_allows` above and never creates one. OpenCode's
`opencode.jsonc` permission setting is the outer boundary: a broad
`"permission": "allow"` lets tools run without a request, while the ACP `policy`
and `deny` gate only the requests OpenCode actually sends. `boss doctor` reports
that boundary.

An OpenCode ACP runner uses the user's global `~/.config/opencode` and
`~/.local/share/opencode`; `isolate = true` is rejected and `boss` creates no
per-apply profile or permission store. A supervisor restart and a resume reuse
the same global configuration. `boss doctor` reports the effective OpenCode
permission configuration and never reads a separate permission store.

The global configuration is not a filesystem sandbox. Shell, write and edit
still run with the user's OS permissions on every path that user can reach.
Only an OS sandbox (a container, a sandboxed unit) or a separate user confines
them, and the worktree does not: it only keeps parallel applies out of each
other's index.

A turn is bounded. `BOSS_ACP_TURN_TIMEOUT_S` (default 7200 s) ends a turn that
never answers: it records `turn_timeout`, sends `session/cancel` and wakes you.
`BOSS_ACP_STALL_S` (default 1800 s) wakes you once with `stalled`, the last
activity and the age when a `working` turn makes no transcript progress;
`acp.stalled` is set, and the flag clears on the next transcript entry. A
`blocked` turn is never a stall. `stalled` alone is not a failed apply: read
`acp.child_alive` and `acp.reader_alive` first. A live child with a live reader
may be running a long command; a reader that is gone means `boss retrigger`.
Both values are above the longest expected command; raise them for a longer
suite instead of disabling them.

A lost transport is not a timeout. When the protocol reader stops while the
child still runs, the turn ends as `transport_lost`,
`acp.transport_lost_reason` names the cause, and the wake says whether the child
and the reader are alive. The boss is woken once. A `boss retrigger` after a
lost end stops a child that still runs, resumes the recorded session when the
agent offers it, and otherwise opens a new session in the same worktree; no
uncommitted file is touched and the command is not refused with `turn_active`.

`boss interrupt` uses `session/cancel`, never keys; it closes the ACP apply tab
by default and `--keep-tab` preserves it for inspection. The state and worktree
stay readable, so a later `resume`/`retrigger` reuses a live tab or creates a new
one. `boss finish` closes the ACP session and ends the supervisor within its
shutdown budget, even when the prompt is unanswered; no supervisor, socket or
heartbeat file is left. `boss resume`
calls `session/load` when the agent advertises it, and an
`unresumable` result means use `boss retrigger` for an explicit new session. The
apply prompt hands the change to the OpenSpec CLI workflow
(`openspec instructions apply --change <change> --json`); an ACP agent does not
execute the editor-specific `/opsx-apply` recipe. A native or job apply prompt
starts with the engine's `/opsx-apply` command instead.

A dispatch runs the installed runtime, never the repository branch you are
reading. After a merged runtime change, run `./install.sh` from the merged base
and check `boss --version` before the next ACP dispatch. Never run the installer
from an unmerged change worktree: it replaces the live runtime with branch code.
The apply state must show
`transport: "acp"`, the runner's `acp.model` and `acp.mode: null`; otherwise the
dispatch came from an older runtime and keeps the old behaviour, including
world-readable transcripts and no permission queueing.

The transcript and the supervisor log are created with mode `0600` because they
contain full commands and tool output. A transcript stays until the operator
removes it: `boss finish` deletes the state but keeps the
transcript as the evidence for the apply. Cleanup is an operator decision; no
retention policy is implemented.

### Model errors

The runtime refuses or stops an apply when the model cannot be guaranteed. Never
override the runner, substitute the default runner or another model, raise a
limit, or retrigger into a different model. Journal the failure, leave the
change undispatched (or park the stopped apply), continue with changes that do
not depend on it, and hand the decision to the operator at the end.

| Error or stop | Reaction |
| --- | --- |
| `model_unpinned` | Add `model` to the runner or use a pinned runner; journal which one |
| `model_uncataloged` | Add a `[models]` entry (provider, billing, limit) before dispatching again |
| `model_not_offered` | The agent does not offer the declared model; pick a runner whose model it offers, or fix the catalog |
| `effort_not_offered` | The agent offers no such effort for that model; fix the runner or catalog |
| `model_mismatch` | The agent reports another model or effort. Review the kept work; do not retrigger with another model without the operator |
| `model_confirmation_late` | A metered model needs a transport that confirms first; use an ACP runner, or declare a Codex subscription model as `billing = "quota"` |
| `model_fallback_configured` | Remove the agent-side fallback flag; a missing model must fail |
| `model_limit_missing` | Set `limit_usd` or `limit_tokens` for a metered model |
| `model_untried` | Run the authorized `boss model trial <runner>` first |
| `provider_not_allowed` | The project does not allow the model's provider; a provider change is a charter decision |
| `invalid_runner_model` | The runner selects a model, effort or profile twice (including Codex `--config model_reasoning_effort` and `--profile` flags) or names an invalid effort/profile; fix `boss.toml` |
| wake `mismatch` / `cost_limit` | Review the kept worktree; retrigger only after an explicit decision, never with another model and never by raising the limit without authorization |
| `provider_credit_exhausted` | Provider credits are exhausted; no automatic retrigger. Decide with the operator and pass `boss retrigger <change> --confirm-provider-credit` only after explicit approval |

After a `wake mismatch` or `model_unverifiable`, the native waiter may be muted
(`model.mismatch_reported: true`, reported as `muted` in `boss status` and
`boss wait`). Transition rule for a muted waiter: read `model.mismatch_reported`
from `boss status <change> --json`; if it is true, wait once on the agent pane
(one `herdr agent wait` (bounded) - the single allowed wait for a named delivery
gap) or hand the decision to the operator. The runtime clears the flag when the
agent enters a new working phase; `boss wait <change>` acknowledges it and
clears the flag so the next settle wakes.

### Start failures

When a native start fails (`agent_not_ready` or a failed tab start), read the
error's `pane_tail`, `dialog`/`remedy` and raw `herdr_error` first before
retrying. Causes of `agent_not_ready` are: exhausted weekly quota, the Claude
bypass-permissions warning, the Claude folder-trust dialog, and a missing
binary or authentication. The runtime does not detect quota itself, so the
quota message stays visible in the pane; do not retry the same quota or switch
runners without an explicit operator decision.

Known Claude start dialogs name the remedy and are never confirmed automatically:

- `Bypass Permissions mode` -> set `skipDangerousModePermissionPrompt = true`
  in `~/.claude/settings.json`.
- `Do you trust the files in this folder?` -> trust the project or worktree
  root by setting `projects.<path>.hasTrustDialogAccepted = true` (JSON:
  `projects["<path>"].hasTrustDialogAccepted = true`) in `~/.claude.json`.

`boss doctor` reports missing bypass or trust settings as read-only warnings
for every native Claude runner that uses `bypassPermissions`, and
`boss model check <runner> --start` starts a native runner in a throwaway tab,
returns `ok`/`blocked`/`fail` with `pane_tail`, `dialog`, remedy and `argv`,
sends no prompt and closes the tab.

### The mission loop

1. **Reconcile before each dispatch.** After a change finished or was parked
   (and before the next `boss mission next`), run:

   ```bash
   boss reconcile <slug> --project <name|path> --json
   boss mission next <slug> --project <name|path> --dry-run
   ```

   Read the assembled context (charter, remaining changes, backlog, inbox,
   journal) and the dry-run result. Actually read the affected code and the
   applied result. Sharpen the remaining proposals/specs/tasks that no longer
   hold – with `openspec instructions` and `openspec validate`, never by
   editing project source. Then record the handshake for exactly the change the
   dry run selected:

   ```bash
   boss reconcile <slug> --project <name|path> --done <change>
   ```

   `mission next` returns `reconcile_required` when the marker is missing or
   older than the latest mission finish/park. `--skip-reconcile` bypasses it
   only with an explicit reason and writes a journal entry. The pass asks no
   questions: when a charter assumption broke, write a
   `[charter-assumption-broken]` entry with `boss journal` and continue in the
   most conservative in-grant path.

2. **Start the next change.**

   ```bash
   boss mission next <slug> --project <name|path>
   ```

   React to the result:
   - `charter_open` -> stop this mission, fix the charter, report; do not
     dispatch.
   - `mission_complete` -> continue with the next version.
   - `waiting_human` -> report the bundled handoff (each parked change with
     its open human tasks and acceptance criteria) and end this mission. Do not
     report `mission_complete` and do not wait.
   - The runner comes from the change's `runner:` bullet; do not override it
     with a manual dispatch. An `unknown_runner` error means the name is not in
     `[runners]`, not that the default should be used.
   - `change_not_ready` -> create the missing artifacts named by the result
     with `openspec instructions` (proposal, specs, design, tasks), validate,
     then call `next` again.
   - `change_invalid` -> fix the validator finding in the change artifacts with
     `openspec instructions`, run `openspec validate --strict`, then call
     `next` again.
   - `executer_busy` -> an apply is already running; end your turn and wait for
     the wake. Do not poll.
   - The dispatch result carries `policy`: `enforced` or `verified` means the
     runner denies the destructive commands an apply never needs, `missing`,
     `unavailable` or `off` means it does not (a Codex runner in bypass mode
     reports `unavailable` for a non-empty deny list because it has no
     command-pattern deny list, and `off` for an empty list). Journal that once
     per run and continue - never stop for it, and never treat it as a charter
     decision.
   - The dispatch result also carries `model`. Read its `status` before you
     report anything: `confirmed` may be named as fact together with runner,
     model, effort and billing class; `pending`, `unpinned`, `unverifiable` and
     `unknown` must be labelled as such (for example "declared, not yet
     confirmed"). For a native runner the confirmation happens after the first
     answer: end your turn and rely on the wake, do not poll. A `boss.toml`
     change does not reach a running apply: the running apply keeps its
     frozen declaration, so a different declared model requires a new dispatch
     (a retrigger clears the mismatch report and re-evaluates the gate only
     when the runner model changed).
   - dispatched -> end your turn. The waiter wakes you when the apply settles;
     never poll `boss status`.

3. **On wake: review.** The wake prompt carries the change, the project, the
   state (`done` or `idle`) and the apply's last output. Run `boss inbox`
   first. Then:

   ```bash
   boss review <change> --project <name|path> --json
   ```

   Run the review checks in the embedded procedure below. A green diff and
   checked-off tasks are not enough; verify external claims, runtime state and
   any verification that was deferred to "later" or "by a human".

4. **Fix or finish.**
   - Problems: update proposal/specs/design/tasks in the target project with
     the OpenSpec instructions and validate, then
     `boss retrigger <change> --project <p> --note "<what to fix>"`. For a long
     ACP follow-up round, add `--fresh-session` to start a new ACP session in
     the same worktree (preserving the old session id under
     `.acp.previous_sessions` and keeping cost accounting). A fix that changes
     the design goes through one explicit clarification round first; a pure
     review fix does not.
   - Only marked human tasks left: `boss park <change> --project <p> --note
     "<what the human must do>"`, then journal the handoff and continue with
     the changes that do not depend on it. Do not retrigger, do not use
     `finish --force`, and do not call the change finished.
   - Green: `boss finish <change> --project <p>` and record a durable lesson
     with `--lesson` when the review verified one.
   - Blocked: read the visible dialog; accept a consent/permission dialog;
     otherwise choose the conservative, reversible option, journal it, and
     continue. If no safe choice exists, `boss finish <change> --force`,
     journal the open question, and turn the remaining tasks into a follow-up
     change.

5. **Repeat.** After `finish` or `park`, run `boss mission next` for the
   mission's next change (step 1/2 above). After `mission_complete`, move to
   the next version. After `waiting_human`, hand the bundle to the human and
   end the mission; resume it later with `boss resume` or checked-off tasks.
   After the last version, report completion or handoff and offer archiving.

### Parallel slots

`[missions] max_parallel` (default `1`) caps how many applies run at once;
`BOSS_MAX_PARALLEL` overrides it for one process. Above `1`, every apply uses
the worktree lifecycle and a base-checkout dispatch is refused with
`worktree_required`.

Fill free slots instead of dispatching one change and waiting:

1. Call `boss mission next <slug> --project <p>`. While it returns `started`,
   call it again; each call selects and starts one change.
2. Stop filling on `parallel_limit`, `no_startable`, `waiting_human`,
   `mission_complete`, or a non-null `resource_warning` in the dispatch result.
   A resource warning stops new starts only; running applies continue.
3. End the turn and wait for a wake. Drain `boss inbox`, review each finished
   change, finish or retrigger it, then refill the slots.
4. At `max_parallel = 1` this is the existing serial path: dispatch once and
   wait for that change's wake.

`boss mission next` names blocking holders in `no_startable` and reports
`parallel_limit` with `current`, `max` and `slots_free`. Declare `touches:` on
mission bullets (`touches: none` for an isolated change); a missing declaration
stays exclusive. `boss mission status` shows the slots.

### Worktree applies

An isolated apply runs in a git worktree outside the project tree, on branch
`boss/<change>`, in its own Herdr workspace. Choose the mode with
`[missions] worktrees = "auto"|"always"|"never"` (default `auto`) in
`boss.toml`, or per command with `--worktree` / `--no-worktree` on
`boss dispatch` and `boss mission next`. `auto` keeps the base checkout at a
serial limit and isolates every apply when `max_parallel > 1`; `always` and
`--worktree` isolate at any limit.

Before the first isolated dispatch, commit the plan on the base branch:

```bash
boss plan commit <change> --project <name|path>
```

It commits only `openspec/vision.md`, `openspec/missions/` and
`openspec/changes/` (`status: committed` with the commit id, or `clean` when
already committed) and never touches code. An uncommitted plan returns
`plan_uncommitted`; a dirty base outside `openspec/` returns `base_dirty`. Fix
the named paths before dispatching.

The run then dispatches as usual. The state stays keyed by the base project and
change and records the worktree path, branch, worktree workspace, base commit
and merge state. `boss review` reads git, tasks, `openspec validate` and the
test command from the worktree; the mission and plan stay in the base. The base
checkout must stay unchanged by the apply.

On green, `boss finish` merges the worktree branch into the base
(`--ff-only` at `base_head`, otherwise `--no-ff`), runs the configured or
detected test command on the merged base, then closes every tab of the worktree
workspace, removes the worktree, deletes the branch and the state. On a conflict it aborts the merge,
keeps worktree and state and returns `merge_conflict` with the paths. A red
integration test keeps the state with `merge_state=test_failed` and
`merge_test_failed`; fix on the base and run `boss finish` again. A test that
exceeds the project's budget keeps the state with `merge_state=test_timeout`
and reports `merge_test_timeout` with the budget and log path; raise
`[tests.<project>].timeout_s` (or `BOSS_REVIEW_TEST_TIMEOUT_S`) and run
`boss finish` again - the merge is skipped and only the test reruns. Under
`explorer` the worktree must be clean and the Explorer commits the reviewed
change paths there first; under `agent` verify the commits. `--keep-worktree`
merges and tests but keeps the worktree, branch and state (`kept=true`,
`merge_state=done`); `--no-merge` closes the apply tabs and keeps them without a
finish event; `--discard` secures the branch as `park/<change>-<timestamp>` and
then removes worktree, branch and state so the next dispatch starts clean. A
later `finish` cleans up either kept path. Every path closes every tab of the
worktree workspace and leaves unrelated base tabs untouched.

`boss park` keeps the worktree and branch. `boss resume` reuses them and starts
a fresh agent in the same worktree; `boss retrigger` continues in place, or
starts a new agent there when the old one is gone. A missing worktree fails with
`worktree_missing`; never fall back to the base checkout. `boss doctor` reports
missing worktree paths, conflicted, test-failed or test-timeout states,
uncommitted change dirs, orphaned worktrees, a dirty base and an uncommitted
plan. `boss doctor --fix` also closes orphaned apply tabs for the worktrees it
removes, reports each closed tab, and leaves unrelated base tabs untouched.

### Tests and the suite lock

Apply agents run the project tests through `boss test <change> --project <p>`
instead of `./tests/run.sh` or another raw test command; the apply prompt says
the same. Other heavy work (builds, filtered tests) runs through
`boss run-locked -- <command>`, which shares the same host-wide lock queue.
Run tests synchronously and do not leave background test processes behind;
stop any test process before ending the turn. The Explorer uses
`boss test <change> --project <p>` for its own suite runs so it shares the lock
with apply agents, `boss review` and `boss finish`. One host-wide `flock` suite
lock (or up to `[tests] max_heavy_runners` slots, default 1) guards boss-managed
heavy runs; waiters queue in FIFO order with their position, a same
project+change+SHA+command run is awaited and its result adopted instead of
running twice, and a wait past `BOSS_SUITE_LOCK_TIMEOUT_S` returns `suite_busy`
without merging or marking a test failed. `boss test --json` keeps stdout pure
JSON; lock notices and streamed command output go to stderr. A configured
command or relative script that does not exist reports `test_command_missing`,
never a red timeout. On a fast server the operator can switch the lock off
with `[tests] suite_lock = false` or `BOSS_SUITE_LOCK=off` (the environment
wins; `on`/`1` forces it on).

`openspec/journal.md` and `openspec/lessons.md` are boss-owned: a dirty journal
or lessons file does not block plan/worktree-dispatch/finish dirty gates, while
every other `openspec/` edit still blocks. `boss plan commit` remains the
commit path for them.

### Caller identity and wake targets

Boss verifies the caller before every write command (`claim`, `dispatch`,
`mission next`, `retrigger`, `resume`, `park`, `finish`, `answer`): the
`HERDR_PANE_ID` pane must be alive, belong to a non-empty `HERDR_WORKSPACE_ID`,
and have a cwd related to the calling process. A stale inherited environment
fails with `caller_pane_mismatch` and records nothing; the error names the pane
found by walking the process ancestry. Never edit `HERDR_*` variables or the
apply state by hand. Rerun the command with `--as <pane|agent>`, or repair a
running apply with `boss retarget <change>` (it defaults to the verified
caller). `boss retarget` is state-only: it changes only the apply's dispatcher
fields and event; it never claims, renames or writes a workspace registry.
`boss claim --as` is the separate registry repair. Read-only commands
(`status`, `review`, `wait`, `doctor`) still work with a stale environment and
`boss doctor` reports it.

A claim on a pane that already carries a different living registered boss name
is refused with `boss_exists` unless `--force` is explicit. Auto-claiming
commands never force it. Statuses are honest: `already_claimed` means nothing
changed, `claimed` means a previously unnamed pane was registered, and
`renamed` means the pane name or registry value changed.

The wake order is unchanged: recorded dispatcher -> workspace boss ->
`BOSS_AGENT_NAME`. The dispatcher is only woken when it is alive, either in the
apply's workspace or explicitly recorded as cross-workspace
(`boss_cross_workspace`), and its recorded cwd is related to the apply project
or explicitly recorded as cross-project (`boss_cross_project`). A verified
dispatch from another workspace or project records the corresponding flag and
returns a warning. A workspace boss with a known unrelated cwd is filtered the
same way. `boss status` and `boss review` show the next wake target, every
skipped candidate with its reason (`cross_workspace`, `cross_project`, `dead`,
`moved`), and the last successful or failed wake.

Legacy applies: a state without `boss_cwd` keeps the workspace-only rule, and a
state without `boss_cross_project` reads as false. An old same-workspace apply
whose recorded `boss_cwd` belongs to another project is skipped as
`cross_project`; an old cross-workspace apply without the flag is skipped as
`cross_workspace`. Repair either with `boss retarget <change>` from the right
pane (or `--to <pane|agent>`); never hand-edit the state file.

### Embedded boss run procedure (verbatim)

The following is the boss run procedure, embedded so each skill is
self-contained. It is adapted only where a slash command would load another
skill: plan, propose, apply, archive, sync and update use the real OpenSpec
commands (`/opsx-explore`, `/opsx-propose`, `/opsx-apply`, `/opsx-archive`,
`/opsx-sync`, `/opsx-update` – the OpenCode spellings; Claude Code spells them
`/opsx:explore` … `/opsx:apply`, Codex uses the skill spellings
`$openspec-explore`, `$openspec-propose` and `$openspec-apply-change`, and a
native runner's `apply` template in `boss.toml` carries the one for its tool);
the direct `openspec` CLI remains for status,
gates and validation. All boss command spellings, gates and rules are unchanged.

> **Step 2 (Clarify) is for execution details.** Design questions and the
> assumptions the plan rests on belong to the planning step that produced the
> change: the vision plan phase, or for the boss skill the plan tab running the
> `boss-plan` profile. They are never thought through in the Explorer's own
> seat. In a planned run the charter settles them before the run; in a run-only
> run the plan tab settles them, each with a recommendation, before the
> artifacts are written. Step 2 asks only the remaining
> execution questions once before the dispatch. During a run the autonomy
> policy below applies and the skill never waits for the human.

#### Explorer and Executer

Two roles, one command set: the **Explorer** is this session; an **Executer**
is an apply agent (`apply-<change>`). The Explorer plans, delegates one change
at a time, reviews the outcome and keeps the skills sharp; the Executer only
carries out its one change and reports back. One workspace has at most one
Explorer and at most one active Executer – `boss dispatch` refuses a second
apply in the same workspace with `executer_busy`.

#### Workflow

1. **Plan** – in the target project, not in your session: work there with the
   direct CLI (`cd <project> && openspec …`, e.g. `openspec list`,
   `openspec status`) and the planning commands. Project names come from the
   registry in `~/.config/openspec-boss/boss.toml` (the `[projects]` section).
   For a large task that spans several changes, record the plan as a
   **mission** in the target project – `boss mission start <slug> --project <p>`,
   then fill in the goal and the change order (see Missions).
   Before the run, preflight the environment with `boss doctor --project <p>`
   (read-only; `--fix` creates missing directories and registers the project –
   nothing else. It never runs `openspec init`; it only reports the command). On OpenCode V2, doctor checks the
   effective config from `opencode debug config`; on V1 it keeps the tab
   environment check. V2 dispatches use `--auto` and the shared background
   server, so never "fix" permissions by setting `OPENCODE_CONFIG_CONTENT` in
   a tab. Require `herdr integration status` to report `opencode: current`
   (integration v13 or newer).
   A larger change is explored before it is proposed. In the boss skill,
   `boss plan start <change> --project <p> --prompt "<the question and
   options>"` opens a `plan-<change>` tab in the Explorer's workspace with the
   plan runner; the prompt MUST BEGIN with the engine's explore command
   (`/opsx-explore` on OpenCode, `/opsx:explore` on Claude Code,
   `$openspec-explore` on Codex, which names `$openspec-propose` for the
   following step). A prose instruction to "run the openspec-explore
   skill first" is not enough; hand the question over instead of thinking it
   through here. The vision plan phase explores in P2 itself and does not
   dispatch this prompt.
2. **Clarify** – before the first `boss dispatch` of a new change, or of one
   whose plan is already complete and whose execution details changed: ask the
   human the open execution questions – permissions, environment, data, which
   real case to use – and wait for the answers. Design questions and the
   assumptions the plan rests on (thresholds, markups, scope, which data
   counts, alternatives discarded) belong to the planning step that produced
   the change: the vision plan phase, or for the boss skill the plan tab
   running the `boss-plan` profile, never the Explorer's own seat. Ask with the tool's question
   mechanism and dispatch only after an explicit approval in a separate message
   from the human. A pure error fix with no open choice (an off-by-one with one
   obvious solution) needs no question – say in one sentence why nothing is
   open. A broad delegation ("continue autonomously, deploy to prod") covers
   review, deploy and retrigger after review findings, but does not replace the
   questions before the dispatch. A retrigger that changes the design goes back
   to the plan; a retrigger for pure review findings does not. Execution
   clarifications happen once before a run-only dispatch, never mid-run.
3. **Dispatch** – once all artifacts of the change are ready:
   `boss dispatch <change> --project <name|path> [--runner <name>] [--note "<text>"] [--as <pane|agent>]`.
   In a mission, use `boss mission next <slug> --project <p> [--as <pane|agent>]` instead of naming
   each change: it picks the first startable change that is not `done` and
   dispatches it the same way. Parked changes and changes whose prerequisites
   are not satisfied are skipped; an undeclared dependency keeps the document
   order.
   Use `--note` to hand the apply agent context it cannot know (a real case
   to test against, which tool to use for a check, who reviews). Durable facts
   – URLs, measurements, external formats – belong in the change artifacts
   (proposal/specs/tasks), not in the note; keep the note for what the agent
   cannot learn from the artifacts. Runner-wide expectations, above all
   whether the apply commits its work, belong in the runner's `apply` template
   in `boss.toml`, not in the note. The JSON result contains agent, pane and
   tab. You do not switch into the apply tab; the apply agent works there on
   its own. Every apply prompt ends with a yield instruction: the apply stops
   at the end of its turn and does not wait or poll for a review. An apply
   that is still `working` thus stays silent – if it stays that way longer than
   `BOSS_WAITER_STALL_MS` (default 45 min), the waiter sends you a "still
   working" notice, no action required.
4. **Being woken** – before reporting a settled apply, the waiter checks the
   visible pane footer for running background shells or monitors; while
   `1 shell still running` / `1 monitor still running` is present the apply is
   reported as `waiting_background` in state and no completion wake is sent.
   The waiter reports completion to you as a prompt, e.g.
   `Apply add-auth in ~/work/shop: done. Last agent output: … Next step:
   boss status add-auth`; the agent's last output is already attached, you do
   not have to reconstruct it from logs and diffs. If the prompt arrives while
   you are working, it is queued – handle it after the current turn.
   `done` and `idle` both mean "the apply ended its turn": `done` is the
   explicit completion signal, `idle` means the agent is back at its prompt
   (for example after a yield without a final signal). Neither means the
   change is finished – the review decides that, and you react to both the
   same way. The waiter stays armed: every time the apply agent returns to a
   settled state after being prompted again (`boss retrigger`, `boss answer`,
   or a direct `herdr agent prompt`), you are woken again. If you prompted the
   agent directly and are unsure a waiter is alive, run `boss wait <change>`.
   `boss wait` proves the waiter process lives, not that a wake will arrive.
   After a model mismatch the waiter may be muted until the runtime clears
   `model.mismatch_reported` on the next working phase or `boss wait <change>`
   acknowledges it. When the status reports a muted waiter or another named
   delivery gap, one `herdr agent wait` (bounded) on the agent pane is allowed
   instead of polling; for a muted waiter read `model.mismatch_reported` from
   `boss status --json`, and if it is true, wait once on the agent pane or hand
   the decision to the operator. Every wake is also recorded durably: run `boss inbox` at the start of a wake
   to pick up an earlier wake that was lost, and once per session run
   `boss wait --all` to re-arm waiters orphaned by a restart; it is scoped to this project/workspace, use `--all-projects` only when a global pass is intended. The waiter tries
   the dispatcher first only when it is safe (same workspace or flagged
   cross-workspace, and its recorded cwd related to the apply project or flagged
   cross-project), then the workspace boss, then `BOSS_AGENT_NAME`; a skipped
   candidate with its reason (`cross_workspace`, `cross_project`, `dead`,
   `moved`) and the last wake show in `boss status` and `boss review`.
5. **Review** – `boss review <change> --json` gathers the deterministic
   facts (tasks, `openspec validate`, tests, git) and the friction from the
   event log. Check:
   - `quality.tasks.open == 0`?
   - `quality.validate == "pass"`?
   - `quality.tests.result` is `pass` or `not_run` (not `fail`)? A `not_run`
     means no test command was found or its program is missing – look yourself.
   - `quality.git.commit_policy` is `explorer` or `agent`. Under `explorer`
     the boss expects an **uncommitted** working tree; every commit in
     `quality.git.commits` is also listed in
     `friction.commit_policy_violations`. Under `agent` the apply is expected
     to commit its tested work. `quality.git.changed_files` is the remaining
     working tree either way.
   If a write command answers `caller_pane_mismatch`, use the named pane with
   `--as`; if an existing apply wakes the wrong session or its dispatcher is
   dead, run `boss retarget <change> [--to <pane|agent>]` instead of editing
   state or `HERDR_*` variables. Retarget moves only the apply and never
   repairs the registry: use `boss claim --as <pane|agent>` only when the
   workspace registry itself is wrong, and pass `--force` only for an
   intentional rename of a pane that already carries another registered boss
   name.
   - diff plausible? Read the changed files yourself (in the target project).
   - `summary` (also in `boss status`) is the last agent output – a starting
     point, not a replacement for reading the diff.
   - `friction.retriggers` / `friction.blocked_count` show how bumpy the run
     was – a reason to look closer, not a failure by itself. They are counted
     per apply run (since the last `dispatch`).

   A green diff and checked-off tasks are not enough – the expensive mistakes
   live outside the diff. Also check:
   - **Claims with an outside reference** – URLs, IDs, external formats the
     apply agent could not know – verify a sample yourself. Invented source
     URLs look fine in the diff and in a green test run.
   - **Runtime state** for daemons and services: is the process actually
     running, is the data store filling, what does the log say? A worker that
     never started leaves every task checked off.
   - **Checked off is not done**: a task whose verification is "after N
     minutes/hours" or "by a human" is not done without that proof;
     hand-written fixtures do not count as "from the archive".
   `boss status <change>` still shows the live agent state and the apply tab.
6. **Fix** – if the review finds problems: correct proposal/specs in the
   target project with `openspec instructions` (then `openspec validate`), and
   `boss retrigger <change> [--note "<text>"] [--as <pane|agent>]` – the apply continues in the
   same agent, the context is kept, and the waiter reports the next
   completion. A fix that changes the design, not just the code, goes through
   **Clarify** (step 2) before the retrigger.
7. **Finish** – if the review passes, handle the commit policy first:
   - Under `explorer`, commit exactly the reviewed change paths from the
     working tree, using the text of the apply's completion report as the
     commit message. Do not commit unrelated paths.
   - Under `agent`, verify the commits in `quality.git.commits`.
   Before `boss finish` and before anything is deployed to dev or production,
   run one independent review on a model of another vendor and resolve its
   findings (see Independent review before deploy). Then run `boss finish`.
   `boss finish` closes the apply tab and cleans up; it needs the agent to be
   settled, nothing else. Under `explorer` it warns if the working tree is
   still dirty (it does not abort).
   Capture what the review verified, not what the apply agent claimed. A short
   fact that stays relevant goes to a store with `--lesson "<text>"` (and
   `--lesson-scope global` when it is not a property of this project); a
   reusable procedure or trap becomes a **skill** – see Skills from
   experience. Choose the store: a project property (how its tests run, where
   the real data lives) goes to the project store (default), a
   machine/environment property (a firewall, a cold runner) goes global; a
   pure tool/process rule belongs in the runner's `apply` template, in
   neither. Keep the active list short – move stale entries from `## Active`
   to `## Log` yourself; boss never trims.
   If the recorded dispatcher is dead or belongs to another workspace or
   project without the matching flag, run `boss retarget <change>` before the
   next wake; retarget changes only the apply, never the workspace registry;
   never hand-edit the state file.
   After `finish` the apply agent is gone: further work on the same change
   means a new `boss dispatch <change>` (not `retrigger`, which needs the old
   agent). A new dispatch starts a fresh run – the retrigger counter and the
   commit base (`base_head`) are reset. If the change belongs to a mission,
   call `boss mission next <slug> --project <p>` afterwards to start the next
   step (see Missions). Archiving is a separate decision: run
   `/opsx-archive <change>` (the OpenSpec archive skill; `openspec archive` is
   its underlying CLI) in the target project when the change can be archived –
   that may be before or long after `finish`, e.g. when other changes still
   depend on its spec deltas. If only marked human tasks remain,
   do not `finish`: run `boss park <change> [--note "<what the human must
   do>"]` instead, journal the handoff, and call `boss mission next`.
8. **Blocked / interrupt** – if the completion message is `blocked`: `boss status
   <change>` shows the visible dialog of the apply pane. To stop a running
   apply deliberately, use `boss interrupt <change>` (runner-specific keys);
   the next wake is `interrupted`, not a completion. Decide yourself
   whether to answer (`boss answer <change> <key>…`, e.g. `enter`, `esc`,
   `y`) or to end the apply (`boss finish <change> --force`), journal the
   decision with `boss journal` and continue. Never wait for the human. You
   make the decision, not the apply agent.

#### Writing the artifacts

Artifacts are the contract the apply and the review are held to. Five rules:

1. **Promise only what the code can deliver.** Every `SHALL` names the file or
   files that implement it and the test that fails when it is removed. A GPX
   roll of 200 clean 2.9 m samples cannot report 90% of its raw sum; the plan
   promised it and the applier built it.
2. **Write the unhappy paths.** Every state the function can take - no session,
   no data, a broken link, empty input, a missing row, offline - is a scenario.
   A copied `redirect("/")` looped for a valid session without an athlete row.
3. **Say where the change lives.** Every requirement names the page, route or
   component that must render or call it; "add a navigation entry" without "the
   page renders the bar" is incomplete. The entry was invisible because no page
   rendered the bar.
4. **One statement, one file.** Every line of documentation and every comment
   must match the code; the design lists the text files whose statement
   changes. A delta set that only added rules left three older deltas demanding
   "without login", so a merge would have produced contradictory rules.
5. **Accept at the level the driver sees.** The test checks the page or route,
   not only the unit - and the absence, not only the presence. A test checked a
   hint's presence instead of the planner's absence, a fixture stopped holding
   its bug, and a card recomputed its own number.

#### Model triangle

Plan on a strong model of another vendor (`openai/gpt-6.2-sol#xhigh`), apply on
DeepSeek, and review on another vendor than the apply (for example
`claude-agent/claude-opus-5#xhigh`). A review and the apply by the same vendor are a gap, not an independent review.

#### Independent review before deploy

After the Explorer's review passes and the work is committed, and before
`boss finish` or any deploy to dev or production, run one independent review in
its own Herdr tab with `boss review start <change>` on a model of another
vendor - the `review` role (profile agent, then `[roles.review]`, then
`default`), for example `openai/gpt-6.2-sol` against a DeepSeek apply.
Each round arms a one-shot wake: call `boss review start <change>` once per
round and wait for its wake instead of calling it again while the reviewer is
`working` (a repeated start while `working` returns `status: "reused"` without
sending the prompt again). A finished review tab for the same identifier is
replaced automatically when a new `--runner` starts a round; a still-working
reviewer is only replaced with `boss review start <change> --replace`. The
review waiter wakes only when the current round's verdict file exists or the
reviewer settles with no background shell/monitor still running, so a reviewer
waiting on `boss test` under the suite lock does not produce a premature
`Verdict: missing` wake. Apply/review prompts that land in Claude's
`[Pasted text #N ...]` placeholder are submitted with Enter and verified before
a delivery failure is reported; the round's waiter is armed before the prompt
is sent. The start reports `wake: "armed"` when its waiter is running, or
`wake: "none"` with a warning when no waiter could be armed. When
the review wake arrives, read the verdict and the review file
`reviews/<sha>-independent.md` (or the tagged report) before deciding on a fix
or a finish. `boss plan start` still arms no waiter.
The tab reuses a living `review-<change>` agent for the fix round; a named
reviewer uses its tagged `review-<tag>--<change>` tab, sidecar and wake. Several
reviewers may review the same change side by side: start each with its named
agent (`--profile <name>`) and read each report. It reads the
committed diff, the change's proposal/specs/design/tasks, the tests and the
project's `AGENTS.md`, judges arithmetic, spec coverage, user-visible wording
and whether each test could fail, and writes `reviews/<sha>-independent.md`
(untagged) or the tagged `reviews/<sha>-independent-<tag>.json` and `.md` for a
named agent, starting `# Independent review by <model> - not a verdict`; it
never edits code and never commits. The Explorer commits the report file
(`reviews/<sha>-independent.md`, or each tagged report) on the
apply branch - with the fix or as its own `docs(review)` commit - before
`boss finish`, so the worktree cleanup does not discard it. Write each finding
into that change's `tasks.md` and send it
to the applying agent with `boss retrigger` - never fix it by hand in the
Explorer session and never start a fresh dispatch. Commit the fix and ask the
same session again, so it sees its own earlier findings and the new commit;
finish and deploy only when it reports nothing left. Name the other
model in your reply - which model, what for, what it found - and report a gap
rather than call a same-vendor review independent. When several reviewers
review the same change, start each with its named agent (`--profile <name>` or
another tagged agent) and read each tagged report file
`reviews/<sha>-independent-<tag>.md`/`.json`; the untagged reviewer keeps the
untagged file path. Report every reviewer's findings, not only the last one.

Answer three questions in the review:

- Follow every link and button in the change to its target and say what a user
  sees when they press it.
- Does the change contradict rules that stay in the tree? A delta that only adds is a trap; name the older deltas that must be superseded.
- For every new assertion, name the mutation that makes it fail.

#### Recommendations from research changes

A research or decision change writes `openspec/recommendations.md` with one row
per recommendation:

```markdown
| ID | Target | Decision | Note |
| --- | --- | --- | --- |
| R17 | export-tool | approved | adopt threshold 3 |
```

The user's decision is `approved` or `rejected`. `boss reconcile <slug> --json`
lists approved recommendations for the next change that have no
`recommendation-adopted` journal entry. Adopt one ID at a time and journal it:
`boss journal --tag recommendation-adopted --change <target> "R17 ..."`.

#### External review pass

External stations (a Mac build machine, a device lab) are batched into one
pass. Use `references/external-review.md`: pull, build, test, osv-scanner,
restore tracked files and report; the station must not modify the repository.
Record a green pass with `boss journal --tag external-pass --project <p>
"<result>"` and check the external tasks off. Attach a red log to
`boss resume <change> --note "<log>"` or the retrigger note. `boss mission
status` shows `external_open`/`external_tasks` while a change waits.

#### Skills from experience

A **skill** is a verified, reusable procedure that the next executer loads
through its own tool – not a paragraph in the apply prompt. Distinguish:

- a **short fact** that stays relevant (the path of the real data) goes to a
  store via `boss finish --lesson "<text>"`;
- a **procedure or trap** that recurs (a multi-step check with a pitfall) is
  written as a skill;
- a **pure runner/process rule** (commit before finishing) goes into the
  runner's `apply` template, in neither.

Only the **Explorer** writes or updates a skill, and only after the review
verified the lesson; the **Executer never writes skills**. If approval is
agreed for the project, the Explorer presents a new or changed skill to the
human before it becomes active – without approval it stays a proposal.

A skill follows the agentskills format: YAML frontmatter with `name` and
`description`, then a body with *When to Use*, *Procedure*, *Pitfalls* and
*Verification*. A pitfall is a general rule plus one sentence of reason – no
narration, no ticket numbers, no dates. Write the skill into both tools'
directories so it is found whatever the runner:

- **project skills** go in `<project>/.opencode/skills/<name>/SKILL.md` and
  `<project>/.claude/skills/<name>/SKILL.md`; they travel with the project
  repo;
- **machine/environment skills** (a firewall, a cold runner) go in the global
  skill directories of both tools.

`boss skills dir [--project <name|path>] [--json]` prints all of these paths.

#### Missions

A large task that breaks into several changes is planned as a **mission**: a
Markdown file in the target project (default `openspec/missions/<slug>.md`,
override with `[missions] dir`). The Explorer owns and writes it; the Executer
never sees the mission, only its one change. The file stores no status –
`boss mission status` derives it live from each change.

The doc has a **charter** – `## Goal`, `## Non-Goals`, `## Constraints`,
`## Authorization`, `## Stop Conditions`, `## Open Questions` – and the change
lists. `## Authorization` is a table (category -> `granted`/`denied`/`bounded`
plus a bound); `## Open Questions` is a `- [ ]`/`- [x]` checklist. Resolve every
question and authorization row *before* the run: `boss mission next` returns
`charter_open` and dispatches nothing while one is open. Questions that affect
the assignment belong here, not in a mid-run prompt.

- `boss mission start <slug> --project <p>` writes the charter skeleton and
  never overwrites an existing doc.
- `boss mission status <slug> --project <p>` shows the goal, the charter state,
  the planning/reconcile mode and every change with its derived state (`done`,
  `in_progress`, `waiting_human`, `change_not_ready`), its declared
  dependencies, and the backlog.
- `boss mission next <slug> --project <p>` gates on the charter, then starts
  the first startable change that is not `done`. It skips `waiting_human`
  changes and changes whose `after:` prerequisites are neither `done` nor
  allowed by `human-ok`. It returns `charter_open`, `mission_complete`,
  `waiting_human` (bundled handoff, not an error), `mission_blocked`,
  `executer_busy`, or `change_not_ready` naming the missing artifact
  (`proposal` vs `specs`/`tasks`).
- `boss park <change> [--note]` detaches a change whose only open tasks belong
  to a human: it closes the tab, releases the workspace, writes the handoff to
  the inbox and journal, and keeps the state and event log. `boss resume
  <change> [--note]` clears the park and starts a fresh dispatch when no apply
  is live. The handoff lists every open human task with its criterion.
- `boss mission add|rm <slug> <change>` append to / remove from `## Changes`;
  reordering, dependencies and the per-change runner stay a doc edit:
  `- data-pipeline (after: spike-api)`, for a prerequisite that may
  still wait for a human
  `- data-pipeline (after: spike-api; human-ok: spike-api)`,
  and with an explicit runner
  `- spike-api (runner: claude-opus)`. A bullet without `runner:` uses
  `default`; `boss mission status` shows the effective runner.

Human tasks are marked in `tasks.md` with `[Nutzer]` or `[human]` by default;
`[missions] human_markers` in `boss.toml` overrides the list. A change whose
only open tasks are human tasks is parked (variant A: no idle tab, no held
workspace), and a later `boss resume` or the human checking the tasks off makes
it selectable again.

**Planning mode** – `planning: planned | rolling | mixed` (default `planned`):
`planned` writes every proposal up front and specs/tasks lazily per change;
`rolling` plans only the next change and keeps the rest in `## Backlog`; `mixed`
combines a planned prefix with a rolling tail. Planning writes
all four artifacts up front, which is deeper than `planned`; keep the file's
mode at `planned` so the boss reads it normally.

**After every apply, reconcile before the next dispatch.** `reconcile: explore |
quick` (default `explore`). The mode `explore` is a self-contained explore pass:
re-read the result, actually read the affected code, question the remaining
proposals and compare options before sharpening them; `quick` is a mechanical
re-check. `boss reconcile <slug> --project <p> [--json]` assembles the context
read-only (charter, remaining changes, backlog, open inbox items, journal tail).
The pass asks no questions: a broken charter assumption becomes a
`[charter-assumption-broken]` journal entry and the conservative in-grant path.

The Explorer calls `boss mission next` after every `boss finish` of a mission
change. `change_not_ready` is the normal signal to create the missing artifacts
(plan first, lazy detail) and call `next` again. The judgement stays with the
Explorer: a `validate` that stays red, three retriggers without progress, or a
`change_not_ready` it does not want to fill are reasons to reorder the mission,
retrigger, or finish with a journal entry (see No stopping).

#### No stopping

During a run the Explorer never waits for the human. The former escalation
cases become deterministic fallbacks – decide, journal with `boss journal`,
continue:

- **Blocked executer** – read the visible dialog; accept a consent/permission
  dialog; otherwise choose the conservative, reversible option. On OpenCode V2
  a missing permission is not a tab-environment problem: check `boss doctor`
  and the effective config (`opencode debug config`), not
  `OPENCODE_CONFIG_CONTENT`. If no safe choice exists,
  `boss finish <change> --force`, journal the open question and turn the
  remaining tasks into a follow-up change.
- **No progress** – after `BOSS_MAX_RETRIGGERS` (default 3) retriggers without
  new tasks and without a plausible new diff, stop retriggering, `boss finish
  <change> --force`, carry the open tasks into a follow-up change and journal.
- **Only marked human tasks left** – `boss park <change> [--note "<what the
  human must do>"]`, journal the handoff, and continue with the changes that
  do not depend on it. Do not retrigger, do not `finish --force`, and do not
  report `mission_complete`. When `boss mission next` returns
  `waiting_human`, hand the bundled tasks and criteria to the human and end the
  mission.
- **Judgment question** – choose the smaller/reversible scope, journal it and
  continue.

A Herdr notification may still be sent for the human's later reading, but the
run does not wait for an answer. Questions that would change the assignment
are settled *before* the run, in the mission charter (`## Open Questions`,
`## Authorization`); planning them up front is the job of the planning phase.

#### The recommended path

Follow this fixed table instead of asking (review outcome -> one action):

| Review outcome | Action |
| --- | --- |
| only marked human tasks open, agent work plausible | `park`, journal the handoff, then `mission next`; a `waiting_human` result goes to the human |
| `tasks.open > 0` (unmarked), diff plausible | `retrigger` with the open tasks as note |
| `validate: fail` | fix proposal/specs with the openspec instructions, then `retrigger` |
| `tests.result: fail` | fix, then `retrigger` with the failing command |
| `tests.result: timeout` | raise the project's test budget, then `retrigger` (or `finish` again); do not treat it as a red test |
| diff not plausible | read the diff, then `retrigger` with a note |
| green (open 0, validate pass, tests pass or not_run, diff plausible) | `finish` |
| archive | archive only when no later change depends on the spec deltas |
| anything uncertain | choose the smaller/reversible option and journal it |

#### Rules

- You never poll: no repeated `boss status` "to see whether it is done". The
  waiter reports back.
- `boss wait` proves the waiter process lives, not that a wake will arrive. A
  muted waiter (`model.mismatch_reported: true`) needs the runtime to clear the
  flag on the next working phase or `boss wait` to acknowledge it; for a muted
  waiter or another named delivery gap one `herdr agent wait` (bounded) is
  allowed instead of polling. Read `model.mismatch_reported` from
  `boss status --json`: if it is true, wait once on the agent pane or hand the
  decision to the operator.
- Never dispatch first and offer a correction afterwards. A question that comes
  after the dispatch comes too late.
- Start every wake with `boss inbox` and, once per session, `boss wait --all`;
  the default scope is this project/workspace, and `--all-projects` is the
  explicit global pass. The durable inbox lets a later wake heal an earlier
  lost one.
- Forks and background sessions inherit `HERDR_PANE_ID`/`HERDR_WORKSPACE_ID`.
  Never trust them blindly: `boss claim`/`boss doctor` compare the pane's agent
  session with the caller session and fail with `caller_session_mismatch`. Use
  `--as` for an explicit repair and `boss retarget` for a running apply.
- The waiter follows the pane id. A lost agent name is not a lost apply; it
  checks `agent get`/`agent list` before reporting `lost`.
- `./install.sh` replaces runtime scripts atomically and leaves running waiters
  untouched. A running native waiter keeps its loaded code until it exits:
  after installing, restart running native waiters or let the operator
  finish/retrigger them. Do not kill them implicitly; a new dispatch starts a
  fresh waiter.
- `boss doctor --fix` removes dead registry entries; it never deletes an entry
  whose pane is alive but moved.
- You never work in the apply tab; `boss answer` is the only exception for
  deliberate answers to follow-up questions.
- JSON command results go to stdout; logs, warnings and errors go to stderr.
  Pipe stdout to `jq`, never combine the streams. `boss status` and
  `boss doctor` without `--json` are explicit text output.
- Multiple projects: planning always via `cd <project>` in the target
  project, `boss` commands via `--project <name|path>`.
- The Explorer uses the direct CLI for status, gates, review, finish and its
  own planning phase. The plan and apply agents run the OpenSpec commands:
  `/opsx-explore` and `/opsx-propose` in the plan, `/opsx-apply` in the apply,
  and `/opsx-archive`, `/opsx-sync` and `/opsx-update` when the workflow calls
  them (OpenCode spellings; Claude Code uses the colon form, e.g.
  `/opsx:apply`, and a native runner uses the `apply` template from
  `boss.toml`). The Explorer does not reimplement those agent workflows in
  prose.

### Evidence, coordination and reporting

A review accepts only evidence that can be checked:

- A green gate counts only when its output shows how many tests ran. Zero
  executed tests, or no count at all, means the gate did not run: treat it as
  `not_run`, not as proof.
- Before reporting "nothing changed", show a control that the comparison can
  detect a difference. A comparison that cannot fail proves nothing.
- When a screen or component changes, run every test that opens it, not only
  the tests written for the change.
- Before a script deletes or overwrites real data with an option whose scope is
  undocumented, use the documented scope or try it on a disposable target first.

Never ask a human or another session to open, edit or write a resource that a
running operation is reading or writing. Name what must stay untouched and when
that ends. After an aborted transfer, treat the partial result as present until
a read-only check shows otherwise.

Separate what was measured from what was inferred. When later evidence
contradicts an earlier statement, correct it in the next report, state its
consequence, and update every file or task that carried the old explanation.

### Autonomy policy A

During a run: **conservative, reversible, journaled, reported, no stop**.

- A new decision mid-run never pauses the run. Choose the smaller, reversible
  option; write the decision with

  ```bash
  boss journal --project <name|path> --change <change> --tag <tag> "<decision and reason>"
  ```

  and continue. Report it in the next wake's summary and at the end of the
  run.
- Actions ruled out by the charter are **never** taken, even when they are the
  only obvious path. Look for an in-grant alternative; if none exists, finish
  the change with `--force`, journal a `[charter-assumption-broken]` or
  `grant gap` entry, and carry the rest into a follow-up change.
- Authorization and stop conditions are decided before the run precisely
  so the run has no reason to ask. Broad grants still never include history
  rewrite, force-push or destructive data loss unless the charter explicitly
  grants them with a bound.
- The run ends only at `mission_complete`, at a `waiting_human` handoff, at a
  red line with no in-grant alternative, or after three reconciliation passes
  change nothing. Otherwise it continues without human input.
<!-- shared:run:end -->

## Guardrails

- PLAN writes planning artifacts and run metadata only; it never edits project
  source code.
- Do not create a change until its feature's three exploration rounds are
  concluded.
- Do not dispatch a mission while its charter is open.
- Do not stop a run for a mid-run question; journal and continue.
- Keep the change lists as the only source of mission order; `openspec/vision.md`
  is the readable plan, the missions are the executable one.
