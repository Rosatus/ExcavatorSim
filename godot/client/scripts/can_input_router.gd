class_name ControllerInputRouter
extends Node
## Source-specific reads never inject/release global Input actions. Menus retain
## native InputMap; only motion consumers use this boundary.
const SETTINGS_PATH := "user://can_controller.cfg"
const SOURCES := ["keyboard", "gamepad", "can"]
const AXES := ["left_x", "left_y", "right_x", "right_y", "left_travel", "right_travel", "left_aux", "right_aux", "blade_pedal"]
const AUX_FUNCTIONS := ["tilt", "rotate", "boom_swing", "boom_fold", "disabled"]
const PAIRS := {
	"left_x": ["operator_swing_right", "operator_swing_left"],
	"left_y": ["operator_arm_extend", "operator_arm_retract"],
	"right_x": ["operator_bucket_dump", "operator_bucket_curl"],
	"right_y": ["operator_boom_lower", "operator_boom_raise"],
	"left_travel": ["track_left_reverse", "track_left_forward"],
	"right_travel": ["track_right_reverse", "track_right_forward"],
}
var runtime_enabled := false
var current_source := "keyboard"
var source_mode := "auto"
var deadzone := 0.08
var reverse: Dictionary = {}
var aux_bindings := {"left_aux": "tilt", "right_aux": "rotate"}
var last_error := ""
var _socket := PacketPeerUDP.new()
var _session := ""
var _retired: Dictionary = {}
var _sequence := -1
var _received_ms := -1
var _snapshot: Dictionary = {}
var _online := false
var _armed := {"keyboard": false, "gamepad": false, "can": false}
var _previous_active := {"keyboard": false, "gamepad": false, "can": false}
var _primary_armed: Dictionary = {}
var _states := {"keyboard": {}, "gamepad": {}, "can": {}}
var _suspensions: Dictionary = {}
var _focused := true
var _was_suspended := false
var _model := "sy135"
var _attachment_enabled := false
var _local_axes: Array = []
var _aux_target := {"left_aux": "", "right_aux": ""}
var _aux_armed := {"left_aux": false, "right_aux": false}
var _aux_values: Dictionary = {}
var _aux_reasons: Dictionary = {}
var _status_label: Label
var _last_ui_ms := 0
var menu_navigation := false
var _discard_backlog := false

static func instance() -> ControllerInputRouter:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("CanInputRouter") as ControllerInputRouter

static func action_strength(action: String) -> float:
	var router := instance()
	if router == null or not router.runtime_enabled:
		return Input.get_action_strength(action) if InputMap.has_action(action) else 0.0
	return router.read_action(action)

static func axis(negative: String, positive: String) -> float:
	return action_strength(positive) - action_strength(negative)

static func source_allows(source: String) -> bool:
	var router := instance()
	return router == null or not router.runtime_enabled or router.current_source == source

static func keyboard_key(code: Key) -> bool:
	return source_allows("keyboard") and Input.is_physical_key_pressed(code)

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = -100
	process_physics_priority = -100
	runtime_enabled = DisplayServer.get_name() != "headless" or OS.get_environment("EXCAVATOR_CAN_INPUT_ENABLE") == "1"
	load_settings()
	if not runtime_enabled:
		return
	var port := 29780
	var configured := OS.get_environment("EXCAVATOR_CAN_INPUT_PORT")
	if not configured.is_empty():
		if not configured.is_valid_int() or int(configured) < 1 or int(configured) > 65535:
			last_error = "CAN input port must be 1..65535"
			return
		port = int(configured)
	var err := _socket.bind(port, "127.0.0.1")
	if err != OK:
		last_error = "CAN input port %d unavailable (%s)" % [port, error_string(err)]
	_create_status_display()

func _exit_tree() -> void:
	_socket.close()
	reset_arming()

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_focused = false
		reset_arming()
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_focused = true
		reset_arming()

func _process(_delta: float) -> void:
	if not runtime_enabled:
		return
	var now := Time.get_ticks_msec()
	_drain_packets(now)
	tick(now)
	if now - _last_ui_ms >= 200 and is_instance_valid(_status_label):
		_last_ui_ms = now
		_status_label.text = status_text() if current_source == "can" or not last_error.is_empty() else _input_badge()
		_status_label.visible = not get_tree().paused

func _input_badge() -> String:
	var device := "手柄" if current_source == "gamepad" else "键盘"
	var gate := "输入暂停" if is_suspended() else ("就绪" if _armed[current_source] else "请回中")
	return "%s   /   %s" % [device, gate]

