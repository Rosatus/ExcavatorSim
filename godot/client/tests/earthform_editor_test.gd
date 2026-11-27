extends "res://tests/voxel_excavation_authority_test.gd"

const Editor = preload("res://scripts/earthform_editor.gd")
var failures: Array[String] = []
var editor: Editor
var zone: VoxelWorkZone
var world: ExcavationWorld


func _run() -> void:
	var catalog = root.get_node("MapCatalog")
	catalog.retained_model_id = "sy135"
	var scene := load("res://scenes/main.tscn").instantiate() as Node
	root.add_child(scene)
	current_scene = scene
	root.size = Vector2i(1280, 720)
	zone = scene.get_node("TerrainRoot/VoxelWorkZone")
	world = scene.get_node("TerrainRoot/ExcavationWorld")
	var ui := scene.get_node("OperatorUI") as MotionOperatorUI
	var session := scene.get_node("ProductSession") as ProductSession
	editor = ui.get_control_for_test("earthform_editor")
	_check(await _wait_initial_ready(zone), "training soil is ready")
	await physics_frame
	await process_frame
	var driving := root.get_camera_3d()
	ui.set_panel_collapsed_for_test(false)
	(ui.get_control_for_test("earthform_button") as Button).pressed.emit()
	await process_frame
	_check(editor.visible and paused and root.get_camera_3d() == editor.survey, "menu enters paused survey camera")
	if not editor.visible:
		await _finish()
		return
	_check(editor._panel.get_rect().end.x <= editor.size.x and editor._leave.get_global_rect().end.y <= editor.size.y, "work panel and return action fit the viewport")
	var scroll := editor._box.get_parent() as ScrollContainer
	scroll.scroll_vertical = 10000
	await process_frame
	_check(editor._apply.get_global_rect().position.y >= scroll.get_global_rect().end.y and editor._panel.get_global_rect().encloses(editor._leave.get_global_rect()), "scrolling parameters keeps the footer outside the scrolled area")
	scroll.scroll_vertical = 0
	_check(not editor.ruler_toggle.button_pressed and not ui._earthform_ruler.visible, "design ruler defaults off")
	var trench_start := Vector2(-7.0, 20.0)
	var trench_end := Vector2(-1.0, 20.0)
	var middle := (trench_start + trench_end) * 0.5
	var original := editor.sampler.height_at(middle)
	await _check_high_ramp(trench_start)
	await _check_section_methods(trench_start,trench_end)
	var rev := world.get_surface_measurement_identity()
	var camera_start := editor.survey.global_transform
	var screen_mid := editor._project(middle, 0)
	_camera_drag(screen_mid, screen_mid + Vector2(40, 18), MOUSE_BUTTON_RIGHT)
	_check(not camera_start.basis.is_equal_approx(editor.survey.global_basis), "right drag orbits the survey camera")
	_camera_drag(screen_mid, screen_mid + Vector2(35, 27), MOUSE_BUTTON_MIDDLE)
	_check(editor._center.distance_to(Vector3(0, 0, 24)) > 0.1, "middle drag pans the map")
	var zoom := editor.survey.size
	_button_at(screen_mid, MOUSE_BUTTON_WHEEL_UP, true)
	_button_at(screen_mid, MOUSE_BUTTON_WHEEL_UP, false)
	_check(editor.survey.size < zoom, "wheel zooms")
	_key(KEY_HOME)
	_check(editor.survey.global_transform.is_equal_approx(camera_start), "Home reframes the site")
	ui._apply_can_menu_commands({"direction": Vector2i.RIGHT, "toggle": false, "accept": false})
	ui._apply_can_menu_commands({"direction": Vector2i.ZERO, "toggle": false, "accept": true})
	_check(editor._anchored and editor._placing_end, "cab panel can place a start without a mouse")
	_key(KEY_RIGHT)
	_key(KEY_ENTER)
	_check(editor._anchored and not editor._placing_end and not editor._apply.disabled, "keyboard can set and lock the endpoint")
	_key(KEY_ESCAPE)
	editor._fields.length.spin.value = 4.75
	_drag_world(trench_start, trench_start + Vector2(4, 3))
	_check(editor._length_lock.button_pressed and absf(editor.form.run - 4.75) < 0.001 and editor.form.direction.distance_to(Vector2(0.8, 0.6)) < 0.002, "typed length survives directional dragging")
	_click(editor._length_lock)
	_key(KEY_ESCAPE)
	editor._fields.width.spin.value = 0.1
	_check(editor._hint.text.contains("沟底宽") and editor._hint.text.contains("0.25"), "cross-section identifies the minimum width before selecting a site")
	editor._fields.width.spin.value = 1.0
	_drag_world(trench_start, trench_end)
	_check(editor._anchored and not editor._placing_end and not editor._apply.disabled, "real viewport drag locks a valid preview")
	editor._fields.depth.spin.value = 0.1
	_click(editor._length_lock)
	_check(editor._apply.disabled and editor._hint.text.contains("沟深") and editor._hint.text.contains("0.13"), "length-lock feedback keeps the blocking depth and its repair value visible")
	_click(editor._length_lock)
	editor._fields.depth.spin.value = 0.13
	_check(not editor._apply.disabled and rev == world.get_surface_measurement_identity(), "correcting dimensions restores generation without modifying soil or losing the layout")
	editor._fields.depth.spin.value = 1.0
	_key(KEY_F4)
	_check(editor._exit_confirmation.visible and editor._exit_confirmation.get_cancel_button().has_focus(), "leaving a draft defaults to continuing the edit")
	editor.back()
	_check(editor.visible and editor._anchored and not editor._exit_confirmation.visible, "canceling exit preserves placed geometry")
	_check(absf(editor.form.run - 6.0) < 0.04 and is_equal_approx(editor.form.mouth_width(), 3.0), "dragged length and trapezoid mouth")
	_check(is_equal_approx(editor.sampler.height_at(middle), original) and rev == world.get_surface_measurement_identity(), "preview has zero soil writes")
	_drag_world(middle, middle + Vector2(0, 1))
	_check(editor.form.start.distance_to(trench_start + Vector2(0, 1)) < 0.03 and absf(editor.form.run - 6.0) < 0.03, "moving the footprint preserves exact dimensions")
	_drag_world(middle + Vector2(0, 1), middle)
	await process_frame
	_click(editor._apply)
	_check(editor._patch != null, "Generate starts a private staging job")
	_key(KEY_ESCAPE)
	_check(editor.visible and editor._patch == null and rev == world.get_surface_measurement_identity(), "Esc cancels in-flight construction without changing soil")
	_drag_world(trench_start, trench_end)
	_click(editor._apply)
	await _settle()
	var floor_height := editor.sampler.height_at(middle)
	var side := editor.sampler.height_at(middle + Vector2(0, 1.0))
	var picked := editor._pick(editor._project(middle, floor_height))
	_check(picked.distance_to(middle) < 0.055, "screen placement follows the freshly cut trench floor")
	_check(absf(floor_height - original + 1) < 0.04 and absf(side - original + 0.5) < 0.05, "trapezoid floor and wall have specified dimensions")
	_check(absf(editor.sampler.height_at(middle + Vector2(0, 2.0)) - original) < 0.025, "outside soil is intact")
	if zone.last_earthform == null:
		print("EARTHFORM_DIAGNOSTIC hint=", editor._hint.text, " instance=", editor.size, " mid=", middle, " floor=", floor_height, " site=", world.can_edit_earthforms())
		await _finish()
		return
	var receipt = zone.last_earthform
	_check(await _wait_for_editor_collision(middle, floor_height), "native collision updates while the editor stays open")
	var before_bytes: PackedByteArray = receipt.before.get_channel_as_byte_array(VoxelBuffer.CHANNEL_SDF)
	_click(editor._undo)
	_check(zone.last_earthform == null and receipt.read_buffer(zone.get_voxel_tool()).get_channel_as_byte_array(VoxelBuffer.CHANNEL_SDF) == before_bytes, "undo restores exact native bytes")
	_click(editor._tool_buttons[0])
	editor._fields.left_angle.spin.value = 90
	editor._fields.right_angle.spin.value = 90
	_drag_world(trench_start, trench_end)
	_click(editor._apply)
	await _settle()
	_check(absf(editor.sampler.height_at(middle + Vector2(0, 0.25)) + 1) < 0.04 and absf(editor.sampler.height_at(middle + Vector2(0, 0.75))) < 0.04, "rectangular trench has vertical walls")
	_click(editor._tool_buttons[1])
	var ramp_length := editor.form.slope_length()
	editor._fields.length.spin.value = 0.1
	_check(editor._hint.text.contains("坡面长") and editor._hint.text.contains("0.28"), "ramp minimum is expressed as a usable slope-face length at the current grade")
	editor._fields.length.spin.value = 0.28
	_check(editor._problem.is_empty(), "the advertised slope-face minimum is accepted at centimetre precision")
	editor._fields.length.spin.value = ramp_length
	_click(editor._length_lock)
	_drag_world(middle - Vector2(0, 2), middle + Vector2(0, 2))
	await process_frame
	await process_frame
	_check(not editor._section.ground.is_empty() and editor._section.ground_min < -0.95, "slope section previews a trench already cut across its path")
	_key(KEY_ESCAPE)
	var foot := Vector2(2.0, 25.0)
	var tip := Vector2(8.0, 25.0)
	_drag_world(foot, tip)
	_check(absf(editor.form.rise() - 3.0) < 0.03 and absf(editor.form.slope_length() - sqrt(45.0)) < 0.03, "1:2 slope geometry")
	# Invalid release keeps the draft editable. Pull the same handle back in.
	_drag_pixels(editor._handle_pixel(tip), editor._project(Vector2(19, 25), 8.5))
	_check(editor._apply.disabled and editor._hint.text.contains("可挖区"), "out-of-zone endpoint explains rejection")
	_drag_pixels(editor._handle_pixel(editor.form.end_point()), editor._project(tip, 3.0))
	_check(not editor._apply.disabled, "dragging rejected endpoint back recovers the draft")
	var before_framing := world.get_surface_measurement_identity()
	var before_length := editor.form.slope_length()
	var pivot := editor._project(foot.lerp(tip, 0.5), 1.5)
	_camera_drag(pivot, pivot + Vector2(62, -20), MOUSE_BUTTON_RIGHT)
	var angle := editor.survey.global_basis
	var overview := editor.survey.size
	_key(KEY_F)
	var usable := Rect2(Vector2(25, 25), Vector2(editor._panel.position.x - 50, editor.size.y - 90))
	var corners := editor.form.corners()
	for i in corners.size():
		var crest := editor.form.datum + (editor.form.rise() if i in [1, 2] else 0.0)
		_check(usable.has_point(editor._project(corners[i], crest)) and usable.has_point(editor._project(corners[i], editor.form.datum)), "focused oblique view contains both surfaces at corner %d" % i)
	_check(editor.survey.global_basis.is_equal_approx(angle) and editor.survey.size < overview * 0.75, "focus magnifies the ramp while preserving the selected viewing angle")
	_check(is_equal_approx(editor.form.slope_length(), before_length) and world.get_surface_measurement_identity() == before_framing, "framing leaves design and soil intact")
	_key(KEY_HOME)
	_check(editor.survey.global_transform.is_equal_approx(camera_start), "full site framing restores the overview after detail inspection")
	editor._fields.length.spin.value = sqrt(45.0)
	_click(editor._stock)
	_click(editor._apply)
	await _settle()
	var query := foot.lerp(tip, 0.5)
	var ramp_height := editor.sampler.height_at(query)
	_check(ramp_height > 1.54 and ramp_height <= 1.71, "finishing stock is native solid soil above the design")
	_check(absf(zone.layout.original_surface_height_at(query) - ramp_height) < 0.02, "bucket cleanup follows authored soil height")
	_check(absf(editor.sampler.height_at(middle) + 1) < 0.04, "successive ramp preserves previous trench")
	_check(editor._leave.text == "返回并开挖", "training offers one-click exit from passthrough to digging")
	var designs := zone.earthform_rulers.duplicate(true)
	_check(designs.size() == 2, "driving ruler keeps both constructed designs")
	scroll.ensure_control_visible(editor.ruler_toggle)
	await process_frame
	_click(editor.ruler_toggle)
	_check(editor.ruler_toggle.button_pressed and not ui._earthform_ruler.visible, "F4 toggles driving ruler without overlaying editor")
	_click(editor._leave)
	await physics_frame
	await physics_frame
	_check(not editor.visible and not paused and root.get_camera_3d() == driving and session.bucket_ground_mode == BucketGroundInteractionMode.NORMAL, "return restores camera, clock and normal digging")
	var collision_ok := false
	for frame in 240:
		if zone._collision_matches(Vector3(query.x, ramp_height, query.y), ramp_height, 0.055):
			collision_ok = true
			break
		await physics_frame
	_check(collision_ok, "actual terrain collider supports raised soil")
	_check(ui._earthform_ruler.visible, "driving enables design overlay")
	await _check_ruler_view(ui._earthform_ruler, Vector3(query.x,ramp_height,query.y))
	await _cut_ramp(query, ramp_height)
	_check(designs == zone.earthform_rulers, "digging preserves nominal ruler endpoints")
	_key(KEY_F4)
	await process_frame
	_check(editor.visible and paused, "shortcut reopens the editor")
	editor.focus_tools("cab", editor.ruler_toggle)
	editor.controller_accept("cab")
	_check(not editor.ruler_toggle.button_pressed, "cab can switch off rulers")
	editor._focus_map()
	var after_cut := editor.sampler.height_at(query)
	_click(editor._undo)
	_check(zone.last_earthform != null and editor._hint.text.contains("后续作业") and is_equal_approx(editor.sampler.height_at(query), after_cut), "undo preserves later bucket work")
	await _rebuild_worked_soil()
	_key(KEY_ESCAPE)
	await _check_diagonal_undo()
	var old_form: Editor.Profile = receipt.form
	_key(KEY_F4)
	var stale := world.begin_earthform(old_form)
	_key(KEY_ESCAPE)
	_check(session.request_reset(), "reset accepted")
	_check(await _wait_initial_ready(zone), "reset terrain ready")
	_check(zone.earthform_rulers.is_empty() and zone.last_earthform == null and zone.layout.formed_surface_heights.is_empty() and absf(editor.sampler.height_at(query)) < 0.03, "old authoring cannot leak into reset map")
	if stale.has("patch"):
		_check(not world._voxel_authority.commit_earthform(stale.patch).is_empty(), "old work is rejected by the new generation")
	else:
		_check(false, "captured pre-reset staging identity")
	print("EARTHFORM_HEIGHTS floor=", floor_height, " wall=", side, " ramp=", ramp_height, " collision=", collision_ok)
	await _finish()


