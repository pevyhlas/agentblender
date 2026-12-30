"""Last step of the embedded study recipe, executed on every replay and batch row."""
import math


def require_equal(actual, expected, field):
    if len(actual) != len(expected) or not all(
            math.isclose(a, b, rel_tol=1e-5, abs_tol=1e-5) for a, b in zip(actual, expected)):
        raise ValueError(f"study preset mismatch: {field}")


scene = bpy.context.scene
camera, light, finish = studio_settings(params["view"], params["lighting"], params["material"])
require_equal(scene.camera.location, camera[0], "camera position")
require_equal([scene.camera.data.ortho_scale], [camera[1]], "camera framing")
lamp = scene.objects["Softbox"]
require_equal(lamp.location, light[0], "light position")
require_equal([lamp.data.energy, lamp.data.size], light[1:], "light energy and size")
require_equal([min(v.co.z for v in tile.data.vertices)], [-relief_profile(params["profile"])[1]], "thickness")
if finish is None:
    if tile.data.materials:
        raise ValueError("plain tile must have no material")
else:
    shader = next(n for n in tile.data.materials[0].node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    require_equal(shader.inputs["Base Color"].default_value[:3], finish[0], "base color")
    require_equal([shader.inputs[k].default_value for k in ("Metallic", "Roughness")], finish[1:], "finish")

# Study frames use the same color settings as the final AGD still.
img = scene.render.image_settings
img.color_mode = "RGBA"
img.color_depth = "8"
img.color_management = "FOLLOW_SCENE"
scene.display_settings.display_device = "sRGB"
scene.view_settings.view_transform = "Standard"
scene.view_settings.look = "None"
scene.view_settings.exposure = 0
scene.view_settings.gamma = 1
scene.view_settings.use_curve_mapping = False
scene.render.use_border = False
scene.render.use_crop_to_border = False
scene.render.pixel_aspect_x = 1
scene.render.pixel_aspect_y = 1
scene.render.dither_intensity = 0
