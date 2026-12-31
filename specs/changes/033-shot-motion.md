# Change: Named camera views and reproducible motion studies with frame pins through experimental.10

**Opened**: 2026-12-31

**Parts**: P1, P4

**Journeys**: J-02, J-04

**Tags**: camera, motion

**Tier**: T3

**Parent**: none

<!-- For a decision delivery carrier only: **Implements**: specs/changes/<change-id>.md#Tasks T003 -->

## Intent

Owner, 31 December 2026, art tools conversation: “lets do all until .10”.
An agent needs a reproducible camera move with one finish and lighting setup,
portable frame order and evidence for each chosen still.

## Spec edits

| Level | ID | Edit | Note |
|-------|----|------|------|
| L1 | R-14 | extend recipe authoring | shot sampling |
| L2 | P1.B-01 | project through study | shared plan |

## Bounds

- C-01, C-02, C-08: original embedded recipe fragment under worker/recipes/examples
  only. No change to existing worker modules, manifest, transport, deployment or sessions.
- C-03 through C-07, C-11: same surfaces, procedural scene, opt-in telemetry
  with bounded labels, verified still delivery; no video assembly or asset imports.
- Q-01 through Q-04: existing warm batch, limits, immutable frozen recipe
  and per-session isolation. No silent retries or draft adoption.
- Others in scope: hold.

<!-- For delegated delivery, see Delivery paths, Stays owner and Escalate if in workflows/review.md#approval-and-delegated-delivery. -->

## Approach

From 28a6afe, use recipe_study on all surfaces. Hand-authored variants
cannot interpolate positions. Add an optional shot to a scene study with one
template. Use one fixed replay fragment for sampled camera data. No arbitrary
code generation or new daemon endpoint. See the recipe contract.

## Tasks

- [ ] T001 .8 named poses and stable studio; independent design; plan checks
- [ ] T002 .9 ordered frame evidence; T001; installed handoff
- [ ] T003 .10 interpolate and select; T002; CPU animation and replay
- [ ] T004 teach and measure; T003; package and usage checks

## Checks

Full unit and isolated CPU runs, package smoke, CLI/REST/MCP parity, doctor,
adoption, required CI, independent design and implementation reviews.

## Acceptance

<!-- Result: NOT_RUN, PASS, FAIL, BLOCKED or NOT_APPLICABLE; evidence in Check or below. -->

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | R-14 | strict keys, poses, fixed lighting and unchanged ordinary revisions | 0 | NOT_RUN |
| A2 | Q-02 | ordered pins, no draft on dry run, complete batch only | 0 | NOT_RUN |
| A3 | Q-03 | camera endpoints and midpoint, stale refusal, frozen replay and verified selected pixels | 0 | NOT_RUN |
| A4 | P1.B-01 | installed guides, transport parity, unchanged worker manifest, compare manual vs sampled calls, bytes, timing and reuse | 0 | NOT_RUN |

## State

**Step**: design
**Waiting on**: independent review
**Next**: T001 first; camera data is needed before sequence evidence.
Branch 033-shot-motion, no PR. Standing branch and PR authority; merge
conditional on review and CI. No release or deployment. No holds or attempts.
<!-- Keep remaining obligations here. Link evidence; don't transcribe the PR timeline. -->
<!-- Set Step to specified for a spec-only PR that leaves delivery tasks open (workflows/change.md). -->
<!-- For a T3 spec record newly delegating delivery: **Feature status**: pending -->
<!-- Outcome checkpoint format: .prdkit/scripts/bash/outcome-checkpoint.md -->
<!-- Verdicts live in publisher-authored PR reviews, never in this record (workflows/review.md). -->
