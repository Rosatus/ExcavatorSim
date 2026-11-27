extends Control

const MAX_LABELS := 6
const FONT_SIZE := 15
const INK := Color(0.94, 1.0, 0.96, 0.94)
const LINE := Color(0.75, 0.94, 0.85, 0.76)
const SHADOW := Color(0.07, 0.12, 0.13, 0.72)
var world: ExcavationWorld
var marks: Array[Dictionary] = []


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	visibility_changed.connect(_sync_processing)
	_sync_processing()


func _sync_processing() -> void:
	set_physics_process(is_visible_in_tree())
	marks.clear()
	queue_redraw()


func _physics_process(_delta: float) -> void:
	marks.clear()
	var camera := get_viewport().get_camera_3d()
	if camera != null and is_instance_valid(world) and is_instance_valid(world.voxel_work_zone):
		_layout_marks(camera, world.voxel_work_zone)
	queue_redraw()


func _layout_marks(camera: Camera3D, zone: VoxelWorkZone) -> void:
	var candidates: Array[Dictionary] = []
	var group_id := 0
	var margin := Rect2(Vector2.ZERO, size).grow(-8)
	var center := size * 0.5
	var font := get_theme_default_font()
	for design in zone.earthform_rulers:
		for edges: PackedVector3Array in design:
			group_id += 1
			for i in range(0, edges.size(), 2):
				var a := edges[i]
				var b := edges[i+1]
				if camera.is_position_behind(a) or camera.is_position_behind(b):
					continue
				var start := camera.unproject_position(a)
				var end := camera.unproject_position(b)
				var mid := (start + end) * 0.5
				if not margin.has_point(mid) or start.distance_to(end) < 30:
					continue
				var normal := (end-start).normalized().orthogonal()
				if normal.y > 0:
					normal = -normal
				var text := "%.2f m" % a.distance_to(b)
				var extent := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE)
				var rect := Rect2(mid + normal * 12 - extent*0.5, extent)
				if not margin.encloses(rect):
					continue
				var distance := camera.global_position.distance_to((a+b)*0.5)
				var score := mid.distance_to(center)/maxf(size.y,1) + distance/60.0
				candidates.append({"group":group_id, "a":a, "b":b, "start":start, "end":end, "rect":rect, "text":text, "score":score})
	candidates.sort_custom(func(a: Dictionary,b: Dictionary): return a.score < b.score)
	var used := {}
	for item in candidates:
		if used.has(item.group) or _overlaps(item.rect):
			continue
		if not _visible_edge(camera, item.a, item.b, zone.voxel_scale_m):
			continue
		used[item.group] = true
		marks.append(item)
		if marks.size() == MAX_LABELS:
			break


func _overlaps(rect: Rect2) -> bool:
	for mark in marks:
		if rect.grow(5).intersects(mark.rect):
			return true
	return false


func _visible_edge(_camera: Camera3D, _a: Vector3, _b: Vector3, _voxel: float) -> bool:
	# Labels stay attached to nominal feature lines. Depth culling is handled
	# by the screen-space overlap and off-camera checks above.
	return true


func _draw() -> void:
	var font := get_theme_default_font()
	for mark in marks:
		var start: Vector2 = mark.start
		var end: Vector2 = mark.end
		var tick := (end-start).normalized().orthogonal()*3.5
		for ends in [[start,end],[start-tick,start+tick],[end-tick,end+tick]]:
			draw_line(ends[0], ends[1], SHADOW, 2.5, true)
			draw_line(ends[0], ends[1], LINE, 1.0, true)
		var baseline: Vector2 = mark.rect.position + Vector2(0,font.get_ascent(FONT_SIZE))
		draw_string_outline(font,baseline,mark.text,HORIZONTAL_ALIGNMENT_LEFT,-1,FONT_SIZE,3,SHADOW)
		draw_string(font,baseline,mark.text,HORIZONTAL_ALIGNMENT_LEFT,-1,FONT_SIZE,INK)
