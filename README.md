# vision

Two skills from one checkout:

- **`vision`** plans a very large software project feature by feature and then
  runs the resulting work autonomously as ordered version missions. Use it for
  a large project (roughly 20-50 changes), a vision, feature map and milestone
  plan, or several ordered version missions.
- **`boss`** runs one existing OpenSpec change or a small ad-hoc batch from a
  central Explorer session, without a planning phase. Use it to dispatch,
  review, fix or finish a single change or a handful of changes, including
  changes inside a mission.

Both use the same run procedure: the block between `<!-- shared:run:begin -->`
and `<!-- shared:run:end -->` in `vision/SKILL.md` is copied byte for byte into
`boss/SKILL.md`, and `tests/run.sh` fails if the two drift apart.

The vision skill has two phases:

- **PLAN** (optional, interactive) – a kickoff fixes the vision, goal,
  non-goals, constraints, domains and milestone criteria. Each feature is
  explored in depth, then its change is created immediately with all four
  artifacts (proposal, specs, design, tasks) and assigned provisionally to a
  milestone. Progress lives in `openspec/vision.md` and is resumable.
- **RUN** (core, autonomous) – the boss loop: `boss mission next` → `dispatch`
  → wake → `boss review` → `retrigger`/`finish` → `reconcile` → next, for
  missions v1 → v2 → v3. A single change can be run without a plan.

The plan is stored in three places:

- `openspec/vision.md` – vision, feature map, milestone table, plan status.
- `openspec/missions/<version>.md` – one boss mission per version, with its
  charter and change list.
- `openspec/changes/<feature>/` – the change for each feature.

The skill uses the `openspec` and `boss` CLIs directly and does not load any
other skill. `vision/SKILL.md` is unchanged by the vendoring: the command names
and the boss loop are the same.

## Install

One command installs everything:

```bash
./install.sh
```

The installer needs these programs on `PATH`:

- `bash`
- `jq`
- `python3` 3.11 or newer (for `tomllib`)
- `openspec`
- `herdr`

It also installs into `~/.local/bin`, so keep that directory on `PATH` (for
example `export PATH="$HOME/.local/bin:$PATH"`).

A single run installs, as regular copies and never as symbolic links:

- the `vision` skill into `~/.config/opencode/skills/vision/` and
  `~/.claude/skills/vision/`, and the bundled `boss` skill into
  `~/.config/opencode/skills/boss/` and `~/.claude/skills/boss/`;
- the bundled runtime from `runtime/bin/` into `~/.local/bin`, with executable
  mode: `boss`, `boss-lib.sh`, `boss-waiter` and the command modules
  `boss-apply.sh`, `boss-status.sh`, `boss-review.sh`, `boss-run.sh`,
  `boss-doctor.sh`, `boss-mission.sh`, `boss-test.sh`;
- the 17 opencode `boss-*.md` wrappers into `~/.config/opencode/commands/` and
  the 17 Claude wrappers into `~/.claude/commands/boss/`;
- the Herdr integration for `opencode`, `claude` and `codex`.

Any existing symlink at an installed path is replaced by a regular file. Only
the named files are touched: other executables in `~/.local/bin` and unrelated
files in the command directories are left in place. The install is idempotent,
so running it again produces the same result.

The boss skill directory is marked with `.vision-managed`; only a marked
directory is replaced on a later run. A real boss directory without the marker
is reported and left untouched. `--no-boss-skill` installs vision only and
leaves every boss skill path alone; `--force-boss-skill` replaces a boss
directory this installer does not own.

Runtime scripts are replaced atomically (temporary file plus rename), and the
installer reports running `boss-waiter` processes without signalling or
restarting them. A waiter keeps its loaded code until it exits; new dispatches
start a waiter with the new code. Re-arm explicitly only if you intend to
replace a running waiter.

**Rollout after a waiter fix:** after installing, restart running native waiters
or let the operator finish/retrigger the affected applies so they run the new
waiter code. A running native `boss-waiter` keeps its loaded code until it
exits, so the installer alone does not replace it.

This is a copy-only install: after pulling an update, re-run `./install.sh` to
refresh the installed files. No separate `boss-mode` installation is needed at
runtime.

The installer writes two markers next to the binaries: `.boss-runtime-commit`
(the commit the copy came from) and `.boss-runtime-origin` (`vision-skill`).
`boss --version` prints both, so an installed runtime can be traced back to its
source. If another installer had written `~/.local/bin/boss` before, the run
says so instead of replacing it silently - the older standalone checkout uses
the same paths, and exactly one of the two may own them.

Run `./install.sh --uninstall` to remove the installed skills, runtime binaries
and command wrappers. Both owned skills are removed; a boss directory this
installer does not own is reported and left in place. The configuration in
`~/.config/openspec-boss` and the state in `~/.local/state/openspec-boss` are
kept, so existing projects and settings keep working. `./install.sh --help`
shows usage.

## Migrating from the old boss skill

This repository now ships its own `boss` skill, so a separate `boss-mode` skill
checkout is no longer needed. By default `./install.sh` installs it next to the
vision skill and removes an old `boss` skill symlink at either global skill
path. A real boss directory without the ownership marker — for example a
hand-copied skill — is reported and left untouched; re-run with
`--force-boss-skill` to replace it. Use `--no-boss-skill` to install the vision
skill alone.

The `boss` CLI and its slash-command wrappers such as `/boss-dispatch` keep
working; only the old `boss` skill is replaced. Migrate in this order:

1. Install both skills:

   ```bash
   ./install.sh
   ```

   This copies its own runtime and wrappers and replaces an old `boss` skill
   symlink. Check the installer output for anything it reported and left in
   place.

2. Only after that, if you no longer need the separate repository, purge the
   old `boss-mode` installation. Install from this repository *before* purging
   `boss-mode`, so there is no window without a working runtime. The install
   replaces `~/.local/bin/boss` and the wrappers with its own copies.

3. Check each project for project-local copies of the `boss` skill and remove
   the listed links:

   ```bash
   find . -type l -path '*/skills/boss' -print
   ```

4. Start a new session so both tools pick up the new skill set.

5. Keep using `/boss-dispatch` and the `boss` CLI as before.

Configuration (`~/.config/openspec-boss`) and state
(`~/.local/state/openspec-boss`) are not removed by `--uninstall`. A `--purge`
for them is a separate, later change.

## Usage

Ask for a large project to be planned ("plan this project feature by feature"),
or ask to run or continue the plan. That selects the `vision` skill. For a
single existing change or a small ad-hoc batch, ask to dispatch, review or
finish it without a plan; that selects the `boss` skill.

Planning assumes the target project uses OpenSpec. If it does not, the skill
asks before initializing anything.

## Independent review before deploy

After the Explorer's own review passes and the change is committed, and before
`boss finish` and any deploy to dev or production, the run takes one independent
review on a model of another vendor: the `review` role (profile agent, then
`[roles.review]`, then `default`), for example
`openai/gpt-6.2-sol` against a DeepSeek apply. It runs in its own Herdr tab
(`boss review start <change>`), reads the committed diff, the change artifacts,
the tests and the project's `AGENTS.md`, and writes a report under `reviews/`
beginning `# Independent review by <model> - not a verdict`; it never edits
code and never commits. An untagged reviewer reuses `review-<change>` and
writes `reviews/<sha>-independent.md`; a named reviewer keeps its own tagged
`review-<tag>--<change>` tab, sidecar and wake and writes
`reviews/<sha>-independent-<tag>.json` and `.md`. Several reviewers can review
the same change side by side with different named agents and profiles; start
each with its named agent and read each tagged report. The Explorer commits the file
(and each tagged report) on the apply branch before `boss finish`, so the
worktree cleanup does not discard it.

Each review round arms a one-shot wake: call `boss review start <change>` once
per round and wait for its wake instead of calling it again while the reviewer
is `working` (a repeated start then is a prompt-free `status: "reused"`). A
finished review tab with the same identifier is replaced automatically when a
new `--runner` starts a round; a working reviewer needs `--replace`. The waiter
wakes only once the current round's verdict file exists or the reviewer settles
with no background shell/monitor still running, so a reviewer waiting on a
locked test run does not wake with a premature `Verdict: missing`. Prompts that
Claude collapses into `[Pasted text #N ...]` are submitted with Enter and
verified; the waiter/sidecar is armed before the prompt is sent. Its JSON
reports `wake: "armed"` when the waiter is running, or `wake: "none"` with a
warning when no waiter could be armed. When the wake arrives, read the verdict
JSON and `reviews/<sha>-independent.md` (or the tagged report) before deciding
on a fix or a finish. `boss plan start` still arms no waiter.

A finding goes into the change's `tasks.md` and back to the same apply with
`boss retrigger`, never to a fresh dispatch and never fixed by hand in the
Explorer. The reviewer session stays open and is asked again after the fix; the
change finishes and deploys only when it reports nothing left. The other model
is named in the reply to the operator - which model, what for, what it found -
not only in the file. A review runner of the same vendor as the apply is not an
independent review: report the gap instead.

## Writing the artifacts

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

The independent review answers three questions:

- Follow every link and button in the change to its target and say what a user
  sees when they press it.
- Does the change contradict rules that stay in the tree? A delta that only adds is a trap; name the older deltas that must be superseded.
- For every new assertion, name the mutation that makes it fail.

## Missions with human tasks

A mission change can contain work that only a human can do (a device, an
account, a purchase, a multi-week test). Mark such a task in `tasks.md` with
`[Nutzer]` or `[human]`; the list is configurable in `boss.toml`:

```toml
[missions]
human_markers = ["[Nutzer]", "[human]"]
# Agent implements and tests; proof comes from outside (Mac build, real data).
external_verify_markers = ["[Mac]", "[Daten]"]
```

An external task is still agent work: the apply prompt tells the agent to
implement and run local tests now, leave the checkbox open until the external
proof exists, and not stop merely because of the marker. `boss park` accepts a
change when only human or external tasks remain and lists both kinds in the
handoff; `boss status` and `boss mission status` report `human_open`,
`external_open`, `agent_open`, `human_tasks` and `external_tasks`.

When only marked tasks remain open, park the change instead of retriggering it:

```bash
boss park <change> --project <name|path> --note "what the human must do"
```

Parking closes the apply tab, releases the workspace, keeps the state and event
log, and writes the human tasks and their acceptance criteria to the inbox and
journal. `boss status` and `boss mission status` then show `waiting_human`.
After the human made progress, either check the tasks off in `tasks.md` or run:

```bash
boss resume <change> --project <name|path> --note "what was reported"
```

`resume` clears the park and starts a fresh dispatch when no apply is live; if
the recorded apply tab was closed, the dispatch recreates it.

