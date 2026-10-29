extends SceneTree

func _init() -> void:
	call_deferred("run")

func run() -> void:
	var model := "sy135"
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--model="):
			model = arg.trim_prefix("--model=")
	root.get_node("MapCatalog").active_map_id = "training"
	root.get_node("MapCatalog").retained_model_id = model
	var scene := load("res://scenes/main.tscn").instantiate() as Node3D
	scene.get_node("OperatorUI").preferences_path = "user://sector-short-unused.cfg"
	root.add_child(scene)
	current_scene = scene
	var session := scene.get_node("ProductSession") as ProductSession
	var chassis := scene.get_node("ChassisMotionRoot") as TrackedChassisController
	await process_frame
	session.request_start()
	session.request_simple_digging(not "--normal" in OS.get_cmdline_user_args())
	for i in 180:
		session.set_focused(true)
		await physics_frame
	session.request_bucket_ground_mode("normal")
	# Fixture placement only, before the job. Production never teleports.
	var spawn: Transform3D = chassis.peek_runtime_snapshot().body_transform
	spawn.origin.z = 18.0
	chassis._jolt_runtime.reset(spawn)
	for i in 90:
		session.set_focused(true)
		await physics_frame
	var ctx := chassis._surface_context(1.0 / 60)
	var presentation := scene.get_node("MotionPresentation") as MotionPresentation
	var sampler := DtmSurfaceSampler.new()
	sampler.zone = scene.get_node("TerrainRoot/VoxelWorkZone")
	var direction := ctx.horizontal
	var side := Vector3.UP.cross(direction)
	var retreat := "--retreat" in OS.get_cmdline_user_args()
	var center := ctx.bucket_ref_world + direction * (-0.5 if retreat else (0.35 if model == "sy155w" else -0.35)) + side * 0.22
	var height := sampler.height_at(Vector2(center.x, center.z))
	print("SECTOR_START ", model, " tooth=", ctx.bucket_ref_world, " actual=", DtmModel.bucket_state(presentation), " height=", height, " body=", ctx.chassis_transform.origin)
	if not is_finite(height):
		quit(1)
		return
	# A shallow, two-direction training strip. Finish the whole small task,
	# rather than timing out a large excavation and calling that acceptance.
	var xml := '<LandXML><Units><Metric linearUnit="meter"/></Units><Surfaces><Surface name="短时扇区切削"><Definition surfType="TIN"><Pnts>'
	for i in 4:
		var offsets := [Vector2(-0.5, -0.12), Vector2(0.5, -0.12), Vector2(0.5, 0.12), Vector2(-0.5, 0.12)]
		var p: Vector3 = center + side * offsets[i].x + direction * offsets[i].y
		xml += '<P id="%d">%.6f %.6f %.6f</P>' % [i+1, p.z, p.x, height - 0.16]
	xml += '</Pnts><Faces><F>1 2 3</F><F>1 3 4</F></Faces></Definition></Surface></Surfaces></LandXML>'
	var parsed := LandXmlSurface.parse(xml)
	var surface: LandXmlSurface = parsed.surfaces[0]
	surface.translation = Vector3(surface.source_origin.e, surface.source_origin.h, surface.source_origin.n)
	var width: float = DtmModel.bucket_state(presentation).width
	var reach := (ctx.bucket_ref_world - ctx.chassis_transform.origin).dot(ctx.horizontal)
	var legacy := SurfaceJobPlanner.build(surface, sampler.height_at, ctx.chassis_transform.origin, ctx.horizontal, width, reach)
	var legacy_travel := 0.0
	var legacy_transfers := 0
	var legacy_position := ctx.chassis_transform.origin
	if String(legacy.error).is_empty():
		for station in legacy.stations:
			var distance: float = Vector2(station.position.x - legacy_position.x, station.position.z - legacy_position.z).length()
			if distance > 0.05:
				legacy_transfers += 1
				legacy_travel += distance
			legacy_position = station.position
	if not chassis.start_surface_job(surface, sampler):
		push_error("SECTOR_START_FAILED " + chassis.surface_job.reason)
		quit(1)
		return
	var previous := ""
	var max_local := 0.0
	var start_local := presentation.get_local_axis_state_for_test()
	var start_swing := float(ctx.joint_positions.swing_joint)
	var max_swing := 0.0
	var maximum_geometry_error := 0.0
	for i in 7200:
		session.set_focused(true)
		await physics_frame
		var job := chassis.surface_job
		ctx = chassis._surface_context(1.0 / 60)
		maximum_geometry_error = maxf(maximum_geometry_error, ctx.bucket_ref_world.distance_to(DtmModel.bucket_state(presentation).tooth))
		max_swing = maxf(max_swing, absf(float(ctx.joint_positions.swing_joint) - start_swing))
		for id in start_local:
			max_local = maxf(max_local, absf(float(presentation.get_local_axis_state_for_test()[id].angle_deg) - float(start_local[id].angle_deg)))
		var phase := "%s:%s" % [job.state, job.station_index]
		if previous != phase or i % 600 == 0:
			print("SECTOR_PHASE ", i, " ", phase, " tooth=", ctx.bucket_ref_world, " goal=", job.goal, " reason=", job.reason)
			previous = phase
		if not job.active():
			break
	var result := chassis.surface_job.snapshot()
	var passed: bool = result.state == "completed" and result.transfers == (1 if retreat else 0) and result.travel_m < (1.0 if retreat else 0.15) and max_swing > 0.01 and maximum_geometry_error < 0.02
	passed = passed and (start_local.is_empty() or max_local > 0.1)
	if not retreat:
		passed = passed and legacy_transfers > result.transfers and legacy_travel > result.travel_m
	print("SECTOR_BASELINE old_planned_transfers=", legacy_transfers, " old_planned_m=", legacy_travel, " task_area_m2=0.24")
	print("SECTOR_RESULT ", model, " ", result, " local_deg=", max_local, " swing=", max_swing, " geometry_error=", maximum_geometry_error, " pass=", passed)
	scene.queue_free()
	await process_frame
	quit(0 if passed else 1)
