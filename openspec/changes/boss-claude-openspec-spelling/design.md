# Design

## Context

Claude Code exposes the installed OpenSpec skills under the names in their
frontmatter: `openspec-explore`, `openspec-propose` and `openspec-apply-change`
(invoked as `/openspec-explore`, `/openspec-propose` and
`/openspec-apply-change`). The runtime currently has three stale Claude paths:

- `apply_template_for` in `runtime/bin/boss-lib.sh` returns
  `/opsx:apply {change}` for `kind = "claude"`.
- `engine_command` returns `/opsx:explore` and `/opsx:propose` for Claude.
- `plan_prompt_for` contains a mismatched `other` mapping that treats
  `/opsx-explore` as the Claude spelling.
- The `boss init` template in `tests/run.sh`/runtime generation and the
  README examples repeat `/opsx:apply`.

In `whoop4all`, `band-fast-sync` started a Claude worker with
`/opsx:apply band-fast-sync ...`; Claude Code did not resolve that as a skill
and only processed the remaining prose.

## Goals / Non-Goals

**Goals:**

- Make every Claude Code OpenSpec invocation use the installed skill names.
- Catch stale Claude apply templates before a worker starts, read-only.
- Keep Codex and OpenCode spellings untouched.
- Cover the regression with prompt/template and doctor tests.

**Non-Goals:**

- No runtime rewrite of operator-owned `boss.toml` files.
- No change to how OpenCode or Codex invoke their skills.
- No general skill-installer or Claude configuration management.

## Decisions

### Canonical spelling table

Use one table in `boss-lib.sh`:

| Engine | Explore | Propose | Apply template |
|---|---|---|---|
| `claude` | `/openspec-explore` | `/openspec-propose` | `/openspec-apply-change {change}` |
| `codex` | `$openspec-explore` | `$openspec-propose` | `$openspec-apply-change {change}` |
| `opencode` | `/opsx-explore` | `/opsx-propose` | `/opsx-apply {change}` |

`engine_command` and `apply_template_for` both read from this table so plan
prompts, explore prompts and apply prompts cannot drift apart. The plan-prompt
gate rejects `/opsx:` and `/opsx-` spellings for Claude and points to
`/openspec-*`.

### Doctor warning for Claude apply templates

`boss doctor` inspects each Claude runner's effective `apply` template. A
template whose first token is an old `/opsx:apply...` spelling, or a template
that does not mention `openspec-apply-change`, produces a warning check
`claude_apply_spelling:<runner>` naming the template and the expected
`/openspec-apply-change {change}`. The check is advisory and read-only: custom
commands are not blocked, and an existing `boss.toml` is never modified.
`boss init` writes the corrected template for newly generated configs.

## Risks / Trade-offs

- **[Custom Claude templates now warn]** → The warning is non-blocking and
  names the expected skill; teams with a wrapper command can ignore it or use
  a template containing `openspec-apply-change`.
- **[Existing projects stay broken until edited]** → By design, `boss.toml` is
  operator-owned. Doctor makes the required edit visible; the change documents
  the whoop4all update in the proposal and changelog.
- **[Skill names could change again]** → The spelling table is centralized and
  covered by prompt tests; doctor provides an early runtime warning when a
  config uses a stale spelling.
