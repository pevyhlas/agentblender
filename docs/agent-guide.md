# Agent guide

## Find the operation

Run `abl recipe guide` offline. Read one topic with `abl recipe guide library`,
`assembly` (reusable parts), `study` (relief), `select` (compare and freeze) or `deliver` (handoff).
`abl recipe guide --json` returns complete requests and supported material inputs.
For an existing project, find the stored study and shared library before creating
objects. Keep their exact spelling. Use `--json` and read fields by name.

## Check a project

Use the project's existing requirements. To start a new one:

```sh
abl recipe guide --json | jq .project > scene.requirements.json
abl project check --request scene.requirements.json --json
```

The v1 example requests `recipe.study`, `scene.assemblies` and `delivery.handoff`.
Add `package` (for example `1.0.0-experimental.7`) and `revision` (40 lowercase
hex digits) from independently approved pins. Commit this small file with the
study. Only `version:1` and `tool:"abl"` are mandatory. Use UTF-8 JSON up to
16 KiB, unique fields, and at most 32 distinct `requires` names. Package and
capability names have 1–80 ASCII letters, digits, dots, underscores or hyphens.

CLI checks the local installation without contacting a daemon. Exit 0 means
match, 1 means mismatch, 2 means invalid or unreadable request. With `--json`,
exit 2 writes `kind`, `message` and `hint` to stderr. For REST or MCP, pass the
same object inline as `request` to `project_check` to check the **serving**
build. Read `pass` and `problems` on each host. A mismatch is a completed
assessment. The `revision` comes from Core build metadata; `unknown` never
matches a pin. `abl --version --json` also lists the package version as
`version`, the revision and the capabilities. A missing or unreadable
worker manifest yields a null digest. Check bundle hashes separately, keep a
clean source checkout for source builds and run `abl doctor` for worker health.

After selection run `abl delivery verify GENERATION --json`. A passing result
includes `handoff`. Resolve its `descriptor` and `file` from that generation.
Retain the original generation, descriptor digest, PNG `sha256` and
`recipeSnapshotSha256`. A receiver must independently verify the descriptor
and decode the pixels. For example, with AgentGraphicDesign experimental.6:

```sh
abl delivery verify "$generation" --json > checked.json &&
pin=$(jq -er 'select(.pass) | .handoff.sha256' checked.json) &&
agd assets verify "$generation/payload/artifact.json" -f json &&
agd design link "$generation/payload/still.png" --target icons.signal --expected "$pin" -o candidate
```

Stop on any failure. Inspect `candidate` before adopting a pin. The handoff
establishes internal consistency only. Rights, source replay, visual approval
and receiver admission remain independent.

## Animated scenes

Check `study.animation` and `delivery.sequence` in `abl --version --json`.
Start with the complete camera example below. Add these fields inside `shot`:

```json
{
  "window":{"start":0,"count":5},
  "tracks":{"tower":[
    {"frame":0,"scale":[1,1,0.5]},
    {"frame":4,"rotation":[0,0,90],"at":[0.3,0,0.2],"material":"teal"}]},
  "lights":[{"frame":2,"lighting":"raking"}]
}
```

Save and reuse the shot with any scene that supplies its exact object and
material keys. Assemblies use `instance.part`. Remove variant edits for
tracked parts. Each object has 1–18 increasing keys starting at zero.
Keys specify complete poses: omitted local `at`, XYZ Euler `rotation` in
degrees and `material` use the scene defaults. `scale` defaults to [1,1,1]
and `visible` to true. Use the same position and angle limits as for
compositions. Multipliers and resulting sizes must each be 0.001–10.
Position, angles and size interpolate on the camera curve, then hold after
the last key. Hidden parents continue to place children. Visibility and
materials switch at keys. Lighting starts at the variant preset and switches
at 1–18 increasing `lights` keys (`soft`, `broad` or `raking`).