func _drain_packets(now: int, budget: int = 512) -> void:
	# Bounded drain prevents a local malformed-packet flood stalling the game.
	# Do not refresh receive timestamps from a partially drained queue. On
	# overflow discard through the queue boundary; only subsequent packets may
	# arm again. Even the last batch in that old backlog is not fresh evidence.
	var batch: Array[PackedByteArray] = []
	for _index in range(budget):
		if _socket.get_available_packet_count() == 0:
			break
		batch.append(_socket.get_packet())
	var remaining := _socket.get_available_packet_count() > 0
	if remaining or _discard_backlog:
		_discard_backlog = remaining
		_received_ms = -1
		_online = false
		_armed.can = false
		_previous_active.can = false
		_primary_armed.clear()
		_aux_armed = {"left_aux": false, "right_aux": false}
		_aux_values.clear()
		_states.can = {}
		return
	# Accept sequence/session transitions in arrival order, but map only after
	# the queue is drained, so the last accepted snapshot is the only action.
	for packet in batch:
		if packet.size() <= 16384:
			ingest(JSON.parse_string(packet.get_string_from_utf8()), now)

func set_suspended(reason: String, enabled: bool) -> void:
	if enabled:
		_suspensions[reason] = true
	else:
		_suspensions.erase(reason)
	reset_arming()

func is_suspended() -> bool:
	return not _focused or not _suspensions.is_empty() or (is_inside_tree() and get_tree().paused)

func reset_arming() -> void:
	for source in SOURCES:
		_armed[source] = false
		_previous_active[source] = false
	_primary_armed.clear()
	_aux_armed = {"left_aux": false, "right_aux": false}
	_aux_values.clear()

func set_source_mode(value: String) -> void:
	if value != "auto" and not SOURCES.has(value):
		return
	source_mode = value
	if value != "auto":
		current_source = value
	reset_arming()
	save_settings()

func configure_model(model: String) -> void:
	if _model == model:
		return
	_model = model
	reset_arming()

func configure_attachment(enabled: bool) -> void:
	# Called on profile activation, not per frame. A different tool can retain
	# the same coupler capability, so bool equality must not preserve arming.
	_attachment_enabled = enabled
	reset_arming()

func configure_local_axes(ids: Array) -> void:
	if _local_axes != ids:
		_local_axes = ids.duplicate()
		reset_arming()

func ingest(payload: Variant, now_ms: int) -> bool:
	if not payload is Dictionary:
		return false
	var data: Dictionary = payload
	if not _integer(data.get("version")) or data.version != 1 or data.get("type") != "controller_state" or data.get("device") != "can_handheld":
		return false
	if not data.get("session") is String or data.session.is_empty() or data.session.length() > 128:
		return false
	if not _integer(data.get("sequence")) or float(data.sequence) < 0 or float(data.sequence) > 9007199254740991.0:
		return false
	if not data.get("connected") is bool or not data.get("mapping_ready") is bool:
		return false
	if not data.get("axes") is Dictionary or not data.get("buttons") is Dictionary or not data.get("stale") is Array or not data.get("invalid", []) is Array:
		return false
	for name in data.axes:
		if not name is String or not _number(data.axes[name]) or absf(float(data.axes[name])) > 1.0:
			return false
	for name in data.buttons:
		if not name is String or not data.buttons[name] is bool:
			return false
	for name in data.stale + data.get("invalid", []):
		if not name is String:
			return false
	var session: String = data.session
	if _retired.has(session) or (session == _session and int(data.sequence) <= _sequence):
		return false
	if session != _session:
		# Retain all retired identities for the lifetime of this game process.
		# A new publisher must not arm from the old publisher's neutral sample.
		if not _session.is_empty():
			_retired[_session] = true
		_session = session
		_armed.can = false
		_previous_active.can = false
		_primary_armed.clear()
		_aux_armed = {"left_aux": false, "right_aux": false}
	# Preserve a validity loss even when a later packet in the same drained
	# batch restores a held field. Only the mapped newest neutral may rearm it.
	for name in PAIRS:
		if not data.axes.has(name) or data.stale.has(name) or data.get("invalid", []).has(name):
			_primary_armed.erase(name)
	_sequence = int(data.sequence)
	_received_ms = now_ms
	_snapshot = data.duplicate(true)
	return true

static func _number(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value))

static func _integer(value: Variant) -> bool:
	return _number(value) and float(value) == floorf(float(value))

func signal_valid(name: String, table: String = "axes") -> bool:
	return _online and _snapshot.get(table, {}).has(name) and not _snapshot.get("stale", []).has(name) and not _snapshot.get("invalid", []).has(name)

func _can_axis(name: String) -> float:
	if not signal_valid(name):
		return 0.0
	var value := float(_snapshot.axes[name])
	if absf(value) <= deadzone:
		return 0.0
	value = signf(value) * (absf(value) - deadzone) / (1.0 - deadzone)
	return -value if reverse.get(name, false) else value