func _check_ruler_view(ruler: Control, target: Vector3) -> void:
	var camera := Camera3D.new()
	current_scene.add_child(camera)
	camera.global_position = target + Vector3(4,7,8)
	camera.look_at(target)
	camera.make_current()
	await physics_frame
	await physics_frame
	var labels: Array = ruler.marks.map(func(mark: Dictionary): return mark.text)
	_check("6.71 m" in labels, "slope ruler shows true face length independent of stock: %s" % str(labels))
	var occupied: Array[Rect2] = []
	for mark in ruler.marks:
		for other in occupied:
			_check(not other.intersects(mark.rect), "ruler labels stay separated")
		occupied.append(mark.rect)
	camera.look_at(camera.global_position + Vector3.UP, Vector3.RIGHT)
	await physics_frame
	await physics_frame
	_check(ruler.marks.is_empty(), "off-camera design labels disappear")
	camera.queue_free()
	await process_frame


func _check_high_ramp(start: Vector2) -> void:
	var shape := Editor.Profile.new()
	shape.ramp = true
	shape.start = start
	shape.run = 8
	shape.ratio = 0.32
	shape.width = 2
	var result := world.begin_earthform(shape)
	_check(result.has("patch"), "training accepts a 25 m crest: %s" % str(result.get("error", "")))
	if not result.has("patch"):
		return
	var patch: Editor.Patch = result.patch
	while not patch.advance(4000):
		await process_frame
	_check(world.commit_earthform(patch).is_empty(), "high ramp commits to native terrain")
	var measured := editor.sampler.height_at(start + Vector2(7.5, 0))
	_check(absf(measured - 7.5/0.32) < 0.06, "upper soil is measurable at %.2f m" % measured)
	var crest: PackedVector3Array = zone.earthform_rulers.back().back()
	_check((crest[1]-crest[0]).is_equal_approx(Vector3.UP*25), "crest height is vertical above toe datum")
	_check(world.undo_earthform().is_empty(), "tall ramp can be removed")


