extends Node
## Optional launcher-owned lifecycle boundary. Loopback/session scoped; no CAN
## traffic passes through this observer. Disabled for ordinary game launches.

var session := ""
var _receiver: PacketPeerUDP
var _sender: PacketPeerUDP
var _sequence := 0
var _last_command_sequence := -1
var _elapsed := 0.0
var _request: Dictionary = {}
var _request_id := 0
var _error := ""
var _exiting := false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	session = OS.get_environment("EXCAVATOR_LAUNCHER_SESSION")
	if session.is_empty():
		set_process(false)
		return
	_receiver = PacketPeerUDP.new()
	var port := _port("EXCAVATOR_LAUNCHER_CONTROL_PORT", 29783)
	if _receiver.bind(port, "127.0.0.1") != OK:
		_error = "Launcher control port unavailable: %d" % port
	_sender = PacketPeerUDP.new()
	_sender.set_dest_address("127.0.0.1", _port("EXCAVATOR_LAUNCHER_STATUS_PORT", 29782))


func _process(delta: float) -> void:
	# Bound work prevents an accidental sender flood from starving the game.
	for _index in range(64):
		if _receiver.get_available_packet_count() == 0:
			break
		var bytes := _receiver.get_packet()
		if _receiver.get_packet_ip() != "127.0.0.1" or bytes.size() > 4096:
			continue
		var command: Variant = JSON.parse_string(bytes.get_string_from_utf8())
		if command is Dictionary:
			accept_command(command)
	_elapsed += delta
	if _elapsed >= 0.2:
		_elapsed = 0.0
		_publish()


func accept_command(command: Dictionary) -> bool:
	if session.is_empty() or command.get("version") != 1 \
			or command.get("type") != "launcher_command" or command.get("session") != session:
		return false
	var seq: Variant = command.get("sequence")
	if not (seq is int or seq is float) or not is_finite(float(seq)) \
			or float(seq) != floor(float(seq)) or float(seq) < 0 or float(seq) > 9007199254740991.0:
		return false
	if int(seq) <= _last_command_sequence:
		return false
	var action: Variant = command.get("command")
	if action not in ["pause", "shutdown", "ack_request", "gateway_reconnected"]:
		return false
	_last_command_sequence = int(seq)
	if action == "ack_request":
		if command.get("request_id") == _request.get("id", -1):
			_request = {}
	elif action == "gateway_reconnected":
		var bridge := get_node_or_null("/root/CanTelemetryBridge")
		if bridge != null:
			bridge.external_gateway_reconnected()
	elif action == "pause":
		_pause_game()
	else:
		_pause_game()
		_exiting = true
		_publish()
		get_tree().quit()
	return true


func _pause_game() -> void:
	var router := get_node_or_null("/root/CanInputRouter")
	if router != null and router.has_method("reset_arming"):
		router.reset_arming()
	var ui := get_tree().root.find_child("OperatorUI", true, false)
	if ui != null and ui.has_method("_set_panel_collapsed"):
		# The menu owns pause/resume and leaves the user a visible Resume action.
		ui.call("_set_panel_collapsed", false)
	else:
		var motion := get_tree().root.find_child("MotionClient", true, false)
		if motion != null and motion.has_method("set_focused"):
			motion.set_focused(false)
		get_tree().paused = true


func request_gateway_restart() -> void:
	_request_id += 1
	_request = {"kind": "gateway_restart", "id": _request_id}
	_publish()


func get_status_snapshot() -> Dictionary:
	var product := get_tree().root.find_child("ProductSession", true, false)
	var product_state: Dictionary = {}
	if product != null and product.is_node_ready() and product.has_method("get_status_snapshot"):
		product_state = product.get_status_snapshot()
	var router := get_node_or_null("/root/CanInputRouter")
	var can_state: Dictionary = {}
	if router != null and router.has_method("get_status_snapshot"):
		can_state = router.get_status_snapshot()
	var bridge := get_node_or_null("/root/CanTelemetryBridge")
	var gateway: Dictionary = {}
	if bridge != null:
		gateway = {"online": bridge.is_gateway_online(),
			"ict_connected": bridge.is_ict_handshake_connected(),
			"error": bridge.get_last_gateway_error()}
	var presentation := get_tree().root.find_child("MotionPresentation", true, false)
	var model_ready := false
	if presentation != null and presentation.is_node_ready() and presentation.has_method("get_active_model_id"):
		var active_model: String = presentation.get_active_model_id()
		model_ready = not active_model.is_empty() and active_model == product_state.get("active_model_id", "")
	var lifecycle_ready: bool = product_state.get("lifecycle", "stopped") in ["running", "paused"]
	var product_error: Variant = product_state.get("last_error", {})
	var product_valid: bool = product_error is Dictionary and product_error.is_empty()
	var requested := OS.get_environment("EXCAVATOR_DEMO_MODEL")
	var demo_model := "sy135" if requested == "sy135neo" else requested
	if OS.get_environment("EXCAVATOR_LAUNCHER_MODE") == "demo":
		product_valid = product_valid and not demo_model.is_empty() and product_state.get("active_model_id", "") == demo_model
		if product_valid and requested == "sy135neo":
			# Older Launchers require their requested identity in the ready handshake.
			product_state["active_model_id"] = requested
	return {"version": 1, "type": "game_status", "session": session,
		"pid": OS.get_process_id(), "sequence": _sequence,
		"ready": _error.is_empty() and not _exiting and model_ready and lifecycle_ready and product_valid,
		"paused": get_tree().paused, "exiting": _exiting, "error": _error, "demo_interface_version": 1,
		"can": can_state, "gateway": gateway, "product": product_state,
		"last_command_sequence": _last_command_sequence, "request": _request.duplicate()}


func _publish() -> void:
	if _sender == null:
		return
	_sequence += 1
	_sender.put_packet(JSON.stringify(get_status_snapshot()).to_utf8_buffer())


func _exit_tree() -> void:
	if _sender != null:
		_exiting = true
		_publish()
		_sender.close()
	if _receiver != null:
		_receiver.close()


static func _port(name: String, fallback: int) -> int:
	var value := OS.get_environment(name)
	return value.to_int() if value.is_valid_int() and value.to_int() > 0 and value.to_int() <= 65535 else fallback
