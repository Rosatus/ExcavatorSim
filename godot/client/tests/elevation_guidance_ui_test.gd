extends SceneTree

const Hud := preload("res://scripts/elevation_guidance_hud.gd")
var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)


func _run() -> void:
	var hud := Hud.new()
	root.add_child(hud)
	hud.set_process(false)
	hud.set_guidance_enabled(true)
	var value := hud.get_control_for_test("value") as Label
	var gauge = hud.get("_gauge")
	var calibrate := hud.get_control_for_test("calibrate") as Button
	hud.apply_guidance_snapshot({"valid": true, "calibrated": false})
	_check(not calibrate.disabled and value.text == "— m", "fresh uncalibrated sample must permit calibration without inventing zero")
	hud.apply_guidance_snapshot({"valid": true, "calibrated": true, "relative_elevation_m": 0.1234})
	_check(value.text == "+0.123 m", "positive relative elevation missing")
	_check(gauge.has_reading and is_equal_approx(gauge.height_m, 0.1234), "datum indicator must follow gateway height")
	hud.apply_guidance_snapshot({"valid": true, "calibrated": true, "relative_elevation_m": -0.1246})
	_check(value.text == "-0.125 m", "negative relative elevation missing")
	hud.apply_guidance_snapshot({"valid": false, "calibrated": true, "error": "telemetry stale"})
	_check(calibrate.disabled and value.text == "— m", "stale sample must clear value and disable calibration")
	_check(not gauge.has_reading, "stale sample must also clear the datum marker")
	hud.apply_guidance_snapshot({"valid": true, "calibrated": true, "relative_elevation_m": -0.0001})
	_check(value.text == "+0.000 m" and gauge.height_m == 0.0, "rounded zero must not show a contradictory negative sign")
	hud._on_status_completed(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), JSON.stringify({"status": {"elevation_guidance": {"instance_id": "new-generation", "valid": true, "calibrated": false}}}).to_utf8_buffer())
	_check(hud.get("_instance_id") == "new-generation", "calibration must target the current gateway generation")
	hud.set_guidance_enabled(false)
	_check(calibrate.disabled and hud.get("_instance_id") == "", "disable must discard cached status identity")
	hud.free()

	var scene := (load("res://scenes/main.tscn") as PackedScene).instantiate()
	var ui := scene.get_node("OperatorUI") as MotionOperatorUI
	ui.preferences_path = "user://elevation_guidance_ui_test.cfg"
	DirAccess.remove_absolute(ProjectSettings.globalize_path(ui.preferences_path))
	root.add_child(scene)
	await process_frame
	await process_frame
	var toggle := ui.get_control_for_test("elevation_toggle") as CheckButton
	_check(toggle != null and toggle.text == "高程引导", "settings must expose elevation guidance")
	_check(not toggle.button_pressed, "guidance must default off")
	toggle.button_pressed = true
	await process_frame
	var driving_hud := ui.get_control_for_test("elevation_hud")
	_check(driving_hud != null and driving_hud.visible, "enabled guidance HUD must show while driving")
	ui._performance_overlay.set_enabled(true)
	await process_frame
	_check(not driving_hud.get_global_rect().intersects(ui._performance_overlay.get_global_rect()), "live instruments must leave each other readable")
	ui._performance_overlay.set_enabled(false)
	await process_frame
	_check(is_equal_approx(driving_hud.offset_right, -20.0), "elevation readout must return to its right margin")
	var config := ConfigFile.new()
	config.load(ui.preferences_path)
	_check(bool(config.get_value("ui", "elevation_guidance", false)), "enable preference must persist")
	ui._set_panel_collapsed(false)
	await process_frame
	_check(not driving_hud.visible, "menu must hide the driving HUD")
	ui._rebuild_menu_theme()
	toggle = ui.get_control_for_test("elevation_toggle") as CheckButton
	_check(toggle.button_pressed, "theme rebuild must retain enabled preference")
	toggle.button_pressed = false
	_check(not driving_hud.guidance_enabled, "disable must stop polling")
	ui._set_panel_collapsed(true)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(ui.preferences_path))
	scene.queue_free()
	await process_frame
	if failures.is_empty():
		print("Elevation guidance UI contract passed.")
		quit(0)
	else:
		for failure in failures:
			push_error(failure)
		quit(1)
