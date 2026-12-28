shapes = params.get("shapes", [
    {"kind": "ellipse", "x": -.28, "y": .28, "rx": .44, "ry": .44, "height": .34, "softness": 1},
    {"kind": "diamond", "x": .26, "y": -.1, "rx": .62, "ry": .7, "height": .46, "softness": .8},
    {"kind": "box", "y": -.58, "rx": .82, "ry": .18, "height": .14},
])
tile = tile_studio(*relief_mesh(shapes, params.get("cells", 96), params.get("thickness", .12)))
