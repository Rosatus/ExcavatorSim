extends Control
## A quiet, fixed-scale plan indicator. Never infers or edits geometry.
const UI := preload("res://scripts/electronic_fence_ui.gd")
var config := {}
var reading := {}
var protection := false

func _ready() -> void:
	custom_minimum_size = Vector2(0, 90)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

func update_reading(c: Dictionary, r: Dictionary, enabled: bool) -> void:
	config = c
	reading = r
	protection = enabled
	queue_redraw()

func _draw() -> void:
	if config.is_empty():
		return
	draw_set_transform(Vector2.ZERO, 0, Vector2(0.9, 0.9))
	var font := get_theme_default_font()
	var center := Vector2(51, 51)
	var radius := 35.0
	draw_circle(center, radius + 9, Color("172934"))
	draw_arc(center, radius, 0, TAU, 64, Color("38505e"), 1, true)
	for i in 12:
		var axis := Vector2.UP.rotated(i * TAU / 12)
		draw_line(center + axis * (radius + 3), center + axis * (radius + 6), UI.MUTED, 1, true)
	var active := bool(config.angle_on)
	var tint := UI.color(UI.state("angle", config, reading)) if protection else UI.MUTED
	var start := deg_to_rad(float(config.angle_start)) - PI / 2
	var span := deg_to_rad(fposmod(float(config.angle_end) - float(config.angle_start), 360))
	if UI.configured("angle", config):
		draw_arc(center, radius, start, start + span, 64, tint if active else Color("4a6171"), 4, true)
		for a in [start, start + span]:
			var end := center + Vector2.from_angle(a) * radius
			draw_line(center, end, Color(tint, 0.3), 1, true)
	var measured: float = reading.get("angle_deg", NAN)
	if is_finite(measured):
		var ray := Vector2.UP.rotated(deg_to_rad(measured))
		draw_line(center, center + ray * 29, UI.PAPER, 2, true)
		draw_circle(center + ray * 29, 3, UI.PAPER)
	draw_circle(center, 5, UI.PAPER)
	draw_string(font, Vector2(43, 12), "0°", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, UI.MUTED)
	var x := 108.0
	draw_string(font, Vector2(x, 21), "边界监视", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, UI.MUTED)
	draw_string(font, Vector2(x, 48), UI.formatted(measured, true), HORIZONTAL_ALIGNMENT_LEFT, -1, 23, UI.PAPER)
	draw_string(font, Vector2(x, 69), "下车正前为零 · 顺时针", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, UI.MUTED)
	draw_string(font, Vector2(x, 89), "负余量 = 已越界", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, UI.CONTACT)
