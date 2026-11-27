extends SceneTree

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var scene := load("res://scenes/main.tscn").instantiate() as Node
	root.add_child(scene)
	await process_frame
	await physics_frame
	var ui := scene.get_node("OperatorUI") as MotionOperatorUI
	var f1 := InputEventKey.new()
	f1.keycode = KEY_F1
	f1.pressed = true
	var original_guide := ui._hud.guide_expanded
	root.push_input(f1)
	_check(ui._hud.guide_expanded != original_guide and ui._menu.input_guide.button_pressed == ui._hud.guide_expanded, "F1 and display settings share the same guide state")
	root.push_input(f1)
	ui._camera.set_mode(CameraRig.MODE_CAB)
	ui.set_panel_collapsed_for_test(false)
	var resume := ui._menu["resume"] as Button
	var tabs := ui._menu["tabs"] as TabContainer
	_check(paused and root.gui_get_focus_owner() == resume, "menu must start paused on Resume")
	var stick := InputEventJoypadMotion.new()
	stick.axis = JOY_AXIS_LEFT_Y
	stick.axis_value = 0.0
	root.push_input(stick)
	stick.axis_value = 1.0
	root.push_input(stick)
	_check(root.gui_get_focus_owner() == tabs.get_tab_bar(), "left stick must advance exactly one entry")
	stick.axis_value = 0.8
	root.push_input(stick)
	_check(root.gui_get_focus_owner() == tabs.get_tab_bar(), "held left stick must not repeat")
	stick.axis_value = 0.0
	root.push_input(stick)
	stick.axis_value = -1.0
	root.push_input(stick)
	_check(root.gui_get_focus_owner() == resume, "centered stick must rearm in the opposite direction")
	var key := InputEventKey.new()
	key.keycode = KEY_DOWN
	key.pressed = true
	root.push_input(key)
	_check(root.gui_get_focus_owner() == tabs.get_tab_bar(), "keyboard must still advance one entry")
	var pad := InputEventJoypadButton.new()
	pad.button_index = JOY_BUTTON_DPAD_UP
	pad.pressed = true
	root.push_input(pad)
	_check(root.gui_get_focus_owner() == resume, "D-pad must still return one entry")
	root.size = Vector2i(1920, 1080)
	root.content_scale_size = root.size
	await process_frame
	await process_frame
	await _inspect_assembly(ui)
	for viewport_size in [Vector2i(760, 600), Vector2i(1280, 720)]:
		root.size = viewport_size
		root.content_scale_size = viewport_size
		for index in tabs.get_tab_count():
			tabs.current_tab = index
			await process_frame
			await process_frame
			var scroll := tabs.get_current_tab_control() as ScrollContainer
			var bounds := scroll.get_global_rect()
			_check(ui._menu.showcase.visible == (ui._status_panel.size.x >= 1150), "garage leaves the available page width to controls on narrow screens")
			if index == ui.MenuLayout.Page.EQUIPMENT and not ui._menu.showcase.visible:
				var inline = scroll.find_child("InlineMachineShowcase", true, false)
				_check(inline.is_visible_in_tree() and not inline._corners.is_empty(), "narrow equipment page must retain its interactive preview")
			var columns := scroll.get_child(0) as BoxContainer
			_check(columns.vertical == (bounds.size.x < 800), "page columns fit available space")
			_check(Rect2(Vector2.ZERO, root.get_visible_rect().size).encloses(ui._status_panel.get_global_rect()), "menu fits viewport")
			var controls: Array[Control] = []
			ui._collect_menu_focus(scroll, controls)
			for control in controls:
				var rect := control.get_global_rect()
				_check(rect.position.x >= bounds.position.x and rect.end.x <= bounds.end.x + 1, "%s fits page %s" % [control.name, scroll.name])
	tabs.current_tab = ui.MenuLayout.Page.DISPLAY
	var theme_control := ui._menu.theme_selector as OptionButton
	theme_control.grab_focus()
	ui.set_ui_theme_for_test("sany" if ui._ui_theme != "sany" else "industrial")
	await process_frame
	_check(ui._menu.tabs.current_tab == ui.MenuLayout.Page.DISPLAY and root.gui_get_focus_owner() == ui._menu.theme_selector, "theme selector keeps context and keyboard focus")
	ui.set_panel_collapsed_for_test(true)
	scene.queue_free()
	await process_frame
	for failure in failures:
		push_error(failure)
	print("MENU_NAVIGATION_TEST_", "PASSED" if failures.is_empty() else "FAILED")
	quit(0 if failures.is_empty() else 1)


