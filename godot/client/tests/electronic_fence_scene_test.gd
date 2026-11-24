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
		var actual: Vector4 = fence._frames_clearance(frames, frames, fence.boxes(), fence.datum())
		check(actual.x >= -0.002, "passthrough cannot bypass fence at tick %d" % i)
	var event := InputEventKey.new()
	event.keycode = KEY_SEMICOLON
	event.pressed = true
	ui._input(event)
	check(ui._fence_dashboard.visible and not paused, "semicolon opens non-modal floating fence")
	check(ui._fence_dashboard.get_parent() == ui, "dashboard is outside advanced menu")
	await verify_ui(ui, fence)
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

func verify_ui(ui: MotionOperatorUI, fence: Node) -> void:
	var dashboard: PanelContainer = ui._fence_dashboard
	var panel: VBoxContainer = dashboard.controls
	var display := preload("res://scripts/electronic_fence_ui.gd")
	check(panel.cards.size() == 4, "four stable boundary cards")
	check(display.formatted(NAN) == "—" and display.formatted(INF) == "—", "missing readings never masquerade as zero")
	check(display.formatted(-0.125) == "-0.125 m" and display.formatted(0.125, true) == "0.1°", "signed margins retain independent units")
	check(display.formatted(-0.00001) == "0.000 m", "rounded zero has no misleading minus sign")
	# Failed quick toggles must not create a wall or turn a restriction on.
	fence.config.wall_valid = false
	fence.config.side_on = false
	panel.checks.side_on.button_pressed = true
	check(not fence.config.side_on and not panel.checks.side_on.button_pressed, "HUD refuses an unset wall even with master enabled")
	check("尚未设置" in panel.enable_feedback.text, "quick-toggle failure is immediate")
	var saved: Dictionary = fence.config.duplicate(true)
	var current: Dictionary = fence.get_measurements()
	var highest: float = fence.bottom_point().y + float(current.high_m)
	for sample in [[1.0, "安全"], [0.1, "接近"], [0.0, "触界"], [-0.125, "越界"]]:
		fence.config.high = highest + float(sample[0])
		fence._process(0.11)
		panel.refresh()
		check(panel.cards.high.badge.text == sample[1], "live boundary state " + sample[1])
		check(panel.cards.high.metric.text.begins_with(display.formatted(float(sample[0]))), "HUD margin comes from real outline " + sample[1])
		check(panel.cards.high.badge.get_theme_color("font_color") == display.color(sample[1]), "theme-invariant semantic color " + sample[1])
	fence.config = saved
	# Switching modes cancels a preview and discards numeric edits transactionally.
	panel.select_boundary("side")
	fence.sample_wall()
	check(not fence.draft_wall.is_empty(), "real front-wall preview exists")
	panel.refresh()
	check("待确认" in panel.cards.side.detail.text and display.FOCUS != display.PREVIEW, "unconfirmed preview is distinct from selected committed boundary")
	panel.values.angle_start.value = 217
	dashboard.set_hud_mode(true)
	check(fence.draft_wall.is_empty() and fence.markers.is_empty(), "mode switch cancels unconfirmed preview")
	check(not is_equal_approx(float(fence.config.angle_start), 217) and is_equal_approx(float(panel.values.angle_start.value), float(fence.config.angle_start)), "mode switch discards unapplied editor values")
	check(fence.enabled and panel.compact, "HUD switch preserves active protection")
	check(panel._mode.visible == false and panel._instrument.visible, "HUD keeps the monitor and hides mode editing")
	var prefs := ConfigFile.new()
	prefs.load(ui.preferences_path)
	check(prefs.get_value("ui", "fence_hud_mode", false) == true, "HUD preference persisted without protection enablement")
	var native_router := ControllerInputRouter.instance()
	dashboard.set_hud_mode(false)
	panel.select_boundary("angle")
	var edit: LineEdit = panel.values.angle_start.get_line_edit()
	edit.grab_focus()
	await process_frame
	check(native_router.is_suspended(), "numeric edit suspends motion source without pausing physics")
	Input.action_press("operator_assist")
	await physics_frame
	await process_frame
	check(not ui._chassis.is_assist_menu_open(), "native assist shortcut cannot steal a numeric edit")
	Input.action_release("operator_assist")
	var shortcut := InputEventKey.new()
	shortcut.keycode = KEY_P
	shortcut.pressed = true
	ui._input(shortcut)
	check(not ui._dtm_open, "numeric edit owns global panel shortcuts")
	edit.release_focus()
	await process_frame
	check(not native_router._suspensions.has("fence_numeric_edit"), "blur releases only the numeric-edit suspension")
	edit.grab_focus()
	edit.text = "218.0"
	panel.cards.angle.apply.pressed.emit()
	check(is_equal_approx(float(fence.config.angle_start), 218.0), "pointer Apply commits the active numeric text before reading its value")
	check(not native_router._suspensions.has("fence_numeric_edit"), "Apply ends numeric-edit suspension")
	fence.config = saved.duplicate(true)
	panel.sync_values()
	panel.select_boundary("high")
	fence._process(0.11)
	check(fence._view.selected_boundary() == "high", "selected settings card highlights its world boundary")
	# Deterministic layout assertions cover both modes, all supported themes and coexistence.
	for resolution in [Vector2i(1280, 720), Vector2i(1920, 1080), Vector2i(2560, 1080)]:
		root.size = resolution
		root.content_scale_size = resolution
		for variant in ["debug", "industrial", "sany"]:
			dashboard.set_theme_variant(variant)
			for compact in [false, true]:
				dashboard.set_hud_mode(compact)
				for companion in [false, true]:
					ui._dtm_open = companion
					ui._sync_dtm_visibility()
					for i in 4: await process_frame
					var rect: Rect2 = dashboard.get_rect()
					var context := "%s/%s/hud=%s/dtm=%s" % [resolution, variant, compact, companion]
					check(rect.position.x >= 0 and rect.end.x <= resolution.x + 1 and rect.end.y <= resolution.y + 1, "dashboard viewport bounds " + context)
					check(panel.enable_feedback.get_global_rect().end.y < panel._scroll.get_global_rect().position.y, "status and failures pinned above scroll " + context)
					check(not rect.intersects(ui._panel_toggle_button.get_rect()), "main-menu button remains reachable " + context)
					if compact:
						check(panel._stack.get_combined_minimum_size().y <= panel._scroll.size.y + 1, "all four HUD cards visible without scrolling %s (cards=%s available=%s)" % [context, panel._stack.get_combined_minimum_size().y, panel._scroll.size.y])
						check(panel._scroll.mouse_filter == Control.MOUSE_FILTER_IGNORE and panel._stack.mouse_filter == Control.MOUSE_FILTER_IGNORE, "passive HUD area passes camera input " + context)
					for card in panel.cards.values():
						check(card.root.get_rect().size.x <= panel._scroll.size.x + 1, "card does not force horizontal scrolling " + context)
					if companion:
						check(not rect.intersects(ui._dtm.get_rect()), "DTM and fence never overlap " + context)
						check(not ui._hud.visible, "control HUD yields space to instruments")
	ui._dtm_open = false
	ui._sync_dtm_visibility()
	dashboard.set_hud_mode(true)
	var retained: bool = dashboard.hud_mode
	ui._fence_open = false
	ui._sync_dtm_visibility()
	ui._fence_open = true
	ui._sync_dtm_visibility()
	check(dashboard.hud_mode == retained and fence.enabled, "reopening retains mode and protection")