Mission changes may declare dependencies on their `## Changes` bullets:

```markdown
- data-pipeline (after: spike-api)
- data-pipeline (after: spike-api; human-ok: spike-api)
```

`after:` requires the prerequisite to be `done`. `human-ok:` allows a
prerequisite that is still `waiting_human`, for changes that can run without the
human's result. A bullet without an annotation keeps the existing document
order. When nothing is startable but parked changes remain, `boss mission next`
returns `waiting_human` with a bundled handoff instead of an error; that is the
normal end of a mission that waits for a human.

## Runners per change

A mission can start each change with a different runner. Add an optional
`runner:` annotation to the same `## Changes` bullet as `after:` and
`human-ok:`:

```markdown
- spike-api (runner: claude-opus)
- data-pipeline (after: local-store; human-ok: local-store; runner: opencode)
- coding-change
```

The `runner:` bullet is an apply runner: `boss mission next` and manual
`boss dispatch` use it; `boss plan start` and `boss review start` resolve
through the selected profile agent then `[roles.plan]`/`[roles.review]`
and do not read it. Without an annotation the apply resolves the selected
profile's apply agent, then `[roles.apply]`, then the global `default` (with the
same order for plan, review and boss). The mission directory is
`[missions] dir` (default `openspec/missions`); if two missions declare
different runners for the same change, dispatch fails with `runner_conflict`
instead of picking one silently. An unknown runner name returns `unknown_runner`
with the configured names and starts nothing. `boss mission status` shows the
effective runner for every change and in `dependencies`; `boss doctor` warns
about unknown mission runners. `boss resume` keeps the runner recorded by the
original dispatch; `boss retrigger` continues the same agent and apply command.

Runner names must exist under `[runners]` in `~/.config/openspec-boss/boss.toml`.
The fields of a runner entry:

| Field | Meaning |
| --- | --- |
| `kind` | Herdr agent kind for the default `start = "herdr"` |
| `start` | transport: `herdr` (default) or `acp` |
| `command` | ACP only: the agent command; boss starts `<command> acp` |
| `model` | native (`claude`, `codex`) and ACP: the model pinned to this runner; Codex maps it to `--model <value>` |
| `effort` | native (`claude`, `codex`) and ACP: the effort level pinned to this runner; Codex maps it to `--config model_reasoning_effort=<value>` |
| `profile` | native `codex`: optional Codex CLI config profile, passed as `--profile <value>` |
| `args` (Codex bypass) | native `codex` starts with `--dangerously-bypass-approvals-and-sandbox` unless `args` already contains an explicit sandbox, approval or bypass flag (`--sandbox`/`-s`, `--ask-for-approval`/`-a`, `--approve-for-me` or the bypass flag itself); explicit flags win and nothing is duplicated |
| `mode` | ACP only: session mode; OpenCode ACP runners use `""` (no session modes) |
| `policy` | ACP only: `allow` (default) or `ask` for an unmatched permission |
| `isolate` | ACP only: must be `false`; an OpenCode ACP runner uses the user's global OpenCode configuration |
| `deny` | command/path/title globs an apply never needs (default: force-push, mirror-push, `git push --delete`, `git filter-branch`, `git filter-repo`) |
| `apply` | native: the prompt template with `{change}`; ACP: optional extra instructions (a slash-command template is ignored) |
| `args`, `env` | native only: extra agent start arguments and environment entries; an ACP runner ignores them and is configured with `command`, `model`, `effort`, `mode`, `policy`, `deny` and `apply` instead |
| `commit` | `explorer` (default) or `agent` |
| `interrupt_keys` | native: keys for `boss interrupt` |
| `ready`, `ready_regex`, `ready_timeout_ms` | native: readiness marker and timeout |
| `dialog_match`, `dialog_keys` | native: a first-run dialog to answer |
| `yield` | custom turn-end instruction (an empty string disables it) |

An unknown `start` value is rejected with `invalid_runner_start`; an ACP
runner without `command` is rejected with `acp_command_missing`. Both fail
before a tab, worktree or state file is created.

### Role runners

`[roles]` selects one runner per role. Resolution order is the explicit
`--runner`, then the selected profile's named agent for the role, then the role
default from `[roles]`, then the global `default`. The apply role additionally reads a `runner:` bullet in the change or mission before the profile agent and
its role default; plan, review and boss ignore it.

```toml
[roles]
plan = "plan-gpt"           # opencode mini, GPT-6.2 Sol #xhigh
apply = "opencode-deepseek" # ACP, DeepSeek #max
review = "review-gpt"       # opencode mini, boss-review
boss = "opencode"           # native, cheap model for `boss session`
```

A project can also set a default profile in the table form of `[projects.<name>]`
(legacy string entries remain valid):

```toml
[projects.whoop4all]
path = "~/work/whoop4all"
profile = "w4a"
```

Precedence is explicit `--runner`, change/mission `runner:` bullet, explicit
`--profile` or `BOSS_PROFILE`, the project profile, the profile agent,
`[roles]`, then `default`; a project profile therefore wins over `[roles]`.

#### Named agents and profiles

Named agents let several runners coexist for one role without editing the
shared `[roles]` table. `[agents.<role>.<name>]` accepts `plan`, `apply` and
`review`; each names a `runner` and may set `tag` (default: the agent name)
and `agent` (the native OpenCode or Claude agent profile used in the tab,
passed as `--agent`). Tags are canonical: lowercase letters, digits, `_` and
`-` without leading, trailing or repeated hyphens, unique within a role. An
OpenCode review must use the `boss-review` profile; a different OpenCode review
agent is refused with `review_agent_invalid`, while a Claude review may name a
configured Claude agent profile. ACP runners keep their own
`command`/`model`/`mode` configuration and ignore the tab `agent` field. A
profile in `[profiles.<name>]` maps roles to named agents; select it per
command with `--profile <name>`, per session with `BOSS_PROFILE=<name>`, or
when starting a session with `boss session --profile <name>` (which exports
`BOSS_PROFILE` to the tab it starts); `--profile` wins over the environment.
`boss.toml` is shared by every session: never edit global `[roles]` for one
session, select a profile instead. `boss status --json` reports `profile`,
`agents` (name, runner, tag, agent for each role) and `roles` (the resolved
runner per role); the aggregate `boss status --json` is a top-level object with
those fields plus an `applies` array, so an empty state still reports the
profile and resolved agents. An unknown profile, a malformed config or a
profile naming an undefined agent fails with a config error before any claim,
journal/state write or tab on dispatch, retrigger, resume and mission next.
Retrigger and resume keep the recorded apply runner and refuse a selected
profile that resolves apply to another runner with `profile_runner_conflict`
before any side effect.

The DeepSeek-only profile is the self-contained reference example:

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

[agents.apply.deepseek]
runner = "deepseek-apply"

[agents.review.deepseek]
runner = "review-deepseek-tab"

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

`--runner` still wins over the profile and a change/mission `runner:` bullet
still wins for apply. A named agent's tag keys its identities so two planners
can plan the same scope and two reviewers can review the same change side by
side: plan tab label, agent name and sidecar use `plan-<tag>--<scope>`, review
tab label, agent name and sidecar use `review-<tag>--<change>`, and review files
become `reviews/<sha>-independent-<tag>.json`/`.md`. The double-hyphen
separator cannot occur in a normalized untagged name, so a tagged identity
never collides with an untagged one; canonical unique tags keep case and
punctuation variants and empty-normalizing tags out of the shared paths. An
explicit `--runner` uses the runner name as its tag (whether or not a profile
is selected); that tag must also be canonical and must not equal another
configured agent tag for the same role. A start
without a tag keeps the old untagged names and report paths (`plan-<scope>`,
`review-<change>`, `reviews/<sha>-independent.json`/`.md`), and existing
untagged state stays readable.

The Explorer runs on the cheap `[roles.boss]` runner. Planning and the
independent review run in their own Herdr tabs, never in the Explorer seat:
`boss plan start` creates a `plan-<scope>` tab in the Explorer's workspace and
sends the explore-then-propose prompt, while `boss review start <change>`
creates or reuses `review-<change>` in the apply or worktree workspace. A
tagged planner or reviewer keeps the same shape with its tag in the name
(`plan-<tag>--<scope>` and `review-<tag>--<change>`), so two reviewers of one
change keep separate tabs, sidecars, wakes and report files. Apply tabs keep
their current workspace. A plan tab next to the boss is not an executer, so it
never blocks a dispatch and `max_parallel = 4` still works.

A Claude Code runner can host either tab: set `kind = "claude"` with `model`,
`effort` and an optional `permission_mode`/`settings`. Claude Opus runs on the
Claude subscription. A failed native start (`agent_not_ready`) returns the
`pane_tail`, the raw Herdr `herdr_error`, and for a known Claude dialog the
`dialog` and `remedy`; read the pane before retrying. Causes are exhausted
weekly quota, the bypass-permissions warning, the folder-trust dialog, and a
missing binary or authentication. The runtime does not detect quota itself and
no plan or review turn runs. Known dialogs are never confirmed automatically:
- `Bypass Permissions mode` -> set `skipDangerousModePermissionPrompt = true`
  in `~/.claude/settings.json`.
- `Do you trust the files in this folder?` -> trust the project or worktree
  root by setting `projects["<path>"].hasTrustDialogAccepted = true` in
  `~/.claude.json`.

A native Codex runner (`kind = "codex"`) hosts apply, `boss session`, plan and
review tabs through Herdr with `--kind codex` and no ACP transport. Its start
arguments come from one shared builder: explicit `args`, then `model` as
`--model <value>`, `effort` as `--config model_reasoning_effort=<value>`,
optional `profile` as `--profile <value>`, and the default
`--dangerously-bypass-approvals-and-sandbox`. Explicit sandbox, approval or
bypass flags in `args` take precedence and are never duplicated. Duplicate
`--model`/`-m`, `--effort` or `model_reasoning_effort` in `--config`/`-c`, or
`--profile`/`-p` flags are refused by runner validation. Codex OpenSpec
spellings are `$openspec-explore`, `$openspec-propose` and the existing
`$openspec-apply-change {change}`; a Codex plan prompt MUST BEGIN with
`$openspec-explore` and `/opsx-explore`, `/opsx:explore`, `/opsx-propose` and
`/opsx:propose` are rejected with `plan_prompt_engine`.

The other tab adapters read the runner fields directly: an OpenCode tab uses
`variant` (or a `model#variant` value) and `agent`, and a Claude tab uses
`permission_mode` and `settings`. Native `args` are for the ACP/Herdr apply
path and are ignored by the tab adapters for OpenCode and Claude, while the
Codex tab adapter uses the same shared builder as apply and session. A fresh
generated config includes `[roles] apply = "opencode-deepseek"` and that ACP
runner when `opencode` is on `PATH`.

