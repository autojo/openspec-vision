# Proposal

## Why

The Boss skill needs one natural-language entry point for draining a project queue, with progress the operator can see after leaving the initiating chat. In Komcierge, a stopped supervisor left a test running, its replacement hit the project lock 345 times, and a quota reset attempted another review of the same commit before a stalled Codex prompt left the queue waiting for hours.

## What Changes

- Make “Nutze den Boss-Skill und arbeite die Queue ab” start or reconnect to a supervised queue run for the current project. Return the run's actual state and Herdr tab after startup, then let the run proceed independently of the initiating chat.
- Drain eligible entries in queue order, resume an active change from its recorded phase, and finish visibly when the queue is empty. Goal-driven work remains an explicitly requested mode.
- Make stop completion follow the actual shutdown of the active operation. Show a held project lock once with its owner when known and wait without repeatedly launching failing children.
- Show live project activity in Herdr and `boss status`, including a test waiting for the shared suite lock, a running test with its live log and timeout, quota waits, decisions, and the final queue result. The runtime keeps responsibility for the configured test command and its acceptance evidence.
- Continue from a verified pending review result after a quota wait. Allow a project to pre-authorize a bounded number of extra test-fix or review windows per change. Report an actionable block when a hard limit or a real decision is reached.

## Capabilities

### New Capabilities

### Modified Capabilities

- `boss-skill` gains a concise natural-language queue entry point, live progress reporting, and guidance for actionable blocks.
- `boss-supervisor` gains supervised queue startup, safe stop and lock waiting, and a visible Herdr view of the current run.
- `boss-autonomous-loop` gains a queue-only run mode, live runtime-owned test state, continuation from recorded review results after quota waits, and bounded continuation from a configured budget policy.
- `boss-project-config` gains optional limits for unattended continuation.

## Impact

- Boss skill, CLI and command wrappers, project configuration parser, supervisor, serial loop, test gate, status views, and existing test harness.
- Existing project configuration and state remain readable. The manual foreground commands keep their current role. Automatic startup is scoped to the current project and uses the existing runtime and Herdr integration.
- Komcierge incidents become regression scenarios for the runtime. Implementation and verification use disposable projects.
