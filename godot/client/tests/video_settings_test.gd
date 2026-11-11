extends SceneTree

## Isolated video preferences contract. Headless verifies state/navigation,
## not GPU image quality, actual display modes, or performance improvements.
var failures: Array[String] = []
var preferences_path := "user://video-settings-test-%d.cfg" % OS.get_process_id()
var scene: Node3D
var ui: MotionOperatorUI
var original_config := PackedByteArray()
var had_original_config := false


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	had_original_config = FileAccess.file_exists(MotionOperatorUI.CONFIG_PATH)
	if had_original_config:
		original_config = FileAccess.get_file_as_bytes(MotionOperatorUI.CONFIG_PATH)
	var config := ConfigFile.new()
	config.set_value("unrelated", "keep", "unchanged")
	config.save(preferences_path)
	await _create_scene()
	check(ui._visual_quality.profile == "balanced", "fresh preferences select medium quality")
	check(is_equal_approx(ui._visual_quality.render_scale, 1.0), "fresh preferences use native scale")
	_verify_reconstruction("auto", "fresh preferences")
	var quality := ui.get_control_for_test("quality_selector") as OptionButton
	var scale := ui.get_control_for_test("render_scale_selector") as OptionButton
	var window := ui.get_control_for_test("window_mode_selector") as OptionButton
	var fps := ui.get_control_for_test("fps_limit_selector") as OptionButton
	check(quality != null and scale != null and window != null and fps != null, "video controls exist")
	if quality == null or scale == null or window == null or fps == null:
		await _finish()
		return
	check(quality.item_count == 4 and scale.item_count == 5, "four official presets and five scales")
	check(window.item_count == 3 and fps.item_count == 3, "existing window and FPS choices retained")
	var reconstruction := ui.get_control_for_test("reconstruction_selector") as OptionButton
	check(reconstruction != null and reconstruction.item_count == 3, "three reconstruction choices exposed")
	for mode in ["auto", "fsr1", "fsr2"]:
		_select("reconstruction_selector", mode)
		for render_scale in [0.85, 0.75, 0.67, 0.5, 1.0]:
			_select("render_scale_selector", render_scale)
			for frame in 3:
				await process_frame
			_verify_reconstruction(mode, "algorithm %s at %s" % [mode, render_scale])
		config.load(preferences_path)
		check(config.get_value("video", "reconstruction_mode", "") == mode, "requested algorithm persisted independently of runtime fallback")
	if DisplayServer.get_name() == "headless":
		check(ui._visual_quality.upscaler == "bilinear", "headless does not claim active FSR 2")
		var fallback_status := ui.get_control_for_test("video_settings_status") as Label
		check(fallback_status.visible and fallback_status.text.contains("保留原选择"), "fallback is visible without overwriting FSR 2 choice")
	for index in 3:
		check(String(window.get_item_metadata(index)) == ["windowed", "borderless", "fullscreen"][index], "window mode metadata")
		window.item_selected.emit(index)
		config.load(preferences_path)
		check(config.get_value("video", "window_mode", "") == window.get_item_metadata(index), "requested window mode persists")
		fps.item_selected.emit(1)
		config.load(preferences_path)
		check(config.get_value("video", "window_mode", "") == window.get_item_metadata(index), "FPS change retains requested mode even when DisplayServer refuses it")
	check(config.get_value("unrelated", "keep", "") == "unchanged", "video saves retain unrelated configuration")
	await _reload_scene()
	check(ui._requested_window_mode == "fullscreen" and Engine.max_fps == 120, "reload retains requested fullscreen and FPS pair")
	quality = ui.get_control_for_test("quality_selector") as OptionButton
	scale = ui.get_control_for_test("render_scale_selector") as OptionButton
	window = ui.get_control_for_test("window_mode_selector") as OptionButton
	fps = ui.get_control_for_test("fps_limit_selector") as OptionButton
	window.item_selected.emit(0)
	for index in 3:
		fps.item_selected.emit(index)
		check(Engine.max_fps == [60, 120, 0][index], "FPS selection applies")
	fps.item_selected.emit(1)
	var viewport_size := root.size
	var content_size := root.content_scale_size
	var physics_ticks := Engine.physics_ticks_per_second
	for preset in ["performance", "low", "balanced", "high"]:
		_select("quality_selector", preset)
		check(ui._visual_quality.profile == preset, "selected profile applies: " + preset)
		check(is_equal_approx(ui._visual_quality.render_scale, 0.75 if preset == "performance" else 1.0), "preset resets multiplier: " + preset)
		check(Engine.max_fps == 120, "quality keeps FPS cap")
		_verify_reconstruction("fsr2", "preset preserves algorithm")
	for value in [1.0, 0.85, 0.75, 0.67, 0.5]:
		_select("render_scale_selector", value)
		check(is_equal_approx(ui._visual_quality.render_scale, value), "independent multiplier applies")
		check(ui._visual_quality.profile == "high", "multiplier preserves effects profile")
	check(root.size == viewport_size and root.content_scale_size == content_size, "3D scaling preserves window and UI coordinate sizes")
	check(Engine.physics_ticks_per_second == physics_ticks, "quality keeps physics frequency")
	_select("quality_selector", "performance")
	_select("render_scale_selector", 0.67)
	check(quality.allow_reselect, "same preset can be selected again")
	_select("quality_selector", "performance")
	check(is_equal_approx(ui._visual_quality.render_scale, 0.75), "reselect resets custom multiplier")
	_select("render_scale_selector", 0.67)
	for theme in ["debug", "industrial", "sany"]:
		ui.set_ui_theme_for_test(theme)
		await process_frame
		await process_frame
		_verify_menu(theme)
		_verify_quality("performance", 0.67, "theme " + theme)
		_verify_reconstruction("fsr2", "theme " + theme)
		ui._on_advanced_toggled(true)
		check((ui._menu["tabs"] as TabContainer).current_tab == 3, "advanced action uses reordered page")
	ui._set_panel_collapsed(true)
	await _reload_scene()
	_verify_quality("performance", 0.67, "scene reload")
	_verify_reconstruction("fsr2", "scene reload")
	check(Engine.max_fps == 120, "scene reload retains FPS cap")
	ui._on_test_graphics_toggled(true)
	check(ui._visual_quality.profile == "test", "diagnostic mode enters")
	_verify_reconstruction("fsr2", "diagnostic mode")
	check((ui.get_control_for_test("render_scale_selector") as OptionButton).disabled, "diagnostic mode disables scale")
	_select("reconstruction_selector", "fsr1")
	check(ui._visual_quality.reconstruction_mode == "fsr2", "diagnostic mode rejects algorithm changes")
	await _reload_scene()
	check(ui._visual_quality.profile == "test", "diagnostic mode survives reload")
	_verify_reconstruction("fsr2", "diagnostic reload")
	ui._on_test_graphics_toggled(false)
	_verify_quality("performance", 0.67, "diagnostic exit restores preset and scale")
	_verify_reconstruction("fsr2", "diagnostic exit")
	ui._on_test_graphics_toggled(true)
	_select("quality_selector", "low")
	_verify_quality("low", 1.0, "official selection exits diagnostic mode")
	_verify_reconstruction("fsr2", "official selection restores algorithm")
	check(not ui._test_graphics_button.button_pressed, "diagnostic toggle synchronizes with official preset")

	# Older configs have an effects profile but no render multiplier.
	config = ConfigFile.new()
	config.set_value("ui", "quality_profile", "low")
	config.save(preferences_path)
	await _reload_scene()
	_verify_quality("low", 1.0, "legacy config migration")
	_verify_reconstruction("auto", "legacy config migration")
	config.set_value("video", "render_scale", 0.67)
	config.save(preferences_path)
	await _reload_scene()
	_verify_quality("low", 0.67, "legacy low-resolution config migration")
	_verify_reconstruction("auto", "legacy low-resolution config migration")
	config.set_value("ui", "quality_profile", "performance")
	config.set_value("video", "render_scale", -5.0)
	config.set_value("video", "reconstruction_mode", "unsupported")
	config.save(preferences_path)
	await _reload_scene()
	_verify_quality("performance", 0.75, "invalid multiplier falls back to preset default")
	_verify_reconstruction("auto", "invalid algorithm recovers")
	config.set_value("ui", "quality_profile", "unknown-preset")
	config.set_value("video", "render_scale", "invalid-number")
	config.set_value("video", "reconstruction_mode", 123)
	config.save(preferences_path)
	await _reload_scene()
	_verify_quality("balanced", 1.0, "invalid preset and multiplier recover")
	_verify_reconstruction("auto", "non-string algorithm recovers")
	ui.preferences_path = "user://missing-video-settings-parent-%d/preferences.cfg" % OS.get_process_id()
	_select("window_mode_selector", "fullscreen")
	_select("fps_limit_selector", 120)
	_select("quality_selector", "performance")
	check(ui._requested_window_mode == "fullscreen" and Engine.max_fps == 120, "quality reapplies pending pair without loading stale disk values")
	_select("reconstruction_selector", "fsr1")
	var status := ui.get_control_for_test("video_settings_status") as Label
	check(status != null and status.visible and status.text.contains("失败"), "save failure is visible to user")
	check(not FileAccess.file_exists(ui.preferences_path), "save failure did not create a preference file")
	ui._on_test_graphics_toggled(true)
	ui._refresh_warning({}, "running", "ready")
	check(ui._warning_label.visible and ui._warning_label.text.contains("保存失败"), "advanced test-toggle failure remains visible")
	ui._on_test_graphics_toggled(false)
	ui.preferences_path = preferences_path
	ui._save_quality_settings()
	config.load(preferences_path)
	check(config.get_value("video", "window_mode", "") == "fullscreen", "quality save retries unsaved requested mode")
	check(config.get_value("video", "fps_limit", -1) == 120, "quality save retries unsaved FPS limit")
	check(config.get_value("ui", "quality_profile", "") == "performance", "later video save retries unsaved quality")
	check(is_equal_approx(float(config.get_value("video", "render_scale", 0.0)), 0.75), "later video save retries unsaved scale")
	check(config.get_value("video", "reconstruction_mode", "") == "fsr1", "later video save retries unsaved algorithm")
	check(ui._video_settings_error.is_empty(), "successful retry clears save warning")
	await _reload_scene()
	check(ui._requested_window_mode == "fullscreen" and Engine.max_fps == 120, "retried video pair survives reload")
	await _finish()