The assignment rule used by the vision skill:

| Change content | Runner |
| --- | --- |
| research, legal text, evaluation | `claude-sonnet` |
| licenses, regulatory/legal, privacy, other expensive mistakes | `claude-opus` |
| primarily code | `default` (here `opencode`) |
| apply-only work that suits an ACP agent | an `opencode-*` runner (`start = "acp"`; permissions come from its `policy` and the global OpenCode config) |

An ACP runner is apply-only. `boss session` rejects it with
`acp_session_unsupported`, because the session needs a Herdr-native agent to
attach to; there is no hidden native path. A change whose work needs an
interactive session therefore belongs to a native runner, while the ACP runner
takes the change as a normal detached apply with its transcript in the tab.

A mixed change uses the runner of its dominant part or is split into two
changes.

A later mission can wait for an earlier one with `start_after` in `## Plan`,
for example `start_after: v1 (waiting_human)`. `boss mission next` returns
`mission_waiting` until v1 is `done` or `waiting_human`; `mission status` shows
`start_after` and `start_after_state`.

Research and decision changes can hand recommendations to follow-up changes in
`openspec/recommendations.md`:

```markdown
| ID | Target | Decision | Note |
| --- | --- | --- | --- |
| R17 | export-tool | approved | adopt threshold 3 |
```

`boss reconcile <slug> --json` reports approved recommendations for
`next_change` that have no `recommendation-adopted` journal entry. Record an
adoption with
`boss journal --tag recommendation-adopted --change <target> "R17 ..."`.

External verification (build station, real data) uses the checklist in
`vision/references/external-review.md`: pull, build, test, osv-scanner, restore
tracked files, report. Record a pass with
`boss journal --tag external-pass --project <p> "<result>"`; a red pass goes
into `boss resume <change> --note "<log>"`. `boss mission status` shows
`external_open` and `external_tasks` per change.

A runner may set `commit = "explorer"` (default) or `commit = "agent"`.
Under `explorer` the apply prompt says not to commit; after a green review the
Explorer commits exactly the reviewed change paths with the apply's completion
message, then runs `boss finish` (which warns if the tree is still dirty).
Under `agent` the apply commits its tested work. `boss review` reports
`quality.git.commit_policy`; under `explorer` every commit since `base_head` is
listed under `friction.commit_policy_violations`, and foreign authors remain
under `quality.git.foreign_commits`.

The `boss mission start` skeleton includes `## Build Environment`,
`## External Review`, `## Marker Policy`, `## Commit Policy`, `## Runner Policy`
and `## Start` in addition to the original charter sections; fill them during
P5.

## Models, effort and cost

A runner pins one model, so the runner name on the mission bullet is the only
model annotation. Model and effort are explicit, confirmed by the agent and
shown in the apply state, status, wake and review. A model that is not offered
fails the dispatch; nothing falls back to another model or the default runner.

```toml
[model_policy]
unpinned = "warn"          # warn (default) or strict
confirm_timeout_s = 120    # native confirmation interval, seconds

[models."deepseek/deepseek-flash"]
provider = "deepseek"
vendor = "deepseek"         # optional model vendor behind a gateway
billing = "metered"        # free | metered | quota
limit_usd = 1.00           # at least one limit for a metered model
limit_tokens = 3000000

[models."opus"]
provider = "anthropic"
vendor = "anthropic"
billing = "quota"
expect = ["claude-opus-*"]           # fnmatch globs an alias may resolve to
helpers = ["claude-sonnet-*"]        # allowed secondary models

[runners.opencode-deepseek]
start = "acp"
command = "opencode"
model = "deepseek/deepseek-flash"
effort = "max"
mode = ""

[runners.openai-review]
start = "acp"
command = "opencode"
model = "openai/gpt-6.2-sol"
effort = "xhigh"
mode = ""

[runners.claude-opus]
kind = "claude"
model = "opus"
effort = "high"

[model_roles]
code = "opencode-deepseek"
ui_hard = "claude-opus"
formula_check = "claude-opus"
review = "openai-review"

[model_providers]
shop = ["deepseek", "anthropic", "openai"]
```

`[model_roles]` is the job/model-tool mapping; the plan, apply, review and boss
tabs use the `[roles]` table described under Role runners.

`[models]` fields:

| Field | Meaning |
| --- | --- |
| `provider` | provider id the model is reached through (a gateway counts as one) |
| `vendor` | optional model vendor when a gateway is used; both must be allowed |
| `billing` | `free`, `metered` or `quota`; a metered model needs a limit |
| `limit_usd`, `limit_tokens` | per-apply limits; at least one for `metered` |
| `expect` | optional globs of ids an alias may resolve to; another id is a mismatch |
| `helpers` | optional globs of allowed secondary models (a child or helper session) |

`[model_policy]`: `unpinned` is `warn` (start visibly, mark `unpinned`) or
`strict` (refuse). `confirm_timeout_s` bounds the native confirmation wait.
`[model_roles]` maps a task role to a runner name; `[model_providers]` maps a
project (its `[projects]` name, otherwise the directory basename) to the
providers its content may be sent to. An unregistered project uses its basename.

The provider list gates which provider an apply uses. It is **not** a content
filter: the agent has the user's file rights, so the enforceable statement is
"this project's applies start only with these providers". Data classes (code,
plans, logs, personal data) are charter decisions. A gateway and the model
vendor behind it both count as providers.

### Where a model is confirmed

| Transport | Pin | Confirm | When |
| --- | --- | --- | --- |
| ACP | session config `model`, then `effort` (category `thought_level`) | `currentValue` of the returned configuration | before every prompt, and after `session/load` |
| native `claude` | `--model`, `--effort` at start | model field in the session transcript, synthetic entries ignored | after the first answer |
| native `codex` | `--model`, `--config model_reasoning_effort=...`, optional `--profile` at start | model/effort in the Codex session/thread record, read-only and bounded | after the first answer |
| native `opencode` | not possible | OpenCode session API by session id (detection only) | after the first answer |
| other native kinds | not possible | none | `unverifiable` |

A `metered` model is only dispatched through a transport that confirms before
the first prompt; a native metered runner is refused with
`model_confirmation_late`. A `quota` model may be confirmed after the start;
subscription-backed Codex models are declared with `billing = "quota"` and
dispatch without a pre-prompt confirmation. Native confirmation waits up to
`confirm_timeout_s`; a model that stays unreadable is `unverifiable` (and a
metered one is stopped). A quota apply with an unreadable Codex record keeps
running and reports its model status as `unverifiable`; the runtime never fabricates `confirmed` without a readable session record.
A mismatch stops the turn and keeps worktree, state and transcript for review;
the declared value is never overwritten.

For Codex, the adapter binds the record to the Herdr agent session id when
available and reads either JSONL session rollouts (`~/.codex/sessions`,
overridable with `BOSS_CODEX_SESSIONS_DIR` for tests) or the local read-only
Codex thread state database. An unknown format, missing file or unreadable
record is `unverifiable`. Codex runs in bypass mode without a command-pattern
deny list: `policy_check` reports an empty deny list as `off` and a non-empty
Codex deny list as `unavailable` naming bypass mode and the missing
command-pattern deny list, never `enforced`. `boss doctor` reports the Codex
CLI on `PATH`, the Herdr `codex: current` integration, and the bypass boundary
read-only; it never writes `~/.codex/config.toml`.

**Native Claude full-id rule:** Claude records the full model id in its
transcript (for example `claude-opus-5-5`), not the alias. Declare the full id,
or keep the alias (for example `model = "opus"`) and list the full ids it may
resolve to in `expect` (for example `expect = ["claude-opus-*"]`). The native
confirmation evaluates `expect` as `fnmatch` globs, records the matched full id
in `confirmed` and names it in the result message; an id matching neither the
declared model nor an `expect` glob is a mismatch. When Herdr exposes the agent
session id, the reader prefers that session's transcript even if a newer
unrelated transcript exists; without a session id it falls back to the newest
transcript since dispatch.

After a model mismatch the native waiter is muted: the state carries
`model.mismatch_reported: true`, and `boss status --json` reports `muted: true`
with `waiter: "muted"`. The runtime clears the flag when the agent enters a new
working phase; `boss wait <change>` acknowledges and clears it so the next
settle wakes. `boss wait` only proves the waiter process lives, not that a wake
will arrive. A `boss.toml` change does not reach a running apply on its own: the
running apply keeps its frozen declaration and a corrected runner model needs a
new dispatch (a retrigger clears the report and re-evaluates the gate only when
the runner model changed).

### Error codes

| Code | Meaning |
| --- | --- |
| `invalid_runner_model` | the runner declares a model/effort/profile twice (including Codex `--config model_reasoning_effort` and `--profile` flags), or names an invalid effort/profile |
| `model_fallback_configured` | the runner's args or command enable `--fallback-model` |
| `model_unpinned` | `strict` policy and the runner pins no usable model |
| `model_uncataloged` | `strict` policy and the model has no `[models]` entry |
| `model_not_offered` | the agent does not offer the declared model |
| `effort_not_offered` | the agent offers no such effort for the model |
| `model_mismatch` | the agent accepts a value but reports another one (also after load or during the run) |
| `model_confirmation_late` | a metered model on a transport that confirms after the start |
| `model_limit_missing` | a metered model has neither `limit_usd` nor `limit_tokens` |
| `model_untried` | a metered model has no valid trial record for this runner |
| `provider_not_allowed` | the model's provider (or vendor) is not on the project's list, or `strict` with no list |
| `invalid_model_billing`, `invalid_model_limit`, `invalid_model_policy`, `invalid_model_role`, `invalid_model_providers` | malformed configuration tables |

Each error leaves no tab, worktree or state behind. Under `warn` the first four
gates start the apply and mark the model `unpinned`, `unchecked` or with a
warning instead. A stop reason `cost_limit` is reported like a model mismatch.

### Cost and limits

Status, wake and review show the cost and tokens the agent reported, together
with the billing class and the configured limit. An unreported cost is shown as
`unknown`, never as zero; a `quota` model shows tokens without a currency
amount. Reported use is summed across the prompts of an apply, so a retrigger or
resume counts against the same limit. At 80 percent of a limit status records a
warning once; at the limit the turn is cancelled with `cost_limit` and the boss
is woken once.