Review the draft with `review:true` and an explicit window. Save its revision.
To deliver every frame in that window, add `deliverSequence:true` and
`expected` with the saved revision. Omit `select`. Run
`abl recipe study --request deliver.json --out generations --json` or
send the same request and `out` to `recipe_study`. This runs a fresh
selection, freeze, export and verification for each frame. Keep the entire
output directory. Require `review.kind` equal to `verifiedWindow`.
`review.sequence.frames` maps absolute numbers to PNG pins relative to
`out`. Combine only matching tracks at equal rates with consistent overlap
and full coverage. Verify each generation again and decode independently.
On interruption inspect completed generation names in the error hint.
Review a smaller remaining window before retrying with its new revision.

## Camera shots

In experimental.14, take `shot` from `abl recipe guide --json` and save
that complete example as `move.json`. Check `abl recipe study --request
move.json --dry-run --json`. The same request works with `recipe_study`
and the `abl-shot` Skill. Look for `study.shot` and `study.track`.

Use one scene variant with a key of at most 44 characters, optional edits
and one lighting preset. Omit `studio` and `view`. The shot names `from`
and `to` in `poses` (1–32 case-sensitive keys). Each pose gives `at`
in scene units (three numbers in −10..10, y at most −0.25) and orthographic
`scale` (0.1..20). Aim stays at (0,0,0.2). Set `count` to 2–96 and `fps`
to an integer 1–60 dividing 48000. Each sample starts at `frame / fps`
seconds, includes one frame of exposure and keeps the seed and default lighting unless keyed.
Position and scale interpolate between exact endpoints with `linear`
(default), `smoothstep`, quadratic `easeIn` or quadratic `easeOut`. Apply
the curve independently between consecutive keys. Inspect `index[].camera` and check
the framing on the sheet. The scene remains static as the camera moves.

Reuse a shot across scene studies by copying the full `shot` object.
For example, replace the example's `shot` with this 30-frame track:

```json
{"poses":{"a":{"at":[-3,-4,3],"scale":3.4},"b":{"at":[2,-4,2],"scale":2.5}},
 "from":"a","via":[{"frame":16,"pose":"b"}],"to":"a","curve":"easeOut",
 "fps":30,"count":30,"window":{"start":0,"count":12}}
```

`via` accepts up to 16 strictly increasing interior frame numbers. For
more than 12 frames supply a window. Request `(start,count)` of `(0,12)`,
`(12,12)`, then `(24,6)` for this example. Each batch still allows at most
67,108,864 pixel samples. Use smaller windows for expensive frames. The
sheet uses local cells; target suffixes, sample times and review copy names
stay absolute. For example `watch.reveal_f24` is first on the last sheet.

With `review:true`, compare `review.track.sha256`, `review.track.length`
and `review.fps` before combining windows. Keep input order stable: the
digest binds the whole track, study, scene, library, variant, recipe and
render settings in serializer order. Operational flags and the window
are excluded. The digest identifies a plan; verify every file separately.
Merge sparse `review.sequence.frames` maps by absolute number. Reject
conflicting overlap hashes or missing numbers. To recheck a single draft,
use `{"start":24,"count":1}`. Keep the corresponding window's `revision`
for selection even when an overlapping window contains the same pose.

Remove `--dry-run` to render. With `review:true`, a complete batch gives
`review.sequence` with `key`, `length` and zero-based `frames` (file and
SHA-256). Copy the `review/` folder beside the project timeline. Use this
object as a **draft** shot at `review.fps`. For production select each
target such as `watch.reveal_f02` with the returned `expected` revision
and `--out`. Require a passing verification, keep each complete generation
and replace draft pins with verified generation-relative files under the
timeline root. Confirm decoded pixels separately. Edits to timing or a
pose require a new selection. Only local CPU drafts can reuse matching
samples; deliveries and replay always run fresh.

## Review a study

For `study.review` builds, run `abl recipe guide review` or read `abl-review`.
Set `review:true` inside a study on CLI, REST or MCP. Use the same key
spelling across runs. Reordering rows preserves the comparison keys but
invalidates an earlier choice. Enabling review leaves the revision unchanged.

```sh
abl recipe guide --json | jq '.assembly + {review:true}' > study.json
abl recipe study --request study.json --dry-run --json
abl recipe study --request study.json --json > result.json
jq '.review' result.json
```

