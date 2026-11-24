extends Node
## CAN telemetry bridge (autoload): streams machine physical quantities over
## UDP to the Launcher-managed Gateway and exposes recording control.
## When the gateway is offline the stream is fire-and-forget and gameplay is
## unaffected.

signal ict_link_status_changed(handshake_connected: bool, platform_linux: bool)

const ProducerSession := preload("res://scripts/producer_session_client.gd")
const DEFAULT_PORT := 29764
const DEFAULT_ACK_PORT := 29765
const DEFAULT_WEB_PORT := 29777
const EMIT_HZ := 50.0
const TELEMETRY_MAGIC := 0x314E5443  # "CTN1"
const CONTROL_MAGIC := 0x43544E43  # "CTNC"
const HEARTBEAT_MAGIC := 0x43544E4B  # "CTNK"
const SESSION_DONE_MAGIC := 0x43544E44  # "CTND"
const ICT_RESULT_MAGIC := 0x43544E52  # "CTNR"
const PROTOCOL_VERSION := 1
const TELEMETRY_VERSION := 2
# SY135 NEO is a visual variant of SY135. Keep its wire identity identical so
# skin switches preserve the gateway profile, PC001 socket and handshake.
const TELEMETRY_MODELS := {"sy135": 1, "sy135neo": 1, "sy80u": 2, "sy155w": 3}
const CMD_RECORD_START := 1
const CMD_RECORD_STOP := 2
const CMD_SHUTDOWN := 3
const CMD_ICT_START := 4
const CMD_ICT_STOP := 5
const CMD_TIMED_CAN_START := 6
const HEARTBEAT_FLAG_RECORDING := 0x01
const HEARTBEAT_FLAG_PLATFORM_LINUX := 0x02
const HEARTBEAT_FLAG_ICT_HANDSHAKE := 0x04
const HEARTBEAT_TIMEOUT_MS := 2500
const ICT_RESULT_TIMEOUT_MS := 5000

enum GatewayStatus { OFFLINE, ONLINE, RECORDING }

@export var remote_host := "127.0.0.1"
@export var remote_port := DEFAULT_PORT
@export var ack_port := DEFAULT_ACK_PORT
@export var web_port := DEFAULT_WEB_PORT

var _udp: PacketPeerUDP = null
var _ack: PacketPeerUDP = null
var _ack_bound := false
var _last_bind_try_ms := -10000
var _presentation: Node = null
var _chassis: Node = null
var _resolved := false
var _accum := 0.0
var _send_buffer := PackedByteArray()
var _last_heartbeat_ms := -1
var _heartbeat_recording := false
var _gateway_is_linux := false
var _ict_handshake_connected := false
var _ict_active := false
var _ict_requested := false
var _ict_pending_seq := -1
var _ict_active_seq := -1
var _ict_result_deadline_ms := -1
var _last_gateway_error := ""
var _control_seq := 0
var _last_segment_path := ""
var _externally_managed := false
var _external_gateway_enabled := true
var _producer_session := ProducerSession.new()
var _legacy_transport_warned := false


func _ready() -> void:
	# Keep telemetry and session replies live in the pause menu.
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_physics_priority = 110
	_externally_managed = not OS.get_environment("EXCAVATOR_LAUNCHER_SESSION").is_empty()
	_external_gateway_enabled = OS.get_environment("EXCAVATOR_LAUNCHER_MODE") != "simulation"
	if _externally_managed:
		remote_host = "127.0.0.1"
		remote_port = _environment_port("EXCAVATOR_GATEWAY_PORT", DEFAULT_PORT)
		ack_port = _environment_port("EXCAVATOR_GATEWAY_ACK_PORT", DEFAULT_ACK_PORT)
		web_port = _environment_port("EXCAVATOR_GATEWAY_WEB_PORT", DEFAULT_WEB_PORT)
		if _external_gateway_enabled:
			_ict_requested = true
			_ensure_ack_bound()