func _create_scene() -> void:
	var catalog := root.get_node("MapCatalog")
	catalog.active_map_id = "training"
	catalog.retained_model_id = "sy135neo"
	scene = load("res://scenes/main.tscn").instantiate() as Node3D
	ui = scene.get_node("OperatorUI") as MotionOperatorUI
	ui.preferences_path = preferences_path
	root.add_child(scene)
	current_scene = scene
	for index in 3:
		await process_frame
		await physics_frame


func _reload_scene() -> void:
	ui._set_panel_collapsed(true)
	scene.queue_free()
	await process_frame
	await _create_scene()


func _verify_menu(label: String) -> void:
	var tabs := ui._menu["tabs"] as TabContainer
	check(tabs.get_tab_count() == 4, label + " four pages")
	for index in 4:
		check(tabs.get_tab_title(index) == ["设备与设置", "操作说明", "视频设置", "高级工具"][index], label + " page order")
	check(ui.get_control_for_test("video_page") == tabs.get_tab_control(2), label + " semantic video page lookup")
	ui._set_panel_collapsed(false)
	tabs.current_tab = 2
	var focusables: Array[Control] = []
	ui._collect_menu_focus(tabs.get_current_tab_control(), focusables)
	for key in ["quality_selector", "render_scale_selector", "reconstruction_selector", "window_mode_selector", "fps_limit_selector"]:
		check(focusables.has(ui.get_control_for_test(key)), label + " focused navigation reaches " + key)
	var joy := InputEventJoypadButton.new()
	joy.button_index = JOY_BUTTON_RIGHT_SHOULDER
	joy.pressed = true
	ui._input(joy)
	check(tabs.current_tab == 3, label + " controller video-to-advanced navigation")
	joy.button_index = JOY_BUTTON_LEFT_SHOULDER
	ui._input(joy)
	check(tabs.current_tab == 2, label + " controller advanced-to-video navigation")
	var nav: Array = ui._menu.get("nav", [])
	if not nav.is_empty():
		check(nav[2].text.contains("视频设置") and nav[3].text.contains("高级工具"), label + " sidebar order")
		check(ui._menu["page_title"].text == "视频设置", label + " sidebar title")
	ui._set_panel_collapsed(true)