Some agents report usage only at the end of a turn, so a limit can be overshot
by one turn. A provider-side cap (prepaid balance, project budget) is the hard
stop; the runtime limit is the second line of defence. A metered model needs a
token limit wherever the agent does not report cost. For OpenCode ACP sessions,
whose ACP usage carries tokens but no cost, the supervisor reads the
authoritative session cost from `opencode session export <session_id>` during
the turn and at settle, enforces `limit_usd`, and names cost/limit in wake and
status. A provider credit failure (for example `credit_balance_exhausted`) is
reported as `provider_credit_exhausted`, not generic `failed`; retriggering
requires the explicit operator flag `--confirm-provider-credit`. ACP retrigger
also supports `--fresh-session` to start a new session in the same worktree
while preserving cost accounting and the old session id under
`.acp.previous_sessions`.

Helper models of an apply are recorded in `model.seen`. A model the catalog
lists under `helpers` is allowed and only listed; a metered model that is not
declared stops the turn as a mismatch. `boss doctor` names the helper models the
agent configuration sets for a runner.

### `boss model`

```bash
boss model list  [--project <name|path>] [--json]   # runners, models, billing, limits, trial state
boss model check <runner> [--project <p>] [--start] [--json]  # handshake only; --start probes a native tab; sends no prompt
boss model trial <runner> [--project <p>] --confirm-spend 0.10
```

`list` and `check` are read-only. `check` probes the same configuration a
dispatch uses and names the offered models, efforts and modes. For a native
runner, `check` only verifies the command is on `PATH`; `check <runner>
--start` creates a throwaway tab in the current workspace at the project root
(so the documented folder-trust entry applies), starts the runner, retries a
fresh busy pane, waits briefly for ready or blocked, reads the pane, closes the
tab and returns `status: ok|blocked|fail`, `dialog`, `remedy`, `pane_tail` and
`argv`. A blocked result without a recognised dialog still reports `blocked`
with the pane tail. It sends no prompt, so it causes no model spend. A trial
runs one fixed prompt in an empty temporary directory with its own limit, sends
no project path or content, and writes a record under `$BOSS_STATE_DIR/models/`.
It needs `--confirm-spend <amount>` or a Spending / API cost amount in a mission
charter. Doctor, status and dispatch never start a trial themselves.

Onboarding a new model, in order:

1. Add a `[models]` entry (provider, billing, limit, optional `expect`/`helpers`).
   For a gateway also add `vendor`.
2. Add a runner that pins the model and effort, and add its name to
   `[model_roles]` where it should be used.
3. Add the provider (and vendor) to `[model_providers]` for every project that
   may use it.
4. Run `boss model check <runner>` and `boss doctor`; fix everything they name.
5. For a metered model, run `boss model trial <runner> --confirm-spend <amount>`
   and inspect the recorded model, effort, cost and tokens.
6. Dispatch a change. Only after `boss doctor` names no unpinned runner in use
   switch `unpinned` to `strict`.

## Worktree applies

A change can run in an isolated git worktree instead of the project checkout.
The base stays clean while the apply edits, tests and commits in its own
worktree; `boss finish` merges the branch back and removes the worktree.

Choose the mode in `boss.toml`:

```toml
[missions]
worktrees = "auto"   # auto | always | never, default auto
```

`auto` keeps today's base-checkout behaviour in this change. `always` sends
every dispatch into a worktree. `--worktree` and `--no-worktree` override the
configured mode on `boss dispatch` and `boss mission next`:

```bash
boss dispatch <change> --project <name|path> --worktree
boss mission next <slug> --project <name|path> --worktree
boss dispatch <change> --project <name|path> --no-worktree
```

Before the first worktree dispatch, commit the planning artifacts on the base
branch. `boss plan commit` stages and commits only `openspec/vision.md`,
`openspec/missions/` and `openspec/changes/` with the message
`plan: <change> artifacts`; code paths are never added:

```bash
boss plan commit <change> --project <name|path>
```

The result is `committed` with the commit id and paths, or `clean` when the plan
paths already match `HEAD`. Worktree dispatch refuses an uncommitted plan with
`plan_uncommitted` and a dirty base outside `openspec/` with `base_dirty`,
naming the paths. Commit or stash those paths first.

The worktree lives outside the project tree at
`$BOSS_STATE_DIR/worktrees/<sha1(project)>/<change>`, on branch
`boss/<change>`, in its own Herdr workspace. The apply state stays keyed by the
base project and change and records `worktree`, `branch`,
`worktree_workspace`, `base_head`, `merge_state`, `merged`, `merge_test`,
`merge_test_at` and `merge_test_output` and `kept`. `boss status <change> --project <base>` and `boss review` find the
apply from the base and read git, tasks, validation and tests from the
worktree; the mission and plan stay in the base. A legacy state without these
fields keeps the base-checkout behaviour.

`boss finish` verifies the worktree, merges `boss/<change>` into the base
(`--ff-only` when the base is still at `base_head`, otherwise a `--no-ff`
merge), runs the configured or detected test command on the merged base, then
closes every tab of the worktree workspace except the verified caller tab,
removes the worktree, deletes the branch and the state. Finish resolves the
caller tab once before any close and refuses with `caller_tab_unverified` when
it cannot. A finish that would remove a workspace hosting the caller tab
refuses with `caller_in_workspace`:

```bash
boss finish <change> --project <name|path>
```

