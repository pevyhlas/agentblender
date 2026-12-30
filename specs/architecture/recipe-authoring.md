# Named recipe studies — proposal

Design for [027](../changes/027-recipe-authoring.md), pending T3 review.
The example is a proposed request. The current tool still takes a script.

## Ownership

Keep the recipe catalog and checked parameter binding in P1 Host. P3 owns the
trusted Blender implementations. P4 freezes the executable source and inputs for
replay. Existing parts already own the complete path; a new language service
would add a dependency to installation and replay. Retain `scene_exec` for custom
work. The AGD semantic compiler runs only in AGD.

```mermaid
flowchart LR
  A[Agent or CLI] --> H[P1 resolve and validate study]
  H --> W[P3 execute packaged recipe]
  H --> S[P4 freeze and batch]
  S --> W
  W --> C[One labelled sheet]
  C --> A
  A -->|chosen key| D[P1 verified still delivery]
```

## Example round trip

```json
{
  "study": "shield",
  "recipe": "relief",
  "style": "inventory",
  "variants": [
    {"key":"warm","material":"brass"},
    {"key":"cool","material":"slate"},
    {"key":"matte","material":"clay"}
  ],
  "render": {"engine":"cycles_cpu","seed":7,"samples":8,"res":256}
}
```

`inventory` is an illustrative, versioned preset for icon view, soft lighting,
rounded relief and allowed finishes. Validate every row and total render budget
before allocating a session. Never silently drop `materal`. Return a precise row,
field and allowed spelling. Separate render controls from recipe parameters.
Show the effective settings and planned count in a dry run. One study operation
executes the fixed steps in an isolated fresh session; clear-scene recipes never
operate on a caller's existing scene. Clean up only the session the operation owns.

Expose one labelled sheet and a bounded structured index keyed by `shield.warm`,
`shield.cool`, `shield.matte`. Resolve case-sensitive, unique keys within the
specified study snapshot, using `[A-Za-z_][A-Za-z0-9_-]*` segments and literal
dots as separators. Keep labels and Blender object names such as `Cube.001`
opaque. Never use a display label, row ordinal, filename or transport session
as identity. No formula evaluation, implicit globals or fuzzy writes.

The agent chooses `shield.cool` by sight. Bind the choice to the study digest,
effective inputs and recipe version. Editing the study makes an old selection
stale. Reordering rows never selects a different design by position. Resolve the
choice before the existing single-still export. Report explicit final-render
overrides. Re-run offline delivery verification; no automatic adoption by AGD.

## Theme evidence and replay

Check requested and effective material, lighting, camera and profile against the
chosen style. Show exceptions and missing evidence separately. A passing preset
check says nothing about subjective visual fit. A changed light can alter pixels
without changing the material. The agent judges the sheet; AGD owns 2D role
checks and measured comparisons. Preserve the existing payload inventory exactly.

Package reviewed fragments from `worker/recipes` with their input definitions.
Host-side .NET binds data and selects fixed source; no host Python, project code
discovery or interpolation into executable source. Frozen operations must contain
the exact replay source and resolved parameters. Reopening on a clean store after
a package update cannot substitute a newer recipe. Keep the existing two-file
bundle and replay digest bound. Keep study inputs and keyed selections in the
project when needed across machines. No required shared mutable catalog.
On interruption report completed rows, the failure and last usable checkpoint.
Do not silently re-run a costly batch or mark an incomplete sheet successful.

## Skills and MCP

Serve packaged skills for choosing a recipe, judging a study and handing off one
still. Keep examples and field descriptions tied to the same catalog as the CLI.
The skill explains artistic decisions and when to stop. Operations handle parameter
checks, isolation, checkpointing, batch enumeration, reporting and verification.
Support the same operations without skills through MCP, REST and CLI. Keep
telemetry opt-in and free of artwork, keys, paths and scripts.

Use the C# SDK v2 line with Streamable HTTP on loopback. Keep the application
session and checkpoint explicit even on stateless protocol requests. Test direct
requests, `server/discover`, old initialization, interleaved clients, Host/Origin
guards and bounded responses. Load only shipped skill files on demand through
the optional Skills extension. No consumer writes or authority from skill text.
Keep deployment, worker protocol, remote routing and the desktop launcher out
of the SDK change. See [SDK evidence](../observed.md).

## Replacement test

Treat Blender and this tool as replaceable at the delivery boundary. Consumers
name `icons.shield` and pin a selected payload, never `shield.cool`, a session
or a `.blend`. The project maps the asset to the chosen bytes. Only producer
sources and receipts know the recipe, render engine and replay mechanism.
Keep existing deliveries usable offline. A different producer can deliver a
new reviewed still against the same receiver contract. Its own provenance,
rights and reproducibility must be inspected independently.

If a new backend is trialled, compare time to an accepted edit, agent input,
manual corrections, repeatability, visual consistency and setup on the same
brief. Do not promise conversion of frozen Blender trajectories. Revisit P3 and
the host boundary after that comparison. If the entire tool is replaced, the
portable project selections and retained payloads remain useful without it.
No backend switch, new daemon or universal 3D language is proposed here.
