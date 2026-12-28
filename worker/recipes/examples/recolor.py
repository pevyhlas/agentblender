target = bpy.context.scene.objects.get(params.get("object", "Relief"))
if target is None or target.type != "MESH":
    raise ValueError("object must name a mesh in this scene")
material = band_material(params.get("palette"))
if target.data.users > 1:
    target.data = target.data.copy()
target.data.materials.clear()
target.data.materials.append(material)