func _check_section_methods(a: Vector2, b: Vector2) -> void:
	editor._fields.left_angle.spin.value = 90
	editor._fields.grade.spin.value = -10
	_drag_world(a,b)
	_click(editor._apply)
	await _settle()
	var mid := (a+b)/2
	_check(absf(editor.sampler.height_at(mid)-(-1.3)) < 0.06, "graded asymmetric trench floor")
	_check(absf(editor.sampler.height_at(mid+Vector2(0,-0.5))-(-0.8)) < 0.06, "right 45-degree side of graded trench")
	_click(editor._undo)
	editor._fields.left_angle.spin.value = 45
	editor._fields.grade.spin.value = 0
	_click(editor._methods[1])
	await process_frame
	editor._tail.button_pressed = true
	_drag_world(b,a)
	_check(editor._drawing and editor.form.start.distance_to(a)<0.04, "tail placement reverses extrusion to picked start")
	await process_frame
	_pick_section(Vector2(1,-1))
	_pick_section(Vector2(3,0))
	var opening: PackedVector3Array = editor.form.ruler_groups().back()
	_check(is_equal_approx(opening[0].distance_to(opening[1]), 3.0) and is_equal_approx(opening[0].y, opening[1].y), "drawn trench mouth ruler spans both upper rims")
	_check(editor.form.knots.size()==3 and editor._apply.disabled, "mouse authors V-section without generating")
	_click(editor._step_back)
	_check(editor.form.knots.size()==2, "undo last section point")
	editor.nudge_cursor(Vector2.LEFT,editor._section.pixels_per_metre())
	editor.nudge_cursor(Vector2.RIGHT,editor._section.pixels_per_metre())
	editor.controller_accept("cab")
	_click(editor._edit_section)
	_click(editor._apply)
	await _settle()
	_check(absf(editor.sampler.height_at(mid+Vector2(0,0.5))+1)<0.06, "drawn V floor is real soil")
	_click(editor._undo)
	_click(editor._methods[0])
	_click(editor._tool_buttons[1])
	_click(editor._methods[1])
	await process_frame
	for point in [a+Vector2(0,-1),a+Vector2(0,1),b]:
		var at := editor._project(point,0)
		_mouse(at,true)
		_mouse(at,false)
	_check(editor._drawing and absf(editor.form.width-2)<0.04, "toe line sets width and third pick selects side")
	await process_frame
	for point in [Vector2(2,1),Vector2(4,1),Vector2(5,2)]:
		_pick_section(point)
	_click(editor._edit_section)
	_click(editor._apply)
	await _settle()
	_check(zone.earthform_rulers.back().size() == 5, "drawn slope ruler includes width, face lengths and crest height")
	_check(absf(editor.sampler.height_at(a+Vector2(3,0))-1)<0.06 and absf(editor.sampler.height_at(a+Vector2(4.5,0))-1.5)<0.06, "drawn bench and second face match native soil")
	_click(editor._undo)
	_check(zone.earthform_rulers.is_empty(), "undo removes the constructed profile rulers")
	_click(editor._methods[0])
	_click(editor._tool_buttons[0])
	await process_frame


