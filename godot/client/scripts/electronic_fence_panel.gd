extends VBoxContainer
## Shared controls for both modes. Only the fence owner commits protection state.
const UI := preload("res://scripts/electronic_fence_ui.gd")
const GameSkin := preload("res://scripts/game_ui_theme.gd")
const Instrument := preload("res://scripts/electronic_fence_instrument.gd")
var fence: Node
var status: Label
var values := {}
var enable_toggle: CheckButton
var checks := {}
var enable_feedback: Label
var cards := {}
var compact := false
var selected := ""
var _scroll: ScrollContainer
var _stack: VBoxContainer
var _instrument: Control
var _mode: OptionButton
var _mode_label: Label
var _show: Button
var _advanced: VBoxContainer
var _advanced_button: Button
var _feedback := ""
var _feedback_error := false
var _last_owner_message := ""
var _elapsed := 0.0
var _variant := "debug"
var _editing := false
var _feedback_seconds := 0.0

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_theme_constant_override("separation", 7)
	fence = get_tree().get_first_node_in_group("electronic_fence")
	if fence == null:
		return
	status = caption(self, "保护已关闭", 22)
	status.max_lines_visible = 1
	status.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	var actions := row(self)
	enable_toggle = CheckButton.new()
	enable_toggle.text = "启用保护"
	enable_toggle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	enable_toggle.toggled.connect(_enable)
	actions.add_child(enable_toggle)
	_show = action(actions, "围墙可见", func():
		fence.config.show = not fence.config.show
		fence.save_config()
		refresh())
	_show.tooltip_text = "只切换场景围墙显示，隐藏后仍保护"
	var mode_row := row(self)
	_mode_label = caption(mode_row, "仅预警", 13)
	_mode_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mode = OptionButton.new()
	_mode.add_item("仅预警")
	_mode.add_item("预警并阻止")
	_mode.item_selected.connect(func(index: int): _set_setting("block", index == 1))
	mode_row.add_child(_mode)
	enable_feedback = caption(self, "先设置边界并打开对应限制，再启用保护。", 13)
	enable_feedback.custom_minimum_size.y = 36
	enable_feedback.max_lines_visible = 2
	enable_feedback.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_instrument = Instrument.new()
	add_child(_instrument)
	_scroll = ScrollContainer.new()
	_scroll.follow_focus = true
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(_scroll)
	_stack = VBoxContainer.new()
	_stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_stack.add_theme_constant_override("separation", 7)
	_scroll.add_child(_stack)
	for key in UI.KEYS:
		_build_card(key)
	_advanced_button = action(_stack, "展开预警阈值", func():
		_advanced.visible = not _advanced.visible
		_advanced_button.text = "收起预警阈值" if _advanced.visible else "展开预警阈值")
	_advanced = VBoxContainer.new()
	_stack.add_child(_advanced)
	_advanced.hide()
	number(_advanced, "距离预警（m）", "warning", 0, 10, 0.001, fence.config.warning)
	number(_advanced, "角度预警（°）", "angle_warning", 0, 180, 0.1, fence.config.angle_warning)
	action(_advanced, "应用预警阈值", func():
		fence.config.warning = values.warning.value
		fence.config.angle_warning = values.angle_warning.value
		fence.save_config()
		feedback("预警阈值已更新"))
	caption(_advanced, "三面墙固定于世界。设置高度相对当前车底，余量为轮廓距墙距离。隐藏界面或围墙均不会关闭保护。", 13)
	visibility_changed.connect(func():
		if not is_visible_in_tree():
			discard_edits())
	get_viewport().gui_focus_changed.connect(_focus_changed)
	if fence.presentation != null:
		fence.presentation.model_replacing.connect(func():
			discard_edits()
			_feedback = "机型已改变，保护已关闭；请检查边界后重新启用")
	refresh()

func _focus_changed(control: Control) -> void:
	var editing := control is LineEdit and is_ancestor_of(control) and is_visible_in_tree()
	if editing == _editing: return
	_editing = editing
	var router := ControllerInputRouter.instance()
	if router != null: router.set_suspended("fence_numeric_edit", editing)

func _exit_tree() -> void:
	if _editing:
		var router := ControllerInputRouter.instance()
		if router != null: router.set_suspended("fence_numeric_edit", false)

