# Diagnostics

**Inputs**: checkout, installation, spec, tests, agent context and requested scope.
**Writes**: none. Never repair, install or update a baseline during diagnosis.
**Result**: identify the revision and scope, each finding with its location and smallest
repair, and anything unverified. A clean report establishes neither readiness nor approval.

Run `bash .prdkit/scripts/bash/doctor.sh` from the project root. Use its exit status and
reported severity. `--json` separates findings, advisories and information and counts trace
checks by code. `--strict` makes advisories fail too, never information. A failed or partial
read leaves the affected evidence unknown. Inspect the cited source to explain consequences;
don't repeat the helper's checks by hand.

Doctor checks local records and can resolve plans and inbox links in registered worktrees.
For isolated qualification use `--checkout-only --strict`: sibling records and stale
registrations are excluded; integration and history checks still apply.

## When relevant

- **Installation**: distinguish the manifest version from observed spec layout. For drift
  against a selected kit source, use its `scripts/init.sh --check`. For configuration or provenance,
  add `--inventory --json` to doctor. Read findings alongside hashes, project customizations,
  pins and resolved versus projected models and winning rules. Unobserved runtime capabilities,
  active harness and model remain unknown.
- **Policy and inbox**: `template-placeholder` is a best-effort scan of project seeds.
  `unconfirmed-default` needs the owner's Rigor choice ([adoption](init.md)).
  Open questions and age are informational; distinguish blocked tasks and [pending answers](inbox.md).
  `authority_records` gives verified scope and end conditions, not quotes.
  [Reconcile broken references](protocol.md#authority) against original evidence.
- **History**: “Merged without closing” needs the local default ref, tree and blobs;
  “Closed without a log entry” needs full history for complete coverage. Report missing
  objects or unchecked legacy paths. For compaction findings see [compact.md](compact.md).
- **Distributed changes**: with `spec-root`, `multi_repo.closes` reports ride-along
  eligibility on local `origin/HEAD` as information. Offline, terminal state is unchecked.
  Use `--resolve-linked` only for authorized live reads. Incomplete evidence stays unknown
  ([close rules](spec.md#ownership-across-repositories)).
- **Budget CI**: `budget_excess_reading_lines` sums per-file [reading budget](spec.md#budgets)
  excess, separate from agent context bytes. Reader failure is not zero. Compare with
  `--budget-baseline FILE` from the trusted target branch. Any file's growth in excess fails
  even if the total falls. To propose allowances, run `doctor.sh --budget-snapshot` alone
  on a reviewed revision. Check exit status and review each allowance before a separate
  authorized commit, including for reductions.
