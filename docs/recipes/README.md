# Reusable scene operations

For icon grids, studio presets, variant comparisons and timing reports, see
[production studies](production-studies.md). `sheet` also needs a fresh session.

Build a relief from shape parameters, then try three-tone shading on the same
mesh. The [recipe library](../../worker/recipes/library.py) assembles trusted
Python fragments into one `scene_exec` script. Only the author needs this
checkout. The worker receives the complete source, so a replay or remote batch
doesn't depend on a local import path. These examples use original procedural
geometry and materials under the repository's MIT terms, with no external assets.

## Run from the checkout

Use the [normal setup](../../REFERENCE.md) with a running daemon and Blender
5.2.1. **Start a fresh session**: `relief` and `stylized` delete the current
scene's objects, including objects linked into other scenes, and set a new
camera, area light and transparent film. Use a square preview for this framing.

```sh
ops=$(mktemp -d)
python3 worker/recipes/library.py relief > "$ops/relief.py"
python3 worker/recipes/library.py recolor > "$ops/recolor.py"
python3 worker/recipes/library.py stylized > "$ops/stylized.py"
abl session open --project relief-study
```

Set `sid` to the returned session ID. Compare a lit clay tile with the same
geometry shaded in bands:

```sh
abl scene exec "$sid" --script "$ops/relief.py" --params '{"cells":128}'
abl scene preview "$sid" --size 512 --engine cycles_cpu
abl scene exec "$sid" --script "$ops/recolor.py" --params '{"object":"Relief","palette":[[0.04,0.01,0.08],[0.65,0.08,0.12],[1,0.75,0.32]]}'
abl scene preview "$sid" --size 512 --engine cycles_cpu
```

Alternatively, in a fresh session, generate a stylized tile in one operation
and freeze it for reuse (choose an unused artifact name):

```sh
abl scene exec "$sid" --script "$ops/stylized.py" --params '{"shapes":[{"kind":"ellipse","rx":0.76,"ry":0.76,"height":0.2},{"kind":"diamond","rx":0.55,"ry":0.7,"height":0.45,"softness":0.85}]}'
abl scene preview "$sid" --size 512 --engine cycles_cpu
abl trajectory freeze "$sid" --name relief-study-v1
abl replay run relief-study-v1
```

Replay checks only the scene digest, which excludes shader nodes and pixels.
To inspect the frozen artifact, render a one-row batch with no parameter
overrides and compare its contact sheet with the original session preview:

```sh
printf '%s\n' '[{}]' > "$ops/frozen.json"
abl batch run relief-study-v1 --params-file "$ops/frozen.json" --res 512 --columns 1 --engine cycles_cpu
```

For MCP `scene_exec`, pass the generated file's **contents** as `script` and
the JSON object as `params`. The defaults work with `{}`. Use the normal
delivery export and verification flow for consumer files.

## Parameters

* `relief` and `stylized`: `cells` is the number of grid intervals per axis
  (integer 4–256; default 96). `thickness` is the depth below z=0 (0.01–1;
  default 0.12). `shapes` replaces the whole default arrangement with 1–32
  shapes. Each needs `kind` (`ellipse`, `box`, `diamond`), half-extents `rx`
  and `ry` (0.01–2), and `height` (0–1). Optional `x` and `y` are center
  coordinates (−1 to 1, default 0). `softness` (0.01–1; default 0.4) is the
  fraction of the radius over which height smoothly falls to zero. At each
  vertex the tallest shape wins. The tile clips shapes at ±1 and closes the
  perimeter with walls and a flat bottom. Increase `cells` if a narrow feature
  falls between samples.
* `stylized` and `recolor`: `palette` is a list of three linear RGB triples
  (channels 0–1), ordered shadow, midtone, highlight. A fixed world-space
  direction and the surface normal select a band. The emission shader works
  without lights in Cycles; rotating the mesh changes the bands. Workbench
  cannot preview this shader. The tile has object pass index 1 and the band
  material has material pass index 2.
* `recolor`: `object` defaults to `Relief`. This operation replaces all
  material slots on the named mesh, copying shared mesh data first. It keeps
  the scene camera and other objects intact.

## Compose another operation

From Python in the checkout, choose `relief` (mesh arrays), `studio` (fresh
tile scene), or `stylize` (band material) as needed. For example, to add the
same shader to an existing mesh without clearing its slots:

```python
from worker.recipes.library import compose

script = compose(["stylize"], """
obj = bpy.context.scene.objects[params["object"]]
if obj.data.users > 1:
    obj.data = obj.data.copy()
obj.data.materials.append(band_material(params.get("palette")))
""")
```

Pass `script` to `scene_exec` with `{"object":"Relief"}`. This adds a slot;
existing face assignments remain unchanged. The body runs as trusted worker
code. Keep data in `params` and review any additional source before executing.

Run `python3 tests/test_recipes.py` for geometry and assembly checks. Set
`ABL_BLENDER` to an absolute Blender executable path for the extra background
tests that check shared mesh isolation and Cycles CPU framing at maximum thickness.
