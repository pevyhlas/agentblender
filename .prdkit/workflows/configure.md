# Configuration

**Inputs**: owner request, current policy, installation and open changes.
**Writes**: authorized `.prdkit/memory/` edits, agent definitions and projections or installer upgrades.
**Result**: report what changed, when it takes effect, affected work and remaining findings.

Explain material effects on open changes (`bash .prdkit/scripts/bash/status.sh --json`)
before editing. Configuration cannot authorize itself. Run `bash .prdkit/scripts/bash/doctor.sh`
afterward.

In `.prdkit/memory/`, edit `constitution.md` for policy, `agents.md` for capabilities
assigned to agents or humans, `config.md` for optional settings. For `.prdkit/agents/`
use `.prdkit/templates/agent-definition-template.md` and name tiers, never models.
Generate projections with `bash .prdkit/scripts/bash/render-agents.sh`, then verify with
`--check`; never edit generated fields by hand.

## Binding policies

For detailed binding rules, keep the intent owner, Rigor and action authority
in the constitution. Add one `## Binding policies` section with 1–16 plain rows
like `- docs/review.md sha256:HASH`. Replace HASH with the 64 lowercase hex
digits from `sha256sum < docs/review.md` or `shasum -a 256 < docs/review.md`.
Use regular, LF-terminated Markdown files in this repository. Use plain paths
from the root (letters, digits, underscores, internal dots and hyphens; no links,
spaces or traversal). `.prdkit/memory/policies/` is also allowed.

Review additions, edits, renames and removals as constitution edits. Change the
pin and document together only after reconciling the rule with owner direction.
Remove the section to return to inline policy. Do not follow nested declarations.
Verify with `bash .prdkit/scripts/bash/check-adoption.sh --binding-policies`.

## Installation changes

Use the selected kit's `scripts/init.sh` from the project root. Preview host switches with
`init.sh --check --host <mode>` (`none` or `github`); `review-host:` only sets GitHub
gate policy. For a missing renderer or template, propose `--with agent-tiers` to the owner
and preview with `--check`.

Review drift first. Only with authorization, run `init.sh --upgrade` with the same options
from a clean, committed checkout. Preserve customizations; never force past conflicts.
If interrupted, retain `.prdkit/.install-state` and follow same-source recovery instructions.

## Change IDs

Show current naming and proposed `change-code-length` at setup: unset for numbered IDs;
for independent clones suggest 2/3/4 for small/medium/large projects. Use the full ID;
codes can collide. Upgrade all readers first, including receiving repositories, pinned
launchers and title and history parsers.

Follow `.prdkit/templates/config-template.md`: one `- change-code-length: 3` (2–6) under
`## Configuration` in `.prdkit/memory/config.md`. Only committed default-branch policy
affects new IDs (`origin/HEAD` locally for GitHub; local `main` or `master` for `host: none`).
Without a mapped default, allocation stays numbered.
