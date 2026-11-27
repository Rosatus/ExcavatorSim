extends Control

const GameSkin := preload("res://scripts/game_ui_theme.gd")
const INK := Color("152a3d")
const SECONDARY := Color("435c70")
const HOME_ORBIT := Vector2(2.12, 0.31)
var compact := false
var _presentation: MotionPresentation
var _rig: AttachmentRig
var _view: SubViewport
var _camera: Camera3D
var _meshes: Node3D
var _shadow: MeshInstance3D
var _corners := PackedVector3Array()
var _bounds := AABB()
var _pivot := Vector3.ZERO
var _fit_height := 1.0
var _orbit := HOME_ORBIT
var _zoom := 1.0
var _dragging := false
var _pending := false
var _model := ""
var _coupler := ""
var _tool := ""
var _card := GameSkin.box(Color("d2dee6"), 16, 0)

func bind(presentation: MotionPresentation, rig: AttachmentRig) -> void:
	_presentation = presentation
	_rig = rig
	if presentation != null:
		presentation.model_activated.connect(func(_id, _asset): _schedule_snapshot())
	if rig != null:
		rig.attachment_activated.connect(func(_id): _schedule_snapshot())
	_schedule_snapshot()

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_PASS
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	if compact:
		tooltip_text = "拖动旋转，Ctrl + 滚轮缩放，双击复位"
	visibility_changed.connect(_visibility_changed)
	resized.connect(_layout_view)

func _visibility_changed() -> void:
	_dragging = false
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	if is_visible_in_tree():
		_schedule_snapshot()
	elif _view != null:
		_view.render_target_update_mode = SubViewport.UPDATE_DISABLED

func _schedule_snapshot() -> void:
	if not _pending and is_visible_in_tree():
		_pending = true
		_snapshot.call_deferred()

func _create_studio() -> void:
	_view = SubViewport.new()
	_view.world_3d = World3D.new()
	_view.transparent_bg = true
	_view.gui_disable_input = true
	_view.msaa_3d = Viewport.MSAA_2X
	_view.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_view)
	var studio := Environment.new()
	studio.background_mode = Environment.BG_COLOR
	studio.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	studio.ambient_light_color = Color("e2eaf3")
	studio.ambient_light_energy = 1.05
	studio.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	studio.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	_view.world_3d.environment = studio
	_add_light(Vector3(-46, -32, 0), Color("fff3e3"), 2.4)
	_add_light(Vector3(-24, 140, 0), Color("d2e4ff"), 1.7)
	_camera = Camera3D.new()
	_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	_view.add_child(_camera)
	_shadow = MeshInstance3D.new()
	_shadow.mesh = PlaneMesh.new()
	var fade := Gradient.new()
	fade.colors = PackedColorArray([Color("253a507a"), Color("253a5000")])
	fade.interpolation_mode = Gradient.GRADIENT_INTERPOLATE_CUBIC
	var shadow_map := GradientTexture2D.new()
	shadow_map.gradient = fade
	shadow_map.fill = GradientTexture2D.FILL_RADIAL
	shadow_map.fill_from = Vector2(0.5, 0.5)
	shadow_map.fill_to = Vector2(1, 0.5)
	var material := StandardMaterial3D.new()
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_texture = shadow_map
	_shadow.material_override = material
	_view.add_child(_shadow)
	_meshes = Node3D.new()
	_view.add_child(_meshes)

func _add_light(angles: Vector3, color: Color, energy: float) -> void:
	var light := DirectionalLight3D.new()
	light.rotation_degrees = angles
	light.light_color = color
	light.light_energy = energy
	_view.add_child(light)

# The mounted stack is already under the active asset. Copy only visible rigid
# geometry, in chassis space, including the actual material overrides at each pin.
func _snapshot() -> void:
	_pending = false
	if not is_visible_in_tree() or _presentation == null: return
	if _view == null: _create_studio()
	for child in _meshes.get_children(): child.free()
	_corners.clear()
	var asset := _presentation.get_active_visual_root()
	var base := _presentation.get_frame_node("base_link")
	var model := _presentation.get_active_model_id()
	if model != _model:
		_orbit = HOME_ORBIT
		_zoom = 1.0
	_model = model
	if _rig != null:
		_coupler = _rig.coupler_display_name(_rig.active_coupler_id()).replace("无（直接销接）", "直接销接")
		_tool = _rig.tool_display_name(_rig.active_tool_id())
	if asset != null and base != null:
		var to_chassis := base.global_transform.orthonormalized().affine_inverse()
		for source: MeshInstance3D in asset.find_children("*", "MeshInstance3D", true, false):
			if source.mesh == null or not source.is_visible_in_tree(): continue
			var visual := MeshInstance3D.new()
			visual.mesh = source.mesh
			visual.transform = to_chassis * source.global_transform
			visual.material_override = source.material_override
			for surface in source.get_surface_override_material_count():
				visual.set_surface_override_material(surface, CameraRig.exterior_surface_override(source, surface))
			_meshes.add_child(visual)
			var box := source.get_aabb()
			for i in 8:
				var point := visual.transform * box.get_endpoint(i)
				_bounds = AABB(point, Vector3.ZERO) if _corners.is_empty() else _bounds.expand(point)
				_corners.append(point)
	if not _corners.is_empty():
		# Chassis space places the undercarriage at the turntable origin.
		var width := minf(_bounds.size.x, _bounds.size.z)
		(_shadow.mesh as PlaneMesh).size = Vector2(width * 1.7, width * 2.3)
		_shadow.position.y = _bounds.position.y - 0.03
	_layout_view()

