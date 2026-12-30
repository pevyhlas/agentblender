# Review, merge and closing

**Inputs**: [change](change.md), diff, spec, acceptance evidence, trusted policy and reviewers;
PR in GitHub mode.
**Writes**: review package, durable reports and evidence, authorized host reviews, closing
log entry and record deletion.
**Result**: ready for authorized integration, review pending or a recorded blocker.

Does this revision deliver the approved outcome? What proves it? What still needs a decision?
Check [authority and holds](protocol.md#authority) per action. Keep each hold's source and
scope until its issuer lifts it. No gate grants permission to commit, push, publish or merge.
Helpers below live in `.prdkit/scripts/bash/`.

- **Reviewing**: use [Review](#review) and the [review prompt](../templates/review-prompt-template.md).
  Coordinators supply [evidence](#review-evidence), [applicable inputs](#additional-review-inputs)
  and [report instructions](#reports).
- **Finishing**: apply [Closing](#closing). Follow `.prdkit/.manifest`:
  [local integration](#local-review-closing-and-integration) or [GitHub merge](#merge).
- **Special cases**: [delegated tasks](#approval-and-delegated-delivery),
  [closing another record](#review-carrier), [approval carry](#approval-carry),
  [required workflow](#github-required-workflow-refresh-and-land).

## Matching procedures

Read `docs/` and `examples/` below at the kit revision used by the trusted installation.
In a consumer, use the gitlink committed at `adoption-source` (default `.product-kit`)
in the trusted project revision. For example, read `git -C "$source" show "$pin:docs/base-merges.md"`
using that source path and full gitlink SHA, even if the checkout has moved. In kit
source mode use this revision’s files directly. If a needed reference is unavailable,
report the gap and pause that operation. Never substitute the latest branch.

## Review

The worker arranges independent review, not CI. Use the gate's effective [tier](protocol.md#review-tiers)
and trusted `.prdkit/memory/agents.md`. Inspect any earlier record revision named by the
floor; raise the carrier's declaration as needed. Cover every applicable concern, including
each `review_path_policy.required_lenses` entry with its reasons. Choose a fresh reviewer
who did not implement the change. Exclude all contributors; resolve every `UNATTRIBUTED` commit.

**Judge against BASE and trusted integration policy.** Read the trusted constitution
and all its binding policies. Review proposed documents and pin changes as
constitution edits under the old rules. HEAD cannot drop a binding citation,
parent hold or acceptance criterion by omitting it. A relaxation or removal is a finding
unless the change record justifies it and the owner approved it through the existing process
([Spec edits and Bounds](change.md#the-record)). Check deleted tasks against actual delivery;
only a `Drops: <change-id> T004, T005` line in the PR description or durable local evidence
marks exceptions. Never check off, annotate or log delivered tasks.

Critical and high findings block, medium blocks under `Rigor: full`, low is advisory.
Record hygiene alone is advisory; report contradictions against the live spec.
A failed tool run isn't a product FAIL. Missing reviewers or unverified required inputs
leave review pending: name the gap.

**On FAIL** use [Attempts and stalls](protocol.md#attempts-and-stalls): at most three fix
rounds after the initial failing review. Track outcome attempts separately. At either limit
or two attempts without new information, stop that line and take alternatives to the owner.
Preserve counts and holds across handoffs. Never dispatch a round with no source change
just to regenerate a package. For fixes use `--since <previously-reviewed-head>`
with the current trusted merge base, prior findings and a map to fixes and affected obligations.
Keep the full diff available. Review a new closing delta when fresh approval is needed.

### Review evidence

Send `.prdkit/templates/review-prompt-template.md`. On the standard route read
the full `diff.patch` first and
the verified `evidence/facts/summary.md` second if available, then `index.md` →
**Review obligations**. Require `obligations.md` and full context when the index says so. Otherwise
open supporting files only for findings or obligations. Confirm read paths, shell, network and
report channel before dispatch. Supply shell-less reviewers captured `bounds.sh` output
with input revision/hashes. Make head `specs/` searchable when possible.

**Uncommitted work**: send the tracked diff and untracked file contents with hashes,
obligations and gaps inline. Without trustworthy coverage leave review pending.

**Committed range**: Once per round at the exact head, run
`.prdkit/scripts/bash/facts.sh <change-id> --base <base> --head <head>` in the current mode;
add `--pr <number>` on GitHub when available. Recollect after switching modes.
Only after collection exits 0, verify the pair before attaching. Use the returned directory:

```bash
stamp=$(bash .prdkit/scripts/bash/facts.sh "$id" --base "$base" --head "$head" --check-pair "$dir")
```

The helper checks the binding (`index.json` fields `change_id`, `key.base` and `key.head`
must match this round's ID and full SHAs) and summary, including the SHA-256 of the raw
index bytes. Facts are evidence, never a gate decision.

Choose one packaging route. Required lenses specify who must review, not how to assign work.

- **Standard package (default)**: assign each required lens manually, including in
  linked projects. Run `.prdkit/scripts/bash/build-review-package.sh <change-id> <base> [head]`.
  For a verified pair, attach both files via `--facts`. Before dispatch repeat the change/range
  and SHA-256 checks on the copies at `evidence/facts/summary.md` and `evidence/facts/index.json`.
  Repeat with the package's `evidence/facts` directory and `--expect-index "$stamp"`.
  Require both exits zero. On refusal or mismatch omit the facts, never reuse the old cache; rebuild without bad copies
  and supply verified fallback evidence. `facts.sh --verify` optionally recomputes in CI.
  Use `--context <path>` for tracked HEAD files and `--evidence <path>` for completed local
  results. `manifest.tsv` locates attachments under `evidence/`; `facts/` is reserved.
  For large specs add `--lens NAME` per assignment. Start with `focus/core.md` and the
  assigned view. Attach prior stamped reports with `--evidence` alongside `--since`.
- **Optional automated dispatch**: only if the project adopted it and meets
  `docs/review-dispatch.md` prerequisites (explicit GitHub lenses, single repository,
  open same-repo PR and selected record at HEAD), use `review_dispatch.py` instead.
  It builds one package and binds per-lens briefs. Resolve a refusal before proceeding;
  switching routes cannot waive a missing obligation.
  Keep expected digests outside reviewer write access. Supply additional evidence and trusted
  prompts separately; never edit the sealed package. It does not attach `--facts`.
  `--focus` builds the same views for the required lenses.

**Focused reads**: check the required sources in the core. Follow its fallback on gaps.
Verify prior report, assignment, range, fixes and current obligations before requesting
confirmation. A delta alone never proves coverage or a base merge. Keep the full patch
available. Record phase times and named section requests outside the package with
`.prdkit/scripts/bash/review-focus.sh` (see `docs/review-packages.md` → **Lens views**).

**Shadow comparison** (optional): with all assigned lenses, add `--policy-shadow EFFECTS`
per `docs/review-packages.md` → **Policy reading map**. Assess the whole range,
including indirect effects; pass `unknown` if unsure. Rebuild on range, policy,
effect or assignment changes. Read **all** originals, even proposed deferrals.
Report any missed obligation; stop the pilot on a miss. Keep full evidence and review.

**Check for gaps.** Compare packaged obligations with BASE and HEAD records, canon,
parents, citations and dependencies, including added or removed specs. Check full bound
bodies, trusted default-branch policy, acceptance, required verification and prior findings.
HEAD bounds are absent only with a complete inventory and valid current or recovered scope;
unavailable means unknown. Put any missing mandatory obligation or unresolved question inline
in the dispatch prompt with its source path. `.prdkit/scripts/bash/role-digest.sh <role>`
locates working-tree policy excerpts and input blobs; it cannot replace trusted sources.

Each result needs command, revision, environment, completion/exit status and limits. Copy
sibling or remote evidence into the checkout with provenance; verify reviewer access.
Use verified facts for captured CI, including failures and **not collected**. Without facts
the index records no CI collection. Don't investigate missing optional CI or infer success;
verify required CI separately.

### Additional review inputs

- **Spec edits**: apply [Levels](spec.md#levels), [What earns a line](spec.md#what-earns-a-line)
  and [Left open](spec.md#elements). Send those rules with the prompt. For standard packages:
  Snapshot the installed prompt and `.prdkit/workflows/spec.md` with `--context`
  if the trusted copies are tracked at the reviewed head; otherwise attach both at dispatch.
  Use the `level` category for misplaced or over-budget additions. In spec-only reviews,
  defects in intent or observability count now; requests for step logic, schemas or
  test procedures in L0–L2 or the record
  are low (advisory); tag them `defer: implementing PR`.
- **Spec-fit**: add `.prdkit/templates/spec-fit-prompt-template.md` and approved Tasks and
  Acceptance for the change and any named parent, including pre-deletion versions.
- **[Delegated delivery](#approval-and-delegated-delivery) below T3**: add gate output,
  the exact trusted target parent blob named by `decision_delivery`, bound task and cited
  acceptance evidence to **Review obligations**. Check the exact diff against full Bounds,
  Stays owner and Escalate if. Paths alone cannot prove delivery. Block deviations,
  changed requirements or owner decisions, escalation triggers and unjustified lower tiers:
  cite the path or obligation, require T3 and review at that tier.

### Reports

Send the format from `review-report.sh --help`. For a mapped reviewer and harness save the original
`review-report.sh scaffold` and send a copy. Check the assigned lens header (including
`Lens: spec-fit`) before linting. Before publication run `review-report.sh lint --strict` with trusted
`--rigor` and `--scaffold <saved-original>`. Omit `--scaffold` only for an allowed
unstamped manual report, never to bypass a failed required lookup. Only comparison
with the original verifies stamps, and only in the opening header. Lint checks format,
not approval. Keep reports verbatim on the PR or in durable local evidence, outside the
temporary record and cache.

### GitHub evidence and submission

Use `pr-state.sh` for snapshots and `ci-wait.sh <pr-number> --head <sha>` for required
checks. Opt into reruns only for operator-approved failure signatures. Neither replaces
the live gate.

Submit a normal PR review under the reviewer's own configured identity for the inspected
SHA (`commit_id` via API). Approve a pass or request changes with findings. Never pass
credentials through the kit. For opted-in automated handoff use `review_handoff.py` per
`docs/review-dispatch.md` → **Return a report**;
verify the receipt, account, PR, live head and report before posting.

## Closing

Close in the delivery PR when required acceptance and review pass or the owner explicitly
disposes of the change. Structural closure can precede final review; live gates still apply.
For a single-PR change, deleting the record delivers its tasks except declared drops.
Non-final PRs [delete delivered tasks](change.md#while-building) or belong to a child.
Every deleted record, including cancellation, needs its own log entry in the same change.

**Before final review**, reconcile approved intent with behavior
([decision disposition](spec.md#decision-disposition)). Remove only built `planned` markers.
Preserve hypotheses and unbuilt intent; explicitly dispose of unmet requirements with
durable follow-up. On cancellation withdraw, defer or rebind unfinished intent.
If the project uses `specs/design.md`, keep current owner UI decisions as dated, sourced
one-liners under **Decisions**, replacing superseded ones.

Preserve scope/design links, useful implementation context, review and verification evidence,
unknowns and merge handoff on the PR or in local evidence using
`.prdkit/templates/pr-summary-template.md`. Squash can erase intermediate commits.
Remove tracked execution files under normal review. Discard ignored scratch only after
preserving useful context. A child updates only its parent's row and checkpoint;
put lasting follow-ups in the row or spec.

`close-change.sh` commits the record deletion and `.prdkit/history/log/<id>.md` using
ambient Git identity (`--help` for overrides). Keep the whole row within 200 characters
including date, ID, tags and any commit locator. [Compaction](compact.md) folds these entries.

- **Local**: use [local review and integration](#local-review-closing-and-integration).
- **Single GitHub PR**: before final review run
  `.prdkit/scripts/bash/close-change.sh --before-review --pr <url> <id> "<intent> — <IDs> — <disposition; runtime unknown if relevant> — <PR>"`.
  This checks structure and URL syntax only, granting no carry. If log text depends on
  review, omit `--before-review` and close after the current head passes `check-review.sh`.
  The gate reads the record at the close's parent; fixes can raise the tier.
- **[Spec-first](change.md#spec-first-delivery-later) without a carrier**: name the branch
  exactly the ID. An already-merged record must be `specified` on the committed default.
  Resolve every open checkbox while `specified`; owner disposition with tasks remaining
  needs a reviewed Step change and disposition of unfinished intent first.
- **Parent, merged-open or distributed record**: use a [review carrier](#review-carrier).

On GitHub, push only with authority. Rerun CI and the [live gate](#merge) on the closing SHA;
the log itself may trigger a floor or lens. Any new commit, including the closing commit,
voids an exact-head owner approval or an exception bound to that head. Since 3.3.4,
[owner carry](#approval-carry) can preserve approval through closing, never a head-bound exception.
Re-review changed scope, acceptance or policy.

Later defects use linked fixes inheriting unresolved attempts, limits and holds. Never
retroactively pass an unknown, erase unmet work or reopen for cleanup. Non-gating observations
need no cleanup PR.

### After integration

From the main checkout run `.prdkit/scripts/bash/cleanup-change.sh <id>` after merge.
It preserves evidence and quarantines the worktree and registration. Inspect and recover
needed work before manually purging retention refs or quarantine. Clean supported submodules
need no `--force`. `cleanup-change.sh --closed` sweeps eligible `.worktrees/<id>` on matching
branches (record gone and log present on trusted integration), skipping dirty or locked
worktrees and preserving branches. For `--no-branch`, close through the authorized route
but skip cleanup of the shared checkout. Publishing requires an authorized named branch.

## Local review, closing and integration

With `host: none`, apply the same review, task and disposition rules. Bind decisions,
reports, checks and runtime unknowns to the reviewed commit and environment in durable
project evidence. Run `.prdkit/scripts/bash/check-review.sh <id>`. Surface effective tier,
path warnings and reasons. A structural pass verifies neither approval nor acceptance;
T1–T3 minimums are not host-verified.

After constitution-required independent review and acceptance pass or owner disposition,
run `.prdkit/scripts/bash/close-change.sh <id> "<intent> — <IDs> — <disposition>"`.
Pass `--base <branch>` to both helpers for custom integration. Keep the logged pre-close
commit reachable to resolve it; optional `--pr` is display only. For handoff report the
preserved branch and commit with `check-delivery.sh --local-only --json`. After authorized
integration use [cleanup](#after-integration). Publishing, release and deployment each
need their own authority.

## Merge

GitHub only. Run required checks and
`.prdkit/scripts/bash/check-review.sh --pr <url> --head <sha> --json <change-id>`.
Require exit 0, `result: pass`, `authority: host`. Without `--pr` a clean preview exits 3.
A receiving PR uses its declared `Change:` locator (`org/repo:N` or `org/repo:export-csv-k4m`;
`docs/ci-gates.md` → **Linked spec gates**).
With merge authority, merge only the checked SHA (`--match-head-commit`).

Read the live result against trusted default-branch policy:

- **Approvals**: T0 needs no positive review by default. T1–T3 need an independent
  `review-publishers` account's `APPROVED`; T3 also needs a `review-owner`. The author
  counts for neither, dual-listed accounts only as owner. Require each account's latest
  submitted review on the exact head unless the gate [verifies carry](#approval-carry).
- **`areas`**: with `review-lenses`, require a mapped publisher (T3: `design` plus the
  separate owner). One account can cover multiple concerns. Verify every applicable T2
  concern even if one meets the gate minimum. Explicit path-policy lenses require approval
  given on the checked SHA, even at T0.
- **`path_checks`**: require successful exact-head runs from the bound GitHub Apps for
  trusted version 2 `.prdkit/memory/review-checks.json` requirements at every tier.
- **`blocking`**: outstanding `CHANGES_REQUESTED` on any PR commit blocks every tier.
  Address it and obtain the same reviewer's later qualifying approval or owner/maintainer
  dismissal of that specific review ID. Pushes, comments and other approvals cannot clear it.

Keep the head when the target advances and gates still accept it. Discard snapshots if
the target moves during a read. Rebind on new head or retarget. Ask the owner about draft
readiness or missing owner approval; request missing independent reviews from mapped
publishers. Wait for pending checks; hold on missing evidence. If a rule requires updating
the base, record why. Only a proven equivalent base merge (`docs/base-merges.md`)
permits confirmation where policy allows; otherwise review the new head fully. Every SHA
needs its own build evidence.

### Approval carry

Rely on the live gate (`docs/ci-gates.md` → **Review check**)
for carry. If uncertain, ask for fresh exact-head approval. `reviews_repointed`
shows where a moved review was actually given. Agent reviews remain exact-head.

- Publisher/lens approval may count from a validated closing commit's parent. Trusted
  `publisher-approval: diff-carry` can also credit an identical PR diff (`reviews_carried`).
- T3 defaults to `owner-approval: exact-head`. Under `owner-approval: exact-head-opt-in`, only that
  owner's unedited PR conversation comment with `owner-approval: carry` alone on a line
  enables carry. Edited or deleted markers don't count. An owner `CHANGES_REQUESTED`
  or `DISMISSED` submitted at or after the latest eligible marker revokes it. Incomplete
  comment reads require exact head. `owner-approval: per-pr` needs no marker; restore `exact-head` before
  production. Policy changes require owner review.
- Inspect `owner_approval` for the decision, subsequent commits and any marker.
  Owner carry (`docs/ci-gates.md` → **Per-PR owner approval**)
  needs the latest deciding review to approve an ancestor on this PR. Net changes since
  approval to trusted governance paths (`docs/base-merges.md` → **Governance paths**)
  must match the unique trusted target merge base (mode and object ID or both absent),
  except this change's log. Unreadable proof or Git-quoted paths stop carry.

### GitHub required workflow: refresh and land

After review submission, edit or dismissal, **Re-run all jobs** on the latest registered
review run for this PR, target branch and head. Verify the original event, not branch
or current association alone. Use manual refresh for forks, any retarget (even reversed),
ambiguous bindings or unavailable automation. Hold if binding cannot be verified.
Optional v2 `examples/prdkit-review-signal.yml` and `examples/prdkit-review-refresh.yml`
require a protected default and pilot proof (`docs/ci-gates.md` → **Refresh the required verdict**)
of original events and refreshed attempt consumption.

Immediately before landing, repeat the full review rerun and verify the merge box consumes
that successful new attempt on the current head and target. A concurrent dismissal can
invalidate it. Hold without proof of consumption and applicable producers.

With explicit merge authority, current `origin` policy ref and v2 registration readback
access in a trusted checkout:

```bash
bash .prdkit/scripts/bash/review-delivery.sh --repo OWNER/REPO --policy-ref main land PR_NUMBER --head SHA
```

This submits one squash using PR title and body, relying on required gates and a verified
live v2 registration without bypass or queue. Coordinate retargets: only the head is guarded
atomically. For unverifiable registration (including `producer-binding-unobservable` for
path-only producers), use manual pre-merge recheck on an owner-verified lane. If landing is
ambiguous, inspect the PR and merge commit before acting again.

## Approval and delegated delivery

Give the owner the one-screen **Owner brief** from `.prdkit/templates/pr-summary-template.md`
before asking. Group effects by task with success, failure, exclusions and links at the
proposed SHA. After a split or rejection, revise the set and seek a decision on that revision.
On delivery report `review_tier` and `owner_decision` separately. For the optional
`--owner-scope` pilot see `docs/ci-gates.md` → **Owner scope**. A prior decision never
replaces required review, a hold release or approval of this PR.

An approved T3 [spec-first record](change.md#spec-first-delivery-later) can delegate T1/T2
delivery under the trusted gate and launcher (`docs/ci-gates.md` → **Decision delivery**).
Merge with `**Step**: specified` and `**Feature status**: pending` directly under `## State`
and these sections once each:

```markdown
## Bounds

- Delivery paths: ["src/reporting/**","specs/parts/p2-reporting.md","tests/reporting/**"]
- Keep the existing retention limit.

## Stays owner

- Changes to the retention limit or the public contract.

## Escalate if

- Delivery requires a different retention guarantee.

## Tasks

- [ ] T003 Show the report timestamp; reporting checks.
```

Keep prose bounds: each JSON glob (`docs/ci-gates.md` → **Trusted path policy**)
delegates every match. Use real owner and escalation bullets (`- None.` if applicable)
and visible top-level unchecked tasks with unique, never reused `T###` keys and optional
scoped part prefix. `doctor.sh` readiness and Feature status diagnostics are advisory
even under `--strict`; review decides whether more decisions are needed.

Use one numbered carrier per task, its ID for branch and gate, and one exact header such
as `**Implements**: specs/changes/004-reporting.md#Tasks T003` naming the same-repo target
record. In that record delete only the bound task and set Feature status to `in-progress`
if tasks remain, `complete` otherwise. Recheck target progress before integration; sync
and recalculate if changed. Apply [delegated review inputs](#additional-review-inputs).
Status proves neither review nor acceptance.

Close the carrier normally. Leave the complete parent open for T3 closure. Other edits
including Step changes or owner-disposed `dropped` status require separate review at the
record's tier. Path or decision deviations require T3.

## Review carrier

Finalize a programme parent in the last relevant PR after required outcomes pass or owner
disposition. For a parent or older record, the implementation record is the **review carrier**.
Before final review transfer remaining acceptance, findings, attempts, limits, holds and
disposition with origins. Preserve reports, verdict history and non-gating unknowns.
An unresolved FAIL needs a later clean verdict from the same registered reviewer.

Use the combined highest tier and all concerns including owner gates. Post useful evidence
on this PR, log and delete the other record before final review. Review the combined diff,
deletions and integrated outcomes. Run the [live gate](#merge) on the carrier's final head;
obtain fresh coverage for changed work. Avoid mutually dependent record updates.

**GitHub ride-along**: close an unchanged trusted-default record on the next relevant
change's branch (named for that carrier), never a cleanup-only PR. After the carrier
passes at least the old tier and before final review run
`.prdkit/scripts/bash/close-change.sh --ride-along --pr <url> <record-id> "<log text>"`.
The single-parent commit only deletes that record and adds its log.

- **Merged without closing**, neither specified nor distributed: writing and verifying
  require Python 3.11+. Clean default-branch syncs may follow if both close paths survive.
- [Distributed record](spec.md#ownership-across-repositories) (`**Delivery**: cross-repo`):
  require every listed PR merged
  or owner-dropped and a net change of the carrier's own. Declare at least the closed
  tier and cover its path-policy lenses. Require fresh final-head approvals from every
  role, no carry. Merge outside the queue (`native ride-along-close`).
