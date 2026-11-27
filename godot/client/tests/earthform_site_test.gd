extends "res://tests/voxel_excavation_authority_test.gd"

const Form = preload("res://scripts/earthform_profile.gd")
var failures: Array[String] = []


func _run() -> void:
	var catalog = root.get_node("MapCatalog")
	catalog.active_map_id = "earthwork"
	catalog.retained_model_id = "sy135"
	var scene := load("res://scenes/main.tscn").instantiate() as Node
	root.add_child(scene)
	current_scene = scene
	var world := scene.get_node("TerrainRoot/ExcavationWorld") as ExcavationWorld
	var zone := world.voxel_work_zone
	if zone == null:
		await process_frame
		zone = world.voxel_work_zone
	var ui := scene.get_node("OperatorUI") as MotionOperatorUI
	var session := scene.get_node("ProductSession") as ProductSession
	_expect(await _wait_initial_ready(zone), "earthwork collision readiness", failures)
	var sampler := DtmSurfaceSampler.new()
	sampler.zone = zone
	ui.set_panel_collapsed_for_test(false)
	(ui.get_control_for_test("earthform_button") as Button).pressed.emit()
	var form := Form.new()
	form.start = Vector2(-12, 0)
	form.datum = sampler.height_at(form.start)
	form.direction = Vector2(1, 0.125).normalized()
	form.run = 15
	form.width = 2
	form.depth = 1.5
	form.left_angle = rad_to_deg(atan(1.0/1.5))
	form.right_angle = form.left_angle
	form.allowance = 0.2
	_expect(form.datum > 5.9, "profile uses elevated plateau datum", failures)
	var editor = ui.get_control_for_test("earthform_editor")
	var pixel: Vector2 = editor._project(form.start, form.datum)
	var native: Vector3 = editor._native_pick(pixel)
	_expect(native.is_finite() and native.distance_to(Vector3(form.start.x, form.datum, form.start.y)) < 0.40,
		"native screen ray hits the elevated voxel surface: %s" % str(native), failures)
	_expect(editor._pick(pixel).distance_to(form.start) < 0.055, "placement refines native hit to measured height", failures)
	var result := world.begin_earthform(form)
	if not result.has("patch"):
		failures.append("earthwork rejected trench: %s" % result)
	else:
		var patch = result.patch
		var slices := 0
		var start_usec := Time.get_ticks_usec()
		while not patch.advance(3000):
			slices += 1
			await process_frame
		var error := world.commit_earthform(patch)
		_expect(error.is_empty(), "elevated trapezoid commits: " + error, failures)
		var center := form.start.lerp(form.end_point(), 0.5)
		var height := sampler.height_at(center)
		var stock := form.stock_at(form.run * 0.5, 0.0)
		_expect(absf(height - (form.datum - form.depth + stock)) < 0.06, "elevated floor matches section including stock", failures)
		_expect(absf(sampler.height_at(center + form.direction.orthogonal() * (form.mouth_width() * 0.5 + 0.5)) - form.datum) < 0.04, "surrounding plateau preserved", failures)
		editor._frame_earthform()
		var view := Rect2(Vector2(20, 20), Vector2(editor._panel.position.x - 40, editor.size.y - 72))
		for axis_end: Vector2 in [form.start, form.end_point()]:
			for side: float in [-1.0, 1.0]:
				var normal := form.direction.orthogonal() * side
				var rim: Vector2 = editor._project(axis_end + normal * form.mouth_width() * 0.5, form.datum)
				var floor_corner: Vector2 = editor._project(axis_end + normal * form.width * 0.5, form.datum - form.depth)
				_expect(view.has_point(rim) and view.has_point(floor_corner), "detail view includes the elevated trench mouth and floor", failures)
		_expect(world.undo_earthform().is_empty() and absf(sampler.height_at(center) - form.datum) < 0.04, "restore elevated initial site", failures)
		print("EARTHFORM_SITE datum=", form.datum, " goal=", form.datum - form.depth, " formed=", height, " slices=", slices + 1, " wall_ms=", (Time.get_ticks_usec() - start_usec) / 1000.0)
	var guard := form.copy_profile() as Form
	guard.start = world.earthform_machine_center()
	guard.datum = sampler.height_at(guard.start)
	_expect(String(world.begin_earthform(guard).get("error", "")).contains("车身"), "reject construction under machine", failures)
	guard = form.copy_profile() as Form
	guard.depth = 15.0
	guard.left_angle = 90.0
	guard.right_angle = 90.0
	_expect(String(world.begin_earthform(guard).get("error", "")).contains("深度"), "reject below finite soil", failures)
	guard.depth = NAN
	_expect(world.begin_earthform(guard).has("error"), "nonfinite geometry rejected", failures)
	ui._close_earthform_editor(false)
	_expect(session.request_pause(), "pause before opening editor", failures)
	ui.set_panel_collapsed_for_test(false)
	(ui.get_control_for_test("earthform_button") as Button).pressed.emit()
	ui._close_earthform_editor(false)
	_expect(session.get_status_snapshot().get("lifecycle", "") == "paused", "previously paused lifecycle is restored", failures)
	scene.queue_free()
	await process_frame
	for failure in failures:
		push_error(failure)
	print("EARTHFORM_ELEVATED_SITE ", "PASS" if failures.is_empty() else "FAIL", failures)
	quit(0 if failures.is_empty() else 1)
