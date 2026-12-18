# Spec Delta

## REMOVED Requirements

### Requirement: Single self-contained skill
**Reason**: The vision skill is retired in favour of the single boss skill.
**Migration**: Use the boss skill and per-change exploration.

### Requirement: Project plan document
**Reason**: Long-lived `vision.md` master plans lost focus and are replaced by per-change exploration and the visible goal/queue.
**Migration**: Put a short optional goal in `openspec/goal.md` and queue changes in `openspec/queue.md`.

### Requirement: Phase plan is optional and incremental
**Reason**: The vision phase model is retired with the vision skill.
**Migration**: Let the autonomous boss derive one small change at a time.

### Requirement: Deep per-feature exploration
**Reason**: Exploration moves to the start of each individual change in the boss loop.
**Migration**: Run the per-change exploration specified by `boss-autonomous-loop`.

### Requirement: All artifacts created up front
**Reason**: Up-front planning across a whole project is replaced by per-change artifacts.
**Migration**: Create proposal, specs, design and tasks for the active change only.

### Requirement: Milestones map to missions
**Reason**: Missions and vision milestones are removed in favour of a visible queue.
**Migration**: Express work as queue entries and archive one change at a time.

### Requirement: Provisional milestone assignment with final sort
**Reason**: No milestone plan or mission sorting remains.
**Migration**: Prioritize the queue directly.

### Requirement: Resumable planning
**Reason**: Vision planning is removed; resumability now belongs to the per-change loop state.
**Migration**: Resume the active change from project-local boss state.

### Requirement: Closed charter before running
**Reason**: The vision charter and milestone run are retired.
**Migration**: Keep the short goal and per-change specs; no separate charter phase is required.

### Requirement: Autonomous run without mid-run stop
**Reason**: Replaced by the single boss loop's stop and resume contract.
**Migration**: Run autonomously until the operator stops; see `boss-autonomous-loop`.

### Requirement: Refresh before each dispatch
**Reason**: There is no mission/vision dispatch step; each change starts from its own exploration.
**Migration**: Re-read the goal, queue and project state when starting the next change.

### Requirement: Isolated run phase
**Reason**: Worktree isolation and the vision run phase are removed.
**Migration**: Work on a `boss/<change>` branch directly in the project checkout.

### Requirement: Parallel run phase and lock assignment
**Reason**: Parallel missions and lock assignment are removed; the loop is serial.
**Migration**: Run one active change at a time.

### Requirement: Shared evidence rules
**Reason**: The shared vision/boss RUN block is gone.
**Migration**: Use the evidence requirement in `boss-skill`.

### Requirement: Charter names the independent-review runner
**Reason**: The charter and mandatory review runner are retired; review is optional per project configuration.
**Migration**: Configure an optional review runner in the project `boss.toml`.

### Requirement: The shared run carries the review loop
**Reason**: The shared vision/boss review loop is replaced by the optional review stage in `boss-autonomous-loop`.
**Migration**: Enable review by configuring a review runner in `boss.toml`; otherwise green tests suffice.

### Requirement: Direct CLI operation
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Global installation
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Whole skill file set installed
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Installer replaces a symlink at the target
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Idempotent installation
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Install verification
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Uninstall
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Migration documented
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Bundled runtime
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: One-command install
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Runtime installation
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Command wrappers installed
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Herdr integration
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Prerequisite check
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Default boss-skill migration
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.

### Requirement: Runtime attribution
**Reason**: The vision skill and its installer/planning surface are retired in favour of the single boss skill and project-local configuration.
**Migration**: Use the single boss skill and project-local boss.toml; see README.md.
