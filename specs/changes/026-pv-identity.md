# Change: Use PV for project attribution and decouple receiver lookup from publisher naming

**Opened**: 2026-12-30

**Parts**: P1

**Journeys**: J-04, J-06

**Tags**: packaging

**Tier**: T2

**Parent**: none

## Intent

Use the maintainer's requested PV identity in project metadata. Retain the existing
AgentBlender tool name and the evidence boundary for the historical receiver.

## Spec edits

Spec impact: none — publisher metadata and test fixture lookup only.

## Bounds

- C-01: retain the MIT terms and all vendored license notices.
- C-11: retain the exact historical receiver digests and payload checks.
- Others in scope: hold.

## Approach

Keep the package ID, command and namespace. Resolve the optional receiver's
versioned store directory by tool suffix, rejecting ambiguous candidates.
Qualification still requires the exact recorded archive and installed bytes.

## Tasks

## Checks

Inspect the clean package and exercise successful and ambiguous store lookup.

## Acceptance

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | R-11 | Linux x64 SDK 10.0.113 at 98034f7: PV metadata, MIT notices, isolated install and six worker modules verified | 1 | PASS |
| A2 | R-08 | Same revision: ReceiverPackageTests passed for unique, missing, unrelated and ambiguous entries. Both archive digests and payload checks match main. | 1 | PASS |

## State

**Step**: verification
**Waiting on**: hosted CI, independent review and owner approval
**Next**: Verify the closing head on PR #28 before integration.

All 124 non-Blender integration cases passed. The first Core run failed the
desktop probe transition assertion after stopping a loopback listener. The
unchanged Core suite passed on repeat (960 passed, read-only filesystem case
skipped). No desktop or worker behavior changed.
