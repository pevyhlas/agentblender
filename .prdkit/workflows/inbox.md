# Review the owner inbox

**Inputs**: requested repositories, IDs or tags, `specs/inbox.md`, owner answers, linked spec,
policy, changes and records.
**Writes**: selected items and their governing destinations and obligations only. In previews
or read-only sessions write nothing; flag any new answer as unpersisted.
**Result**: only unresolved owner questions await the owner. Report decisions and destinations,
remaining work and holds, scoped counts of questions and pending processing, and the next action.

## Reconcile before asking

Use `bash .prdkit/scripts/bash/status.sh --json` for queue state and linked work;
`bash .prdkit/scripts/bash/doctor.sh` diagnoses malformed items, stale answers, broken
escalations and budget overruns. A failed read is not an empty queue.

Identify the checkout, branch, revision and local edits. For latest-main review, verify the
remote snapshot and reconcile newer local answers before writing. Across projects, qualify IDs
by repository and apply each project's policy. Never scan for other projects or assume write
permission. Mention known processing outside the filter without expanding the review or edits.

Apply [Resolve owner answers](spec.md#resolve-owner-answers) to pending direction, answers
even on open items, and retained resolutions. Move agent-owned checks and follow-up to Tasks/State.
Preserve acceptance, attempt limits and holds. A product answer alone never authorizes execution.

Before applying a reply, re-read the item. Match the repository, unique ID, revision and
actual question and options the owner saw. Numbers and batch approvals of recommendations
apply only to those exact choices. Preserve stale answers and provenance; keep revision
mismatches open for clarification. Resolve duplicate identities before accepting ID-based
answers. Never invent missing provenance.

Ask only about unresolved choices, one at a time, dependencies first then oldest.
Show ID, revision, tags, why the owner is needed, options, recommendation and any authorized
reversible default. Use the native question tool when available, otherwise ask in conversation
and wait. Accept free text and qualifications. Silence, dismissal or skipping leaves the item
open; an explicit deferral needs a reason and revisit trigger.

Apply the same resolver to each reply and reconcile [Direction](spec.md#direction)
before moving on. Verify the governing diff, provenance
and remaining obligations before removing the item in the same edit. If incorporation cannot
finish now, save the answer immediately with its destination, blocker and next actor.
Acknowledge the selected meaning, qualifications, canonical path/ID and inbox disposition.

## Item contract

Use `.prdkit/templates/inbox-template.md` for headings, actor/date line, keyed options,
**If no answer**, related links and Answer fields. Link background.

- `## Waiting for you` (`agent · open`): `decision` (at least two keyed options),
  `clarification`, `feedback` or `escalation`. Include observations only the owner can make.
- `## To incorporate` (`owner · processing` or `agent · processing`): temporary answer handoff.
  Incoming `direction` uses `owner · processing`. Quote operative words in **Answer**
  (`>` for multiple lines); retain the original date, source and answered revision.
- Generate a fresh `IN-` plus 12 lowercase hex digits (`od -An -N6 -tx1 /dev/urandom | tr -d ' \n'`).
  Check for collisions. Never renumber, reuse or derive IDs from titles or position.
- Start **Revision** at 1. Increment for changes to the question, option meaning or order,
  relevant context or action scope, not moves, tags or cosmetics. Use lowercase kebab-case
  for unique, never reassigned option keys and comma-separated topic tags.
- For an escalation, pair `**Blocks**: 004-export T003` with `**Waiting on**: owner: T003`
  in the change's State (comma-separate multiple open task IDs). Update State only when a
  recorded answer clears the blocker; a disposition alone cannot unblock work.
