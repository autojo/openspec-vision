# Spec Delta

## REMOVED Requirements

### Requirement: Codex model pinning and billing
**Reason**: The slim runtime has no provider/vendor allow-list gate or pre-prompt metered refusal; it reports catalog metadata and verifies the declared model and effort after the first answer.
**Migration**: Use the new Codex model pinning and metadata requirement.

### Requirement: Codex policy and doctor boundary
**Reason**: The ACP-era `policy_check` deny-pattern report is removed with the ACP policy surface; the actual bypass boundary and read-only doctor diagnostics replace it.
**Migration**: Use the Codex doctor diagnostics requirement.

### Requirement: Codex skill and documentation parity
**Reason**: The shared RUN block and the vision skill are removed; one boss skill owns the documentation.
**Migration**: Use the Codex documentation parity requirement.

## ADDED Requirements

### Requirement: Codex model pinning and metadata

The runtime SHALL treat a native `codex` runner with a declared `model` as
model-pinned and SHALL report its `[models]` provider, vendor and billing
metadata. A subscription-backed model SHALL be usable with `billing = "quota"`.
Native Codex starts SHALL pass the declared model and effort arguments and
verify them after the first answer rather than refusing before the prompt.

#### Scenario: Codex counts as pinned

- **WHEN** a Codex runner declares `model = "gpt-6.3-astra"`
- **THEN** model checks treat it as pinned and `boss model list` does not report it as unpinned

#### Scenario: Vendor and billing metadata reported

- **WHEN** a Codex runner's model has a `[models]` entry with provider, vendor
  and billing
- **THEN** `boss model list` and `boss model check` report that provider,
  vendor and billing metadata for the runner

#### Scenario: Subscription quota model dispatches

- **WHEN** a Codex runner uses a catalog entry with `billing = "quota"`
- **THEN** dispatch is allowed without a pre-prompt confirmation

### Requirement: Codex doctor diagnostics

The runtime SHALL NOT claim an enforced command-pattern deny list for a native
Codex runner under bypass mode; the bypass boundary is documented as the
actual harness boundary. `boss doctor` SHALL report a missing Codex CLI, a
missing or stale Herdr integration and a runner without explicit sandbox or
approval flags as a bypass-boundary warning, read-only, and SHALL NOT write or
modify `~/.codex/config.toml`.

#### Scenario: Doctor reports bypass boundary

- **WHEN** `boss doctor` inspects a Codex runner without an explicit sandbox,
  approval or bypass flag in `args`
- **THEN** the `codex_bypass:<runner>` check is a warning naming bypass mode and
  the unenforced command-pattern deny list

#### Scenario: Doctor checks Codex without writing

- **WHEN** `boss doctor` inspects a Codex runner and its Herdr integration
- **THEN** it reports missing prerequisites or an outdated integration read-only
  and never edits `~/.codex/config.toml`

#### Scenario: Explicit sandbox boundary

- **WHEN** a Codex runner already passes an explicit sandbox, approval or
  bypass flag in `args`
- **THEN** the `codex_bypass:<runner>` check is ok and does not add a duplicate
  bypass flag

### Requirement: Codex documentation parity

The single `boss/SKILL.md`, README and CHANGELOG SHALL document Codex as a
native runner kind with its engine spellings, bypass default,
`model`/`effort`/`profile` fields and `billing = "quota"` subscription usage.

#### Scenario: Boss skill names Codex

- **WHEN** the boss skill is inspected
- **THEN** it names Codex engine spellings, bypass mode and quota billing

#### Scenario: Single skill documentation

- **WHEN** the repository documentation is inspected
- **THEN** Codex native runner behaviour is documented without a second skill