A merge conflict aborts the merge, sets `merge_state=conflict`, keeps the
worktree and state, and reports `merge_conflict` with the conflicting paths. A
red integration test keeps the state with `merged=true` and
`merge_state=test_failed`, reports `merge_test_failed`, and lets a later
`boss finish` retry the test after the fix on the base. A test that exceeds its
budget keeps the state with `merge_state=test_timeout`, reports
`merge_test_timeout`, and retries with a larger budget without merging again
(see [Test gate](#test-gate)); the base-checkout finish path runs the same gate.
`--keep-worktree`
merges and tests but keeps the worktree, branch and state (`kept=true`,
`merge_state=done`) for inspection; `--no-merge` closes the apply tabs and keeps
them for a manual merge without recording a finish. `--discard` secures the
branch as `park/<change>-<timestamp>` and then removes the worktree, the
`boss/<change>` branch and the state, so the next dispatch starts clean. A later
`boss finish` cleans up either kept path. Closing the worktree tabs covers stale
tabs from earlier dispatches, not only the recorded one, and never touches
unrelated tabs in the base workspace. The caller's whole tab is excluded even
when the caller sits in a later split, and a failed pane listing closes nothing.

`boss park` keeps the worktree and branch for the human handoff. `boss resume`
reuses the same worktree and branch and starts a fresh agent there; `boss
retrigger` continues in the same worktree, or starts a new agent there when the
old one is gone. A missing worktree fails with `worktree_missing` instead of
silently using the base checkout. `boss doctor` reports a missing worktree
path, a `conflict`/`test_failed`/`test_timeout` state, an uncommitted change dir, orphaned
worktrees under the state root, a dirty base and an uncommitted plan.
`boss doctor --fix` removes only merged worktrees that belong to a kept or
finished state; unmerged worktrees are only reported. When both the worktree
directory and its recorded branch are gone, it removes the stale apply state so
the change can be dispatched again. Before removing a worktree it closes every
apply tab in that worktree workspace, reports each closed tab, and leaves
unrelated tabs in the base workspace untouched. Doctor never runs
`openspec init`; it only reports the command.

### Ownership, verified cleanup and orphan reaping

Every apply records a unique ownership marker (`ownership.token`) in its state
and exports it as `BOSS_APPLY_TOKEN` to the ACP supervisor and to a native
apply's Herdr tab, so the agent, PTY daemons, detached `setsid` test shells and
all their descendants remain attributable to that apply. The marker stays
stable across retrigger and resume; a new dispatch gets a new marker. The state
also records the session id history (`ownership.sessions`; ACP sessions are
appended on every new or restarted session, and native/review/plan tabs record
their session ids alongside it). Stopping an apply, its supervisor, its waiter
or a stale dispatch reaps the whole owned process tree: SIGTERM, a bounded
wait, SIGKILL escalation and a final verification. A process group or session
is signalled only when every member is owned; shared daemons and other applies
survive, and unkillable survivors are reported. `acp_stop_supervisor` waits for
the supervisor to exit, verifies it is gone and reaps remaining marker
processes instead of returning on the first signal.

Finish cleanup no longer swallows errors. `boss finish` (green cleanup,
`--discard`, `--keep-worktree`, `--no-merge` and the base-checkout path),
failed-dispatch rollback and merged `boss doctor --fix` cleanup stop the owned
tree first, clean recorded OpenCode sessions, then use one verified
worktree/branch helper. `--discard` creates and verifies its
`park/<change>-<timestamp>` backup branch before deleting anything. The helper
captures Herdr/git errors, uses `rm -rf` only on the canonical
`$BOSS_WORKTREES_DIR/<project-hash>/<change>` path after checking the project's
git common dir, removes only the targeted stale admin directory (never a global
`git worktree prune`), deletes the branch only after path and registration are
gone, and reports `{worktree_removed, branch_removed, worktree_present,
branch_present, herdr_removed, detail}`. Any incomplete removal keeps the state
with a `cleanup` record (`cleanup.state = "incomplete"` plus residuals) and
returns `cleanup_failed` (failed dispatch rollback uses
`worktree_cleanup_failed`); it never logs or returns `removed: true` until
removal is verified, and a retry converges.

Apply states record the host `boot_id`. `boss recover [--project <p>]
[--all-projects] [--json]` compares it with the current boot: it heals stale
`workspace_id`/`worktree_workspace` values from a live Herdr workspace,
restarts live native waiters, marks dead ACP supervisors, reports uncommitted
worktree work and names the explicit `boss retrigger <change> --note ...` next
step. It never retriggers or deletes work automatically. `boss doctor` reports
stale workspace ids (`workspace_ids`) and boot mismatches (`boot_recovery`).
The first read-only boss command also safely heals a nameless Explorer pane
(missing Herdr agent name or registry entry) when the workspace is not owned by
another living boss.

`boss status` reports an open apply's lingering owned processes
(`processes_owned` and `processes_owned_count`) and any incomplete `cleanup`
record without side effects. The waiter reports a settled pane with a
`1 shell still running` / `1 monitor still running` footer as
`waiting_background` without sending a false completion wake.

`openspec/journal.md` and `openspec/lessons.md` are boss-owned bookkeeping
files: they are excluded from the plan/worktree-dispatch/finish dirty gates
while every other `openspec/` or code change still blocks, and
`boss plan commit` still includes them. `boss doctor` adds an `apply_leftovers` check for
lingering owned processes, orphan worktrees/branches, stale boss worktree
registrations and cleanup-incomplete states, with pid, command, cwd and
ownership evidence; a process owned by a live apply is not flagged as an
orphan. `boss doctor --fix` is safe and idempotent: it verifies the canonical
path, project hash/common dir and `boss/<change>` naming, backs up unmerged or
dirty orphan work first (a `park/<change>-reaped-<timestamp>` backup branch,
including a commit of dirty/untracked work, or keeps the worktree and reports
why preservation failed), removes only this project's boss-owned worktrees,
branches and targeted stale admin dirs, terminates only orphaned process trees
and retries incomplete cleanup. Live applies, kept unmerged worktrees and
other projects are never touched.

Ghost OpenCode sessions are detected by the `ghost_sessions` doctor check: a
session whose directory is a missing boss worktree, whose owning state/sidecar
is stale/finished/discarded, or whose tab is permanently gone is reported with
id, title, directory and reason. `boss doctor --fix` builds a live-owner index
(open states, live tabs/sidecars, the caller session), stops orphaned session
processes by `OPENCODE_SESSION_ID`, then aborts and deletes only unowned
boss-owned ghosts and verifies absence; live/current sessions, unrecorded
base-project sessions and other projects are preserved. A failed abort/delete
keeps the state/sidecar record and stays visible on later doctor runs. Finish,
discard and permanent review/plan sidecar removal abort and delete recorded
sessions and keep the record on failure; park and interrupt preserve the
recorded session for resume. The helper calls `opencode session list --format
json`, `opencode api post /api/session/<id>/abort` and `opencode session delete
<id>` from the owning project directory.

Apply prompts tell agents to run tests synchronously through `boss test` and
not to leave background test processes behind. The runtime reaps owned test
shells on failed, cancelled or timed-out ACP turns and on stop, finish,
discard, park and rollback. `boss-acp-hygiene` remains the owner of test fixtures,
orphaned test supervisors and zero-byte `applies/*.acp.*.tmp` cleanup;
`boss-suite-lock` remains the owner of the shared suite lock and `boss test`
serialisation. This change adds no second suite lock and does not duplicate
those cleanups.

## OpenCode jobs

`boss` also has an additive OpenCode-only path that needs no Herdr, ACP
supervisor or tab. It starts an apply or review as an independent OpenCode
session, pins the role's full model selector, records the session and worktree
in a job state file, and wakes the boss by continuing the boss's own OpenCode
session.

```bash
boss job start <change> --role apply|review [--project <name|path>] [--prompt <text>]
boss job status <change> [--role apply|review] [--project <name|path>] [--json]
boss job collect <change> --role apply|review [--project <name|path>]
boss job cancel <change> --role apply|review [--project <name|path>]
boss plan start <scope> [--project <name|path>] [--prompt <text>] [--runner <name>] [--profile <name>] [--json]
boss review start <change> [--project <name|path>] [--runner <name>] [--profile <name>] [--json]
```

The OpenCode job roles live under `[jobs]` in `boss.toml`; each value is a full
selector `provider/model#variant`, where the variant is the reasoning effort.
The tab roles (`plan`, `apply`, `review`, `boss`) use `[roles]` (see Role
runners above).

```toml
[jobs]
apply = "deepseek/deepseek-flash#max"
review = { selector = "claude-agent/claude-opus-5#xhigh", agent = "boss-review" }
review-gpt = { selector = "openai/gpt-6.2-sol#xhigh", agent = "boss-review" }
plan = { selector = "openai/gpt-6.2-sol#xhigh", agent = "boss-plan" }
boss = "openai/gpt-6.2-sol#max"
```

The variant must be pinned here or on the session/agent; the root `model`
default in `opencode.jsonc` does not retain it. An unknown variant fails the
start instead of falling back to another effort. `./install.sh` installs the
three OpenCode agent profiles: `boss-apply`, `boss-review` and `boss-plan`. The
`boss-review` profile is the OpenCode review agent; the prompt asks it not to
edit code. Add a role per reviewer (`review`, `review-gpt`) when two
independent models should review the same commit; each role has its own state
and result.

The repository ships no `boss.toml` template. In a generated
`~/.config/openspec-boss/boss.toml`, add `plan = "plan-gpt"` to the existing
`[roles]` table, then add these tables:

```toml
[runners.plan-gpt]
kind = "opencode"
model = "openai/gpt-6.2-sol"
variant = "xhigh"
agent = "boss-plan"
commit = "explorer"

# The additive boss job API keeps its own selector and agent:
[jobs.plan]
selector = "openai/gpt-6.2-sol#xhigh"
agent = "boss-plan"
```

Plan on GPT-6.2 Sol at xhigh, apply on DeepSeek, review on another vendor than
the apply (for example Claude Opus 5 at xhigh); a review and the apply by the
same vendor are a gap, not an independent review. `plan-gpt` is a native
OpenCode tab runner here; do not give it `start = "acp"` or the tab adapter
refuses it. The job API selects its model through `[jobs.plan]` independently.

A job creates (or reuses) the change's `boss/<change>` worktree, starts
`opencode run` there and stores the job in
`$BOSS_STATE_DIR/jobs/<project-hash>-<change>-<role>.json`: phase, session id,
worktree, branch, base/reviewed SHA, selector, agent, round, pid, waiter and
result. The OpenCode JSON stream supplies the session id. A detached waiter
waits for the process, records a structured result and continues the boss
session with `opencode run --session "$OPENCODE_SESSION_ID"`; a failed wake is
retried with backoff while the result stays readable.

`collect` returns only the JSON result (`status`, `stop_reason`, `session_id`,
`selector`, `worktree`, `cost_usd`, `tokens`). A review job also carries
`verdict` (`clean` or `findings`) and `review_file`; a review without a verdict
is rejected by `collect`. `cancel` stops the turn and waiter but keeps the
session, worktree and state.

`boss plan start` opens a `plan-<scope>` tab (or `plan-<tag>--<scope>` for a
tagged agent) in the Explorer's workspace with the resolved plan runner; it
creates no worktree, no apply state file and no waiter, only a plan sidecar at
`$BOSS_STATE_DIR/plans/<project-hash>-plan-<identity>.json`.
The prompt begins with the engine's explore command (`/opsx-explore` on
OpenCode, `/opsx:explore` on Claude Code, `$openspec-explore` on Codex) and
names the propose command only for the step after the exploration. Planning may write
`openspec/`, but not code. `boss review start <change>` opens or reuses
`review-<change>` (or its tagged identity) in the apply or worktree workspace
with the resolved review runner and keeps that session for the fix round. The
additive `boss job` command remains for compatibility; the skill no longer uses
it for plan or review.

## Test gate

`boss test`, `boss review` and `boss finish` run the project's test command with
a persistent, per-project budget. Configure it in `boss.toml`; the key is the
registered project name from `[projects]`:

```toml
[tests.shop]
command = "nice -n 10 taskset -c 0-2 npx vitest run"
timeout_s = 1800
```

`command` is optional: without it the detected command (`just test`,
`npm test`, `pytest`, `make test`, `./tests/run.sh`, `./scripts/test.sh`) runs
with the configured budget. The two repository conventions come last and only
when the file is executable, so a project manifest keeps precedence. The legacy
string form stays valid and means "this command, default budget":

```toml
[tests]
shop = "npm test"
```

The budget is resolved as:

1. `BOSS_REVIEW_TEST_TIMEOUT_S`, when it was explicitly set for this process;
2. `[tests.<project>].timeout_s`;
3. 300 seconds.

A configured value must be a positive integer number of seconds; zero,
negative and non-numeric values are rejected with `invalid_test_timeout`
naming the project. The budget is a hang guard, not a liveness check: raise it
for a suite that legitimately needs longer, and do not wrap the suite in an
outer `timeout` shorter than the budget.

`command` and `timeout_s` belong together. The budget must exceed the runtime of
the whole suite on this machine with margin: the suite is run inside the merge
step, and a budget below it turns a green change into `merge_state=test_timeout`
with the merge already applied. A suite that takes eight minutes needs a budget
well above 480 seconds; the safe form is to measure the suite once and set the
budget to roughly twice that. `[tests]` (the string form) cannot carry a budget
of its own and always uses the default 300 seconds, so use the table form for
anything slower.

A test that exceeds its budget is a `timeout`, not a red test. `boss review`
reports `quality.tests.result` as `pass`, `fail`, `timeout` or `not_run`
together with `timeout_s` and the log path. `boss finish` records
`merge_state=test_timeout` and `merge_test=timeout`, keeps the worktree and
state, and reports `merge_test_timeout` with the budget and log path. Raise the
budget and run `boss finish` again: the merge is skipped, only the test reruns,
and a green result finishes and cleans up as usual. A red test keeps
`merge_state=test_failed` and `merge_test_failed`.

Every review and finish test writes its output to a log under
`$BOSS_STATE_DIR/logs/` (the path is reported). On a timeout or failure the
apply state also keeps `merge_test_at` and `merge_test_output`
(`{path, tail}` with the last 40 lines). A timed-out apply counts as unfinished
for `[missions] max_parallel` and appears in `boss status` as
`merge: test_timeout (... test: timeout)`.

### Shared suite lock and `boss test`

Run tests synchronously and do not leave background test processes behind;
stop any test process before ending the turn.

All boss-managed test runs share one host-wide `flock` file at
`$BOSS_STATE_DIR/locks/suite.lock`:

- `boss test [<change>] [--project <name|path>] [--json]` runs the configured
  or detected test command in the apply's live worktree (or the project
  checkout), streams the output and exits with 0 (pass), 1 (fail) or 124
  (timeout). It needs no Herdr pane. `--json` adds the result, command, root,
  log, timeout, exit code and lock fields.
- `boss review` holds the lock around its deterministic test run.
- `boss finish` takes the lock before merging and holds it through the base
  test; a lock timeout returns `suite_busy` without merging or recording a test
  failure.

The wait is bounded by `BOSS_SUITE_LOCK_TIMEOUT_S` (default 3600) and does not
count against the project's test timeout. While a run waits, it reports the
holder (project, change, pid, start time, command). The lock is on by default;
switch it off for a fast server in `boss.toml` (the boolean key lives next to,
and can coexist with, the per-project `[tests.<project>]` tables):

```toml
[tests]
suite_lock = false

[tests.shop]
command = "npx vitest run"
timeout_s = 1800
```

or for one process with `BOSS_SUITE_LOCK=off` (`on`/`1` forces it on and wins
over the config). Off opens no lock file and keeps the old behavior; `boss
doctor` and `boss status` show `suite_lock: on|off` and the current holder.

