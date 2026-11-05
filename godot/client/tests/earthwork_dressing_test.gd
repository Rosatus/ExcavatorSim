extends SceneTree

const Profile = preload("res://scripts/earthwork_terrain_profile.gd")
var failures: Array[String] = []


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var catalog = root.get_node("MapCatalog")
	catalog.active_map_id = "earthwork"
	catalog.retained_model_id = "sy135"
	var scene := load("res://scenes/main.tscn").instantiate() as Node3D
	root.add_child(scene)
	current_scene = scene
	var zone = scene.get_node("TerrainRoot/VoxelWorkZone")
	var ground = scene.get_node("StaticMap/Ground")
	var receiver_bit: int = Profile.ROAD_DECAL_RECEIVER_LAYER
	_check(zone.terrain != null, "voxel terrain exists")
	if zone.terrain != null:
		_check((zone.terrain.render_layers_mask & receiver_bit) != 0, "native voxels receive road decals")
		_check((zone.terrain.render_layers_mask & 1) != 0, "native voxels retain ordinary camera visibility")
		_check(zone.terrain.collision_layer == 1 and zone.terrain.collision_mask == 1, "voxel collision layers stay unchanged")
	_check((ground.render_layers & receiver_bit) != 0, "Terrain3D receives road decals")
	_check((ground.render_layers & 1) != 0, "Terrain3D retains ordinary camera visibility")
	_check(ground.collision.layer == 1 and ground.collision.mask == 1, "Terrain3D collision layers stay unchanged")
	var dressing := scene.get_node("StaticMap/Dressing")
	_check(dressing.find_children("*Cone*", "", true, false).is_empty(), "earthwork has no cones in its voxel work area")
	_check(dressing.find_children("Aggregate*", "", true, false).is_empty(), "exterior decorative round piles are removed")
	var decals := dressing.find_children("*", "Decal", true, false)
	_check(not decals.is_empty(), "road decals exist")
	for decal: Decal in decals:
		_check(decal.cull_mask == receiver_bit, "roads only project onto their terrain receiver layer")
	var model_meshes := scene.get_node("ChassisMotionRoot").find_children("*", "MeshInstance3D", true, false)
	_check(not model_meshes.is_empty(), "SY135 visual meshes are present")
	for mesh: MeshInstance3D in model_meshes:
		_check((mesh.layers & receiver_bit) == 0, "road decals exclude SY135 visual meshes")
	for mesh: MeshInstance3D in dressing.find_children("*", "MeshInstance3D", true, false):
		_check((mesh.layers & receiver_bit) == 0, "road decals exclude signs and props")
	for sign_name in ["SiteSign", "RampSign"]:
		var labels := dressing.get_node(sign_name).find_children("*", "Label3D", true, false)
		_check(labels.size() == 2, "direction signs retain both readable faces")
		var direction := Vector3.ZERO
		for label: Label3D in labels:
			_check(label.text.contains("→") or label.text.contains("←"), "direction face has an arrow")
			var world_arrow := label.global_basis.x * (1.0 if label.text.contains("→") else -1.0)
			if direction == Vector3.ZERO:
				direction = world_arrow
			else:
				_check(direction.dot(world_arrow) > 0.999, "opposite sign faces point in the same world direction")
	# Let the finite native terrain finish startup before retiring the scene.
	for frame in 1200:
		if zone.terrain != null and zone.readiness.is_ready(zone.initial_ticket):
			break
		await physics_frame
	scene.queue_free()
	await process_frame
	await process_frame
	for failure in failures:
		push_error(failure)
	print("earthwork_dressing_test: ", "PASS" if failures.is_empty() else "FAIL", " ", failures)
	quit(0 if failures.is_empty() else 1)


func _check(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)
