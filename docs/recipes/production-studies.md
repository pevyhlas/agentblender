# Production studies

Use the candidate CLI with its matching daemon, a source checkout, `jq` and a
**fresh session**. The recipes clear scene objects, including shared objects.
`--json` returns one daemon object on stdout, or a daemon error on stderr with
exit 1. Usage and connection errors can still be text; check exit status first.
Text output remains the default. Keep local paths out of shared reports.

```sh
set -eu
d=$(mktemp -d)
python3 worker/recipes/library.py relief > "$d/relief.py"
python3 worker/recipes/library.py sheet > "$d/sheet.py"
abl session open --project studies --json > "$d/session.json"
sid=$(jq -er .id "$d/session.json")
trap 'abl session close "$sid" >/dev/null' EXIT
abl scene exec "$sid" --script "$d/relief.py" --json
artifact="studio-study-$sid"
abl trajectory freeze "$sid" --name "$artifact" --json
abl batch run "$artifact" --params-file worker/recipes/examples/studies.json \
  --columns 2 --res 256 --engine cycles_cpu --samples 8 --seed 7 --json > "$d/batch.json"
jq '{tier, device, variants, renders, contactSheet}' "$d/batch.json"
abl scene exec "$sid" --script "$d/sheet.py" --params '{"cells":128}' --json
abl render final --session "$sid" --engine cycles_cpu --res 512 --samples 8 \
  --seed 7 --out "$d/icons.png" --json
```

`relief` accepts `view` (study, icon, raised), `lighting` (soft, broad,
raking), `material` (plain, clay, brass, slate) and an optional `profile`
(rounded, cut, low). A profile overrides shape softness and supplies default
thickness. `stylized` replaces the finish with bands. The example repeats the
first row last. `variants[i]` describes `renders[i]`, with zero-based row,
column, requested samples, engine, dimensions, Blender version, `requestedSeed`,
Cycles-only `configuredBaseSeed` and worker render milliseconds when reported.
With animated seeds, Cycles can vary the sampling seed by frame. The worker
sets the base value and does not report the frame-specific sampling seed.
The MCP `variants:` line gives shared settings, column count and ordered
`durationMs` values; `blenderVersions` lists distinct observed versions.
The contact sheet has an opaque background. Each caption shows the variant
index and complete scalar fields that fit the cell and bitmap font. Very small
cells can be unlabelled.
Retain the input table and individual files for the full settings and pixels.

`sheet` accepts `icons` (1–64 lists of relief shapes), `cells` (4–128,
262144 total surface quads), lighting and material. Use a square resolution
divisible by `ceil(sqrt(count))`. Cells run left to right from the top left,
with 10% geometric inset per edge. The default has three cells in a 2×2 grid.
The example increases the mesh resolution from 48 to 128 to reduce stepped
edges; lower it for larger grids to stay within the total quad budget.
Pass the transparent render to AgentGraphicDesign's `RuntimeReview.ExtractIconGrid`
and check every crop for visible content and border violations.

## Accounting and host comparisons

In a .NET 10 project referencing `src/Abl.Core`, pass local evidence to
`Abl.Core.Rendering.ProductionStudy.Summarize`. Example with illustrative
rates per hour and two reviewed attempts:

```csharp
var report = ProductionStudy.Summarize([
    new("cycles_cpu", 2400, Accepted: false),
    new("cycles_cpu", 3600, Accepted: true, WorkerFailed: true,
        Recovered: true, RecoveryMs: 1800)
], new Dictionary<string, double> { ["cycles_cpu"] = 0.6, ["cycles_gpu"] = 2 });
```

Supply at most 10,000 attempts. Group comparable devices, versions and settings
in separate calls. Total measured time includes rejects. Time per accepted
asset requires all durations and decisions. Cost uses measured time × supplied
rate and requires complete timings. Record failure-to-ready time separately
in `RecoveryMs`; record failed recovery as `Recovered: false`. Missing values
stay outside their respective counts. These measurements do not collect telemetry.

For each host record OS/architecture, source revision, Blender build, configured
device and render settings. For equally sized renders, compare the SHA-256 of
decoded straight RGBA8 rows in top-down order, including hidden RGB. Supply the
pair as `ExpectedRgbaSha256` and `ActualRgbaSha256`. `UnassistedPercent` counts
exact matches without manual edits among pairs with known `ManualEdit`. Report
missing observations and channel differences separately. Scene replay evaluates
the scene digest independently. Keep Linux, macOS and GPU evidence separate;
an exact repeat on one host makes no qualification claim for another.
