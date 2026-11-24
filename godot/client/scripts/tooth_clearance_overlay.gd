extends Control
## Camera-projected world ruler; no physics/input/CAN ownership.
const Sampler := preload("res://scripts/tooth_clearance_sampler.gd")
const CYAN := Color("a3f0ee")
const AMBER := Color("ffd391")
const ROSE := Color("ff9b98")
const CARD_SIZE := Vector2(174, 70)
var sampler := Sampler.new()
var presentation: MotionPresentation
var enabled := false
var snapshot: Dictionary = {}
var _cutting: Dictionary = {}
var _identity := ""
var _a := Vector2.ZERO
var _b := Vector2.ZERO
var _ring := PackedVector2Array()
var _card := Rect2()
var _projected := false
var _color := CYAN

func _ready() -> void:
	name = "ToothClearanceOverlay"
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = 100 # Project after the camera has followed its render pose.
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	set_enabled(enabled)

func configure(root: Node3D) -> void:
	sampler.configure(root)
	presentation = root.get_node_or_null("MotionPresentation") as MotionPresentation
	if presentation != null:
		presentation.model_replacing.connect(invalidate)
		presentation.model_activated.connect(func(_model: String, _asset: Node3D): invalidate())
		presentation.attachment_changed.connect(func(_attachment: String): invalidate())

func invalidate() -> void:
	_identity = ""
	_cutting.clear()
	snapshot.clear()
	_projected = false
	queue_redraw()

func set_enabled(value: bool) -> void:
	enabled = value
	visible = value
	set_process(value)
	if not value:
		invalidate()

func _tooth() -> Variant:
	if not is_instance_valid(presentation) or (presentation.get_active_attachment_id().is_empty() and not presentation.native_tool_available()):
		return null
	var identity := presentation.get_active_model_id() + "|" + presentation.get_active_attachment_id()
	if identity != _identity:
		_identity = identity
		_cutting = presentation.get_measurable_cutting_edge()
	var center: Array = _cutting.get("center_godot", [])
	var frame := presentation.get_soil_frame_node(String(_cutting.get("frame", "bucket_link")))
	if frame == null or center.size() != 3:
		return null
	return frame.get_global_transform_interpolated() * Vector3(float(center[0]), float(center[1]), float(center[2]))

func _process(_delta: float) -> void:
	if not enabled:
		return
	var tooth: Variant = _tooth()
	if tooth == null:
		snapshot = {"valid": false, "reason": "当前附件无有效齿尖"}
	else:
		snapshot = Sampler.reading(tooth, sampler.height_at(tooth))
	_project(get_viewport().get_camera_3d())
	queue_redraw()

func _project(camera: Camera3D) -> void:
	_projected = false
	_ring.clear()
	if not snapshot.get("valid", false) or camera == null:
		return
	var tooth: Vector3 = snapshot.tooth
	var surface: Vector3 = snapshot.surface
	if camera.is_position_behind(tooth) or camera.is_position_behind(surface):
		return
	_a = camera.unproject_position(tooth)
	_b = camera.unproject_position(surface)
	var bounds := Rect2(Vector2.ZERO, size).grow(-8)
	if not bounds.has_point(_a) or not bounds.has_point(_b):
		return
	_card = label_rect(_a, _b, size)
	if _card.size == Vector2.ZERO:
		return
	for i in 49:
		var angle := TAU * float(i) / 48.0
		var point := surface + Vector3(cos(angle), 0, sin(angle)) * 0.16
		if camera.is_position_behind(point):
			_ring.clear()
			break
		_ring.append(camera.unproject_position(point))
	var distance := float(snapshot.distance)
	_color = ROSE if distance < -0.005 else (AMBER if distance < 0.10 else CYAN)
	_projected = true

static func label_rect(a: Vector2, b: Vector2, viewport: Vector2) -> Rect2:
	var midpoint := (a + b) * 0.5
	var bounds := Rect2(Vector2(12, 12), viewport - Vector2(24, 24))
	for side in [1.0, -1.0]:
		var pos := midpoint + Vector2(30 if side > 0 else -CARD_SIZE.x - 30, -CARD_SIZE.y * 0.5)
		var rect := Rect2(pos, CARD_SIZE)
		if bounds.encloses(rect) and not rect.grow(10).has_point(a) and not rect.grow(10).has_point(b):
			return rect
	return Rect2()

func _draw() -> void:
	if not enabled:
		return
	var font := ThemeDB.fallback_font
	if not snapshot.get("valid", false):
		var notice := Rect2(Vector2(size.x * 0.5 - 140, size.y - 74), Vector2(280, 42))
		_panel(notice, Color("80949d"))
		draw_string(font, notice.position + Vector2(16, 27), String(snapshot.get("reason", "等待地表")), HORIZONTAL_ALIGNMENT_LEFT, 250, 16, Color("d1dce1"))
		return
	if not _projected:
		return
	# Dark under-stroke keeps the thin luminous ruler legible on bright soil.
	draw_line(_a, _b, Color(0.02, 0.06, 0.08, 0.85), 5, true)
	draw_line(_a, _b, _color, 1.5, true)
	var tangent := (_b - _a).normalized()
	if tangent.length_squared() < 0.1:
		tangent = Vector2.DOWN
	var normal := Vector2(-tangent.y, tangent.x)
	for endpoint in [_a, _b]:
		draw_line(endpoint - normal * 7, endpoint + normal * 7, Color("10242b"), 5, true)
		draw_line(endpoint - normal * 7, endpoint + normal * 7, _color, 2, true)
	var length := _a.distance_to(_b)
	var ticks := mini(20, int(length / 18.0))
	for i in range(1, ticks):
		var at := _a.lerp(_b, float(i) / ticks)
		draw_line(at - normal * 2.5, at + normal * 2.5, Color(_color, 0.5), 1, true)
	if _ring.size() > 2:
		draw_polyline(_ring, Color(_color, 0.14), 8, true)
		draw_polyline(_ring, _color, 1.4, true)
	draw_circle(_a, 5, Color("10242b"), true, -1, true)
	draw_circle(_a, 2.5, _color, true, -1, true)
	draw_circle(_b, 2.5, _color, true, -1, true)
	var join := Vector2(_card.position.x if _card.position.x > (_a.x + _b.x) * 0.5 else _card.end.x, _card.get_center().y)
	draw_line((_a + _b) * 0.5, join, Color(_color, 0.55), 1, true)
	_panel(_card, _color)
	draw_string(font, _card.position + Vector2(14, 23), "齿尖 · " + String(snapshot.state), HORIZONTAL_ALIGNMENT_LEFT, 145, 14, _color)
	var value := "%.2f" % absf(float(snapshot.distance))
	draw_string(font, _card.position + Vector2(14, 54), value, HORIZONTAL_ALIGNMENT_LEFT, 120, 28, Color("f0fafb"))
	draw_string(font, _card.position + Vector2(149, 53), "m", HORIZONTAL_ALIGNMENT_LEFT, 16, 14, Color("99b2bd"))

func _panel(rect: Rect2, accent: Color) -> void:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.025, 0.055, 0.075, 0.88)
	style.border_color = Color(accent, 0.45)
	style.set_border_width_all(1)
	style.set_corner_radius_all(10)
	style.shadow_color = Color(0, 0, 0, 0.25)
	style.shadow_size = 6
	draw_style_box(style, rect)
	draw_line(rect.position + Vector2(1, 14), rect.position + Vector2(1, rect.size.y - 14), accent, 2, true)