func _ensure_ack_bound() -> bool:
	if _ack_bound:
		return true
	_ack = PacketPeerUDP.new()
	_ack_bound = _ack.bind(ack_port, "127.0.0.1") == OK
	return _ack_bound


func _physics_process(delta: float) -> void:
	if not _externally_managed or not _external_gateway_enabled:
		return
	if not _ack_bound \
			and Time.get_ticks_msec() - _last_bind_try_ms > 2000:
		_last_bind_try_ms = Time.get_ticks_msec()
		_ensure_ack_bound()
	_poll_heartbeats()
	_service_producer_session()
	_expire_ict_handshake_if_stale()
	_expire_ict_result_if_stale()
	# Keep publishing the frozen pose during pause so external CAN stays live.
	if not _producer_session.ready():
		_accum = 0.0
		return
	# Model readiness gates physical samples only. Heartbeats, ICT replies and
	# deadlines must keep advancing during demo startup and map replacement.
	if _externally_managed and OS.get_environment("EXCAVATOR_LAUNCHER_MODE") == "demo":
		var product := get_tree().root.find_child("ProductSession", true, false)
		if product == null or product.get("active_model_id") != OS.get_environment("EXCAVATOR_DEMO_MODEL").replace("sy135neo", "sy135"):
			_accum = 0.0
			return
	_accum += delta
	if _accum < 1.0 / EMIT_HZ:
		return
	_accum = fmod(_accum, 1.0 / EMIT_HZ)
	_resolve_once()
	if _presentation == null or not _presentation.has_method("get_frame_node"):
		return
	var packet := _build_packet(Time.get_ticks_msec())
	if packet.is_empty():
		return
	_send_payload(packet)


func _exit_tree() -> void:
	if _producer_session.mode == "scoped" and _udp != null:
		_udp.put_packet(_producer_session.envelope(PackedByteArray(), ProducerSession.KIND_RELEASE))
	if _udp != null:
		_udp.close()
	if _ack != null and _ack_bound:
		_ack.close()


## --- public API for the operator panel ---

func _heartbeat_fresh(window_ms := HEARTBEAT_TIMEOUT_MS) -> bool:
	return _last_heartbeat_ms >= 0 \
		and Time.get_ticks_msec() - _last_heartbeat_ms <= window_ms


func get_status() -> int:
	if not _heartbeat_fresh() or not _producer_session.ready():
		return GatewayStatus.OFFLINE
	if _heartbeat_recording:
		return GatewayStatus.RECORDING
	return GatewayStatus.ONLINE


func is_gateway_online() -> bool:
	return get_status() != GatewayStatus.OFFLINE


func set_recording(enabled: bool) -> void:
	if is_gateway_online():
		_send_control(CMD_RECORD_START if enabled else CMD_RECORD_STOP)


func is_linux_gateway() -> bool:
	return _gateway_is_linux


func is_ict_handshake_connected() -> bool:
	return _ict_handshake_connected and is_gateway_online()


func is_ict_active() -> bool:
	return _ict_active


func is_ict_requested() -> bool:
	return _ict_requested


func is_ict_connecting() -> bool:
	return _ict_requested and not _ict_active and _ict_pending_seq >= 0


func set_ict_connected(enabled: bool) -> void:
	if not _externally_managed or not _external_gateway_enabled:
		return
	_ict_requested = enabled
	if not enabled:
		_ict_active = false
		_ict_pending_seq = -1
		_ict_active_seq = -1
		_ict_result_deadline_ms = -1
		_send_control(CMD_ICT_STOP)
	elif is_gateway_online():
		_activate_ict()


func trigger_timed_can() -> bool:
	if not is_gateway_online():
		_last_gateway_error = "CAN gateway is offline; timed frame was not started"
		return false
	return _send_control(CMD_TIMED_CAN_START) >= 0


func _activate_ict() -> void:
	if not _ict_requested or _ict_active or _ict_pending_seq >= 0:
		return
	_ict_pending_seq = _send_control(CMD_ICT_START)
	if _ict_pending_seq < 0:
		return
	_ict_result_deadline_ms = Time.get_ticks_msec() + ICT_RESULT_TIMEOUT_MS
	ict_link_status_changed.emit(_ict_handshake_connected, _gateway_is_linux)