`review` v1 records the study revision, selection if requested and a
`subjects` map. Each study has one size (`p128` for 128 × 128 px), one
theme (`inventory`) and the variant keys as states. `captures` maps each
`study.size.theme.state` to `{file,sha256}`. For example, look up
`signal.p128.inventory.amber` by name even if it moves to another sheet cell.

| Kind | Evidence and base directory |
|---|---|
| `plan` | Dry run. No images or session. |
| `drafts` | Complete comparison. Resolve `review/vNN.png` from the directory of `batch.contactSheet`. `originalSha256` maps the same keys to original draft hashes. |
| `frozen` | Selected trajectory without `out`. No image evidence. |
| `delivery` | Only the selected state. Resolve the file from the verified generation root. Keep the matching `recipeSnapshotSha256` and the complete generation. |

Preserve the two draft `review/` directories under separate project roots.
For a compatible matrix viewer use the expected `subjects` and map the two
`captures` objects to `reference` and `actual`. Comparing a chosen draft to
a final still requires the selected subject and its single key on both sides.
Compare under the same viewing conditions. The project decides whether a
change was intended. Keep the original result and pin separately.

The host reads up to 4 MiB per draft for up to twelve variants from the
fixed RGBA8 sRGB studies. It drops ancillary metadata and writes canonical
sRGB with unchanged compressed samples to a new directory. No extra render.
On failure inspect progress and original drafts before retrying. Pins cover
encoded bytes; the receiver must decode and check the pixels independently.
Drafts carry no delivery or visual approval. Consumers pin only verified
deliveries. No review fields or copies are produced by default.

## Reusable assemblies

On a host with `abl-assembly`, try the packaged request:

```sh
abl recipe guide --json | jq -c '.assembly' > signal.json
abl recipe study --request signal.json --dry-run --json > plan.json
jq '.impact["assemblies.beacon.objects.lamp.at"]' plan.json
abl recipe study --request signal.json --json > comparison.json
```

Only row 1 uses the default lamp offset. Row 0 sets `top.lamp` locally.
Add another instance with its own `at` and both rows use the default through
that copy. Inspect `index` for target names. `impact` reports references;
`batch.variants[].reused` reports actual CPU draft hits. Compare again after
editing even an unused definition. Select with the new revision.

Use the same library file across studies with `--library` as below, or inline
it in `request` for MCP. Each assembly has `objects` only. References to
geometry and materials use the merged tables. Use `relativeTo` within one
assembly, never groups or nested instances. Instance translation applies once
to the whole chain. `at` and `rotation` edits replace local vectors. Keep
each `instance.part` within 48 characters including the dot, each placement
and resolved coordinate within ±10, and both the total definition count in
parts and expanded scene count at or below 32. Split larger studies.

## Shared appearance library

On a build with `abl-library`, use a fresh working directory and an isolated,
manually started Linux CPU host (see setup below). These first three commands
also work offline:

```sh
abl recipe guide --json > guide.json
jq -c '.library.library' guide.json > finishes.json
jq -c '.library | del(.library)' guide.json > marker.json
abl recipe study --request marker.json --library finishes.json --dry-run --json > plan.json
jq -e '[.index[.impact["materials.jade"][]].target] == ["marker.green"]' plan.json
abl recipe study --request marker.json --library finishes.json --json > comparison.json
jq '.batch.contactSheet, .index, .impact' comparison.json
```

`impact` lists zero-based positions in `index` for each library key.
Inspect the sheet. For example, if the amber silhouette and light direction fit:

```sh
jq -c --slurpfile r comparison.json '. + {select:"marker.amber",expected:$r[0].revision}' marker.json > chosen.json
abl recipe study --request chosen.json --library finishes.json --out deliveries --json > result.json
jq -e '.verification.pass' result.json
```

For MCP or REST send `.library` from `guide.json` as **request**, including its
inner `library` object. Set `request.dryRun` to true for planning. No daemon
paths. A second study can use the same file with different object names.

