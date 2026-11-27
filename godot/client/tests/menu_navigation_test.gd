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
	for viewport_size in [Vector2i(760, 600), Vector2i(1280, 720)]:
		root.size = viewport_size
		root.content_scale_size = viewport_size
		for index in tabs.get_tab_count():
			tabs.current_tab = index
			await process_frame
			await process_frame
			var scroll := tabs.get_current_tab_control() as ScrollContainer
			var bounds := scroll.get_global_rect()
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
	ui.set_ui_theme_for_test("industrial")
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
