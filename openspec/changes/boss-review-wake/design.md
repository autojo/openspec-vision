# Design

## Context

See `proposal.md`. `cmd_review_start` creates or reuses a tab and sends the
prompt, but has no waiter (`boss-review.sh:385-436`). `find_review_agent` finds
the tab created seconds earlier, and the reuse branch calls `send_prompt`
unconditionally. `vendor_for_model` (`boss-lib.sh:1051-1058`) reads only the
`vendor` field of a `[models]` entry.

## Goals / Non-Goals

**Goals:** one wake per review round with verdict and file; no duplicate prompt
while working; a visible `wake: none` until armed; an explicit vendor map.

**Non-Goals:** changing the deterministic `boss review <change>` check; making
the review a subagent; adding model readback (covered by another change).

## Decisions

### 1. One-shot waiter with a review sidecar

`boss review start` writes a sidecar keyed by project/change/role with the
dispatcher pane/workspace, agent, reviewed SHA, report paths and round. The
waiter watches the review agent, captures the verdict JSON and wakes the
dispatcher once with the verdict and file. It exits after the wake; a later
round arms a new waiter. The review prompt ends with the callback expectation.
*Alternative rejected:* reusing the apply waiter would treat every review turn
as an apply settle and keep waking.

### 2. Idempotent reuse while working

On reuse, read the live agent state: if `working`, return `status: reused` and
`wake` unchanged without sending the prompt; if an earlier review round is
settled, a new `boss review start` prompts the same session for the next SHA.
*Alternative rejected:* rejecting every second call would block the fix round.

### 3. Explicit vendor map

`vendor_for_model` stays strict; the documentation and config examples add
`vendor = "deepseek"` to the DeepSeek review model entry. Missing vendor stays
`unknown_vendor` and is reported as a gap, not assumed from the provider.
*Alternative rejected:* deriving vendor from the provider string; different
providers can serve the same model vendor.

### 4. Skill text

The shared block says review start arms one wake, call it once per round, and
read `reviews/<sha>-independent.md`; plan start still arms no waiter. The
existing "neither arms a waiter" sentence is updated.

### 5. DeepSeek-only review is a reported gap

The operator rule is DeepSeek only for plan, apply and review. The review runner
uses the DeepSeek model; because the apply uses the same vendor, the result
SHALL report a same-vendor gap rather than calling the review independent. No
second reviewer is configured.

## Risks / Trade-offs

- A review that asks a question or stops without writing the verdict file wakes
  with a missing-file result; the Explorer decides.
- A sidecar lost between start and settle leaves no wake; the output reports
  `wake: none` and the status shows the gap.
- The waiter and apply waiter share the Herdr state reader; review wakes use
  the `verdict` file, not the apply settle summary.

## Migration Plan

1. Land the review waiter, idempotent reuse and vendor lookup tests.
2. Update the skill block and README config examples.
3. Install; old review tabs started before the change have no sidecar and can
   be started once more (new round) or waited on manually.