func _stage() -> Rect2:
	var top := 48.0 if compact else 130.0
	var bottom := 56.0 if compact else 92.0
	return Rect2(10, top, maxf(1, size.x - 20), maxf(1, size.y - top - bottom))

func _layout_view() -> void:
	if _view != null and is_visible_in_tree():
		_view.size = Vector2i(_stage().size).max(Vector2i(2, 2))
		_frame_assembly()
		_aim_camera()
	queue_redraw()

func _frame_assembly() -> void:
	if _corners.is_empty(): return
	var center := _bounds.get_center()
	var home := _orbit_basis(HOME_ORBIT)
	var projected := Rect2(Vector2.ZERO, Vector2.ZERO)
	for p in _corners:
		var local := home.transposed() * (p - center)
		projected = projected.expand(Vector2(local.x, local.y))
	_pivot = center + home.x * projected.get_center().x + home.y * projected.get_center().y
	_fit_height = maxf(projected.size.y, projected.size.x * _view.size.y / _view.size.x) * 1.09

func _orbit_basis(angles: Vector2) -> Basis:
	var direction := Vector3(sin(angles.x) * cos(angles.y), sin(angles.y), cos(angles.x) * cos(angles.y))
	return Basis.looking_at(-direction)

func _aim_camera() -> void:
	if _corners.is_empty(): return
	var axes := _orbit_basis(_orbit)
	_camera.transform = Transform3D(axes, _pivot + axes.z * (_bounds.size.length() + 2.0))
	_camera.size = _fit_height / _zoom
	_view.render_target_update_mode = SubViewport.UPDATE_ONCE

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT:
			_dragging = event.pressed
			mouse_default_cursor_shape = Control.CURSOR_DRAG if _dragging else Control.CURSOR_POINTING_HAND
			if event.double_click:
				_orbit = HOME_ORBIT
				_zoom = 1.0
				_aim_camera()
			accept_event()
		elif event.pressed and (not compact or event.ctrl_pressed) and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			_zoom = clampf(_zoom * (1.14 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / 1.14), 0.7, 2.8)
			_aim_camera()
			accept_event()
	elif event is InputEventMouseMotion and _dragging and event.button_mask & MOUSE_BUTTON_MASK_LEFT:
		_orbit.x -= event.relative.x * 0.009
		_orbit.y = clampf(_orbit.y + event.relative.y * 0.008, -0.2, 1.35)
		_aim_camera()
		accept_event()

func _draw() -> void:
	var area := Rect2(Vector2.ZERO, size)
	draw_style_box(_card, area)
	var inset := 16.0 if compact else 24.0
	var font := GameSkin.typeface()
	var strong := GameSkin.typeface(700)
	var title_size := 26 if compact else clampi(roundi(size.x * 0.125), 34, 68)
	var nameplate := OperatorUIStrings.model_name(_model).trim_prefix("SANY ")
	if not compact:
		draw_string(font, Vector2(inset, 36), "当前机型", HORIZONTAL_ALIGNMENT_LEFT, -1, 15, SECONDARY)
	draw_string(strong, Vector2(inset, 34 if compact else 46 + title_size), nameplate, HORIZONTAL_ALIGNMENT_LEFT, -1, title_size, INK)
	var hint := "拖动旋转 · 双击复位" if compact else "拖动旋转   滚轮缩放   双击复位"
	var top := 30.0 if compact else 35.0
	draw_string(font, Vector2(inset, top), hint, HORIZONTAL_ALIGNMENT_RIGHT, size.x - 2 * inset, 13, SECONDARY)
	if _view != null and not _corners.is_empty():
		draw_texture_rect(_view.get_texture(), _stage(), false)
	var line_y := size.y - (52.0 if compact else 82.0)
	draw_line(Vector2(inset, line_y), Vector2(size.x - inset, line_y), Color("a0b2c0"))
	var width := (size.x - 2 * inset) * 0.5
	for i in 2:
		var x := inset + width * i
		draw_string(font, Vector2(x, line_y + (18 if compact else 24)), "快换" if i == 0 else "属具", HORIZONTAL_ALIGNMENT_LEFT, width, 13, SECONDARY)
		draw_string(strong, Vector2(x, line_y + (39 if compact else 53)), _coupler if i == 0 else _tool, HORIZONTAL_ALIGNMENT_LEFT, width, 16 if compact else 19, INK)
