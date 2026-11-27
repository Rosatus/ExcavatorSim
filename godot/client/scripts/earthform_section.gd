extends Control

const Profile = preload("res://scripts/earthform_profile.gd")
const PAPER := Color("152a40")
const INK := Color("e1edf7")
const GRID := Color("324b61")
const DIM := Color("749ab3")
const EDGE := Color("8be1ff")
const EARTH := Color("435161")
const STOCK := Color("ffbb72")
var form: Profile
var ground := PackedFloat32Array()
var ground_min := 0.0
var ground_max := 0.0


func measure_ground(sampler: DtmSurfaceSampler) -> void:
	ground.clear()
	if form == null or sampler == null:
		queue_redraw()
		return
	var a := form.start
	var b := form.end_point()
	if not form.ramp:
		var center := a.lerp(b, 0.5)
		var offset := form.direction.orthogonal() * form.mouth_width() * 0.5
		a = center - offset
		b = center + offset
	var points := PackedVector2Array()
	for i in 21:
		points.append(a.lerp(b, float(i) / 20.0))
	ground = sampler.heights_at(points)
	ground_min = form.datum
	ground_max = form.datum
	for h in ground:
		if is_finite(h):
			ground_min = minf(ground_min, h)
			ground_max = maxf(ground_max, h)
	if ground_max - ground_min < sampler.zone.voxel_scale_m * 0.5:
		ground.clear()
	queue_redraw()


signal picked(point: Vector2)
var cursor := Vector2.ZERO
var picking := false
var zoom_factor := 1.0


func origin_pixel() -> Vector2:
	return Vector2(16, size.y-20 if form.ramp else 24)


func pixels_per_metre() -> float:
	return minf((size.x-32)/8.0, (size.y-44)/4.0) * zoom_factor


func screen_point(p: Vector2) -> Vector2:
	return origin_pixel() + Vector2(p.x, -p.y)*pixels_per_metre()


func aim_at(pixel: Vector2) -> void:
	var offset := (pixel.clamp(Vector2(8,8),size-Vector2(8,8))-origin_pixel())/pixels_per_metre()
	cursor = Vector2(maxf(0, snappedf(offset.x,0.05)), snappedf(-offset.y,0.05))
	if absf(cursor.y) < 0.11:
		cursor.y = 0
	queue_redraw()


func _gui_input(event: InputEvent) -> void:
	if not picking:
		return
	if event is InputEventMouseMotion:
		aim_at(event.position)
	elif event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT:
			aim_at(event.position)
			picked.emit(cursor)
		elif event.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN]:
			zoom_factor = clampf(zoom_factor * (1.25 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 0.8),0.1,4)
			queue_redraw()
	accept_event()


func _draw_grid() -> void:
	var spacing := pixels_per_metre()
	var step := 1.0 if spacing >= 12 else 5.0
	var zero := origin_pixel()
	for i in range(ceili(size.x/(spacing*step))):
		var x := zero.x + i*step*spacing
		draw_line(Vector2(x,0),Vector2(x,size.y), GRID)
	for i in range(-ceili(size.y/(spacing*step)), ceili(size.y/(spacing*step))+1):
		var y := zero.y+i*step*spacing
		draw_line(Vector2(0,y),Vector2(size.x,y), DIM if i==0 else GRID)
	var last := zero
	for p in form.knots:
		var next := screen_point(p)
		draw_line(last,next,EDGE,2,true)
		draw_circle(next,3,EDGE)
		last=next
	if picking:
		var target := screen_point(cursor)
		draw_dashed_line(last,target,INK)
		draw_arc(target,5,0,TAU,16,INK,2)
	_label("%.0f m/格　(%.2f, %.2f) m" % [step,cursor.x,cursor.y],Vector2(6,14))


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	custom_minimum_size.y = 108