func _verify_quality(preset: String, value: float, label: String) -> void:
	check(ui._visual_quality.profile == preset, label + " effects")
	check(is_equal_approx(ui._visual_quality.render_scale, value), label + " render multiplier")
	var quality := ui.get_control_for_test("quality_selector") as OptionButton
	var scale := ui.get_control_for_test("render_scale_selector") as OptionButton
	check(String(quality.get_selected_metadata()) == preset, label + " preset UI")
	check(is_equal_approx(float(scale.get_selected_metadata()), value), label + " scale UI")


func _verify_reconstruction(mode: String, label: String) -> void:
	check(ui._visual_quality.reconstruction_mode == mode, label + " requested algorithm")
	var quality := ui._visual_quality
	var expected := Viewport.SCALING_3D_MODE_BILINEAR
	var expected_upscaler := "bilinear"
	if DisplayServer.get_name() != "headless":
		var renderer := RenderingServer.get_current_rendering_method()
		var temporal := mode == "fsr2" or (mode == "auto" and quality.render_scale < 1.0)
		if temporal and renderer == "forward_plus":
			expected = Viewport.SCALING_3D_MODE_FSR2
			expected_upscaler = "fsr2"
		elif quality.render_scale < 1.0 and renderer in ["forward_plus", "mobile"]:
			expected = Viewport.SCALING_3D_MODE_FSR
			expected_upscaler = "fsr"
	check(root.scaling_3d_mode == expected, label + " actual viewport algorithm")
	check(is_equal_approx(root.scaling_3d_scale, quality.render_scale), label + " actual viewport scale")
	check(quality.upscaler == expected_upscaler, label + " actual algorithm record")
	var selector := ui.get_control_for_test("reconstruction_selector") as OptionButton
	check(selector != null, label + " algorithm control exists")
	if selector != null:
		check(String(selector.get_selected_metadata()) == mode, label + " algorithm UI")
		check(selector.disabled == (ui._visual_quality.profile == "test"), label + " algorithm availability")


func _select(key: String, value: Variant) -> void:
	var selector := ui.get_control_for_test(key) as OptionButton
	for index in selector.item_count:
		if selector.get_item_metadata(index) == value:
			selector.select(index)
			selector.item_selected.emit(index)
			return
	check(false, "missing option %s: %s" % [key, value])


func check(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)
		push_error(message)


func _finish() -> void:
	if is_instance_valid(ui):
		ui._set_panel_collapsed(true)
	if is_instance_valid(scene):
		scene.queue_free()
	await process_frame
	DirAccess.remove_absolute(preferences_path)
	check(FileAccess.file_exists(MotionOperatorUI.CONFIG_PATH) == had_original_config, "product config existence preserved")
	if had_original_config:
		check(FileAccess.get_file_as_bytes(MotionOperatorUI.CONFIG_PATH) == original_config, "product config bytes preserved")
	print("video_settings_test: ", "PASS" if failures.is_empty() else "FAIL (%d)" % failures.size())
	quit(0 if failures.is_empty() else 1)