func _expire_ict_result_if_stale() -> void:
	if _ict_pending_seq < 0 or Time.get_ticks_msec() < _ict_result_deadline_ms:
		return
	# The Gateway can still be blocked in the privileged can0 helper. Queueing
	# STOP before clearing local state makes a late setup success self-cancel.
	_send_control(CMD_ICT_STOP)
	_ict_pending_seq = -1
	_ict_result_deadline_ms = -1
	_ict_requested = false
	_ict_active = false
	_set_gateway_error("ICT connection timed out before Gateway acknowledged transport readiness")
	ict_link_status_changed.emit(_ict_handshake_connected, _gateway_is_linux)


func _handle_ict_result(packet: PackedByteArray) -> void:
	if packet.size() < 14 or packet[4] != PROTOCOL_VERSION or packet[5] != CMD_ICT_START:
		return
	var request_seq := _read_u32(packet, 6)
	var result_code := _read_u16(packet, 10)
	var detail_len := _read_u16(packet, 12)
	if detail_len > 160 or packet.size() != 14 + detail_len:
		return
	var matches_pending := request_seq == _ict_pending_seq
	var matches_active := request_seq == _ict_active_seq
	if not matches_pending and not matches_active:
		return
	var detail_bytes := packet.slice(14)
	var detail := detail_bytes.get_string_from_utf8()
	if detail.to_utf8_buffer() != detail_bytes:
		return
	if result_code == 0:
		if matches_active:
			return
		_ict_active = true
		_ict_active_seq = request_seq
		_ict_pending_seq = -1
		_ict_result_deadline_ms = -1
		_last_gateway_error = ""
	else:
		_ict_active = false
		_ict_requested = false
		_ict_pending_seq = -1
		_ict_active_seq = -1
		_ict_result_deadline_ms = -1
		_set_gateway_error(_ict_result_message(result_code, detail))
	ict_link_status_changed.emit(_ict_handshake_connected, _gateway_is_linux)


func _ict_result_message(code: int, detail: String) -> String:
	var category: String = String({
		1: "Gateway has no ICT transport",
		2: "can0 is missing; check the USB-CAN adapter and driver",
		3: "can0 setup helper or sudoers authorization is unavailable",
		4: "can0 privileged setup failed",
		5: "can0 did not pass readiness verification",
		6: "Linux AF_CAN is unavailable",
		7: "Gateway could not bind can0",
		8: "SocketCAN frame sending failed",
		9: "Gateway ICT transport failed internally",
	}.get(code, "Gateway returned an unknown ICT result"))
	return category if detail.is_empty() else "%s (%s)" % [category, detail]


func _set_gateway_error(message: String) -> void:
	_last_gateway_error = message
	push_warning(message)


func _set_ict_link_state(handshake_connected: bool, platform_linux: bool) -> void:
	if (
		_ict_handshake_connected == handshake_connected
		and _gateway_is_linux == platform_linux
	):
		return
	_ict_handshake_connected = handshake_connected
	_gateway_is_linux = platform_linux
	ict_link_status_changed.emit(_ict_handshake_connected, _gateway_is_linux)


func _expire_ict_handshake_if_stale() -> void:
	if not _ict_handshake_connected:
		return
	if (
		_last_heartbeat_ms < 0
		or Time.get_ticks_msec() - _last_heartbeat_ms > HEARTBEAT_TIMEOUT_MS
	):
		_set_ict_link_state(false, _gateway_is_linux)


func get_last_gateway_error() -> String:
	return _last_gateway_error


func set_ict_pending_for_test(request_seq: int) -> void:
	_ict_requested = true
	_ict_active = false
	_ict_pending_seq = request_seq
	_ict_active_seq = -1
	_ict_result_deadline_ms = Time.get_ticks_msec() + ICT_RESULT_TIMEOUT_MS


