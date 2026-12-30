---
name: product-kit-resume
description: Recover an open Product-Kit change when asked to continue work, resume after a handoff, or explain what can proceed on a particular change. Use only in projects with Product-Kit installed.
metadata:
  prdkit/needs: "bash git python3"
---

# Resume an open change

**Inputs**: request, optional change handle, installed `.prdkit/workflows/protocol.md` and project policy.
**Writes**: none during lookup.
**Result**: the right worktree, what changed since handoff and the next eligible action or blocker.

Follow this checkout's installed protocol first. Use the requested topic directly:
“resume export” → `bash .prdkit/scripts/bash/status.sh --local-only --focus export`.
This resolves the ID and checks restrictions without listing records or querying the host.

**Native skill only:** use this single call instead of also reading the playbook.
Set `skill` to the absolute path of the freshly loaded `SKILL.md`. If the
comparison fails, follow the returned installed playbook instead of this copy.

```bash
if cmp -s "$skill" .prdkit/workflows/resume.md; then
  bash .prdkit/scripts/bash/status.sh --local-only --focus export-csv
else
  cat .prdkit/workflows/resume.md
fi
```

Substitute the supplied ID, slug or code. Reuse that result while inputs are current.
With no handle, use `status.sh --local-only` for
the overview. If ambiguous, show the candidates and resolve the choice before editing.
If lookup fails, report the error; don't open a replacement. For a known PR
already closed on its branch, check `.prdkit/workflows/review.md` for the
closing-head review. Use the full ID thereafter.

**A unique ID can have several checkouts.** Status prefers its local copy, even
on main. Reconcile `matching_checkouts` with the delivery branch and handoff.
Before edits or retries, stop if the active checkout is unclear. In a different
worktree check its installed guidance and rerun focused status there with
`--local-only --checkout-only`; holds and inbox come from the invoking checkout.
Respect restrictions from either copy.

Check `specs/changes/<id>.md`, parent checkpoint, Git state, policy and relevant
spec in the delivery worktree. Run `bash .prdkit/scripts/bash/bounds.sh <id>`
there. Follow evidence links. Reconcile attempts, allocation and dependency
changes before relying on **Next**. With authorized GitHub access and an exact
PR link, optionally refresh [status](status.md) with `--pr URL` instead of
`--local-only`. Treat older summaries as historical. After squash, use the
merge commit and original PR evidence; check remaining tasks even if merged.

For a question, stop with the answer. Verification alone leaves Tasks unchanged,
including the task just verified. For authorized work, continue under
`.prdkit/workflows/change.md` or `.prdkit/workflows/review.md` as appropriate.
Neither lookup nor a handoff grants permission or resets a limit.
