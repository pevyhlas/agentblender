# Change: Label study captures and preserve the selection for contextual review

**Opened**: 2026-12-31 · **Parts**: P1 · **Journeys**: J-02, J-04 · **Tier**: T3

## Intent

Owner, art tools conversation 2026-12-31: “lets go with .7”. Agents currently
correlate draft file positions and choices manually. Raw worker PNG metadata
is unsuitable for the strict screenshot receiver. Give projects portable
labels, review copies and pins. No existing inbox decision is required.
Usage basis: the experimental.6 installed CPU assembly exercise on
`3c3638e` produced two numbered draft paths, separate target rows and
ancillary PNG chunks including text. Check the extra payload and latency of
the optional projection with local `recipe_study` spans (R-10, D-08).

## Spec edits

| Level | ID | Edit | Note |
|-------|----|------|------|
| L1 | D-04 | Study review projection | No worker or replay changes |
| L2 | P1.B-01 | Optional review result | Existing transports |

## Bounds

- C-02, C-07, C-08, N-01: host C# uses existing PNG container normalization only. Capture comparison and 2D analysis remain external.
- C-04, C-05, C-11: relative paths and pins in review metadata, no new telemetry, no consumer runtime dependency.
- Q-01, Q-02: no new worker call, at most twelve 512 px rows and one sheet. Bounded file reads, metadata only in responses.
- Q-03, Q-04: no change to revision, cache or delivery format. Only publish a complete set in fresh owned batch space. Report failure with existing partial progress.
- Others in scope: hold.

## Approach

Extend the existing study instead of adding a session or a new operation.
Optional `review:true` is excluded from selection identity. Return a v1
`review` with revision, kind, subjects, captures and selection when chosen.
Map the study, pRES, inventory and variant key to `study.pRES.inventory.variant`.
Each subject specifies `sizes` by name with width/height, themes and states.
The captures map holds file and SHA-256 by this exact key. Plans include
no captures. A selection without delivery has no verified pixels.

For completed draft batches, use only fixed profiled study outputs. Bound
each read to 4 MiB, verify dimensions, strip metadata with existing IDAT-
preserving normalization and stage the copies in a fresh sibling of the sheet
under its batch directory. Publish by directory rename; resolve relative
paths from the sheet directory. Keep original files and hashes available.
For selected delivery use the verified generation-relative handoff, one
selected state and snapshot identity. No admission, authenticity or artistic
claim. Use installed Skills, guide and project capability to discover the
contract. Preserve existing behavior without opt-in.

## Tasks

- [ ] T001 Return planned keys and selection identity without altering study revisions; StudyReviewTests
- [ ] T002 Provide detached draft copies and verified selection pins after T001; CPU study and receiver
- [ ] T003 Expose examples and capability through all surfaces after T001; installed guide and parity

## Checks

All review lenses apply. Use isolated runtime and installed tools. Verify untouched worker.
Compare an identical dry run with and without review using an in-process
listener. Record outcome, tier, elapsed time and bytes, with no exporter,
project content or new metric labels. Preserve the contract in the public guide.

## Acceptance

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | R-14, Q-03 | Dry run, selection, stale input, reorder and unchanged revision | 0 | NOT_RUN |
| A2 | Q-02, Q-04, P1.B-26 | Draft bytes, hashes, bounds and verified selected generation | 0 | NOT_RUN |
| A3 | R-01, P1.B-01 | Installed guide, CLI, REST, MCP and CPU study | 0 | NOT_RUN |
| A4 | R-10, C-05 | Local operation spans and payload delta, no content | 0 | NOT_RUN |

## State

**Step**: implementation
**Waiting on**: study implementation and local evidence
**Next**: Plan and test on 032-study-review. Branch publication and gated merge authorized. No holds, worker changes, publication of releases or rollout.
