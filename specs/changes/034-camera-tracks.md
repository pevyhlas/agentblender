# Change: Sample reusable keyframed camera tracks through experimental.13

**Opened**: 2026-12-31

**Parts**: P1, P4

**Journeys**: J-01, J-02, J-04

**Tags**:

**Tier**: T3

**Parent**: none

<!-- For a decision delivery carrier only: **Implements**: specs/changes/<change-id>.md#Tasks T003 -->

## Intent

Owner, 31 December 2026: “please proceed with 11-13”. Extend sampled camera
studies to longer animated artwork for project edits, without worker changes.

## Spec edits

| Level | ID | Edit | Note |
|-------|----|------|------|
| L1 | recipe authoring | reusable keyed tracks and windows | same fixed source |
| L2 | P1.B-01 | absolute samples and bounded draft evidence | no P4 format change |

## Bounds

- C-02, C-07, C-08: C# host interpolates data only. Existing Blender recipe,
  modules, worker operations and delivery unchanged. No timeline editor here.
- Q-01, Q-02: retain 16 KiB, one sheet, 12 rows and 67,108,864 pixel samples
  per call. Split time explicitly instead of raising per-call limits.
- C-06, C-11: procedural sources, individual verified delivery for finals.
- Others in scope: hold.

<!-- For delegated delivery, see Delivery paths, Stays owner and Escalate if in workflows/review.md#approval-and-delegated-delivery. -->

## Approach

Base ad00678. Extend shot additively per the camera topic. Reuse a single
project-owned shot object across scene studies, not daemon state. A segment
interpolates between two named poses, preserving endpoints. Render short
windows of a longer track; changing a window cannot retime the scene.
Use absolute draft keys and separate track and selection identities. Test
both unchanged .10 calls and overlapping windows. No new transport.

## Tasks


## Checks

Independent architecture, code, ergonomics and test reviews. Check licensing
and data boundaries, no runtime dependency or worker change. Standard CI.

## Acceptance

<!-- Result: NOT_RUN, PASS, FAIL, BLOCKED or NOT_APPLICABLE; evidence in Check or below. -->

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | P1.B-01 | ShotTests and three matching installed .10 study revisions | 1 | PASS |
| A2 | Q-02, R-03 | ShotTests and Blender CPU overlapping windows, stale refusal and fresh-worker replay of a later selection | 1 | PASS |
| A3 | R-01, R-10, R-14 | installed guide, CLI, REST and MCP planning parity, OperationEvidenceRemainsContentFree and clean bundle | 1 | PASS |
| A4 | R-08, P1.B-01 | 36 CPU frames, all generation pins and pixels verified, independent FFmpeg playback | 1 | PASS |

## State

**Step**: review
**Waiting on**: final independent review and required CI
**Next**: Open 034-camera-tracks PR and close before final review.
Design 4742b7d; track binding, replay and measured usage covered.
The installed trial at 323051b compared four frames after eviction, then
inside the 16-entry cache. Both matched; only the resident controls reused.
No implementation correction or review fix. No release, rollout or upgrade.
<!-- Keep remaining obligations here. Link evidence; don't transcribe the PR timeline. -->
<!-- Set Step to specified for a spec-only PR that leaves delivery tasks open (workflows/change.md). -->
<!-- For a T3 spec record newly delegating delivery: **Feature status**: pending -->
<!-- Outcome checkpoint format: .prdkit/scripts/bash/outcome-checkpoint.md -->
<!-- Verdicts live in publisher-authored PR reviews, never in this record (workflows/review.md). -->