func handle_ict_result_for_test(packet: PackedByteArray) -> void:
	_handle_ict_result(packet)


func expire_ict_result_for_test() -> void:
	_ict_result_deadline_ms = 0
	_expire_ict_result_if_stale()


func get_control_sequence_for_test() -> int:
	return _control_seq


func _poll_heartbeats() -> void:
	if _ack != null and _ack_bound:
		for _index in range(128):
			if _ack.get_available_packet_count() == 0:
				break
			var packet := _ack.get_packet()
			if not _is_gateway_peer(_ack):
				continue
			if packet.size() == 16 and _read_u32(packet, 0) == HEARTBEAT_MAGIC \
					and packet[4] == PROTOCOL_VERSION:
				var was_legacy := _producer_session.mode == "legacy"
				var was_capable := _producer_session.capability_seen
				_producer_session.observe_capability((packet[5] & ProducerSession.CAPABILITY_FLAG) != 0)
				if not was_capable and _producer_session.capability_seen:
					_clear_producer_runtime()
				if _producer_session.mode == "legacy":
					if not was_legacy and not _legacy_transport_warned:
						_legacy_transport_warned = true
						push_warning("Gateway uses legacy transport; game restart requires Gateway restart")
					_handle_gateway_reply(packet)
			elif _producer_session.mode == "legacy":
				_handle_gateway_reply(packet)
	if _udp != null:
		for _index in range(128):
			if _udp.get_available_packet_count() == 0:
				break
			var packet := _udp.get_packet()
			if not _is_gateway_peer(_udp):
				continue
			if _producer_session.receive_registration(packet, Time.get_ticks_msec()):
				_clear_producer_runtime()
				_activate_ict()
				continue
			var payload: PackedByteArray = _producer_session.unwrap(packet)
			if not payload.is_empty():
				_handle_gateway_reply(payload)


func _is_gateway_peer(peer: PacketPeerUDP) -> bool:
	var expected_host := "127.0.0.1" if remote_host == "localhost" else remote_host
	return peer.get_packet_ip() == expected_host and peer.get_packet_port() == remote_port


func _handle_gateway_reply(packet: PackedByteArray) -> void:
	if packet.size() == 16 and _read_u32(packet, 0) == HEARTBEAT_MAGIC \
			and packet[4] == PROTOCOL_VERSION:
		if _externally_managed and _producer_session.mode == "legacy" and not _heartbeat_fresh():
			_ict_active = false
			_ict_pending_seq = -1
			_ict_active_seq = -1
		_heartbeat_recording = (packet[5] & HEARTBEAT_FLAG_RECORDING) != 0
		_last_heartbeat_ms = Time.get_ticks_msec()
		_producer_session.note_heartbeat(_last_heartbeat_ms)
		if _ict_requested:
			_activate_ict()
		_set_ict_link_state(
			(packet[5] & HEARTBEAT_FLAG_ICT_HANDSHAKE) != 0,
			(packet[5] & HEARTBEAT_FLAG_PLATFORM_LINUX) != 0,
		)
	elif packet.size() > 8 and _read_u32(packet, 0) == SESSION_DONE_MAGIC \
			and packet[4] == PROTOCOL_VERSION:
		var path_bytes := packet.slice(8)
		var path := path_bytes.get_string_from_utf8()
		if path.to_utf8_buffer() == path_bytes:
			_last_segment_path = path
	elif packet.size() >= 14 and _read_u32(packet, 0) == ICT_RESULT_MAGIC:
		_handle_ict_result(packet)


func _service_producer_session() -> void:
	var was_scoped := _producer_session.mode == "scoped"
	if _producer_session.mode == "legacy" and _last_heartbeat_ms >= 0 and not _heartbeat_fresh():
		_reset_producer_session()
	var packet: PackedByteArray = _producer_session.next_packet(Time.get_ticks_msec())
	if was_scoped and _producer_session.mode != "scoped":
		_clear_producer_runtime()
	if not packet.is_empty():
		_ensure_udp()
		_udp.put_packet(packet)