func _build_card(key: String) -> void:
	var card := PanelContainer.new()
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stack.add_child(card)
	var body := VBoxContainer.new()
	body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body.add_theme_constant_override("separation", 3)
	card.add_child(body)
	var header := row(body)
	var toggle := CheckButton.new()
	toggle.text = UI.TITLES[key]
	toggle.add_theme_font_size_override("font_size", 15)
	toggle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(toggle)
	checks[key + "_on"] = toggle
	toggle.toggled.connect(func(value: bool): _set_setting(key + "_on", value))
	var badge := caption(header, "未设置", 12)
	badge.autowrap_mode = TextServer.AUTOWRAP_OFF
	badge.size_flags_horizontal = Control.SIZE_SHRINK_END
	var metric_row := row(body)
	var metric := caption(metric_row, "—", 23)
	metric.add_theme_font_override("font", GameSkin.typeface(700))
	metric.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var edit := action(metric_row, "设置", func(): select_boundary("" if selected == key else key))
	var detail := caption(body, "", 12)
	var editor := VBoxContainer.new()
	body.add_child(editor)
	editor.hide()
	cards[key] = {"root": card, "badge": badge, "metric": metric, "detail": detail, "editor": editor, "edit": edit}
	if key == "angle":
		number(editor, "起始角（°）", "angle_start", 0, 360, 0.1, fence.config.angle_start)
		number(editor, "终止角（°）", "angle_end", 0, 360, 0.1, fence.config.angle_end)
		cards[key].apply = action(editor, "应用顺时针安全区间", func():
			var ok: bool = fence.set_angle_range(values.angle_start.value, values.angle_end.value)
			feedback("角度区间已设置；请打开角度限制" if ok else fence.message, not ok)
			if ok: sync_values())
		var samples := row(editor)
		for endpoint in ["angle_start", "angle_end"]:
			var boundary: String = endpoint
			action(samples, "采样起点" if boundary == "angle_start" else "采样终点", func():
				var sampled: float = fence.get_measurements().angle_deg
				fence.capture_limit(boundary)
				sync_values()
				var ok: bool = is_finite(sampled) and is_equal_approx(float(fence.config[boundary]), sampled)
				feedback("当前角度已采样" if ok else fence.message, not ok))
		caption(editor, "下车正前为 0°，顺时针起点→终点为安全区。330°→30° 支持跨零；相同端点无效。", 12)
	elif key == "side":
		action(editor, "采样并预览前墙", func():
			fence.sample_wall()
			feedback(fence.message, fence.draft_wall.is_empty()))
		var confirm := row(editor)
		var confirm_button := action(confirm, "确认建墙", func():
			fence.confirm_wall()
			fence.markers.clear()
			feedback(fence.message, not fence.draft_wall.is_empty()))
		cards[key].confirm = confirm_button
		action(confirm, "取消预览", func(): cancel_preview(); feedback("前墙预览已取消"))
		caption(editor, "取全轮廓水平最远点，上车朝向为法向。紫色为待确认墙；确认后世界固定，允许已有轮廓越界。", 12)
	else:
		var initial: float = float(fence.config[key]) - fence.bottom_point().y if fence.config[key + "_valid"] else 0.0
		number(editor, "相对车底高度（m）", key, -1000, 1000, 0.001, initial)
		action(editor, "应用输入高度", func():
			var ok: bool = fence.set_height(key, values[key].value)
			feedback("高度已设置；请打开对应限制" if ok else fence.message, not ok))
		action(editor, "按当前轮廓采样", func():
			var sampled: float = fence.get_measurements().get(key + "_m", NAN)
			fence.capture_limit(key)
			sync_values()
			var ok: bool = is_finite(sampled) and fence.config[key + "_valid"] and is_equal_approx(float(fence.config[key]), fence.bottom_point().y + sampled)
			feedback("当前轮廓高度已采样" if ok else fence.message, not ok))
		caption(editor, "采样全工作装置最高点。" if key == "high" else "仅采样当前属具最低点，不含上游连杆。", 12)

func _enable(value: bool) -> void:
	var ok: bool = fence.set_enabled(value)
	enable_toggle.set_pressed_no_signal(fence.enabled)
	feedback(("保护已启用" if value else "保护已关闭") if ok else fence.message, not ok)

