# Change: Portable composition, incremental scene studies and qualification for experimental.2

**Opened**: 2026-12-31

**Parts**: P1, P3, P4

**Journeys**: J-01, J-02, J-03, J-04, J-06

**Tags**:

**Tier**: T3

**Parent**: none

<!-- For a decision delivery carrier only: **Implements**: specs/changes/<change-id>.md#Tasks T003 -->

## Intent

Owner, 31 December 2026: “p0 will be executed outside of here, lets continue with P1, P2 and P3 - lets do all of those and then do another release”. Public preview increment for agents; no consumer work.

## Spec edits

| Level | ID | Edit | Note |
|-------|----|------|------|
| L1 | recipe-authoring | portable composition and reuse | named studies |
| L2 | P1, P3, P4 | embedded renderer and selection | worker protocol unchanged |

## Bounds

- C-01, C-02, C-06, C-08: in-process .NET host; procedural data and a new embedded recipe under worker only. No runtime or protocol edits.
- C-11, C-12, Q-01 to Q-04: isolated sessions; bounded sheets, frozen replay, existing delivery, explicitly limited hardware claims.
- Others in scope: hold.

<!-- For delegated delivery, see Delivery paths, Stays owner and Escalate if in workflows/review.md#approval-and-delegated-delivery. -->

## Approach

Extend recipe_study with strict, bounded scene data. Use named geometry, materials and
group transforms, exact object keys, relative placement constraints, camera and lighting
presets. Selective variant edits resolve into flat validated numeric and enum inputs to an
embedded fragment, never interpolate code. Freeze exact resolved parameters and source;
guard selection with all inputs. Reuse unchanged CPU draft renders by effective content and
producer identity within a daemon, only on valid hits. Keep full renders for delivery, expose
hits and invalidations, compare cached and cold. Check existing receiver with fresh packages,
keep alternative procedural producer on AGD side of the same still contract.

## Tasks

- [ ] T001 Compose and vary portable named scenes; strict planning tests.
- [ ] T002 Render and reuse independent variants; real Blender replay and delivery.
- [ ] T003 Exercise qualification, onboarding, parity and package; installed tests and CI.

<!-- Example (optional part ID): - [ ] (P2.1) T003 <outcome; dependency; check name>
Delete the line in the PR that delivers it; do not check it off. -->

## Checks

Bounds, bad inputs, stale guards, cold oracle, real renders and receiver verification.

## Acceptance

<!-- Result: NOT_RUN, PASS, FAIL, BLOCKED or NOT_APPLICABLE; evidence in Check or below. -->

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | R-14 | scene validation and edit tests | 0 | NOT_RUN |
| A2 | R-03, Q-03 | selective cache reuse, cold equivalence, selected delivery and fresh-store replay | 0 | NOT_RUN |
| A3 | C-12 | installed Linux CLI/MCP parity, AGD receiver and CI | 0 | NOT_RUN |

## State

**Step**: design
**Waiting on**: independent review
**Next**: implement on 028-scene-production
<!-- Keep remaining obligations here. Link evidence; don't transcribe the PR timeline. -->
<!-- Set Step to specified for a spec-only PR that leaves delivery tasks open (workflows/change.md). -->
<!-- For a T3 spec record newly delegating delivery: **Feature status**: pending -->
<!-- Outcome checkpoint format: .prdkit/scripts/bash/outcome-checkpoint.md -->
<!-- Verdicts live in publisher-authored PR reviews, never in this record (workflows/review.md). -->
