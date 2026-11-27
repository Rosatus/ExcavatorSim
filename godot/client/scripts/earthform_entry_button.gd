extends Button

const GameSkin := preload("res://scripts/game_ui_theme.gd")
const RELIEF := preload("res://assets/ui/earthform_relief.png")

func _ready() -> void:
	text = "编辑地形"
	accessibility_name = "地形编辑，建沟与建坡，F4"
	custom_minimum_size.y = 116
	alignment = HORIZONTAL_ALIGNMENT_LEFT
	icon = GameSkin.tool_icon(6)
	add_theme_constant_override("icon_max_width", 32)
	add_theme_constant_override("h_separation", 12)
	add_theme_font_override("font", GameSkin.typeface(700))
	add_theme_font_size_override("font_size", 22)
	var colors := {"normal": "263e55", "hover": "345371", "pressed": "385b78", "disabled": "273343"}
	for state in colors:
		var plate := GameSkin.box(Color(colors[state]), 10, 16)
		plate.border_width_left = 3
		plate.border_color = GameSkin.ACCENT
		add_theme_stylebox_override(state, plate)
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

func _draw() -> void:
	var shortcut := "不可编辑" if disabled else "F4  ›"
	if size.x >= 300:
		var image_size := RELIEF.get_size() * minf((size.x * 0.31) / RELIEF.get_width(), (size.y - 14.0) / RELIEF.get_height())
		var frame := Rect2(Vector2(size.x - image_size.x - 59, (size.y - image_size.y) * 0.5), image_size)
		draw_texture_rect(RELIEF, frame, false)
	draw_string(get_theme_default_font(), Vector2(0, size.y * 0.5 + 6), shortcut, HORIZONTAL_ALIGNMENT_RIGHT, size.x - 18, 15, GameSkin.MUTED)
