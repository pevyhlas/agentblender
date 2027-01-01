# Change: Qualify public still handoff with the published AGD experimental.14 packages

**Opened**: 2027-01-01

**Parts**: P1

**Journeys**: J-04

**Tags**:

**Tier**: T2

**Parent**: none

<!-- For a decision delivery carrier only: **Implements**: specs/changes/<change-id>.md#Tasks T003 -->

## Intent

Make the optional still receiver qualification reproducible with public AGD
packages. Resolve the receiver inbox item by pinning experimental.14 and
checking both receiver surfaces. No change to a worker, consumer or daemon.

## Spec edits

| Level | ID | Edit | Note |
|-------|----|------|------|
| L2 | P1.B-25 | Preserve the exact payload contract and update the optional receiver evidence | Test and guide only |

## Bounds

- C-01, C-02, C-04, C-07, C-11: verify separately installed packages. No code import, dependency, worker change, private project detail or runtime coupling.
- C-09: no downloads in CI. Keep absence optional. An explicitly requested run must fail if either tool is missing.
- Others in scope: hold.

<!-- For delegated delivery, see Delivery paths, Stays owner and Escalate if in workflows/review.md#approval-and-delegated-delivery. -->

## Approach

Keep the archive and installed payload verification before execution. Use
one public version and revision, both approved hashes and the documented
tool layout. Compare independently decoded samples on CLI and MCP, and
verify that corrupt payloads fail. Exercise on the two published sizes.

## Tasks


<!-- Example (optional part ID): - [ ] (P2.1) T003 <outcome; dependency; check name>
Delete the line in the PR that delivers it; do not check it off. -->

## Checks

Use Blender 5.2.1 Linux CPU in isolated test directories. Verify unchanged
production sources. Independent spec-fit, code, architecture, ergonomics
and test review plus required CI.

## Acceptance

<!-- Result: NOT_RUN, PASS, FAIL, BLOCKED or NOT_APPLICABLE; evidence in Check or below. -->

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | P1.B-25 | Linux x64 2f66b43: two selection cases passed, default skipped and partial configuration, changed archive and changed DLL refused | 1 | PASS |
| A2 | R-08, P1.B-25 | Linux x64 2f66b43: real 64×64 and 96×48 CLI and MCP verification and altered copy refusals passed; see receiver qualification | 1 | PASS |

## State

**Step**: review
**Waiting on**: independent review and CI
**Next**: Close for exact-head review. No release, service change or adoption.
<!-- Keep remaining obligations here. Link evidence; don't transcribe the PR timeline. -->
<!-- Set Step to specified for a spec-only PR that leaves delivery tasks open (workflows/change.md). -->
<!-- For a T3 spec record newly delegating delivery: **Feature status**: pending -->
<!-- Outcome checkpoint format: .prdkit/scripts/bash/outcome-checkpoint.md -->
<!-- Verdicts live in publisher-authored PR reviews, never in this record (workflows/review.md). -->
