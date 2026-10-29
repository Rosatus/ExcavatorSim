extends Node3D
var fence: Node
var drawing := MeshInstance3D.new()
var hud := Label.new()
var alarm := AudioStreamPlayer.new()
var elapsed := 0.0
var alarm_elapsed := 0.0

func _ready() -> void:
	add_child(drawing)
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.vertex_color_use_as_albedo = true
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	drawing.material_override = material
	var canvas := CanvasLayer.new()
	add_child(canvas)
	canvas.add_child(hud)
	hud.position = Vector2(20, 110)
	hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_theme_font_size_override("font_size", 22)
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
	hud.visible = fence.enabled
	hud.text = fence.runtime_message if fence.enabled else ""
	var nearest: float = minf(fence.distances.x, minf(fence.distances.y, fence.distances.z))
	var warning: bool = fence.enabled and nearest <= float(fence.config.warning)
	hud.modulate = Color.ORANGE_RED if nearest <= 0.002 else (Color.YELLOW if warning else Color.WHITE)
	var feedback := fence.get_node_or_null("../MachineFeedback")
	if warning and not get_tree().paused and alarm_elapsed > (0.25 if nearest <= 0.002 else 0.8):
		alarm_elapsed = 0
		if feedback == null or not feedback.is_muted():
			alarm.play()
	drawing.visible = bool(fence.config.show) and (fence.enabled or not fence.markers.is_empty() or not fence.draft_wall.is_empty())
	if not drawing.visible:
		return
	var mesh := ImmediateMesh.new()
	mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	var d: Transform3D = fence.datum()
	var c: Dictionary = fence.config
	var radius := float(c.radius) if int(c.scheme) == 0 else 12.0
	for face in 3:
		if not bool(c[["high_on", "deep_on", "side_on"][face]]):
			continue
		var distance: float = fence.distances[face]
		var color := Color(0.3, 0.8, 1, 0.3)
		if fence.enabled and distance <= float(c.warning):
			color = Color(1, 0.2, 0.1, 0.95) if distance <= 0.002 else Color(1, 0.8, 0.1, 0.8)
		mesh.surface_set_color(color)
		if face == 2 and int(c.scheme) == 1:
			if c.wall_valid:
				wall(mesh, c.wall_point, c.wall_normal)
			continue
		for i in 64:
			var a := TAU * float(i) / 64
			var b := TAU * float(i + 1) / 64
			if face < 2:
				var height := float(c.high) if face == 0 else -float(c.deep)
				line(mesh, d * Vector3(cos(a) * radius, height, sin(a) * radius), d * Vector3(cos(b) * radius, height, sin(b) * radius))
				if i % 8 == 0:
					line(mesh, d * Vector3(0, height, 0), d * Vector3(cos(a) * radius, height, sin(a) * radius))
			else:
				line(mesh, d * Vector3(cos(a) * radius, -float(c.deep), sin(a) * radius), d * Vector3(cos(a) * radius, float(c.high), sin(a) * radius))
	if not fence.draft_wall.is_empty():
		mesh.surface_set_color(Color(0.8, 0.4, 1, 0.8))
		wall(mesh, fence.draft_wall.wall_point, fence.draft_wall.wall_normal)
	mesh.surface_set_color(Color.MAGENTA)
	for p in fence.markers:
		for axis in [Vector3.UP, Vector3.RIGHT, Vector3.FORWARD]:
			line(mesh, p - axis * 0.12, p + axis * 0.12)
	if not fence.first_sample.is_empty():
		var reference: Variant = fence.reference_point()
		if reference is Vector3:
			for axis in [Vector3.UP, Vector3.RIGHT, Vector3.FORWARD]:
				line(mesh, reference - axis * 0.15, reference + axis * 0.15)
	# Keep an empty boundary selection a valid ImmediateMesh.
	line(mesh, d.origin, d.origin)
	mesh.surface_end()
	drawing.mesh = mesh

func line(mesh: ImmediateMesh, a: Vector3, b: Vector3) -> void:
	mesh.surface_add_vertex(a)
	mesh.surface_add_vertex(b)

func wall(mesh: ImmediateMesh, point: Vector3, normal: Vector3) -> void:
	var u := normal.cross(Vector3.UP).normalized()
	if u.length_squared() < 0.1:
		u = normal.cross(Vector3.RIGHT).normalized()
	var v := normal.cross(u).normalized()
	for i in range(-12, 13):
		line(mesh, point + u * i - v * 12, point + u * i + v * 12)
		line(mesh, point + v * i - u * 12, point + v * i + u * 12)
