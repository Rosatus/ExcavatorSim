extends PanelContainer
## Presentation-only: all tooth geometry and the calibration datum belong to Gateway.

const GameSkin := preload("res://scripts/game_ui_theme.gd")
const POLL_SECONDS := 0.2
const STALE_MS := 1500

var guidance_enabled := false
var _bridge: Node
var _status_request: HTTPRequest
var _calibrate_request: HTTPRequest
var _value: Label
var _state: Label
var _gauge: DatumGauge
var _detail: Label
var _calibrate: Button
var _poll_elapsed := POLL_SECONDS
var _status_pending := false
var _calibrate_pending := false
var _last_status_ms := -1
var _instance_id := ""
var _snapshot: Dictionary = {}
var _tooth_marker: MeshInstance3D
var _datum_plate: MeshInstance3D
var _presentation: MotionPresentation


func _ready() -> void:
	name = "ElevationGuidanceHUD"
	process_mode = Node.PROCESS_MODE_ALWAYS
	custom_minimum_size = Vector2(268, 0)
	set_anchors_preset(Control.PRESET_TOP_RIGHT)
	offset_left = -288
	offset_right = -20
	offset_top = 96
	offset_bottom = 96
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 5)
	add_child(box)
	var header := HBoxContainer.new()
	box.add_child(header)
	var title := Label.new()
	title.text = "高程引导"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.add_theme_font_size_override("font_size", 20)
	header.add_child(title)
	_state = Label.new()
	_state.add_theme_font_size_override("font_size", 13)
	header.add_child(_state)
	var caption := Label.new()
	caption.text = "中心齿尖相对高程"
	caption.add_theme_font_size_override("font_size", 14)
	caption.add_theme_color_override("font_color", Color("9cabbc"))
	box.add_child(caption)
	_value = Label.new()
	_value.text = "— m"
	_value.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_value.add_theme_font_size_override("font_size", 42)
	box.add_child(_value)
	_gauge = DatumGauge.new()
	_gauge.custom_minimum_size = Vector2(224, 32)
	_gauge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(_gauge)
	_detail = Label.new()
	_detail.text = "等待网关数据"
	_detail.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_detail.add_theme_font_size_override("font_size", 15)
	_detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_detail.custom_minimum_size = Vector2(224, 22)
	box.add_child(_detail)
	_calibrate = Button.new()
	_calibrate.name = "HeightCalibrate"
	_calibrate.text = "以当前齿尖置零"
	_calibrate.tooltip_text = "将当前齿尖位置设为 0.000 m 基准；再次点击可重新设定"
	_calibrate.custom_minimum_size.y = 34
	_calibrate.disabled = true
	_calibrate.pressed.connect(_on_calibrate_pressed)
	box.add_child(_calibrate)
	_status_request = HTTPRequest.new()
	_status_request.timeout = 2.0
	add_child(_status_request)
	_status_request.request_completed.connect(_on_status_completed)
	_calibrate_request = HTTPRequest.new()
	_calibrate_request.timeout = 5.0
	add_child(_calibrate_request)
	_calibrate_request.request_completed.connect(_on_calibrate_completed)
	_bridge = get_node_or_null("/root/CanTelemetryBridge")
	var sphere := SphereMesh.new()
	sphere.radius = 0.035
	sphere.height = 0.07
	_tooth_marker = _world_marker(sphere, Color("ffca67"))
	var plane := BoxMesh.new()
	plane.size = Vector3(1.2, 0.009, 1.2)
	_datum_plate = _world_marker(plane, Color(0.15, 0.75, 0.9, 0.33))
	set_theme_variant(GameSkin.VARIANT_DEBUG)
	hide()


func _world_marker(shape: Mesh, color: Color) -> MeshInstance3D:
	var marker := MeshInstance3D.new()
	marker.mesh = shape
	marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.no_depth_test = shape is SphereMesh
	material.albedo_color = color
	marker.material_override = material
	add_child(marker)
	marker.hide()
	return marker


func _update_world_marks() -> void:
	_tooth_marker.hide()
	_datum_plate.hide()
	if not guidance_enabled or not is_visible_in_tree() or _calibrate.disabled:
		return
	if not is_instance_valid(_presentation):
		var scene := get_tree().current_scene
		if scene != null:
			_presentation = scene.get_node_or_null("MotionPresentation") as MotionPresentation
	if _presentation == null:
		return
	var point: Variant = _presentation.center_tooth_world()
	if not _snapshot_matches_model(_snapshot):
		return
	var reference: Variant = _snapshot.get("scene_reference_y")
	if point == null:
		return
	_tooth_marker.global_position = point
	_tooth_marker.show()
	if reference == null or not _gauge.has_reading:
		return
	_datum_plate.global_position = Vector3(point.x, reference, point.z)
	_datum_plate.show()