| If you see | Check or change |
|---|---|
| Empty impact list | The entry is unused after variant edits. Check spelling and `index[].settings.edits`. |
| Conflict | Remove the local definition or rename it and update references. Keep both `scene.geometry` and `scene.materials`; `{}` is valid when the library supplies entries. |
| Unknown studio | Use a key from `studios` instead of specifying `view` or `lighting` alongside it. |
| Unsupported finish | Use `color` (three linear RGB numbers), `metallic` and `roughness` in 0..1. Texture maps and shader graphs require another workflow. |
| Stale choice | Re-run the unselected study with the same library flag. Review before selecting again. |

Version 1 accepts any nonempty subset of `materials`, `geometry`, `studios`.
Each present table has 1–32 entries; geometry and materials count together
with their corresponding local table toward 32 each. Each studio pairs one
view with one lighting preset. The combined request has the limits below.
Keep the original project files for edits and the verified generation for replay.

How an agent should use AgentBlender (AB), and when AgentGraphicDesign (AGD, `agd`) is the
right tool instead. The MCP server sends a short form of this guide as its `instructions` on
initialize; this page and the README say the same thing at more length.

## AB or AGD?

The boundary is decision D-09: 3D modelling, scenes and rendering belong to AB; 2D authoring,
linting and export belong to AGD. AB feeds AGD with rendered stills and never grows 2D
authoring features.

| The task is about… | Use |
|---|---|
| 3D product or hero renders | AB |
| Lighting and material studies | AB |
| Camera and angle exploration | AB |
| Parametric variant sweeps judged on one contact sheet | AB (`batch_run`) |
| A finished still that a 2D asset will be built around | AB (`delivery_export`), then AGD |
| Vector logos and marks, wordmarks, text outlines | AGD |
| Pixel art | AGD |
| Icon and platform kits (ICO, ICNS, web) | AGD |
| Laying out, recolouring or exporting a 2D design | AGD |

Ask whether form, light, material or camera matter. If they do, start in AB. If the result is
flat (a mark, lettering, a pixel sprite, an icon kit), use AGD and do not open a Blender
session for it. Anything ambiguous is settled against D-09 before work starts; AB does not
offer a 2D fallback.

The camera study renders sampled stills. The project owns their assembly
and playback. One delivery is one still.

## What the server tells an agent

The `instructions` sent on MCP initialize (kept to 250 words or fewer):

> AgentBlender renders 3D scenes in warm headless Blender sessions. Reach for it when form,
> light, material or camera matter: 3D product/hero renders, lighting and material studies,
> camera/angle exploration, and parametric variant sweeps: freeze a trajectory, then
> `batch_run` a params table and judge one contact sheet. Start with `session_open`, iterate
> with `scene_exec` + 512 px `scene_preview`, read state as deltas, checkpoint before
> branching. Deliver finished stills with `delivery_export` (one still per generation) and
> hand them to AgentGraphicDesign as raster input. Do NOT use AgentBlender for flat 2D work:
> vector logos/marks, wordmarks and text outlines, pixel art, icon and platform kits
> (ICO/ICNS/web) belong to AgentGraphicDesign (`agd`). Final renders go to disk, never into
> context. The first Metal render (`cycles_gpu` on a Mac) compiles kernels (~1 min; do not
> cancel it); `abl doctor --check gpu.render` primes the cache. Run `daemon_status` if
> something looks misconfigured.

## Connecting

The daemon serves MCP over HTTP at `http://127.0.0.1:7811/mcp` (or the configured
`daemon.port`). On a new machine, once `abl` is installed (the .NET tool `agentblender`; see
the README "Run it"; `abl --version --json` says which version and worker it carries):

```bash
abl setup                         # discover Blender, check paths, write the config file
abl doctor                        # check this host; every failure names its remedy
abl daemon start                  # returns once a worker is warm
abl mcp config --client claude    # or --client opencode; prints the entry, writes nothing
```

For experimental.2 use manual startup. `abl daemon start` can delegate to a matching
installed service. In that case use `abl daemon run` in another terminal on a stopped,
isolated host. Leave existing services untouched.

