# Spec Delta

## ADDED Requirements

### Requirement: OpenCode settlement reads complete message history

The runtime SHALL read enough OpenCode session message history to find the delivered prompt and its post-delivery idle marker, using the API page limit and cursor pagination instead of only the newest 50 messages. Delivery evidence that is older than one page SHALL NOT be reported as missing while the prompt is still present in the session history.

#### Scenario: Prompt older than the first page is found

- **WHEN** a long OpenCode session has more than 50 messages and the delivered user prompt is older than the newest page
- **THEN** settlement still sees the delivered prompt and the later idle marker and settles the turn without waiting for timeout

#### Scenario: History needs more than one full page

- **WHEN** the OpenCode session has more than 200 messages and the prompt or idle marker lies on an earlier cursor page
- **THEN** the runtime follows pagination until the relevant turn evidence is found and settles normally

#### Scenario: Short session behavior is unchanged

- **WHEN** the prompt and idle marker are visible in a short session history
- **THEN** settlement behaves as before without extra waiting

### Requirement: Completed OpenCode session fallback evidence

When the delivered prompt cannot be proven from message history, the runtime SHALL settle the turn only if the bound session reports a terminal succeeded idle after the prompt start, is inactive and owns zero running jobs, and SHALL record fallback evidence in `settle_diagnostic` and journal. Busy, job-owning, pre-prompt-idle or unreadable sessions SHALL NOT use this fallback.

#### Scenario: Succeeded idle session settles despite missing tag

- **WHEN** a bound OpenCode session has `outcome: succeeded`, `active: false`, zero running jobs and an idle timestamp at or after the prompt start, but the delivery tag is unavailable
- **THEN** the runtime settles the turn with recorded fallback evidence instead of waiting for the two-hour timeout

#### Scenario: Active or job-owning session does not settle

- **WHEN** the session is active or owns a running background job
- **THEN** the fallback does not settle the turn and the existing wait behavior continues

#### Scenario: Pre-prompt idle is not evidence

- **WHEN** the session reports a succeeded idle timestamp older than the prompt start
- **THEN** the fallback does not settle the current turn

#### Scenario: Unreadable session evidence stays fail-closed

- **WHEN** session detail, active state or job evidence is unreadable
- **THEN** the runtime keeps the existing unavailable-evidence failure path rather than fabricating settlement

### Requirement: Live OpenCode settle diagnostics

While waiting for an OpenCode worker to settle, the runtime SHALL publish a live `settle_diagnostic` in project state and expose it through status and journal with delivered flag, message count/pages, active state, running jobs, session idle/outcome and elapsed wait where available. The diagnostic SHALL be cleared after normal settlement and SHALL explain a long wait before the two-hour timeout.

#### Scenario: Long wait shows live evidence

- **WHEN** an OpenCode apply worker has been idle and succeeded but settlement is still waiting
- **THEN** `boss status` and state show a non-empty settle diagnostic with delivered=false, message/history counts, idle/outcome, active and jobs evidence

#### Scenario: Diagnostic is visible before timeout

- **WHEN** the settle wait is still in progress
- **THEN** the diagnostic is updated boundedly and appears in text/JSON status and journal without waiting for the timeout or pause request

#### Scenario: Successful settlement clears the wait diagnostic

- **WHEN** the turn settles through delivery evidence or the terminal-session fallback
- **THEN** the active wait diagnostic is cleared or marked settled so stale wait evidence does not remain in status
