"""Portable operation examples; set ABL_BLENDER to include a Cycles CPU smoke test."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from collections import Counter

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "worker"))
from recipes.library import compose, example
from recipes.relief import relief_mesh, icon_sheet
from recipes.presets import studio_settings, relief_profile


DISK = {"kind": "ellipse", "rx": 1, "ry": 1, "height": .5, "softness": 1}


class ReliefTests(unittest.TestCase):
    def test_icon_grid_position_order_and_budget(self):
        verts, faces, scale = icon_sheet([[DISK]] * 3, 4)
        self.assertEqual(scale, 5)
        self.assertEqual(verts[12::41], [(-1.25, 1.25, .5), (1.25, 1.25, .5), (-1.25, -1.25, .5)])
        self.assertEqual(max(max(face) for face in faces), len(verts) - 1)
        for count, cells in [(0, 4), (65, 4), (64, 128)]:
            with self.assertRaises(ValueError):
                icon_sheet([[DISK]] * count, cells)

    def test_smooth_falloff_and_maximum_overlap(self):
        plateau = dict(DISK, kind="box", height=.3, softness=.1)
        vertices, _ = relief_mesh([DISK], cells=4)
        self.assertEqual(vertices[13], (.5, 0, .25))
        combined = relief_mesh([DISK, plateau], cells=4)
        self.assertEqual(combined, relief_mesh([plateau, DISK], cells=4))
        self.assertEqual(combined[0][12:15], [(0, 0, .5), (.5, 0, .3), (1, 0, 0)])
        diamond, _ = relief_mesh([dict(DISK, kind="diamond", x=.5)], cells=4)
        self.assertEqual(diamond[13][2], .5)
        self.assertEqual(diamond[17][2], 0)

    def test_closed_mesh_even_at_clipped_edges(self):
        vertices, faces = relief_mesh([dict(DISK, x=1)], cells=7, thickness=.2)
        self.assertEqual(len(vertices), 64 + 28)
        self.assertEqual(min(z for _, _, z in vertices), -.2)
        self.assertEqual(faces[0], (0, 1, 9, 8))
        edges = Counter((i, j) for f in faces for i, j in zip(f, f[1:] + f[:1]))
        for (i, j), count in edges.items():
            self.assertEqual((count, edges[j, i]), (1, 1))
        self.assertEqual(len(vertices) - len(edges) // 2 + len(faces), 2)

    def test_bad_inputs(self):
        for shapes in ([], [DISK] * 33, [None], [dict(DISK, kind="line")],
                       [dict(DISK, rx=0)], [dict(DISK, softness=float("nan"))],
                       [dict(DISK, height=True)], [dict(DISK, radius=.5)]):
            with self.subTest(shapes=shapes), self.assertRaises(ValueError):
                relief_mesh(shapes)
        for cells in (0, 8., 257):
            with self.assertRaises(ValueError):
                relief_mesh([DISK], cells)


class LibraryTests(unittest.TestCase):
    def test_presets_are_portable_and_closed(self):
        import json
        rows = json.loads((Path(__file__).resolve().parents[1] /
                           "worker/recipes/examples/studies.json").read_text())
        self.assertEqual(rows[0], rows[-1])
        for row in rows:
            camera, light, surface = studio_settings(row["view"], row["lighting"], row["material"])
            self.assertGreater(camera[1], 2)
            self.assertGreater(light[1], 0)
            self.assertEqual(len(surface[0]), 3)
            self.assertGreater(relief_profile(row["profile"])[1], 0)
        with self.assertRaises(ValueError):
            studio_settings(lighting="absent")
        with self.assertRaises(ValueError):
            relief_profile([])
        self.assertIn("def studio_settings", compose(["studio"], ""))

    def test_inline_source_with_runtime_params(self):
        body = 'result = relief_mesh(params["shapes"], 4)'
        source = compose(["relief", "relief"], body)
        self.assertEqual(source, compose(["relief"], body))
        namespace = {"params": {"shapes": [DISK]}}
        exec(source, namespace)
        self.assertEqual(namespace["result"], relief_mesh([DISK], 4))
        with self.assertRaises(ValueError):
            compose(["../worker"], body)

    def test_examples_are_standalone(self):
        for name in ("relief", "stylized", "recolor"):
            source = example(name)
            self.assertNotIn("__file__", source)
            self.assertNotIn("import recipes", source)
            self.assertEqual(source, example(name))
        self.assertNotIn("band_material", example("relief"))
        self.assertNotIn("tile_studio", example("recolor"))

    @unittest.skipUnless(os.environ.get("ABL_BLENDER"), "set ABL_BLENDER for Blender smoke")
    def test_shared_mesh_recolor_and_render_bounds(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("relief", "recolor", "stylized", "sheet"):
                (root / f"{name}.py").write_text(example(name), encoding="utf-8")
            subprocess.run([
                os.environ["ABL_BLENDER"], "--background", "--factory-startup",
                "--python-exit-code", "1", "--python",
                str(Path(__file__).resolve().parents[1] / "worker/recipes/smoke.py"),
            ], cwd=root, check=True, timeout=90)
            for name in ("study.png", "extreme.png", "sheet.png"):
                with self.subTest(render=name):
                    self.assertEqual((root / name).read_bytes()[:8], b"\x89PNG\r\n\x1a\n")


if __name__ == "__main__":
    unittest.main()
