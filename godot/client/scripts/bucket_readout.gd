extends Control

const GameSkin := preload("res://scripts/game_ui_theme.gd")
var fill_percent := -1
var volume := "—"
var machine := ""
var operation := ""
var hint := "F1  键位图"
var accent := GameSkin.ACCENT

func _ready() -> void:
	custom_minimum_size = Vector2(260, 95)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

func set_payload(ratio: float, cubic_metres: float, label: String) -> void:
	var percent := roundi(ratio * 100.0) if ratio >= 0 else -1
	var amount := "%.2f m³" % cubic_metres if ratio >= 0 else "—"
	if percent == fill_percent and volume == amount and operation == label: return
	fill_percent = percent
	volume = amount
	operation = label
	queue_redraw()

func _draw() -> void:
	var font := GameSkin.typeface()
	var strong := GameSkin.typeface(700)
	draw_string(strong, Vector2(0, 15), machine, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, GameSkin.PAPER)
	draw_string(font, Vector2(0, 15), operation, HORIZONTAL_ALIGNMENT_RIGHT, size.x, 13, GameSkin.MUTED)
	var value := "%d%%" % fill_percent if fill_percent >= 0 else "—"
	draw_string(strong, Vector2(0, 54), value, HORIZONTAL_ALIGNMENT_LEFT, -1, 34, GameSkin.PAPER)
	draw_string(font, Vector2(0, 51), "斗载   " + volume, HORIZONTAL_ALIGNMENT_RIGHT, size.x, 14, GameSkin.MUTED)
	var bar := Rect2(0, 64, size.x, 4)
	draw_rect(bar, GameSkin.RULE)
	if fill_percent > 0:
		bar.size.x *= fill_percent / 100.0
		draw_rect(bar, accent)
	draw_string(font, Vector2(0, 90), hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, GameSkin.MUTED)