func _pick_section(metric: Vector2) -> void:
	var pixel := editor._section.global_position + editor._section.screen_point(metric)
	_mouse(pixel,true)
	_mouse(pixel,false)


func _cut_ramp(point: Vector2, height: float) -> void:
	var authority := world._voxel_authority
	var contract := SoilContractDescriptor.load_for_model("sy135").to_dictionary()
	var edge: Array = contract.proxies.cutting_edge.center_godot
	var start := Vector3(point.x - float(edge[0]), _bucket_origin_y(contract, height - 0.10), point.y - float(edge[2]))
	var pose := _pose(contract, start, Vector3(0, -0.10, 0.15), "earthform-real-cut")
	var prior := int(authority.material_field.bucket_mass_q)
	var tick := maxi(authority._last_submitted_tick, authority._last_submitted_motion_sequence) + 1000
	var submission := authority.submit_pose(pose, _identity(authority.generation, tick, tick))
	var revision := authority.data_revision
	for frame in 100:
		if authority.data_revision > revision:
			break
		await physics_frame
	_check(submission.get("accepted", false) and authority.material_field.bucket_mass_q > prior and authority.material_field.conservation_error_q == 0, "production SY135 cutter captures soil at %s" % point)


func _check_diagonal_undo() -> void:
	_key(KEY_F4)
	_click(editor._tool_buttons[0])
	editor._fields.left_angle.spin.value = 90
	editor._fields.right_angle.spin.value = 90
	var a := Vector2(-8, 26)
	var b := Vector2(0, 34)
	_drag_world(a, b)
	_click(editor._apply)
	await _settle()
	_check(absf(editor.sampler.height_at((a + b) * 0.5) + 1.0) < 0.05, "diagonal trench matches its cross-section")
	_click(editor._leave)
	await physics_frame
	var outside := Vector2(-7, 32.5)
	await _cut_ramp(outside, 0.0)
	var later := _surface_digest(zone, Vector3(outside.x, 0, outside.y))
	var mass := world._voxel_authority.material_field.bucket_mass_q
	_key(KEY_F4)
	_click(editor._undo)
	_check(zone.last_earthform == null and absf(editor.sampler.height_at((a + b) * 0.5)) < 0.03, "undo succeeds after work outside the diagonal footprint")
	_check(_surface_digest(zone, Vector3(outside.x, 0, outside.y)) == later and world._voxel_authority.material_field.bucket_mass_q == mass, "neighboring excavation and bucket payload survive undo")
	_key(KEY_ESCAPE)


