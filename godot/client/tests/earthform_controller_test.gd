extends "res://tests/voxel_excavation_authority_test.gd"

const Editor = preload("res://scripts/earthform_editor.gd")
var failures: Array[String] = []
var ui: MotionOperatorUI
var editor: Editor
var router: ControllerInputRouter
var publisher := PacketPeerUDP.new()
var controls := {"type": "controller_state", "version": 1, "device": "can_handheld", "sequence": 0,
	"mapping_ready": true, "connected": true, "session": "earthform-sidebar",
	"axes": {"left_x": 0.0, "left_y": 0.0}, "buttons": {"remote_mode": false, "horn": false},
	"stale": [], "invalid": []}


func _run() -> void:
	root.get_node("MapCatalog").retained_model_id = "sy135"
	var scene := load("res://scenes/main.tscn").instantiate() as Node
	root.add_child(scene)
	current_scene = scene
	root.size = Vector2i(1280, 720)
	ui = scene.get_node("OperatorUI")
	editor = ui.get_control_for_test("earthform_editor")
	var zone: VoxelWorkZone = scene.get_node("TerrainRoot/VoxelWorkZone")
	var session := scene.get_node("ProductSession") as ProductSession
	_expect(await _wait_initial_ready(zone), "controller fixture ready", failures)
	await physics_frame
	await process_frame
	router = ControllerInputRouter.instance()
	router.runtime_enabled = true
	if router._socket.is_bound():
		router._socket.close()
	if router._socket.bind(0, "127.0.0.1") != OK:
		_expect(false, "loopback receiver ready", failures)
		await _finish()
		return
	publisher.set_dest_address("127.0.0.1", router._socket.get_local_port())
	var driving := root.get_camera_3d()
	_cab(Vector2i.ZERO, "toggle")
	var entry := ui.get_control_for_test("earthform_button")
	for i in 40:
		if root.gui_get_focus_owner() == entry:
			break
		_cab(Vector2i.DOWN)
	_expect(root.gui_get_focus_owner() == entry, "cab reaches editor from the site page", failures)
	_expect(ui._menu.hint.text.contains("面板 1"), "cab navigation displays cab controls", failures)
	_cab(Vector2i.ZERO, "accept")
	await process_frame
	_expect(editor.visible and paused and editor._sidebar.active and editor._sidebar.selected == editor._tool_buttons[0], "cab entry focuses tool selection", failures)
	if not editor.visible:
		await _finish()
		return
	_cab(Vector2i.RIGHT)
	_cab(Vector2i.ZERO, "accept")
	_expect(editor.form.ramp, "cab selects ramp", failures)
	_cab(Vector2i.DOWN)
	_expect(editor._sidebar.selected == editor._methods[0], "cab reaches build method", failures)
	_cab(Vector2i.DOWN)
	var length_before: float = editor._fields.length.spin.value
	_cab(Vector2i.LEFT)
	_cab(Vector2i.ZERO, "accept")
	_cab(Vector2i.RIGHT)
	_cab(Vector2i.ZERO, "accept")
	_cab(Vector2i.RIGHT)
	var length := editor.form.slope_length()
	_expect(absf(length - (length_before - 0.89)) < 0.001 and editor._length_lock.button_pressed, "three increments reach centimetres with automatic length lock", failures)
	_cab(Vector2i.DOWN)
	_expect(editor._sidebar.selected == editor._length_lock, "lock accessible independently of length", failures)
	_cab(Vector2i.DOWN)
	_cab(Vector2i.RIGHT)
	_cab(Vector2i.DOWN)
	_expect(editor._sidebar.selected == editor._fields.ratio.spin, "hidden trench depth is skipped", failures)
	_cab(Vector2i.RIGHT)
	_expect(is_equal_approx(editor.form.width, 3.1) and is_equal_approx(editor.form.ratio, 2.1) and absf(editor.form.slope_length() - length) < 0.001, "width and ratio adjust without changing slope length", failures)
	_cab(Vector2i.DOWN)
	_cab(Vector2i.ZERO, "accept")
	_expect(editor.form.allowance > 0, "stock toggle invokes its normal form update", failures)
	_cab(Vector2i.DOWN)
	_expect(editor._sidebar.selected == editor.ruler_toggle, "ruler follows stock in visual order", failures)
	_cab(Vector2i.DOWN)
	_expect(editor._sidebar.selected == editor._apply and editor._apply.text == "在地图上选点", "primary action enters placement", failures)
	_cab(Vector2i.ZERO, "accept")
	_check_analog_map()
	_cab(Vector2i.ZERO, "accept")
	var start := editor.form.start
	_cab(Vector2i.DOWN)
	_cab(Vector2i.ZERO, "accept")
	var end := editor.form.end_point()
	_expect(editor._anchored and not editor._placing_end and not editor._apply.disabled, "cab lays out both endpoints", failures)
	_expect(editor._sticky_cursor.is_equal_approx(editor._handle_pixel(end)), "confirming an elevated crest keeps the cursor on the visible handle", failures)
	_cab(Vector2i.ZERO, "toggle")
	_expect(editor._sidebar.selected == editor._apply, "panel returns to the last selected action", failures)
	_cab(Vector2i.RIGHT)
	_sample(Vector2.ZERO, "accept")
	await process_frame
	_sample(Vector2.ZERO, "accept")
	var dialog := editor._exit_confirmation
	_expect(dialog.visible and dialog.get_cancel_button().has_focus(), "holding confirm at the return action leaves the draft dialog on Continue", failures)
	_cab(Vector2i.ZERO, "accept")
	await process_frame
	_expect(editor.visible and not dialog.visible and editor.form.end_point() == end, "confirming Continue preserves the draft", failures)
	_cab(Vector2i.ZERO, "accept")
	await process_frame
	_cab(Vector2i.RIGHT)
	_expect(dialog.get_ok_button().has_focus(), "cab can select discard explicitly", failures)
	_cab(Vector2i.ZERO, "toggle")
	_expect(not dialog.visible and editor._anchored, "panel key cancels discard and retains the draft", failures)
	_cab(Vector2i.ZERO, "toggle")
	_expect(editor.form.start == start and editor.form.end_point() == end and zone.last_earthform == null, "tool and map switches preserve the uncommitted draft", failures)
	var height := await _generate_holding_confirm(start.lerp(end, 0.5))
	_expect(editor.visible and editor._sidebar.selected == editor._leave and editor._leave.text == "返回并开挖", "held confirmation does not also leave the editor", failures)
	var expected := editor.form.datum + editor.form.rise() * 0.5 + editor.form.stock_at(editor.form.run * 0.5, 0.0)
	_expect(absf(height - expected) < zone.voxel_scale_m * 0.45, "cab-created ramp is present in native soil", failures)
	var overview := editor.survey.size
	var last_build := zone.last_earthform
	for i in 16:
		if editor._sidebar.selected == editor._fit_view:
			break
		_cab(Vector2i.UP)
	_cab(Vector2i.ZERO, "accept")
	_expect(editor._fit_view.text == "回看上次布置" and editor.survey.size < overview and not editor._anchored and zone.last_earthform == last_build, "cab inspects the finished earthform without starting a draft", failures)
	_cab(Vector2i.RIGHT)
	_cab(Vector2i.ZERO, "accept")
	_expect(editor._sidebar.selected == editor._full_view and is_equal_approx(editor.survey.size, overview), "cab restores the full-site view", failures)
	_cab(Vector2i.DOWN)
	_expect(editor._sidebar.selected == editor._undo, "undo reachable from completion", failures)
	_cab(Vector2i.ZERO, "accept")
	_expect(zone.last_earthform == null and not editor._changed_site and editor._sidebar.selected == editor._apply, "undo restores soil and offers placement again", failures)
	_cab(Vector2i.ZERO, "accept")
	_cab(Vector2i.ZERO, "accept")
	_cab(Vector2i.ZERO, "accept")
	await _generate_holding_confirm(editor.form.start.lerp(editor.form.end_point(), 0.5))
	_cab(Vector2i.ZERO, "accept")
	await physics_frame
	await physics_frame
	_expect(not editor.visible and not paused and root.get_camera_3d() == driving and session.bucket_ground_mode == BucketGroundInteractionMode.NORMAL, "cab returns to actual digging with the driving camera", failures)
	_expect(not Input.is_action_pressed("ui_accept"), "cab remains local GUI input", failures)
	await _check_gamepad(entry)
	print("EARTHFORM_CAB slope_length=", length, " ratio=2.1 width=3.1 measured=", height, " expected=", expected)
	await _finish()


