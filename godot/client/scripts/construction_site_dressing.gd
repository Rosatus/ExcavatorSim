class_name ConstructionSiteDressing
extends Node3D

## Deterministic, disposable worksite composition shared by Terrain3D and the
## fallback renderer. Every child is visual-only; this node never creates a
## CollisionObject3D or writes the accepted terrain snapshot.

const PROFILE_VISIBILITY := {
	"test": [],
	"low": ["Primary"],
	"balanced": ["Primary", "Context"],
	"high": ["Primary", "Context", "Detail"],
}
const CATEGORY_KEYS := {
	"Primary": ["barriers", "stakes", "signs"],
	"Context": ["route_markers", "pipes"],
	"Detail": ["track_marks", "aggregate"],
}

@export var terrain_world_path := NodePath("../TerrainWorld")
@export var visual_quality_path := NodePath("../../VisualQualityController")
@export var profile := "balanced"

var _terrain_world: TerrainWorld
var _site_profile := ConstructionSiteTerrainProfile.new()
var _layout_identity := ""
var _world_generation := -1
var _cue_counts := {}
var _materials := {}
var _meshes := {}


func _ready() -> void:
	_terrain_world = get_node_or_null(terrain_world_path) as TerrainWorld
	var quality := get_node_or_null(visual_quality_path)
	if quality != null and quality.has_method("get_quality_snapshot"):
		var quality_snapshot := quality.call("get_quality_snapshot") as Dictionary
		var requested_profile := String(quality_snapshot.get("profile", profile))
		if PROFILE_VISIBILITY.has(requested_profile):
			profile = requested_profile
	if _terrain_world != null:
		_terrain_world.world_reset.connect(_on_world_reset)
	call_deferred("_rebuild_from_world")


func set_quality_profile(profile_name: String) -> bool:
	if not PROFILE_VISIBILITY.has(profile_name):
		return false
	profile = profile_name
	_apply_quality_visibility()
	return true


func get_status_snapshot() -> Dictionary:
	var visible_cues := 0
	var shadow_instances := 0
	for category in CATEGORY_KEYS:
		var root := get_node_or_null(category) as Node3D
		if root != null and root.visible:
			for key in CATEGORY_KEYS[category]:
				visible_cues += int(_cue_counts.get(key, 0))
			for geometry in root.find_children("*", "GeometryInstance3D", true, false):
				if (geometry as GeometryInstance3D).cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
					shadow_instances += 1
	return {
		"profile": profile,
		"layout_identity": _layout_identity,
		"world_generation": _world_generation,
		"cue_counts": _cue_counts.duplicate(true),
		"visible_cues": visible_cues,
		"shadow_instances": shadow_instances,
		"collision_objects": find_children("*", "CollisionObject3D", true, false).size(),
		"category_count": CATEGORY_KEYS.size(),
		"code_native": true,
	}


func _rebuild_from_world() -> void:
	if _terrain_world == null or _terrain_world.terrain_state == null:
		return
	var snapshot := _terrain_world.terrain_state.surface_snapshot()
	var maps := _site_profile.build_maps(snapshot)
	var layout := _site_profile.build_worksite_layout(maps)
	if maps.is_empty() or layout.is_empty():
		return
	_clear_visuals()
	_ensure_resources()
	for category in CATEGORY_KEYS:
		var category_root := Node3D.new()
		category_root.name = category
		add_child(category_root, true)
		for key in CATEGORY_KEYS[category]:
			var entries := layout.get(key, []) as Array
			_cue_counts[key] = entries.size()
			for index in entries.size():
				_add_cue(category_root, key, index, entries[index] as Dictionary)
	_layout_identity = _compute_layout_identity(layout, snapshot)
	_world_generation = int(snapshot.get("world_generation", -1))
	_apply_quality_visibility()


