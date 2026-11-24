extends SceneTree
## A directly launched game must leave a concurrent Launcher's Gateway alone.

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var bridge := root.get_node("CanTelemetryBridge")
	bridge._physics_process(0.1)
	bridge.set_recording(true)
	bridge.set_ict_connected(true)
	var isolated: bool = not bridge.request_gateway_restart() and not bridge.trigger_timed_can() \
		and bridge._udp == null and bridge._ack == null and not bridge.is_ict_requested()
	if not isolated:
		push_error("Standalone game attempted to use a Gateway")
	quit(0 if isolated else 1)
