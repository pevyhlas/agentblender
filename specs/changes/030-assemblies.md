# Change: Share named object assemblies across scene studies with precise per-variant draft reuse and impact

**Opened**: 2026-12-31

**Parts**: P1, P3, P4

**Journeys**: J-01, J-02, J-04

**Tags**:

**Tier**: T3

**Parent**: none

<!-- For a decision delivery carrier only: **Implements**: specs/changes/<change-id>.md#Tasks T003 -->

## Intent

Owner, 31 December 2026: “yeah, lets continue with all of that for 4, and 5.”
Share assemblies across procedural studies. Measure which variants consume a
part's settings, retaining review of every changed choice and portable replay.

## Spec edits

| Level | ID | Edit | Note |
|-------|----|------|------|
| L1 | composition | lower assembly instances to the existing scene | Q-03 |
| L2 | P1, P3, P4 | named assembly references and precise impact | Q-02 |

## Bounds

- C-01–12: managed host expansion only, existing study transport, no scripts,
  dependencies, external files, worker edits, protocol or platform changes.
- Q-01–04: bounded validation even for unused entries; full authoring revision,
  effective CPU draft keys, same fresh selection, delivery and replay checks.
- Others in scope: hold.

<!-- For delegated delivery, see Delivery paths, Stays owner and Escalate if in workflows/review.md#approval-and-delegated-delivery. -->

## Approach

Extend v1 project libraries with named assemblies containing local part maps.
Use scene instances with their own key and translation. Local relativeTo stays
inside its assembly, no recursion. Reject conflicts, ambiguous keys, invalid
unused definitions and budget overflow. Accept targeted instance.part edits.
Compile to existing resolved object lists with deterministic names and positions.
Keep existing study bytes/revisions for requests omitting the new fields.
Report affected variant indices for assemblies, inputs and overridden properties.
No live worker or consumer changes. Deliver as experimental.5 development.

## Tasks

- [ ] T001 Lower validated assemblies to scene parts and precise dependencies; A1.
- [ ] T002 Verify selective reuse, pinned selection and real CPU delivery; A2.
- [ ] T003 Update focused guidance, Skills and package evidence; A3.

<!-- Example (optional part ID): - [ ] (P2.1) T003 <outcome; dependency; check name>
Delete the line in the PR that delivers it; do not check it off. -->

## Checks

Independent design and implementation review covering code, contracts, input
safety, licensing, tests, real rendering and operations.

## Acceptance

<!-- Result: NOT_RUN, PASS, FAIL, BLOCKED or NOT_APPLICABLE; evidence in Check or below. -->

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | Q-02, Q-04 | 29e0fc2 Linux x64 build and 1,133 checks passed, one filesystem skip | 1 | PASS |
| A2 | Q-03 | 29e0fc2 Blender 5.2.1 CPU, three cold/reuse, selection, delivery and replay cases passed | 1 | PASS |
| A3 | C-08 | 51062d5 Linux x64 installed CLI/MCP guide, dry run and CPU delivery passed after updating four-Skill fixture to five | 2 | PASS |

## State

**Step**: review
**Waiting on**: final independent review and CI
**Next**: Close for exact-head review of [PR 33](https://github.com/pevyhlas/agentblender/pull/33). No publication.
<!-- Keep remaining obligations here. Link evidence; don't transcribe the PR timeline. -->
<!-- Set Step to specified for a spec-only PR that leaves delivery tasks open (workflows/change.md). -->
<!-- For a T3 spec record newly delegating delivery: **Feature status**: pending -->
<!-- Outcome checkpoint format: .prdkit/scripts/bash/outcome-checkpoint.md -->
<!-- Verdicts live in publisher-authored PR reviews, never in this record (workflows/review.md). -->
