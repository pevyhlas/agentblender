shapes = params.get("shapes", [
    {"kind": "ellipse", "x": -.28, "y": .28, "rx": .44, "ry": .44, "height": .34, "softness": 1},
    {"kind": "diamond", "x": .26, "y": -.1, "rx": .62, "ry": .7, "height": .46, "softness": .8},
    {"kind": "box", "y": -.58, "rx": .82, "ry": .18, "height": .14},
])
thickness = .12
if "profile" in params:
    softness, thickness = relief_profile(params["profile"])
    if not isinstance(shapes, list) or not 1 <= len(shapes) <= 32 or not all(isinstance(s, dict) for s in shapes):
        raise ValueError("Expected 1 to 32 shapes")
    shapes = [{**s, "softness": softness} for s in shapes]
tile = tile_studio(*relief_mesh(shapes, params.get("cells", 96), params.get("thickness", thickness)),
                   view=params.get("view", "study"), lighting=params.get("lighting", "soft"),
                   material=params.get("material", "plain"))
