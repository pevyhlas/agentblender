# <Project> constitution

- **Name**: <project>
- **Intent owner**: <human who owns outcomes and consequential choices>
- **Rigor**: light [prdkit:unconfirmed]

When the owner chooses `light` or `full`, set that value and remove the bracketed marker.
`Rigor: full` makes medium review findings block and requires independent review of every
substantive change. `light` follows the tiers in `.prdkit/workflows/protocol.md`. To require
independent review of every substantive change while keeping medium findings advisory, use
`light` and state the extra review under **Review and checks**. The review check reads Rigor
from the trusted integration branch, so a change to it applies after it merges.

Keep authority, review tiers, concerns and rigor here. Update a rule in place rather than
adding an amendment history. For binding detail, declare paths with SHA-256 pins
under `## Binding policies` as described in `.prdkit/workflows/configure.md`.
Ordinary links to procedures do not make them binding. The advisory
budget is 150 reading lines; each 100 characters of a long line count as another line.

## Action policy

<Commit, branch push, PR, merge, release, deploy and spending, each stated separately, with who
may grant each. Standing owner policy is authority; missing authority is not permission. A limit
that must hold, such as a spending ceiling, is a C- in specs/product/constraints.md; link it here.>

## Commands

```text
<Actual build, test and verification commands and their working directories>
```

## Review and checks

<Extra review for named risks (security, data migration, payments), checks required before
merge, live checks per environment, and how an exception is asked for.>

## Principles

<A few testable rules. One that acts as a constraint gives its why, scope, source and revisit
when.>
