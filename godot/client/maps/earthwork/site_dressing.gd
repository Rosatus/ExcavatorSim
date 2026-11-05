extends Node3D

## Visual cues only. Roads are projected decals so cutting their soil cannot
## leave a rigid road mesh or collider suspended above the excavation.
const Profile = preload("res://scripts/earthwork_terrain_profile.gd")
const GroundProfile = preload("res://maps/earthwork/ground_runtime.gd")

var _dark: StandardMaterial3D
var _yellow: StandardMaterial3D


func _ready() -> void:
	_dark = _material(Color(0.075, 0.085, 0.085))
	_yellow = _material(Color(0.92, 0.69, 0.08))
	_build_roads()
	_build_perimeter()
	_add_sign("SiteSign", Vector3(-36.5, 0, -32), "土方工地 · 修坡场\n坡脚作业区 / 坡顶通道 →", 0.0)
	_add_sign("RampSign", Vector3(-27, 0, 29.5), "坡顶通道 →\n道路宽 6 m", 0.0)
	_add_sign("SlopeWestSign", Vector3(-16, 0, -21), "修坡段 A\n目标坡比 1 : 1.5", 0.0)
	_add_sign("SlopeEastSign", Vector3(9, 0, -23), "修坡段 B\n目标坡比 1 : 2", 0.0)
	_add_sign("SlopeNorthSign", Vector3(-17, 0, 16), "修坡段 C · 北侧\n目标坡比 1 : 1", 0.0)
	_add_sign("SlopeWestFaceSign", Vector3(-28.7, 0, -7), "修坡段 D · 西侧\n目标坡比 1 : 1.25", PI * 0.5)
	_add_sign("SlopeEastFaceSign", Vector3(36, 0, -3), "修坡段 E · 东侧\n目标坡比 1 : 1.75", -PI * 0.5)
	_add_sign("BoundarySign", Vector3(44, 0, -34), "中央体素作业区\n黄线外为固定地形", -PI * 0.5)


func _build_roads() -> void:
	var image := Image.create(64, 64, false, Image.FORMAT_RGBA8)
	for y in 64:
		for x in 64:
			var edge := minf(float(x), 63.0 - float(x)) / 5.0
			var grain := 0.82 + 0.18 * float((x * 17 + y * 31) % 13) / 12.0
			image.set_pixel(x, y, Color(0.45 * grain, 0.36 * grain, 0.25 * grain, clampf(edge, 0, 1) * 0.5))
	var texture := ImageTexture.create_from_image(image)
	var points: Array[Vector3] = Profile.route_points()
	# A second flat route runs along the south-facing grading sections.
	var toe_points: Array[Vector3] = [Vector3(-33, 0, -27), Vector3(25, 0, -27)]
	for route in [points, toe_points]:
		for index in range(route.size() - 1):
			var start: Vector3 = route[index]
			var finish: Vector3 = route[index + 1]
			var direction := finish - start
			var length_xz := Vector2(direction.x, direction.z).length()
			if length_xz < 0.1:
				continue
			var road := Decal.new()
			road.name = "CompactedRoad"
			road.position = (start + finish) * 0.5
			road.rotation.y = atan2(direction.x, direction.z)
			road.size = Vector3(6.0, 16.0, length_xz + 0.35)
			road.cull_mask = Profile.ROAD_DECAL_RECEIVER_LAYER
			road.texture_albedo = texture
			road.albedo_mix = 0.7
			road.normal_fade = 0.7
			road.distance_fade_enabled = true
			road.distance_fade_begin = 120.0
			road.distance_fade_length = 40.0
			$Dressing.add_child(road, true)


func _build_perimeter() -> void:
	# All boundary paint sits on the immutable exterior, never on editable soil.
	for side in [-1.0, 1.0]:
		for axis in 2:
			var stripe := BoxMesh.new()
			stripe.size = Vector3(80, 0.012, 0.12) if axis == 0 else Vector3(0.12, 0.012, 80)
			var point := Vector3(0, 0.012, side * 40.6) if axis == 0 else Vector3(side * 40.6, 0.012, 0)
			_add_mesh($Dressing, "WorkBoundary", stripe, _yellow, point)


func _add_sign(node_name: String, point: Vector3, text: String, yaw: float) -> void:
	var cue := Node3D.new()
	cue.name = node_name
	cue.position = point
	cue.position.y = GroundProfile.surface_height_m(point.x, point.z)
	cue.rotation.y = yaw
	$Dressing.add_child(cue)
	var pole := CylinderMesh.new()
	pole.top_radius = 0.045
	pole.bottom_radius = 0.045
	pole.height = 2.0
	_add_mesh(cue, "Pole", pole, _dark, Vector3(0, 1.0, 0))
	var board := BoxMesh.new()
	board.size = Vector3(2.8, 1.0, 0.08)
	_add_mesh(cue, "Board", board, _yellow, Vector3(0, 1.8, 0))
	for side in [-1.0, 1.0]:
		var label := Label3D.new()
		# Reversing the face also reverses its local horizontal axis. Keep the
		# direction in world space consistent when the sign is read from behind.
		label.text = text if side > 0 else text.replace("→", "←")
		label.font_size = 48
		label.pixel_size = 0.004
		label.modulate = Color(0.06, 0.065, 0.055)
		label.outline_size = 0
		label.position = Vector3(0, 1.8, side * 0.05)
		label.rotation.y = 0.0 if side > 0 else PI
		cue.add_child(label)


func _material(color: Color) -> StandardMaterial3D:
	var value := StandardMaterial3D.new()
	value.albedo_color = color
	value.roughness = 0.92
	return value


func _add_mesh(parent: Node3D, node_name: String, mesh: Mesh, material_value: Material, point: Vector3) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh
	instance.material_override = material_value
	instance.position = point
	instance.visibility_range_end = 180.0
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(instance, true)
	return instance
