extends SceneTree

var failures := 0
var cases := 0
var router: ControllerInputRouter
var _case_name := ""
var _sequence := 0
var _now := 0

func _init() -> void:
	call_deferred("_run")

func _expect(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error("%s: %s" % [_case_name, message])

func _fresh(name: String) -> void:
	if is_instance_valid(router):
		router.free()
	router = ControllerInputRouter.new()
	router.runtime_enabled = true
	_sequence = 0
	_now = 0
	_case_name = name
	cases += 1

func _packet(axes: Dictionary = {}, fault_axis: String = "", fault: String = "") -> Dictionary:
	var values: Dictionary = {}
	for name in ControllerInputRouter.AXES:
		values[name] = 0.0
	values.merge(axes, true)
	var packet := {"version": 1, "type": "controller_state", "device": "can_handheld", "session": "recovery", "sequence": _sequence, "connected": true, "mapping_ready": true, "axes": values, "buttons": {"swing_selected": false, "second_boom_selected": false}, "stale": [], "invalid": []}
	_sequence += 1
	if fault == "missing":
		packet.axes.erase(fault_axis)
	elif not fault.is_empty():
		packet[fault] = [fault_axis]
	return packet

func _step(packet: Dictionary, keyboard: Dictionary = {}) -> void:
	_now += 10
	_expect(router.ingest(packet, _now), "snapshot rejected")
	router.tick(_now, {"keyboard": keyboard, "gamepad": {}})

func _action(axis_name: String) -> String:
	return ControllerInputRouter.PAIRS[axis_name][1]

func _auto_recovery(axis_name: String, fault: String) -> void:
	_fresh("auto %s %s" % [axis_name, fault])
	var held := {axis_name: 0.8}
	_step(_packet())
	_step(_packet(held))
	_expect(router.current_source == "can" and router.read_action(_action(axis_name)) > 0.7, "initial operation failed")
	_step(_packet(held, axis_name, fault), {"operator_boom_raise": 1.0})
	_expect(router.current_source == "keyboard", "fresh keyboard did not take over unavailable CAN axis")
	_step(_packet(held, axis_name, fault))
	_step(_packet(held))
	_expect(router.current_source == "keyboard" and router.read_action(_action(axis_name)) == 0.0, "recovered held axis falsely reclaimed control")
	_step(_packet(held))
	_expect(router.current_source == "keyboard", "held recovery became a deferred takeover")
	_step(_packet())
	_expect(router.current_source == "keyboard", "neutral alone changed ownership")
	_step(_packet(held))
	_expect(router.current_source == "can" and router.read_action(_action(axis_name)) > 0.7, "valid neutral then operation did not restore control")

func _independent_recovery(axis_name: String, fault: String) -> void:
	_fresh("independent %s %s" % [axis_name, fault])
	var healthy := "right_y" if axis_name != "right_y" else "left_x"
	var held := {axis_name: 0.8, healthy: 0.8}
	_step(_packet())
	_step(_packet(held))
	_step(_packet(held, axis_name, fault))
	_expect(router.current_source == "can" and router.read_action(_action(healthy)) > 0.7, "one unavailable axis stopped a healthy axis")
	_expect(router.read_action(_action(axis_name)) == 0.0, "unavailable axis continued motion")
	_step(_packet(held))
	_expect(router.read_action(_action(healthy)) > 0.7 and router.read_action(_action(axis_name)) == 0.0, "held recovery bypassed the individual neutral gate")
	_step(_packet({healthy: 0.8}))
	_step(_packet(held))
	_expect(router.read_action(_action(healthy)) > 0.7 and router.read_action(_action(axis_name)) > 0.7, "individual neutral failed while healthy axis stayed active")

func _locked_recovery(axis_name: String, fault: String) -> void:
	_fresh("locked %s %s" % [axis_name, fault])
	# Assign directly to avoid touching persistent user settings in this test.
	router.source_mode = "can"
	router.current_source = "can"
	var held := {axis_name: 0.8}
	_step(_packet())
	_step(_packet(held))
	_step(_packet(held, axis_name, fault), {"operator_boom_raise": 1.0})
	_step(_packet(held), {"operator_boom_raise": 1.0})
	_expect(router.current_source == "can" and router.read_action(_action(axis_name)) == 0.0, "locked source resumed held recovery or fell back")
	_step(_packet())
	_step(_packet(held))
	_expect(router.read_action(_action(axis_name)) > 0.7, "locked source failed valid neutral recovery")

func _batch_recovery(fault: String) -> void:
	_fresh("same batch %s" % fault)
	_step(_packet())
	_step(_packet({"left_x": 0.8, "right_y": 0.8}))
	# Production maps only after the whole receive batch. Its invalidity edge
	# must survive even if the newest snapshot already contains the held value.
	_expect(router.ingest(_packet({"left_x": 0.8}, "left_x", fault), _now + 1), "batch invalidity rejected")
	_step(_packet({"left_x": 0.8, "right_y": 0.8}))
	_expect(router.read_action("operator_swing_left") == 0.0 and router.read_action("operator_boom_raise") > 0.7, "batch coalescing erased the axis recovery gate")
	_step(_packet({"right_y": 0.8}))
	_step(_packet({"left_x": 0.8, "right_y": 0.8}))
	_expect(router.read_action("operator_swing_left") > 0.7, "batch recovery failed after newest neutral")

func _lifecycle_recovery(kind: String) -> void:
	_fresh("lifecycle %s" % kind)
	_step(_packet())
	_step(_packet({"left_x": 0.8}))
	match kind:
		"pause":
			router.set_suspended("test", true)
			_step(_packet())
			router.set_suspended("test", false)
		"focus":
			router._notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
			_step(_packet())
			router._notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
		"attachment":
			router.configure_attachment(true)
		"model":
			router.configure_model("sy155w")
		"session":
			var replacement := _packet({"left_x": 0.8})
			replacement.session = "replacement"
			_step(replacement)
			_expect(router.read_action("operator_swing_left") == 0.0, "new publisher inherited primary arming")
			var neutral := _packet()
			neutral.session = "replacement"
			_step(neutral)
			var operated := _packet({"left_x": 0.8})
			operated.session = "replacement"
			_step(operated)
			_expect(router.read_action("operator_swing_left") > 0.7, "new publisher neutral failed to rearm")
			return
	_step(_packet({"left_x": 0.8}))
	_expect(router.read_action("operator_swing_left") == 0.0, "lifecycle reset resumed held input")
	_step(_packet())
	_step(_packet({"left_x": 0.8}))
	_expect(router.read_action("operator_swing_left") > 0.7, "lifecycle neutral failed to rearm")

func _resume_neutral() -> void:
	_fresh("first resumed tick neutral")
	_step(_packet())
	_step(_packet({"left_x": 0.8}))
	router.set_suspended("test", true)
	_step(_packet({"left_x": 0.8}))
	router.set_suspended("test", false)
	_step(_packet())
	_step(_packet({"left_x": 0.8}))
	_expect(router.read_action("operator_swing_left") > 0.7, "first resumed neutral armed source but not axis")

func _wheeled_isolation() -> void:
	_fresh("wheel travel isolation")
	router.configure_model("sy155w")
	_step(_packet({}, "left_travel", "missing"))
	_step(_packet({"left_travel": 0.8, "right_travel": 0.8, "right_y": 0.8}))
	_expect(router.current_source == "can" and router.read_action("operator_boom_raise") > 0.7, "ignored travel blocked wheeled equipment")
	_expect(router.read_action("track_left_forward") == 0.0 and router.read_action("wheel_forward") == 0.0, "CAN travel escaped wheeled isolation")

func _run() -> void:
	for axis_name in ControllerInputRouter.PAIRS:
		for fault in ["stale", "invalid", "missing"]:
			_auto_recovery(axis_name, fault)
			_independent_recovery(axis_name, fault)
			_locked_recovery(axis_name, fault)
	for fault in ["stale", "invalid", "missing"]:
		_batch_recovery(fault)
	for kind in ["pause", "focus", "attachment", "model", "session"]:
		_lifecycle_recovery(kind)
	_resume_neutral()
	_wheeled_isolation()
	router.free()
	print("CAN_AXIS_RECOVERY_TEST: %s (%d cases, %d failures)" % ["PASS" if failures == 0 else "FAIL", cases, failures])
	quit(0 if failures == 0 else 1)