func _set_setting(key: String, value: bool) -> void:
	if key.ends_with("_on") and value:
		var boundary := key.trim_suffix("_on")
		var reading: Dictionary = fence.get_measurements()
		if not UI.configured(boundary, fence.config) or not is_finite(float(reading.get(UI.RAW[boundary], NAN))):
			checks[key].set_pressed_no_signal(false)
			feedback(UI.TITLES[boundary] + "尚未设置或测量无效，请到设置浮窗完成配置", true)
			return
	var previous: bool = fence.config[key]
	fence.config[key] = value
	if fence.enabled and not fence.set_enabled(true):
		fence.config[key] = previous
		feedback(fence.message, true)
	else:
		fence.save_config()
		feedback("限制选择已更新" if key != "block" else "保护模式已更新")
	refresh()

func feedback(text: String, error: bool = false) -> void:
	_feedback = text
	_feedback_error = error
	_feedback_seconds = 6.0
	_last_owner_message = fence.message
	enable_feedback.text = text
	enable_feedback.add_theme_color_override("font_color", UI.BREACH if error else UI.PAPER)
	refresh()

func cancel_preview() -> void:
	if fence == null: return
	fence.draft_wall.clear()
	fence.markers.clear()

func discard_edits() -> void:
	cancel_preview()
	select_boundary("")
	sync_values()
	var focus := get_viewport().gui_get_focus_owner()
	if focus != null and is_ancestor_of(focus): focus.release_focus()
	_focus_changed(null)

func sync_values() -> void:
	if fence == null: return
	for key in values:
		var value: float = fence.config[key]
		if key in ["high", "deep"]:
			value = value - fence.bottom_point().y if fence.config[key + "_valid"] else 0.0
		values[key].set_value_no_signal(value)

func select_boundary(key: String) -> void:
	if selected == "side" and key != "side": cancel_preview()
	selected = key
	if fence != null: fence.set_meta("ui_selected", key)
	for boundary in cards:
		cards[boundary].editor.visible = not compact and boundary == key
		cards[boundary].edit.text = "收起" if boundary == key else "设置"
	refresh()

func set_compact(value: bool) -> void:
	discard_edits()
	compact = value
	add_theme_constant_override("separation", 5 if compact else 7)
	_scroll.mouse_filter = Control.MOUSE_FILTER_IGNORE if compact else Control.MOUSE_FILTER_PASS
	_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED if compact else ScrollContainer.SCROLL_MODE_AUTO
	_mode.visible = not compact
	_instrument.visible = compact
	_advanced_button.visible = not compact
	_advanced.hide()
	_advanced_button.text = "展开预警阈值"
	for card in cards.values():
		card.edit.visible = not compact
		card.detail.visible = not compact
	for toggle in checks.values(): style_toggle(toggle)
	style_toggle(enable_toggle)
	refresh()

func style_toggle(toggle: CheckButton) -> void:
	for kind in ["normal", "pressed", "hover", "hover_pressed", "disabled"]:
		var style := GameSkin.box(Color(0, 0, 0, 0) if kind == "normal" else Color(0.15, 0.23, 0.28, 0.5), 4, 3 if compact else 6)
		toggle.add_theme_stylebox_override(kind, style)

func set_theme_variant(value: String) -> void:
	_variant = value
	refresh()

func _process(delta: float) -> void:
	_feedback_seconds = maxf(0, _feedback_seconds - delta)
	_elapsed += delta
	if _elapsed >= 0.1 and is_visible_in_tree():
		_elapsed = 0
		refresh()