`abl mcp config` prints the client entry for the effective port, and for Claude Code the
matching `claude mcp add --transport http agentblender <url>` command. AB does not write
client configuration files itself.

Every MCP tool also exists as a REST route (`POST /api/ops/<op>`) and an `abl` verb, with the
same arguments and results.

## Named compositions

From an isolated installation, run `abl doctor --quick --json` and check `worker.files`
and Blender discovery. For the live sample, use your own daemon and a fresh output directory.

```sh
abl recipe guide --json | jq '.scene + {reuse:true}' > beacon.json
abl recipe study --request beacon.json --dry-run --json
abl recipe study --request beacon.json --json > sheet.json
jq '.batch.contactSheet, .batch.variants' sheet.json
```

Inspect the sheet. To choose amber, preserve the exact request and revision:

```sh
jq --arg expected "$(jq -r .revision sheet.json)" '. + {expected:$expected,select:"beacon.amber"}' beacon.json > choice.json
abl recipe study --request choice.json --out delivered --json
```

MCP and REST use `recipe_study` with the same `request` object and optional sibling `out`.
`scene` is a data description: 1–32 reusable `geometry` entries (`box`, `sphere`, `cylinder`,
`cone`, full XYZ `size` in 0.001–10 scene units), 1–32 `materials` (linear RGB `color`,
`metallic`, `roughness` in 0–1) and 1–32 `objects`. Supply a translation `at`, optional
XYZ Euler `rotation` in degrees (±360), and one optional `group` translation or `relativeTo`
object. Offsets add in world axes; rotation stays local. Both authored and resolved
coordinates must be within ±10. Object keys are unique and case sensitive.

On each variant choose `view` and `lighting` as below. `edits` replace the material,
position or rotation of a named `target` before placement. A moved parent moves its
dependents. The inventory studio is fixed; check clipping and orientation visually.
Lower `render.res` and `samples` for drafts. Any study edit invalidates the choice.
An opt-in `reuse:true` keeps up to 16 local CPU previews of at most 2 MiB each per
daemon. Hits still execute the scene and rebuild the sheet; the row reports `reused:true`
and a null duration. Compare decoded pixels; Blender can vary PNG metadata. Disable
reuse for a cold render. GPU and desktop rendering, replay and delivery bypass this cache.
The portable consumer boundary remains the [verified still payload](still-delivery.md).

## Named relief studies

With the daemon running, use this loop for a fixed relief tile. It needs no scene
script or explicit session. The example uses `jq` to keep the study in the project.

```sh
abl recipe guide --json | jq .example > shield.json
abl recipe study --request shield.json --dry-run --json
abl recipe study --request shield.json --json > sheet.json
jq '.batch.contactSheet, .index' sheet.json
```

Inspect the sheet at the intended size. Check silhouette, light direction and
fit with neighbouring icons. If `shield.cool` is the choice:

```sh
jq --slurpfile result sheet.json '. + {select:"shield.cool", expected:$result[0].revision}' shield.json > choice.json
abl recipe study --request choice.json --out deliveries --json > chosen.json
jq -e '.verification.pass' chosen.json
```

MCP `recipe_study` and REST `POST /api/ops/recipe_study` accept `request`
(the file contents as an object) and optional `out`. For planning add `dryRun:true`
inside `request`. Skills-aware clients can discover `abl-project`, `abl-study`, `abl-library`, `abl-assembly`, `abl-select`
and `abl-deliver` via `skills/list` after checking the extension. SDK 2.5.0
handles negotiation. No client setup or skill files are written.

