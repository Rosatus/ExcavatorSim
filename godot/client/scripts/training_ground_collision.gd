extends Node3D

## Training-only static support derived from the surface currently displayed.
## Interior TerrainState and the editable voxel rectangle keep their own owners.
const VoxelZone = preload("res://scripts/voxel_work_zone_config.gd")
const FOUNDATION_SHADER = preload("res://assets/terrain/shaders/training_foundation.gdshader")
var _native_body: StaticBody3D
var _foundation_body: StaticBody3D
var _mode := "none"
var _native_presentation: Dictionary = {}


func _excluded(point: Vector2, snapshot: Dictionary) -> bool:
	var origin: Vector2 = snapshot["origin_xz"]
	var extent := Vector2(int(snapshot["columns"]) - 1, int(snapshot["rows"]) - 1) * float(snapshot["spacing_m"])
	return Rect2(origin, extent).has_point(point) or VoxelZone.owns_world_xz(point)


func _new_body(body_name: String) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = body_name
	body.collision_layer = 0
	body.collision_mask = 0
	add_child(body)
	return body


func _retire(body: StaticBody3D) -> void:
	if is_instance_valid(body):
		body.collision_layer = 0
		remove_child(body)
		body.queue_free()


func rebuild_native(snapshot: Dictionary, presentation: Dictionary) -> void:
	_native_presentation = presentation.duplicate()
	var body := _new_body("NativeExterior")
	var rows := int(presentation["rows"])
	var columns := int(presentation["columns"])
	var spacing := float(presentation["spacing_m"])
	var origin: Vector2 = presentation["origin_xz"]
	var surface: PackedFloat32Array = presentation["surface"]
	# Chunk the immutable exterior so broadphase need not inspect the whole site.
	for row_start in range(0, rows, 32):
		for column_start in range(0, columns, 32):
			var faces := PackedVector3Array()
			for row in range(row_start, mini(row_start + 32, rows)):
				for column in range(column_start, mini(column_start + 32, columns)):
					var center := origin + Vector2(column + 0.5, row + 0.5) * spacing
					if _excluded(center, snapshot):
						continue
					var a := _vertex(origin, spacing, row, column, rows, columns, surface)
					var b := _vertex(origin, spacing, row + 1, column, rows, columns, surface)
					var c := _vertex(origin, spacing, row, column + 1, rows, columns, surface)
					var d := _vertex(origin, spacing, row + 1, column + 1, rows, columns, surface)
					faces.append_array(PackedVector3Array([a, b, c, c, b, d]))
			if not faces.is_empty():
				var shape := ConcavePolygonShape3D.new()
				shape.backface_collision = true
				shape.set_faces(faces)
				var child := CollisionShape3D.new()
				child.shape = shape
				body.add_child(child)
	_retire(_native_body)
	_native_body = body
	_apply_mode()


## Logical edge vertices are shared by exterior triangles. Native incremental
## patches update those vertices only, not the padded context beyond them.
func update_native_boundary(snapshot: Dictionary) -> void:
	if _native_presentation.is_empty():
		return
	var dirty: Rect2i = snapshot.get("dirty_rect_with_halo", Rect2i())
	var columns := int(snapshot["columns"])
	var rows := int(snapshot["rows"])
	if dirty.position.x > 0 and dirty.position.y > 0 and dirty.end.x < columns and dirty.end.y < rows:
		return
	var origin: Vector2 = _native_presentation["origin_xz"]
	var spacing := float(_native_presentation["spacing_m"])
	var offset := Vector2i(((snapshot["origin_xz"] as Vector2) - origin) / spacing)
	var native_columns := int(_native_presentation["columns"])
	var heights: PackedFloat32Array = _native_presentation["surface"].duplicate()
	var logical: PackedFloat32Array = snapshot["surface"]
	for row in range(maxi(0, dirty.position.y), mini(rows, dirty.end.y)):
		for column in range(maxi(0, dirty.position.x), mini(columns, dirty.end.x)):
			if row == 0 or row == rows - 1 or column == 0 or column == columns - 1:
				heights[(row + offset.y) * native_columns + column + offset.x] = logical[row * columns + column]
	_native_presentation["surface"] = heights
	rebuild_native(snapshot, _native_presentation)


