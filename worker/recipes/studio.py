"""Small orthographic studio for a two-unit tile in a fresh session."""

import bpy
from mathutils import Vector


def tile_studio(vertices, faces):
    scene = bpy.context.scene
    for obj in list(scene.objects):
        bpy.data.objects.remove(obj, do_unlink=True)

    def place(name, data, location):
        obj = bpy.data.objects.new(name, data)
        scene.collection.objects.link(obj)
        obj.location = location
        return obj

    mesh = bpy.data.meshes.new("Relief")
    mesh.from_pydata(vertices, [], faces)
    mesh.update()
    tile = place("Relief", mesh, (0, 0, 0))
    tile.pass_index = 1
    camera = bpy.data.cameras.new("Study")
    camera.type = "ORTHO"
    camera.ortho_scale = 3.8
    scene.camera = place("Study", camera, (2, -4, 7))
    light = bpy.data.lights.new("Softbox", "AREA")
    light.energy = 480
    light.size = 3
    key = place("Softbox", light, (-3, -2, 4))
    for obj in (scene.camera, key):
        obj.rotation_euler = (Vector((0, 0, .2)) - obj.location).to_track_quat("-Z", "Y").to_euler()
    scene.render.film_transparent = True
    return tile
