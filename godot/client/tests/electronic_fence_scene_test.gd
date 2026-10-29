extends SceneTree
var failures: Array[String] = []

func _init() -> void:
	call_deferred("run")

func check(value: bool, label: String) -> void:
	if not value:
		failures.append(label)

func run() -> void:
	var catalog := root.get_node("MapCatalog")
	catalog.retained_model_id = "sy135"
	var scene := load("res://scenes/main.tscn").instantiate() as Node3D
	scene.get_node("OperatorUI").preferences_path = "user://fence_scene_ui_test.cfg"
	scene.get_node("ElectronicFence").config_path = "user://fence_scene_test.cfg"
	root.add_child(scene)
	current_scene = scene
	for i in 8:
		await physics_frame
		await process_frame
	var fence := scene.get_node("ElectronicFence")
	var ui := scene.get_node("OperatorUI") as MotionOperatorUI
	var controller := scene.get_node("ChassisMotionRoot") as TrackedChassisController
	check(not fence.enabled, "scene startup disables fence")
	check(controller._jolt_runtime != null, "production Jolt writer available")
	fence.config.high_on = true
	fence.config.deep_on = false
	fence.config.side_on = false
	fence.config.block = true
	fence.capture_limit("high")
	check(fence.set_enabled(true), "production fence can enable")
	controller.set_test_input_focus_bypass_for_test(true)
	# Exercise the actual shared acceptance hook even in passthrough mode.
	var runtime: JoltChassisTrackRuntime = controller._jolt_runtime
	runtime.set_bucket_ground_mode(BucketGroundInteractionMode.PASSTHROUGH)
	runtime.set_physics_process(false)
	runtime.set_enabled(true)
	runtime._body.freeze = true
	runtime._articulation.set_commands(Vector4.ZERO)
	runtime._update_joint_actuators(1.0 / 60)
	for i in 25:
		runtime.set_equipment_commands(Vector4(0, 1, 0, 0), 1000 + i)
		runtime._update_joint_actuators(1.0 / 60)
		var frames: Dictionary = runtime._articulation.accepted_frames()
		var actual: Vector3 = fence._frames_clearance(frames, frames, fence.boxes(), fence.datum())
		check(actual.x >= -0.002, "passthrough cannot bypass fence at tick %d" % i)
	var event := InputEventKey.new()
	event.keycode = KEY_SEMICOLON
	event.pressed = true
	ui._input(event)
	check(ui._fence_dashboard.visible and not paused, "semicolon opens non-modal floating fence")
	check(ui._fence_dashboard.get_parent() == ui, "dashboard is outside advanced menu")
	for resolution in [Vector2i(1280, 720), Vector2i(1920, 1080)]:
		root.size = resolution
		root.content_scale_size = resolution
		await process_frame
		ui._fence_dashboard.layout_dashboard()
		var rect: Rect2 = ui._fence_dashboard.get_rect()
		check(rect.position.x >= 0 and rect.end.x <= resolution.x and rect.end.y <= resolution.y, "floating panel fits viewport")
	ui._input(event)
	check(not ui._fence_dashboard.visible and fence.enabled, "semicolon hides UI without disabling fence")
	ui._input(event)
	event.keycode = KEY_ESCAPE
	event.pressed = true
	ui._input(event)
	await process_frame
	check(paused and fence.can_process(), "preview remains active in paused menu")
	check(not ui._fence_dashboard.visible, "main menu temporarily hides floating panel")
	var panels := ui.find_children("", "VBoxContainer", true, false)
	var found := false
	for panel in panels:
		if panel.get_script() == load("res://scripts/electronic_fence_panel.gd"):
			found = true
	check(found, "fence controls are in production dashboard")
	check(fence._view.hud != null and fence._view.alarm.stream != null, "alarm and driving HUD constructed")
	paused = false
	scene.queue_free()
	await process_frame
	for file in ["user://fence_scene_ui_test.cfg", "user://fence_scene_test.cfg"]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(file))
	for failure in failures:
		printerr(failure)
	print("ELECTRONIC_FENCE_SCENE_TEST_" + ("PASS" if failures.is_empty() else "FAIL"))
	quit(0 if failures.is_empty() else 1)
