extends SceneTree
## E2E for the CAN gateway supervision flow: autoload spawns python gateway,
## heartbeat flips status ONLINE, recording writes CSV rows, stop closes it.
## Skips gracefully when python is unavailable.

const MAIN_SCENE := "res://scenes/main.tscn"
const OUTPUT_DIR := "res://../../output/can_gateway"
const SETTLE_FRAMES := 30
const TEST_GATEWAY_PORT := 39764
const TEST_ACK_PORT := 39765
const TEST_ICT_PORT := 39774
const TEST_ICT_RESTART_PORT := 39775
const TEST_WEB_PORT := 39777


var _failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	if _python_available() != true:
		print("can_gateway_e2e: SKIP (python not on PATH)")
		quit(0)
		return
	var bridge := root.get_node_or_null("CanTelemetryBridge")
	if bridge == null:
		print("FAIL: CanTelemetryBridge autoload missing")
		quit(1)
		return
	var gateway_python := ProjectSettings.globalize_path(
		"res://../../.pixi/envs/gateway/python.exe"
	)
	if OS.get_name() == "Windows" and FileAccess.file_exists(gateway_python):
		var dev_script := ProjectSettings.globalize_path("res://../../tools/can_gateway/gateway.py").simplify_path()
		_check(bridge.call("_resolve_gateway_python", dev_script) == gateway_python.simplify_path(),
			"default development launcher resolves the gateway Pixi interpreter")
		bridge.python_command = gateway_python
		_check(bridge.call("_resolve_gateway_python", dev_script) == gateway_python,
			"explicit gateway interpreter override is preserved")
	# Avoid colliding with a running packaged product on the production ports.
	bridge.remote_port = TEST_GATEWAY_PORT
	var existing_ack := bridge.get("_ack") as PacketPeerUDP
	if existing_ack != null:
		existing_ack.close()
	bridge.set("_ack_bound", false)
	bridge.ack_port = TEST_ACK_PORT
	bridge.web_port = TEST_WEB_PORT
	_check(bool(bridge.call("_ensure_ack_bound")),
		"headless E2E binds the isolated gateway heartbeat port")
	var default_endpoint := bridge.get_desired_tcp_endpoint_for_test() as Dictionary
	_check(not bridge.set_tcp_endpoint("not a listener", "5678")
		and bridge.get_desired_tcp_endpoint_for_test() == default_endpoint,
		"invalid Gateway TCP host does not mutate the running endpoint")
	_check(bridge.set_tcp_endpoint("127.0.0.1", str(TEST_ICT_PORT)),
		"test ICT endpoint is valid")
	var gateway_command: PackedStringArray = bridge.call("_resolve_gateway_command")
	_check(
		gateway_command.has("--compat-profile")
		and gateway_command.has("builtin:qml-sy135-ground-truth"),
		"gateway command carries the QML compatibility profile"
	)
	var linux_arguments: PackedStringArray = bridge.call(
		"_gateway_arguments_for_platform", "Linux"
	)
	var windows_arguments: PackedStringArray = bridge.call(
		"_gateway_arguments_for_platform", "Windows"
	)
	_check(
		linux_arguments.has("--mode") and linux_arguments.has("godot-managed"),
		"gateway command selects explicit Godot-managed mode"
	)
	_check(
		linux_arguments.has("--web-port")
		and linux_arguments.has(str(TEST_WEB_PORT)),
		"gateway command carries the isolated Web console port"
	)
	_check(
		linux_arguments.has("--sink") and linux_arguments.has("tcp")
		and linux_arguments.has("--tcp-host")
		and linux_arguments.has("127.0.0.1")
		and linux_arguments.has("--tcp-port")
		and linux_arguments.has(str(TEST_ICT_PORT))
		and not linux_arguments.has("socketcan")
		and not linux_arguments.has("--interface"),
		"Linux gateway command defaults to the shared PC001 TCP endpoint"
	)
	_check(
		windows_arguments.has("--sink") and windows_arguments.has("tcp")
		and windows_arguments.has("--tcp-host")
		and windows_arguments.has("127.0.0.1")
		and windows_arguments.has("--tcp-port")
		and windows_arguments.has(str(TEST_ICT_PORT)),
		"Windows gateway command defaults to the shared PC001 TCP endpoint"
	)
	if OS.get_name() == "Windows":
		_check(gateway_command.has("--sink") and gateway_command.has("tcp")
			and gateway_command.has("--tcp-port") and gateway_command.has(str(TEST_ICT_PORT)),
			"development gateway command carries PC001 TCP endpoint")
	var packed := load(MAIN_SCENE) as PackedScene
	var scene := packed.instantiate()
	root.add_child(scene)
	current_scene = scene
	for i in SETTLE_FRAMES:
		await process_frame
	var session := scene.get_node_or_null("ProductSession") as ProductSession
	if session == null or not session.request_model_switch("sy135") or not session.request_start():
		print("FAIL: SY135 product session did not start")
		quit(1)
		return
	session.set_focused(true)
	for i in 8:
		await physics_frame

	# A stale gateway from an earlier run may hold the port; force a fresh spawn.
	var online := false
	for attempt in 3:
		if bridge.is_gateway_online():
			online = true
			break
		_send_shutdown_probe()
		bridge.respawn_gateway()
		for i in 4:
			await create_timer(0.7).timeout
			if bridge.is_gateway_online():
				online = true
				break
	_check(online, "gateway reaches ONLINE via heartbeat")

	_wipe_output_dir()
	bridge.set_recording(true)
	var start_acked := false
	for i in 15:
		await create_timer(0.1).timeout
		if int(bridge.get_status()) == 2:
			start_acked = true
			break
	_check(start_acked, "gateway acknowledges RECORD_START via heartbeat")
	var rows_after_start := 0
	for i in 50:
		await create_timer(0.1).timeout
		rows_after_start = _count_rows(_newest_csv())
		if rows_after_start > 0:
			break
	_check(rows_after_start > 0, "recording produces CSV data rows")

	bridge.set_recording(false)
	var left_recording := true
	for i in 15:
		await create_timer(0.1).timeout
		if int(bridge.get_status()) != 2:
			left_recording = false
			break
	var rows_final := _count_rows(_newest_csv())
	_check(rows_final >= rows_after_start, "stop keeps the captured segment on disk")
	_check(not left_recording, "status leaves RECORDING after stop")

	_wipe_output_dir()
	bridge.set_recording(true)
	for i in 15:
		await create_timer(0.1).timeout
		if int(bridge.get_status()) == 2:
			break
	_check(bridge.trigger_timed_can(), "timed CAN command accepted while online")
	await create_timer(0.3).timeout
	bridge.set_recording(false)
	await create_timer(0.2).timeout
	_check(_count_can_id(_newest_csv(), "0x18FFF100") >= 5,
		"timed CAN command reaches recording output repeatedly")

	# Platform flag: a Windows-spawned gateway must not report linux.
	_check(bridge.is_linux_gateway() == (OS.get_name() != "Windows"),
		"platform bit matches host OS expectation")
	# ICT command path: unchanged endpoint reuses the process; changed endpoint
	# replaces it and only marks active after the new heartbeat.
	bridge.set_ict_connected(false)
	_check(bridge.is_ict_active() == false, "ICT stop no-op when inactive")
	var original_pid := int(bridge.get_gateway_pid_for_test())
	bridge.set_ict_connected(true)
	_check(not bridge.is_ict_active() and bridge.is_ict_connecting(),
		"ICT connect remains pending until Gateway result")
	_check(await _wait_ict_active(bridge, true),
		"matching Gateway result marks ICT active")
	bridge.set_ict_connected(false)
	_check(bridge.set_tcp_endpoint("127.0.0.1", str(TEST_ICT_PORT)),
		"same ICT endpoint remains valid")
	bridge.set_ict_connected(true)
	_check(int(bridge.get_gateway_pid_for_test()) == original_pid,
		"same ICT endpoint does not restart gateway")
	bridge.set_ict_connected(false)
	_check(bridge.set_tcp_endpoint("127.0.0.1", str(TEST_ICT_RESTART_PORT)),
		"replacement ICT endpoint is valid")
	bridge.set_ict_connected(true)
	var restarted := false
	for i in 80:
		await create_timer(0.1).timeout
		if bridge.is_gateway_online() and bridge.is_ict_active() \
				and int(bridge.get_gateway_pid_for_test()) != original_pid:
			restarted = true
			break
	_check(restarted, "changed ICT endpoint restarts gateway and waits for fresh heartbeat")
	var spawned_endpoint := bridge.get_spawned_tcp_endpoint_for_test() as Dictionary
	_check(String(spawned_endpoint.get("host", "")) == "127.0.0.1"
		and int(spawned_endpoint.get("port", -1)) == TEST_ICT_RESTART_PORT,
		"replacement gateway records the requested ICT endpoint")
	if OS.get_name() == "Windows":
		var ict_client: StreamPeerTCP = await _connect_pc001(TEST_ICT_RESTART_PORT)
		_check(ict_client != null,
			"replacement PC001 listener accepts the unchanged relay handshake")
		if ict_client != null:
			_check(await _wait_ict_handshake(bridge, true),
				"accepted PC001 socket reaches the Godot heartbeat state")
			var skin_switch_pid := int(bridge.get_gateway_pid_for_test())
			for skin in ["sy135neo", "sy135"]:
				_check(session.request_model_switch(skin), "switch skin to %s" % skin)
				await physics_frame
				bridge.call("_resolve_once")
				var skin_packet: PackedByteArray = bridge.call("_build_packet", Time.get_ticks_msec())
				_check(skin_packet.size() == 176 and skin_packet.decode_u16(6) == 1,
					"%s retains SY135 telemetry identity" % skin)
				# Drain pre-switch frames, then prove new data arrives on the same
				# handshaken connection after the gateway consumed the new skin.
				await create_timer(1.0).timeout
				ict_client.poll()
				if ict_client.get_available_bytes() > 0:
					ict_client.get_data(ict_client.get_available_bytes())
				await create_timer(0.3).timeout
				ict_client.poll()
				_check(ict_client.get_status() == StreamPeerTCP.STATUS_CONNECTED
					and ict_client.get_available_bytes() > 0,
					"%s continues CAN output on the original PC001 socket" % skin)
				_check(bridge.is_ict_handshake_connected() and bridge.is_ict_active()
					and int(bridge.get_gateway_pid_for_test()) == skin_switch_pid,
					"%s preserves PC001 handshake and gateway process" % skin)
			await process_frame
			var ict_status_label := (scene.get_node("OperatorUI") as MotionOperatorUI).get_control_for_test("ict_label") as Label
			var ict_status_lamp := (scene.get_node("OperatorUI") as MotionOperatorUI).get_control_for_test("ict_lamp") as Panel
			_check(
				ict_status_label != null and ict_status_label.text == "已握手"
				and ict_status_lamp != null
				and ict_status_lamp.self_modulate.is_equal_approx(Color("67dfa0")),
				"operator indicator turns green only after PC001 handshake",
			)
			bridge.set_ict_connected(false)
			await create_timer(0.6).timeout
			_check(bridge.is_ict_handshake_connected(),
				"disabling ICT forwarding does not hide a live physical handshake")
			_check(ict_status_label != null and ict_status_label.text == "已握手",
				"operator indicator stays green while the physical socket is live")
			ict_client.disconnect_from_host()
			_check(await _wait_ict_handshake(bridge, false),
				"PC001 disconnect clears the Godot heartbeat state")
			await process_frame
			_check(
				ict_status_label != null and ict_status_label.text != "已握手"
				and ict_status_lamp != null
				and ict_status_lamp.self_modulate.is_equal_approx(Color("ef5350")),
				"operator indicator returns to red after PC001 disconnect",
			)
			bridge.set_ict_connected(true)
			var replacement_client: StreamPeerTCP = await _connect_pc001(
				TEST_ICT_RESTART_PORT
			)
			var replacement_handshake := false
			if replacement_client != null:
				replacement_handshake = await _wait_ict_handshake(bridge, true)
			_check(replacement_client != null and replacement_handshake,
				"a replacement PC001 socket restores the handshake state")
			var handshaken_pid := int(bridge.get_gateway_pid_for_test())
			bridge.respawn_gateway()
			_check(not bridge.is_ict_handshake_connected(),
				"gateway restart clears the handshake state immediately")
			if replacement_client != null:
				replacement_client.disconnect_from_host()
			var restart_recovered := false
			for i in 80:
				await create_timer(0.1).timeout
				if (
					bridge.is_gateway_online()
					and int(bridge.get_gateway_pid_for_test()) != handshaken_pid
				):
					restart_recovered = true
					break
			_check(restart_recovered,
				"gateway restart recovers before the E2E test exits")
	bridge.set_ict_connected(false)

	session.request_reset()
	scene.queue_free()
	await process_frame
	if current_scene == scene:
		current_scene = null
	if _failures == 0:
		print("can_gateway_e2e_test: PASS")
		quit(0)
	else:
		print("can_gateway_e2e_test: FAIL (%d)" % _failures)
		quit(1)


