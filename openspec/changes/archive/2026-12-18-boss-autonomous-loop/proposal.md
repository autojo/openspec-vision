# Proposal

## Why

The boss/vision/mission surface grew into a large multi-transport, multi-worktree
orchestrator with a shared global `boss.toml`. Different boss sessions mutated
that shared configuration and changed which agents other sessions started, while
long-lived `vision.md` plans lost focus as real problems emerged. The operator
wants a much smaller autonomous loop: one agent that takes a goal or backlog,
runs one OpenSpec change at a time through exploration, apply, tests and
archive, and keeps working until told to stop.

## What Changes

- **BREAKING** Replace the `boss` + `vision` + mission machinery with one small
  `boss` skill and one autonomous loop. `vision` disappears, including
  `vision.md`, phase planning, milestones and missions.
- **BREAKING** Move configuration from the shared global
  `~/.config/openspec-boss/boss.toml` to one local, gitignored `boss.toml` in
  each project root. The project file owns roles, runners, minimal model
  metadata and the test command; the global config, `[projects]`, profiles and
  global defaults are removed.
- **BREAKING** Remove the ACP transport, ACP supervisor, permissions handshake
  and model confirmation before the first prompt. Codex, Claude Code and
  OpenCode all run as native Herdr tabs; model verification happens after the
  first answer from the session record or OpenCode API.
- **BREAKING** Remove worktrees and parallel applies. Exactly one active change
  runs in the project checkout on a `boss/<change>` branch.
- Add a visible `goal.md` / `queue.md` loop: a supplied backlog has priority;
  when the queue is empty the boss derives the next small change from the goal,
  records it visibly and continues without an approval gate.
- Each change runs `explore -> proposal/spec/tasks -> apply -> tests`; tests are
  a hard gate. An independent review runs when the project configures a review
  runner, returning findings to the applying worker until clean; otherwise the
  green test gate is sufficient. The change is committed and archived, then the
  queue and journal are updated and the loop continues until the operator stops
  it.
- Keep runtime state crash-recoverable in a small per-project state directory,
  so a restart on the Pi resumes the active change instead of losing track.

## Capabilities

### New Capabilities

- `boss-autonomous-loop`: goal/backlog handling, visible queue, one active
  change, explore/apply/test/review/archive lifecycle, worker tabs, stop and
  crash recovery, and project-local state/journal.
- `boss-project-config`: per-project gitignored `boss.toml`, target resolution
  without a global registry, and the slim roles/runners/models/tests schema.

### Modified Capabilities

- `boss-skill`: one self-contained boss skill with the small autonomous loop,
  no shared vision RUN block and no mission/parallel/worktree procedure.
- `vision-skill`: retire the vision planning skill and its project-plan/phase
  requirements in favour of per-change exploration.
- `acp-runner`: remove the ACP transport and all its session, permission and
  supervisor requirements.
- `boss-worktrees`: remove worktree applies and their merge/cleanup lifecycle;
  work happens on a branch in the project checkout.
- `parallel-missions`: remove parallel slot filling and mission concurrency.

## Impact

`runtime/bin/*`, `runtime/lib/*` (ACP supervisor and transport paths removed),
`boss/SKILL.md`, `vision/SKILL.md` (removed), `commands/` wrappers,
`install.sh`, `tests/run.sh`, `README.md`, `CHANGELOG.md`, and the OpenSpec specs
listed above. Existing global `boss.toml` and live runner entries are not edited
by the capture; the new project configuration is operator-owned.
