# Change: Compose named scenes from shared appearance and geometry libraries with offline agent guidance

**Opened**: 2026-12-31

**Parts**: P1, P4

**Journeys**: J-01, J-02, J-03, J-06

**Tags**:

**Tier**: T3

**Parent**: none

<!-- For a decision delivery carrier only: **Implements**: specs/changes/<change-id>.md#Tasks T003 -->

## Intent

Owner, 31 December 2026: “lets go with high confidence items and deliver them, then re-evaluate”.
Let agents reuse named finishes, geometry and studio settings across scene studies and
find the right operation from the installed tool. No consumer work or release.

## Spec edits

| Level | ID | Edit | Note |
|-------|----|------|------|
| L1 | recipe-authoring | reusable library data | R-14 |
| L2 | P1, P4 | plan, binding, selection and discovery | existing worker |

## Bounds

- C-01, C-02, C-06, C-08: in-process .NET, procedural data, no dependencies or worker changes.
- C-11, C-12, Q-01 to Q-04: preserve limits, dry runs, isolated execution and frozen delivery.
- Others in scope: hold.

<!-- For delegated delivery, see Delivery paths, Stays owner and Escalate if in workflows/review.md#approval-and-delegated-delivery. -->

## Approach

Use the existing recipe_study request with an optional inline strict versioned library
for scenes. CLI --library reads explicit local JSON and attaches it before submission;
REST and MCP accept that same data, no daemon file reads or search paths. Keep combined
16 KiB and selection reserve. Validate all named geometry, finishes and studio presets,
refuse collisions and unknown keys, resolve variants before existing planning and execution.
Guard selection by library content, freeze resolved inputs and preserve old study identities.
Include a compact usage map for library dependencies in planning. Test changes to appearance
against effective CPU cache reuse and delivery. Keep protocol, worker and service untouched.

Ship indexed offline guide topics with minimal copyable inputs, exact correction advice,
finish checks, matching MCP discovery and Skills. No auto-writing agent instructions.

## Tasks


<!-- Example (optional part ID): - [ ] (P2.1) T003 <outcome; dependency; check name>
Delete the line in the PR that delivers it; do not check it off. -->

## Checks

Architecture, code, tests, security, license, operations and ergonomics. Manual Linux CPU only.

## Acceptance

<!-- Result: NOT_RUN, PASS, FAIL, BLOCKED or NOT_APPLICABLE; evidence in Check or below. -->

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | R-14 | RecipeStudyTests including selection and experimental.2 identities | 1 | PASS |
| A2 | R-01, Q-01 | three-surface planning and 65 real Blender passes including selective reuse, cold parity and fresh-store replay | 1 | PASS |
| A3 | Q-02 | Linux isolated package, example library file, installed MCP and four Skills | 1 | PASS |

## State

**Step**: review
**Waiting on**: final PR checks and independent review
**Next**: [PR 32](https://github.com/pevyhlas/agentblender/pull/32). Final CI and merge are separate gates.
Local tests preceded the version suffix update. Historical receiver and read-only
filesystem cases skipped. Initial macOS advisory failure in stopped-daemon fixture.
No new platform, service or public release qualification.
<!-- Keep remaining obligations here. Link evidence; don't transcribe the PR timeline. -->
<!-- Set Step to specified for a spec-only PR that leaves delivery tasks open (workflows/change.md). -->
<!-- For a T3 spec record newly delegating delivery: **Feature status**: pending -->
<!-- Outcome checkpoint format: .prdkit/scripts/bash/outcome-checkpoint.md -->
<!-- Verdicts live in publisher-authored PR reviews, never in this record (workflows/review.md). -->
