"""Blender-only assertions for tests/test_recipes.py's temporary checkout-free scripts."""

import runpy
from pathlib import Path

import bpy


def run(name, **params):
    runpy.run_path(name + ".py", init_globals={"params": {"cells": 32, **params}})
    scene = bpy.context.scene
    mesh = scene.objects["Relief"].data
    assert len(mesh.vertices) == (3 if name == "sheet" else 1) * (33**2 + 128) and not mesh.validate()
    if name == "relief" and "material" not in params:
        assert not mesh.materials
    elif name == "stylized":
        assert len(mesh.materials) == 1
        assert mesh.materials[0].pass_index == 2
        assert mesh.materials[0].node_tree.nodes.get("Emission")
    return scene


def check_recolor():
    scene = run("relief")
    original = scene.objects["Relief"]
    mesh = original.data
    materials = [bpy.data.materials.new(name) for name in ("Clay", "Glaze")]
    for material in materials:
        mesh.materials.append(material)
    mesh.polygons[0].material_index = 1
    duplicate = original.copy()
    scene.collection.objects.link(duplicate)
    assert duplicate.data == mesh and mesh.users == 2
    run("recolor", object=duplicate.name)
    assert original.data == mesh and list(mesh.materials) == materials
    assert mesh.polygons[0].material_index == 1
    assert duplicate.data != mesh and len(duplicate.data.materials) == 1
    assert duplicate.data.materials[0].pass_index == 2
    assert duplicate.data.materials[0].node_tree.nodes.get("Emission")
    assert duplicate.data.polygons[0].material_index == 0


def render(name, recipe="stylized", **params):
    scene = run(recipe, **params)
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 2
    scene.cycles.use_denoising = False
    size = 128
    scene.render.resolution_x = scene.render.resolution_y = size
    scene.render.resolution_percentage = 100
    scene.render.filepath = str(Path.cwd() / name)
    bpy.ops.render.render(write_still=True)
    pixels = bpy.data.images.load(scene.render.filepath).pixels[:]
    alpha = pixels[3::4]
    assert max(alpha) == 1
    assert not any(alpha[:size] + alpha[-size:] + alpha[::size] + alpha[size - 1::size]), name
    return pixels


check_recolor()
study = run("relief", view="icon", material="brass", lighting="raking", profile="cut")
assert study.camera.data.ortho_scale == 2.5
assert study.objects["Relief"].data.materials[0].pass_index == 2
pixels = render("study.png")
assert max(pixels[0::4]) > .5 and max(pixels[1::4]) > .2
render("extreme.png", thickness=1, shapes=[{"kind": "box", "rx": 2, "ry": 2, "height": 1}])
sheet = render("sheet.png", "sheet")[3::4]
# Blender reads rows bottom-up: only the lower right cell should be empty.
assert [sheet[y * 128 + x] for y in (96, 32) for x in (32, 96)] == [1, 1, 1, 0]
