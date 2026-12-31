"""Optional last step of a composition. The frozen pose is in scene units."""
pose = params["pose"]
rig = scene.camera
rig.location = pose["at"]
rig.data.ortho_scale = pose["scale"]
direction = Vector((0, 0, .2)) - rig.location
rig.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
verify(rig.location, pose["at"], "shot camera location")
verify([rig.data.ortho_scale], [pose["scale"]], "shot camera scale")
verify(rig.rotation_euler.to_matrix() @ Vector((0, 0, -1)),
       direction.normalized(), "shot camera direction")
