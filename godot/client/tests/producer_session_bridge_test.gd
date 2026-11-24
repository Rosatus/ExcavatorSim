extends SceneTree

const Session := preload("res://scripts/producer_session_client.gd")
var failures: Array[String] = []
var server := PacketPeerUDP.new()
var bridge: Node
var client_port := 0

class BridgeProbe extends "res://scripts/can_telemetry_bridge.gd":
	var telemetry_attempts := 0
	func _resolve_once() -> void:
		_presentation = self
	func get_frame_node(_frame_name: String) -> Node3D:
		return null
	func _build_packet(_tick_ms: int) -> PackedByteArray:
		telemetry_attempts += 1
		return PackedByteArray([1, 2, 3])


class ExitOwnershipProbe extends "res://scripts/can_telemetry_bridge.gd":
	var killed_pids: Array[int] = []
	func _ready() -> void:
		pass
	func _kill_gateway_tree(pid: int) -> void:
		killed_pids.append(pid)


func _init() -> void:
	call_deferred("_run")


func _pump() -> void:
	for _index in 3:
		await process_frame
	bridge._physics_process(0.1)


func _receive() -> Array:
	await _pump()
	var packets: Array = []
	while server.get_available_packet_count() > 0:
		packets.append(server.get_packet())
		client_port = server.get_packet_port()
	return packets


func _registration(packets: Array, action: String) -> Dictionary:
	for packet in packets:
		if packet.size() > 0 and packet[0] == 123:
			var result: Variant = JSON.parse_string(packet.get_string_from_utf8())
			if result is Dictionary and result.get("action") == action:
				return result
	return {}


func _reply_registration(hello: Dictionary, action: String, extra: Dictionary = {}) -> void:
	var reply := {"type": "gateway_producer", "version": 1, "action": action,
		"producer": hello.get("producer", ""), "nonce": hello.get("nonce", "")}
	reply.merge(extra)
	server.set_dest_address("127.0.0.1", client_port)
	server.put_packet(JSON.stringify(reply).to_utf8_buffer())


func _heartbeat(capability: bool = true) -> PackedByteArray:
	var packet := PackedByteArray()
	packet.resize(16)
	packet.encode_u32(0, 0x43544E4B)
	packet[4] = 1
	packet[5] = 4 | (8 if capability else 0)
	return packet


func _wrapped(payload: PackedByteArray, token: String, kind: int = 1) -> PackedByteArray:
	var packet := PackedByteArray([67, 84, 83, 49, 1, kind, 0, 0])
	packet.append_array(token.hex_decode())
	packet.append_array(payload)
	return packet


func _ict(seq: int) -> PackedByteArray:
	var packet := PackedByteArray()
	packet.resize(14)
	packet.encode_u32(0, 0x43544E52)
	packet[4] = 1
	packet[5] = 4
	packet.encode_u32(6, seq)
	return packet