func tick(now_ms: int, injected_sources: Dictionary = {}) -> void:
	var was_online := _online
	_online = _received_ms >= 0 and now_ms - _received_ms < 200 and bool(_snapshot.get("connected", false)) and bool(_snapshot.get("mapping_ready", false))
	if not _online or not was_online:
		_armed.can = false
		_previous_active.can = false
		_primary_armed.clear()
		if not _online:
			_aux_armed = {"left_aux": false, "right_aux": false}
	_states.keyboard = injected_sources.get("keyboard", _poll_native("keyboard"))
	_states.gamepad = injected_sources.get("gamepad", _poll_native("gamepad"))
	var suspended := is_suspended()
	if suspended or _was_suspended != suspended:
		reset_arming()
	_was_suspended = suspended
	# Apply lifecycle resets before mapping so a valid neutral on the first
	# resumed tick can rearm both source and per-axis gates together.
	_states.can = _build_can_actions()
	if suspended:
		return
	var active: Dictionary = {}
	for source in SOURCES:
		active[source] = _has_motion(_states[source])
		if not active[source] and (source != "can" or _can_neutral_valid()):
			_armed[source] = true
	var owner_active: bool = active[current_source] and _armed[current_source]
	for source in SOURCES:
		if source == current_source or not active[source]:
			continue
		var new_operation: bool = not _previous_active[source] and _armed[source]
		if source_mode == "auto" and not menu_navigation and not owner_active and new_operation:
			current_source = source
			owner_active = true
		else:
			# Holding an inactive source cannot become a deferred takeover.
			_armed[source] = false
	for source in SOURCES:
		_previous_active[source] = active[source]

func _can_neutral_valid() -> bool:
	if not _online:
		return false
	for name in ["left_x", "left_y", "right_x", "right_y"]:
		if not signal_valid(name) or not is_zero_approx(_can_axis(name)):
			return false
	if _model != "sy155w":
		for name in ["left_travel", "right_travel"]:
			if not signal_valid(name) or not is_zero_approx(_can_axis(name)):
				return false
	for name in ["left_aux", "right_aux"]:
		if signal_valid(name) and not is_zero_approx(_can_axis(name)):
			return false
	return true

func _build_can_actions() -> Dictionary:
	var actions: Dictionary = {}
	for name in PAIRS:
		if _model == "sy155w" and name.ends_with("travel"):
			continue
		var value := _can_axis(name)
		if not signal_valid(name):
			_primary_armed.erase(name)
		elif is_zero_approx(value):
			_primary_armed[name] = true
		# Invalid-to-held is not a new operation. Keep healthy axes independent
		# while the affected axis waits for its own valid neutral sample.
		if not _primary_armed.get(name, false):
			value = 0.0
		actions[PAIRS[name][0]] = maxf(-value, 0.0)
		actions[PAIRS[name][1]] = maxf(value, 0.0)
	_aux_values.clear()
	_aux_reasons.clear()
	for name in ["left_aux", "right_aux"]:
		var selector := "swing_selected" if name == "left_aux" else "second_boom_selected"
		if not signal_valid(selector, "buttons") or not signal_valid(name):
			_aux_armed[name] = false
			_aux_reasons[name] = "选择信号或轴无效"
			continue
		var target: String = aux_bindings[name]
		if _snapshot.buttons[selector]:
			target = "boom_swing" if name == "left_aux" else "boom_fold"
		if _aux_target[name] != target:
			_aux_target[name] = target
			_aux_armed[name] = false
		var value := _can_axis(name)
		if is_zero_approx(value):
			_aux_armed[name] = true
		var supported := (_attachment_enabled and target in ["tilt", "rotate"]) or _local_axes.has(target)
		if not supported:
			_aux_reasons[name] = "已禁用" if target == "disabled" else "当前机型/附件不支持 " + target
			continue
		if not _aux_armed[name]:
			_aux_reasons[name] = "等待滚轮回中"
			continue
		# Left roll left -> tilt left (negative local tilt); right roll forward
		# -> positive rotation. Reverse settings cover verified hardware polarity.
		if target == "tilt":
			value = -value
		_aux_values[target] = clampf(float(_aux_values.get(target, 0.0)) + value, -1.0, 1.0)
		# Include auxiliaries in arbitration, even though not an InputMap pair.
		actions["can_aux_" + target] = absf(value)
	return actions

func read_action(action: String) -> float:
	if is_suspended() or not _armed[current_source]:
		return 0.0
	return float(_states[current_source].get(action, 0.0))

func read_aux(function: String) -> float:
	if current_source != "can" or is_suspended() or not _armed.can:
		return 0.0
	return float(_aux_values.get(function, 0.0))

func _motion_action(action: String) -> bool:
	return (action.begins_with("operator_") and action != "operator_assist") or action.begins_with("track_") or action.begins_with("wheel_") or action.begins_with("can_aux_")