func _rebuild_worked_soil() -> void:
	var authority := world._voxel_authority
	var material := authority.material_field
	var old_digest := material.state_digest()
	var mass := material.bucket_mass_q
	var new_form := Editor.Profile.new()
	new_form.ramp = true
	new_form.start = Vector2(2, 25)
	new_form.datum = editor.sampler.height_at(new_form.start)
	new_form.run = 5
	new_form.width = 3.5
	new_form.ratio = 1.55
	var result := world.begin_earthform(new_form)
	if not result.has("patch"):
		_check(false, "previously worked site can be formed again: %s" % result)
		return
	var patch := result.patch as Editor.Patch
	while not patch.advance(3000):
		await process_frame
	_check(world.commit_earthform(patch).is_empty() and not patch.field_before.is_empty() and patch.field_before != patch.field_after, "previously credited cells are updated for newly added soil")
	_check(world.undo_earthform().is_empty() and material.state_digest() == old_digest and material.earthform_cells(patch) == patch.field_before, "undo restores sparse mass and cut credits exactly")
	_check(material.bucket_mass_q == mass and material.conservation_error_q == 0, "refilling and undo preserve existing bucket payload")


func _wait_for_editor_collision(point: Vector2, height: float) -> bool:
	for frame in 150:
		if zone._collision_matches(Vector3(point.x, height, point.y), height, 0.055) and zone._earthform_receipts.is_empty():
			return true
		await physics_frame
	var ray := PhysicsRayQueryParameters3D.create(Vector3(point.x, 10, point.y), Vector3(point.x, -7, point.y), 1)
	var hit := root.get_world_3d().direct_space_state.intersect_ray(ray)
	print("EARTHFORM_DERIVATIVE target=", height, " hit=", hit.get("position", "none"), " receiver=", hit.get("collider", "none"), " meshed=", zone.readiness.status(zone.latest_ticket).get("meshed"), " tickets=", zone._earthform_receipts.size())
	return false


