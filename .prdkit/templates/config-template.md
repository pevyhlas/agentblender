# Optional settings

Optional unset values use the defaults. Review publisher policy must be configured explicitly
on the trusted default branch before the online gate can pass.

## Configuration

- context-budget-bytes: 16384
- owner-approval: exact-head
- publisher-approval: exact-head

## Meaning

`context-budget-bytes` bounds each agent context file (`CLAUDE.md`, `AGENTS.md`, ...); doctor
reports a larger file, and 0 disables the check. Optional adoption-gate keys for
`.prdkit/scripts/bash/check-adoption.sh`: `adoption-pin` (the expected kit commit),
`adoption-manifest-sha256` and `adoption-source` (when the kit is not at `.product-kit`); update
them together on every kit bump.

For GitHub PRs only, set `- merge-mode: direct` under `## Configuration`.
Omit it or use `queue` to include merge groups. Upgrade the installation,
render the matching review workflow and re-pin it. Host rules are separate.

Omit `change-code-length` to keep numbered changes. To opt into IDs such as
`export-csv-k4m`, add `- change-code-length: 3` once under `## Configuration`
and commit it to the default branch (`origin/HEAD` in GitHub mode, local `main`
or `master` with `host: none`). Without a mapped default, allocation stays
numbered. Use a single digit from 2 through 6; suggested lengths are 2 for
small projects, 3 for medium and 4 for large. This affects new IDs only.
Use the full ID, since different topics can share a code. Omit `--number` and
avoid a first segment of three or more digits, reserved for legacy changes.
Before opting in, update any title parsers, CI rules and history tools that
expect a leading number to accept both formats and all supported code lengths.

Set `inbox-budget-lines` in `## Configuration` to `0` or a positive integer of at most nine digits,
without leading zeros. Doctor budgets `specs/inbox.md` at 150 reading lines by default, as it does
when the value is empty; 0 disables the budget check. `inbox-item-budget-lines` budgets each open
item the same way, at 30 reading lines by default.

Set `record-max-age-days` or `record-max-merged-prs` in `## Configuration` to opt into
doctor's age or merged-PR advisories for open change records. Set either to a non-negative
integer; each advisory triggers above its limit. Both are off by default and are skipped
for records with open children, an outcome checkpoint, or an unknown merged PR count.

In GitHub mode, `review-integration-branches` optionally lists additional remote-tracking integration branches,
comma-separated (for example `origin/develop, origin/release`). The review check accepts only
`origin/HEAD` and this list, read from its committed config, never a change-local edit, as the
base it reads its policy from; without `origin/HEAD` it fails.

`review-t0-paths` lists the paths a T0 (docs-only) change may touch, comma-separated literal
paths, a trailing `/` naming a directory (for example `docs/, README.md`); no patterns. It is
read from the committed integration policy in either mode. A T0 change passes only when every path it changes,
outside its record and closing metadata, is a regular non-executable file under one of them,
and never `.prdkit/`, another change record or the L0/L1 spec. Unset, T0 covers only the record
and closing metadata; other shared-log edits are not exempt.

The GitHub gate also requires these trusted `## Configuration` entries (merge the real numeric
identities first; these placeholders are not usable policy):

```text
- review-host: github
- review-publishers: bot:<numeric account id>
- review-owner: user:<numeric owner id>
```

`review-publishers` may list comma-separated `bot:` and `user:` numeric ids; `review-owner`
lists personal `user:` ids. Use `gh api users/<login> --jq .id` or
`gh api 'users/<slug>[bot]' --jq .id`. Do not list the shared `github-actions[bot]` identity:
a branch can add workflows using it. The native gate rejects `review-publisher-isolation`.
An ID listed in both keys counts only as owner. The PR author is always ineligible.
Reviewers submit normal reviews under their own accounts.

`owner-approval` is owner-reviewed policy read from the trusted default branch:

- `exact-head` (also the default when absent): require approval on the current head.
- `exact-head-opt-in`: require the current head unless that T3 owner opts in on this PR.
  The owner posts `owner-approval: carry` on its own line in a PR conversation comment
  and leaves it unedited. Editing or deleting it removes that marker; a later
  `CHANGES_REQUESTED` or `DISMISSED` review by that owner ends carry. The marker only
  enables carry of that owner's own approval.
- `per-pr`: allow T3 owner approval to carry on every PR without a marker. Use only for
  pre-production stages; set it back to `exact-head` before production.

Owner carry requires a verified ancestor and the policy-surface check.

`publisher-approval` is also read from the trusted default branch:

- `exact-head` (also the default when absent): require independent publisher and lens
  approvals on the current head, apart from a validated closing commit's parent.
- `diff-carry`: let the latest submitted publisher or lens approval carry from the branch tip
  at submission when a continuous push chain connects it to the current head and both PR
  diffs against the current trusted target are byte-identical. If the range includes a
  merge, only a proven clean base merge directly on the reviewed tip qualifies. A later
  commit requires fresh approval. The gate cannot establish who pushed the update.
  Lenses required by `review-path-policy` still need an approval on the current head.
  Owner approvals and required checks keep their separate rules.

Optionally use `review-lenses` in `## Configuration` to assign accounts to the existing
reviewer identities in trusted `.prdkit/memory/agents.md`. Use each lowercase name
once; makers, unregistered names and ambiguous registrations cannot be mapped. For
example, if `code` and `design` are registered reviewers:

```text
- review-lenses: code=bot:1001, design=bot:1001|user:1004
```

Either account can cover `design`; one approval from `1001` covers both names.
Use separate IDs if separate Apps perform the reviews. You may omit `review-publishers`
with lenses; if present it must list exactly the same set of typed accounts as the
mapping. T3 requires a `design` mapping and a distinct owner approval. Without lenses
the publisher list and tier minimums work as before.

Opt into `review-path-policy` to raise tiers and require named lenses from changed paths
or the effective tier. Upgrade the trusted gate and any registered review launcher first,
then have the owner review activation. The activation change is judged by the previous
trusted policy. Include explicit floors for governance files such as this config and
the project's gate workflows. The `**` row supplies an explicit default for other paths.
For example, with `compatibility` and `design` registered in `agents.md`, add these
single-line assignments under `## Configuration`:

```text
- review-lenses: compatibility=bot:1001, design=user:1004
- review-path-policy: {"paths":[{"glob":"**","min_tier":"T0"},{"glob":".prdkit/memory/config.md","min_tier":"T3"},{"glob":".github/workflows/**","min_tier":"T3"},{"glob":"formats/**","min_tier":"T2","require":["compatibility"]}],"tiers":{"T2":["compatibility"]}}
```

See the [review gate docs](https://github.com/pevyhlas/product-kit/blob/main/docs/ci-gates.md#trusted-path-policy)
for the full contract.

For T3 spec-layer floors, set `- review-layer-floors: on` in `## Configuration`.
Omit it or use `off` to keep existing tiers. Verified decision delivery can still
lower the tier for split parts; see the review gate docs above.

For an optional review onboarding plan and GitHub settings readback, declare the checks
required on every PR in a separate committed `.prdkit/memory/review-onboarding.json`.
See [review onboarding](https://github.com/pevyhlas/product-kit/blob/main/docs/ci-gates.md#review-onboarding);
the installer does not create that file.

Keep one level-two heading named Configuration, and never repeat that heading
name at any level, even in an example. Write policy entries exactly as shown;
the section ends at the next ATX `#` or `##` heading, or the end of the file.
Underlined headings are refused anywhere outside fenced examples and HTML comments.
Leave a blank line before a `---` thematic break. Put comments and fenced examples
after the section, never above or inside it.
