extends Control

signal exit_requested(enable_digging: bool)

const Profile = preload("res://scripts/earthform_profile.gd")
const Patch = preload("res://scripts/earthform_patch.gd")
const GameSkin := preload("res://scripts/game_ui_theme.gd")
const Section = preload("res://scripts/earthform_section.gd")
const SidebarNavigation = preload("res://scripts/earthform_sidebar_navigation.gd")
const STICK_DEADZONE = preload("res://scripts/can_menu_input.gd").CURSOR_DEADZONE
const EDGE := Color("83e6c1")
const INVALID := Color("ff956d")
const INK := Color("f4f8ed")
const FLOOR := Color("45b9be", 0.34)
const WALL := Color("74bfb1", 0.18)
const RAMP := Color("c89d59", 0.52)
const DPAD := {JOY_BUTTON_DPAD_UP: Vector2i.UP, JOY_BUTTON_DPAD_DOWN: Vector2i.DOWN,
	JOY_BUTTON_DPAD_LEFT: Vector2i.LEFT, JOY_BUTTON_DPAD_RIGHT: Vector2i.RIGHT}

var form := Profile.new()
var world: ExcavationWorld
var zone: VoxelWorkZone
var sampler := DtmSurfaceSampler.new()
var survey := Camera3D.new()
var _driving_camera: Camera3D
var _patch: Patch
var _machine := Vector2.ZERO
var _radius := 0.0
var _bounds: AABB
var _center := Vector3.ZERO
var _yaw := 0.0
var _pitch := deg_to_rad(63.0)
var _zoom := 30.0
var _old_generation := -1
var _anchored := false
var _placing_end := false
var _drag := ""
var _press := Vector2.ZERO
var _original_end := Vector2.ZERO
var _move_offset := Vector2.ZERO
var _move_elevation := 0.0
var _endpoint_grab_offset := Vector2.ZERO
var _pan_anchor := Vector2.ZERO
var _message := ""
var _problem := ""
var _pass_through := false
var _changed_site := false
var _enable_digging_on_exit := false
var _exit_confirmation := ConfirmationDialog.new()
var _ready_frame := 0
var _ready_ticket: Dictionary = {}
var _methods: Array[Button] = []
var _dimensions := VBoxContainer.new()
var _profile_box := VBoxContainer.new()
var _section_title := Label.new()
var _phase := Label.new()
var _instructions := PanelContainer.new()
var _step_back := Button.new()
var _edit_section := Button.new()
var _tail := CheckButton.new()
var _zoom_section := Button.new()
var _toe_stage := 0
var _toe_a := Vector2.ZERO
var _toe_b := Vector2.ZERO
var _drawing := false
var _section_cursor_pixel := Vector2.ZERO
var _standard_templates: Array[Profile] = []
var _tool := 0
var _templates: Array[Profile] = []
var _fixed_lengths: Array[bool] = [false, false]

var _panel := PanelContainer.new()
var _box := VBoxContainer.new()
var _section := Section.new()
var _measure_section := false
var _fields: Dictionary = {}
var _typed_field: SpinBox
var _number_before_typing := ""
var _length_lock := Button.new()
var _tool_buttons: Array[Button] = []
var _stock := CheckButton.new()
var _metrics := Label.new()
var _view_actions := HBoxContainer.new()
var _fit_view := Button.new()
var _full_view := Button.new()
var _hint := Label.new()
var _apply := Button.new()
var _undo := Button.new()
var _replace := Button.new()
var _leave := Button.new()
var ruler_toggle := CheckButton.new()
var _keep_mode := Button.new()
var _aim: Vector2
var _aim_height := 0.0
var _show_aim := false
var _cursor_mode := false
var _controller := ""
var _sidebar := SidebarNavigation.new()
var _sticky_cursor := Vector2.ZERO
var _pad_device := -1
var _stick := Vector2.ZERO
var _pad_released := false
var _pad_confirm_released := false
var _app_focused := true


func _ready() -> void:
	name = "EarthformEditor"
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	var slope := Profile.new()
	slope.ramp = true
	slope.width = 3.0
	slope.ratio = 2.0
	_templates = [form, slope]
	_standard_templates = [form, slope]
	survey.projection = Camera3D.PROJECTION_ORTHOGONAL
	survey.current = false
	survey.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	survey.far = 500.0
	_build_panel()
	_exit_confirmation.title = "离开地形编辑"
	_exit_confirmation.exclusive = true
	_exit_confirmation.ok_button_text = "放弃草稿并返回"
	_exit_confirmation.cancel_button_text = "继续编辑"
	_exit_confirmation.confirmed.connect(_exit_to_driving)
	_exit_confirmation.window_input.connect(_on_exit_dialog_input)
	add_child(_exit_confirmation)
	Input.joy_connection_changed.connect(_on_pad_connection_changed)
	resized.connect(_layout)
	hide()
	set_process(false)
	set_physics_process(false)


func open_site(excavation: ExcavationWorld, passthrough: bool) -> void:
	world = excavation
	zone = world.voxel_work_zone
	sampler.zone = zone
	_bounds = zone.layout.editable_world_bounds(zone.voxel_scale_m)
	_machine = world.earthform_machine_center()
	_radius = world.earthform_support_radius()
	_old_generation = zone.readiness.generation
	_pass_through = passthrough
	_changed_site = not zone.layout.formed_surface_heights.is_empty()
	_ready_ticket.clear()
	_cursor_mode = false
	_controller = ""
	_stick = Vector2.ZERO
	_pad_released = false
	_pad_confirm_released = true
	_reset_draft()
	_driving_camera = get_viewport().get_camera_3d()
	# Detaching the temporary camera on exit also avoids idle world/viewer work.
	add_child(survey)
	survey.make_current()
	show()
	_layout()
	_frame_site()
	_refresh()
	set_process(true)
	set_physics_process(true)


func close_site() -> void:
	_patch = null
	_sidebar.close()
	_exit_confirmation.hide()
	set_process(false)
	set_physics_process(false)
	hide()
	if is_instance_valid(_driving_camera):
		_driving_camera.make_current()
	if survey.get_parent() == self:
		remove_child(survey)
	_drag = ""
	_show_aim = false
	_stick = Vector2.ZERO


func _exit_tree() -> void:
	if is_instance_valid(survey) and survey.get_parent() == null:
		survey.free()


