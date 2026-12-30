# Executing ready work

**Inputs**: [ready scope](planning.md#hand-off-ready-work), specs, design, code, tests,
dependency evidence and policy.
**Writes**: implementation, tests, change record, durable evidence and optional ignored
scratch. Limit spec edits to approved deltas and accurate enforcement or delivery markers.
**Result**: verified work ready for [review and close](review.md) in the same delivery
range, or a recorded blocker or decision.

## Plan against the actual baseline

Record commit and relevant spec/design IDs in Approach. Reuse settled decisions without
re-approval. On resume or rebase compare actual contracts, bounds, code and dependencies;
revalidate affected tasks and evidence, preserving unaffected work and valid review coverage.
Recover missing scratch from the record, PR and actual state without reopening discovery.

Write `- [ ] T001 <outcome; dependency; check name>` with an optional part before the key
per [change.md](change.md#the-record). Keys are unique within the change; never reuse or
renumber them. Tie tasks to canonical IDs or Acceptance. Prefer vertical increments;
justify enabling tasks. Check design consistency, coverage, dependency cycles, shared
touches and negative/cross-part cases before building. Parallelize only independent work
allowed by policy. Honor hard bounds including security and data integrity from the start.

Tiny fixes need no extra plan. For substantial work optionally use
`.prdkit/templates/implementation-plan-template.md` at `.prdkit/cache/implementation/<change-id>.md`
after confirming it's ignored. Keep paths, line ranges, commands and steps in the cache or
the PR, not the record. Acceptance and State govern; preserve useful review context on the
PR or in [local evidence](review.md#local-review-closing-and-integration).

## Select work

Before each task or child, reload the [parent checkpoint](planning.md#protect-the-outcome)
where applicable. Select only authorized work with evidenced dependencies, within the
remaining allocation and all holds.
Assignment grants nothing. In the checkpoint's **Selection** explain the milestone or predeclared
enabling step advanced, why now over the next critical-path candidate, lane and budget fit,
and any temporary work's reuse or removal. For standalone work explain the choice in
ordinary State prose without checkpoint keys.

Blocked deployment, review or owner input stops only dependants. Look for independent
source/design prerequisites or another approved lane. Otherwise name the blocker and
unlocking decision. Broad continuation preserves goal, lane purposes, timebox and holds;
don't replace the critical path with adjacent improvements.

## Verify the outcome

Use documented commands, CI and test discovery to confirm directory, flags, versions,
environment and test selection/count before execution. Implement authorized work and run
the project's checks under its testing policy. Compare the diff to intent and design,
including failure behavior and cross-part interactions. Tests echoing implementation
don't prove the outcome. Zero tests, interrupted runs, incomplete logs or unavailable
tools cannot establish PASS.

Capture command, revision, environment and completed result once; reuse only while inputs
remain valid. Apply [recovery and attempt limits](protocol.md#attempts-and-stalls).
Repair routine invocation errors within authority; never retry through a hold or reset a
substantive failure. Keep held Tasks, Acceptance and evidence intact; observations go in State.

Local verification is not delivery. Leave tasks unchecked until the delivering PR deletes
them (the record at single-PR close). List authorized drops in its description:
`Drops: <change-id> T004, T005`. [Checkpoint and publish](change.md#while-building)
coherent increments. Keep live-only claims unverified until observed.

## Reassess progress

After integration compare the milestone and predeclared dependency checks to actual evidence.
Record each linked advance and only then reset **No-progress changes**. Otherwise increment
once per integrated child, including successful repairs and evidence-only work. Test, review
or PR totals alone, new children, session changes and retrofitted milestones never reset it.

Keep the parent checkpoint current in the child PR/final status. If editing the record
would invalidate final review, preserve the update on the PR until the next authorized
parent edit. Reconcile concurrent children before selecting more work.

At the progress limit, timebox or investment boundary, or lane displacement, reassess
**before another adjacent change**, even after green PRs. Compare remaining critical path,
effort spent, replacement/containment and the proposed step. Record the decision and advance
that path directly within existing authority. For more investment, changed scope or lifting
a hold, report NEEDS_DECISION with a recommendation in `specs/inbox.md`. Only the owner
changes those limits. Reassessment neither waives safety defects nor adds an approval gate.

## Exceptional findings

Correct code that violates clear intent. Choose equivalent implementations within design
and policy. Extra improvements stay optional; scope growth needs justification and authority.

Investigate only consequential uncertainty. For missing or contradictory intent or failed
design/interface assumptions, record affected IDs, evidence, impact, options and recommendation
in the inbox. Return affected work to [product or design decisions](planning.md#resolve-upstream-gaps);
implementation constraints cannot redefine promises. Continue independent ready work.
Apply decisions in their canonical homes, then update affected tasks and checks.