The queue is FIFO and reports its position on stderr; a request for the same
project, change, SHA and command as a running holder waits for and adopts that
holder's result (`adopted: true`) instead of running the command twice. In
`boss test --json`, waiting notices and command output are on stderr and stdout
is pure JSON. `boss run-locked [--project <p>] [--change <c>] [--json] --
<command>` runs builds or filtered tests under the same lock queue; the apply
prompt directs heavy commands there. `[tests] max_heavy_runners = N` (or
`BOSS_MAX_HEAVY_RUNNERS=N`, default 1) allows up to N concurrent heavy slots;
status/doctor list the holders. A configured test command or relative script
that is missing is reported as `test_command_missing`, never as a red timeout
or fail.

## Parallel missions

`[missions] max_parallel` (default `1`) is the hard cap on concurrently running
applies. Raise it in the project config or for one process:

```toml
[missions]
worktrees = "auto"
max_parallel = 2
```

```bash
BOSS_MAX_PARALLEL=2 boss mission next v1 --project shop
```

The limit is global and counts running applies across projects. A parked,
finished or merged/kept apply does not consume a slot; a `test_failed`,
`test_timeout` or `conflict` state does, because the change is unfinished. A
dispatch beyond the
limit returns `parallel_limit` with `current`, `max` and `slots_free` and starts
nothing. `BOSS_DISPATCH_MAX_APPLIES`, `BOSS_DISPATCH_MIN_FREE_MB` and
`BOSS_DISPATCH_MAX_LOAD` remain advisory resource warnings; a user who raises
`max_parallel` above `BOSS_DISPATCH_MAX_APPLIES` should raise that warning too.

Above one, every apply uses the worktree lifecycle: `worktrees = "auto"`
resolves to a worktree, and `--no-worktree` or `worktrees = "never"` is refused
with `worktree_required`. Commit the plan and keep the base clean first. A
limit of one keeps the existing serial base-checkout path.

### Locks

Declare what a change touches on its mission bullet:

```markdown
- feat-a (runner: opencode-flash; touches: src/auth, deps)
- feat-b (runner: opencode-flash; touches: none)
- feat-c (runner: opencode-flash)
```

`touches:` is a comma list of resource keys or path prefixes. Locks match
exactly (`deps`, `test-env`, `port:3000`, `db:shop`) or by path prefix when both
sides contain `/` (`src/auth` overlaps `src/auth/login`; a trailing slash is
ignored). A lock without `/` never prefix-matches a path. `touches: none`
declares that the change shares nothing; a missing annotation leaves the change
undeclared and exclusive, so it waits for every running or unmerged apply.

Locks are scoped to the base project in this version: `port:3000` serialises
applies in one project, not machine-wide. A manual dispatch outside a mission
uses `--touches`:

```bash
boss dispatch feat-a --project shop --touches "src/auth, deps"
boss dispatch docs-fix --project shop --touches none
```

`boss dispatch` and `boss mission next` check locks before creating a worktree
or tab and return `lock_conflict` with the holding change. Holders are running
applies, parked applies with a worktree, and `conflict`/`test_failed`/
`test_timeout` states. A merged green kept worktree holds no locks. Releasing a lock means merging or
finishing the holder; there is no manual release command.

### Filling slots

`boss mission next` skips changes that already have an apply state (the
documented check-off path for a parked change whose tasks are all checked stays
available), skips changes whose locks conflict, and returns `no_startable` with
the blocking holders when nothing else can start. The shared RUN procedure
fills free slots: it repeats `boss mission next` while the result is `started`
and stops on `parallel_limit`, `no_startable`, `waiting_human`,
`mission_complete` or a non-null `resource_warning`. Running applies continue in
every case. After a wake, review and finish or retrigger the finished change,
then refill. At limit one the procedure dispatches once and waits as before.

`boss mission status` shows `max_parallel`, `running`, `slots_used`,
`slots_free` and per-change `running`, `touches` and `declared`. `boss status`
adds `touches`, `declared` and `merge_state`.

### Overlap backstop

`boss review` compares the changed files of the current worktree with those of
the other running, parked and test-failed worktrees of the same project and
returns `overlaps: [{file, changes:[...]}]`. It does not merge, rebase or
resolve; the Explorer uses the report to order merges or retrigger. A stale
lock therefore cannot merge into the same file silently.

### Assignment in PLAN

The vision P4 pass writes `touches:` on every mission bullet: source paths or
directories the change will edit and shared resources (`deps`, `test-env`,
`port:<n>`, `db:<name>`). Use `touches: none` for an isolated change; omit the
annotation only while uncertain, which makes the change exclusive. `boss
doctor` warns for every mission change without a declaration when
`max_parallel > 1`, and reports the effective limit including the
`BOSS_MAX_PARALLEL` override.

## Reconcile gate

`boss reconcile <slug> --json` is read-only context. Before starting a change
after the mission has a finish or park boundary, record that the remaining plan
was checked:

```bash
boss reconcile <slug> --project <name|path> --done <change>
boss mission next <slug> --project <name|path> --dry-run
boss mission next <slug> --project <name|path>
```

`--done <change>` writes a mission-level `reconcile_done` marker for exactly
that change. `mission next` refuses with `reconcile_required` when the marker is
missing or older than the latest mission finish/park. `--dry-run` shows the
selected change, runner and reconcile state without claiming, starting an agent
or writing apply state. `--skip-reconcile` overrides the gate and records a
`reconcile_skipped` event plus a journal entry.

Before `dispatch` and `mission next` start an apply, boss runs
`openspec validate <change> --strict`. A red change returns `change_invalid`
with the validator output and starts nothing; fix the artifacts first.

Command results that are JSON go to stdout; logs, warnings and errors go to
stderr, so `boss park … | jq` and the other JSON commands stay parseable.
`boss status` and `boss doctor` without `--json` are explicitly text output.

Stop an apply deliberately with `boss interrupt <change>`; the runner's
`interrupt_keys` (default opencode `esc esc`, Claude `esc`) are sent, the event
log and journal record the interruption, and the next wake is reported as
`interrupted` instead of `done`/`idle`. For an ACP apply it also closes the
transcript tab by default; `--keep-tab` keeps it for inspection. The state and
worktree stay readable, and a later `boss retrigger` clears the marker (and
opens a new apply tab when the recorded one is gone).

`boss wait --all` is scoped to the caller's project, or to its Herdr
workspace when no project is available; `--all-projects` performs the explicit
global pass. `boss doctor --fix` removes registry entries whose pane no longer
hosts an agent; moved living entries are only reported.

## Caller identity and wake routing

Before `claim`, `dispatch`, `mission next`, `retrigger`, `resume`, `park`,
`finish` or `answer` records a boss identity, boss verifies the caller. The pane
in `HERDR_PANE_ID` must be alive, belong to `HERDR_WORKSPACE_ID`, and have a cwd
related to the calling process. A missing `HERDR_WORKSPACE_ID` is rejected even
when the pane id is alive. Boss also compares the caller's agent session id
(environment or foreground `--session-id`/`--resume`) with the pane's Herdr
`agent_session`; a stale pane fails with `caller_pane_mismatch`, and a fork or
background session that inherited an old pane fails with
`caller_session_mismatch`. Both mismatches write nothing. The error names the
pane found by walking the process ancestry of the calling process, so the
likely real pane is visible.

The waiter watches the pane id, not the agent name. If `herdr agent wait` fails
but the pane still hosts an agent, it refreshes the name and keeps waiting; it
reports `lost` only after both `agent get` and `agent list` show no agent on
the pane.

Use an explicit target instead of editing environment variables by hand:

```bash
boss dispatch <change> --as <pane|agent>
boss retarget <change> --to <pane|agent>
boss claim --as <pane|agent> [--name <name>] [--force]
```

`boss retarget <change>` is state-only: it moves a running apply's dispatcher to
the verified caller or `--to` target, updates the dispatcher fields and records
a `retarget` event. It never claims, renames or writes a
`bosses/<workspace>.json` entry; without `--to` the target is the current pane.
`boss claim --as` is the separate registry repair. A claim that would rename a
pane already carrying a different living boss name registered in
`bosses/*.json` is refused with `boss_exists` unless `--force` is explicit; the
auto-claiming commands (`dispatch`, `session`, `retrigger`, `finish`, `answer`,
`park`, `resume`) never force. The claim result is honest: `already_claimed`
means nothing changed, `claimed` means a previously unnamed pane was registered,
and `renamed` means the pane name or registry value changed. Read-only commands
(`status`, `review`, `wait`, `doctor`) keep working with a stale environment.

A dispatch records the dispatcher name, pane, workspace, cwd and scope flags in
the apply state. Wake order stays dispatcher -> workspace boss ->
`BOSS_AGENT_NAME`. The dispatcher is woken only when it is alive and either in
the apply's workspace or explicitly recorded as cross-workspace
(`boss_cross_workspace`). Its recorded cwd must also be related to the apply
project, or it must be explicitly recorded as cross-project
(`boss_cross_project`). A workspace boss with a known unrelated cwd is treated
the same way. A verified dispatch from another workspace or project records the
corresponding flag and returns a warning. `boss status` and `boss review` show
the next wake target, skipped candidates with their reason, and the last
successful or failed wake.

If a session moved between Herdr panes, it inherits the old `HERDR_PANE_ID` and
`HERDR_WORKSPACE_ID`. Before this check, a dispatch from such a session recorded
the foreign pane as the dispatcher and the waiter woke a boss in another
project. The check now fails closed on that pattern. Legacy apply state is still
readable: an old same-workspace dispatcher without the new fields keeps
receiving the first wake, an old state without `boss_cwd` keeps the
workspace-only check, and an old cross-workspace or same-workspace
wrong-project dispatcher is skipped (the missing flags read as `false`) until
`boss retarget <change>` repairs it. In particular, an old same-workspace apply
whose recorded `boss_cwd` is unrelated to the apply project is skipped as
`cross_project`; retargeting to the correct pane records the right scope and
restores the wake. That fail-closed behavior is intentional; `boss doctor`
names affected applies and suggests the retarget.

## OpenCode V1 and V2

The boss runtime supports both OpenCode major versions and detects the
installed one with `opencode --version` before it starts an OpenCode runner.
The detected version and the permission mode are stored as
`opencode_version` and `permission_mode` in the dispatch/session JSON and in
the apply state; `boss status` shows them in text and JSON.

The tab spike confirmed that `opencode mini` is an interactive Herdr agent and
accepts `--model provider/model#variant` (DeepSeek `#max`, GPT-6.2 Sol
`#xhigh`); Claude Code is recognised as a Herdr agent as well and accepts
`--model` and `--effort`. On V2 the shared daemon ignores `OPENCODE_CONFIG*`;
only `--standalone` honours it. The tab adapters therefore pin the model and
effort in the start argv instead of a per-tab environment, and a per-tab
`--standalone` server would lose the shared session store.

