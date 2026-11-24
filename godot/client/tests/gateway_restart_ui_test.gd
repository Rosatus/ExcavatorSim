extends SceneTree

const MAIN_SCENE := "res://scenes/main.tscn"

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var scene := (load(MAIN_SCENE) as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	var ui := scene.get_node_or_null("OperatorUI") as MotionOperatorUI
	var bridge := root.get_node_or_null("CanTelemetryBridge")
	if ui == null or bridge == null:
		_fail("Gateway restart UI integration nodes are missing")
	else:
		var button := ui.get_control_for_test("gateway_restart") as Button
		if not button.disabled:
			_fail("Standalone game exposed a Gateway restart action")
		bridge._externally_managed = true
		ui._refresh_can_status()
		if button.disabled:
			_fail("Launcher session cannot request a Gateway restart")
		ui._on_gateway_restart_pressed()
		if root.get_node("LauncherSession").get_status_snapshot().request.get("kind") != "gateway_restart":
			_fail("Restart action did not request Launcher supervision")

	scene.queue_free()
	await process_frame
	if failures.is_empty():
		print("Gateway restart UI contract passed.")
		quit(0)
		return
	for failure in failures:
		push_error(failure)
	quit(1)


func _fail(message: String) -> void:
	failures.append(message)