func _vertex(origin: Vector2, spacing: float, row: int, column: int, rows: int, columns: int, surface: PackedFloat32Array) -> Vector3:
	# The final native region occupies one sample interval beyond its last texel.
	return Vector3(origin.x + column * spacing, surface[mini(row, rows - 1) * columns + mini(column, columns - 1)], origin.y + row * spacing)


func use_native() -> void:
	_mode = "native"
	_apply_mode()


func use_foundation(snapshot: Dictionary, foundation: MeshInstance3D) -> void:
	_mode = "foundation"
	if not is_instance_valid(foundation) or not foundation.is_visible_in_tree() or not foundation.mesh is BoxMesh:
		disable()
		return
	var logical_origin: Vector2 = snapshot["origin_xz"]
	var logical_end := logical_origin + Vector2(int(snapshot["columns"]) - 1, int(snapshot["rows"]) - 1) * float(snapshot["spacing_m"])
	var material := foundation.material_override as ShaderMaterial
	if material == null or material.shader != FOUNDATION_SHADER:
		material = ShaderMaterial.new()
		material.shader = FOUNDATION_SHADER
		foundation.material_override = material
	material.set_shader_parameter("logical_rect", Vector4(logical_origin.x, logical_origin.y, logical_end.x, logical_end.y))
	material.set_shader_parameter("voxel_rect", Vector4(VoxelZone.MIN_WORLD.x, VoxelZone.MIN_WORLD.z, VoxelZone.MAX_WORLD.x, VoxelZone.MAX_WORLD.z))
	# Only rebuilt when switching presentation, never on ordinary soil revisions.
	if not is_instance_valid(_foundation_body):
		_foundation_body = _new_body("FoundationExterior")
		var box := foundation.mesh as BoxMesh
		var lower := foundation.position - box.size * 0.5
		var upper := foundation.position + box.size * 0.5
		var origin: Vector2 = snapshot["origin_xz"]
		var end := origin + Vector2(int(snapshot["columns"]) - 1, int(snapshot["rows"]) - 1) * float(snapshot["spacing_m"])
		var xs := [lower.x, upper.x]
		var zs := [lower.z, upper.z]
		for x in [origin.x, end.x, VoxelZone.MIN_WORLD.x, VoxelZone.MAX_WORLD.x]:
			if x > lower.x and x < upper.x and not xs.has(x):
				xs.append(x)
		for z in [origin.y, end.y, VoxelZone.MIN_WORLD.z, VoxelZone.MAX_WORLD.z]:
			if z > lower.z and z < upper.z and not zs.has(z):
				zs.append(z)
		xs.sort()
		zs.sort()
		for xi in range(xs.size() - 1):
			for zi in range(zs.size() - 1):
				var center := Vector2((float(xs[xi]) + float(xs[xi + 1])) * 0.5, (float(zs[zi]) + float(zs[zi + 1])) * 0.5)
				if _excluded(center, snapshot):
					continue
				var shape := BoxShape3D.new()
				shape.size = Vector3(float(xs[xi + 1]) - float(xs[xi]), box.size.y, float(zs[zi + 1]) - float(zs[zi]))
				var child := CollisionShape3D.new()
				child.shape = shape
				child.position = Vector3(center.x, foundation.position.y, center.y)
				_foundation_body.add_child(child)
	_apply_mode()


func disable() -> void:
	_mode = "none"
	_apply_mode()


func _apply_mode() -> void:
	if is_instance_valid(_native_body):
		_native_body.collision_layer = 1 if _mode == "native" else 0
	if is_instance_valid(_foundation_body):
		_foundation_body.collision_layer = 1 if _mode == "foundation" else 0


func owns_collider(collider: Node) -> bool:
	return (_mode == "native" and collider == _native_body) or (_mode == "foundation" and collider == _foundation_body)
