extends SceneTree

var failures: Array[String] = []

func check(ok: bool, message: String) -> void:
	if not ok:
		failures.append(message)

func _init() -> void:
	call_deferred("run")

func run() -> void:
	var gate = preload("res://scripts/can_menu_input.gd").new()
	var s := {"enabled": true, "connected": true, "session": "a", "buttons": {"remote_mode": true, "horn": true}, "axes": {"left_x": 0.0, "left_y": 1.0}, "stale": [], "invalid": []}
	check(not gate.sample(s, true, false).toggle, "held on connect toggled")
	s.buttons.remote_mode = false
	gate.sample(s, true, false)
	s.buttons.remote_mode = true
	check(gate.sample(s, true, false).toggle, "menu edge missing")
	check(not gate.sample(s, true, true).toggle, "held toggled twice")
	check(not gate.sample(s, true, true).accept, "held confirm activated on opening")
	check(gate.sample(s, true, true).direction == Vector2i.ZERO, "held stick navigated on entry")
	s.axes.left_y = 0.0
	s.buttons.horn = false
	gate.sample(s, true, true)
	s.axes.left_y = -1.0
	s.buttons.horn = true
	var c: Dictionary = gate.sample(s, true, true)
	check(c.direction == Vector2i.UP and c.accept, "forward/confirm mapping wrong")
	check(gate.sample(s, true, true).direction == Vector2i.ZERO, "held stick repeated")
	s.connected = false
	gate.sample(s, true, true)
	s.connected = true
	check(not gate.sample(s, true, true).accept, "reconnect held confirm fired")
	s.buttons.remote_mode = false
	gate.sample(s, true, true)
	s.invalid = ["remote_mode"]
	gate.sample(s, true, true)
	s.invalid = []
	s.buttons.remote_mode = true
	check(not gate.sample(s, true, true).toggle, "invalid reset did not disarm")
	s.session = "b"
	check(not gate.sample(s, true, true).toggle, "new session fired held button")
	gate.sample(s, false, true)
	check(not gate.sample(s, true, true).accept, "focus regain fired held button")
	s.axes = {"left_x": -0.8, "left_y": 0.6}
	check(gate.sample(s, true, true, true).cursor_axis == Vector2.ZERO, "held menu stick moved newly opened map")
	s.axes = {"left_x": 0.01, "left_y": -0.02}
	gate.sample(s, true, true, true)
	s.axes = {"left_x": -0.8, "left_y": 0.6}
	c = gate.sample(s, true, true, true)
	check(c.cursor_axis.is_equal_approx(Vector2(0.8, 0.6)) and c.cursor_started and c.direction == Vector2i.ZERO, "map gesture lost its diagonal or moved menu focus")
	c = gate.sample(s, true, true, true)
	check(not c.cursor_started and c.cursor_axis.length() > 0.99, "held map stick restarted or stopped")
	gate.sample(s, false, true, true)
	check(gate.sample(s, true, true, true).cursor_axis == Vector2.ZERO, "focus regain moved cursor without neutral")
	check(gate.sample(s, true, true).direction == Vector2i.ZERO, "held map stick navigated a newly opened sidebar")
	# Actual GUI controls: local Enter dispatch activates without global Input state.
	var scene := load("res://scenes/main.tscn").instantiate() as Node
	root.add_child(scene)
	await process_frame
	await physics_frame
	var ui = scene.get_node("OperatorUI")
	ui.set_panel_collapsed_for_test(false)
	check(paused, "menu did not pause")
	var resume: Button = ui._menu["resume"]
	check(root.gui_get_focus_owner() == resume, "resume not focused")
	ui._move_menu_focus(1)
	check(root.gui_get_focus_owner() != resume, "navigation did not move focus")
	var checkbox: CheckButton = CheckButton.new()
	ui._menu["panel"].add_child(checkbox)
	checkbox.grab_focus()
	ui._can_menu_gui_key(root, KEY_ENTER)
	check(checkbox.button_pressed, "local accept did not toggle control")
	check(not Input.is_action_pressed("ui_accept"), "CAN changed global Input")
	var option := OptionButton.new()
	option.add_item("first")
	option.add_item("second")
	ui._menu["panel"].add_child(option)
	option.grab_focus()
	ui._apply_can_menu_commands({"toggle": false, "accept": true, "direction": Vector2i.ZERO})
	await process_frame
	check(option.get_popup().visible, "CAN confirm did not open dropdown")
	option.get_popup().set_focused_item(0)
	ui._apply_can_menu_commands({"toggle": false, "accept": false, "direction": Vector2i.DOWN})
	ui._apply_can_menu_commands({"toggle": false, "accept": true, "direction": Vector2i.ZERO})
	await process_frame
	check(option.selected == 1 and not option.get_popup().visible, "CAN dropdown navigation/accept failed")
	ui._on_reset_pressed()
	await process_frame
	check(ui._confirmation.visible, "confirmation missing")
	check(ui._confirmation.gui_get_focus_owner() == ui._confirmation.get_cancel_button(), "confirmation must default cancel")
	ui._can_menu_gui_key(ui._confirmation, KEY_ENTER)
	await process_frame
	check(not ui._confirmation.visible, "confirmation cancel failed")
	resume.grab_focus()
	ui._can_menu_gui_key(root, KEY_ENTER)
	check(ui.is_panel_collapsed_for_test() and not paused, "accept resume failed")
	ui._apply_can_menu_commands({"toggle": true, "accept": false, "direction": Vector2i.ZERO})
	check(paused and not ui.is_panel_collapsed_for_test(), "CAN toggle failed to open")
	ui._apply_can_menu_commands({"toggle": true, "accept": false, "direction": Vector2i.ZERO})
	check(not paused and ui.is_panel_collapsed_for_test(), "CAN toggle failed while paused")
	scene.queue_free()
	await process_frame
	for failure in failures:
		push_error(failure)
	print("CAN menu checks: ", failures.size(), " failures")
	quit(0 if failures.is_empty() else 1)
