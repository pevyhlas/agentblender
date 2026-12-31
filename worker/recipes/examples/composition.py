"""Orthographic still from a validated, fully resolved composition."""
import math
import bpy
from mathutils import Vector


scene = bpy.context.scene
for item in list(scene.objects):
    bpy.data.objects.remove(item, do_unlink=True)

camera, light, _ = studio_settings(params["view"], params["lighting"], "plain")
bpy.ops.object.camera_add(location=camera[0])
scene.camera = bpy.context.object
scene.camera.name = "Study"
scene.camera.data.type = "ORTHO"
scene.camera.data.ortho_scale = camera[1]
bpy.ops.object.light_add(type="AREA", location=light[0])
lamp = bpy.context.object
lamp.name = "Softbox"
lamp.data.energy, lamp.data.size = light[1:]
for rig in (scene.camera, lamp):
    rig.rotation_euler = (Vector((0, 0, .2)) - rig.location).to_track_quat("-Z", "Y").to_euler()


def verify(actual, expected, field):
    if len(actual) != len(expected) or not all(
            math.isclose(a, b, rel_tol=1e-5, abs_tol=1e-5) for a, b in zip(actual, expected)):
        raise ValueError(f"composition mismatch: {field}")


if scene.camera.data.type != "ORTHO" or lamp.data.type != "AREA":
    raise ValueError("composition studio type mismatch")
verify(scene.camera.location, camera[0], "camera position")
verify([scene.camera.data.ortho_scale], [camera[1]], "camera framing")
verify(lamp.location, light[0], "light position")
verify([lamp.data.energy, lamp.data.size], light[1:], "light energy and size")


def primitive(shape):
    """Explicit rings and face order: mesh loop order is part of the frozen digest."""
    n = 4 if shape == "box" else 32
    ring = [(-1, -1), (1, -1), (1, 1), (-1, 1)] if n == 4 else [
        (math.cos(i * math.tau / n), math.sin(i * math.tau / n)) for i in range(n)]
    profile = [(1, -1), (1, 1)]
    if shape == "sphere":
        profile = [(math.sin(i * math.pi / 16), -math.cos(i * math.pi / 16)) for i in range(1, 16)]
    elif shape == "cone":
        profile = [(1, -1)]
    vertices = [(x * r, y * r, z) for r, z in profile for x, y in ring]
    faces = []
    for level in range(len(profile) - 1):
        for i in range(n):
            a, b = level * n + i, level * n + (i + 1) % n
            faces.append((a, b, b + n, a + n))
    for top in (False, True):
        start = (len(profile) - 1) * n if top else 0
        indices = list(range(start, start + n))
        if not top:
            indices.reverse()
        if shape == "sphere" or (shape == "cone" and top):
            pole = len(vertices)
            vertices.append((0, 0, 1 if top else -1))
            faces.extend((indices[i], indices[(i + 1) % n], pole) for i in range(n))
        else:
            faces.append(indices)
    return vertices, faces


for index, part in enumerate(params["parts"]):
    geo = part["geometry"]
    vertices, faces = primitive(geo["shape"])
    mesh = bpy.data.meshes.new("Part." + part["key"])
    mesh.from_pydata(vertices, [], faces)
    mesh.update()
    obj = bpy.data.objects.new(mesh.name, mesh)
    scene.collection.objects.link(obj)
    obj.location = part["at"]
    obj.scale = [n / 2 for n in geo["size"]]
    obj.rotation_euler = [math.radians(n) for n in part["rotation"]]
    obj.pass_index = index + 1
    paint = part["finish"]
    surface = bpy.data.materials.new("Finish." + part["key"])
    surface.use_nodes = True
    shader = next(node for node in surface.node_tree.nodes if node.type == "BSDF_PRINCIPLED")
    shader.inputs["Base Color"].default_value = (*paint["color"], 1.)
    shader.inputs["Metallic"].default_value = paint["metallic"]
    shader.inputs["Roughness"].default_value = paint["roughness"]
    obj.data.materials.append(surface)
    if obj.name != "Part." + part["key"] or (obj.location - Vector(part["at"])).length > 1e-5:
        raise ValueError("composition identity or placement mismatch")
    verify(obj.scale, [n / 2 for n in geo["size"]], obj.name + " scale")
    verify(obj.rotation_euler, [math.radians(n) for n in part["rotation"]], obj.name + " rotation")
    applied = next(n for n in obj.data.materials[0].node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    verify(applied.inputs["Base Color"].default_value[:3], paint["color"], obj.name + " color")
    verify([applied.inputs[k].default_value for k in ("Metallic", "Roughness")],
           [paint["metallic"], paint["roughness"]], obj.name + " finish")

scene.render.film_transparent = True
scene.render.image_settings.color_mode = "RGBA"
scene.render.image_settings.color_depth = "8"
scene.render.image_settings.color_management = "FOLLOW_SCENE"
scene.display_settings.display_device = "sRGB"
scene.view_settings.view_transform = "Standard"
scene.view_settings.look = "None"
scene.view_settings.exposure = 0
scene.view_settings.gamma = 1
scene.view_settings.use_curve_mapping = False
scene.render.use_border = False
scene.render.use_crop_to_border = False
scene.render.pixel_aspect_x = scene.render.pixel_aspect_y = 1
scene.render.dither_intensity = 0
