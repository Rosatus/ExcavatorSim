extends SceneTree
const Sampler := preload("res://scripts/tooth_clearance_sampler.gd")
const Overlay := preload("res://scripts/tooth_clearance_overlay.gd")
var failures: Array[String] = []
var prefs := "user://tooth-clearance-test-%s.cfg" % OS.get_process_id()

func _init() -> void:
	call_deferred("run")

func check(value: bool, message: String) -> void:
	if not value:
		failures.append(message)
		push_error(message)

func slab(parent: Node, name: String, position: Vector3, size: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = name
	body.position = position
	var collision := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	collision.shape = box
	body.add_child(collision)
	parent.add_child(body)
	return body

func fixture_checks() -> void:
	var fixture := Node3D.new()
	root.add_child(fixture)
	var map := Node3D.new()
	map.name = "StaticMap"
	fixture.add_child(map)
	var ground := slab(map, "Ground", Vector3(200, -0.5, 0), Vector3(20, 1, 20))
	var building := slab(map, "Building", Vector3(200, 4, 0), Vector3(3, 3, 3))
	var vehicle := slab(map, "Vehicle", Vector3(200, 7, 0), Vector3(3, 1, 3))
	var machine := slab(fixture, "Machine", Vector3(200, 9, 0), Vector3(3, 1, 3))
	await physics_frame
	await physics_frame
	var sampler := Sampler.new()
	sampler.configure(fixture)
	check(absf(sampler.height_at(Vector3(200, 2, 0))) < 0.001, "exclude building, vehicle and own machine above ground")
	check(not sampler.accepts_static_hit({"collider": building}), "building is not road")
	check(not sampler.accepts_static_hit({"collider": vehicle}), "vehicle is not road")
	check(not sampler.accepts_static_hit({"collider": machine}), "machine is not road")
	check(is_nan(sampler.height_at(Vector3(300, 2, 0))), "missing ground stays unknown")
	ground.rotation.z = deg_to_rad(10)
	await physics_frame
	await physics_frame
	var y := sampler.height_at(Vector3(202, 5, 0))
	var expected := -0.5 + 2.0 * tan(deg_to_rad(10)) + 0.5 / cos(deg_to_rad(10))
	check(absf(y - expected) < 0.01, "slope query measures vertical intersection")
	var road := Node3D.new()
	road.name = "SplineMeshComponent_1_Landscape#road_1Lane"
	map.add_child(road)
	slab(road, "RoadSurface", Vector3(210, 2, 0), Vector3(2, 0.2, 2))
	await physics_frame
	await physics_frame
	check(absf(sampler.height_at(Vector3(210, 3, 0)) - 2.1) < 0.01, "authored static road surface accepted")
	fixture.free()
	check(is_nan(sampler.height_at(Vector3(200, 2, 0))), "retired map cannot return cached height")

func run() -> void:
	await fixture_checks()
	var reading := Sampler.reading(Vector3(1, 2.42, 3), 2.0)
	check(reading.valid and absf(reading.distance - 0.42) < 0.00001 and reading.surface == Vector3(1, 2, 3), "flat vertical distance")
	reading = Sampler.reading(Vector3(1, 1.88, 3), 2.0)
	check(reading.state == "入土" and absf(reading.distance + 0.12) < 0.00001, "signed burial depth")
	check(not Sampler.reading(Vector3.ZERO, NAN).valid, "invalid surface has no fabricated value")
	for resolution in [Vector2(1280, 720), Vector2(1920, 1080)]:
		var a: Vector2 = resolution * Vector2(0.5, 0.3)
		var b: Vector2 = resolution * Vector2(0.5, 0.7)
		var rect := Overlay.label_rect(a, b, resolution)
		check(rect.size == Overlay.CARD_SIZE and Rect2(Vector2.ZERO, resolution).encloses(rect), "label fits " + str(resolution))
		check(not rect.has_point(a) and not rect.has_point(b), "label avoids endpoints")
	root.get_node("MapCatalog").active_map_id = "training"
	root.get_node("MapCatalog").retained_model_id = "sy135"
	var scene := load("res://scenes/main.tscn").instantiate() as Node3D
	scene.get_node("OperatorUI").preferences_path = prefs
	root.add_child(scene)
	current_scene = scene
	await process_frame
	var ui := scene.get_node("OperatorUI") as MotionOperatorUI
	var overlay = ui.get_control_for_test("clearance_overlay")
	var toggle := ui.get_control_for_test("clearance_toggle") as CheckButton
	check(not toggle.button_pressed and not overlay.enabled and not overlay.is_processing(), "default off does no sampling")
	toggle.button_pressed = true
	var saved := ConfigFile.new()
	saved.load(prefs)
	check(saved.get_value("ui", "tooth_clearance", false), "toggle persists")
	check(overlay.mouse_filter == Control.MOUSE_FILTER_IGNORE and overlay.focus_mode == Control.FOCUS_NONE, "overlay never captures input")
	var zone := scene.get_node("TerrainRoot/VoxelWorkZone") as VoxelWorkZone
	var center := zone.layout.ORIGIN_WORLD
	for i in 600:
		await physics_frame
		if is_finite(overlay.sampler.height_at(center)):
			break
	check(absf(overlay.sampler.height_at(center)) < 0.03, "live SDF initial surface")
	var tool := zone.get_voxel_tool()
	tool.channel = VoxelBuffer.CHANNEL_SDF
	tool.mode = VoxelTool.MODE_REMOVE
	tool.do_sphere(zone.layout.world_to_voxel(center, zone.voxel_scale_m), 1.0 / zone.voxel_scale_m)
	check(overlay.sampler.height_at(center) < -0.8, "excavation reflected immediately without stale collision")
	tool.mode = VoxelTool.MODE_ADD
	tool.do_sphere(zone.layout.world_to_voxel(center, zone.voxel_scale_m), 0.6 / zone.voxel_scale_m)
	check(overlay.sampler.height_at(center) > 0.4, "deposited soil raises measured surface")
	var measured_start := Time.get_ticks_usec()
	for i in 100:
		overlay.sampler.height_at(center)
	print("CLEARANCE_SAMPLE_MEAN_US=", (Time.get_ticks_usec() - measured_start) / 100.0)
	var tooth: Variant = overlay._tooth()
	check(tooth is Vector3, "actual SY135 cutting center resolved")
	var presentation := scene.get_node("MotionPresentation") as MotionPresentation
	check(presentation.set_attachment_context(null, {}, "test-empty-coupler"), "select tool without cutting contract")
	check(overlay.snapshot.is_empty() and overlay._tooth() == null, "missing tool never borrows native bucket geometry")
	presentation.clear_attachment_context()
	check(overlay._tooth() is Vector3, "restoring native bucket resolves its own geometry")
	var mount := Node3D.new()
	scene.add_child(mount)
	mount.position = Vector3(3, 4, 5)
	mount.reset_physics_interpolation()
	var contract := presentation.get_soil_contract()
	check(presentation.set_attachment_context(mount, contract, "test-bucket"), "valid attachment context")
	var center_values: Array = contract.proxies.cutting_edge.center_godot
	var expected_tooth := mount.global_transform * Vector3(center_values[0], center_values[1], center_values[2])
	check((overlay._tooth() as Vector3).is_equal_approx(expected_tooth), "attachment cutting edge follows its actual frame")
	presentation.clear_attachment_context()
	mount.queue_free()
	paused = true
	for mode in ["demo", "can", "simulation"]:
		OS.set_environment("EXCAVATOR_LAUNCHER_MODE", mode)
		overlay._process(0.016)
		check(overlay.snapshot.has("valid") and overlay.is_processing(), "paused mode independent overlay " + mode)
	OS.unset_environment("EXCAVATOR_LAUNCHER_MODE")
	var before: int = overlay.sampler.queries
	toggle.button_pressed = false
	await process_frame
	check(overlay.sampler.queries == before and overlay.snapshot.is_empty(), "disabled clears and stops queries")
	toggle.button_pressed = true
	for variant in ["industrial", "sany", "debug"]:
		ui.set_ui_theme_for_test(variant)
		check((ui.get_control_for_test("clearance_toggle") as CheckButton).button_pressed, "theme rebuild preserves setting")
	overlay.invalidate()
	check(overlay.snapshot.is_empty() and not overlay._projected, "model/attachment invalidation clears display immediately")
	# A disabled overlay still exercises the existing native reset teardown;
	# native VoxelTerrain debug-body warnings are recorded separately.
	overlay.set_enabled(false)
	print("CLEARANCE_RESET_BEGIN_OVERLAY_DISABLED")
	zone.reset_zone()
	check(is_nan(overlay.sampler.height_at(center)), "reset never borrows old surface")
	paused = false
	for i in 600:
		await physics_frame
		if is_finite(overlay.sampler.height_at(center)):
			break
	check(absf(overlay.sampler.height_at(center)) < 0.03, "reset recovers fresh SDF")
	print("CLEARANCE_RESET_END")
	overlay.set_enabled(true)
	var session := scene.get_node("ProductSession") as ProductSession
	check(session.request_model_switch("sy135neo"), "model replacement requested")
	for i in 12:
		await process_frame
		await physics_frame
	check(presentation.get_active_model_id() == "sy135neo" and overlay._tooth() is Vector3 and overlay._identity.begins_with("sy135neo|"), "model change refreshes cutting geometry")
	# Projection does not clamp offscreen/behind-camera targets to the edge.
	var camera := Camera3D.new()
	scene.add_child(camera)
	camera.position = Vector3(0, 3, 10)
	camera.look_at(Vector3.ZERO)
	root.size = Vector2i(1280, 720)
	overlay.size = Vector2(1280, 720)
	overlay.set_process(false)
	overlay.snapshot = Sampler.reading(Vector3(0, 2, 0), 0)
	overlay._project(camera)
	check(overlay._projected and overlay._ring.size() == 49, "visible target produces ruler/ring/card")
	overlay.queue_redraw()
	await process_frame
	overlay.snapshot = Sampler.reading(Vector3(0, 2, 20), 0)
	overlay._project(camera)
	check(not overlay._projected, "behind camera hidden")
	overlay.snapshot = Sampler.reading(Vector3(1000, 2, 0), 0)
	overlay._project(camera)
	check(not overlay._projected, "offscreen target hidden")
	print("CLEARANCE_SCENE_RETIRE")
	scene.queue_free()
	await process_frame
	await process_frame
	# Recreate to verify saved default and scene ownership, not just config text.
	var next := load("res://scenes/main.tscn").instantiate() as Node3D
	next.get_node("OperatorUI").preferences_path = prefs
	root.add_child(next)
	current_scene = next
	await process_frame
	var next_ui := next.get_node("OperatorUI") as MotionOperatorUI
	check((next_ui.get_control_for_test("clearance_toggle") as CheckButton).button_pressed, "reopen restores choice")
	print("CLEARANCE_REOPEN_VERIFIED")
	next.queue_free()
	await process_frame
	await process_frame
	DirAccess.remove_absolute(ProjectSettings.globalize_path(prefs))
	if failures.is_empty():
		print("TOOTH_CLEARANCE_TEST_PASSED")
	quit(0 if failures.is_empty() else 1)
