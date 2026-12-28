# Change: Production renders

**Opened**: 2026-12-28 · **Parts**: P1, P3, P4, P5 · **Journeys**: J-01, J-02, J-04, J-05 · **Tier**: T2 · **Parent**: none

## Intent

Agents need rectangular assets, render data for downstream compositing and a bounded
worker lifetime for repeated GPU jobs. Square defaults and the strict still payload remain.

## Spec edits

| Level | ID | Edit | Note |
|-------|----|------|------|
| L2 | P1.B-08, P3.B-06 | Extend temporary settings to pass flags | Cycles |
| L2 | P4.B-04 | Optional local worker rotation between variants | Same frozen base |
| L2 | P1.B-25 | Support independent still dimensions | Same payload profile |
| L2 | P1.B-07, P5.B-01 | Isolated local renders | Explicit local routing |

## Bounds

- C-02, C-07: Blender renders data passes in the worker; no host imaging dependency.
- C-11: EXR is a working render only. Delivery stays a verified PNG and descriptor.
- Q-02, Q-04: previews fit 512 px, one sheet per batch, no silent retry of failed jobs.
- Others in scope: hold.

## Approach

Share validated optional `width` and `height` across CLI, REST and MCP. A pair overrides
the square shorthand. Use the existing worker `res` pair; fit previews proportionally.
Keep delivery `res` as longest edge, verify each framing dimension against the recorded
effective settings. Preserve old square receipts.

Opt-in `passes` on local Cycles finals and batches writes one full-float multilayer EXR
alongside the beauty PNG from one render (Normal, Z, object and material indices). Restore view-layer
flags and format even on failure. Return paths only. Explicit local-only options bypass
desktop with a reason; ordinary jobs keep routing and transfer semantics.

Offer local batch `recycleEvery` and batch-wide samples/seed controls. Rotate only between
completed rows, recheck GPU capability, keep one sheet. For sessions, isolate heavy finals
on request using the existing transient checkpoint path, leaving the interactive worker
intact through timeout. Preserve the existing single-slot lease and checkpoint recovery.
The host can bound each final or batch render with `timeoutSeconds`. The default
stays 600 s; the local Metal probe spent several minutes in kernel compilation.

## Tasks

Implementation and source recipes are ready for verification.

## Checks

Locked restore, build with warnings as errors, unit and Blender integration lanes.

## Acceptance

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | Rectangular images and receipt | `ProductionRenderTests`, `DeliveryExportTests`, development receiver smoke | 1 | PASS |
| A2 | EXR data and worker recovery | `ProductionRenderTests`, `TimeoutRecycleTests`, `RenderStateIsolationTests` | 1 | PASS |
| A3 | Metal batch with worker replacement | `RecycledMetalBatchProducesBothPassFiles` | 1 | PASS |
| A4 | Portable operations and stylized relief | `tests/test_recipes.py` with Blender 5.2.1, including shared mesh and extreme thickness | 1 | PASS |

## State

**Step**: verification
**Waiting on**: branch CI
**Next**: Record the head checks on the PR. Independent design review passed.
Blender 5.2.1 local evidence: `.prdkit/cache/evidence/010-production-renders/production.log`
(12 passing, including rectangular PNG and EXR, tampered receipt, state restoration and
isolated timeout recovery). The separate pinned AGD receiver check was skipped locally.
`metal.log` in the same directory records two Metal rows, one worker per row, with
both PNG and multilayer EXR outputs (4 m 58 s total). This covers the render path only;
the broader 009 hardware qualification remains separate.
`release.log` covers 18 core and five integration cases after adding the deadline
override, including the live CLI/MCP journey, desktop batch transport, Metal batch
and retry after an isolated timeout.

Review added host-owned staging and rollback, failed row and output hints,
float channel and sampled index assertions, rectangular receiver coverage
and usage errors for misplaced options. `review-release.log` covers cleanup
and forced timeout. The development receiver imported a 96×64 study with
matching decoded samples; see `specs/observed.md`. Historical 0.3.0
package hashes were unavailable and remain pinned.