func _clear_producer_runtime() -> void:
	# Never replay old epoch commands or accept its cached ICT acknowledgment.
	_ict_requested = _ict_requested or _ict_active or _ict_pending_seq >= 0
	_ict_active = false
	_ict_active_seq = -1
	_ict_pending_seq = -1
	_ict_result_deadline_ms = -1
	_last_heartbeat_ms = -1
	_heartbeat_recording = false
	_accum = 0.0
	_set_ict_link_state(false, false)


func _reset_producer_session() -> void:
	_producer_session.restart()
	_clear_producer_runtime()


func _ensure_udp() -> void:
	if _udp == null:
		_udp = PacketPeerUDP.new()
	_udp.set_dest_address(remote_host, remote_port)


func _send_payload(payload: PackedByteArray) -> bool:
	if not _producer_session.ready():
		return false
	_ensure_udp()
	var packet := _producer_session.envelope(payload) if _producer_session.mode == "scoped" else payload
	return _udp.put_packet(packet) == OK

func get_last_segment_path() -> String:
	return _last_segment_path


func set_last_segment_path(path: String) -> void:
	_last_segment_path = path


func _send_control(cmd: int) -> int:
	if not _externally_managed or not _external_gateway_enabled or cmd == CMD_SHUTDOWN:
		return -1
	if not _send_payload(_build_control_packet(cmd, _control_seq + 1)):
		return -1
	_control_seq += 1
	return _control_seq


static func _build_control_packet(cmd: int, seq: int) -> PackedByteArray:
	var buffer := StreamPeerBuffer.new()
	buffer.big_endian = false
	buffer.put_32(CONTROL_MAGIC)
	buffer.put_8(PROTOCOL_VERSION)
	buffer.put_8(cmd)
	buffer.put_16(0)
	buffer.put_32(seq)
	return buffer.data_array


static func _read_u32(data: PackedByteArray, offset: int) -> int:
	return data[offset] | (data[offset + 1] << 8) | (data[offset + 2] << 16) | (data[offset + 3] << 24)


static func _read_u16(data: PackedByteArray, offset: int) -> int:
	return data[offset] | (data[offset + 1] << 8)


## --- telemetry streaming ---

func _resolve_once() -> void:
	var scene := get_tree().current_scene if get_tree() != null else null
	if _resolved and is_instance_valid(_presentation) and is_instance_valid(_chassis) \
		and _presentation.is_inside_tree() and _chassis.is_inside_tree() \
		and scene != null and scene.is_ancestor_of(_presentation):
		return
	# Autoload supervision outlives a map reload; retired frames cannot emit CAN.
	_resolved = false
	_presentation = null
	_chassis = null
	if scene == null or not scene.is_inside_tree():
		return
	_presentation = scene.get_node_or_null("MotionPresentation")
	_chassis = scene.get_node_or_null("ChassisMotionRoot")
	_resolved = _presentation != null and _chassis != null