func _check_analog_map() -> void:
	var origin := editor._sticky_cursor
	var diagonal := Vector2(1, -1).normalized()
	for i in 8:
		_sample(diagonal * 0.36, "")
	var fine := editor._sticky_cursor - origin
	_sample(Vector2.ZERO, "")
	for i in 8:
		_sample(diagonal, "")
	var fast := editor._sticky_cursor - origin - fine
	_expect(fine.length() > 0.5 and fast.length() > fine.length() * 8 and fast.normalized().dot(diagonal) > 0.999, "analog speed and both axes reach the map over UDP", failures)
	# A pointer click owns the widgets until the held cab stick is recentered.
	_click(editor._tool_buttons[1])
	var held := editor._sticky_cursor
	_sample(diagonal, "")
	_expect(not editor._cursor_mode and editor._sticky_cursor == held, "held cab stick cannot take back mouse focus", failures)
	_sample(Vector2.ZERO, "")
	for i in 8:
		_sample(-diagonal, "")
	for i in 8:
		_sample(-diagonal * 0.36, "")
	_expect(editor._cursor_mode and editor._sticky_cursor.distance_to(origin) < 0.1, "fresh reverse stroke resumes at the previous map point", failures)
	var before := editor._sticky_cursor
	router.tick(Time.get_ticks_msec() + 201)
	ui._poll_can_menu(1.0 / 60.0)
	_sample(diagonal, "accept")
	_expect(not editor._anchored and editor._sticky_cursor == before, "held input after a connection timeout cannot place or move the start", failures)
	_sample(Vector2.ZERO, "")
	controls.invalid = ["left_x"]
	_sample(diagonal, "")
	controls.invalid = []
	_sample(diagonal, "")
	_expect(editor._sticky_cursor == before, "one invalid axis disarms the two-dimensional cursor until neutral", failures)
	_sample(Vector2.ZERO, "")
	print("EARTHFORM_CURSOR fine_px=", fine.length(), " full_px=", fast.length(), " samples=8")


