# Change: Upgrade the vendored Product-Kit to 3.14.1

**Opened**: 2026-12-30

**Parts**: none

**Journeys**: none

**Tags**: tooling

**Tier**: T2

**Parent**: none

## Intent

Use the latest published Product-Kit for development and CI. Preserve local
authority, open change records, numbered IDs and the worker contract.

## Spec edits

| Level | ID | Edit | Note |
|-------|----|------|------|
| L1 | Operations | Refresh copy-mode source | No runtime change |

## Bounds

- C-01: retain the Product-Kit and Spec Kit MIT notices.
- C-09: keep the existing hosted CI and read-only workflow.

## Approach

Install the published v3.14.1 tag in copy mode over 3.1.5. Keep the existing
harnesses and tier map. Update the manifest digest, source attribution and
operator references. No new review identities or authority.

## Tasks

## Checks

Compare the installer report, license texts, adoption contract, generated
reviewer projections and open change inventory with the original checkout.

## Acceptance

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | C-01 | Both upstream MIT texts match; installer reports current | 1 | PASS |
| A2 | C-09 | Adoption gate and render-agents.sh --check | 1 | PASS |

## State

**Step**: verification
**Waiting on**: GitHub write access and published independent review
**Next**: Run required CI and obtain review on the branch after the art change.
