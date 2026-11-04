extends SceneTree

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(value: bool, message: String) -> void:
	if not value:
		failures.append(message)


func _run() -> void:
	# Exercise the product lifecycle with municipal-strip geometry without
	# requiring the optional art pack or a particular asynchronous load speed.
	var scene := load("res://scenes/main.tscn").instantiate() as Node3D
	scene.set_script(null)
	var map := Node3D.new()
	map.name = "StaticMap"
	scene.add_child(map)
	var zone := scene.get_node("TerrainRoot/VoxelWorkZone") as VoxelWorkZone
	zone.layout.configure_area(Vector3(0, 1.1, 0), Vector2(18, 5.55), 0.3)
	scene.get_node("TerrainRoot/Terrain3DAdapter").enabled = false
	scene.get_node("TerrainRoot/TerrainCollider").enabled = false
	scene.get_node("TerrainRoot/FoundationGround").free()
	scene.get_node("TerrainRoot/VoxelWorkZoneBoundary").free()
	var chassis := scene.get_node("ChassisMotionRoot") as TrackedChassisController
	chassis.static_map_driving = true
	chassis.map_spawn_position = Vector3(0, 1.1, 0)
	chassis.map_spawn_yaw_rad = PI * 0.5
	root.add_child(scene)
	current_scene = scene
	zone.set_physics_process(false)
	await process_frame
	await process_frame
	var session := scene.get_node("ProductSession") as ProductSession
	session.request_start()
	_check(zone.is_spawn_support_ready(Vector3(100, 1.1, 100)), "static ground outside margin bypasses voxel wait")
	_check(not zone.is_spawn_support_ready(Vector3(11, 1.1, 0)), "spawn outside soil still waits when margin overlaps")
	await _assert_held(chassis, "initial load")
	# A mesh/centre receipt alone must not release the chassis: require real
	# collision hits throughout the fixed spawn margin.
	zone.readiness.mark_meshed(zone.initial_ticket)
	zone.readiness.acknowledge_query(zone.initial_ticket)
	zone.terrain.collision_layer = 0
	await _assert_held(chassis, "receipt without collision coverage")
	zone.terrain.collision_layer = 1
	zone.set_physics_process(true)
	await _assert_released(chassis, zone, "initial load")
	for model_id in ["sy135", "sy135neo", "sy80u", "sy155w"]:
		zone.set_physics_process(false)
		var generation := zone.readiness.generation
		_check(session.request_model_switch(model_id), "switch accepted: " + model_id)
		_check(zone.readiness.generation > generation, "switch regenerated soil: " + model_id)
		session.request_start()
		await _assert_held(chassis, "model switch " + model_id)
		zone.set_physics_process(true)
		await _assert_released(chassis, zone, "model switch " + model_id)
	zone.set_physics_process(false)
	_check(session.request_reset(), "reset accepted")
	session.request_start()
	await _assert_held(chassis, "reset")
	# A newer model request supersedes the held runtime; an old readiness
	# receipt must not unfreeze the replacement body.
	_check(session.request_model_switch("sy135"), "pending switch accepted")
	_check(session.request_model_switch("sy135neo"), "pending replacement accepted")
	await _assert_held(chassis, "replacement while loading")
	zone.set_physics_process(true)
	await _assert_released(chassis, zone, "replacement while loading")
	_check(chassis.active_model_id == "sy135neo", "latest model wins")
	current_scene = null
	scene.queue_free()
	await process_frame
	await process_frame
	for message in failures:
		push_error(message)
	print("voxel_spawn_gate_test: %s" % ("PASS" if failures.is_empty() else "FAIL"))
	quit(0 if failures.is_empty() else 1)


func _assert_held(chassis: TrackedChassisController, label: String) -> void:
	var runtime := chassis._jolt_runtime
	_check(runtime != null, label + ": runtime configured")
	if runtime == null:
		return
	var body: RigidBody3D = runtime._body
	var origin := body.global_position
	_check(body.freeze, label + ": frozen before next physics tick")
	for frame in 20:
		await physics_frame
		_check(body.freeze, label + ": body stays frozen")
	_check(body.global_position.distance_to(origin) < 0.001, label + ": no fall during loading")


func _assert_released(chassis: TrackedChassisController, zone: VoxelWorkZone, label: String) -> void:
	var released := false
	for frame in 1200:
		await physics_frame
		if chassis._jolt_runtime != null and not chassis._jolt_runtime._body.freeze:
			released = true
			break
	_check(released, label + ": collision readiness releases body")
	_check(zone.is_spawn_support_ready(chassis.map_spawn_position), label + ": margin has voxel collision")
	if not released:
		return
	for frame in 90:
		await physics_frame
	_check(chassis.global_position.y >= chassis.map_spawn_position.y - 0.1,
		label + ": chassis did not sink below soil")
	_check(chassis._jolt_runtime.get_post_step_snapshot().get("grounded", false), label + ": supported after release")
