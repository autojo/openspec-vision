# Parked and superseded changes (boss-autonomous-loop triage)

The 2.0.0 autonomous-loop change removed ACP, worktrees, parallel missions, the
vision planning skill, profiles/named agents and the old waiter/job substrate.
Changes below served only those removed surfaces and are parked as superseded.
They are not active OpenSpec changes and should not be implemented again.

## Superseded / parked

| Change | Reason |
| --- | --- |
| `boss-acp-hygiene` | ACP supervisor and temp-file cleanup; ACP is removed. |
| `boss-orphan-reaping` | Worktree/ACP/PTY orphan reaping; no worktrees or ACP remain. |
| `boss-review-wake` | Review waiter wake for the old asynchronous review tab; the loop now waits synchronously. |
| `boss-role-agents` | `[agents]`/`[profiles]` named agents; the slim project config has only `[roles]` and `[runners]`. |
| `boss-tab-roles` | Old plan/review tab roles over the job/worktree substrate; native tabs are now unified by the loop. |
| `boss-waiter-mute` | Native apply waiter mute bug; `boss-waiter` is removed. |
| `opencode-job-substrate` | Headless OpenCode job/ACP/waiter substrate; replaced by native Herdr worker tabs. |
| `plan-commit-journal` | `boss plan commit` and the old planning flow; per-change exploration replaced it. |
| `boss-journal-gate` | Worktree dirty-gate exemption for `openspec/journal.md`; no worktrees remain. |
| `boss-run-frictions` | Worktree/ACP mission frictions from the old runner; those surfaces are gone. |
| `external-review-station` | Referenced `vision/references/external-review.md`; the vision skill is retired. |
| `boss-engine-policy` | ACP-era transport/engine switching policy; native tabs verify the declared model after the first answer instead. |

## Independent changes still relevant

These remain active changes and are not superseded by the autonomous loop:

- `artifact-writing-rules` (complete) — artifact quality and evidence rules.
- `boss-commit-note-policy` (open) — reconcile a commit-policy note with the
  configured runner commit mode.
- `boss-start-diagnostics` (complete) — native start failure diagnostics
  (pane tail, Claude start dialogs) still used by native worker starts.
- `boss-suite-lock` (complete) — shared suite lock around `boss test` and
  heavy runs.
- `plan-model-triangle` (complete) — distinct planning, applying and review
  model choices via roles/runners.
- `runner-model-selection` (mostly complete) — model pinning and catalog
  metadata for runners.
- `test-timeout-budget` (complete) — configurable test timeout budget in
  `[tests].timeout_s`.
