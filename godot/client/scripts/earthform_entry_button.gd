extends Button

const GameSkin := preload("res://scripts/game_ui_theme.gd")
const RELIEF := preload("res://assets/ui/earthform_relief.png")
const INK := Color("23392f")
var headline := GameSkin.typeface(700)


func _ready() -> void:
	accessibility_name = "编辑地形，建沟与建坡，F4"
	custom_minimum_size.y = 204
	clip_contents = true
	var colors := {"normal": "e4dfc8", "hover": "efe9cf", "pressed": "d7d2bb", "disabled": "c8c9bb"}
	for state in colors:
		add_theme_stylebox_override(state, GameSkin.box(Color(colors[state]), 7, 0))
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


func _draw() -> void:
	var margin := 21.0
	var art_width := minf(size.x * 0.58, size.y * 1.55)
	var art_size := RELIEF.get_size() * minf(art_width / RELIEF.get_width(), (size.y - 28) / RELIEF.get_height())
	var art := Rect2(Vector2(size.x - art_size.x - 12, (size.y - art_size.y) * 0.5), art_size)
	for x in range(ceili(art.position.x / 18) * 18, int(size.x - 9), 18):
		for y in range(12, int(size.y - 8), 18):
			draw_circle(Vector2(x, y), 0.8, Color("bab69f"), true, -1, true)
	draw_texture_rect(RELIEF, art, false, Color(1, 1, 1, 0.72 if disabled else 1.0))
	var font := get_theme_default_font()
	var width := maxf(1.0, art.position.x - margin + 4)
	draw_string(headline, Vector2(margin, 54), "地形编辑", HORIZONTAL_ALIGNMENT_LEFT, width, 29, INK)
	draw_string(font, Vector2(margin + 1, 84), "建沟与建坡", HORIZONTAL_ALIGNMENT_LEFT, width, 16, Color("4d6051"))
	var y := size.y - 23.0
	var key := Rect2(margin, y - 19, 30, 23)
	draw_rect(key, INK, false, 1, true)
	draw_string(headline, key.position + Vector2(0,17), "F4", HORIZONTAL_ALIGNMENT_CENTER, key.size.x, 13, INK)
	draw_string(font, Vector2(key.end.x + 8, y - 1), "场地不可编辑" if disabled else "打开编辑器", HORIZONTAL_ALIGNMENT_LEFT, -1, 14, INK)
