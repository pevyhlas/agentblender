# Spec-fit lens: {CHANGE_ID}

Apply the standard review prompt to `{BASE_SHA}..{HEAD_SHA}`. Does every change serve
approved work, and can you verify every delivery claim?

Use the full `diff.patch` and approved Tasks and Acceptance from the record and any named
parent. Recover earlier versions for deletions and closes. Count new items only with
approval evidence. Report missing approval or inaccessible inputs as gaps.

## Judgment and evidence

- **Scope**: map each hunk to its approved tasks or acceptance items. Cite patch location,
  record and item ID or line. Explain unmapped changes. Count each hunk once, or one unit
  per file change without text hunks. Round mapped units / total to the nearest whole
  percent (empty diff: 100%).
- **Proof**: count all distinct applicable approved acceptance items, including the
  parent's. Report items with test evidence for this head / total. Cite results and gaps. Names,
  claimed passes and prior-head results alone prove nothing. Explain each unsupported task
  or acceptance claim, including deleted tasks counted as delivered.
- **Deviations**: cite approved scope or acceptance against the actual change for each
  distinct deviation. Apply standard severity rules. Require T3 review of every deviation
  and a raised Tier declaration if lower.

## Report header

Keep scaffold stamps. After the blank line following `Model:` (line 1 without a scaffold),
insert actual results:

```text
Lens: spec-fit
Mapped share: 75%
Acceptance evidence: 2/3
Deviations: 1
Unmapped change: diff.patch:42
Unsupported claim: specs/changes/001-example.md:34
```

Repeat the corresponding locator line per unmapped unit or unsupported item; use `none`
for an empty list. Leave a blank line before mapping and evidence. Keep standard Findings
and verdict trailer.