func _build_panel() -> void:
	add_child(_panel)
	_panel.add_theme_stylebox_override("panel", GameSkin.instrument_plate(16))
	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation", 6)
	_panel.add_child(stack)
	var header := HBoxContainer.new()
	header.custom_minimum_size.y = 42
	stack.add_child(header)
	var title := Label.new()
	title.text = "地形编辑"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.add_theme_font_override("font", GameSkin.typeface(700))
	title.add_theme_font_size_override("font_size", 28)
	header.add_child(title)
	for text in ["建沟", "建坡"]:
		var button := _choice(header, text)
		button.custom_minimum_size = Vector2(68, 31)
		button.icon = GameSkin.tool_icon(6 + _tool_buttons.size())
		button.add_theme_constant_override("icon_max_width", 19)
		button.add_theme_color_override("icon_pressed_color", GameSkin.INK)
		button.add_theme_color_override("icon_hover_pressed_color", GameSkin.INK)
		button.pressed.connect(_select_tool.bind(_tool_buttons.size()))
		_tool_buttons.append(button)
	var methods := HBoxContainer.new()
	stack.add_child(methods)
	methods.add_theme_constant_override("separation", 3)
	for drawn in [false, true]:
		var button := _choice(methods, "截面选点" if drawn else "标准参数", true)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.custom_minimum_size.y = 30
		button.pressed.connect(_change_method.bind(drawn))
		_methods.append(button)
	stack.add_child(HSeparator.new())
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	stack.add_child(scroll)
	_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_box.add_theme_constant_override("separation", 8)
	scroll.add_child(_box)
	_box.minimum_size_changed.connect(_layout, CONNECT_DEFERRED)
	_box.add_child(_profile_box)
	_box.add_child(_dimensions)
	_dimensions.add_theme_constant_override("separation", 4)
	var dimensions_title := GameSkin.caption("设计尺寸")
	dimensions_title.add_theme_font_override("font", GameSkin.typeface(700))
	_dimensions.add_child(dimensions_title)
	var paper := PanelContainer.new()
	paper.add_theme_stylebox_override("panel", GameSkin.box(Section.PAPER, 5, 10))
	_profile_box.add_child(paper)
	var drawing := VBoxContainer.new()
	drawing.add_theme_constant_override("separation", 2)
	paper.add_child(drawing)
	drawing.add_child(_section_title)
	_section_title.add_theme_color_override("font_color", Section.INK)
	_section_title.add_theme_font_size_override("font_size", 17)
	_section_title.add_theme_font_override("font", GameSkin.typeface(700))
	_profile_box.add_theme_constant_override("separation", 4)
	drawing.add_child(_section)
	_section.clip_contents = true
	_section.picked.connect(_add_knot)
	var section_actions := HBoxContainer.new()
	_profile_box.add_child(section_actions)
	for button in [_edit_section, _step_back, _zoom_section]:
		section_actions.add_child(button)
	_edit_section.pressed.connect(_toggle_drawing)
	_zoom_section.text = "缩放"
	_zoom_section.pressed.connect(func():
		_section.zoom_factor = _section.zoom_factor * 0.5 if _section.zoom_factor > 0.125 else 2.0
		_section_cursor_pixel = _section.screen_point(_section.cursor)
		_section.queue_redraw())
	_step_back.text = "退一点"
	_step_back.pressed.connect(_remove_knot)
	_tail.text = "截面定位在沟尾"
	_dimensions.add_child(_tail)
	_tail.toggled.connect(func(_on: bool): _refresh())
	for key in ["length", "width", "depth", "ratio", "left_angle", "right_angle", "grade"]:
		_add_field(key)
	_box.add_child(HSeparator.new())
	_stock.text = "预留精修余土"
	_stock.tooltip_text = "在目标坡面、沟壁或沟底预留最多 0.20 m 土方，供铲斗精修"
	_stock.toggled.connect(func(on: bool):
		form.allowance = 0.2 if on else 0.0
		_message = ""
		_refresh())
	_box.add_child(_stock)
	ruler_toggle.text = "特征线长度标尺"
	ruler_toggle.tooltip_text = "在驾驶视角显示已生成沟坡的设计尺寸"
	_box.add_child(ruler_toggle)
	_metrics.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_metrics.add_theme_font_size_override("font_size", 14)
	_metrics.add_theme_color_override("font_color", Section.INK)
	drawing.add_child(_metrics)
	_box.add_child(_view_actions)
	for button in [_fit_view, _full_view]:
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_view_actions.add_child(button)
	_fit_view.tooltip_text = "F　保持当前观察角度，查看整段沟坡"
	_fit_view.pressed.connect(_frame_earthform)
	_full_view.text = "查看全场"
	_full_view.tooltip_text = "Home　恢复场地全景"
	_full_view.pressed.connect(_frame_site)
	stack.add_child(HSeparator.new())
	_phase.add_theme_font_size_override("font_size", 16)
	_phase.add_theme_font_override("font", GameSkin.typeface(700))
	_phase.add_theme_color_override("font_color", GameSkin.ACCENT)
	add_child(_instructions)
	_instructions.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_instructions.add_theme_stylebox_override("panel", GameSkin.instrument_plate(12, 0.93))
	var guidance := VBoxContainer.new()
	guidance.mouse_filter = Control.MOUSE_FILTER_IGNORE
	guidance.add_theme_constant_override("separation", 2)
	_instructions.add_child(guidance)
	guidance.add_child(_phase)
	_hint.add_theme_font_size_override("font_size", 15)
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	guidance.add_child(_hint)
	_apply.custom_minimum_size.y = 39
	_apply.pressed.connect(func():
		if not _anchored:
			_focus_map()
		else:
			_generate())
	var actions := HBoxContainer.new()
	stack.add_child(actions)
	for button in [_replace, _undo]:
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		actions.add_child(button)
	_replace.text = "重新选点"
	_replace.pressed.connect(discard_draft)
	_undo.text = "撤销上次布置"
	_undo.pressed.connect(_undo_last)
	_leave.pressed.connect(request_exit.bind(true))
	var finish := HBoxContainer.new()
	stack.add_child(finish)
	for button in [_apply, _leave]:
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		finish.add_child(button)
	_keep_mode.text = "保留穿地模式并返回"
	_keep_mode.flat = true
	_keep_mode.pressed.connect(request_exit.bind(false))
	stack.add_child(_keep_mode)
	_set_button_style(_apply, GameSkin.ACCENT, GameSkin.INK)
	_leave.tooltip_text = "返回并开挖会为本次作业启用铲斗土方作用。"
	_sidebar.configure([_tool_buttons, _methods, [_edit_section, _step_back, _zoom_section], [_tail], [_fields.length.spin], [_length_lock], [_fields.width.spin],
		[_fields.depth.spin], [_fields.ratio.spin], [_fields.left_angle.spin], [_fields.right_angle.spin], [_fields.grade.spin], [_stock], [ruler_toggle], [_fit_view, _full_view],
		[_replace, _undo], [_apply, _leave], [_keep_mode]], _fields.length.spin)


func _choice(parent: Control, text: String, tab := false) -> Button:
	var button := Button.new()
	button.text = text
	button.toggle_mode = true
	var pressed := _button_box(Color.TRANSPARENT if tab else Color("aad8f2"))
	if tab:
		pressed.border_width_bottom = 2
		pressed.border_color = GameSkin.ACCENT
	button.add_theme_stylebox_override("normal", _button_box(Color.TRANSPARENT if tab else GameSkin.FIELD))
	button.add_theme_stylebox_override("pressed", pressed)
	button.add_theme_stylebox_override("hover_pressed", pressed)
	var selected_text := GameSkin.PAPER if tab else GameSkin.INK
	button.add_theme_color_override("font_pressed_color", selected_text)
	button.add_theme_color_override("font_hover_pressed_color", selected_text)
	parent.add_child(button)
	return button


