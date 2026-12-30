# Status

**Inputs**: the question and a fresh status snapshot.
**Writes**: none. Never store generated status in the spec.
**Result**: an answer, the limiting step and who can move it.

Run `bash .prdkit/scripts/bash/status.sh` from the project root. Use `--json`
for structured data, `--focus HANDLE` for one open change ([resume](resume.md)),
`--checkout-only` to exclude siblings. This checkout wins over siblings, then
the branch named for the change. GitHub mode can query merged PR counts; use
`--local-only` to skip host reads. Only `--resolve-linked` requests linked PR
states in a distributed spec. An unavailable or failed check proves nothing.

For one known GitHub PR, `status.sh --pr https://github.com/OWNER/REPO/pull/42`
returns JSON with `delivery` instead of querying merged counts. Check the URL,
target, head and observation time against the handoff. Compare `checkout_relation`
in the invoking checkout, even with `--focus`. Reconcile a different revision,
dismissal or missing evidence at source. Recheck live gates before integration.

Answer the owner's question first. For a narrow question include only relevant
context and restrictions. For an overview cover:

- **[Direction](spec.md#direction)** first where recorded; follow `direction.source`
  from focused work. Compare the linked sections in this checkout with the last
  first-parent revision that changed the five fields (`basis_commit`, not proof of
  approval). Uncommitted direction, incomplete history, no baseline within 50
  summary revisions or unverifiable links mean `unknown`. A changed input,
  completed proof or expiry calls for reconsideration,
  never automatic reprioritization. Show the pending question with the last choice.
- **Outcome progress** before PR/test totals. Compare the parent checkpoint in
  State with current evidence: original goal and architecture, milestone, latest
  advance, critical path, lane allocation and why the next task matters. Flag
  exhausted time or investment, displaced lanes and repeated work without progress.
  `reassess` concerns the count limit; the tool cannot judge deadlines or evidence.
  Missing stays unknown, malformed stays invalid.
- **True now**: maturity, planned and unenforced items; consult `specs/design.md`
  for UI decisions. **In flight**: locations, steps, ages, attempts, waits,
  unclosed integrations and unmerged branches. Separate specified changes by
  age and open task count.
- **Live**: latest deployment per app/environment (`rev=none` means nothing
  deployed). Separate merged, live and validated. Check the PR for observations;
  deletion of a record proves no runtime result.
- **Holds and waivers**: owner, scope and end condition. Due holds still apply;
  expired waivers do not. Open a referenced quote only if wording matters.
  **Owner queue**: unanswered questions with age, separately from recorded
  answers awaiting incorporation.
- **Longest pole**: what most delays the goal and what it waits on. Challenge
  the helper's age/attempt heuristic against the critical path. Distinguish
  observations from interpretation. A recommendation grants no authority.