func _generate_holding_confirm(point: Vector2) -> float:
	_sample(Vector2.ZERO, "accept")
	for frame in 300:
		_sample(Vector2.ZERO, "accept")
		if editor._patch == null:
			break
		await process_frame
	_sample(Vector2.ZERO, "")
	return editor.sampler.height_at(point)


func _check_gamepad(entry: Control) -> void:
	_pad_button(JOY_BUTTON_START)
	for i in 40:
		if root.gui_get_focus_owner() == entry:
			break
		_pad_button(JOY_BUTTON_DPAD_DOWN)
	_pad_button(JOY_BUTTON_A)
	await process_frame
	_expect(editor.visible and editor._sidebar.active and editor._controller == "pad", "gamepad entry focuses sidebar", failures)
	if not editor.visible:
		return
	_pad_button(JOY_BUTTON_DPAD_DOWN)
	_expect(editor._sidebar.selected == editor._methods[0], "gamepad reaches build method", failures)
	_pad_axis(0.0)
	_pad_axis(0.85)
	var item := editor._sidebar.selected
	_pad_axis(0.72)
	_expect(item == editor._fields.length.spin and editor._sidebar.selected == item, "held stick changes one row", failures)
	var before_length := editor.form.slope_length()
	for key in [KEY_7, KEY_PERIOD, KEY_2, KEY_5]:
		_key(key, key)
	_expect(editor._typed_field == item and is_equal_approx(editor.form.slope_length(), before_length), "typing dimensions leaves the design unchanged until committed", failures)
	_key(KEY_ENTER)
	_expect(is_equal_approx(editor.form.slope_length(), 7.25) and editor._length_lock.button_pressed, "Enter applies typed slope length in the focused controller field", failures)
	_key(KEY_9, KEY_9)
	_key(KEY_ESCAPE)
	_expect(editor._sidebar.active and editor._fields.length.spin.get_line_edit().text == "7.25" and is_equal_approx(editor.form.slope_length(), 7.25), "Escape restores a number in place", failures)
	_pad_axis(0.0)
	_pad_axis(0.85)
	_expect(editor._sidebar.selected == editor._length_lock, "recenter enables next row", failures)
	_pad_button(JOY_BUTTON_Y)
	_expect(not editor._sidebar.active and editor.visible, "Y returns to map", failures)
	var cursor := editor._sticky_cursor
	_pad_axis(0.85)
	await process_frame
	_expect(editor._sticky_cursor == cursor, "held menu stick cannot move the map when switching views", failures)
	_pad_axis(0.0)
	_pad_axis(0.65)
	await process_frame
	await process_frame
	_expect(editor._sticky_cursor.y > cursor.y, "recentered gamepad moves continuously over the map", failures)
	Input.joy_connection_changed.emit(0, false)
	cursor = editor._sticky_cursor
	await process_frame
	Input.joy_connection_changed.emit(0, true)
	_pad_axis(0.85)
	_pad_button(JOY_BUTTON_A)
	await process_frame
	_expect(not editor._anchored and editor._sticky_cursor == cursor, "disconnect stops the cursor and held input on reconnect cannot place", failures)
	editor.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	_pad_axis(0.0)
	_pad_button(JOY_BUTTON_A)
	editor.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	_pad_axis(0.85)
	_pad_button(JOY_BUTTON_A)
	await process_frame
	_expect(not editor._anchored and editor._sticky_cursor == cursor, "focus loss requires a fresh operation", failures)
	_pad_axis(0.0)
	_pad_button(JOY_BUTTON_DPAD_DOWN)
	_pad_button(JOY_BUTTON_A)
	_expect(editor._anchored, "D-pad and A place the map anchor", failures)
	_pad_button(JOY_BUTTON_START)
	_expect(editor._sidebar.active and editor._anchored, "Start opens controls while preserving the anchor", failures)
	for i in 16:
		if editor._sidebar.selected == editor._apply:
			_pad_button(JOY_BUTTON_DPAD_RIGHT)
			break
		_pad_button(JOY_BUTTON_DPAD_DOWN)
	_pad_button(JOY_BUTTON_A)
	await process_frame
	var dialog := editor._exit_confirmation
	_expect(dialog.visible and dialog.get_cancel_button().has_focus(), "gamepad return opens the draft confirmation", failures)
	_pad_button(JOY_BUTTON_B)
	await process_frame
	_expect(not dialog.visible and editor._anchored, "gamepad B cancels inside the dialog viewport", failures)
	_expect(root.gui_get_focus_owner() == editor._leave, "canceling the dialog restores visible focus to the sidebar action", failures)
	_pad_button(JOY_BUTTON_B)
	_expect(not editor._sidebar.active and editor._anchored, "B returns to editing before canceling placement", failures)
	_pad_button(JOY_BUTTON_B)
	_pad_button(JOY_BUTTON_B)
	_expect(not editor.visible and not paused, "gamepad can cancel and return to driving", failures)
	_key(KEY_F4)
	_expect(editor.visible and not editor._sidebar.active, "keyboard shortcut uses pointer layout after gamepad driving", failures)
	_key(KEY_ESCAPE)


