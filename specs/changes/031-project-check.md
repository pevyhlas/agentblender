# Change: Check project build requirements and inspect verified still handoffs

**Opened**: 2026-12-31
**Parts**: P1
**Journeys**: J-04, J-06
**Tags**: delivery, setup
**Tier**: T3
**Parent**: none

## Intent

Experimental.6: let an agent compare its installation with project requirements before rendering, then take a checked still into a design project. Consumers currently search binary bytes for a revision and reconstruct the path and pin from multiple files. Owner requested both libraries at .6; .7 review comes before future video work.

## Spec edits

| Level | ID | Edit | Note |
|-------|----|------|------|
| L1 | D-04 | Define project check and handoff | Local package versus connected host |
| L2 | P1.B-01, P1.B-26 | Surface parity and offline evidence | Extend verification result only |

## Bounds

- C-02, C-03, C-05, C-08: holds: .NET host only, existing loopback guard and op telemetry, no new worker or network access.
- C-06, C-07, C-11: holds: verified source claims and paths only; receivers check pixels and own their copies and pins.
- Q-01–04: holds: bounded setup data, no sessions, worker, checkpoint, replay or receipt format edits.
- Others in scope: hold.

## Approach

Base 2206d5b. Use P1 Core for a local CLI `abl project check --request FILE --json` and a `project_check` REST/MCP operation checking the serving host. Inline request object on the wire, strict project-owned JSON v1 {version:1,tool:"abl",package?,revision?,requires?}, at most 16 KiB, unique known fields, short values, exact case-sensitive capability names. Return tool, package, full source revision from Core metadata or explicit unknown, capabilities, worker manifest identity when available, pass and actionable mismatches. Pin mismatches are visible failures (nonzero CLI); no inference of authenticity, clean source, worker health or remote equivalence. Keep plain version strings, enrich version JSON. Independent file checksums and doctor still apply.

Extend delivery verification with a compact handoff only after all existing checks pass: relative payload/descriptor and PNG references, byte digests, dimensions, snapshot identity. No admission, decoded pixels, provenance or replay claim. Preserve recipe selection identities, protocol, frozen bytes and worker. Show how to verify in a separate receiver and use the exact still digest for a detached linked-image candidate. Ship instructions in a Skill and docs; no new dependencies.

## Tasks

- [ ] T001 Check installed and serving build requirements with identical Core semantics; setup tests.
- [ ] T002 Report a handoff for intact generations only; verification tests.
- [ ] T003 Ship .6 and guide the agent through the handoff; installed checks.

## Checks

Exercise matching and stale pins, unknown revision, invalid input, transport parity, valid and modified generations. Preserve CPU reuse, replay and worker bytes. Design first, independent code, architecture, security, license and ergonomics reviews before integration.

## Acceptance

| Item | Proves | Check | Attempts | Result |
|------|--------|-------|----------|--------|
| A1 | R-01, R-11, P1.B-01 | ProjectCheckTests and real CLI/REST/MCP parity, Linux x64 | 2 | PASS |
| A2 | R-08, P1.B-26 | DeliveryVerifyTests and independent AGD receiver tamper control | 1 | PASS |
| A3 | Q-02, R-11 | Installed 8055f48, six Skills, Blender 5.2.1 CPU, one of two drafts reused, verified 128px handoff | 1 | PASS |

## State

**Step**: review
**Waiting on**: exact-head independent review and required CI
**Next**: PR #34. Independent design passed at 05bd630. Test discovery count corrected; full rerun passed including doctor. No release or live rollout. No holds found.
