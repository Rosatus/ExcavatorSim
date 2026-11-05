extends "res://tests/voxel_excavation_authority_test.gd"

const Profile = preload("res://scripts/earthwork_terrain_profile.gd")


func _run() -> void:
	var failures: Array[String] = []
	var catalog = root.get_node("MapCatalog")
	_expect(catalog.active_map_id == "training", "default map remains training", failures)
	_expect(catalog.map_available("earthwork"), "earthwork ships without optional packs", failures)
	catalog.active_map_id = "earthwork"
	catalog.retained_model_id = "sy135"
	var scene = load("res://scenes/main.tscn").instantiate()
	root.add_child(scene)
	current_scene = scene
	var zone = scene.get_node("TerrainRoot/VoxelWorkZone")
	_expect(zone.terrain != null, "earthwork creates native voxel terrain", failures)
	if zone.terrain == null:
		await _finish_earthwork(failures)
		return
	_expect(await _wait_initial_ready(zone), "earthwork initial collision is ready", failures)
	if not zone.readiness.is_ready(zone.initial_ticket):
		print("EARTHWORK_NOT_READY ", zone.get_status_snapshot())
		await _finish_earthwork(failures)
		return
	var ground = scene.get_node("StaticMap/Ground")
	_expect(scene.get_node("StaticMap").get_script() != null, "map dressing script loads", failures)
	_expect(scene.get_node("StaticMap/Dressing").get_child_count() > 10, "road and worksite cues are built", failures)
	_expect(ground is Terrain3D and ground.excavation_enabled, "exterior is Terrain3D with the voxel hole enabled", failures)
	_expect(zone.layout.SIZE_WORLD_M.is_equal_approx(Vector3(80, 16, 80)), "independent 80m zone includes raised soil", failures)
	_expect(scene.get_node("WorldEnvironment") is Sky3D, "product Sky3D remains active", failures)
	_expect(scene.find_children("*", "WorldEnvironment", true, false).size() == 1, "only one runtime sky exists", failures)
	_expect(not scene.get_node("TerrainRoot/TerrainCollider").enabled, "training collisions remain disabled", failures)
	var selector = scene.get_node("OperatorUI").get_control_for_test("map_selector")
	_expect(selector.get_item_metadata(selector.selected) == "earthwork", "menu reflects the new map", failures)
	_expect(selector.get_item_text(selector.selected).contains("修坡场"), "new map is distinct from legacy construction", failures)
	var spawn: Vector3 = scene.get_node("StaticMap/WorkArea/SpawnPoint").global_position
	for frame in 180:
		if zone.is_spawn_support_ready(spawn):
			break
		await physics_frame
	_expect(zone.is_spawn_support_ready(spawn), "spawn margin has current native voxel coverage", failures)
	# Include the full machinery corridor width, both slope segments and the top.
	for p in [Vector2.ZERO, Vector2(-10, -8.5), Vector2(10, -10), Vector2(-31, -28),
			Vector2(-20, 21.5), Vector2(0, 26.5), Vector2(16, 24), Vector2(20, 12),
			Vector2(-14, 11), Vector2(-23.75, 2), Vector2(29.25, 4)]:
		var hit := _earthwork_ray(p)
		if hit.is_empty() or hit.get("collider") != zone.terrain:
			print("EARTHWORK_RAY ", p, " hit=", hit)
		_expect(not hit.is_empty() and hit.get("collider") == zone.terrain,
			"voxel owns surface at %s" % p, failures)
		if not hit.is_empty():
			_expect(absf(hit.position.y - Profile.surface_height_m(p.x, p.y)) < 0.16,
				"native collision matches designed grade at %s" % p, failures)
	# Half-open visual ownership and native heightmap hole expansion must share
	# support at both sides of every edge, including the four corners.
	for tangent in [-39.5, -30.0, 0.0, 30.0, 39.5]:
		for offset in [-1.1, -0.3, -0.05, 0.0, 0.05, 0.3, 1.1]:
			for p in [Vector2(-40 + offset, tangent), Vector2(40 + offset, tangent),
					Vector2(tangent, -40 + offset), Vector2(tangent, 40 + offset)]:
				var hit := _earthwork_ray(p)
				_expect(not hit.is_empty() and absf(hit.position.y) < 0.16,
					"continuous seam support at %s" % p, failures)
	for p in [Vector2(80, 0), Vector2(-80, 0), Vector2(0, 80), Vector2(0, -80)]:
		var hit := _earthwork_ray(p)
		_expect(not hit.is_empty() and hit.get("rid", RID()) == ground.collision.get_rid(),
			"native Terrain3D supports exterior at %s" % p, failures)
	print("EARTHWORK_STAGE geometry/seams complete")
	var excavation = scene.get_node("TerrainRoot/ExcavationWorld")
	_expect(excavation.is_soil_runtime_ready(), "product excavation is enabled", failures)
	# Isolate deterministic bucket transactions from the live operator loop.
	excavation.automatic_soil_enabled = false
	var contract := SoilContractDescriptor.load_for_model("sy135").to_dictionary()
	var authority := Authority.new()
	authority.set_diagnostics_enabled(true)
	_expect(authority.configure(zone, contract, zone.readiness.generation), "SY135 soil authority configures", failures)
	var edge_offset: Array = contract["proxies"]["cutting_edge"]["center_godot"]
	var mass_before := 0
	for pass_index in 2:
		var x := -17.0 + float(pass_index) * 1.4
		var surface := Profile.surface_height_m(x, -10.0)
		var excess_samples := _excess_soil_samples(zone, Vector2(x, -10.0))
		_expect(not excess_samples.is_empty(), "grading face contains real soil above its target plane", failures)
		# Place the actual cutting edge on the face, not the bucket pivot:
		# unlike flat ground, a 1.2m horizontal offset changes slope height.
		var pose := _pose(contract, Vector3(x - float(edge_offset[0]),
			_bucket_origin_y(contract, surface - 0.08), -10.0 - float(edge_offset[2])),
			Vector3(0, -0.08, 0.12), "earthwork-slope-%d" % pass_index)
		var submitted := authority.submit_pose(pose, _identity(zone.readiness.generation, 10 + pass_index, 1 + pass_index))
		var result := authority.flush_for_test()
		print("EARTHWORK_CUT ", pass_index, " accepted=", submitted.get("accepted", false),
			" reason=", submitted.get("reason", ""), " changed=", result.get("changed", false))
		_expect(bool(submitted.get("accepted", false)) and bool(result.get("changed", false)),
			"slope bucket pass %d modifies native soil" % pass_index, failures)
		var transaction: Dictionary = result.get("transaction", {})
		_expect(transaction.get("pre_sdf_digest", "") != transaction.get("post_sdf_digest", ""),
			"slope pass changes the sampled SDF", failures)
		var cleared_excess := 0
		var voxel_tool = zone.get_voxel_tool()
		voxel_tool.channel = VoxelBuffer.CHANNEL_SDF
		for sample in excess_samples:
			if voxel_tool.get_voxel_f(sample) >= 0.0:
				cleared_excess += 1
		_expect(cleared_excess > 0, "bucket removes initial protruding soil above the target slope", failures)
		mass_before = int(authority.get_payload_snapshot().get("bucket_mass_q", 0))
		_expect(mass_before > 0, "slope cuts credit bucket mass", failures)
		_expect(await _wait_authority_ready(authority, zone, Vector3(x, surface, -10.0)),
			"changed slope collision becomes ready", failures)
	var dump_pose := _dump_pose(contract, Vector3(-10, 1.0, -24), "earthwork-dump")
	for tick in 3:
		authority.submit_pose(dump_pose, _identity(zone.readiness.generation, 20 + tick, 3 + tick), 0.06)
	for tick in 8:
		authority.step_fixed(0.05)
		authority.flush_for_test()
	_expect(int(authority.get_status_snapshot().get("operation_counts", {}).get("deposit", 0)) > 0,
		"dump creates stable voxel soil", failures)
	_expect(int(authority.get_payload_snapshot().get("bucket_mass_q", 0)) < mass_before,
		"dump debits bucket inventory", failures)
	_expect(int(authority.get_payload_snapshot().get("conservation_error_q", 1)) == 0,
		"cut/dump conserves soil accounting", failures)
	authority.clear()
	var generation: int = zone.readiness.generation
	var session = scene.get_node("ProductSession")
	_expect(session.request_reset(), "product reset accepts earthwork", failures)
	_expect(await _wait_initial_ready(zone), "reset rebuilds collision", failures)
	_expect(zone.readiness.generation > generation, "reset retires old generation", failures)
	for p in [Vector2(-17, -10.0), Vector2(-15.6, -10.0), Vector2(-10, -24), Vector2.ZERO]:
		var hit := _earthwork_ray(p)
		_expect(not hit.is_empty() and absf(hit.position.y - Profile.surface_height_m(p.x, p.y)) < 0.16,
			"reset restores designed surface at %s" % p, failures)
	print("EARTHWORK_STAGE cut/dump/reset complete")
	var chassis = scene.get_node("ChassisMotionRoot")
	chassis.set_test_input_focus_bypass_for_test(true)
	chassis.set_commands_for_test(0, 0)
	excavation.automatic_soil_enabled = true
	_expect(session.request_start(), "resume after reset", failures)
	for frame in 120:
		await physics_frame
	var snapshot: Dictionary = chassis._jolt_runtime.get_post_step_snapshot()
	print("EARTHWORK_CHASSIS spawn_pending=", chassis.get_status_snapshot().get("spawn_support_pending"),
		" support=", snapshot.get("track_support_source_counts", {}))
	_expect(int(snapshot.get("track_support_source_counts", {}).get("voxel_terrain", 0)) > 0,
		"real SY135 tracks use earthwork voxel support", failures)
	_expect(chassis.global_position.y > -0.5, "SY135 does not fall through spawn", failures)
	var automatic_authority = excavation._voxel_authority
	var automatic_mass_before := int(automatic_authority.get_payload_snapshot().get("bucket_mass_q", 0))
	chassis.set_equipment_commands_for_test(Vector4(0, -1, 0, 0))
	for frame in 120:
		await physics_frame
	chassis.set_equipment_commands_for_test(Vector4.ZERO)
	_expect(int(automatic_authority.get_payload_snapshot().get("bucket_mass_q", 0)) > automatic_mass_before,
		"operator boom command reaches automatic soil path", failures)
	_expect(catalog.select_map("training", "sy135"), "return to training succeeds", failures)
	await process_frame
	await process_frame
	var training_zone = current_scene.get_node("TerrainRoot/VoxelWorkZone")
	_expect(training_zone.layout.ORIGIN_WORLD == WorkZoneConfig.ORIGIN_WORLD, "training origin stays unchanged", failures)
	_expect(training_zone.layout.SIZE_WORLD_M == WorkZoneConfig.SIZE_WORLD_M, "training dimensions stay unchanged", failures)
	_expect(current_scene.get_node_or_null("StaticMap") == null, "earthwork ground is removed on switching", failures)
	_expect(current_scene.get_node("ProductSession").active_model_id == "sy135", "map switching retains SY135", failures)
	await _finish_earthwork(failures)


