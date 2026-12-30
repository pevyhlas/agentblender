"""Small orthographic studio for a two-unit tile in a fresh session."""

import bpy
from mathutils import Vector


def tile_studio(vertices, faces, view="study", lighting="soft", material="plain"):
    camera_spec, light_spec, finish = studio_settings(view, lighting, material)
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
    if finish is not None:
        color, metal, roughness = finish
        surface = bpy.data.materials.new(material)
        surface.use_nodes = True
        shader = next(node for node in surface.node_tree.nodes if node.type == "BSDF_PRINCIPLED")
        shader.inputs["Base Color"].default_value = (*color, 1.)
        shader.inputs["Metallic"].default_value = metal
        shader.inputs["Roughness"].default_value = roughness
        surface.pass_index = 2
        mesh.materials.append(surface)
    camera = bpy.data.cameras.new("Study")
    camera.type = "ORTHO"
    camera.ortho_scale = camera_spec[1]
    scene.camera = place("Study", camera, camera_spec[0])
    light = bpy.data.lights.new("Softbox", "AREA")
    light.energy = light_spec[1]
    light.size = light_spec[2]
    key = place("Softbox", light, light_spec[0])
    for obj in (scene.camera, key):
        obj.rotation_euler = (Vector((0, 0, .2)) - obj.location).to_track_quat("-Z", "Y").to_euler()
    scene.render.film_transparent = True
    return tile