func _build_packet(tick_ms: int) -> PackedByteArray:
	_send_buffer.clear()
	var active_model: String = _presentation.get_active_model_id()
	var elevation_only := active_model == "sy205"
	# Unsupported rigs must never be transmitted with another machine's layout.
	if not TELEMETRY_MODELS.has(active_model) and not elevation_only:
		return PackedByteArray()
	var header := StreamPeerBuffer.new()
	header.big_endian = false
	header.put_32(0x31564c45 if elevation_only else TELEMETRY_MAGIC)
	header.put_8(3 if active_model == "sy155w" else TELEMETRY_VERSION)
	var attachment := String(_presentation.get_active_attachment_id()) if _presentation.has_method("get_active_attachment_id") else ""
	var tool_code := 0 if attachment in ["", "none+standard_bucket"] else (1 if attachment == "rigid+standard_bucket" else 2)
	var scene_tooth: Variant = _presentation.center_tooth_world() if _presentation.has_method("center_tooth_world") else null
	header.put_8(tool_code | (128 if scene_tooth != null else 0))
	header.put_16(4 if elevation_only else TELEMETRY_MODELS[active_model])
	header.put_64(tick_ms)
	_send_buffer.append_array(header.data_array)

	var frame_names := FRAME_NAMES.duplicate()
	if active_model == "sy155w":
		frame_names.append("boom_fold")
	for frame_name in frame_names:
		var node := (_presentation.get_local_axis_node(frame_name) if frame_name == "boom_fold"
			else _presentation.get_frame_node(frame_name)) as Node3D
		if node == null:
			return PackedByteArray()
		var transform := node.global_transform
		var quat := transform.basis.get_rotation_quaternion()
		var origin := transform.origin
		_send_buffer.append_array(_pack_floats([
			quat.x, quat.y, quat.z, quat.w,
			origin.x, origin.y, origin.z,
		]))

	var swing_rad := _swing_angle_rad()
	var speeds := _track_speeds()
	_send_buffer.append_array(_pack_floats([
		swing_rad, speeds.x, speeds.y, scene_tooth.y if scene_tooth != null else 0.0, 0.0,
	]))
	return _send_buffer


func _swing_angle_rad() -> float:
	var chassis_node := _presentation.get_frame_node("base_link") as Node3D
	var upper_node := _presentation.get_frame_node("upper_structure_link") as Node3D
	if chassis_node == null or upper_node == null:
		return 0.0
	var rel := chassis_node.global_transform.basis.get_rotation_quaternion().inverse() \
		* upper_node.global_transform.basis.get_rotation_quaternion()
	return rel.get_euler().y


func _track_speeds() -> Vector2:
	# Physics snapshots retain pre-pause velocity; the paused machine is stationary.
	if get_tree().paused:
		return Vector2.ZERO
	# jolt_authoritative: true track speeds live in the runtime's post-step
	# snapshot; locomotion_state stays zero on that path. The runtime node is
	# added to the chassis controller's PARENT (see
	# TrackedChassisController._connect_runtime), so look there first.
	if _chassis != null:
		var owner_node := _chassis.get_parent() if _chassis.get_parent() != null else _chassis
		var runtime := owner_node.get_node_or_null("JoltChassisTrackRuntime")
		if runtime != null and "get_status_snapshot" in runtime:
			var status: Dictionary = runtime.call("get_status_snapshot")
			return Vector2(float(status.get("left_speed_mps", 0.0)), float(status.get("right_speed_mps", 0.0)))
	if _chassis != null and "locomotion_state" in _chassis and _chassis.locomotion_state != null:
		var state: TrackedLocomotionState = _chassis.locomotion_state
		return Vector2(state.left_speed_mps, state.right_speed_mps)
	return Vector2.ZERO


static func _pack_floats(values: Array) -> PackedByteArray:
	var buffer := StreamPeerBuffer.new()
	buffer.big_endian = false
	for value in values:
		buffer.put_float(float(value))
	return buffer.data_array


const FRAME_NAMES: Array[String] = [
	"base_link", "upper_structure_link", "boom_link", "arm_link", "bucket_link",
]


func is_externally_managed() -> bool:
	return _externally_managed


func external_gateway_reconnected() -> void:
	if not _externally_managed or not _external_gateway_enabled:
		return
	_ict_requested = true
	_reset_producer_session()


func can_request_gateway_restart() -> bool:
	return _externally_managed and _external_gateway_enabled


func request_gateway_restart() -> bool:
	if not can_request_gateway_restart():
		return false
	var launcher := get_node_or_null("/root/LauncherSession")
	if launcher != null and launcher.has_method("request_gateway_restart"):
		launcher.request_gateway_restart()
		return true
	_last_gateway_error = "Gateway 由 Launcher 管理，请使用 Launcher 重新连接"
	return false


static func _environment_port(name: String, fallback: int) -> int:
	var value := OS.get_environment(name)
	if value.is_valid_int() and value.to_int() > 0 and value.to_int() <= 65535:
		return value.to_int()
	return fallback
