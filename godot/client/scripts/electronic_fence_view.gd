extends Node3D
const UI := preload("res://scripts/electronic_fence_ui.gd")
var fence: Node
var drawing := MeshInstance3D.new()
var hud := Label.new()
var alarm := AudioStreamPlayer.new()
var elapsed := 0.0
var alarm_elapsed := 0.0

func _ready() -> void:
	add_child(drawing)
	var material := ShaderMaterial.new()
	material.shader = preload("res://scripts/electronic_fence_line.gdshader")
	drawing.material_override = material
	var canvas := CanvasLayer.new()
	add_child(canvas)
	canvas.add_child(hud)
	hud.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hud.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hud.max_lines_visible = 2
	hud.add_theme_font_size_override("font_size", 17)
	hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_theme_color_override("font_shadow_color", Color.BLACK)
	hud.add_theme_constant_override("shadow_offset_x", 1)
	hud.add_theme_constant_override("shadow_offset_y", 2)
	add_child(alarm)
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = 22050
	var bytes := PackedByteArray()
	bytes.resize(4410)
	for i in 2205:
		bytes.encode_s16(i * 2, int(sin(float(i) * TAU * 880.0 / 22050.0) * 6500.0 * sin(PI * float(i) / 2205.0)))
	stream.data = bytes
	alarm.stream = stream

func _process(delta: float) -> void:
	elapsed += delta
	alarm_elapsed += delta
	if elapsed < 0.1:
		return
	elapsed = 0
	hud.visible = fence.enabled and not fence.get_meta("ui_dashboard_visible", false) and not fence.get_meta("ui_menu_visible", false)
	var viewport := get_viewport().get_visible_rect().size
	var banner_width := minf(520, viewport.x * 0.4)
	hud.position = Vector2((viewport.x - banner_width) * 0.5, 16)
	hud.size = Vector2(banner_width, 48)
	var summary := UI.summary(fence.config, fence.snapshot, fence.enabled)
	hud.text = summary.title + (" · 阻止越界" if fence.config.block else " · 仅预警") + "\n" + summary.detail
	var severity: int = fence.Geometry.severity(fence.distances, fence.config)
	var warning: bool = fence.enabled and severity > 0
	hud.modulate = UI.color(["安全", "接近", "触界", "越界"][severity]) if fence.snapshot.get("valid", false) else UI.INVALID
	var feedback := fence.get_node_or_null("../MachineFeedback")
	if warning and not get_tree().paused and alarm_elapsed > (0.25 if severity >= 2 else 0.8):
		alarm_elapsed = 0
		if feedback == null or not feedback.is_muted():
			alarm.play()
	drawing.visible = bool(fence.config.show) and (fence.enabled or c_preview())
	if not drawing.visible:
		return
	var mesh := ImmediateMesh.new()
	mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	var d: Transform3D = fence.datum()
	var c: Dictionary = fence.config
	for face in 4:
		var key: String = fence.Geometry.KEYS[face]
		var selected := selected_boundary() == key
		if not bool(c[key + "_on"]) and not selected:
			continue
		var state := UI.state(key, c, fence.snapshot) if fence.enabled else "关闭"
		var color := Color(UI.color(state), 0.8 if state in ["触界", "越界"] else 0.55)
		# Alarm colors always win over edit emphasis.
		if selected and state in ["关闭", "安全"]:
			color = Color(UI.FOCUS, 0.8)
		mesh.surface_set_color(color)
		if face == 0 and c.high_valid:
			wall(mesh, Vector3(d.origin.x, c.high, d.origin.z), Vector3.UP)
		elif face == 1 and c.deep_valid:
			wall(mesh, Vector3(d.origin.x, c.deep, d.origin.z), Vector3.UP)
		elif face == 2 and c.wall_valid:
			wall(mesh, c.wall_point, c.wall_normal)
		elif face == 3:
			if not UI.configured("angle", c): continue
			var forward: Vector3 = fence.forward()
			var span := fposmod(float(c.angle_end) - float(c.angle_start), 360.0)
			for i in 64:
				var a := deg_to_rad(float(c.angle_start) + span * float(i) / 64.0)
				var b := deg_to_rad(float(c.angle_start) + span * float(i + 1) / 64.0)
				line(mesh, d.origin + Basis(d.basis.y, -a) * forward * 8, d.origin + Basis(d.basis.y, -b) * forward * 8)
			for angle in [c.angle_start, c.angle_end]:
				line(mesh, d.origin, d.origin + Basis(d.basis.y, -deg_to_rad(float(angle))) * forward * 8)
			var measured: float = fence.snapshot.get("angle_deg", NAN)
			if is_finite(measured):
				mesh.surface_set_color(Color.WHITE)
				line(mesh, d.origin, d.origin + Basis(d.basis.y, -deg_to_rad(measured)) * forward * 8)
	if not fence.draft_wall.is_empty():
		mesh.surface_set_color(Color(UI.PREVIEW, 0.8))
		wall(mesh, fence.draft_wall.wall_point, fence.draft_wall.wall_normal)
	mesh.surface_set_color(Color.MAGENTA)
	for p in fence.markers:
		for axis in [Vector3.UP, Vector3.RIGHT, Vector3.FORWARD]:
			line(mesh, p - axis * 0.12, p + axis * 0.12)
	# Keep an empty boundary selection a valid ImmediateMesh.
	line(mesh, d.origin, d.origin)
	mesh.surface_end()
	drawing.mesh = mesh

func line(mesh: ImmediateMesh, a: Vector3, b: Vector3, width_px: float = 2.0) -> void:
	var tangent := (b - a).normalized()
	if tangent.is_zero_approx():
		tangent = Vector3.RIGHT
	mesh.surface_set_normal(tangent)
	for corner in [Vector2(0, -1), Vector2(1, -1), Vector2(1, 1), Vector2(0, -1), Vector2(1, 1), Vector2(0, 1)]:
		mesh.surface_set_uv(Vector2(corner.y, width_px))
		mesh.surface_add_vertex(a if corner.x == 0 else b)

func wall(mesh: ImmediateMesh, point: Vector3, normal: Vector3) -> void:
	var u := normal.cross(Vector3.UP).normalized()
	if u.length_squared() < 0.1:
		u = normal.cross(Vector3.RIGHT).normalized()
	var v := normal.cross(u).normalized()
	for i in range(-24, 25):
		var offset := float(i) * 0.5
		var width := 3.0 if i % 2 == 0 else 2.0
		line(mesh, point + u * offset - v * 12, point + u * offset + v * 12, width)
		line(mesh, point + v * offset - u * 12, point + v * offset + u * 12, width)

func c_preview() -> bool:
	var c: Dictionary = fence.config
	return c.high_on or c.deep_on or c.side_on or c.angle_on or not fence.draft_wall.is_empty() or not selected_boundary().is_empty()

func selected_boundary() -> String:
	if not fence.get_meta("ui_dashboard_visible", false): return ""
	return String(fence.get_meta("ui_selected", ""))