func _snapshot_matches_model(reading: Dictionary) -> bool:
	if not is_instance_valid(_presentation):
		return true
	var model := _presentation.get_active_model_id()
	var attachment := _presentation.get_active_attachment_id()
	var tool := 0 if attachment in ["", "none+standard_bucket"] else (1 if attachment == "rigid+standard_bucket" else 2)
	return String(reading.get("model_id", model)) == model and int(reading.get("tool_code", 0)) == tool


func set_theme_variant(_variant: String) -> void:
	var style := StyleBoxFlat.new()
	style.bg_color = Color("101923f5")
	style.border_color = Color("344454")
	style.set_border_width_all(1)
	style.set_corner_radius_all(12)
	style.shadow_color = Color(0, 0, 0, 0.25)
	style.shadow_size = 6
	style.content_margin_left = 16
	style.content_margin_right = 16
	style.content_margin_top = 14
	style.content_margin_bottom = 14
	add_theme_stylebox_override("panel", style)
	add_theme_color_override("font_color", Color("ecf4f7"))
	if _value != null:
		_value.add_theme_color_override("font_color", Color("f3f7fc"))
	if _calibrate != null:
		var button_style := StyleBoxFlat.new()
		button_style.bg_color = Color("203747")
		button_style.border_color = Color("50778a")
		button_style.set_border_width_all(1)
		button_style.set_corner_radius_all(6)
		_calibrate.add_theme_stylebox_override("normal", button_style)
		var hover := button_style.duplicate() as StyleBoxFlat
		hover.bg_color = button_style.bg_color.lightened(0.18)
		_calibrate.add_theme_stylebox_override("hover", hover)


func set_guidance_enabled(enabled: bool) -> void:
	guidance_enabled = enabled
	_poll_elapsed = POLL_SECONDS
	if not enabled:
		_status_request.cancel_request()
		_calibrate_request.cancel_request()
		_status_pending = false
		_calibrate_pending = false
		_snapshot = {}
		_last_status_ms = -1
		_instance_id = ""
		_set_unavailable("等待网关数据")
	elif _bridge != null and not _bridge.is_gateway_online():
		# Enabling guidance does not enable CAN recording or ICT frame output.
		# The bridge already streams telemetry independently of those features.
		if DisplayServer.get_name() != "headless" and String(_bridge.get_gateway_lifecycle_state()) == "idle":
			_bridge.spawn_gateway()


func _process(delta: float) -> void:
	_update_world_marks()
	if not guidance_enabled:
		return
	if _bridge == null or not _bridge.is_gateway_online():
		_set_unavailable("网关未连接")
		return
	if _last_status_ms < 0 or Time.get_ticks_msec() - _last_status_ms > STALE_MS:
		_set_unavailable("等待有效高程数据")
	_poll_elapsed += delta
	if _poll_elapsed < POLL_SECONDS or _status_pending:
		return
	_poll_elapsed = 0.0
	_status_pending = true
	var result := _status_request.request(_base_url() + "/api/v1/status")
	if result != OK:
		_status_pending = false
		_set_unavailable("无法连接高程服务")


func _base_url() -> String:
	return "http://127.0.0.1:%d" % int(_bridge.web_port)