func _cab(direction: Vector2i, action: String = "") -> void:
	_sample(Vector2.ZERO, "")
	_sample(Vector2(direction), action)
	_sample(Vector2.ZERO, "")


func _sample(direction: Vector2, action: String) -> void:
	controls.sequence += 1
	controls.axes.left_x = -direction.x
	controls.axes.left_y = direction.y
	controls.buttons.remote_mode = action == "toggle"
	controls.buttons.horn = action == "accept"
	publisher.put_packet(JSON.stringify(controls).to_utf8_buffer())
	router._process(0.0)
	_expect(router.get_status_snapshot().sequence == controls.sequence, "router received loopback sample %s" % controls.sequence, failures)
	ui._poll_can_menu(1.0 / 60.0)


func _click(control: Control) -> void:
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.position = control.get_global_rect().get_center()
		event.global_position = event.position
		event.button_index = MOUSE_BUTTON_LEFT
		event.pressed = pressed
		root.push_input(event, true)


func _pad_button(index: JoyButton) -> void:
	for pressed in [true, false]:
		var event := InputEventJoypadButton.new()
		event.button_index = index
		event.pressed = pressed
		root.push_input(event, true)


func _key(code: Key, unicode: int = 0) -> void:
	for pressed in [true, false]:
		var event := InputEventKey.new()
		event.keycode = code
		event.unicode = unicode
		event.pressed = pressed
		root.push_input(event, true)


func _pad_axis(value: float) -> void:
	var event := InputEventJoypadMotion.new()
	event.axis = JOY_AXIS_LEFT_Y
	event.axis_value = value
	root.push_input(event, true)


func _finish() -> void:
	publisher.close()
	paused = false
	current_scene.queue_free()
	await process_frame
	for failure in failures:
		push_error(failure)
	print("EARTHFORM_CONTROLLER ", "PASS" if failures.is_empty() else "FAIL", failures)
	quit(0 if failures.is_empty() else 1)
