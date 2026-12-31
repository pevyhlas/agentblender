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


## Checks

Full unit and isolated CPU runs, package smoke, CLI/REST/MCP parity, doctor,
adoption, required CI, independent design and implementation reviews.

## Acceptance

<!-- Result: NOT_RUN, PASS, FAIL, BLOCKED or NOT_APPLICABLE; evidence in Check or below. -->

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | R-14 | ShotTests plus .7 relief and assembly plans reproduced on 4b27956 | 1 | PASS |
| A2 | Q-02 | Five pinned CPU frames, no plan pins; BatchContactSheetTests | 1 | PASS |
| A3 | Q-03 | Off-centre, endpoints, midpoint, stale refusal, replay and selected pixel equality | 1 | PASS |
| A4 | P1.B-01 | Installed guide and parity; same worker digest; one vs five calls, 3.034 vs 12.455 s; PR evidence | 2 | PASS |

## State

**Step**: review
**Waiting on**: independent implementation review and CI
**Next**: conditional integration only. No release or deployment.
Corrected the Skill count and guide wording. The temporary root for the first
isolated daemon failed log policy; retried under a private home without changing permissions.
<!-- Keep remaining obligations here. Link evidence; don't transcribe the PR timeline. -->
<!-- Set Step to specified for a spec-only PR that leaves delivery tasks open (workflows/change.md). -->
<!-- For a T3 spec record newly delegating delivery: **Feature status**: pending -->
<!-- Outcome checkpoint format: .prdkit/scripts/bash/outcome-checkpoint.md -->
<!-- Verdicts live in publisher-authored PR reviews, never in this record (workflows/review.md). -->