func _add_cue(parent: Node3D, kind: String, index: int, entry: Dictionary) -> void:
	var origin := entry["position"] as Vector3
	var yaw := float(entry.get("yaw", 0.0))
	var cue := Node3D.new()
	cue.name = "%s_%02d" % [kind, index]
	cue.position = origin
	cue.rotation.y = yaw
	parent.add_child(cue, true)
	match kind:
		"barriers":
			_add_mesh(cue, "Beam", _meshes["barrier_beam"], _materials["hazard_stripes"], Vector3(0.0, 0.82, 0.0))
			for side in [-1.0, 1.0]:
				_add_mesh(cue, "Foot", _meshes["barrier_foot"], _materials["rubber"], Vector3(side * 0.85, 0.06, 0.0))
				_add_mesh(cue, "Upright", _meshes["barrier_post"], _materials["steel"], Vector3(side * 0.85, 0.5, 0.0))
				_add_mesh(cue, "Reflector", _meshes["reflector"], _materials["safety_orange"], Vector3(side * 0.85, 1.05, 0.0))
		"stakes":
			_add_mesh(cue, "Stake", _meshes["stake"], _materials["stake_wood"], Vector3(0.0, 0.7, 0.0))
			_add_mesh(cue, "Flag", _meshes["flag"], _materials["safety_orange"], Vector3(0.02, 1.2, 0.0))
		"route_markers":
			_add_mesh(cue, "Base", _meshes["cone_base"], _materials["rubber"], Vector3(0, 0.035, 0))
			_add_mesh(cue, "Cone", _meshes["cone"], _materials["safety_orange"], Vector3(0.0, 0.38, 0.0))
			_add_mesh(cue, "ReflectiveBand", _meshes["cone_band"], _materials["safety_white"], Vector3(0.0, 0.40, 0.0))
		"track_marks":
			_add_mesh(cue, "Mark", _meshes["track_mark"], _materials["track_mark"], Vector3(0.0, 0.025, 0.0), false)
		"pipes":
			var pipe := _add_mesh(cue, "Pipe", _meshes["pipe"], _materials["concrete"], Vector3(0.0, 0.40, 0.0))
			pipe.rotation.x = PI * 0.5
		"aggregate":
			var aggregate := _add_mesh(cue, "Aggregate", _meshes["aggregate"], _materials["aggregate"], Vector3.ZERO)
			aggregate.rotation.y = float(index) * 2.39996
			aggregate.scale = Vector3(1.1 + float(index % 3) * 0.13, 0.8 + float(index % 2) * 0.2, 1.0)
		"signs":
			_add_mesh(cue, "Base", _meshes["sign_base"], _materials["rubber"], Vector3(0, 0.07, 0))
			_add_mesh(cue, "Pole", _meshes["sign_pole"], _materials["steel"], Vector3(0.0, 1.0, 0.0))
			_add_mesh(cue, "BoardFrame", _meshes["sign_board"], _materials["rubber"], Vector3(0.0, 1.85, 0.0))
			var face := _add_mesh(cue, "WarningFace", _meshes["sign_board"], _materials["safety_yellow"], Vector3(0.0, 1.85, 0.045))
			face.scale = Vector3(0.86, 0.86, 0.2)
			_add_mesh(cue, "WarningStroke", _meshes["warning_stroke"], _materials["rubber"], Vector3(0, 1.88, 0.065))
			_add_mesh(cue, "WarningDot", _meshes["warning_dot"], _materials["rubber"], Vector3(0, 1.65, 0.065))


func _add_mesh(parent: Node3D, node_name: String, mesh_value: Mesh, material: Material, offset: Vector3, cast_shadow := true) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh_value
	instance.material_override = material
	instance.position = offset
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if cast_shadow else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(instance, true)
	return instance


