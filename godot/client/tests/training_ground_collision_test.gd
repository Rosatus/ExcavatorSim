extends SceneTree

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var catalog := root.get_node("MapCatalog")
	catalog.active_map_id = "training"
	catalog.retained_model_id = "sy135neo"
	var scene := load("res://scenes/main.tscn").instantiate() as Node3D
	var preferences := "user://training-ground-test-%d.cfg" % OS.get_process_id()
	(scene.get_node("OperatorUI") as MotionOperatorUI).preferences_path = preferences
	# Ray queries below skip voxel hits so legitimate soil cannot hide an
	# accidental new solid cap. Keep normal initialization for product consumers.
	root.add_child(scene)
	current_scene = scene
	var zone := scene.get_node("TerrainRoot/VoxelWorkZone") as VoxelWorkZone
	var ready := false
	for frame in 1200:
		if zone.readiness.is_ready(zone.initial_ticket):
			ready = true
			break
		await physics_frame
	_check(ready, "normal voxel initialization completes before scene teardown")
	await _physics_sync()
	var world := scene.get_node("TerrainRoot/TerrainWorld") as TerrainWorld
	var adapter := scene.get_node("TerrainRoot/Terrain3DAdapter") as Terrain3DAdapter
	var owner := world.get_node_or_null("TrainingGroundCollision")
	_check(owner != null, "training exterior collision owner exists")
	var native := adapter.get_node_or_null("Terrain3DNative") as Terrain3D
	_check(native != null and adapter.available, "native training surface initialized")
	if owner == null or native == null:
		await _finish(scene, preferences)
		return
	var runtime := (scene.get_node("ChassisMotionRoot") as TrackedChassisController)._jolt_runtime
	for point in [Vector2(-50, -20), Vector2(50, -20), Vector2(0, 50), Vector2(0, -50),
			Vector2(33, 0), Vector2(-33, 0), Vector2(17, 35), Vector2(-17, 35), Vector2(0, 42),
			Vector2(63, 0), Vector2(-63, 0)]:
		var hit := _ray(point)
		_check(not hit.is_empty(), "native visible exterior has collision at %s" % point)
		if hit.is_empty():
			continue
		_check(owner.owns_collider(hit.get("collider")), "exterior hit belongs to explicit training owner")
		var visual_y := native.data.get_height(Vector3(point.x, 0, point.y))
		_check(is_finite(visual_y) and absf(float(hit.position.y) - visual_y) < 0.025,
			"collision follows native height at %s" % point)
		_check(not runtime._accept_track_support_hit(hit.duplicate()).is_empty(), "suspension accepts exterior ground")
	# Both sides of each seam and the nearby driving apron have one grade.
	for point in [Vector2(-16.25, 24), Vector2(16.25, 24), Vector2(0, 7.75), Vector2(0, 40.25), Vector2(-21, 24), Vector2(21, 24)]:
		var height_pixel := native.data.get_pixel(Terrain3DRegion.TYPE_HEIGHT, Vector3(point.x, 0, point.y))
		_check(absf(height_pixel.r) < 0.001, "native seam/apron is level at %s" % point)
	_check(_ray(Vector2(200, 0)).is_empty(), "hidden foundation has no invisible collision")
	_check(_ray(Vector2(0, 16)).is_empty(), "native exterior never caps voxel excavation")
	var center := _ray(Vector2(-5, 0))
	_check(not center.is_empty() and not owner.owns_collider(center.get("collider")), "central ground keeps existing collision owner")
	# Exercise actual suspension outside the logical grid, not only admission.
	var outer_y := native.data.get_height(Vector3(50, 0, -20))
	runtime._body.global_position = Vector3(50, outer_y + 1.0, -20)
	runtime._body.linear_velocity = Vector3.ZERO
	runtime._body.angular_velocity = Vector3.ZERO
	for frame in 90:
		await physics_frame
	var support := runtime.get_post_step_snapshot()
	_check(bool(support.get("grounded", false)), "chassis settles on exterior ground")
	_check(int(support.get("track_support_source_counts", {}).get("training_exterior", 0)) > 0,
		"real track probes use the training exterior owner")
	_check(runtime._body.global_position.y > outer_y, "chassis does not fall through the exterior surface")

	var boundary := scene.get_node("TerrainRoot/VoxelWorkZoneBoundary") as VoxelWorkZoneBoundary
	_check(boundary.get_child_count() == 4, "four complete ground boundary lines")
	boundary.build_boundary()
	_check(boundary.get_child_count() == 4, "boundary rebuild does not duplicate markers")
	for marker in boundary.get_children():
		_check(marker is MeshInstance3D and marker.mesh is BoxMesh and marker.mesh.size.y <= 0.03,
			"boundary uses flat line geometry")
	_check(boundary.find_children("*", "CollisionObject3D", true, false).is_empty(), "boundary has no collision")

	_check(world.set_test_mode(true), "switch to visible foundation succeeds")
	await _physics_sync()
	var foundation := scene.get_node("TerrainRoot/FoundationGround") as MeshInstance3D
	var foundation_material := foundation.material_override as ShaderMaterial
	_check(foundation_material != null and foundation_material.get_shader_parameter("voxel_rect") == Vector4(-16, 8, 16, 40),
		"visible foundation excludes the same voxel footprint as collision")
	var foundation_hit := _ray(Vector2(200, 0))
	_check(foundation.visible and not foundation_hit.is_empty(), "visible outer foundation has collision")
	if not foundation_hit.is_empty():
		var expected_y := foundation.global_position.y + (foundation.mesh as BoxMesh).size.y * 0.5
		_check(absf(float(foundation_hit.position.y) - expected_y) < 0.001, "foundation collision matches mesh top")
		_check(owner.owns_collider(foundation_hit.get("collider")), "foundation has trusted owner")
		_check(not runtime._accept_track_support_hit(foundation_hit.duplicate()).is_empty(), "suspension accepts foundation")
	_check(_ray(Vector2(0, 16)).is_empty(), "foundation excludes voxel hole")
	_check(_ray(Vector2(0, 35)).is_empty(), "foundation excludes voxel extension beyond logical grid")
	_check(_ray(Vector2(400, 0)).is_empty(), "foundation collision does not extend past visible mesh")
	_check(world.set_test_mode(false), "restore native terrain")
	await _physics_sync()
	_check(_ray(Vector2(200, 0)).is_empty(), "restoring native retires foundation collision")
	_check(not _ray(Vector2(50, -20)).is_empty(), "restoring native reinstates exterior collision")
	var exterior_id: int = owner._native_body.get_instance_id()
	var imports := adapter.full_import_count
	world.enqueue_brush_for_test(world.terrain_state.next_brush_sequence(), Vector2.ZERO, 1.0, 0.1)
	world.step_fixed_for_test()
	_check(owner._native_body.get_instance_id() == exterior_id, "interior patches do not rebuild exterior support")
	world.enqueue_brush_for_test(world.terrain_state.next_brush_sequence(), Vector2(32, -20), 1.0, 0.2)
	world.step_fixed_for_test()
	await _physics_sync()
	_check(adapter.full_import_count == imports, "edge edits keep native incremental import behavior")
	_check(owner._native_body.get_instance_id() != exterior_id, "shared border edits refresh exterior seam")
	native = adapter.get_node("Terrain3DNative") as Terrain3D
	var edge_hit := _ray(Vector2(32.25, -20))
	_check(not edge_hit.is_empty() and absf(float(edge_hit.get("position", Vector3.INF).y) - native.data.get_height(Vector3(32.25, 0, -20))) < 0.025,
		"edited exterior border collision still matches native height")
	world.reset_for_test()
	await _physics_sync()
	_check(not _ray(Vector2(50, -20)).is_empty(), "reset keeps exterior support")
	# Optional map ownership must never trust training bodies.
	var map := Node3D.new()
	scene.add_child(map)
	runtime._static_map_root = map
	_check(runtime._accept_track_support_hit(_ray(Vector2(50, -20))).is_empty(), "static map rejects training support")
	runtime._static_map_root = null
	var hidden_world := TerrainWorld.new()
	hidden_world.visible = false
	scene.add_child(hidden_world)
	_check(hidden_world.training_ground_collision == null, "hidden optional-map training world has no exterior owner")
	hidden_world.free()
	await _finish(scene, preferences)


func _physics_sync() -> void:
	for frame in 4:
		await physics_frame
		await process_frame


func _ray(point: Vector2) -> Dictionary:
	var query := PhysicsRayQueryParameters3D.create(Vector3(point.x, 8, point.y), Vector3(point.x, -8, point.y), 1)
	query.collide_with_areas = false
	var excluded: Array[RID] = []
	for attempt in 32:
		query.exclude = excluded
		var hit := root.get_world_3d().direct_space_state.intersect_ray(query)
		if hit.is_empty():
			return {}
		var collider := hit.get("collider") as Node
		if collider == null or not collider.is_class("VoxelTerrain"):
			return hit
		excluded.append(hit.rid)
	return {}


func _check(value: bool, message: String) -> void:
	if not value:
		failures.append(message)
		push_error(message)


func _finish(scene: Node, preferences: String) -> void:
	scene.queue_free()
	await process_frame
	if FileAccess.file_exists(preferences):
		DirAccess.remove_absolute(preferences)
	print("training_ground_collision_test: ", "PASS" if failures.is_empty() else "FAIL")
	quit(0 if failures.is_empty() else 1)
