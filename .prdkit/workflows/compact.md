# Compaction

**Inputs**: current spec, code, constitution, agent memory, worklogs and owner direction.
**Writes**: spec, open records, inbox and `.prdkit/history/`.
**Result**: readable current intent, explicit owner questions and recoverable history.

Compact on overflow and every ten closes. Use `bash .prdkit/scripts/bash/doctor.sh` for
[budgets](spec.md#budgets) and the due signal, including pending entries. Archived closes
don't count again. An unreadable log leaves the count unverified.

## Preserve live obligations

Fit by tightening and splitting, never by dropping items. Keep current truth,
[standing decisions](spec.md#decision-disposition), why-it-works assumptions and retired IDs
(one line each). Leave amendments, superseded wording, resolved questions and history in
Git. Shorten older archive summaries; retain notable outcomes, lessons and commit pointers.

Preserve operative holds, waivers and referenced authority. Move long quotes by
[checked reference](protocol.md#authority) without narrowing scope. Before shortening State:

- Keep every open task, acceptance row, hold and carry as live text in the record, open
  child or spec home. Git pointers show provenance only.
- Retain current attempts, authority and outcome checkpoints. Fold superseded State into
  the current snapshot; keep history in Git, the PR or durable evidence.
- [Close](review.md#closing) an over-budget record only when eligible; otherwise split
  into independently shippable changes.

## Fold the log

Under `.prdkit/history/`, seed missing `log.md` and `archive.md` from
`.prdkit/templates/history-log-template.md` and `.prdkit/templates/archive-template.md`.
Fold each `log/<id>.md` row into the newest end of `log.md` (top unless oldest first),
in log order by date then full ID. Preserve reviewed commit or PR locators; delete folded
entry files. No task lists or acceptance tables. Recover the original close with
`git log --diff-filter=A -- .prdkit/history/log/<id>.md` (add `--follow` for renames);
its SHA may also be retained.

Queued closes use per-ID entries. Before enabling the queue, remove any per-close shared
index update; derive indexes from supported history or refresh separately. Serialize compaction
in a separate maintenance change; coordinate same-ID closes, shared spec edits and overlapping history.

## Archive overflow

Keep newest rows and **all dated coded changes** in the live log. Only numbered changes
enter the archive index or raise its allocation floor.

**Before removal**, commit the folded log containing the rows to index. Preserve that
snapshot on a shared ref; for squash merges land the fold first or use a durable ref.
Carry every previous sparse number forward, possibly under the cutoff, never into a gap.
Restore any missing earlier rows from the prior snapshot into the new snapshot **only**.
Keep older cutoff-only pointers for history predating it.

Use the snapshot SHA in `archive.md`:

```markdown
**Log condensed through**: 002; also 004-061, 063; those entries: `git show <sha>:.prdkit/history/log.md`.
**Allocated through**: 065
```

- Cutoff below every open, planned or retained live number; `none` if absent. Above it
  list exactly the other archived numbers: ascending, disjoint, comma-separated singles
  or inclusive ranges. Never span gaps such as 003 and 062 here. Omit `; also …` for
  cutoff-only. Keep cutoff, optional set and pointer on one line. Only a period or prose
  introduced by a period or semicolon and a space may follow the pointer.
- All numbers use one to nine decimal digits. On its own line record the maximum of
  prior floor, cutoff, archived numbers, live logs, open records and every folded number.
  Never lower it or infer it from the rewritten set. This reserves numbers without closing
  gaps. Older cutoff-only archives can omit the floor until the next pass.

Verify retrieval by number, then full ID at the pointed log. Remove indexed rows from
both live log locations. A stale sibling record cannot reopen an archived change.
Finish with `- <date> compaction: <what changed>` at the newest end of `log.md`.

## Verify recovery

Rerun `doctor.sh` for duplicates, floor coverage and sparse snapshot proof. Sparse indexes
require a floor. Regression checks use local history (HEAD for edits, otherwise first parent). Missing
snapshots fail in full clones; shallow history marked unavailable is unverified. Fetch
missing history and rerun.

Update stale checkouts before relying on status, doctor or bounds for integration history.
They use this checkout's archive. `new-change.sh` and `close-change.sh` also check HEAD
and local integration tips without fetching; allocation includes other worktrees' archives.
Let [the allocator](change.md#open-or-resume) enforce the high-water mark even for gaps.