Version 1 accepts `study`, `recipe:"relief"`, `style:"inventory"`, `variants`
and `render`. Keys are case-sensitive ASCII identifiers up to 48 characters;
start with a letter or underscore, then letters, digits, underscores or hyphens.
Choose 1–12 distinct variants, each with `key`, `material` (brass, clay, slate
or plain), optional `view` (icon, study, raised), `lighting` (soft, raking,
broad) and `profile` (rounded, cut, low). The first option is the default for
each optional field. `render:{}` uses cycles_cpu, seed 7, 8 samples and 256px.
Allow cycles_cpu or cycles_gpu, 32–512px, 1–64 samples and at most 67,108,864
pixel samples across rows. Both recipes have a 16 KiB request limit. Comparisons reserve
208 bytes for a compact selection, revision and dry-run flag. Keep the compact study
itself within 16,176 bytes and use `jq -c` for large studies. Scene variants have no
relief profile. Each scene checks the actual transforms, shader inputs, camera framing
and area light before rendering. Dry runs report planned settings only.

`index` uses zero-based coordinates and reports departures from the preset.
Dry runs lack scene evidence. Live runs check the scene before rendering.
Changing row order, settings or recipe bytes invalidates `expected`. Compare
again before reselecting. Without `out` the selection freezes only. On failure,
inspect the completed targets, output directory and checkpoint before retrying.
The CLI writes one JSON progress line to stderr after each completed row, so
Ctrl-C or a client timeout leaves the last known recovery details available.
`--json` keeps the final result on stdout. REST clients can opt in with
`Accept: application/x-ndjson`: read `progress` frames followed by a final
`status` and `result` frame, checking the final status for operation errors.
At 32–37 px, two-digit cell indices omit the `v` prefix. Resolve CLI `--out`
paths from the calling directory; use absolute paths with REST and MCP.
`delivery.device` and `recipe-snapshot.json` record the configured Cycles
device. They do not prove execution on that hardware.
Keep the generation with its replay source and checks; give downstream projects
only reviewed artwork and provenance. Verification establishes integrity;
the receiving project decides whether to use the still.

## The working loop

For runnable examples of mesh construction and shading, start with the
[relief and stylization recipes](recipes/README.md).