`send_prompt` verifies a stalled prompt before deciding: every submission
carries a one-off delivery tag, and it reads the pane for that tag and checks
the agent state. Only a documented rejection before input (`agent_blocked`) is
retried. A stall or timeout without the tag is ambiguous: it reports
`prompt_delivery_unknown`, keeps the tab open and never resends.
A delivered prompt is never sent twice; a new tag, or a working state that did
not predate the submission, counts as delivered. An unknown delivery also
keeps a native worktree apply's checkout, branch and state instead of rolling
the dispatch back.

- **OpenCode V2** uses one shared background server. Boss adds the native
  `--auto` flag when the runner has no explicit `args` (or `args = []`) and does
  not set `OPENCODE_CONFIG_CONTENT`. A per-tab inline allow-all would be read
  by the shared server and could leak into unrelated sessions, so V2 must not
  rely on it.
- **OpenCode V1** keeps the existing behavior: without an explicit `env`,
  boss passes the inline `OPENCODE_CONFIG_CONTENT={"permission":"allow"}`
  default. Nothing changes for an existing V1 project.

Explicit runner configuration always wins. A non-empty `args` list is passed
as is, and an explicit `env` list prevents boss from adding any default. A
version that cannot be parsed produces a warning and keeps the conservative
V1/legacy path rather than assuming V2.

For V2, `boss doctor` reads the effective configuration with
`opencode debug config` and falls back to `opencode api get /api/config` when
that query fails. It warns about broad deny rules for shell, edit, read or
external-directory actions, and warns when an explicit OpenCode runner `args`
list omits `--auto`. If neither query works, the check is a warning that names
the failed query; it never claims success. For V1, doctor keeps the tab
environment check.

The installer runs `herdr integration status` after
`herdr integration install opencode` and requires the line
`opencode: current`; it also installs `codex` and requires `codex: current`.
If the opencode integration is missing or stale, the install fails with a hint
to update Herdr to a version that ships opencode integration v13 or newer; a
stale or missing codex integration fails with an update hint naming
`herdr integration install codex`. That turns silent agent-state failures into
install-time errors. The Claude integration path stays lenient.

### Migrating an existing `boss.toml`

An existing OpenCode runner with `args = []` needs no edit: under V2 boss
automatically adds `--auto`, and under V1 it keeps the inline permission
default. To take full control, set a non-empty `args` list explicitly. If that
list omits `--auto` on V2, boss uses exactly the configured arguments and
`boss doctor` reports the missing auto mode as a warning. An explicit `env`
list likewise replaces the V1 default.

`--auto` is a per-invocation flag on the shared V2 server. If you need a
private server per apply instead, add `--standalone` to that runner's explicit
`args`; this is an explicit isolation option, not a default, because it starts
and manages a separate server process.

## ACP runner (OpenCode)

OpenCode is not a Herdr-native agent kind, but it exposes an ACP server
(`opencode acp`). A runner with `start = "acp"` is driven by the bundled
`boss-acp` supervisor over stdio: session lifecycle, model and effort selection,
permissions, cancellation, resume and a JSONL transcript. The apply tab still
exists for a human view, but it only tails the transcript and hosts no agent;
no behavior reads the pane.

An ACP runner is apply-only: `boss session` rejects it with
`acp_session_unsupported`. The native `opencode` runner remains for
`boss session`. `command` names the agent binary that speaks ACP; `args` and
`env` are native-only and have no effect on an ACP child, while `model`,
`effort`, `mode`, `policy`, `deny` and `apply` are the supported knobs.

An OpenCode ACP runner uses the user's global `~/.config/opencode` and
`~/.local/share/opencode`, so `isolate = false` is required and `mode = ""`
because OpenCode advertises no session modes. Each named runner pins one
model/effort pair; the configured default is one of them:

```toml
default = "opencode-deepseek"

[runners.opencode-deepseek]
start = "acp"
command = "opencode"
model = "deepseek/deepseek-flash"
effort = "high"
mode = ""
isolate = false
policy = "allow"
commit = "explorer"

[runners.opencode-openai]
start = "acp"
command = "opencode"
model = "openai/gpt-6.2-sol"
effort = "high"
mode = ""
isolate = false
policy = "ask"
commit = "explorer"
deny = ["git push --force*"]
apply = "Follow the returned tasks."  # optional extra instructions
```

The supervisor sets the model first and then the effort, because the offered
levels depend on the model, and reads both back from the configuration the
agent returns. No prompt is sent until they equal the declared values. It
repeats the confirmation before every prompt and after `session/load`; a loaded
session that returns no config options fails with `model_mismatch`. A later
`config_option_update` that deviates cancels the turn, keeps the declared value
and wakes the boss once. A model or effort the agent does not offer fails the
dispatch with `model_not_offered` or `effort_not_offered` and names the offered
values.

`boss dispatch <change> --runner opencode-deepseek ...` starts the supervisor
detached. It sends the apply prompt over ACP; the prompt runs
`openspec instructions apply --change <change> --json` and never depends on a
slash command. `session/update` notifications are appended to a JSONL
transcript and shown in the apply tab. `boss status` reads the state file and
the transcript tail, not the pane.

### Dispatch runs the installed runtime

A dispatch uses the installed runtime (`~/.local/bin/boss` and `boss-acp`), not
the repository branch the Explorer reads. A merged runtime change therefore has
no effect until it is installed:

```bash
./install.sh
boss --version                     # names the installed commit and origin
```

Before trusting the first ACP apply after such a change, check its state:
`transport` must be `"acp"` and `acp.model` must name the runner's model while
`acp.mode` is `null` (`boss status <change> --json`). Without them the dispatch
came from an older runtime and keeps the old behaviour, including
world-readable transcripts and no permission queueing. Re-run `./install.sh`
and dispatch again instead of debugging the change.

The status JSON names what drives the session and what it waits for:

| Field | Meaning |
| --- | --- |
| `runner` | the configured runner (`opencode-deepseek`); the aggregate row shows it too |
| `acp.model`, `acp.effort`, `acp.mode` | the declared model, effort and mode applied to the session |
| `model` | declared/confirmed model and effort, source, provider, billing, cost and tokens (see Models, effort and cost) |
| `acp.last_update` | the last message text or tool activity (at most 200 characters). Streamed chunks are joined per message id; usage-only and whitespace-only chunks do not overwrite it |
| `pending_permissions` | every pending request with tool-call id, command and options |
| `pending_permission` | compatibility alias for the first entry; `null` when nothing is pending |
| `acp.stalled` | `true` while a working turn has made no progress and the boss has been woken about it |
| `acp.child_alive`, `acp.reader_alive` | whether the ACP child and the protocol reader are alive; the stall wake names both |
| `acp.last_activity_at` | when the last transcript entry arrived; `boss status` prints its age |
| `acp.transport_lost_reason` | why the protocol reader stopped; set with `last_stop_reason: transport_lost` |

The aggregate `boss status` derives liveness from the same process as the
per-apply view: for an ACP apply that is the supervisor pid, so a live
supervisor is never printed as `waiter: DEAD`. The aggregate row also names the
pending count and the pending tool-call ids.

Permissions are a policy, not a prompt: a command matching `deny` is rejected
before it runs, a read-only tool or an allowed request proceeds, and with
`policy = "ask"` an unmatched request stays pending. Every pending request is
queued independently by tool-call id, so concurrent requests are reported
together and answering one never discards another. The apply reports `blocked`
and `boss status` lists every pending tool call with its id, command and
offered options:

```bash
boss status <change>                                # all pending requests
boss answer <change> allow_once --tool-call <id>    # answer one request
boss answer <change> allow_once <id>                # same, positional form
boss interrupt <change>                             # cancel every pending request; close the apply tab
boss interrupt <change> --keep-tab                  # keep the apply tab for inspection
```

With exactly one pending request the option alone is still enough; with more,
an answer without a tool-call id is refused with `ambiguous_pending` and names
the ids.

One blocked transition wakes the boss once, however many requests arrive
before the first answer: the wake names the number of pending requests and their
ids, and the flag clears when the last request is answered. A new blocked
transition wakes again.

### Turn bounds

An ACP turn is bounded twice, and both bounds are configurable:

- `BOSS_ACP_TURN_TIMEOUT_S` (default `7200`, two hours) is the longest a turn
  may wait for the prompt response. On expiry the supervisor sends
  `session/cancel`, records `turn_timeout` as the stop reason, ends the turn and
  wakes the boss. `0` disables the timeout explicitly.
- `BOSS_ACP_STALL_S` (default `1800`, thirty minutes) is the longest a `working`
  turn may go without transcript progress. The supervisor checks every
  `min(30 s, BOSS_ACP_STALL_S / 2)`; when the interval passes it wakes the boss
  once with state `stalled` and the last activity, and sets `acp.stalled`. Any
  new transcript entry clears the flag and restarts the timer, so a turn that
  recovers can be reported as stalled again later. A `blocked` turn waits for
  the Explorer and is never a stall. `0` disables the check.

The defaults sit above the longest expected command (the full suite takes about
eight minutes) so a normal `./tests/run.sh` is not a stall. A tool call that
keeps emitting `tool_call_update` is progress; a silent tool call is not, which
is why the stall interval, not the tool-execution time, is the measure. Raise
both values for a project with a longer run rather than disabling them.

### Protocol reader and lost transport

The reader accepts long ACP lines, because one whole-file edit is serialized in
a single line. `BOSS_ACP_LINE_LIMIT` (default `67108864`, 64 MiB) bounds one
line; a longer line is skipped, reported once with its size in the supervisor
log, and reading continues with the next line. The supervisor and the doctor
probe start the child with the same limit. A skipped line that was the response
to an open prompt ends that turn as `transport_lost` instead of waiting for the
timeout.

A reader that stops never does so silently. Every exit sets `acp.reader_alive`
to `false`, fails the open request and runs the close handler once. If the child
is still alive the turn ends as `transport_lost` with
`acp.transport_lost_reason`, not as `end_turn`, `cancelled` or `turn_timeout`;
the boss is woken exactly once with the last activity, its age, and whether the
child and reader are alive. `boss retrigger` after a lost end stops a child that
still runs, resumes the recorded session when the agent advertises
`session/load`, and otherwise opens a new session in the same worktree; the
command is never refused with `turn_active` and no uncommitted file is touched.

`boss finish` cancels the open prompt first, closes the child and the session,
and ends the supervisor within `BOSS_ACP_SHUTDOWN_BUDGET_S` (default `15`
seconds). Finishing works while a prompt is unanswered, and an apply state that
was already removed does not make the supervisor crash. No supervisor process,
control socket or heartbeat file is left behind.