func _on_status_completed(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	_status_pending = false
	if not guidance_enabled:
		return
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		_set_unavailable("高程服务不可用")
		return
	var decoded: Variant = JSON.parse_string(body.get_string_from_utf8())
	if not decoded is Dictionary or not decoded.get("status") is Dictionary:
		_set_unavailable("高程数据格式无效")
		return
	var status: Dictionary = decoded["status"]
	var guidance: Variant = status.get("elevation_guidance")
	if not guidance is Dictionary:
		_set_unavailable("请更新 Gateway 以启用高程引导")
		return
	_instance_id = String(guidance.get("instance_id", ""))
	_last_status_ms = Time.get_ticks_msec()
	apply_guidance_snapshot(guidance)


func apply_guidance_snapshot(snapshot: Dictionary) -> void:
	_snapshot = snapshot.duplicate(true)
	if not _snapshot_matches_model(snapshot):
		_set_unavailable("等待当前机型与属具的高程数据")
		return
	_calibrate.disabled = not bool(snapshot.get("valid", false)) or _calibrate_pending
	if not bool(snapshot.get("valid", false)):
		_set_unavailable(_guidance_error_copy(String(snapshot.get("error", ""))))
		return
	if not bool(snapshot.get("calibrated", false)):
		_value.text = "— m"
		_set_indicator("未校准", Color("aab8c8"))
		_detail.text = "将齿尖放到基准位置\n点击下方按钮设为零点"
		return
	var relative: Variant = snapshot.get("relative_elevation_m")
	if not (relative is float or relative is int) or not is_finite(float(relative)):
		_set_unavailable("相对高程无效，请重新校准")
		return
	var height := float(relative)
	if absf(height) < 0.0005:
		height = 0.0
	var tint := Color("63d6b0") if height == 0.0 else (Color("6fc5ff") if height > 0 else Color("ffc477"))
	_set_indicator("已校准", tint, true, height)
	_value.text = "%+.3f m" % height
	var scene_relative: Variant = snapshot.get("scene_relative_m")
	_detail.text = "场景测点   %+.3f m" % float(scene_relative) if scene_relative != null else "相对置零基准"


func _set_unavailable(message: String) -> void:
	_value.text = "— m"
	_set_indicator("暂无数据", Color("aab8c8"))
	_detail.text = message if not message.is_empty() else "等待有效高程数据"
	_calibrate.disabled = true


static func _guidance_error_copy(error: String) -> String:
	if "标准斗" in error:
		return error
	if "m_lFQ2" in error:
		return "当前机型缺少第二臂段长度标定"
	if "SY155W" in error or "does not support" in error:
		return "当前机型暂不支持高程引导"
	if "stale" in error or "telemetry" in error:
		return "等待最新姿态数据"
	if "instance" in error or "generation" in error:
		return "设备或网关已更新，请重新校准"
	if "length" in error or "calibration" in error:
		return "标定数据无效，请检查机型标定"
	return "等待有效高程数据"


func _on_calibrate_pressed() -> void:
	if not guidance_enabled or _calibrate.disabled or _bridge == null:
		return
	_calibrate_pending = true
	_calibrate.disabled = true
	_set_indicator("校准中", Color("aab8c8"))
	_detail.text = "正在设置当前齿尖为零点…"
	var payload := {"instance_id": _instance_id}
	var result := _calibrate_request.request(_base_url() + "/api/v1/elevation/calibrate", PackedStringArray(["Content-Type: application/json"]), HTTPClient.METHOD_POST, JSON.stringify(payload))
	if result != OK:
		_calibrate_pending = false
		_set_unavailable("高度校准请求失败")


func _on_calibrate_completed(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	_calibrate_pending = false
	if not guidance_enabled:
		return
	if result != HTTPRequest.RESULT_SUCCESS or code < 200 or code >= 300:
		var decoded: Variant = JSON.parse_string(body.get_string_from_utf8())
		var message := "高度校准失败，请等待有效数据后重试"
		if decoded is Dictionary and decoded.get("error") is Dictionary:
			message = _guidance_error_copy(String(decoded["error"].get("message", "")))
		_set_unavailable(message)
	else:
		_value.text = "— m"
		_set_indicator("更新中", Color("aab8c8"))
		_detail.text = "校准成功，正在更新高程"
	_poll_elapsed = POLL_SECONDS


func get_control_for_test(id: String) -> Control:
	return {"value": _value, "detail": _detail, "calibrate": _calibrate}.get(id) as Control


func _set_indicator(text: String, tint: Color, has_reading := false, height := 0.0) -> void:
	_state.text = text
	_state.add_theme_color_override("font_color", tint)
	_value.add_theme_color_override("font_color", tint if has_reading else Color("aab8c8"))
	_gauge.has_reading = has_reading
	_gauge.height_m = height
	_gauge.tint = tint
	_gauge.queue_redraw()


class DatumGauge extends Control:
	var has_reading := false
	var height_m := 0.0
	var tint := Color("aab8c8")

	func _draw() -> void:
		var middle := size.x * 0.5
		var y := 9.0
		var font := ThemeDB.fallback_font
		draw_string(font, Vector2(2, 30), "−1 m", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("91a9b8"))
		draw_string(font, Vector2(middle - 3, 30), "0", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("91a9b8"))
		draw_string(font, Vector2(size.x - 29, 30), "+1 m", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("91a9b8"))
		draw_line(Vector2(3, y), Vector2(size.x - 3, y), Color("526578"), 2)
		for index in range(9):
			var x := lerpf(3, size.x - 3, index / 8.0)
			var tick := 8.0 if index == 4 else 3.0
			draw_line(Vector2(x, y - tick), Vector2(x, y + tick), Color("92a6b5"), 1)
		if has_reading:
			var x := middle + clampf(height_m, -1.0, 1.0) * (middle - 3.0)
			draw_line(Vector2(middle, y), Vector2(x, y), tint, 3)
			draw_circle(Vector2(x, y), 4, tint)