1. `session_open` gives you a warm Blender session for a project.
2. Change the scene with `scene_exec` (a Python script that runs inside Blender, imports `bpy`
   and reads its arguments from the global dict `params`; see Op scripts in the
   [usage reference](../REFERENCE.md#run-it)) and look at it with `scene_preview`. Previews are at most
   512 px, which is enough to judge form and light.
3. Read state as deltas with `scene_state`. Use `scene_inspect` for typed reads of selected
   objects, landmarks or the camera (see [scene inspection](scene-inspection.md)). Ask for
   the full state only when you need it.
4. `checkpoint_save` before you try an alternative; `checkpoint_branch` opens a new session at
   a saved checkpoint. Checkpoints are immutable, so a failed experiment never damages the
   state you kept, and `scene_exec` checkpoints automatically after each change.
5. When a direction works, `trajectory_freeze` it into a replayable artifact.
6. For variants, `batch_run` the frozen artifact over a params table and judge the one contact
   sheet it returns, rather than rendering and reading each variant in turn.
7. `render_final` writes a full render to disk. `delivery_export` writes one finished still as
   a generation that AGD can take as raster input.

Final renders, batch outputs and deliveries go to disk and come back as paths. Do not read
them back into context; use the preview or the contact sheet to judge them.

For a wide or tall canvas, send the same `width` and `height` to preview and final.
Preview fits the longer edge to at most 512 px. On local Cycles jobs, `passes=true`
also saves one multilayer EXR for downstream compositing. Set object and material
`pass_index` values in the recipe to identify them in those channels.

For a long local GPU batch, set `recycleEvery` to the number of rows a worker should
complete before it exits. Keep `samples` and `seed` on the batch request; entries in
`paramTable` only reach the script. Use `isolate=true` on a local `render_final` to
render from the checkpoint in a disposable worker. If that render times out, retry
with fewer samples on the same session. For an ordinary session-worker timeout,
branch from the `lastCheckpoint` in the error. See the [render options](../REFERENCE.md).

## Handing a still to AGD

```bash
abl delivery export hero-v1 --out deliveries --res 1024
abl delivery verify deliveries/hero-v1-GENERATION        # offline: no daemon, no Blender
# optional, where AGD (a separate tool) is installed:
agd assets preflight deliveries/hero-v1-GENERATION/payload/artifact.json -f json
agd assets verify   deliveries/hero-v1-GENERATION/payload/artifact.json -f json
```

Use the generation path the export returns. [AGD](https://github.com/pevyhlas/agentgraphicdesign) is a separate companion tool, so
the `agd` steps are optional; without it, `abl delivery verify` is the check. The `payload/`
directory holds exactly what AGD reads; the rest of the generation is AB's own receipt and
replay source. The full contract is in [still delivery](still-delivery.md). From there the 2D
work (placement, type, recolouring, icon kits) happens in AGD.

## When something goes wrong

User services stop retrying explicit configuration, private-directory and occupied-store-lock
refusals. Ordinary `abl daemon run` returns78 for these; systemd suppresses automatic retries.
The generated launchd job uses `--launchd --log-file FILE` and exits0 on refusal solely to stop
KeepAlive, with the original error in the job's output. Exit0 here does **not** mean ready:
`abl daemon start` still requires a warm worker and reports a stopped job as failure. Fix the
reported check, then start again. Other startup failures retain the manager's restart policy.

To update an existing service definition, run `abl daemon stop` first. Proceed only when it
succeeds or reports not running (exit3); active-session refusal must be resolved first. Then
run `abl daemon uninstall-service`. On macOS, its exit0 alone does not prove that unloading
succeeded: confirm the old job is absent with `launchctl print gui/$(id -u)/dev.agentblender.daemon`
and `launchctl print user/$(id -u)/dev.agentblender.daemon` in the applicable domains. Require an
explicit service-not-found result; a permission or manager error is not confirmation. If it is
still loaded or cannot be checked, resolve the unload failure before continuing. Once removal
and unloading are confirmed, run `abl daemon install-service` (include `--enable-at-login` if
wanted) and `abl daemon start`. Merely rewriting a plist does not activate the new argv.

- **The CLI cannot reach the daemon.** It prints
  `abl: cannot reach the daemon at <url> — start it with 'abl daemon start' (diagnose: 'abl doctor')`.
  Do what it says. `abl doctor --json` returns a `doctor.v1` report in which each failed
  check has an ID and an exact remedy command.
- **Something looks misconfigured while the daemon runs.** Call the `daemon_status` tool. It
  reports the effective configuration with each key's source, the Blender in use, ready
  workers with the last worker error, sessions and GPU state.
- **`gpu_unavailable`.** This worker has no GPU backend (OptiX, or Metal on a Mac). Use
  `engine=cycles_cpu` or `engine=eevee`, or `lease=cpu_fallback` on `render_final`. AB never
  falls back to the CPU silently. On a Mac the usual cause is a daemon started inside an agent
  sandbox, which cannot see Metal. Do not start the daemon outside your sandbox yourself;
  tell the user, and keep working on the CPU engines until they decide.
- **The first `cycles_gpu` render on a Mac is slow.** Metal compiles its kernels on the first
  render, which can take about a minute. Do not cancel it; later renders reuse the cache.
  `abl doctor --check gpu.render` primes the cache ahead of time: it renders a 32 px image
  twice on a throwaway worker and reports both times (`firstCompileSuspected: true` means the
  first render compiled the kernels). A plain `abl doctor` skips this check (`opt-in`).

## Network boundary

The daemon binds IPv4 loopback only and rejects, on every route, a request whose `Host` name
is not `127.0.0.1`, `localhost` or `[::1]` (421) or whose `Origin` is anything other than its
own loopback origin (403, including `Origin: null`). This keeps a web page in a local browser
from reaching `scene_exec`.

Agents' MCP HTTP clients, the CLI and `curl` send no `Origin` and are unaffected. **The browser-based MCP Inspector is rejected by
design**: it runs in a browser page, so it sends an `Origin` the guard refuses. To look at
the server's tools, use your MCP client's own tool listing, the `abl` CLI or the REST routes
instead. Use `http://127.0.0.1:7811`, not `http://[::1]:7811`, since there is no IPv6
listener. A port-remapping tunnel to `127.0.0.1` keeps working.
