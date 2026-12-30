# Discovering implementation work

**Inputs**: approved intent and design, current stage, code, evidence and action policy.
**Writes**: Intent, Approach, Tasks, Acceptance and State in the [change](change.md#the-record);
unresolved decisions in `specs/inbox.md`. Only authorized [spec edits](spec.md).
**Result**: bounded outcomes with justified coverage and dependencies, or a focused decision.

Use discovery for products, programmes and missing upstream definition. Send ready work
straight to [implementation](implementation.md). Planning alone authorizes no execution.

## Discover across levels

Read [Direction](spec.md#direction) with the current stage. Explain why this
proposal advances the next proof over an alternative, or what choice is still open.

What must work now, where could it fail, and what is missing? Compare L0 requirements and
journey states (including failure and recovery) with L1/L2 responsibilities, contracts,
data ownership, invariants and interactions across interfaces. Apply current qualities,
constraints and non-goals.
Check actual code and evidence; distinguish existing guarantees, approved plans and hypotheses.

For affected persistent state, trace creation, reads, updates, deletion/forgetting and
recovery across every reader and writer. Record transition owners and old/new version
coexistence under actual guarantees; don't invent lifecycle requirements.

Group gaps into verifiable outcomes, preferably across parts. Justify integration, migration
and other enabling work by the outcome and approved design. Check both directions:

- Which current promises lack work or existing proof? Explain omissions, shared coverage
  and safe intermediate states.
- Which work lacks product or design justification? Parts, feature counts and possible
  improvements don't establish completeness. Later-stage intent isn't a prerequisite.

## Resolve upstream gaps

A new promise needs user/outcome evidence, an external obligation or explicit owner direction.
Architecture can require enabling work; neither that nor a library limit, method behavior
or convenience creates L0 intent. Apply the [line test](spec.md#what-earns-a-line) and
[authority rules](protocol.md#authority); preserve owner quotes for L0. Route material design
questions through existing decisions (T3 for one-way doors). Give alternatives and a
recommendation. Stop only affected work; never choose between contradictory guarantees or
weaken them to fit code.

## Programmes

Give each delivery PR a bounded outcome and normally its own change. Use a parent only
for coordination or integrated outcomes. Name outcomes in Intent; map coverage and
owner gates in Tasks:

| Work | Outcome / canonical IDs | Design / parts | Stage / disposition | Depends on + required outcome | Completion checks |
|------|-------------------------|----------------|---------------------|-------------------------------|-------------------|

Separate required now, later, optional and unresolved work. Detail only near-ready candidates;
don't open worktrees for an inventory. Keep one row per child with linked ID once opened,
outcome, status, PR and at most three lines of carry-forward. Track in State; edit in place.
Children name the parent in `**Parent**` for status and merged-without-closing checks.
Keep execution in each child and its PR. [Closing](review.md#closing) a child doesn't prove
the parent outcome. Use [outcome tasks](implementation.md) for bounded work, no separate feature specs
or global task IDs.

## Protect the outcome

For programmes and continuing queues, fill the `--programme` scaffold
(`.prdkit/scripts/bash/outcome-checkpoint.md`) once under `### Outcome checkpoint` in parent
State. Children link it. Ordinary State prose isn't a checkpoint; a small standalone change
can describe outcome and selection in prose.

Define each enabling check in Tasks **before** starting. A reviewed interface, working
source path or deployment can advance the milestone. Link proof at its actual level
(source, deployed, user-validated); use `none` only for known absence of progress.
Count integrated children since the latest evidenced advance. Keep the scaffold's positive
limit unless owner/project sets another (cite in Allocation).

On adoption or resume reconcile fields against records, PRs and owner direction before
selection. Unreconciled history or consumption is `unknown`, never a fresh zero.
Splitting or closing preserves original failures, scope, limits, lane purposes and concurrency
cap. Spare capacity doesn't authorize cleanup. `bash .prdkit/scripts/bash/status.sh --json`
compares recorded count and limit. Judge evidence, criticality, lane drift and spent allocation
yourself; [reassess](implementation.md#reassess-progress) at the first applicable boundary.

For retiring code, identify supported path, defect and smallest safe fix. Compare repair
with permitted containment, disabling or accelerating replacement. State what code, contracts
and tests survive, what goes and when. Hard bounds and supported behavior still apply;
behavior changes need authority. New omissions merit assessment, not automatic queue growth
or a requirement to finish the retiring implementation first.

## Hand off ready work

The record suffices when it names outcome, exclusions, canonical IDs, parts and interfaces,
checked spec/code baseline, bounds, settled design, completion checks and dependency release
conditions. Separate PR gates from later observations per [Acceptance](change.md#acceptance).
Leave ordinary implementation choices open; resolve consequential blockers first.

Verify dependencies from evidence: reviewed, merged, deployed and validated mean different
things. Sequence overlapping interface/data writers until compatible. For circular proof
(A needs B live but B's merge needs A), name permissible premerge proof and the separate
integration/live gate, owner and trigger. Resequence or use an approved intermediate state
that preserves hard bounds and names remaining intent. Never demote a gate without owner
authority. Resolve cycles before implementation review; continue independent ready work
under standing policy, holds and capability requirements.
