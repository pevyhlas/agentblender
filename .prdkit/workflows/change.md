# Running a change

**Inputs**: request, owner direction, inbox, spec, code and policy.
**Writes**: `specs/changes/<id>.md`, approved spec edits, implementation, tests and evidence.
**Result**: a bounded change ready for review, or a recorded blocker or decision.

## Open or resume

**Verification is not delivery.** If the request stops at verification, update
Acceptance and State, leaving Tasks byte-for-byte unchanged, even for a task
whose outcome is verification itself. Only a delivery removes task lines.

For matching work, [resume in its checkout](resume.md). If you just completed
those checks there and inputs are unchanged, continue from that result.
Open only bounded work; settle consequential questions first. For a new change run
`bash .prdkit/scripts/bash/new-change.sh --json --short-name <name> "<intent>"`.
Work in `WORKTREE_PATH` on the rendered `CHANGE_FILE`. A fresh worktree starts at committed
HEAD: bring over needed owner direction and spec context from `UNCARRIED_SPECS`.

- `--programme` adds the commented checkpoint even to custom templates. Use only for
  programme parents and continuing queues.
- `--no-worktree` branches in place, carrying edits. `--no-branch` creates only the record
  for authorized existing-branch delivery. Pass the ID explicitly when the branch differs.
- With committed [code length](configure.md#change-ids), fetch tracking refs first and
  omit `--number`. For existing numbered plans see [allocation](#allocation-exceptions).

Open before marking `planned:`. Use the full returned `CHANGE_ID` for markers, records,
parent links, reviews and change branches. After publication clarify the title, never
rename the ID.

## The record

Use [planning](planning.md) for missing product or design definition and
[implementation](implementation.md) for ready work. Fill the generated header and relevant
sections. Put lasting facts in the [spec](spec.md) in the same PR.

- **Intent**: why now, for whom, journeys; one sentence of disposition per addressed inbox
  item (destination, still open and why, or proposed decline).
- **Spec edits**: added, changed or retired IDs by level, owner quote for L0, conflicts with
  existing lines or tests. Take contradictory directions to the owner with both quotes.
- **Bounds**: before Approach run `bash .prdkit/scripts/bash/bounds.sh <id>`. Explain how
  each at-risk bound holds, then `Others in scope: hold`. Send both sides of any conflict
  to the owner inbox; never decide or build past it. Later-stage work needs owner direction.
- **Approach**: approved design refs, spec/code baseline, execution options, choice and why.
  Put binding decisions in L1/L2 now.
- **Tasks**: outcome, dependency and check name; no paths, line ranges or commands.
  `T###` keys are unique within the change; never reuse or renumber them.
  [Optional part prefixes](spec.md#optional-change-metadata) must match the header.
- **Checks** before building: edits pass the line test, touched IDs agree with L0/L1,
  every new Q and I is enforced.
- **State** before every stop: step, wait, next action, authority per action, sourced holds,
  [attempts](protocol.md#attempts-and-stalls) per item and blocker, branch, PR and applicable
  [outcome checkpoint](planning.md#protect-the-outcome). [Compact](compact.md) superseded
  entries. Link host evidence instead of copying changing checks or review counts.
  Refresh the PR's Current status from State before handover and after material
  gate, hold, limit or next-action changes. A host refresh alone needs no commit.

### Acceptance

Before execution, state bounded PR obligations as observable outcomes mapped to canonical
R, Q, B or I IDs and proving checks. A spec-only PR proves its spec obligations, not the
future runtime outcome. Confirm observability; proof design (oracles, fixtures, controls)
belongs in the implementing PR's tests, reviewed against real code.

Keep the template's five columns even on parents. Result must be exactly `NOT_RUN`, `PASS`,
`FAIL`, `BLOCKED` or `NOT_APPLICABLE`. Link evidence in Check or below the table; PASS needs
revision, environment and output. Use CI or PR links for shared evidence; cache is local.
A green PR does not pass an item.

Separate gates from later observations up front by agreed scope and policy. Existing rows
and required checks remain gates unless the authorized owner explicitly changes them.
Never demote a failure to finish. Live claims without live proof stay unverified. Put
non-gating observations and their next check on the PR.

## While building

Default for T1/T2: one delivery range, one PR including close. Apply
[tier policy](protocol.md#review-tiers) to every PR. For `host: none`, keep PR context,
dispositions and evidence against exact commits per
[local review](review.md#local-review-closing-and-integration).

- Spec edits that claim built behavior land in the PR whose code and tests realize them.
  Owner-approved, unbuilt intent may land in a spec-only PR under the [`planned:` rule](spec.md#elements).
- A PR editing or deleting a test citing an ID also edits that ID's line, retires it or
  explains why it holds. For behavior changes without spec edits write
  `Spec impact: none — <reason>`. Unaffected changes and parts need no note.
- The PR that delivers a task deletes its line (the whole record at single-PR close).
  No `[x]`, delivered note or history entry for the task. Deletion means delivery unless
  the PR description lists authorized drops: `Drops: <change-id> T004, T005`.
- At verified increments and before stopping, [check authority per action](protocol.md#authority).
  Commit only intended work; publish when authorized (draft PR while acceptance is open). Require
  `REMOTE_READY` from `bash .prdkit/scripts/bash/check-delivery.sh --json` for a remote
  checkpoint. Matching SHAs prove availability, not acceptance. Without publish authority
  record `LOCAL_ONLY` with the preserved work. Locally use `check-delivery.sh --local-only --json`
  and name the worktree and commit.

Before review, merge, closing or finalizing another record, read [review.md](review.md).
For decisions consider [decision disposition](spec.md#decision-disposition).

### Spec first, delivery later

When approval must precede building, land just the approved delta with delivery tasks and
`planned:` markers. Leave the record open without logging a close. Put `**Step**: specified`
directly under `## State`, no surrounding whitespace, the only Step line including examples.
Keep it while delivery remains; transitions require review.

Unless the branch identifies its own record, the launcher can select a record `specified`
at merge base if it's the only existing record modified. Delete only delivered or authorized
dropped tasks. The last delivery reconciles markers and closes; any open checkbox, even
in comments or examples, blocks specified close. See
[delegated delivery](review.md#approval-and-delegated-delivery) for carriers.

**Exception**: keep `**Delivery**: cross-repo` tasks intact. Each receiving PR is the check
even for decisions; end with its URL, no `; <check name>`. Follow
[cross-repo ownership](spec.md#ownership-across-repositories) for exact task and owner
`Drops:` syntax. `status.sh --resolve-linked` reports whether
all named PRs are merged or owner-dropped for [ride-along close](review.md#closing)
on the next PR for another change there.

## Allocation exceptions

Let `new-change.sh` allocate under lock. Codes alone can collide (`export-csv-k4m`);
leading segments of three or more digits mean numbered IDs (use `page-404`, not `404-page`).
If code retries run out, retry or narrow the name. If clones claim the same full ID, stop
before merge; keep the integrated record, reopen the other work under a fresh ID and
repeat review on its new head.

Automatic numbering skips plans. For `planned: 012-export` above the high-water mark pass
`--number 12 --short-name export`; otherwise take a fresh number and update the marker.
Never reassign an old-layout plan to another slug. Current checkout, worktree base and
integration tips require current history layout. Other checkouts count read-only, even with
old history; warnings identify skipped malformed entries whose leading digits stay reserved.
On unreadable claims or refusal, stop and follow the diagnostic; never allocate by hand.
