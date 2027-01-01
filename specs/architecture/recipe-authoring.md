# Named recipe studies

Under D-04, the CLI checks the local build and the daemon checks its own
build with the same P1 evaluator. Store requirements beside the project,
separately from recipe selection. Verified handoff information derives from
the preserved generation, independent of the current installation.

## Portable compositions

`library.assemblies` names one-level maps of local objects. `scene.instances`
places them by translation. The host validates even unused definitions in the
merged material and geometry environment. Local placement chains cannot leave
the assembly. Edits to `instance.part` replace local fields before translation.

R-14: `library` v1 is project data. The CLI attaches a local file as inline
request data before transport. P1 validates the union of named tables, rejects
shadowing and resolves studios and effective edits before reporting library
impact. Normalized authoring inputs bind selection, including unused definitions
and excluding `reuse`, `dryRun`, `select` and `expected`. P4 sees
resolved inputs only; a material change can invalidate selection while leaving
an unrelated local CPU draft reusable. See the [worked example](../../docs/agent-guide.md#shared-appearance-library).

Owner, 31 December 2026: “p0 will be executed outside of here, lets continue with P1, P2 and P3 - lets do all of those and then do another release”.
P1 resolves named geometry, finishes, groups and relative placements, then applies
bounded variant edits. The P3 fragment receives data only through the existing parameter
channel. The exact fragment and resolved row freeze together. Invalid or cyclic references
fail before a session opens. P4 may reuse only local CPU previews of the embedded
composition with matching producer, settings and effective inputs, under a fixed memory
cap. Timings distinguish reuse from rendering. GPU, arbitrary scripts, replay and delivery
always execute. See the [replacement test](#replacement-test) for the producer boundary.

R-14, change 027-recipe-authoring. Save the keyed study and choice beside the
producer sources in the project (IN-9ae6131b86b3 r1, project). Consumer references
pin only the delivered artwork. Existing bundles and deliveries stay independent.
Adopt MCP SDK 2.x; earlier revisions are available only as built into the SDK.
No custom fallback or separate support obligation. Source: owner, conversation
2026-12-30, accepting the two product recommendations:

> yeah all of that makes sense, lets go with that - we should have language, compiler, and then engine parts, keep what we have already built and expand with tranlation to it, adopt the mcp2.0 and new language things. We don't want to support mcp1.0 if not by default.

The installed request is available via `abl recipe guide --json`. The existing
`scene_exec` still takes a script.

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
  "version": 1,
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

`shield` is the project key for a fixed geometric relief tile. Changing the key
does not change the motif. `inventory` sets the default icon view, soft lighting
and rounded relief. Validate every row and total render budget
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

For contextual review the host can project the effective study into a
producer-neutral matrix of subjects, pixel sizes, themes and states. Stable
keys identify the rows across reordering. The project keeps the returned
revision and choice together. The receiver checks the supplied PNGs. No
study, draft copy or measurement substitutes for verified still delivery.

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
requests, `server/discover`, default negotiation, interleaved clients, Host/Origin
guards and bounded responses. Load only shipped skill files on demand through
the optional Skills extension. No consumer writes or authority from skill text.
Keep deployment, worker protocol, remote routing and the desktop launcher out
of the SDK change. See [SDK evidence](../observed.md).

## Camera shots

A scene study may name a shot: a table of named orthographic poses
(position and scale), start and end keys, count and integral fps. One
template variant supplies edits and default lighting. The last lighting key
at or before the absolute frame overrides that preset, including keys before
the current window. The shot alone controls the camera. Aim at the scene reference point
and constrain cameras to the front half-space to avoid pole flips.
The portable shot is reusable across scenes. Sample both endpoints and
interior poses at exact i/fps times. Apply the curve independently between
successive keys and preserve their exact values. For tracks longer than a
[host batch](../parts/p1-host.md#installed-studies), require an explicit
window. A window may also isolate a shorter take. Preserve batch and
aggregate render caps. Report absolute pose times and stable
frame targets in order, with sheet positions local to the window.
The host binds numeric samples as data to fixed embedded recipe source
and freezes that exact source and parameters. Include the shot in selection
identity. Ordinary studies retain their existing source and revision.
Draft reuse must distinguish actual source and effective camera parameters.
Project ordered PNG pins only from complete review copies. Verification
and delivery stay per selected frame; projects own timing and assembly.
Windowed review carries track length, start, count and a digest. Bind the
study identity, schema, recipe source and name, original variant template,
scene, library, style, effective render settings and complete shot. Exclude
only the window and operational flags (review, reuse, dry run, selection
and expected revision). Preserve dictionary order. Only merge matching
tracks at equal fps with consistent overlapping pins. The study revision
still binds the window. Draft sequences use the full length and sparse
absolute keys, with relative copy paths numbered by absolute frame; gaps
stay visible. A plan or
selection never claims a completed sequence. Absent extensions leave old
study revisions untouched.

## Animated scenes

Optional shot tracks are reusable project data alongside the camera.
Bind exact expanded part keys after library, assembly and template edits.
Sample local translation and Euler degrees on the shot curve; apply positive
size multipliers to resolved geometry. Step visibility, named finishes and
studio light presets at absolute keys. Hidden parents still place children.
Reject ambiguous edits, invalid or unordered keys and references even outside
the requested window. Apply [host study limits](../parts/p1-host.md#installed-studies)
to objects, tracks, request, duration and batch. Resolve to ordinary numeric
composition parameters, omitting hidden geometry. Preserve old identities
when absent. Bind all keys in track and window identities, and actual
resolved inputs in draft reuse and frozen replay.

An explicit sequence request with the expected window revision can deliver
every row through ordinary selected generation export and verification.
Require an output parent, no single selection and a bounded camera window.
Exclude the delivery flag from identity. Retain each generation including
replay data. Return relative paths, hashes, rate, track identity and absolute
frame keys only after all verify. On failure report progress and retain
completed generations without a success manifest. No automatic retry.
Projects still verify coverage, decode and adopt independently.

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