func _button_box(color: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(5)
	style.set_content_margin_all(6)
	return style


func _set_button_style(button: Button, color: Color, text_color: Color) -> void:
	button.add_theme_stylebox_override("normal", _button_box(color))
	button.add_theme_stylebox_override("hover", _button_box(color.lightened(0.1)))
	button.add_theme_stylebox_override("pressed", _button_box(color.darkened(0.12)))
	for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		button.add_theme_color_override(state, text_color)


func _add_field(key: String) -> void:
	var row := HBoxContainer.new()
	_dimensions.add_child(row)
	var label := Label.new()
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(label)
	if key == "length":
		_length_lock.text = "定长"
		_length_lock.toggle_mode = true
		_length_lock.add_theme_font_size_override("font_size", 14)
		_length_lock.add_theme_stylebox_override("normal", _button_box(GameSkin.FIELD))
		_length_lock.add_theme_stylebox_override("pressed", _button_box(Color("35657e")))
		_length_lock.add_theme_stylebox_override("hover", _button_box(Color("344f66")))
		_length_lock.tooltip_text = "输入精确长度后自动锁定，拖动终点只改变方向；关闭后可以自由拉长"
		_length_lock.toggled.connect(func(value: bool):
			_fixed_lengths[_tool] = value
			_message = "已锁定长度，拖动终点调整方向" if value else "可自由拖动调整长度"
			_refresh())
	var spin := SpinBox.new()
	spin.min_value = 0.1
	spin.max_value = 200.0
	if key.ends_with("angle"):
		spin.tooltip_text = "相对水平面量角，90° 为直壁"
		spin.max_value = 90
	elif key == "grade":
		spin.tooltip_text = "沿沟的起点到终点，正值抬升、负值下降；0 为平沟"
		spin.min_value = -200
	spin.step = 0.01
	spin.custom_minimum_size.x = 111
	spin.update_on_text_changed = false
	spin.select_all_on_focus = true
	spin.value_changed.connect(_field_changed.bind(key))
	var line := spin.get_line_edit()
	line.focus_exited.connect(func():
		if _typed_field == spin:
			_typed_field = null
			queue_redraw())
	if key == "length":
		row.add_child(_length_lock)
	row.add_child(spin)
	line.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_fields[key] = {"row": row, "label": label, "spin": spin}


func _select_tool(index: int) -> void:
	if _patch != null:
		return
	if index == _tool:
		_tool_buttons[index].set_pressed_no_signal(true)
		return
	if index != _tool and (form.drawn or _templates[index].drawn):
		_reset_draft()
	var previous := form
	_tool = index
	form = _templates[index]
	form.start = previous.start
	form.direction = previous.direction
	form.datum = previous.datum
	if _anchored and not _fixed_lengths[index]:
		form.run = previous.run
	_message = ""
	_refresh()


func _field_changed(value: float, key: String) -> void:
	match key:
		"length":
			_fixed_lengths[_tool] = true
			if form.ramp:
				form.set_slope_length(value)
			else:
				form.run = value
			if _anchored and not form.drawn:
				_placing_end = false
		"width": form.width = value
		"depth": form.depth = value
		"left_angle": form.left_angle = value
		"right_angle": form.right_angle = value
		"grade": form.grade_percent = value
		"ratio":
			var length := form.slope_length()
			form.ratio = value
			if form.ramp:
				form.set_slope_length(length)
	_message = ""
	_refresh()


func _finish_trench_axis() -> void:
	if _tail.button_pressed:
		form.start = form.end_point()
		form.direction *= -1
		form.datum = sampler.height_at(form.start)
	_toggle_drawing()


func _change_method(enabled: bool) -> void:
	if enabled == form.drawn or _patch != null:
		_refresh()
		return
	_reset_draft()
	if enabled:
		form = _standard_templates[_tool].copy_profile()
		form.drawn = true
		form.knots = PackedVector2Array([Vector2.ZERO])
		form.update_drawn_dimensions()
	else:
		form = _standard_templates[_tool]
	_templates[_tool] = form
	_refresh()


func _toggle_drawing() -> void:
	_drawing = not _drawing
	if _drawing:
		var focus := get_viewport().gui_get_focus_owner()
		if focus != null:
			focus.release_focus()
		_sidebar.close()
		_section.cursor = form.knots[-1] if not form.knots.is_empty() else Vector2.ZERO
		_section_cursor_pixel = _section.screen_point(_section.cursor)
		var scroll := _box.get_parent() as ScrollContainer
		scroll.ensure_control_visible(_section)
	_refresh()


func _add_knot(p: Vector2) -> void:
	if not _drawing or _patch != null:
		return
	var previous := form.knots[-1]
	if not form.accepts_segment(previous, p):
		_message = "向右选下一点，坡面可上升或水平" if form.ramp else "向右选下一点，沟底位于地面线以下"
	else:
		_section_cursor_pixel = _section.screen_point(p)
		form.knots.append(p)
		form.update_drawn_dimensions()
		_message = ""
	_refresh()


func _remove_knot() -> void:
	if form.knots.size() > 1:
		form.knots.resize(form.knots.size()-1)
		form.update_drawn_dimensions()
		_refresh()


func _place_toe(pixel: Vector2) -> void:
	var point := _pick(pixel)
	if not point.is_finite() or not is_finite(sampler.height_at(point)):
		return
	if _toe_stage == 0:
		_toe_a = point
	elif _toe_stage == 1:
		if point.distance_to(_toe_a) < zone.voxel_scale_m*2:
			return
		_toe_b = point
		form.start = (_toe_a + _toe_b)/2
		form.datum = sampler.height_at(form.start)
		form.width = _toe_a.distance_to(_toe_b)
		form.direction = (_toe_b-_toe_a).normalized().orthogonal()
	else:
		if (point-form.start).dot(form.direction) < 0:
			form.direction *= -1
		_anchored = true
		_toggle_drawing()
	_toe_stage += 1
	_refresh()


func _layout() -> void:
	var width := maxf(_panel.get_combined_minimum_size().x, clampf(size.x * 0.29, 300.0, 400.0))
	_panel.position = Vector2(size.x - width - 12.0, 12.0)
	var target_height := _panel.get_combined_minimum_size().y + _box.get_combined_minimum_size().y + 6
	_panel.size = Vector2(width, clampf(target_height, 200.0, maxf(200, size.y - 24.0)))
	_instructions.position = Vector2(16, 16)
	_instructions.size = Vector2(clampf(_panel.position.x - 42, 130, 330), 0)
	if visible and survey.is_inside_tree():
		_position_camera()


func _frame_site() -> void:
	_center = _bounds.get_center()
	_center.y = zone.layout.INITIAL_SURFACE_Y
	_pitch = deg_to_rad(63.0)
	_yaw = 0.0
	_zoom = maxf(_bounds.size.z, _bounds.size.x * size.y / maxf(1, _panel.position.x)) * 1.20
	_position_camera()
	_sync_framed_cursor()


func _view_profile() -> Profile:
	if _anchored:
		return form
	var previous := zone.last_earthform as Patch if zone != null else null
	return previous.form if previous != null else null


func _frame_earthform() -> void:
	var target := _view_profile()
	if target == null:
		return
	var outline := target.corners()
	var projected := Rect2(_project(target.start, target.datum), Vector2.ZERO)
	for i in outline.size():
		var end_corner := i == 1 or i == 2
		var axis_point := target.end_point() if end_corner else target.start
		var side := target.direction.orthogonal() * target.width * (0.5 if i >= 2 else -0.5)
		var surface := target.datum - target.depth
		if target.ramp:
			surface = target.datum + (target.rise() if end_corner else 0.0) + target.allowance
		projected = projected.expand(_project(outline[i], target.datum))
		projected = projected.expand(_project(axis_point + side, surface))
	for u: float in [0.0, 1.0]:
		for knot in target.formed_section(u):
			var point := target.start.lerp(target.end_point(),u) + target.direction.orthogonal()*knot.x
			projected = projected.expand(_project(point,knot.y))
	var map_size := Vector2(_panel.position.x, size.y)
	var margin := (map_size * 0.12).min(Vector2(86, 64))
	var frame := Rect2(margin, map_size - margin * 2.0 - Vector2(0, 32))
	if not frame.has_area() or not projected.is_finite():
		return
	# Both the current oblique angle and the sidebar change the usable view.
	var center := _on_plane(projected.get_center(), target.datum)
	_zoom = _limit_zoom(_zoom * maxf(projected.size.x / frame.size.x, projected.size.y / frame.size.y))
	_position_camera()
	var offset := center - _on_plane(frame.get_center(), target.datum)
	_center += Vector3(offset.x, 0.0, offset.y)
	_position_camera()
	_sync_framed_cursor()


func _limit_zoom(request: float) -> float:
	return clampf(request, 4.0, maxf(120.0, _bounds.size.length() * 1.8))


func _sync_framed_cursor() -> void:
	if not _cursor_mode:
		return
	if _anchored:
		_sticky_cursor = _draft_cursor_pixel()
	else:
		_sticky_cursor = Vector2(_panel.position.x, size.y) * 0.5
		_move_pointer(_sticky_cursor)


func _position_camera() -> void:
	survey.size = _zoom
	var right := Vector3(cos(_yaw), 0, -sin(_yaw))
	var aim := _center + right * (size.x - _panel.position.x) * 0.5 * _zoom / maxf(1, size.y)
	var offset := Vector3(sin(_yaw) * cos(_pitch), sin(_pitch), cos(_yaw) * cos(_pitch))
	survey.global_position = aim + offset * 160.0
	survey.look_at(aim, Vector3.UP)
	queue_redraw()


func _on_plane(pixel: Vector2, height: float) -> Vector2:
	var origin := survey.project_ray_origin(pixel)
	var ray := survey.project_ray_normal(pixel)
	var hit := origin + ray * ((height - origin.y) / ray.y)
	return Vector2(hit.x, hit.z)


func _pick(pixel: Vector2) -> Vector2:
	var height := zone.layout.INITIAL_SURFACE_Y
	var native := _native_pick(pixel)
	if native.is_finite():
		height = native.y
	var point := _on_plane(pixel, height)
	# Refine the native hit to the same interpolated surface used for dimensions.
	for iteration in 4:
		var measured := sampler.height_at(point)
		if not is_finite(measured) or absf(measured - height) < zone.voxel_scale_m * 0.05:
			break
		height = measured
		point = _on_plane(pixel, height)
	return point


func _native_pick(pixel: Vector2) -> Vector3:
	# The ray is world-space but the returned hit cell is in the voxel lattice.
	# Its transformed position stays accurate at non-unit terrain scales.
	var start := survey.project_ray_origin(pixel)
	var ray := survey.project_ray_normal(pixel)
	var entry: Variant = zone.layout.world_bounds().grow(zone.voxel_scale_m).intersects_ray(start, ray)
	if not entry is Vector3:
		return Vector3(NAN, NAN, NAN)
	var from: Vector3 = entry
	var tool := zone.get_voxel_tool()
	tool.channel = VoxelBuffer.CHANNEL_SDF
	var result := tool.raycast(from, ray, zone.layout.SIZE_WORLD_M.length())
	if result == null:
		return Vector3(NAN, NAN, NAN)
	return zone.layout.voxel_to_world(Vector3(result.position), zone.voxel_scale_m)


func _project(xz: Vector2, elevation: float) -> Vector2:
	return survey.unproject_position(Vector3(xz.x, elevation, xz.y))


# Endpoints can leave the visible map after typing a length, zooming, or
# dragging into the sidebar. Keep a draggable handle on the viewport edge.
func _handle_pixel(xz: Vector2) -> Vector2:
	var height := form.datum
	if form.ramp and xz.is_equal_approx(form.end_point()):
		height += form.rise()
	return _project(xz, height).clamp(Vector2(14, 14), Vector2(_panel.position.x - 15, size.y - 48))


func _gui_input(event: InputEvent) -> void:
	if not visible or not survey.is_inside_tree():
		return
	if event is InputEventMouseMotion:
		if _sidebar.active:
			return
		if event.relative.length_squared() > 1.0:
			_cursor_mode = false
			_controller = ""
		if _drag == "orbit":
			_yaw -= event.relative.x * 0.008
			_pitch = clampf(_pitch + event.relative.y * 0.007, deg_to_rad(36), deg_to_rad(86))
			_position_camera()
		elif _drag == "pan":
			var shift := _pan_anchor - _on_plane(event.position, _center.y)
			_center += Vector3(shift.x, 0, shift.y)
			_position_camera()
		elif _patch == null:
			_move_pointer(event.position)
		accept_event()
	elif event is InputEventMouseButton:
		if _sidebar.active and event.pressed:
			_sidebar.close()
			_refresh()
		_controller = ""
		_cursor_mode = false
		if event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			var at := _on_plane(event.position, _center.y)
			_zoom = _limit_zoom(_zoom * (0.84 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / 0.84))
			_position_camera()
			var shift := at - _on_plane(event.position, _center.y)
			_center += Vector3(shift.x, 0, shift.y)
			_position_camera()
		elif event.button_index == MOUSE_BUTTON_RIGHT or event.button_index == MOUSE_BUTTON_MIDDLE:
			if event.pressed:
				_drag = "orbit" if event.button_index == MOUSE_BUTTON_RIGHT else "pan"
				_press = event.position
				_pan_anchor = _on_plane(event.position, _center.y)
			else:
				if _drag == "orbit" and _press.distance_to(event.position) < 4.0 and _anchored:
					discard_draft()
				_drag = ""
		elif event.button_index == MOUSE_BUTTON_LEFT and _patch == null:
			if event.pressed:
				_press_left(event.position)
			else:
				_release_left(event.position)
		accept_event()


func _press_left(pixel: Vector2) -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if focus != null:
		focus.release_focus()
	_press = pixel
	if form.drawn and form.ramp:
		if _toe_stage < 3:
			_place_toe(pixel)
		return
	if _drawing:
		return
	_message = ""
	if _anchored and not _placing_end:
		if pixel.distance_to(_handle_pixel(form.start)) < 14:
			_original_end = form.end_point()
			_drag = "start"
		elif pixel.distance_to(_handle_pixel(form.end_point())) < 14:
			_drag = "end"
			_endpoint_grab_offset = _project(form.end_point(), form.datum + form.rise()) - pixel
			if _endpoint_grab_offset.length() > 15:
				_endpoint_grab_offset = Vector2.ZERO
		elif _inside_preview(pixel):
			_drag = "move"
			_move_elevation = form.datum
			_move_offset = form.start - _on_plane(pixel, _move_elevation)
		else:
			_message = "拖圆点改端点，拖轮廓内部可平移整段"
		_refresh()
		return
	if _placing_end:
		_drag = "end"
		_endpoint_grab_offset = Vector2.ZERO
		_set_axis(_on_plane(pixel, form.datum))
		_refresh()
		return
	var point := _pick(pixel)
	var surface := sampler.height_at(point)
	if not is_finite(surface):
		_message = "请在可挖区标线内选择起点"
		_refresh()
		return
	form.start = point
	form.datum = surface
	_drag = "first"
	_anchored = true
	_placing_end = true
	_refresh()


func _release_left(pixel: Vector2) -> void:
	if (_placing_end and _drag == "end") or (_drag in ["end", "first"] and _press.distance_to(pixel) >= 5.0):
		_move_pointer(pixel)
		_placing_end = false
		if form.drawn and not _drawing:
			_finish_trench_axis()
	_drag = ""
	_refresh()


func _move_pointer(pixel: Vector2) -> void:
	if _drawing:
		return
	if not _anchored:
		_aim = _pick(pixel)
		_aim_height = sampler.height_at(_aim)
		if not is_finite(_aim_height):
			_aim_height = zone.layout.INITIAL_SURFACE_Y
		_show_aim = true
		queue_redraw()
		return
	if _drag == "first" and pixel.distance_to(_press) < 5:
		return
	if _drag == "move":
		var point := _on_plane(pixel, _move_elevation) + _move_offset
		var height := sampler.height_at(point)
		if is_finite(height):
			form.datum = height
		form.start = point
	elif _drag == "start":
		var point := _pick(pixel)
		if _fixed_lengths[_tool]:
			var toward := (_original_end - point).normalized()
			if not toward.is_zero_approx():
				point = _original_end - toward * form.run
		var height := sampler.height_at(point)
		if is_finite(height):
			form.datum = height
		form.start = point
		_set_axis(_original_end)
	elif _drag == "end" and form.ramp and not _placing_end:
		_adjust_crest(pixel + _endpoint_grab_offset)
	elif _drag == "end" or _placing_end:
		_set_axis(_on_plane(pixel + (_endpoint_grab_offset if _drag == "end" else Vector2.ZERO), form.datum))
	else:
		return
	_message = ""
	_refresh()


func focus_tools(source: String, target: Control = null) -> void:
	_controller = source
	_drag = ""
	_pad_released = _pad_released and _stick.length() <= STICK_DEADZONE
	_sidebar.active = true
	_refresh()
	if not _sidebar.select(target):
		_sidebar.select(_replace if _patch != null else _tool_buttons[_tool])


func use_pointer(pixel: Vector2) -> void:
	_controller = ""
	_cursor_mode = false
	if _sidebar.active and not _exit_confirmation.visible:
		# Let a click on the existing placement button finish before its action changes.
		if not _anchored and _apply.get_global_rect().has_point(pixel):
			return
		_sidebar.close()
		_refresh()


func toggle_tools(source: String) -> void:
	_controller = source
	if _sidebar.active:
		_focus_map()
	else:
		focus_tools(source, _edit_section if _drawing and not _edit_section.disabled else _step_back if _drawing and not _step_back.disabled else _sidebar.selected)


func _focus_map() -> void:
	_sidebar.close()
	_pad_released = _pad_released and _stick.length() <= STICK_DEADZONE
	if _anchored:
		_sticky_cursor = _draft_cursor_pixel()
	_start_cursor()
	_refresh()


func _start_cursor() -> void:
	if _cursor_mode:
		return
	var focus := get_viewport().gui_get_focus_owner()
	if focus != null and _panel.is_ancestor_of(focus):
		focus.release_focus()
	if _anchored:
		_sticky_cursor = _draft_cursor_pixel()
	elif _show_aim:
		_sticky_cursor = _project(_aim, _aim_height).clamp(Vector2(14, 14), Vector2(_panel.position.x - 15, size.y - 48))
	else:
		_sticky_cursor = Vector2(_panel.position.x, size.y) * 0.5
	_cursor_mode = true


func _draft_cursor_pixel() -> Vector2:
	if not _placing_end:
		return _handle_pixel(form.end_point())
	return _project(form.end_point(), form.datum).clamp(Vector2(14, 14), Vector2(_panel.position.x - 15, size.y - 48))


func controller_direction(direction: Vector2i, source: String) -> void:
	_controller = source
	if _sidebar.active:
		if _typed_field != null:
			_finish_number_entry(false)
		_sidebar.move(direction)
		queue_redraw()
	else:
		nudge_cursor(Vector2(direction))


func controller_accept(source: String) -> void:
	_controller = source
	if _sidebar.active:
		if _typed_field != null:
			_finish_number_entry(false)
		else:
			_sidebar.accept()
		queue_redraw()
	else:
		accept_cursor()


func _finish_number_entry(cancel: bool) -> void:
	var spin := _typed_field
	_typed_field = null
	if cancel:
		spin.get_line_edit().text = _number_before_typing
	else:
		spin.apply()
	spin.get_line_edit().select_all()
	queue_redraw()


func accepts_map_stick() -> bool:
	return visible and not _sidebar.active and not _exit_confirmation.visible and _patch == null


func move_map_stick(axis: Vector2, delta: float, source: String, fresh_tilt: bool = false) -> void:
	if not accepts_map_stick() or (_controller != source and not fresh_tilt):
		return
	var strength := clampf(inverse_lerp(STICK_DEADZONE, 1.0, axis.length()), 0.0, 1.0)
	var pixels := size.y * lerpf(0.05, 0.65, strength) * strength * clampf(delta, 0.0, 0.05)
	if pixels > 0.0:
		_controller = source
		nudge_cursor(axis.normalized(), pixels)


func nudge_cursor(direction: Vector2, pixels: float = 0.0) -> void:
	if _patch != null or direction.is_zero_approx():
		return
	var distance := pixels if pixels > 0 else 0.5 * size.y / _zoom
	if _drawing:
		_section_cursor_pixel = (_section_cursor_pixel + direction*distance).clamp(Vector2(8,8), _section.size-Vector2(8,8))
		_section.aim_at(_section_cursor_pixel)
		return
	_start_cursor()
	_sticky_cursor = (_sticky_cursor + direction * distance).clamp(Vector2(14, 14), Vector2(_panel.position.x - 15, size.y - 48))
	if form.drawn and form.ramp:
		_move_pointer(_sticky_cursor)
	elif _anchored and not _placing_end:
		if form.ramp:
			_adjust_crest(_sticky_cursor)
		else:
			_set_axis(_on_plane(_sticky_cursor, form.datum))
		_message = ""
		_refresh()
	else:
		_move_pointer(_sticky_cursor)
	queue_redraw()


func accept_cursor() -> void:
	if _patch != null:
		return
	if _drawing:
		_add_knot(_section.cursor)
		return
	_start_cursor()
	if form.drawn and form.ramp and _toe_stage < 3:
		_place_toe(_sticky_cursor)
		return
	if not _anchored:
		_press_left(_sticky_cursor)
		_release_left(_sticky_cursor)
		if _anchored:
			_sticky_cursor = _draft_cursor_pixel()
	elif _placing_end:
		_placing_end = false
		if form.drawn:
			_finish_trench_axis()
		_drag = ""
		_sticky_cursor = _draft_cursor_pixel()
		_refresh()
	else:
		_generate()


func keyboard_cursor(event: InputEventKey) -> bool:
	var focus := get_viewport().gui_get_focus_owner()
	if _exit_confirmation.visible:
		return false
	if _sidebar.active and _sidebar.selected is SpinBox and focus == _sidebar.selected.get_line_edit() and _typed_field == null:
		var entering := event.unicode >= 32 and not event.is_command_or_control_pressed() and not event.alt_pressed
		if entering or event.keycode in [KEY_DELETE, KEY_BACKSPACE] or event.is_action("ui_paste") or event.is_action("ui_cut"):
			_typed_field = _sidebar.selected
			_number_before_typing = _typed_field.get_line_edit().text
			_controller = "keyboard"
			queue_redraw()
	if _typed_field != null and focus == _typed_field.get_line_edit():
		match event.keycode:
			KEY_ENTER, KEY_KP_ENTER, KEY_ESCAPE:
				if not event.echo:
					_finish_number_entry(event.keycode == KEY_ESCAPE)
				return true
			KEY_UP, KEY_DOWN, KEY_TAB: _finish_number_entry(false)
			_: return false
	if event.keycode == KEY_TAB and not event.echo and (_sidebar.active or focus == null):
		toggle_tools("keyboard")
		return true
	if not _sidebar.active and (focus is LineEdit or (focus != null and focus.is_visible_in_tree() and not _cursor_mode)):
		return false
	var direction := Vector2.ZERO
	match event.keycode:
		KEY_LEFT: direction = Vector2.LEFT
		KEY_RIGHT: direction = Vector2.RIGHT
		KEY_UP: direction = Vector2.UP
		KEY_DOWN: direction = Vector2.DOWN
		KEY_ENTER, KEY_KP_ENTER:
			if not event.echo:
				controller_accept("keyboard")
			return true
		_: return false
	if _sidebar.active:
		controller_direction(Vector2i(direction), "keyboard")
	else:
		_controller = "keyboard"
		nudge_cursor(direction, (0.125 if event.shift_pressed else 0.5) * size.y / _zoom)
	return true


func gamepad_cursor(event: InputEvent) -> bool:
	if _exit_confirmation.visible or not (event is InputEventJoypadMotion or event is InputEventJoypadButton):
		return false
	if not _app_focused:
		return true
	if _pad_device != event.device:
		_stick = Vector2.ZERO
		_pad_released = false
		_pad_device = event.device
	if event is InputEventJoypadMotion and event.axis in [JOY_AXIS_LEFT_X, JOY_AXIS_LEFT_Y]:
		var was_centered := _stick.length() <= STICK_DEADZONE
		_stick[event.axis] = event.axis_value
		if _stick.length() <= STICK_DEADZONE:
			_pad_released = true
		elif _sidebar.active and _pad_released and maxf(absf(_stick.x), absf(_stick.y)) >= 0.5:
			_pad_released = false
			var direction := Vector2i(int(signf(_stick.x)), 0) if absf(_stick.x) > absf(_stick.y) else Vector2i(0, int(signf(_stick.y)))
			controller_direction(direction, "pad")
		elif accepts_map_stick() and _pad_released and was_centered:
			_controller = "pad"
		return true
	if event is InputEventJoypadButton and event.button_index == JOY_BUTTON_A:
		if not event.pressed:
			_pad_confirm_released = true
		elif _pad_confirm_released:
			_pad_confirm_released = false
			controller_accept("pad")
		return true
	if event is InputEventJoypadButton:
		if DPAD.has(event.button_index):
			if event.pressed:
				controller_direction(DPAD[event.button_index], "pad")
			return true
		if not event.pressed:
			return false
		if event.button_index in [JOY_BUTTON_Y, JOY_BUTTON_START]:
			toggle_tools("pad")
			return true
		if event.button_index == JOY_BUTTON_LEFT_SHOULDER or event.button_index == JOY_BUTTON_RIGHT_SHOULDER:
			_controller = "pad"
			_select_tool(wrapi(_tool + (1 if event.button_index == JOY_BUTTON_RIGHT_SHOULDER else -1), 0, _tool_buttons.size()))
			if _sidebar.active:
				_sidebar.select(_tool_buttons[_tool])
			return true
	return false


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_app_focused = false
		_drag = ""
		_reset_pad_input()
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_app_focused = true


func _on_pad_connection_changed(device: int, _connected: bool) -> void:
	if device == _pad_device:
		_reset_pad_input()


func _reset_pad_input() -> void:
	_stick = Vector2.ZERO
	_pad_released = false
	_pad_confirm_released = false


func _set_axis(tip: Vector2) -> void:
	var delta := tip - form.start
	var length := delta.length()
	var snapping := Input.is_key_pressed(KEY_SHIFT)
	if not _fixed_lengths[_tool]:
		form.run = maxf(0.25, snappedf(length, 0.25)) if snapping else length
	if length > 0.0001:
		form.direction = Vector2.from_angle(snappedf(delta.angle(), PI / 12.0)) if snapping else delta / length


func _adjust_crest(pixel: Vector2) -> void:
	# While drawing, the mouse measures the plan run on the ground. Re-grabbing
	# an existing crest drags the raised handle itself. Intersect the view ray
	# with the upward cone y=length(xz)/ratio, retaining the nearer old height
	# when two positions project to the same pixel in an oblique view.
	if _fixed_lengths[_tool]:
		_set_axis(_on_plane(pixel, form.datum + form.rise()))
		return
	var offset := _on_plane(pixel, form.datum) - form.start
	var rate := _on_plane(pixel, form.datum + 1.0) - form.start - offset
	var a := rate.length_squared() - form.ratio * form.ratio
	var b := 2.0 * offset.dot(rate)
	var c := offset.length_squared()
	var heights := PackedFloat64Array()
	if absf(a) < 0.000001:
		if absf(b) > 0.000001:
			heights.append(-c / b)
	else:
		var discriminant := b * b - 4.0 * a * c
		if discriminant >= 0:
			var root := sqrt(discriminant)
			heights.append((-b + root) / (2.0 * a))
			heights.append((-b - root) / (2.0 * a))
	var best := INF
	for h in heights:
		if h >= 0 and absf(h - form.rise()) < absf(best - form.rise()):
			best = h
	if is_finite(best):
		_set_axis(form.start + offset + rate * best)


func _inside_preview(pixel: Vector2) -> bool:
	var outline := PackedVector2Array()
	var corners := form.corners()
	for p in corners:
		outline.append(_project(p, form.datum))
	if Geometry2D.is_point_in_polygon(pixel, outline):
		return true
	if form.ramp:
		outline[1] = _project(corners[1], form.datum + form.rise())
		outline[2] = _project(corners[2], form.datum + form.rise())
		return Geometry2D.is_point_in_polygon(pixel, outline)
	return false


func _reset_draft() -> void:
	_drawing = false
	_toe_stage = 0
	_patch = null
	_anchored = false
	_placing_end = false
	_show_aim = false
	_drag = ""
	_message = ""


func discard_draft() -> void:
	_reset_draft()
	_refresh()
	if _sidebar.active:
		_sidebar.select(_apply)


func back() -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if _exit_confirmation.visible:
		_exit_confirmation.hide()
	elif _sidebar.active:
		_focus_map()
	elif focus is LineEdit:
		focus.release_focus()
	elif _anchored or _toe_stage > 0 or _patch != null:
		discard_draft()
	else:
		exit_requested.emit(false)


func request_exit(offer_digging: bool) -> void:
	_enable_digging_on_exit = offer_digging and _pass_through and _changed_site
	if _anchored or _toe_stage > 0 or _patch != null:
		_pad_released = false
		_exit_confirmation.dialog_text = "本次布置还在生成，离开将取消本次生成。" if _patch != null else "本次布置尚未生成，离开将放弃当前草稿。"
		_exit_confirmation.popup_centered()
		_exit_confirmation.get_cancel_button().grab_focus()
	else:
		_exit_to_driving()


func _on_exit_dialog_input(event: InputEvent) -> void:
	if not event is InputEventJoypadButton:
		return
	if not _app_focused:
		_exit_confirmation.set_input_as_handled()
	elif event.button_index == JOY_BUTTON_A:
		if event.pressed and not _pad_confirm_released:
			_exit_confirmation.set_input_as_handled()
		_pad_confirm_released = not event.pressed
	elif event.pressed and event.button_index in [JOY_BUTTON_B, JOY_BUTTON_START]:
		_exit_confirmation.set_input_as_handled()
		_exit_confirmation.hide()


func _exit_to_driving() -> void:
	exit_requested.emit(_enable_digging_on_exit)


func _generate() -> void:
	if not _anchored or _patch != null or not _problem.is_empty() or _drawing:
		return
	var height := sampler.height_at(form.start)
	if not is_finite(height):
		_message = "起点没有可测地表，请移动起点"
		_refresh()
		return
	if absf(height - form.datum) > zone.voxel_scale_m * 0.25:
		form.datum = height
		_message = "起点地表已变化，预览已更新，请核对后生成"
		_refresh()
		return
	var result := world.begin_earthform(form)
	_patch = result.get("patch") as Patch
	_message = result.get("error", "正在生成土体…")
	_placing_end = false
	_drag = ""
	_refresh()


func _undo_last() -> void:
	if _patch != null:
		return
	var error := world.undo_earthform()
	if error.is_empty():
		_reset_draft()
		_ready_ticket.clear()
		_changed_site = not zone.layout.formed_surface_heights.is_empty()
		_message = "已撤销上次布置"
	else:
		_message = error
	_refresh()
	if error.is_empty() and _sidebar.active:
		_sidebar.select(_apply)


func _physics_process(delta: float) -> void:
	zone.poll_surface_readiness()
	world.finish_pending_earthwork(delta)


func _process(delta: float) -> void:
	if zone.readiness.generation != _old_generation or not world.can_edit_earthforms():
		exit_requested.emit(false)
		return
	if _app_focused and (not _pad_released or not _pad_confirm_released) and _pad_device in Input.get_connected_joypads():
		if not _pad_confirm_released:
			_pad_confirm_released = not Input.is_joy_button_pressed(_pad_device, JOY_BUTTON_A)
		if not _pad_released:
			var physical_stick := Vector2(Input.get_joy_axis(_pad_device, JOY_AXIS_LEFT_X), Input.get_joy_axis(_pad_device, JOY_AXIS_LEFT_Y))
			if physical_stick.length() <= STICK_DEADZONE:
				_stick = physical_stick
				_pad_released = true
	if _exit_confirmation.visible:
		return
	if _measure_section:
		_measure_section = false
		_section.measure_ground(sampler if _anchored else null)
	if _patch == null:
		if not _ready_ticket.is_empty():
			var ready := zone.readiness.is_ready(_ready_ticket)
			if ready or Engine.get_physics_frames() - _ready_frame > 600:
				_ready_ticket.clear()
				if not _anchored and _message == "土体已生成，正在更新地面碰撞":
					_message = "地形已就绪，可继续布置或返回开挖" if ready else "土体已生成，此处的地面碰撞仍待确认"
					_refresh()
		if _controller == "pad" and _pad_released and _stick.length() > STICK_DEADZONE and get_window().has_focus():
			move_map_stick(_stick, delta, "pad")
		return
	if not _patch.advance(3000):
		_apply.text = "生成中  %d%%" % roundi(_patch.progress() * 100.0)
		return
	var error := world.commit_earthform(_patch)
	_patch = null
	if error.is_empty():
		_changed_site = true
		_ready_ticket = zone.latest_ticket.duplicate()
		_ready_frame = Engine.get_physics_frames()
		_reset_draft()
		_message = "土体已生成，正在更新地面碰撞"
		if not _controller.is_empty():
			focus_tools(_controller, _leave)
	else:
		_message = error
	_refresh()


func _refresh() -> void:
	var locked := _patch != null
	_measure_section = true
	_section.form = form
	_section.queue_redraw()
	for i in _tool_buttons.size():
		_tool_buttons[i].set_pressed_no_signal(i == _tool)
		_tool_buttons[i].disabled = locked
	_field("length", "坡面长（m）" if form.ramp else "沟长（m）", form.slope_length() if form.ramp else form.run)
	_length_lock.set_pressed_no_signal(_fixed_lengths[_tool])
	_length_lock.disabled = locked
	_field("width", "坡宽（m）" if form.ramp else "沟底宽（m）", form.width)
	_field("depth", "沟深（m）", form.depth)
	_field("ratio", "坡比  1 ∶", form.ratio)
	_field("left_angle", "左壁角（°）", form.left_angle)
	_field("right_angle", "右壁角（°）", form.right_angle)
	_field("grade", "沟底纵坡（%）", form.grade_percent)
	for key in ["depth","left_angle","right_angle"]:
		_fields[key].row.visible = not form.ramp and not form.drawn
	_fields.grade.row.visible = not form.ramp
	_fields.ratio.row.visible = form.ramp and not form.drawn
	_fields.width.row.visible = not form.drawn
	_fields.length.row.visible = not (form.drawn and form.ramp)
	for i in _methods.size():
		_methods[i].set_pressed_no_signal(i == int(form.drawn))
		_methods[i].disabled = locked
	_dimensions.visible = not (form.drawn and form.ramp)
	_section_title.text = "顺坡剖面" if form.ramp else "沟槽横截面"
	_section.picking = _drawing and not locked
	_section.mouse_filter = Control.MOUSE_FILTER_STOP if _section.picking else Control.MOUSE_FILTER_IGNORE
	_section.custom_minimum_size.y = 180 if form.drawn else 116
	_edit_section.visible = form.drawn and _anchored and not _placing_end
	_edit_section.text = "完成选点" if _drawing else "编辑截面"
	_edit_section.disabled = locked or (_drawing and not form.dimension_problem(zone.voxel_scale_m).is_empty())
	_zoom_section.visible = _drawing
	_step_back.visible = _drawing
	_step_back.disabled = form.knots.size() <= 1
	_tail.visible = form.drawn and not form.ramp
	_tail.disabled = locked or _anchored
	_stock.set_pressed_no_signal(form.allowance > 0)
	_stock.disabled = locked
	_metrics.text = ("水平长 %.2f m　坡顶高 %.2f m" % [form.run, form.rise()]) if form.ramp else ("沟顶宽 %.2f m　沟深 %.2f m" % [form.mouth_width(), form.depth])
	if not form.ramp and not form.drawn:
		_metrics.text = "沟深 %.2f m　纵坡 %+.1f%%" % [form.depth, form.grade_percent]
	_view_actions.visible = _view_profile() != null
	_fit_view.text = "聚焦草稿" if _anchored else "回看上次布置"
	if form.ramp and form.drawn and form.knots.size() >= 2:
		var segment := form.knots[-1] - form.knots[-2]
		var slope := "平台" if segment.y == 0 else "1∶%.2f" % (segment.x/segment.y)
		_metrics.text += "\n坡宽 %.2f m　坡面长 %.2f m\n末段 %.2f m　%s" % [form.width,form.slope_length(),segment.length(),slope]
	if zone != null:
		_problem = form.problem(_bounds, zone.voxel_scale_m, _machine, _radius) if _anchored else form.dimension_problem(zone.voxel_scale_m)
	var instruction := "点地面定坡脚，朝坡顶拖动" if form.ramp else "点地面定起点，沿沟向拖动"
	if _anchored:
		instruction = "点终点或输入长度，Shift 可吸附方向" if _placing_end else "拖圆点改端点，拖轮廓内部平移整段"
	if _sidebar.active:
		instruction = "设置尺寸后，选「在地图上选点」开始放置" if not _anchored else "可微调尺寸，再回地图调整位置或生成"
	elif _controller != "":
		instruction = "移到坡脚，按确认定起点" if form.ramp else "移到沟口起点，按确认放置"
		if _anchored:
			instruction = "调整延伸方向，按确认定终点" if _placing_end else "核对预览，再按确认生成"
	if form.drawn:
		if form.ramp and _anchored:
			instruction = "核对坡面，可编辑截面或重新选坡脚线"
		if not form.ramp and _tail.button_pressed and (not _anchored or _placing_end):
			instruction = "点沟尾，再点沟的起始位置"
		if not _anchored and form.ramp:
			instruction = ["点坡脚线第一端", "点坡脚线另一端定宽", "点线的一侧定上坡方向"][_toe_stage]
		if _drawing:
			instruction = "从坡脚向右逐点画坡，可加入平台" if form.ramp else "从左沟口向右画沟，最后一点落在地面线"
		if not _anchored or _drawing:
			instruction += " · " + _problem if not _problem.is_empty() and _anchored else ""
	if locked:
		_phase.text = "正在生成地形"
	elif _drawing:
		_phase.text = "绘制截面"
	elif _placing_end or (form.drawn and form.ramp and _toe_stage in [1, 2]):
		_phase.text = "确定朝向与范围"
	elif _anchored:
		_phase.text = "核对草稿"
	elif _changed_site:
		_phase.text = "继续布置或返回驾驶"
	else:
		_phase.text = "在地图上定位"
	_hint.text = instruction
	if not _message.is_empty():
		_hint.text = _message
	if not _problem.is_empty() and not (form.drawn and (not _anchored or _drawing)):
		_hint.text = _problem
	var show_problem := not _problem.is_empty() and (not form.drawn or _anchored)
	_hint.add_theme_color_override("font_color", INVALID if show_problem else INK)
	_apply.disabled = (form.drawn and _placing_end) or _drawing or locked or (not _problem.is_empty() and (_anchored or not form.drawn))
	_apply.text = "在地图上选点" if not _anchored else ("生成坡" if form.ramp else "生成沟槽")
	_replace.disabled = not _anchored and _toe_stage == 0
	_replace.text = "取消生成" if locked else "重新选点"
	_undo.disabled = locked or zone == null or zone.last_earthform == null
	_leave.text = "返回并开挖" if _pass_through and _changed_site else "返回驾驶"
	_keep_mode.visible = _pass_through and _changed_site
	queue_redraw()


func _field(key: String, label: String, value: float) -> void:
	var row: Dictionary = _fields[key]
	row.label.text = label
	var spin := row.spin as SpinBox
	spin.editable = _patch == null
	spin.set_value_no_signal(value)


func _draw() -> void:
	if not visible or not survey.is_inside_tree() or zone == null:
		return
	var y := zone.layout.INITIAL_SURFACE_Y
	var inset := zone.voxel_scale_m
	var lo := _bounds.position + Vector3.ONE * inset
	var hi := _bounds.end - Vector3.ONE * inset
	var limits := PackedVector2Array([Vector2(lo.x, lo.z), Vector2(hi.x, lo.z), Vector2(hi.x, hi.z), Vector2(lo.x, hi.z)])
	for i in 4:
		draw_dashed_line(_project(limits[i], y), _project(limits[(i + 1) % 4], y), Color("f2d294", 0.92), 2, 7, true, true)
	var ring := PackedVector2Array()
	for i in 41:
		ring.append(_project(_machine + Vector2.from_angle(TAU * i / 40.0) * _radius, y))
	draw_polyline(ring, Color("ffb68d", 0.85), 1.6, true)
	if form.drawn and form.ramp and _toe_stage in [1,2]:
		var a := _project(_toe_a,sampler.height_at(_toe_a))
		draw_circle(a,5,EDGE)
		if _toe_stage == 2 or _show_aim:
			var b := _toe_b if _toe_stage == 2 else _aim
			draw_line(a,_project(b,sampler.height_at(_toe_a)),EDGE,2)
	if _anchored:
		_draw_form()
	elif _show_aim:
		var p := _project(_aim, _aim_height)
		draw_arc(p, 7, 0, TAU, 24, EDGE, 2, true)
	if _cursor_mode and not _sidebar.active:
		draw_arc(_sticky_cursor, 11, 0, TAU, 24, INK, 2, true)
		draw_line(_sticky_cursor - Vector2(14, 0), _sticky_cursor + Vector2(14, 0), INK, 1, true)
		draw_line(_sticky_cursor - Vector2(0, 14), _sticky_cursor + Vector2(0, 14), INK, 1, true)
	var help := _input_hint()
	var width := minf(get_theme_default_font().get_string_size(help, HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x + 24, _panel.position.x - 20)
	if width > 100:
		draw_style_box(_panel.get_theme_stylebox("panel"), Rect2(10, size.y - 41, width, 31))
		draw_string(get_theme_default_font(), Vector2(20, size.y - 20), help, HORIZONTAL_ALIGNMENT_LEFT, width - 14, 14, INK)


func _input_hint() -> String:
	var tools_key: String = {"cab": "面板1", "pad": "Y", "keyboard": "Tab"}.get(_controller, "Tab")
	if _drawing and not _sidebar.active:
		return "确认落点　%s 工具栏：退一点 / 完成选点" % tools_key
	if _sidebar.active:
		if _typed_field != null:
			return "输入数值　Enter 确定　Esc 还原"
		if _sidebar.selected is SpinBox:
			var edit := "可直接输入　Enter 换步长" if _controller == "keyboard" else "确认换步长"
			return "上下选项　左右 ±%.2f　%s　%s 回地图" % [_sidebar.step_value(), edit, tools_key]
		return "上下选项　左右换列　确认选用　%s 回地图" % tools_key
	if _controller != "" or _cursor_mode:
		var action := "定起点" if not _anchored else ("定终点" if _placing_end else "生成")
		var move := "轻推微调・重推快移" if _controller in ["cab", "pad"] else "方向键移动・Shift 微调"
		return "%s　确认%s　%s 工具与尺寸" % [move, action, tools_key]
	return "右键旋转　中键平移　滚轮缩放　F 看整段　Home 全场" if _view_actions.visible else "右键旋转　中键平移　滚轮缩放　Home 全场"


func _draw_form() -> void:
	var stations := PackedFloat32Array([0.0,1.0])
	if form.ramp and form.drawn and form.run > 0:
		stations.clear()
		for knot in form.knots:
			stations.append(knot.x/form.run)
	var previous := PackedVector2Array()
	var previous_base := PackedVector2Array()
	for u in stations:
		var center := form.start.lerp(form.end_point(),u)
		var row := PackedVector2Array()
		for knot in form.formed_section(u):
			row.append(_project(center+form.direction.orthogonal()*knot.x,knot.y))
		if form.ramp and row.size() >= 2:
			var half_width := form.direction.orthogonal() * form.width * 0.5
			var base := PackedVector2Array([_project(center-half_width, form.datum), _project(center+half_width, form.datum)])
			if previous_base.size() == 2:
				for side in [0, -1]:
					_fill_face(PackedVector2Array([previous[side], row[side], base[side], previous_base[side]]), WALL)
			if is_equal_approx(u, 1.0):
				_fill_face(PackedVector2Array([row[0], row[-1], base[-1], base[0]]), WALL)
			previous_base = base
		if row.size() > 1:
			draw_polyline(row,EDGE,1.5,true)
		if previous.size() == row.size():
			for i in range(1,row.size()):
				_fill_face(PackedVector2Array([previous[i-1],previous[i],row[i],row[i-1]]), RAMP if form.ramp else FLOOR)
				draw_line(previous[i],row[i],EDGE,1,true)
			if row.size() > 0:
				draw_line(previous[0],row[0],EDGE,1,true)
		previous = row
	var from := _project(form.start, form.datum)
	if form.allowance > 0 and form.run > 0.01 and previous.size() >= 3:
		_draw_stock_sections()
	var high := _project(form.end_point(), form.datum + form.rise() + form.section_offset(form.run))
	var dir := (high - from).normalized()
	draw_line(from, high, INK, 2, true)
	var tip := from.lerp(high, 0.65)
	draw_line(tip, tip - dir.rotated(0.5) * 10, INK, 2.5, true)
	draw_line(tip, tip - dir.rotated(-0.5) * 10, INK, 2.5, true)
	var handles := PackedVector2Array([form.start, form.end_point()])
	for i in handles.size():
		var xz := handles[i]
		var p := _handle_pixel(xz)
		var projected := high if form.ramp and i == 1 else _project(xz, form.datum)
		if p.distance_squared_to(projected) > 8.0:
			var arrow := (projected - p).normalized()
			draw_line(p, p + arrow * 10.0, INVALID, 3, true)
		draw_circle(p, 7, Color("1a2b2c"), true, -1, true)
		draw_arc(p, 7, 0, TAU, 24, EDGE, 2, true)
		if (high - from).length() > 75:
			var caption := ("坡脚" if i == 0 else "坡顶") if form.ramp else ("起点" if i == 0 else "终点")
			var location := (high if form.ramp and i == 1 else p) + Vector2(10, 17)
			_draw_map_label(caption, location, 13)
	var text := ("坡面 %.2f m  ↑%.2f m" % [form.slope_length(), form.rise()]) if form.ramp else ("沟长 %.2f m" % form.run)
	var label := from.lerp(high, 0.5) + Vector2(8, -12)
	_draw_map_label(text, label, 15)


func _draw_map_label(text: String, location: Vector2, font_size: int) -> void:
	var font := get_theme_default_font()
	var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	location = location.clamp(Vector2(9, font_size + 6), Vector2(_panel.position.x - width - 9, size.y - 45))
	var plate := Rect2(location - Vector2(5, font_size + 2), Vector2(width + 10, font_size + 9))
	draw_rect(plate, Color(GameSkin.SURFACE, 0.87))
	draw_string(font, location, text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, INK)


func _fill_face(points: PackedVector2Array, color: Color) -> void:
	if Geometry2D.triangulate_polygon(points).size() >= 3:
		draw_colored_polygon(points, color)


func _draw_stock_sections() -> void:
	var last_mid := Vector2.ZERO
	var cross := form.direction.orthogonal()
	for i in 13:
		var u := float(i) / 12.0
		var center := form.start.lerp(form.end_point(), u)
		var section := form.formed_section(u)
		var outline := PackedVector2Array()
		for p in section:
			outline.append(_project(center + cross * p.x, p.y))
		var mid := _project(center, section[2].y)
		if i % 2 == 0:
			draw_polyline(outline, Color("f3c178", 0.85), 1.3, true)
		if i > 0:
			draw_line(last_mid, mid, Color("f3c178"), 1.8, true)
		last_mid = mid


func _draw_boundary_segment(a: Vector2, b: Vector2) -> void:
	var safe := _bounds.grow(-zone.voxel_scale_m)
	var delta := b - a
	if delta.length_squared() < 0.000001:
		return
	var stops: Array[float] = [0.0, 1.0]
	if not is_zero_approx(delta.x):
		stops.append(clampf((safe.position.x - a.x) / delta.x, 0, 1))
		stops.append(clampf((safe.end.x - a.x) / delta.x, 0, 1))
	if not is_zero_approx(delta.y):
		stops.append(clampf((safe.position.z - a.y) / delta.y, 0, 1))
		stops.append(clampf((safe.end.z - a.y) / delta.y, 0, 1))
	var disk := _radius + zone.voxel_scale_m
	var offset := a - _machine
	var dot := offset.dot(delta)
	var disc := dot * dot - delta.length_squared() * (offset.length_squared() - disk * disk)
	if disc >= 0:
		stops.append(clampf((-dot - sqrt(disc)) / delta.length_squared(), 0, 1))
		stops.append(clampf((-dot + sqrt(disc)) / delta.length_squared(), 0, 1))
	stops.sort()
	for i in range(1, stops.size()):
		if stops[i] - stops[i - 1] < 0.000001:
			continue
		var p := a + stops[i - 1] * delta
		var q := a + stops[i] * delta
		var mid := (p + q) * 0.5
		var valid := safe.has_point(Vector3(mid.x, form.datum, mid.y)) and mid.distance_to(_machine) > disk
		draw_line(_project(p, form.datum), _project(q, form.datum), EDGE if valid else INVALID, 2.6, true)