func _check(condition: bool, label: String) -> void:
	if condition:
		print("PASS: %s" % label)
	else:
		_failures += 1
		print("FAIL: %s" % label)


func _send_shutdown_probe() -> void:
	var peer := PacketPeerUDP.new()
	peer.set_dest_address("127.0.0.1", TEST_GATEWAY_PORT)
	var buffer := StreamPeerBuffer.new()
	buffer.big_endian = false
	buffer.put_32(0x43544E43)
	buffer.put_8(1)
	buffer.put_8(3)
	buffer.put_16(0)
	buffer.put_32(0)
	peer.put_packet(buffer.data_array)
	peer.close()


func _python_available() -> bool:
	return OS.execute("python", ["--version"], [], true) == 0


func _wipe_output_dir() -> void:
	var dir := DirAccess.open(ProjectSettings.globalize_path(OUTPUT_DIR).simplify_path())
	if dir == null:
		return
	for file in dir.get_files():
		if file.ends_with(".csv"):
			dir.remove(file)


func _newest_csv() -> String:
	var global_dir := ProjectSettings.globalize_path(OUTPUT_DIR).simplify_path()
	var dir := DirAccess.open(global_dir)
	if dir == null:
		return ""
	var best_name := ""
	var best_time := -1
	for file in dir.get_files():
		if not file.ends_with(".csv"):
			continue
		var modified := FileAccess.get_modified_time(global_dir.path_join(file))
		if modified > best_time:
			best_time = modified
			best_name = file
	return "" if best_name.is_empty() else global_dir.path_join(best_name)


