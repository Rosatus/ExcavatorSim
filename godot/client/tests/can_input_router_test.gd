extends SceneTree

var failures := 0
var router: ControllerInputRouter

func _init() -> void:
	call_deferred("_run")

func _expect(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error(message)

func _packet(sequence: int, axes: Dictionary = {}, session: String = "first") -> Dictionary:
	var values: Dictionary = {}
	for name in ControllerInputRouter.AXES: values[name] = 0.0
	values.merge(axes, true)
	return {"version": 1, "type": "controller_state", "device": "can_handheld", "session": session, "sequence": sequence, "connected": true, "mapping_ready": true, "axes": values, "buttons": {"swing_selected": false, "second_boom_selected": false}, "stale": [], "invalid": []}

func _step(packet: Dictionary, now: int, native: Dictionary = {}) -> void:
	_expect(router.ingest(packet, now), "valid snapshot rejected")
	router.tick(now, native)

func _run() -> void:
	router = ControllerInputRouter.new()
	router.runtime_enabled = true
	router.deadzone = 0.08
	router.configure_attachment(true)
	router.configure_local_axes(["boom_swing", "boom_fold"])
	_step(_packet(0), 0)
	_step(_packet(1, {"left_x": 0.7, "right_y": 0.6, "left_travel": 0.5}), 10)
	_expect(router.current_source == "can", "neutral then deliberate CAN operation did not take over")
	_expect(router.read_action("operator_swing_left") > 0.6 and router.read_action("operator_swing_right") == 0, "left-positive CAN swing mapped backwards")
	_expect(router.read_action("operator_boom_raise") > 0.5 and router.read_action("track_left_forward") > 0.4, "simultaneous boom/travel lost")
	_step(_packet(2, {"left_x": 0.7}), 20, {"keyboard": {"operator_swing_right": 1.0}})
	_expect(router.current_source == "can", "keyboard stole held CAN operation")
	_step(_packet(3), 30, {"keyboard": {"operator_swing_right": 1.0}})
	_expect(router.current_source == "can", "held inactive keyboard became deferred takeover")
	_step(_packet(4), 40)
	_step(_packet(5), 50, {"keyboard": {"operator_swing_right": 1.0}})
	_expect(router.current_source == "keyboard" and router.read_action("operator_swing_right") == 1.0, "fresh keyboard operation failed takeover")
	_step(_packet(6, {"left_x": 0.03}), 60)
	_expect(router.current_source == "keyboard", "analog noise stole control")
	_step(_packet(7), 70)
	_step(_packet(8, {"left_aux": 0.9, "right_aux": 0.8}), 80)
	_expect(router.current_source == "can" and router.read_aux("tilt") < -0.8 and router.read_aux("rotate") > 0.7, "independent tilt/rotate mapping failed")
	var selected := _packet(9, {"left_aux": 0.9})
	selected.buttons.swing_selected = true
	_step(selected, 90)
	_expect(router.read_aux("boom_swing") == 0.0 and router.read_aux("tilt") == 0.0, "selector changed function before neutral")
	selected = _packet(10)
	selected.buttons.swing_selected = true
	_step(selected, 100)
	selected = _packet(11, {"left_aux": 0.9})
	selected.buttons.swing_selected = true
	_step(selected, 110)
	_expect(router.read_aux("boom_swing") > 0.8, "neutral selector transition failed")
	selected = _packet(12, {"left_aux": 0.9})
	selected.stale = ["swing_selected"]
	_step(selected, 120)
	_expect(router.read_aux("boom_swing") == 0.0 and router.read_aux("tilt") == 0.0, "stale selector fell through to tilt")
	_expect(not router.ingest(_packet(11), 121), "out-of-order accepted")
	_expect(not router.ingest(_packet(12), 121), "duplicate accepted")
	var bad := _packet(13)
	bad.axes.left_x = NAN
	_expect(not router.ingest(bad, 121), "nonfinite axis accepted")
	bad = _packet(13)
	bad.connected = 1
	_expect(not router.ingest(bad, 121), "numeric connected accepted")
	bad = _packet(13)
	bad.sequence = 1.5
	_expect(not router.ingest(bad, 121), "fractional sequence accepted")
	router.tick(320)
	_expect(not router.get_status_snapshot().connected and router.read_action("operator_swing_left") == 0.0, "UDP timeout failed")
	_step(_packet(13, {"left_x": 0.8}), 330)
	_expect(router.read_action("operator_swing_left") == 0.0, "reconnect resumed held axis")
	_step(_packet(14), 340)
	_step(_packet(15, {"left_x": 0.8}), 350)
	_expect(router.read_action("operator_swing_left") > 0.7, "neutral did not rearm")
	_step(_packet(0, {"left_x": 0.8}, "second"), 360)
	_expect(router.read_action("operator_swing_left") == 0.0, "new publisher inherited arming")
	_expect(not router.ingest(_packet(1000), 361), "retired publisher reclaimed control")
	_step(_packet(1, {}, "second"), 370)
	_step(_packet(2, {"left_x": 0.8}, "second"), 380)
	router.set_suspended("test", true)
	_expect(router.read_action("operator_swing_left") == 0.0, "suspension failed immediate release")
	router.set_suspended("test", false)
	router.tick(390)
	_expect(router.read_action("operator_swing_left") == 0.0, "resume accepted held axis")
	router.configure_model("sy155w")
	_step(_packet(3, {}, "second"), 400)
	_step(_packet(4, {"left_travel": 1.0, "right_travel": 1.0, "right_y": 0.5}, "second"), 410)
	_expect(router.read_action("track_left_forward") == 0 and router.read_action("wheel_forward") == 0, "CAN pedals drove wheeled base")
	_expect(router.read_action("operator_boom_raise") > 0.4, "wheeled equipment lost CAN control")
	router.source_mode = "can"
	router.current_source = "can"
	router.tick(700, {"keyboard": {"wheel_forward": 1.0}})
	_expect(router.current_source == "can" and router.read_action("wheel_forward") == 0, "locked offline CAN fell back")
	# Verify the consumer boundary does not call Input.action_release globally.
	InputMap.add_action("can_test_keyboard")
	Input.action_press("can_test_keyboard")
	router.reset_arming()
	_expect(Input.is_action_pressed("can_test_keyboard"), "CAN cleanup released unrelated keyboard action")
	Input.action_release("can_test_keyboard")
	InputMap.erase_action("can_test_keyboard")
	router.free()
	await _integration()
	print("CAN_INPUT_ROUTER_TEST: %s (%d failures)" % ["PASS" if failures == 0 else "FAIL", failures])
	quit(0 if failures == 0 else 1)

func _integration() -> void:
	# Exercise the actual autoload/UDP/consumer boundary; synthetic action calls
	# above alone cannot prove the production mapper sees the chosen source.
	var live := ControllerInputRouter.instance()
	live.runtime_enabled = true
	live.set_process(false)
	live.source_mode = "auto"
	live.deadzone = 0.08
	live.reverse.clear()
	live.aux_bindings = {"left_aux": "tilt", "right_aux": "rotate"}
	var mapper := EquipmentCommandMapper.new()
	_expect(mapper.configure_model("sy135neo"), "equipment model failed")
	var attachment := AttachmentInputMapper.new()
	attachment.configure({"tilt": {"modifier_key": "KEY_Q"}, "rotate": {"modifier_key": "KEY_O"}})
	attachment.configure_local_axes(["boom_swing", "boom_fold"])
	var client := MotionClient.new()
	client._ensure_input_actions()
	WheeledVehicleController.ensure_input_actions()
	_expect(live._socket.bind(0, "127.0.0.1") == OK, "test UDP bind failed")
	var publisher := PacketPeerUDP.new()
	publisher.set_dest_address("127.0.0.1", live._socket.get_local_port())
	publisher.put_packet(JSON.stringify(_packet(0, {}, "udp-publisher")).to_utf8_buffer())
	await process_frame
	live._process(0.0)
	publisher.put_packet(JSON.stringify(_packet(1, {"left_x": 0.8, "left_y": -0.6, "right_x": 0.7, "right_y": 0.5, "left_aux": 0.8, "right_aux": -0.8}, "udp-publisher")).to_utf8_buffer())
	await process_frame
	live._process(0.0)
	var axes := mapper.read_operator_axes()
	_expect(axes.x < -0.7 and axes.y > 0.4 and axes.z > 0.5 and axes.w > 0.6, "live CAN did not reach semantic equipment axes")
	var aux := attachment.read_attachment_axes()
	_expect(aux.x < -0.7 and aux.y < -0.7, "live CAN did not reach attachment mapper")
	_expect(WheeledVehicleController.read_machine_input() == Vector4.ZERO, "CAN leaked to wheel consumer")
	attachment.configure({"tilt": {"modifier_key": "KEY_Q"}, "rotate": {"modifier_key": "KEY_O"}})
	_expect(mapper.read_operator_axes() == Vector4.ZERO and attachment.read_attachment_axes() == Vector2.ZERO, "same-capability attachment activation retained held input")
	live.tick(Time.get_ticks_msec())
	_expect(mapper.read_operator_axes() == Vector4.ZERO, "same-capability attachment rearmed without neutral")
	var chassis := TrackedChassisController.new()
	chassis.set_assist_menu_open(true)
	Input.action_press("operator_arm_retract")
	chassis._navigate_assist_menu(chassis._read_assist_navigation_axis())
	_expect(int(chassis.assist_menu_snapshot().index) == 1, "CAN owner blocked native assist navigation")
	_expect(live.current_source == "can", "menu navigation stole movement ownership")
	Input.action_release("operator_arm_retract")
	chassis.set_assist_menu_open(false)
	chassis.free()
	# A deliberately small drain budget reproduces an overloaded receive
	# queue without relying on OS UDP buffer capacity or timing.
	for sequence in range(2, 7):
		publisher.put_packet(JSON.stringify(_packet(sequence, {"left_x": 0.8}, "udp-publisher")).to_utf8_buffer())
	await process_frame
	live._drain_packets(Time.get_ticks_msec(), 2)
	live.tick(Time.get_ticks_msec())
	_expect(not live._online and mapper.read_operator_axes() == Vector4.ZERO, "partial backlog applied historical motion")
	live._drain_packets(Time.get_ticks_msec(), 2)
	live._drain_packets(Time.get_ticks_msec(), 2)
	live.tick(Time.get_ticks_msec())
	_expect(not live._online and not live._discard_backlog, "backlog tail refreshed stale motion")
	publisher.put_packet(JSON.stringify(_packet(7, {"left_x": 0.8}, "udp-publisher")).to_utf8_buffer())
	await process_frame
	live._process(0.0)
	_expect(mapper.read_operator_axes() == Vector4.ZERO, "fresh held input after backlog skipped neutral")
	publisher.put_packet(JSON.stringify(_packet(8, {}, "udp-publisher")).to_utf8_buffer())
	await process_frame
	live._process(0.0)
	# Within a bounded batch, newest neutral wins over older nonzero data.
	publisher.put_packet(JSON.stringify(_packet(9, {"left_x": 0.8}, "udp-publisher")).to_utf8_buffer())
	publisher.put_packet(JSON.stringify(_packet(10, {}, "udp-publisher")).to_utf8_buffer())
	await process_frame
	live._process(0.0)
	_expect(live._online and mapper.read_operator_axes() == Vector4.ZERO, "bounded batch did not use latest snapshot")
	publisher.put_packet(JSON.stringify(_packet(11, {"left_x": 0.8}, "udp-publisher")).to_utf8_buffer())
	await process_frame
	live._process(0.0)
	_expect(mapper.read_operator_axes().x < -0.7, "backlog recovery failed after fresh neutral")
	var settings := preload("res://scripts/can_input_settings.gd").new()
	root.add_child(settings)
	_expect(settings.find_child("InputSourceSelector", true, false) != null, "source setting missing")
	_expect(settings.find_child("AuxBinding_right_aux", true, false) != null, "aux binding setting missing")
	settings.queue_free()
	live.set_suspended("test-ui", true)
	_expect(mapper.read_operator_axes() == Vector4.ZERO and attachment.read_attachment_axes() == Vector2.ZERO, "suspension bypassed consumer boundary")
	live.set_suspended("test-ui", false)
	live.runtime_enabled = false
	live._socket.close()
	publisher.close()
	client.free()
	await process_frame
