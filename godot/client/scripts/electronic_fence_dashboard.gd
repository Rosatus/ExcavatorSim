extends PanelContainer

signal close_requested
const GameSkin := preload("res://scripts/game_ui_theme.gd")
const Controls := preload("res://scripts/electronic_fence_panel.gd")

func _ready() -> void:
	name = "ElectronicFenceDashboard"
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 8)
	add_child(body)
	var header := HBoxContainer.new()
	body.add_child(header)
	var title := Label.new()
	title.text = "电子围墙  /  ;"
	title.add_theme_font_size_override("font_size", 21)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)
	var close := Button.new()
	close.text = "收起"
	close.pressed.connect(func(): close_requested.emit())
	header.add_child(close)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_child(scroll)
	var controls := VBoxContainer.new()
	controls.set_script(Controls)
	controls.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(controls)
	set_theme_variant("debug")
	get_viewport().size_changed.connect(layout_dashboard)
	layout_dashboard()

func set_theme_variant(variant: String) -> void:
	theme = GameSkin.create(variant)
	var box := GameSkin.box(Color(0.035, 0.065, 0.095, 0.97), 12, 14)
	box.border_color = Color("38536a")
	box.set_border_width_all(1)
	add_theme_stylebox_override("panel", box)

func layout_dashboard() -> void:
	var viewport := get_viewport().get_visible_rect().size
	var width := minf(560, viewport.x - 40)
	position = Vector2(viewport.x - width - 20, 80)
	size = Vector2(width, maxf(200, viewport.y - 120))