func _count_rows(path: String) -> int:
	if path.is_empty() or not FileAccess.file_exists(path):
		return 0
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return 0
	var rows := 0
	var header_seen := false
	while not file.eof_reached():
		var line := file.get_line()
		if not header_seen:
			header_seen = true
		elif not line.strip_edges().is_empty():
			rows += 1
	file.close()
	return rows


func _count_can_id(path: String, can_id: String) -> int:
	if path.is_empty() or not FileAccess.file_exists(path):
		return 0
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return 0
	var count := 0
	while not file.eof_reached():
		var fields := file.get_csv_line()
		if fields.size() > 5 and fields[5] == can_id:
			count += 1
	file.close()
	return count


func _connect_pc001(port: int) -> StreamPeerTCP:
	var client := StreamPeerTCP.new()
	if client.connect_to_host("127.0.0.1", port) != OK:
		return null
	for i in 30:
		client.poll()
		if client.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			break
		await create_timer(0.1).timeout
	if client.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		return null
	for i in 20:
		client.poll()
		if client.get_available_bytes() >= 3:
			break
		await create_timer(0.05).timeout
	if client.get_available_bytes() < 3:
		client.disconnect_from_host()
		return null
	var greeting := client.get_data(3)
	if greeting[0] != OK or (greeting[1] as PackedByteArray).get_string_from_ascii() != "who":
		client.disconnect_from_host()
		return null
	if client.put_data("PC001".to_ascii_buffer()) != OK:
		client.disconnect_from_host()
		return null
	return client


func _wait_ict_handshake(bridge: Node, expected: bool) -> bool:
	for i in 40:
		if bridge.is_ict_handshake_connected() == expected:
			return true
		await create_timer(0.1).timeout
	return bridge.is_ict_handshake_connected() == expected


func _wait_ict_active(bridge: Node, expected: bool) -> bool:
	for i in 40:
		if bridge.is_ict_active() == expected:
			return true
		await create_timer(0.1).timeout
	return bridge.is_ict_active() == expected