func refresh() -> void:
	if fence == null or status == null: return
	var r: Dictionary = fence.get_measurements()
	var summary := UI.summary(fence.config, r, fence.enabled)
	status.text = summary.title
	status.add_theme_color_override("font_color", summary.color)
	status.tooltip_text = summary.detail
	enable_toggle.set_pressed_no_signal(fence.enabled)
	_mode.select(1 if fence.config.block else 0)
	_mode_label.text = ("预警并阻止越界" if fence.config.block else "仅预警 · 不阻止运动") if compact else "保护模式"
	_mode_label.add_theme_color_override("font_color", UI.SAFE if fence.config.block else UI.NEAR)
	_show.text = "隐藏围墙" if fence.config.show else "显示围墙"
	_show.modulate = UI.PAPER if fence.config.show else UI.MUTED
	if fence.message != _last_owner_message:
		_last_owner_message = fence.message
		_feedback = fence.message
	if _feedback_error and _feedback_seconds > 0:
		enable_feedback.text = _feedback
		enable_feedback.add_theme_color_override("font_color", UI.BREACH)
	elif fence.enabled and not r.valid:
		enable_feedback.text = r.reason
		enable_feedback.add_theme_color_override("font_color", UI.INVALID)
	elif fence.enabled and summary.detail != "%d 项限制已选择" % summary.count:
		enable_feedback.text = summary.detail
		enable_feedback.add_theme_color_override("font_color", summary.color)
	else:
		enable_feedback.text = _feedback if not _feedback.is_empty() else summary.detail
		enable_feedback.add_theme_color_override("font_color", UI.BREACH if _feedback_error else UI.MUTED)
	enable_feedback.tooltip_text = enable_feedback.text
	_instrument.update_reading(fence.config, r, fence.enabled)
	for key in cards:
		var card: Dictionary = cards[key]
		var state := UI.state(key, fence.config, r)
		checks[key + "_on"].set_pressed_no_signal(fence.config[key + "_on"])
		card.badge.text = state if fence.enabled or state in ["关闭", "未设置", "无效"] else "待启用"
		var tint := UI.color(state) if fence.enabled or state in ["未设置", "无效"] else UI.MUTED
		card.badge.add_theme_color_override("font_color", tint)
		var margin: float = r.get(UI.RAW[key], NAN)
		if not UI.configured(key, fence.config) or state == "无效" or r.clearances == Vector4(-INF, -INF, -INF, -INF): margin = NAN
		card.metric.text = UI.formatted(margin, key == "angle") + ("  余量" if is_finite(margin) else "")
		card.metric.add_theme_font_size_override("font_size", 20 if compact else 24)
		card.metric.add_theme_color_override("font_color", tint if fence.enabled and fence.config[key + "_on"] else UI.PAPER)
		if key == "angle":
			card.detail.text = "当前 %s   安全区 %s → %s" % [UI.formatted(r.angle_deg, true), UI.formatted(fence.config.angle_start, true), UI.formatted(fence.config.angle_end, true)]
		elif key == "side":
			card.detail.text = "紫色墙待确认 · 原有边界继续生效" if not fence.draft_wall.is_empty() else "方向 %s · 世界固定" % UI.formatted(r.front_angle_deg, true)
			card.confirm.disabled = fence.draft_wall.is_empty()
		else:
			card.detail.text = "轮廓相对车底 %s · 墙世界高度 %s" % [UI.formatted(r.get(key + "_m", NAN)), UI.formatted(fence.config[key] if fence.config[key + "_valid"] else NAN)]
		var plate := GameSkin.box(Color(GameSkin.FIELD, 0.94), 2, 6 if compact else 8)
		plate.border_color = tint if fence.enabled and fence.config[key + "_on"] else Color("334652")
		plate.set_border_width_all(1)
		if selected == key:
			plate.border_color = UI.FOCUS
			plate.border_width_left = 3
		card.root.add_theme_stylebox_override("panel", plate)

func caption(parent: Node, text: String, font_size: int = 14) -> Label:
	var label := Label.new()
	label.text = text
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", UI.MUTED)
	parent.add_child(label)
	return label

func row(parent: Node) -> HBoxContainer:
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(box)
	return box

func action(parent: Node, title: String, callback: Callable) -> Button:
	var button := Button.new()
	button.text = title
	button.focus_mode = Control.FOCUS_NONE
	button.add_theme_font_size_override("font_size", 14)
	var normal := GameSkin.box(Color("223541"), 5, 7)
	normal.border_color = Color("405965")
	normal.set_border_width_all(1)
	button.add_theme_stylebox_override("normal", normal)
	button.add_theme_stylebox_override("hover", GameSkin.box(Color("365466"), 5, 7))
	button.add_theme_stylebox_override("pressed", GameSkin.box(Color("466678"), 5, 7))
	button.pressed.connect(func():
		# Pointer buttons do not take focus; explicitly commit typed SpinBox text.
		for widget in values.values(): widget.apply()
		var focus := get_viewport().gui_get_focus_owner()
		if focus is LineEdit and is_ancestor_of(focus): focus.release_focus()
		callback.call())
	parent.add_child(button)
	return button

func number(parent: Node, title: String, key: String, minimum: float, maximum: float, step: float, initial: float) -> void:
	var container := row(parent)
	caption(container, title, 13)
	var widget := SpinBox.new()
	widget.min_value = minimum
	widget.max_value = maximum
	widget.step = step
	widget.value = initial
	widget.custom_minimum_size.x = 138
	widget.add_theme_font_size_override("font_size", 15)
	widget.get_line_edit().focus_exited.connect(func():
		widget.apply()
		_focus_changed(null))
	values[key] = widget
	container.add_child(widget)