func _ensure_resources() -> void:
	if not _materials.is_empty():
		return
	_materials = {
		"safety_orange": _material(Color("e97819"), 0.72),
		"safety_white": _material(Color("e7e2d1"), 0.82),
		"stake_wood": _material(Color("75513a"), 0.95),
		"track_mark": _material(Color(0.12, 0.095, 0.075, 0.58), 1.0, true),
		"concrete": _material(Color("747875"), 0.93),
		"aggregate": _material(Color("6d665a"), 0.98),
		"steel": _material(Color("555d62"), 0.78),
		"rubber": _material(Color("25292b"), 0.94),
		"safety_yellow": _material(Color("efbd36"), 0.7),
		"hazard_stripes": _hazard_material(),
	}
	(_materials["steel"] as StandardMaterial3D).metallic = 0.65
	_meshes = {
		"barrier_beam": _box(Vector3(2.35, 0.30, 0.075)),
		"barrier_foot": _box(Vector3(0.42, 0.12, 0.68)),
		"barrier_post": _box(Vector3(0.065, 0.85, 0.065)),
		"reflector": _cylinder(0.07, 0.07, 12),
		"stake": _cylinder(0.045, 1.4, 8),
		"flag": _flag_mesh(),
		"cone": _cone(0.23, 0.62, 24),
		"cone_base": _box(Vector3(0.56, 0.07, 0.56)),
		"cone_band": _cone_band(),
		"track_mark": _box(Vector3(0.52, 0.025, 1.05)),
		"pipe": _tube_mesh(0.4, 0.30, 2.4, 24),
		"aggregate": _aggregate_mesh(),
		"sign_pole": _cylinder(0.055, 2.0, 10),
		"sign_base": _box(Vector3(0.65, 0.14, 0.55)),
		"sign_board": _sign_mesh(),
		"warning_stroke": _box(Vector3(0.075, 0.26, 0.015)),
		"warning_dot": _box(Vector3(0.075, 0.075, 0.015)),
	}


func _apply_quality_visibility() -> void:
	var visible_categories := PROFILE_VISIBILITY.get(profile, PROFILE_VISIBILITY["balanced"]) as Array
	for category in CATEGORY_KEYS:
		var root := get_node_or_null(category) as Node3D
		if root == null:
			continue
		root.visible = visible_categories.has(category)
		for geometry in root.find_children("*", "GeometryInstance3D", true, false):
			var instance := geometry as GeometryInstance3D
			var is_track_mark := instance.name == "Mark"
			instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if profile in ["test", "low"] or is_track_mark else GeometryInstance3D.SHADOW_CASTING_SETTING_ON


func _on_world_reset(_reset_generation: int) -> void:
	_rebuild_from_world()


func _clear_visuals() -> void:
	for child in get_children():
		child.free()
	_cue_counts.clear()


func _compute_layout_identity(layout: Dictionary, snapshot: Dictionary) -> String:
	var values := PackedStringArray([str(snapshot.get("seed", 0))])
	for key in ["barriers", "stakes", "route_markers", "track_marks", "pipes", "aggregate", "signs"]:
		for entry in layout.get(key, []):
			var entry_position := (entry as Dictionary)["position"] as Vector3
			values.append("%s:%.3f:%.3f:%.3f" % [key, entry_position.x, entry_position.y, entry_position.z])
	return "|".join(values).sha256_text()


func _material(color: Color, roughness: float, transparent := false) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = roughness
	material.metallic = 0.0
	if transparent:
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		material.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	return material


func _box(size: Vector3) -> BoxMesh:
	var mesh_value := BoxMesh.new()
	mesh_value.size = size
	return mesh_value


func _cylinder(radius: float, height: float, sides: int) -> CylinderMesh:
	var mesh_value := CylinderMesh.new()
	mesh_value.top_radius = radius
	mesh_value.bottom_radius = radius
	mesh_value.height = height
	mesh_value.radial_segments = sides
	return mesh_value


func _cone(radius: float, height: float, sides: int) -> CylinderMesh:
	var mesh_value := CylinderMesh.new()
	mesh_value.top_radius = 0.035
	mesh_value.bottom_radius = radius
	mesh_value.height = height
	mesh_value.radial_segments = sides
	return mesh_value


func _hazard_material() -> ShaderMaterial:
	var shader := Shader.new()
	shader.code = """shader_type spatial;
void fragment() {
	float stripe = step(0.5, fract(UV.x * 8.0 + UV.y * 0.65));
	ALBEDO = mix(vec3(0.88, 0.88, 0.78), vec3(0.88, 0.23, 0.035), stripe);
	ROUGHNESS = 0.72;
}
"""
	var material := ShaderMaterial.new()
	material.shader = shader
	return material


