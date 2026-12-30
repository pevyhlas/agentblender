# Change: Produce reusable rendered icon studies with structured automation, comparisons and production metrics

**Opened**: 2026-12-30

**Parts**: P1, P3

**Journeys**: J-01, J-02, J-03, J-06

**Tags**:

**Tier**: T2

**Parent**: none

## Intent

Agents need predictable render recipes, structured responses instead of parsing text,
and comparable production measurements. Maintainer requested these improvements and
a release on 2026-12-30. Target an experimental 0.3.0 preview.

## Spec edits

| Level | ID | Edit | Note |
|-------|----|------|------|
| L2 | P1.B-01 | CLI response selection and render measurements | Same operations as MCP |
| L2 | P3.B-10 | Recipe and sheet studies | No change to delivery format |

## Bounds

- C-02, C-08: Blender code only in worker recipes, no new dependencies.
- C-04, C-05: explicit local reports, no upload or telemetry change.
- C-06, C-07, C-11: procedural render studies only; verified delivery remains separate.
- C-12: compare hosts without claiming new qualifications.
- Others in scope: hold.

## Approach

Offer JSON on session, execution and rendering commands, preserving existing text,
exit codes and bounded output. Use worker recipe composition for repeatable studio
presets, original variant layouts, separate batch renders and one comparison sheet.
AGD owns pixel extraction and transparent border checks (C-07, N-01). Compare repeated
render pixel digests as diagnostics separate from replay PASS, with engine, device
and version context. Aggregate local elapsed times, supplied cost rates,
review dispositions, recovery and reproduction counts. No new daemon protocol or
consumer-specific artwork. Keep recipe inputs bounded and never overwrite sources.

## Tasks

No implementation tasks remaining. Track the release check in A3.

## Checks

Prove compatibility, negative bounds, deterministic grid math, measurement denominators
and package identity. Separate hardware observations from synthetic fixtures.

## Acceptance

<!-- Result: NOT_RUN, PASS, FAIL, BLOCKED or NOT_APPLICABLE; evidence in Check or below. -->

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | P1.B-01 | ProductionStudyTests and CLI regression lane | 3 | PASS |
| A2 | P3.B-10 | tests/test_recipes.py with Blender 5.2.1, including sheet render | 1 | PASS |
| A3 | R-11 | Tracked-source release bundle, isolated tool install and worker manifest | 2 | PASS |
| A4 | R-10 | ProductionStudyTests: rates, recovery and missing observations | 3 | PASS |
| A5 | P1.B-01 | Two animated Cycles frames report the configured base seed; caption IDs fit at 38 px | 1 | PASS |

Linux x64, SDK 10.0.113: CI filter passed 1076 with one filesystem skip
under umask 022. An initial unfiltered run included manual hardware suites and
group-writable test folders, which the daemon refused. 33 Python tests passed
with Blender 5.2.1. Public repository check and doctor passed with advisories.
Review fixes added six CLI and measurement tests. The Release rerun passed
959 Core (one filesystem skip) and 123 integration cases after one intermittent
loopback probe failure. The real-Blender CI filter passed 60 (one optional
receiver skip); the changed MCP, CLI and grid cases passed on rerun.
With the installed candidate, four CPU renders took 766 ms of worker time;
the first and fourth matched exactly. Separate OptiX tests failed because
Blender reported no GPU backend. No Metal or desktop qualification claimed.
Rebuild and record the exact publication revision and hashes separately.

The integration review identified an unobserved per-frame seed and excess caption padding.
The host now labels the configured Cycles base seed and uses the font's final glyph extent.
Release build, nine production-study tests and six integration tests passed with Blender
5.2.1, including two animated frames and MCP output. Worker code is unchanged by this fix.

## State

**Step**: verification
**Waiting on**: independent review of the integration fixes
**Next**: publish final evidence on PR #26, close and repeat CI and review on the closing commit.
<!-- Outcome checkpoint format: .prdkit/scripts/bash/outcome-checkpoint.md -->
<!-- Verdicts live in publisher-authored PR reviews, never in this record (workflows/review.md). -->
