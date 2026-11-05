extends SceneTree

const Profile = preload("res://scripts/earthwork_terrain_profile.gd")
const PREFS := "user://earthwork_toggle_test.cfg"
const SAMPLE := Vector2(-17, 12)
var failures: Array[String] = []


func _initialize() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)


func _scene(map_id: String) -> Node3D:
	var catalog = root.get_node("MapCatalog")
	catalog.active_map_id = map_id
	catalog.retained_model_id = "sy135"
	var scene := load("res://scenes/main.tscn").instantiate() as Node3D
	scene.get_node("OperatorUI").preferences_path = PREFS
	root.add_child(scene)
	current_scene = scene
	return scene


func _wait_zone(zone: VoxelWorkZone) -> bool:
	for frame in 1200:
		if zone.readiness.is_ready(zone.initial_ticket):
			return true
		await physics_frame
	return false


func _height() -> float:
	var hit := root.get_world_3d().direct_space_state.intersect_ray(
		PhysicsRayQueryParameters3D.create(Vector3(SAMPLE.x, 10, SAMPLE.y), Vector3(SAMPLE.x, -6, SAMPLE.y), 1))
	return float(hit.get("position", Vector3(0, -1000, 0)).y)


func _confirm(ui: MotionOperatorUI, enabled: bool) -> void:
	var button := ui.get_control_for_test("earthwork_roughness") as CheckButton
	button.button_pressed = enabled
	_check(ui._confirmation.visible, "toggle asks before discarding current work")
	ui._confirmation.hide()
	ui._on_destructive_confirmed()


func _run() -> void:
	var settings := ConfigFile.new()
	settings.set_value("ui", "earthwork_roughness_enabled", false)
	_check(settings.save(PREFS) == OK, "isolated preferences save")
	var scene := _scene("earthwork")
	var zone := scene.get_node("TerrainRoot/VoxelWorkZone") as VoxelWorkZone
	var session := scene.get_node("ProductSession") as ProductSession
	var ui := scene.get_node("OperatorUI") as MotionOperatorUI
	_check(not zone.earthwork_roughness_enabled, "saved off applies before initial build")
	_check(await _wait_zone(zone), "initial smooth collision ready")
	_check(zone.reset_count == 0, "loading preference does not reset startup terrain")
	_check(absf(_height() - Profile.target_surface_height_m(SAMPLE.x, SAMPLE.y)) < 0.16, "saved off creates smooth native collision")
	_check(is_equal_approx(zone.layout.original_surface_height_at(SAMPLE), Profile.target_surface_height_m(SAMPLE.x, SAMPLE.y)), "smooth original surface matches cleanup datum")
	var before_generation := zone.readiness.generation
	_check(session.request_earthwork_roughness(false), "reapplying same setting succeeds")
	_check(zone.readiness.generation == before_generation, "same setting does not reset")
	var button := ui.get_control_for_test("earthwork_roughness") as CheckButton
	_check(not button.disabled and not button.button_pressed, "advanced control reflects saved off")
	_check((ui._menu["tabs"] as TabContainer).get_tab_control(3).is_ancestor_of(button), "roughness control lives in Advanced tools")
	ui._set_panel_collapsed(false)
	button.button_pressed = true
	_check(ui._confirmation.visible and not button.button_pressed, "pending toggle displays current world state")
	ui._confirmation.hide()
	ui._on_destructive_canceled()
	settings.load(PREFS)
	_check(not bool(settings.get_value("ui", "earthwork_roughness_enabled", true)), "cancel does not persist desired state")
	_check(zone.readiness.generation == before_generation, "cancel preserves terrain generation")
	_confirm(ui, true)
	_check(zone.readiness.generation == before_generation + 1, "confirmed on uses one normal reset")
	_check(session.lifecycle == ProductSession.LIFECYCLE_RUNNING and not paused, "reset resumes product gameplay and releases menu pause")
	_check(await _wait_zone(zone), "rough collision ready after enable")
	_check(absf(_height() - Profile.surface_height_m(SAMPLE.x, SAMPLE.y)) < 0.16, "enabled native collision includes original C protrusion")
	_check(is_equal_approx(zone.layout.original_surface_height_at(SAMPLE), Profile.surface_height_m(SAMPLE.x, SAMPLE.y)), "rough cleanup surface follows initial protrusions")
	settings.load(PREFS)
	_check(bool(settings.get_value("ui", "earthwork_roughness_enabled", false)), "accepted on is persisted")
	before_generation = zone.readiness.generation
	ui.set_ui_theme_for_test("industrial")
	button = ui.get_control_for_test("earthwork_roughness") as CheckButton
	_check(button.button_pressed and not button.disabled, "theme rebuild retains toggle state")
	_check(zone.readiness.generation == before_generation, "theme rebuild does not reset world")
	_confirm(ui, false)
	_check(zone.readiness.generation == before_generation + 1, "confirmed off uses one normal reset")
	_check(await _wait_zone(zone), "smooth collision ready after disable")
	_check(absf(_height() - Profile.target_surface_height_m(SAMPLE.x, SAMPLE.y)) < 0.16, "disable removes protrusions from collision")
	_check(not zone._generator.earthwork_roughness_enabled, "generator freezes smooth configuration")
	_check(session.request_reset(), "ordinary reset accepted")
	_check(await _wait_zone(zone), "ordinary reset collision ready")
	_check(not zone.earthwork_roughness_enabled, "ordinary reset preserves off")
	_check(absf(_height() - Profile.target_surface_height_m(SAMPLE.x, SAMPLE.y)) < 0.16, "ordinary reset remains smooth")
	_check(session.request_model_switch("sy135neo"), "model switch accepted")
	_check(await _wait_zone(zone), "model switch rebuilds collision")
	_check(not zone.earthwork_roughness_enabled and not zone._generator.earthwork_roughness_enabled, "model switch preserves smooth choice")
	scene.queue_free()
	await process_frame
	await process_frame
	scene = _scene("earthwork")
	zone = scene.get_node("TerrainRoot/VoxelWorkZone") as VoxelWorkZone
	_check(not zone.earthwork_roughness_enabled and zone.reset_count == 0, "reload starts directly with saved off")
	_check(await _wait_zone(zone), "reload collision ready")
	scene.queue_free()
	await process_frame
	await process_frame
	scene = _scene("training")
	zone = scene.get_node("TerrainRoot/VoxelWorkZone") as VoxelWorkZone
	session = scene.get_node("ProductSession") as ProductSession
	ui = scene.get_node("OperatorUI") as MotionOperatorUI
	_check((ui.get_control_for_test("earthwork_roughness") as CheckButton).disabled, "toggle disabled outside earthwork")
	before_generation = zone.readiness.generation
	_check(not session.request_earthwork_roughness(false), "non-earthwork rejects toggle request")
	_check(zone.readiness.generation == before_generation, "non-earthwork request cannot reset another map")
	_check(await _wait_zone(zone), "training collision ready before cleanup")
	scene.queue_free()
	await process_frame
	await process_frame
	DirAccess.remove_absolute(PREFS)
	for failure in failures:
		push_error(failure)
	print("earthwork_toggle_test: ", "PASS" if failures.is_empty() else "FAIL", " ", failures)
	quit(0 if failures.is_empty() else 1)
