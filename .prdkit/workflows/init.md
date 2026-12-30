# Adoption

**Inputs**: installed kit, repository evidence and owner direction.
**Writes**: `.prdkit/memory/constitution.md` and first `specs/` files.
**Result**: a working policy and current spec for owner review. Report what was created,
what was inferred and which decisions remain in [the inbox](inbox.md).

Run `bash .prdkit/scripts/bash/doctor.sh` before editing. Stop on unsupported formats or
an incomplete install. Follow `.prdkit/.manifest` (`host` defaults to `github`). Offline
setup uses local kit source with `scripts/init.sh --host none`; route changes to an existing
installation through [configuration](configure.md).

Infer stack, commands and present behavior from code, tests and docs. Mark inferred intent
`hypothesis`; take conflicts to the inbox with both sources. Fill the seeded constitution
without expanding authority. Ask with a recommendation only for unresolved
purpose, constraints, authority and review choices. Remove `[prdkit:unconfirmed]` only when
the owner chooses `light` or `full`.

Use [Layout](spec.md#layout) and project templates in `.prdkit/templates/`:

- If the project already has a spec, continue it in place. Keep its IDs, decisions,
  sources and open questions. Resolve any layout conflict before creating another form.
- No `spec-root`: `specs/SPEC.md` for small products, otherwise `specs/product.md` and
  `specs/architecture.md`.
- `spec-root: self`: use the split summaries.
- `spec-root: owner/repo`: keep local policy, change records, numbering and history.
  Create only [root-allocated parts](spec.md#ownership-across-repositories), never root
  summaries, topics or `specs/SPEC.md`.

With either core form, add `specs/design.md` from `design-template.md` only by opt-in.
Review the diff and doctor findings. Before the first change worktree, commit the installation,
policy and spec if authorized (local integration branch for `host: none`); otherwise hand off.
