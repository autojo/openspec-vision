# Design

## Context

`vision/SKILL.md` holds the RUN phase; `boss/SKILL.md` contains the same block
between `<!-- shared:run:begin -->` and `<!-- shared:run:end -->`, copied byte
for byte, and `tests/run.sh` fails when the two differ. The workflow is a step
table: dispatch, wake, review, fix or finish, repeat. `boss review` gives the
Explorer deterministic facts (tasks, validate, tests, git), and the Explorer
reads the diff itself. Nothing in the procedure checks that review with a second
reader.

The operator already does that check outside the skill: a subagent on another
vendor reads the committed change and writes `reviews/<sha>-independent.md`.
The subagent session can be prompted again, which is what makes a fix-and-
recheck loop possible without a new reader each round.

## Goals / Non-Goals

**Goals**

- One place in the shared procedure where the independent review runs and a
  clear owner for a finding.
- The reviewer session is reused across rounds.
- The operator hears about the other model in the reply.
- One source of text: the shared block, so both skills carry the rule.

**Non-Goals**

- A new `boss` subcommand, state field or report format.
- Replacing the Explorer's own review; the independent review is additional.
- Letting the reviewer fix code or commit.
- Deciding which vendor each project may use; `[model_providers]` and the
  charter keep that decision.

## Decisions

### 1. The review runs after the commit and before finish

The reviewer reads a committed diff, so it runs after the Explorer's review
passes and after the change's work is committed. It runs before `boss finish`
and before any deploy, because `finish` merges and cleans up the worktree, and
a deploy ships the commit. Putting it earlier would review an uncommitted tree;
putting it later would review a different commit than the one deployed.

*Alternative rejected:* fold the check into `boss review`. `boss review` is a
shell command with JSON facts and no model session; giving it a model turns a
deterministic gate into a billed agent call and changes every project's review.

### 2. A subagent of another vendor, not a boss runner

The review is a session on the `second_review` model, started as a subagent: it
gets the diff and artifacts, writes one file, and can be asked again. The
existing `[model_roles] second_review` is the configuration point; the README
example already maps it to an OpenCode ACP runner on `openai/gpt-6.2-sol`.

The skill cannot rely on a `boss` command for an interactive review: an ACP
runner is apply-only and `boss session` rejects it. A subagent is available in
both harnesses the skills run in and keeps its session for the re-review.

If `second_review` names the same vendor as the apply, the review is not
independent: the Explorer reports the gap and does not record it as an
independent review, exactly as P4 already treats a planned second review.

### 3. The finding goes to the existing apply

A finding is written into the change's `tasks.md` and sent with
`boss retrigger`. That keeps the apply agent's context: it knows why it wrote
the code, and the next round is a correction rather than a cold start. A fresh
dispatch starts a new run, resets the retrigger counter and base, and loses the
review history. Fixing by hand in the Explorer session makes the reviewer judge
code the reviewed apply never wrote.

*Alternative rejected:* a separate review change with its own apply. It splits
one change into two objects and makes the fix land in a second change's task
list.

### 4. The same reviewer session re-reviews

The point of the second reader is that it holds its earlier findings. A new
review session only sees the new diff and cannot say whether its own finding
was addressed. The procedure therefore says "ask the same session again", and
the change does not finish until that session reports nothing left.

### 5. The review file is not a verdict

`reviews/<sha>-independent.md` starts with
`# Independent review by <model> - not a verdict`. The Explorer's review still
decides; the file records what the second reader saw and keeps the model and
commit traceable. The `-independent` suffix keeps it distinct from the
Explorer's own `reviews/<sha>.md` verdict in projects that write both.

### 6. Placement in the text

The rule goes into the shared block, once, in step 7 (`Finish`) plus one short
subsection before "Recommendations from research changes". A single source is
what the drift test already requires; editing both copies by hand would leave a
window where they differ. The vision skill gets one sentence in the P5 charter
guidance so the model is chosen during planning, not during the run.

## Risks / Trade-offs

- **Cost:** one extra model call per change, on a metered model. The charter
  already decides paid models and amounts; a project that does not grant it
  reports the gap instead of dispatching. The review is one call plus one per
  fix round, not a loop that spends without bound.
- **Latency:** the run waits for the reviewer, which is not the human. The
  procedure already waits for applies; this adds one more agent turn.
- **A weak second reader can rubber-stamp.** The rule names what it must judge,
  and its file is a review, not an approval; the Explorer still decides.
- **The reviewer could edit code.** The procedure forbids it and the review runs
  on a committed tree, so any edit is visible as a dirty tree the Explorer must
  not commit under that commit's verdict.
