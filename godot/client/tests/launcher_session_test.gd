extends SceneTree

var failures: Array[String] = []

class ProductStub extends Node:
	var state := {"active_model_id": "sy135neo", "lifecycle": "running", "last_error": {}}
	func get_status_snapshot() -> Dictionary:
		return state

class PresentationStub extends Node:
	var active_model := ""
	func get_active_model_id() -> String:
		return active_model


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var bridge := root.get_node("CanTelemetryBridge")
	bridge.set("_externally_managed", true)
	bridge.set("_external_gateway_enabled", true)
	var before := int(bridge.get_control_sequence_for_test())
	_check(not bridge.has_method("spawn_gateway"), "game has no Gateway spawn entry point")
	_check(int(bridge._send_control(3)) == -1, "external shutdown suppressed")
	_check(int(bridge.get_control_sequence_for_test()) == before, "no destructive control sent")
	bridge.set("_last_heartbeat_ms", Time.get_ticks_msec())
	bridge._producer_session.observe_capability(false)
	_check(bridge.is_gateway_online(), "external heartbeat online without adopted PID")
	bridge.set("_ict_active", true)
	bridge.external_gateway_reconnected()
	_check(not bridge.is_ict_active() and bridge.is_ict_requested(), "restart resets ICT activation")
	bridge.set("_external_gateway_enabled", false)
	_check(int(bridge._send_control(1)) == -1, "pure simulation sends no control")

	var launcher := root.get_node("LauncherSession")
	launcher.session = "test-session"
	var command := {"version": 1, "type": "launcher_command", "session": "wrong",
		"sequence": 1, "command": "ack_request", "request_id": 1}
	_check(not launcher.accept_command(command), "wrong identity rejected")
	command.session = "test-session"
	command.sequence = 1.5
	_check(not launcher.accept_command(command), "fractional sequence rejected")
	command.sequence = 1
	launcher.request_gateway_restart()
	_check(launcher.accept_command(command), "matching request acknowledged")
	_check(launcher.get_status_snapshot().request.is_empty(), "ack clears persistent request")
	_check(not launcher.accept_command(command), "duplicate command rejected")
	command.sequence = 2
	command.command = "unsupported"
	_check(not launcher.accept_command(command), "unknown command rejected")
	var product := ProductStub.new()
	product.name = "ProductSession"
	root.add_child(product)
	var presentation := PresentationStub.new()
	presentation.name = "MotionPresentation"
	root.add_child(presentation)
	_check(not launcher.get_status_snapshot().ready, "default model ID alone is not readiness")
	presentation.active_model = "sy135neo"
	_check(launcher.get_status_snapshot().ready, "initialized matching product and model are ready")
	product.state.lifecycle = "stopped"
	_check(not launcher.get_status_snapshot().ready, "stopped startup is not ready")
	product.state.lifecycle = "paused"
	_check(launcher.get_status_snapshot().ready, "initialized paused product remains ready")
	product.state.last_error = {"code": "model_failed"}
	_check(not launcher.get_status_snapshot().ready, "product initialization error blocks readiness")
	product.state.last_error = {}
	OS.set_environment("EXCAVATOR_LAUNCHER_MODE", "demo")
	OS.set_environment("EXCAVATOR_LAUNCHER_SESSION", "test-session")
	OS.set_environment("EXCAVATOR_DEMO_MODEL", "sy135")
	_check(not launcher.get_status_snapshot().ready, "demo rejects a different initialized model")
	OS.set_environment("EXCAVATOR_DEMO_MODEL", "sy135neo")
	product.state.active_model_id = "sy135"
	presentation.active_model = "sy135"
	_check(launcher.get_status_snapshot().ready, "demo accepts the SY135 runtime for the NEO alias")
	var locked_product = load("res://scripts/product_session.gd").new()
	_check(not locked_product.request_model_switch("sy135"), "demo model switch is blocked before mutation")
	locked_product.free()
	OS.unset_environment("EXCAVATOR_DEMO_MODEL")
	OS.unset_environment("EXCAVATOR_LAUNCHER_MODE")
	OS.unset_environment("EXCAVATOR_LAUNCHER_SESSION")
	product.free()
	presentation.free()
	command.command = "pause"
	_check(launcher.accept_command(command), "pause accepted")
	_check(paused, "pause stops tree without a scene")
	_check(not launcher.get_status_snapshot().ready, "missing product scene is not ready")
	paused = false
	if failures.is_empty():
		print("LAUNCHER_SESSION_TEST_PASSED")
	else:
		for failure in failures:
			push_error(failure)
	quit(0 if failures.is_empty() else 1)


func _check(value: bool, description: String) -> void:
	if not value:
		failures.append(description)