func _check(ok: bool, description: String) -> void:
	if not ok:
		failures.append(description)


func _inspect_assembly(ui: MotionOperatorUI) -> void:
	var exhibit = ui._menu.showcase
	var presentation := ui.get_node("../MotionPresentation") as MotionPresentation
	var preview_index := 0
	var faded_surfaces := 0
	for source: MeshInstance3D in presentation.get_active_visual_root().find_children("*", "MeshInstance3D", true, false):
		if source.mesh == null or not source.is_visible_in_tree(): continue
		var preview := exhibit._meshes.get_child(preview_index) as MeshInstance3D
		preview_index += 1
		for entry in ui._camera._cab_material_overrides:
			if entry.mesh != source: continue
			var surface := int(entry.surface)
			var original := entry.previous as Material
			if original == null: original = source.mesh.surface_get_material(surface)
			_check(preview.get_active_material(surface) == original and source.get_active_material(surface) != original, "showroom must use the exterior material while driving retains the cockpit fade")
			faded_surfaces += 1
	_check(faded_surfaces > 0, "exercise the actual cab material overrides")
	var base := presentation.get_frame_node("base_link")
	var before := base.global_transform
	var original_camera: Transform3D = exhibit._camera.transform
	var original_scale: float = exhibit._camera.size
	var at: Vector2 = exhibit.get_global_rect().get_center()
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.position = at
	root.push_input(click, true)
	var motion := InputEventMouseMotion.new()
	motion.relative = Vector2(80, 12)
	motion.position = at + motion.relative
	motion.button_mask = MOUSE_BUTTON_MASK_LEFT
	root.push_input(motion, true)
	click.pressed = false
	click.position = motion.position
	root.push_input(click, true)
	_check(not exhibit._camera.transform.is_equal_approx(original_camera), "drag must orbit the showroom camera")
	_check(is_equal_approx(exhibit._camera.size, original_scale), "orbit must keep a stable inspection scale")
	click.button_index = MOUSE_BUTTON_WHEEL_UP
	click.pressed = true
	root.push_input(click, true)
	_check(exhibit._camera.size < original_scale, "wheel must zoom in on the assembly")
	click.button_index = MOUSE_BUTTON_LEFT
	click.double_click = true
	root.push_input(click, true)
	click.pressed = false
	root.push_input(click, true)
	_check(is_equal_approx(exhibit._camera.size, original_scale) and exhibit._camera.transform.is_equal_approx(original_camera), "double click must restore framing and angle")
	_check(paused and base.global_transform.is_equal_approx(before) and exhibit._view.world_3d != base.get_world_3d(), "inspection must isolate gameplay pose and world")
	var direct_count: int = exhibit._meshes.get_child_count()
	_check(direct_count > 0 and ui._product_session.request_coupler_switch("rigid"), "native assembly and rigid switch available")
	await process_frame
	await process_frame
	_check(exhibit._meshes.get_child_count() > direct_count, "rigid coupler geometry must appear with the native bucket")
	_check(ui._product_session.request_coupler_switch("xtr13"), "tiltrotator switch available")
	await process_frame
	await process_frame
	var mounted_count: int = exhibit._meshes.get_child_count()
	_check(exhibit._tool == ui._attachment_rig.tool_display_name("gb12"), "automatic compatible tool must be shown")
	_check(ui._product_session.request_tool_switch("no_tool"), "empty socket selection available")
	await process_frame
	await process_frame
	_check(exhibit._meshes.get_child_count() < mounted_count and exhibit._coupler == ui._attachment_rig.coupler_display_name("xtr13"), "empty socket must remove only the mounted tool")
	_check(ui._product_session.request_model_switch("sy155w"), "wheeled model switch available")
	await process_frame
	await process_frame
	_check(exhibit._model == "sy155w" and exhibit._tool == ui._attachment_rig.tool_display_name("gb12"), "model swap restores the actual model's default equipment in the exhibit")