func _draw() -> void:
	if form == null or size.x < 70:
		return
	draw_rect(Rect2(Vector2.ZERO, size), PAPER)
	if form.drawn:
		_draw_grid()
		return
	for x in range(10, int(size.x), 14):
		for y in range(8, int(size.y), 14):
			draw_circle(Vector2(x, y), 0.8, GRID)
	var span := form.run if form.ramp else form.mouth_width()
	var height := form.rise() if form.ramp else form.depth
	if span < 0.001 or height < 0.001:
		return
	var design_high := form.datum + (height if form.ramp else 0.0)
	var design_low := design_high - height
	var highest := maxf(design_high, ground_max) if not ground.is_empty() else design_high
	var lowest := minf(design_low, ground_min) if not ground.is_empty() else design_low
	var scale_m := minf((size.x - 52.0) / span, (size.y - 45.0) / (highest - lowest))
	var left := (size.x - span * scale_m) * 0.5
	var right := size.x - left
	var top := 22.0 + (highest - design_high) * scale_m
	var floor_y := top + height * scale_m
	var points: PackedVector2Array
	if form.ramp:
		points = PackedVector2Array([Vector2(left, floor_y), Vector2(right, top), Vector2(right, floor_y)])
		_draw_soil(points)
		draw_dashed_line(Vector2(8, floor_y), Vector2(size.x - 8, floor_y), DIM, 1, 4)
		draw_line(points[0], points[1], EDGE, 2.4, true)
		_pin(points[0])
		_pin(points[1])
		if form.allowance > 0:
			var formed := PackedVector2Array()
			for i in 33:
				var u := float(i) / 32.0
				formed.append(Vector2(lerpf(left, right, u), floor_y - (u * height + form.stock_at(u * span, 0)) * scale_m))
			draw_polyline(formed, STOCK, 2.0, true)
		_label("坡脚", Vector2(maxf(4, left - 12), floor_y + 18))
		_label("坡顶", Vector2(minf(size.x - 31, right - 12), top - 5))
	else:
		points = PackedVector2Array()
		var design := form.copy_profile() as Profile
		design.allowance = 0
		for p in design.formed_section(0):
			points.append(Vector2(size.x*0.5 + p.x*scale_m, top + (form.datum-p.y)*scale_m))
		var soil := PackedVector2Array([Vector2(0, top)])
		soil.append_array(points)
		soil.append_array(PackedVector2Array([Vector2(size.x, top), size, Vector2(0, size.y)]))
		_draw_soil(soil)
		draw_polyline(points, EDGE, 2.4, true)
		if form.allowance > 0:
			var formed := PackedVector2Array()
			for p in form.formed_section(0.5):
				formed.append(Vector2(size.x * 0.5 + p.x * scale_m, top + (form.datum + form.section_offset(form.run/2) - p.y) * scale_m))
			draw_polyline(formed, STOCK, 2.0, true)
		draw_line(Vector2(left, top - 4), Vector2(right, top - 4), DIM)
		_pin(points[0])
		_pin(points[-1])
		_center("沟顶宽 %.2f m" % span, top - 7)
		_center("沟底宽 %.2f m" % form.width, floor_y + 18)
	if not ground.is_empty():
		var previous := Vector2(NAN, NAN)
		for i in ground.size():
			var p := Vector2(lerpf(left, right, float(i) / (ground.size() - 1)), 22.0 + (highest - ground[i]) * scale_m)
			if p.is_finite() and previous.is_finite():
				draw_dashed_line(previous, p, Color("beb7ff"), 1.6, 4, true, true)
			previous = p
		_label("现状地面", Vector2(5, 13))


func _draw_soil(polygon: PackedVector2Array) -> void:
	draw_colored_polygon(polygon, EARTH)
	for x in range(-int(size.y), int(size.x), 10):
		var line := PackedVector2Array([Vector2(x, size.y), Vector2(x + size.y, 0)])
		for part in Geometry2D.intersect_polyline_with_polygon(line, polygon):
			draw_polyline(part, Color("566475"), 1, true)


func _pin(at: Vector2) -> void:
	draw_circle(at, 3.5, EDGE, true, -1, true)
	draw_circle(at, 1.7, PAPER, true, -1, true)


func _center(text: String, y: float) -> void:
	draw_string(get_theme_default_font(), Vector2(0, y), text, HORIZONTAL_ALIGNMENT_CENTER, size.x, 12, INK)


func _label(text: String, point: Vector2) -> void:
	draw_string(get_theme_default_font(), point, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, INK)