An automatic allow always selects the agent's `allow_once` option and never
`allow_always`, so it cannot create a persistent agent-level grant. If the agent
offers no allow-once option, the request stays pending (fail closed) and the
supervisor logs why. An Explorer `allow_always` answer is recorded as an
apply-scoped grant in `acp.apply_allows`, sent to the agent as `allow_once`, and
kept for the rest of the apply; every matching request is auto-allowed. Nothing
is written to a global agent permission store.

`allow_always` is an agent-level grant in the agent's own model: it applies to
every later session of that agent, not only to this apply. The runner therefore
never creates one and maps an Explorer's `allow_always` answer to the
apply-scoped `acp.apply_allows` above. OpenCode's own `opencode.jsonc`
permission setting is the outer boundary: a broad
`"permission": "allow"` applies to every session and lets tools run without a
request, so the ACP `policy` and `deny` gate only the requests OpenCode actually
sends. The grant only skips the prompt; only an OS sandbox or a separate user
confines what the shell can do.

`boss interrupt` sends `session/cancel` and never keystrokes; it records the
`cancelled` stop reason and cancels every queued request first. If the agent does
not confirm within `BOSS_ACP_CANCEL_TIMEOUT_S`, the state records
`cancel_unconfirmed` and the boss is woken. By default interrupt closes the
transcript tab after the cancellation and clears `tab_id`/`pane_id`;
`--keep-tab` preserves the tab and records `tab_kept: true`. The state and
worktree stay readable, so a later `resume`/`retrigger` reuses the live tab or
creates a new transcript tab. `boss finish` closes the session
(`session/close`) and stops the supervisor.

### OpenCode configuration

An OpenCode ACP runner uses the user's global `~/.config/opencode` and
`~/.local/share/opencode`: the same provider configuration, credentials,
plugins, sessions and permission setting the interactive `opencode` uses.
`isolate = true` is rejected at dispatch with `acp_isolate_unsupported`, and
`boss` creates no per-apply profile and no permission store. A supervisor
restart and a resume reuse the same global configuration.

The global OpenCode configuration is **not a filesystem sandbox**: the shell,
write and edit tools still run with the user's OS permissions and reach every
path that user can reach. Only an OS sandbox (a container, a sandboxed unit) or
a separate user confines them; the worktree only keeps parallel applies out of
each other's index. Because OpenCode may approve a tool itself, the global
`opencode.jsonc` permission setting is the real boundary; `boss doctor` reports
it as such.

### Transcript and log privacy

The transcript below `$BOSS_STATE_DIR/transcripts/` and the supervisor log
`$BOSS_STATE_DIR/logs/<change>-acp.log` are created with mode `0600`. Both hold
full commands, tool output and model text, so they are readable by the operator
only. The supervisor chmods the file on every append, so a transcript created
world-readable by an older runtime is corrected the next time it is written.

A transcript is retained until the operator removes it. `boss finish` deletes
the state file and the socket, but keeps the transcript: it is the evidence for
the finished apply and for a later audit. Rotation keeps one previous file
(`<transcript>.1`) with the same mode. A cleanup (a cron job or a manual `rm`)
is an operator decision; no retention policy is implemented.

### Doctor and the effective policy

`boss doctor` also checks every native Claude runner that uses
`bypassPermissions` (explicitly in `permission_mode` or `args`, or inherited
from the Claude tab default when `permission_mode` is omitted). It reads
`~/.claude/settings.json` and `~/.claude.json` with `jq` and reports missing
entries as warnings, never failures, without editing or creating either file:
- set `skipDangerousModePermissionPrompt = true` in `~/.claude/settings.json`
  to skip the bypass-permissions warning;
- trust the project root and each worktree root with
  `projects["<path>"].hasTrustDialogAccepted = true` in `~/.claude.json` to
  skip the folder-trust dialog.

The Claude start dialogs are never confirmed automatically. The runtime
recognises `Bypass Permissions mode` and `Do you trust the files in this
folder?` in the pane, returns the remedy with the failure, and closes the tab
after reading the pane. `boss model check <runner> --start` exercises the same
start in a throwaway tab and returns `ok`, `blocked` (with the `pane_tail` and
remedy) or `fail` with `argv`; it sends no prompt.

`boss doctor` validates every configured ACP runner: the command is on `PATH`,
`isolate` is `false`, the handshake succeeds (`initialize` + `session/new`), and
the configured model, effort and mode are offered (a mismatch names the
available values). It also reports the effective OpenCode permission
configuration, unpinned runners and the mission changes that use them, a
missing catalog entry or limit, the trial state and the helper models the agent
configures. An ACP runner is skipped by the Herdr integration and `kind` checks.

The probe starts the command with the user's global OpenCode configuration, so
a model the dispatch can select is not reported as missing. It sends no prompt.
It closes its session and deletes it where OpenCode supports deletion; otherwise
it reports the empty session that remains.

The policy check reads the effective OpenCode rules with
`opencode debug config` (falling back to `opencode api get /api/config`) and
verifies that a `deny` pattern is covered. It never reads or writes a separate
agent permission store. A broad `"permission": "allow"` in `opencode.jsonc` is
reported as `broad allow`, the actual boundary, not as ACP policy enforcement;
an explicit deny rule covering every pattern is reported as `verified`. A
missing rule is reported as `missing` and names the pattern to add.

For an OpenCode runner the doctor also reads the effective configuration and
warns when it enables a known memory plugin (`opencode-supermemory`, `mem0`,
`memory` and similar). Such a plugin can add text from earlier sessions to a
prompt and make an apply mistake an old summary for its task. The warning names
the plugin and the way to leave it out for the boss runner (a per-runner
`env` entry that starts OpenCode without it); the doctor changes no file.

The supervisor persists the session id, model, effort, mode and last stop
reason. After a crash, `boss resume` calls `session/load` when the agent
advertises it, replays the updates into the transcript (duplicates are skipped
by message and tool-call id) and confirms model and effort again before any
prompt. Without `loadSession` the apply is reported as `unresumable` and
`boss retrigger` starts an explicit new session instead of silently editing the
same worktree twice. A dead supervisor frees its concurrency slot and wakes the
boss; the declared resource locks remain until the apply is finished.

## Trust model and limits

The apply agents are the only place where the runtime deliberately hands over
control, so the boundaries are worth stating once:

- **Broad permissions by design.** An apply tab runs its agent with
  auto-approval (`OPENCODE_CONFIG_CONTENT` with allow for OpenCode V1,
  `--auto` for V2, `--permission-mode bypassPermissions` for Claude). The
  reason is the same in every case: a session that stops on a permission
  prompt is a session nobody wakes up, and the whole loop assumes nobody is
  watching.
- **The charter is the boundary.** What an apply may do (branches, pushes,
  destructive operations) is decided before the run in the mission charter and
  enforced by the agent reading the skill. That is a prompt-level boundary, not
  a sandbox.
- **The deny list is defence in depth.** Every apply additionally gets a small
  list of commands it never needs (`BOSS_POLICY_DENY_DEFAULT`: force-push,
  mirror-push, `git push --delete`, `git filter-branch`, `git filter-repo`).
  For a `claude` runner the dispatcher passes them as `--disallowedTools`. For
  OpenCode the agent reads the deny rules from its own configuration, so
  `boss doctor` and every dispatch result report a `policy` object: `enforced`,
  `verified`, `missing`, `unavailable` or `off`. A runner can tune the list with
  `deny = [...]` in its `[runners.<name>]` table; `deny = []` turns it off.
  The check never blocks a dispatch - it makes a weak configuration visible.
- **`boss review` runs the project's test command.** It executes what it
  detects (`just test`, `npm test`, `pytest`, `make test`, `./tests/run.sh`,
  `./scripts/test.sh`, the legacy `[tests]`
  string or `[tests.<project>].command`) with the resolved budget under the
  same shared suite lock as `boss test` and `boss finish`. That is code
  from the target repository, run with the user's rights, exactly as a developer
  would run it.
- **Worktrees isolate, they do not sandbox.** Parallel applies run in their own
  worktree and branch, which keeps two changes out of each other's index; it is
  not a security boundary either.

If you need a real boundary, run the apply agent in a container or on a
separate station (see `vision/references/external-review.md` for the review
pass on such a station).

## Repository layout

| Path | Purpose |
| --- | --- |
| `runtime/bin/boss` | entry point: config, runner resolution, dispatch table |
| `runtime/bin/boss-lib.sh` | shared helpers: paths, JSON, locks, policy, herdr, model gate |
| `runtime/bin/boss-apply.sh` | dispatch, claim, session, worktrees, readiness |
| `runtime/bin/boss-status.sh` | `status` |
| `runtime/bin/boss-review.sh` | `review` (tasks, validate, tests, git, friction) |
| `runtime/bin/boss-run.sh` | wait, inbox, journal, retrigger, finish, park, resume |
| `runtime/bin/boss-test.sh` | `test` (streamed test run under the shared suite lock) |
| `runtime/bin/boss-doctor.sh` | `doctor` |
| `runtime/bin/boss-model.sh` | `model list`, `model check`, `model trial` |
| `runtime/bin/boss-mission.sh` | missions and `reconcile` |
| `runtime/bin/boss-waiter` | detached watcher for one apply |
| `runtime/bin/boss-acp` | wrapper that starts the ACP supervisor |
| `runtime/lib/boss_acp.py` | ACP session, permission, transcript and control supervisor |
| `runtime/lib/boss_model.py` | read-only native session-record adapters (Claude transcript, OpenCode session API, Codex JSONL rollout and thread-state database) |
| `scripts/gen-commands.sh` | generates the 34 command wrappers from `commands/commands.tsv` |
| `scripts/runtime-manifest.sh` | records/verifies the vendored runtime hashes |
| `scripts/check-generated.sh` | fails when the OpenSpec instruction files are stale |
| `tests/run.sh` | regression suite (stub herdr/openspec/opencode, temp HOME) |

Files under `.opencode/` and `.claude/commands/opsx/` are output of
`openspec update`, not hand-written; `scripts/check-generated.sh` fails when
they are stale. The `boss-*.md` wrappers are generated from
`commands/commands.tsv` - edit the table, run `scripts/gen-commands.sh`, and
check the result with `--check`.

The runtime in `runtime/bin/` is a vendored snapshot (see `runtime/VENDOR.md`);
`runtime/MANIFEST.sha256` records its hashes so a change is always deliberate.

## Language

Code, comments, messages and this README are English. The OpenSpec specs in
`openspec/specs/` were written in German and are kept that way as the historical
record; new or substantially rewritten specs should be English.

## Tests

Run the runtime test suite from the repository root:

```bash
./tests/run.sh
```

The tests use a temporary `HOME`, state directory and stub `herdr`/`openspec`
commands, so they do not touch a real workspace, a real apply or another
project.
