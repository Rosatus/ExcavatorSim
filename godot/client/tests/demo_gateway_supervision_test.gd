extends SceneTree

var failures: Array[String] = []

class BridgeProbe extends "res://scripts/can_telemetry_bridge.gd":
	var telemetry_attempts := 0
	var controls: Array[int] = []
	func _resolve_once() -> void:
		_presentation = self
	func get_frame_node(_frame_name: String) -> Node3D:
		return null
	func _build_packet(_tick_ms: int) -> PackedByteArray:
		telemetry_attempts += 1
		return PackedByteArray()
	func _send_control(cmd: int) -> int:
		controls.append(cmd)
		return controls.size()

class ProductStub extends Node:
	var active_model_id := "sy205"


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	root.get_node("CanTelemetryBridge").set_physics_process(false)
	var bridge := BridgeProbe.new()
	bridge.auto_spawn = false
	root.add_child(bridge)
	bridge.set_physics_process(false)
	bridge._externally_managed = true
	bridge._external_gateway_enabled = true
	bridge._ack = PacketPeerUDP.new()
	_check(bridge._ack.bind(0, "127.0.0.1") == OK, "test ACK socket binds")
	bridge._ack_bound = true
	bridge._ack_port_bound = bridge._ack.get_local_port()
	bridge._last_heartbeat_ms = Time.get_ticks_msec()
	bridge._ict_pending_seq = 7
	bridge._ict_requested = true
	bridge._ict_result_deadline_ms = Time.get_ticks_msec() + 5000
	OS.set_environment("EXCAVATOR_LAUNCHER_MODE", "demo")
	OS.set_environment("EXCAVATOR_DEMO_MODEL", "sy135neo")
	var sender := PacketPeerUDP.new()
	_check(sender.bind(0, "127.0.0.1") == OK, "test Gateway binds source endpoint")
	bridge.remote_port = sender.get_local_port()
	sender.set_dest_address("127.0.0.1", bridge._ack_port_bound)
	var heartbeat := PackedByteArray()
	heartbeat.resize(16)
	heartbeat.encode_u32(0, bridge.HEARTBEAT_MAGIC)
	heartbeat[4] = bridge.PROTOCOL_VERSION
	heartbeat[5] = bridge.HEARTBEAT_FLAG_ICT_HANDSHAKE
	sender.put_packet(heartbeat)
	var result := PackedByteArray()
	result.resize(14)
	result.encode_u32(0, bridge.ICT_RESULT_MAGIC)
	result[4] = bridge.PROTOCOL_VERSION
	result[5] = bridge.CMD_ICT_START
	result.encode_u32(6, 7)
	sender.put_packet(result)
	var receive_deadline := Time.get_ticks_msec() + 1000
	while bridge._ack.get_available_packet_count() < 2 and Time.get_ticks_msec() < receive_deadline:
		await process_frame
	_check(bridge._ack.get_available_packet_count() == 2, "both gateway datagrams arrive")
	bridge._physics_process(0.1)
	_check(bridge._ack.get_available_packet_count() == 0, "missing demo scene still drains gateway replies")
	_check(bridge.is_ict_active(), "missing demo scene still accepts matching ICT result")
	_check(bridge.is_ict_handshake_connected(), "missing demo scene still updates handshake status")
	_check(bridge.telemetry_attempts == 0, "missing demo scene emits no telemetry")

	var product := ProductStub.new()
	product.name = "ProductSession"
	root.add_child(product)
	bridge._physics_process(0.1)
	_check(bridge.telemetry_attempts == 0, "wrong demo model emits no telemetry")
	product.active_model_id = "sy135"
	bridge._physics_process(0.1)
	_check(bridge.telemetry_attempts == 1, "matching demo model permits telemetry")

	paused = true
	for mode in ["demo", "can"]:
		OS.set_environment("EXCAVATOR_LAUNCHER_MODE", mode)
		var before := bridge.telemetry_attempts
		bridge._physics_process(0.1)
		_check(bridge.telemetry_attempts > before, "paused managed mode continues telemetry: " + mode)
		_check(bridge._track_speeds() == Vector2.ZERO, "paused machine reports stationary tracks")
	bridge._externally_managed = false
	var before_direct := bridge.telemetry_attempts
	bridge._physics_process(0.1)
	_check(bridge.telemetry_attempts > before_direct, "paused standalone continues telemetry")
	bridge._externally_managed = true
	OS.set_environment("EXCAVATOR_LAUNCHER_MODE", "demo")
	var before_missing := bridge.telemetry_attempts
	product.free()
	bridge._last_heartbeat_ms = Time.get_ticks_msec() - bridge.HEARTBEAT_TIMEOUT_MS - 1
	# Keep transport registered while testing the distinct legacy ICT deadline.
	bridge._producer_session.mode = "scoped"
	bridge._producer_session.token = "11".repeat(16).hex_decode()
	bridge._producer_session._last_reply_ms = Time.get_ticks_msec()
	bridge._ict_pending_seq = 8
	bridge._ict_result_deadline_ms = Time.get_ticks_msec() - 1
	bridge._physics_process(0.1)
	_check(not bridge._ict_handshake_connected, "paused demo without scene expires stale handshake")
	_check(not bridge.is_ict_connecting() and not bridge.is_ict_requested(), "paused demo expires pending ICT")
	_check(bridge.controls == [bridge.CMD_ICT_STOP], "expired ICT sends one compensating stop")
	_check(bridge.telemetry_attempts == before_missing, "paused demo without model emits no telemetry")
	paused = false

	OS.unset_environment("EXCAVATOR_LAUNCHER_MODE")
	OS.unset_environment("EXCAVATOR_DEMO_MODEL")
	sender.close()
	bridge.free()
	if failures.is_empty():
		print("DEMO_GATEWAY_SUPERVISION_TEST_PASSED")
	else:
		for failure in failures:
			push_error(failure)
	quit(0 if failures.is_empty() else 1)


func _check(value: bool, description: String) -> void:
	if not value:
		failures.append(description)
