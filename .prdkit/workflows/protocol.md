# Product-Kit protocol

Work toward the requested outcome. The spec rules out expensive wrong choices;
code and tests define exact behavior. Go directly to the requested operation;
use the [index](README.md) only if the route is unclear. Use helpers for facts.
Judge intent, conflicts and evidence yourself.

## Authority

Read project instructions and `.prdkit/memory/constitution.md` first. If it has
`## Binding policies`, run `bash .prdkit/scripts/bash/check-adoption.sh --binding-policies`
in the working checkout. On success read **every** listed file in order before acting.
They have the same authority as the constitution. Ordinary links do not. If verification
fails or rules conflict, report the gap and stop affected work for the owner. Never
infer permission from a proposed change, a digest or a missing rule.
A [shadow reading map](review.md#review-evidence) never waives a read. Respect
harness and user instructions. A generated plan never grants permission to commit,
push, merge, publish, spend or deploy. Resolve each action against explicit user
authorization or standing policy and applicable holds. Don't ask again for granted
authority or infer it from silence.

Only a human extends or grants: the intent owner, or a human the owner names.
This includes scope, investment, limits and further attempts. Owner words relayed
verbatim through another session or tool, with date and source, are owner direction:
record and act on them. An agent's paraphrase, summary or allocation is information.

Record a stop as a HOLD in `specs/records.md` with the owner's exact words,
source, date and stated scope. Clarify before changing scope. `until=` reminds;
only the issuer can explicitly name and lift the hold. When asked to update a
held record, write `BLOCKED` and the hold ID in State with who can lift it.
Limit other State notes to read-only observations and attempt classification.
Preserve held Tasks, Acceptance and evidence; reporting a hold is no rerun.

For long HOLD or WAIVER quotes use `.prdkit/templates/authority-template.md`
and a unique heading in `specs/authority.md`. Paste the output of
`bash .prdkit/scripts/bash/authority-ref.sh H-07` as the entire reason after
` — `, keeping scope and operative fields (`until=` or `check=`/`expires=`) in
the row. Use a new entry for changed words and a new owner row for renewal.
Reconcile broken references against original evidence; never refresh a digest
just to pass. Failure never lifts a hold.

## Asking

Act on clear requests. Explore tentative suggestions without implementing them.
Ask when interpretation materially affects behavior, scope, investment or authority.
Every question to the owner carries a recommendation. For reversible choices
state the default you will apply if no answer arrives. A one-way door waits
for an answer. Continue independent work. Keep pending direction and questions
in `specs/inbox.md`, never only in harness memory or a session log. On reply
and resume [resolve answers](inbox.md) before asking again. Respect read-only requests.

## Results

Answer first in plain language with titles alongside IDs. Give COMPLETE, READY,
NEEDS_DECISION or BLOCKED, why, evidence links and the next action. READY means
eligible. Continue authorized work until a decision, hold, gate, stall or missing
authority intervenes. Merged, live (deployed) and validated (owner or user outcome)
are distinct claims. Never invent usage, approval or results.

## Where things live

- Current intent in `specs/` ([layout](spec.md#layout)); outside observations
  in `specs/observed.md` or `specs/observed/<area>.md` (`observed-template.md`).
  Label observations, decisions, assumptions and proposals. `specs/records.md`
  (`records-template.md`) includes attestations and deployments.
- Open `specs/changes/<id>.md` holds acceptance and State. Closing replaces it
  with `.prdkit/history/log/<id>.md`, later folded into `log.md`. Never cite
  history from the spec. Read `.prdkit/history/archive.md` only on demand for
  history or before retrying a direction.
- Raw evidence never lives in `specs/`: link CI, PR or `.prdkit/cache/evidence/`.
  Optional `.prdkit/cache/implementation/<id>.md` is scratch, never the sole handoff.
  Keep agent context files for stable orientation. Templates: `.prdkit/templates/`.

## Context order

Reuse complete, current playbooks already in context here. Still refresh live inputs.
Before following a native `product-kit-resume`, run
`cmp -s "$skill" .prdkit/workflows/resume.md` with the actual loaded file's path.
Only exit 0 for a fresh, complete load from that unchanged file saves a second read.
Otherwise ignore the copy and read the installed operation; stop if unavailable.
Recheck in each checkout.

For changes, start with the request, open record and parent outcome.
Use [resume](resume.md) to recover existing work and check the delivery checkout.
Read product and architecture summaries in full, relevant design and parts on
both sides of touched interfaces, then code and tests. Read legacy material only
when linked by a part. Build for the current lifecycle stage; later stages need
owner direction. For questions read only what bears on the answer.

Use `bash .prdkit/scripts/bash/read-spec.sh specs/<file>.md` for routine reads.
Use `--index` and `--section '<heading-or-id>'` for large files (over 32 KB).
Use raw source and Git diffs for review, integrity, links and exact evidence.

On handoff or compaction keep authority sources, scope, holds and the parent
[checkpoint](planning.md#protect-the-outcome): revision, goal, architecture,
critical path, lanes, allocation used, last evidenced advance, no-progress count
and next-task rationale. Keep counts and limits bare integers (`unknown` allowed
for the count); put explanations in Progress, Selection or the PR. Reload the
parent, PR and owner direction on resume. Reconcile stale or missing data;
a summary cannot replace the goal, reset a count or restart a timebox.

## Attempts and stalls

Correct routine invocation, path or setup mistakes and continue. These consume
no fix round and grant no install, shared-host change, destructive cleanup or
retry of an ambiguous external effect.

Count attempts per acceptance item and per blocker in State across tasks, PRs
and sessions. Preserve the initial pre-fix baseline separately. Each real run
after a corrective change counts; a merged PR whose own checks pass while the
outcome still fails counts too. Review allows at most three fix rounds after
the initial failure. Carry open attempts, limits and holds into the PR and follow-up.

After three attempts or two without new information, stop that line. In the
change record write an alternatives note: knowns, unknowns, a managed or
off-the-shelf option and one that relaxes or drops the forcing requirement.
In `specs/inbox.md` label the [escalation](inbox.md#item-contract)
`NEEDS_DECISION` and link to the note. Only the owner grants further attempts,
with a stated limit.
Separately, [reassess programme progress](implementation.md) across green child
PRs too. Passing checks alone doesn't advance the critical path.

## External systems

Before depending on an external data shape, capture a secret-safe sample or cite
the upstream contract in `specs/observed.md`. Readers accept unknown fields
unless forbidden by contract. Keep a safe debug path (keys, types, error class,
upstream message). Never discard an external tool's stderr.

## Review tiers

| Tier | When | Independent reviewers |
|------|------|-----------------------|
| T0 | docs only, no behavior change | none |
| T1 | inside one part, no interface change | 1 |
| T2 | several parts, an interface, security or data | 1 per applicable concern |
| T3 | L0 edit or L1 one-way door | design review plus the owner |

Use committed integration policy for Rigor and allowed `review-t0-paths`.
GitHub reads the reviewer registry from trusted policy. The constitution can
require more. In either mode a branch can raise its tier, never lower it.
Follow [review](review.md) for review, integration and closing.