func _run() -> void:
	root.get_node("CanTelemetryBridge").set_physics_process(false)
	bridge = BridgeProbe.new()
	bridge.auto_spawn = false
	root.add_child(bridge)
	bridge.set_physics_process(false)
	bridge._externally_managed = true
	bridge._external_gateway_enabled = true
	bridge._ict_requested = true
	bridge._ack = PacketPeerUDP.new()
	_check(bridge._ack.bind(0, "127.0.0.1") == OK, "ACK bind")
	bridge._ack_bound = true
	_check(server.bind(0, "127.0.0.1") == OK, "server bind")
	bridge.remote_port = server.get_local_port()
	_check(bridge._send_control(1) == -1, "unknown transport sends no control")
	bridge._physics_process(0.1)
	_check(bridge.telemetry_attempts == 0, "unknown transport sends no samples")
	bridge._producer_session.observe_capability(false)
	bridge._ict_pending_seq = 77
	bridge._ict_result_deadline_ms = Time.get_ticks_msec() - 1
	server.set_dest_address("127.0.0.1", bridge._ack.get_local_port())
	server.put_packet(_heartbeat())
	var hello := _registration(await _receive(), "hello")
	_check(not hello.is_empty(), "capability begins hello registration")
	_check(not bridge.is_gateway_online(), "raw capability is not scoped liveness")
	_check(not bridge.is_ict_connecting(), "waiting registration has no false pending ICT")
	_check(bridge._ict_requested, "capability clears legacy pending state before its deadline can cancel ICT")
	var producer: String = bridge._producer_session.producer
	_reply_registration(hello, "challenge", {"challenge": "11".repeat(16)})
	var confirm := _registration(await _receive(), "confirm")
	_check(confirm.get("challenge") == "11".repeat(16), "challenge response uses same nonce and challenge")
	var first_token := "22".repeat(16)
	var wrong_source := PacketPeerUDP.new()
	_check(wrong_source.bind(0, "127.0.0.1") == OK, "wrong-source fixture bind")
	wrong_source.set_dest_address("127.0.0.1", client_port)
	wrong_source.put_packet(JSON.stringify({"type": "gateway_producer", "version": 1,
		"action": "ready", "producer": hello.producer, "nonce": hello.nonce,
		"token": first_token}).to_utf8_buffer())
	await _pump()
	_check(bridge._producer_session.mode == "registering", "wrong source cannot publish ready")
	_reply_registration(hello, "ready", {"token": first_token})
	var ready_packets := await _receive()
	_check(bridge._producer_session.mode == "scoped", "matching ready selects scoped transport")
	var seq: int = bridge._ict_pending_seq
	_check(seq > 0, "ICT waits for ready then starts")
	var found_control := false
	for packet in ready_packets:
		_check(packet.size() >= 24 and packet.slice(0, 4) == PackedByteArray([67, 84, 83, 49]), "scoped traffic never dual-sends legacy")
		if packet.size() == 36:
			found_control = packet == _wrapped(bridge._build_control_packet(4, seq), first_token)
	_check(found_control, "control envelope preserves inner control bytes")
	server.set_dest_address("127.0.0.1", bridge._ack.get_local_port())
	server.put_packet(_ict(seq))
	await _pump()
	_check(not bridge.is_ict_active(), "raw ICT ignored after capability")
	server.set_dest_address("127.0.0.1", client_port)
	server.put_packet(_wrapped(_ict(seq), "33".repeat(16)))
	await _pump()
	_check(not bridge.is_ict_active(), "wrong token cannot acknowledge ICT")
	var malformed := _wrapped(_ict(seq), first_token)
	malformed[6] = 1
	server.put_packet(malformed)
	wrong_source.put_packet(_wrapped(_ict(seq), first_token))
	await _pump()
	_check(not bridge.is_ict_active(), "malformed wrapper and wrong source cannot acknowledge ICT")
	wrong_source.close()
	server.put_packet(_wrapped(_ict(seq), first_token))
	server.put_packet(_wrapped(_heartbeat(), first_token))
	await _pump()
	_check(bridge.is_ict_active() and bridge.is_gateway_online(), "matching token establishes ICT and online")
	_check(bridge._ict_pending_seq == -1, "first heartbeat does not restart acknowledged ICT")
	await _receive()
	paused = true
	var attempts: int = bridge.telemetry_attempts
	bridge._producer_session._next_send_ms = 0
	var paused_packets := await _receive()
	_check(paused_packets.has(_wrapped(PackedByteArray(), first_token, 2)), "paused session sends keepalive")
	_check(bridge.telemetry_attempts > attempts, "paused session continues samples")
	_check(paused_packets.has(_wrapped(PackedByteArray([1, 2, 3]), first_token)), "paused telemetry reaches UDP peer")
	_check(bridge._track_speeds() == Vector2.ZERO, "paused track speeds are zero")
	attempts = bridge.telemetry_attempts
	paused = false
	OS.set_environment("EXCAVATOR_LAUNCHER_MODE", "demo")
	OS.set_environment("EXCAVATOR_DEMO_MODEL", "sy135neo")
	bridge._producer_session._next_send_ms = 0
	var loading_packets := await _receive()
	_check(loading_packets.has(_wrapped(PackedByteArray(), first_token, 2)), "loading scene keeps session alive")
	_check(bridge.telemetry_attempts == attempts, "loading demo emits no samples")
	OS.unset_environment("EXCAVATOR_LAUNCHER_MODE")
	OS.unset_environment("EXCAVATOR_DEMO_MODEL")
	bridge._producer_session._last_reply_ms = Time.get_ticks_msec() - 2501
	var new_hello := _registration(await _receive(), "hello")
	_check(not new_hello.is_empty() and new_hello.nonce != hello.nonce, "timeout rotates negotiation nonce")
	_check(bridge._producer_session.producer == producer, "timeout preserves process identity")
	_check(not bridge.is_ict_active() and not bridge.is_ict_connecting(), "timeout retires old ICT pending state")
	_reply_registration(hello, "ready", {"token": first_token})
	await _pump()
	_check(bridge._producer_session.mode == "registering", "stale ready cannot restore old session")
	_reply_registration(new_hello, "challenge", {"challenge": "44".repeat(16)})
	await _receive()
	var second_token := "55".repeat(16)
	_reply_registration(new_hello, "ready", {"token": second_token})
	await _receive()
	server.set_dest_address("127.0.0.1", client_port)
	server.put_packet(_wrapped(_heartbeat(), first_token))
	await _pump()
	_check(not bridge.is_gateway_online(), "retired token cannot refresh online status")
	server.put_packet(_wrapped(_heartbeat(), second_token))
	await _pump()
	_check(bridge.is_gateway_online(), "new Gateway token restores online status")
	server.set_dest_address("127.0.0.1", bridge._ack.get_local_port())
	server.put_packet(_heartbeat(false))
	await _pump()
	_check(bridge._producer_session.mode == "scoped", "old heartbeat cannot downgrade scoped transport")
	bridge.external_gateway_reconnected()
	var reconnect := _registration(await _receive(), "hello")
	_check(reconnect.get("producer") == producer and reconnect.get("nonce") != new_hello.nonce,
		"explicit reconnect rotates nonce while preserving producer")
	_check(not bridge.is_gateway_online() and not bridge.is_ict_connecting(),
		"explicit reconnect clears old status and pending ICT")
	var final_token := "66".repeat(16)
	_reply_registration(reconnect, "ready", {"token": final_token})
	await _receive()
	bridge.free()
	await process_frame
	var exit_packets: Array = []
	while server.get_available_packet_count() > 0:
		exit_packets.append(server.get_packet())
	_check(exit_packets == [_wrapped(PackedByteArray(), final_token, 3)], "managed exit releases without shutdown")
	bridge = BridgeProbe.new()
	bridge.auto_spawn = false
	root.add_child(bridge)
	bridge.set_physics_process(false)
	bridge._externally_managed = false
	bridge._gateway_detached = true
	bridge.remote_port = server.get_local_port()
	bridge._producer_session.mode = "scoped"
	bridge._producer_session.token = final_token.hex_decode()
	bridge._ensure_udp()
	bridge._udp.put_packet(_wrapped(PackedByteArray(), final_token, 2))
	await process_frame
	var direct_port := 0
	while server.get_available_packet_count() > 0:
		server.get_packet()
		direct_port = server.get_packet_port()
	var direct_shutdown := _wrapped(bridge._build_control_packet(3, 1), final_token)
	bridge.free()
	await process_frame
	_check(server.get_available_packet_count() == 1, "direct exit emits one scoped shutdown")
	if server.get_available_packet_count() > 0:
		_check(server.get_packet() == direct_shutdown and server.get_packet_port() == direct_port,
			"direct exit shutdown retains registered source peer")
	server.close()
	for pending_mode in ["unknown", "registering"]:
		var pending := ExitOwnershipProbe.new()
		root.add_child(pending)
		pending.set_physics_process(false)
		pending._externally_managed = false
		pending._gateway_pid = 12345
		pending._producer_session.mode = pending_mode
		root.remove_child(pending)
		_check(pending.killed_pids == [12345], "unnegotiated exit retires exact owned child")
		pending.free()
	var managed := ExitOwnershipProbe.new()
	root.add_child(managed)
	managed.set_physics_process(false)
	managed._externally_managed = true
	managed._gateway_pid = 12345
	root.remove_child(managed)
	_check(managed.killed_pids.is_empty(), "managed exit never kills an external child")
	managed.free()
	var detached := ExitOwnershipProbe.new()
	root.add_child(detached)
	detached.set_physics_process(false)
	detached._externally_managed = false
	detached._gateway_detached = true
	root.remove_child(detached)
	_check(detached.killed_pids.is_empty(), "unnegotiated detached exit cannot kill unknown owner")
	detached.free()
	var legacy := Session.new()
	legacy.observe_capability(false)
	_check(legacy.ready() and legacy.mode == "legacy", "old Gateway has explicit legacy compatibility")
	for failure in failures:
		push_error(failure)
	print("PRODUCER_SESSION_BRIDGE_TEST_", "PASSED" if failures.is_empty() else "FAILED")
	quit(0 if failures.is_empty() else 1)


func _check(value: bool, description: String) -> void:
	if not value:
		failures.append(description)
