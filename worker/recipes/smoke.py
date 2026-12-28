"""Blender-only assertions for tests/test_recipes.py's temporary checkout-free scripts."""

import runpy
from pathlib import Path

import bpy


def run(name, **params):
    runpy.run_path(name + ".py", init_globals={"params": {"cells": 32, **params}})
    scene = bpy.context.scene
    mesh = scene.objects["Relief"].data
    assert len(mesh.vertices) == 33**2 + 128 and not mesh.validate()
    if name == "relief":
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


def render(name, **params):
    scene = run("stylized", **params)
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
pixels = render("study.png")
assert max(pixels[0::4]) > .5 and max(pixels[1::4]) > .2
render("extreme.png", thickness=1, shapes=[{"kind": "box", "rx": 2, "ry": 2, "height": 1}])