func _has_motion(actions: Dictionary) -> bool:
	for action in actions:
		if _motion_action(action) and float(actions[action]) > 0.0001:
			return true
	return false

func _poll_native(source: String) -> Dictionary:
	var result: Dictionary = {}
	for action_name in InputMap.get_actions():
		var action := String(action_name)
		if not _motion_action(action) and not action.begins_with("pad_layer_"):
			continue
		if _model == "sy155w" and action.begins_with("track_"):
			continue
		if _model != "sy155w" and action.begins_with("wheel_"):
			continue
		var strength := 0.0
		for event in InputMap.action_get_events(action):
			if source == "keyboard" and event is InputEventKey:
				var pressed := Input.is_physical_key_pressed(event.physical_keycode) if event.physical_keycode != 0 else Input.is_key_pressed(event.keycode)
				strength = maxf(strength, float(pressed))
			elif source == "gamepad":
				for device in Input.get_connected_joypads():
					if event.device >= 0 and event.device != device:
						continue
					if event is InputEventJoypadButton:
						strength = maxf(strength, float(Input.is_joy_button_pressed(device, event.button_index)))
					elif event is InputEventJoypadMotion:
						var raw := Input.get_joy_axis(device, event.axis) * signf(event.axis_value)
						var zone := maxf(0.08, InputMap.action_get_deadzone(action))
						strength = maxf(strength, clampf((raw - zone) / (1.0 - zone), 0.0, 1.0))
		result[action] = strength
	if source == "keyboard" and _model == "sy155w":
		result["wheel_brake"] = float(Input.is_physical_key_pressed(KEY_SPACE))
	return result

func get_status_snapshot() -> Dictionary:
	return {"enabled": runtime_enabled, "connected": _online, "source": current_source, "mode": source_mode, "armed": _armed[current_source], "suspended": is_suspended(), "session": _session, "sequence": _sequence, "received_ms": _received_ms, "channel": _snapshot.get("channel"), "axes": _snapshot.get("axes", {}), "buttons": _snapshot.get("buttons", {}), "status": _snapshot.get("status", {}), "stale": _snapshot.get("stale", []), "invalid": _snapshot.get("invalid", []), "aux_targets": _aux_target.duplicate(), "aux_reasons": _aux_reasons.duplicate(), "error": last_error}

func status_text() -> String:
	var names := {"keyboard": "键盘", "gamepad": "普通手柄", "can": "CAN 手柄"}
	var gate := "暂停输入" if is_suspended() else ("就绪" if _armed[current_source] else "等待回中")
	var result := "控制：%s · %s · %s | CAN %s" % [names[current_source], "自动" if source_mode == "auto" else "锁定", gate, "在线" if _online else "离线"]
	if not last_error.is_empty():
		result += "\n" + last_error
	if current_source == "can" and not _aux_reasons.is_empty():
		for name in _aux_reasons:
			result += "\n%s：%s" % ["左滚轮" if name == "left_aux" else "右滚轮", _aux_reasons[name]]
	return result

func load_settings() -> void:
	var config := ConfigFile.new()
	if config.load(SETTINGS_PATH) != OK:
		return
	var mode: String = str(config.get_value("input", "source", "auto"))
	if mode == "auto" or SOURCES.has(mode):
		source_mode = mode
		if mode != "auto": current_source = mode
	var zone: Variant = config.get_value("input", "deadzone", 0.08)
	if _number(zone): deadzone = clampf(float(zone), 0.01, 0.35)
	for name in AXES:
		reverse[name] = config.get_value("reverse", name, false) == true
	for name in aux_bindings:
		var value: String = str(config.get_value("aux", name, aux_bindings[name]))
		if AUX_FUNCTIONS.has(value): aux_bindings[name] = value

func save_settings() -> void:
	var config := ConfigFile.new()
	config.set_value("input", "source", source_mode)
	config.set_value("input", "deadzone", deadzone)
	for name in reverse: config.set_value("reverse", name, reverse[name])
	for name in aux_bindings: config.set_value("aux", name, aux_bindings[name])
	var err := config.save(SETTINGS_PATH)
	if err != OK: last_error = "控制配置保存失败：" + error_string(err)

func _create_status_display() -> void:
	var canvas := CanvasLayer.new()
	canvas.layer = 8
	add_child(canvas)
	_status_label = Label.new()
	_status_label.position = Vector2(28, 15)
	_status_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var skin := preload("res://scripts/game_ui_theme.gd")
	_status_label.add_theme_stylebox_override("normal", skin.instrument_plate(6, 0.88))
	_status_label.add_theme_font_override("font", skin.typeface())
	_status_label.add_theme_font_size_override("font_size", 14)
	canvas.add_child(_status_label)
