icons = params.get("icons", [
    [{"kind": shape, "rx": .8, "ry": .7, "height": .6}]
    for shape in ("ellipse", "box", "diamond")
])
vertices, faces, scale = icon_sheet(icons, params.get("cells", 48))
tile_studio(vertices, faces, "icon", params.get("lighting", "broad"), params.get("material", "clay"))
bpy.context.scene.camera.data.ortho_scale = scale
