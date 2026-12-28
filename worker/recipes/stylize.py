"""Three flat colour bands driven by world-space surface normals."""

import bpy


def band_material(palette=None):
    if palette is None:
        palette = [[.025, .04, .12], [.04, .42, .47], [1., .68, .25]]
    if not (isinstance(palette, list) and len(palette) == 3 and all(
        isinstance(rgb, list) and len(rgb) == 3 and
        all(type(c) in (float, int) and 0 <= c <= 1 for c in rgb)
        for rgb in palette
    )):
        raise ValueError("palette must contain three linear RGB triples in [0, 1]")
    material = bpy.data.materials.new("Bands")
    material.pass_index = 2
    material.diffuse_color = (*palette[1], 1)
    material.use_nodes = True
    nodes = material.node_tree.nodes
    nodes.clear()
    link = material.node_tree.links.new
    geometry = nodes.new("ShaderNodeNewGeometry")
    dot = nodes.new("ShaderNodeVectorMath")
    dot.operation = "DOT_PRODUCT"
    dot.inputs[1].default_value = (-.6, -.48, .64)
    link(geometry.outputs["Normal"], dot.inputs[0])
    bands = nodes.new("ShaderNodeValToRGB")
    ramp = bands.color_ramp
    ramp.interpolation = "CONSTANT"
    ramp.elements[1].position = .8
    ramp.elements.new(.35)
    for stop, rgb in zip(ramp.elements, palette):
        stop.color = (*rgb, 1)
    link(dot.outputs["Value"], bands.inputs["Fac"])
    emission = nodes.new("ShaderNodeEmission")
    link(bands.outputs["Color"], emission.inputs["Color"])
    output = nodes.new("ShaderNodeOutputMaterial")
    link(emission.outputs[0], output.inputs["Surface"])
    for index, node in enumerate((geometry, dot, bands, emission, output)):
        node.location = (index * 280, 0)
    return material
