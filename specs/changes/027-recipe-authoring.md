# Change: Design deterministic parameterized studies for agents with packaged recipes, named references and skill discovery

**Opened**: 2026-12-30

**Parts**: P1, P3, P4

**Journeys**: J-01, J-02, J-03, J-04, J-06

**Tags**: authoring, references, skills, mcp

**Tier**: T3

**Parent**: none

## Intent

An agent working from the installed package should be able to study three
materials, select one from the sheet and reproduce it without assembling
Blender Python, remembering batch positions or reasoning through fixed steps.

Owner, 2026-12-30, conversation: “we should switch to mcp 2.0 and heavily focus on skills where makes sense”
and “we don't want to use agent inteligence where not needed and steps are determined”.
Reference example: “name.subname.AndSoOn”.

> & also please note that likely we will want to replace "blender" or "agentblender" at later point as there will be better alternative that is more agent friendly

## Spec edits

| Level | ID | Edit | Note |
|-------|----|------|------|
| L0 | J-01, J-02, J-04, R-01, R-05, R-11 | propose installed study and repeat edit | No replacement claim |
| L1 | D-04, D-07, D-09, D-14 | retain thin surfaces, bounded sheets, provider boundary and portable bundle | Study selection needs review |
| L2 | P1, P3, P4 | proposed host catalog, worker recipes and frozen selection | No new runtime part |

## Bounds

- C-01, C-02, C-08: dependency review before adoption; Blender code stays under worker control.
- C-03, C-04, C-05: retain loopback and request guards, no content in telemetry.
- C-06, C-07, C-11: procedural assets, explicit provenance, verified stills for independent consumers.
- Q-01, Q-02: check budgets before dispatch; measure warm latency and response sizes.
- Q-03, Q-04: freeze exact inputs and executable source; fresh sessions isolate scene resets.
- Others in scope: hold.

## Approach

[Study and handoff proposal](../architecture/recipe-authoring.md). At `4f4d1af`
the Linux x64 pilot sent 7,369 bytes of assembled relief Python and 162 bytes
for the subsequent three-row batch. With brass frozen, `materal: slate` succeeded
with brass pixels. A bad value on the correctly spelled field restored the prior
checkpoint. The next proof is strict installed recipes with one visual choice.

Prefer a host catalog over a new source language or a skill that assembles scripts
in a consumer repository. Keep the 024 studies and 008 setup work independent.
First validate one relief study. Defer general scene composition and backend
substitution until real usage justifies them. Qualify the SDK upgrade separately.

## Tasks

- [ ] T001 Settle project-owned study selections and independent handoff with the owner and design reviewer; selection decision.
- [ ] T002 After T001, bind approved identity, validation, replay and recovery guarantees to their owners; design trace.
- [ ] T003 Check SDK v2, optional skills, client compatibility and thin-surface parity against existing host responsibilities; migration review.

## Checks

Require bounds, doctor and a clean diff. Design review cannot qualify future code.
Subsequent delivery proofs:

- Installed package only, fresh store: produce three materials, one sheet and
  one explicit choice. CLI, REST and MCP resolve identical keys and settings.
  Reject typos, duplicate keys and excess work before session allocation.
- Reorder rows, try stale selection, reproduce offline after an upgrade and
  compare canonical digest. Verify no other session, worker or payload changes.
  Report theme preset disagreement and missing evidence separately.
- Verify the selected delivery offline and test a different producer at the
  receiver. Measure agent input, retries, latency and production corrections.
- Check SDK 2.5.0 with the matching logging dependency in an isolated locked
  build, audit, notices and package smoke. Prove legacy and stateless requests,
  resource access, guard behavior, no-Skills clients and concurrent sessions.

## Acceptance

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | R-04, R-08 | Independent design and owner decision on selection and handoff | 0 | NOT_RUN |
| A2 | R-03, R-05, Q-04 | Trace study through validation, isolation and replay | 0 | NOT_RUN |
| A3 | R-01, P1.B-01, P1.B-02 | SDK and skills design review | 0 | NOT_RUN |

## State

**Step**: intent
**Waiting on**: T3 selection decision [IN-9ae6131b86b3](../inbox.md) and independent design review
**Next**: Resolve T001 before adopting new persistent inputs. No implementation authorized by this proposal.

Local design branch `027-recipe-authoring` on 026. No PR, active hold or failed
design attempt. Recheck the integrated PV base before publication. No release action.