func _cone_band() -> CylinderMesh:
	var mesh_value := CylinderMesh.new()
	mesh_value.height = 0.14
	# Follow the orange taper, lifted only 2 mm to avoid coplanar flicker.
	mesh_value.bottom_radius = 0.035 + (0.69 - 0.33) / 0.62 * 0.195 + 0.002
	mesh_value.top_radius = 0.035 + (0.69 - 0.47) / 0.62 * 0.195 + 0.002
	mesh_value.radial_segments = 24
	return mesh_value


func _triangle(tool: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, normal := Vector3.ZERO) -> void:
	var face_normal := (b - a).cross(c - a).normalized()
	if normal != Vector3.ZERO and face_normal.dot(normal) < 0.0:
		var swapped := b
		b = c
		c = swapped
		face_normal = -face_normal
	# Godot front faces use clockwise winding. Retain the outward lighting
	# normal while reversing the mathematical cross-product vertex order.
	for point in [a, c, b]:
		tool.set_normal(face_normal if normal == Vector3.ZERO else normal)
		tool.add_vertex(point)


func _quad(tool: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, normal: Vector3) -> void:
	_triangle(tool, a, b, c, normal)
	_triangle(tool, a, c, d, normal)


func _tube_mesh(outer: float, inner: float, length_m: float, sides: int) -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	for index in sides:
		var a := TAU * float(index) / sides
		var b := TAU * float(index + 1) / sides
		var direction_a := Vector3(cos(a), 0, sin(a))
		var direction_b := Vector3(cos(b), 0, sin(b))
		var midpoint := (direction_a + direction_b).normalized()
		var end := Vector3.UP * length_m * 0.5
		_quad(tool, direction_a * outer - end, direction_b * outer - end,
			direction_b * outer + end, direction_a * outer + end, midpoint)
		_quad(tool, direction_a * inner - end, direction_b * inner - end,
			direction_b * inner + end, direction_a * inner + end, -midpoint)
		for sign_value in [-1.0, 1.0]:
			var offset: Vector3 = end * float(sign_value)
			_quad(tool, direction_a * outer + offset, direction_b * outer + offset,
				direction_b * inner + offset, direction_a * inner + offset, Vector3.UP * sign_value)
	return tool.commit()


func _flag_mesh() -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var a := Vector3(0, 0.12, 0)
	var b := Vector3(0, -0.12, 0)
	var tip := Vector3(0.38, 0.035, 0.035)
	_triangle(tool, a, b, tip)
	_triangle(tool, tip, b, a)
	return tool.commit()


func _sign_mesh() -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var corners := [Vector3(-0.6, -0.38, 0), Vector3(0.6, -0.38, 0), Vector3(0, 0.64, 0)]
	var depth := Vector3(0, 0, 0.025)
	_triangle(tool, corners[0] + depth, corners[1] + depth, corners[2] + depth, Vector3.BACK)
	_triangle(tool, corners[0] - depth, corners[1] - depth, corners[2] - depth, Vector3.FORWARD)
	for index in 3:
		var a: Vector3 = corners[index]
		var b: Vector3 = corners[(index + 1) % 3]
		_quad(tool, a - depth, b - depth, b + depth, a + depth, (a + b).normalized())
	return tool.commit()


func _aggregate_mesh() -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var top := Vector3(0.09, 0.56, -0.07)
	for index in 12:
		var a := TAU * float(index) / 12.0
		var b := TAU * float(index + 1) / 12.0
		var ra := 0.66 + 0.10 * sin(float(index) * 2.7)
		var rb := 0.66 + 0.10 * sin(float(index + 1) * 2.7)
		var lower_a := Vector3(cos(a) * ra, 0, sin(a) * ra)
		var lower_b := Vector3(cos(b) * rb, 0, sin(b) * rb)
		var upper_a := Vector3(cos(a) * ra * 0.58, 0.3 + 0.045 * sin(a * 3.0), sin(a) * ra * 0.58)
		var upper_b := Vector3(cos(b) * rb * 0.58, 0.3 + 0.045 * sin(b * 3.0), sin(b) * rb * 0.58)
		_triangle(tool, lower_a, upper_a, upper_b)
		_triangle(tool, lower_a, upper_b, lower_b)
		_triangle(tool, upper_a, top, upper_b)
	return tool.commit()
