extends SceneTree

const Driver := preload("res://scripts/waypoint_driver.gd")
const DT := 1.0 / 60.0
var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	# The first reverse case reproduces a 25 cm coast after entering the 6 cm
	# window, leaving the stopped chassis 20 cm beyond its target.
	_arrival_case("wheel_reverse_overshoot", true, true, 0.05, 0.20, "failed")
	_arrival_case("wheel_reverse_settled", true, true, 0.05, 0.04, "completed")
	_arrival_case("wheel_forward_unchanged", true, false, 0.05, 0.20, "completed")
	_arrival_case("tracked_overshoot_unchanged", false, false, 0.02, 0.20, "failed")
	_arrival_case("tracked_settled_unchanged", false, false, 0.02, 0.04, "completed")
	_large_reverse_overshoot()
	for failure in failures:
		push_error(failure)
	print("WAYPOINT_ARRIVAL_TEST_", "PASSED" if failures.is_empty() else "FAILED")
	quit(0 if failures.is_empty() else 1)


func _sample(wheeled: bool) -> Dictionary:
	return {
		"configured": true, "body_transform": Transform3D.IDENTITY,
		"linear_velocity": Vector3.ZERO, "angular_velocity": Vector3.ZERO,
		"vehicle_forward_world": Vector3.FORWARD, "authority_epoch": "arrival-test",
		"physics_tick": 1, "grounded": true,
		"locomotion_mode": "wheeled" if wheeled else "tracked",
	}


func _step(driver: RefCounted, value: Dictionary) -> Vector3:
	value.physics_tick += 1
	return driver.step(DT, value)


func _start(driver: RefCounted, value: Dictionary, reverse: bool) -> void:
	var direction := 1.0 if reverse else -1.0
	_check(driver.start(PackedVector3Array([Vector3(0, 0, direction)]), value,
		{"reverse": reverse}), "valid straight route starts")
	for _i in 30:
		_step(driver, value)
	_check(driver.state == "driving", "neutral arming and alignment complete")


func _arrival_case(label: String, wheeled: bool, reverse: bool, entry_error: float,
		final_error: float, expected: String) -> void:
	var driver := Driver.new()
	var value := _sample(wheeled)
	_start(driver, value, reverse)
	var direction := 1.0 if reverse else -1.0
	var entry := 1.0 - entry_error
	var coast := entry_error + final_error
	value.body_transform.origin = Vector3(0, 0, direction * entry)
	value.linear_velocity = Vector3(0, 0, direction * coast * 3.0)
	_step(driver, value)
	_check(driver.state == "braking", label + ": enters braking inside arrival window")
	for i in 40:
		var fraction := float(i + 1) / 40.0
		value.body_transform.origin = Vector3(0, 0,
			direction * (entry + coast * (2.0 * fraction - fraction * fraction)))
		value.linear_velocity = Vector3(0, 0, direction * coast * 3.0 * (1.0 - fraction))
		_step(driver, value)
	value.body_transform.origin = Vector3(0, 0, direction * (1.0 + final_error))
	value.linear_velocity = Vector3.ZERO
	for _i in 30:
		_step(driver, value)
	_check(driver.state == expected, label + ": final state " + expected)
	_check(driver.completed_points == (1 if expected == "completed" else 0),
		label + ": only a valid stopped arrival counts the waypoint")
	if expected == "failed":
		_check(driver.reason == "position_tolerance", label + ": explicit tolerance failure")
	print(label, " state=", driver.state, " completed=", driver.completed_points)


func _large_reverse_overshoot() -> void:
	var driver := Driver.new()
	var value := _sample(true)
	_start(driver, value, true)
	value.body_transform.origin = Vector3(0, 0, 0.95)
	value.linear_velocity = Vector3(0, 0, 0.75)
	_step(driver, value)
	# At this speed the generic forward-wheel branch would restart driving
	# outside its 53 cm hysteresis. A straight reverse route must keep braking.
	value.body_transform.origin = Vector3(0, 0, 1.70)
	value.linear_velocity = Vector3(0, 0, 0.05)
	_check(_step(driver, value) == Vector3(0, 1, 0), "reverse overshoot keeps brake command")
	_check(driver.state == "braking", "reverse overshoot cannot start a corrective manoeuvre")
	value.linear_velocity = Vector3.ZERO
	_step(driver, value)
	_check(driver.state == "failed" and driver.reason == "position_tolerance"
		and driver.completed_points == 0, "large reverse overshoot fails after stopping")


func _check(value: bool, message: String) -> void:
	if not value:
		failures.append(message)