func _settle() -> void:
	for i in 300:
		if editor._patch == null:
			break
		await process_frame
	await process_frame


func _drag_world(a: Vector2, b: Vector2) -> void:
	var first := editor._project(a, 0.0)
	var last := editor._project(b, 0.0)
	_drag_pixels(first, last)


func _drag_pixels(first: Vector2, last: Vector2) -> void:
	_mouse(first, true)
	var motion := InputEventMouseMotion.new()
	motion.position = last
	motion.relative = last - first
	motion.button_mask = MOUSE_BUTTON_MASK_LEFT
	root.push_input(motion, true)
	_mouse(last, false)


func _click(button: Control) -> void:
	var at := button.get_global_rect().get_center()
	_mouse(at, true)
	_mouse(at, false)


func _mouse(at: Vector2, press: bool) -> void:
	_button_at(at, MOUSE_BUTTON_LEFT, press)


func _button_at(at: Vector2, button: MouseButton, press: bool) -> void:
	var e := InputEventMouseButton.new()
	e.position = at
	e.global_position = at
	e.button_index = button
	e.button_mask = (1 << (button - 1)) if press else 0
	e.pressed = press
	root.push_input(e, true)


func _camera_drag(a: Vector2, b: Vector2, button: MouseButton) -> void:
	_button_at(a, button, true)
	var e := InputEventMouseMotion.new()
	e.relative = b - a
	e.button_mask = 1 << (button - 1)
	e.position = b
	root.push_input(e, true)
	_button_at(b, button, false)


func _key(code: Key) -> void:
	var e := InputEventKey.new()
	e.keycode = code
	e.pressed = true
	root.push_input(e, true)
	e.pressed = false
	root.push_input(e, true)


func _check(ok: bool, detail: String) -> void:
	if not ok:
		failures.append(detail)
		print("EARTHFORM_FAIL ", detail)


func _finish() -> void:
	paused = false
	current_scene.queue_free()
	await process_frame
	print("EARTHFORM_EDITOR ", "PASS" if failures.is_empty() else "FAIL ", failures)
	quit(0 if failures.is_empty() else 1)
