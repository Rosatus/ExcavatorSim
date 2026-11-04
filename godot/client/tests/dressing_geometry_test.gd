extends SceneTree

var failures: Array[String] = []


func _init() -> void:
	var dressing := ConstructionSiteDressing.new()
	dressing._ensure_resources()
	for category in dressing.CATEGORY_KEYS:
		var holder := Node3D.new()
		holder.name = category
		dressing.add_child(holder)
		for kind in dressing.CATEGORY_KEYS[category]:
			dressing._add_cue(holder, kind, 0, {"position": Vector3.ZERO, "yaw": 0.0})
			dressing._cue_counts[kind] = 1
	var pipe := dressing.get_node("Context/pipes_00/Pipe") as MeshInstance3D
	_check(pipe.mesh is ArrayMesh, "pipe has actual hollow wall mesh")
	var arrays := pipe.mesh.surface_get_arrays(0)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	_check(vertices.size() == 24 * 8 * 3, "pipe contains outer wall, inner wall and annular end faces")
	for index in range(0, vertices.size(), 3):
		var winding := (vertices[index + 1] - vertices[index]).cross(vertices[index + 2] - vertices[index]).normalized()
		_check(winding.dot(normals[index]) < -0.99, "pipe faces use Godot clockwise winding with outward normals")
	for vertex in vertices:
		var radius := Vector2(vertex.x, vertex.z).length()
		_check(radius >= 0.299 and radius <= 0.401, "pipe bore remains empty")
	_check(dressing.get_node("Primary/barriers_00").get_child_count() == 7, "barrier has connected posts, feet and reflectors")
	_check(dressing.get_node("Context/route_markers_00").has_node("ReflectiveBand"), "cone has reflective band")
	_check(dressing.get_node("Primary/signs_00").has_node("WarningStroke"), "sign carries geometry warning symbol")
	_check(dressing.find_children("*", "CollisionObject3D", true, false).is_empty(), "dressing remains visual only")
	_check(dressing._meshes["aggregate"] is ArrayMesh, "aggregate uses faceted mound rather than sphere")
	var profile := ConstructionSiteTerrainProfile.new()
	var layout := profile.build_worksite_layout(profile.build_maps(TerrainState.new().surface_snapshot()))
	var pipe_bounds: Array[AABB] = []
	for entry in layout["pipes"]:
		var position: Vector3 = entry["position"]
		_check(is_zero_approx(float(entry["yaw"])), "staged pipes align along Z")
		var bounds := AABB(position + Vector3(-0.4, 0, -1.2), Vector3(0.8, 0.8, 2.4))
		for previous in pipe_bounds:
			_check(not bounds.intersects(previous), "staged pipes do not intersect")
		_check(not bounds.intersects(VoxelWorkZoneConfig.world_bounds()), "pipes stay outside editable soil")
		_check(is_zero_approx(position.y), "pipes stand on the level apron")
		pipe_bounds.append(bounds)
	for mode in ["high", "balanced", "low", "test"]:
		_check(dressing.set_quality_profile(mode), "quality accepted")
		var visible_categories: Array = dressing.PROFILE_VISIBILITY[mode]
		for category in dressing.CATEGORY_KEYS:
			_check(dressing.get_node(category).visible == visible_categories.has(category), "quality category visibility retained")
		if mode in ["low", "test"]:
			for geometry in dressing.find_children("*", "GeometryInstance3D", true, false):
				_check(geometry.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "low/test suppress prop shadows")
	dressing.free()
	for failure in failures:
		push_error(failure)
	print("dressing_geometry_test: ", "PASS" if failures.is_empty() else "FAIL")
	quit(0 if failures.is_empty() else 1)


func _check(value: bool, message: String) -> void:
	if not value and not failures.has(message):
		failures.append(message)