func _earthwork_ray(p: Vector2) -> Dictionary:
	var query := PhysicsRayQueryParameters3D.create(Vector3(p.x, 30, p.y), Vector3(p.x, -10, p.y), 1)
	return root.get_world_3d().direct_space_state.intersect_ray(query)


func _excess_soil_samples(zone: VoxelWorkZone, center: Vector2) -> Array[Vector3i]:
	var samples: Array[Vector3i] = []
	var scale_m: float = zone.voxel_scale_m
	var tool = zone.get_voxel_tool()
	tool.channel = VoxelBuffer.CHANNEL_SDF
	for ix in range(roundi((center.x - 0.5) / scale_m), roundi((center.x + 0.5) / scale_m) + 1):
		for iz in range(roundi((center.y - 0.25) / scale_m), roundi((center.y + 0.75) / scale_m) + 1):
			var x := ix * scale_m
			var z := iz * scale_m
			var lower := ceili((Profile.target_surface_height_m(x, z) + 0.15) / scale_m)
			var upper := floori((Profile.surface_height_m(x, z) - 0.05) / scale_m)
			for iy in range(lower, upper + 1):
				var point := Vector3i(ix, iy, iz)
				if tool.get_voxel_f(point) < 0.0:
					samples.append(point)
	return samples


func _finish_earthwork(failures: Array[String]) -> void:
	current_scene.queue_free()
	await process_frame
	await process_frame
	for failure in failures:
		push_error(failure)
	print("earthwork_map_test: ", "PASS" if failures.is_empty() else "FAIL", " ", failures)
	quit(0 if failures.is_empty() else 1)
