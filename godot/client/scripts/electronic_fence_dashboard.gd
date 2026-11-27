extends PanelContainer
signal close_requested
signal mode_changed(hud: bool)
const GameSkin := preload("res://scripts/game_ui_theme.gd")
const Controls := preload("res://scripts/electronic_fence_panel.gd")
var hud_mode := false
var companion_visible := false
var controls: VBoxContainer
var _title: Label
var _mode: Button
var _variant := "debug"
var _last_layout := ""

func _ready() -> void:
	name = "ElectronicFenceDashboard"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var body := VBoxContainer.new()
	body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body.add_theme_constant_override("separation", 7)
	add_child(body)
	var header := HBoxContainer.new()
	header.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_theme_constant_override("separation", 6)
	body.add_child(header)
	_title = Label.new()
	_title.text = "电子围墙"
	_title.add_theme_font_size_override("font_size", 18)
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_child(_title)
	_mode = Button.new()
	_mode.text = "HUD 模式"
	_mode.focus_mode = Control.FOCUS_NONE
	_mode.add_theme_font_size_override("font_size", 14)
	_mode.pressed.connect(func(): set_hud_mode(not hud_mode))
	header.add_child(_mode)
	var close := Button.new()
	close.text = "收起"
	close.add_theme_font_size_override("font_size", 14)
	close.tooltip_text = "收起 · ;（保护继续）"
	close.focus_mode = Control.FOCUS_NONE
	close.pressed.connect(func(): close_requested.emit())
	header.add_child(close)
	controls = VBoxContainer.new()
	controls.set_script(Controls)
	controls.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_child(controls)
	controls.set_compact(hud_mode)
	visibility_changed.connect(func():
		if not visible: controls.discard_edits())
	set_theme_variant(_variant)
	get_viewport().size_changed.connect(layout_dashboard)
	layout_dashboard()

func set_theme_variant(variant: String) -> void:
	_variant = variant
	theme = GameSkin.create(variant)
	var box := GameSkin.box(Color(0.025, 0.045, 0.06, 0.91 if hud_mode else 0.97), 10, 12)
	box.border_color = Color("425966")
	box.set_border_width_all(1)
	box.border_width_top = 2
	box.shadow_color = Color(0, 0, 0, 0.25)
	box.shadow_size = 8
	add_theme_stylebox_override("panel", box)
	if controls != null: controls.set_theme_variant(variant)

func set_hud_mode(value: bool) -> void:
	hud_mode = value
	if controls != null:
		controls.set_compact(value)
		_mode.text = "设置浮窗" if value else "HUD 模式"
		_title.text = "围墙监测" if value else "电子围墙"
	set_theme_variant(_variant)
	_last_layout = ""
	layout_dashboard()
	mode_changed.emit(value)

func set_companion_visible(value: bool) -> void:
	if companion_visible == value: return
	companion_visible = value
	_last_layout = ""
	layout_dashboard()

func layout_dashboard() -> void:
	if not is_inside_tree(): return
	var viewport := get_viewport().get_visible_rect().size
	var layout_key := str(viewport, hud_mode, companion_visible)
	if _last_layout == layout_key: return
	_last_layout = layout_key
	var width := clampf(viewport.x * 0.23, 324, 364) if hud_mode else minf(530, viewport.x * 0.42)
	# DTM owns the right edge; fence moves to the left while both are visible.
	var top := 64.0 if companion_visible else (16.0 if hud_mode else 76.0)
	position = Vector2(16 if companion_visible else viewport.x - width - 16, top)
	custom_minimum_size = Vector2.ZERO
	size = Vector2(width, viewport.y - top - 16)
	call_deferred("_settle_layout", width, viewport.y - top - 16)

func _settle_layout(width: float, height: float) -> void:
	size = Vector2(width, height)
