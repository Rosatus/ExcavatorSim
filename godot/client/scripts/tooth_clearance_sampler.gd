extends RefCounted
## Read-only surface query. Editable soil always wins over static collision.
const SurfaceSampler := preload("res://scripts/dtm_surface_sampler.gd")
var soil := SurfaceSampler.new()
var scene: Node3D
var queries := 0

func configure(root: Node3D) -> void:
	scene = root
	soil.zone = root.get_node_or_null("TerrainRoot/VoxelWorkZone") as VoxelWorkZone

func height_at(point: Vector3) -> float:
	queries += 1
	if not point.is_finite() or not is_instance_valid(scene) or not scene.is_inside_tree():
		return NAN
	var xz := Vector2(point.x, point.z)
	if is_instance_valid(soil.zone) and soil.zone.initialize_on_ready and soil.zone.layout.owns_world_xz(xz):
		# A missing/unloaded/reset voxel column must never fall back to old ground.
		return soil.height_at(xz)
	var query := PhysicsRayQueryParameters3D.create(
		Vector3(point.x, maxf(point.y + 64.0, 256.0), point.z),
		Vector3(point.x, minf(point.y - 128.0, -256.0), point.z), 1)
	query.collide_with_areas = false
	var excluded: Array[RID] = []
	for _attempt in 32:
		query.exclude = excluded
		var hit := scene.get_world_3d().direct_space_state.intersect_ray(query)
		if hit.is_empty():
			return NAN
		if accepts_static_hit(hit):
			var height: float = hit.position.y
			var deposits := scene.get_node_or_null("TerrainRoot/OffzoneSoilLayer")
			if deposits != null and deposits.has_method("measured_surface_height"):
				height = deposits.measured_surface_height(xz, height)
			return height
		excluded.append(hit.rid)
	return NAN

func accepts_static_hit(hit: Dictionary) -> bool:
	var collider := hit.get("collider") as Node
	var ground := scene.get_node_or_null("StaticMap/Ground")
	if ground is Terrain3D and ground.collision != null and hit.get("rid", RID()) == ground.collision.get_rid():
		return true
	if is_instance_valid(collider):
		# Immutable voxel support apron lies outside the editable rectangle.
		# Its live generation/readiness must still own the hit.
		if is_instance_valid(soil.zone) and collider == soil.zone.terrain:
			return soil.zone.is_support_ready_at(hit.position)
		if ground != null and (collider == ground or ground.is_ancestor_of(collider)):
			return true
		var exterior := scene.get_node_or_null("TerrainRoot/TerrainWorld/TrainingGroundCollision")
		if exterior != null and exterior.owns_collider(collider):
			return true
		var terrain_collider := scene.get_node_or_null("TerrainRoot/TerrainCollider") as TerrainCollider
		if terrain_collider != null and terrain_collider.enabled and not terrain_collider.is_stale and terrain_collider.is_ancestor_of(collider):
			return true
		# Explicit authored road membership; never infer ground from a generic
		# StaticBody or a name containing 'ground' (buildings have those too).
		var map := scene.get_node_or_null("StaticMap")
		var current := collider
		while current != null and current != map:
			if current.get_parent() == map and String(current.name).begins_with("SplineMeshComponent_") and "#road_" in String(current.name):
				return true
			current = current.get_parent()
	return false

static func reading(tooth: Vector3, height: float) -> Dictionary:
	if not tooth.is_finite() or not is_finite(height):
		return {"valid": false, "reason": "无有效地表"}
	var distance := tooth.y - height
	return {"valid": true, "tooth": tooth, "surface": Vector3(tooth.x, height, tooth.z),
		"distance": distance, "state": "入土" if distance < -0.005 else ("贴地" if absf(distance) < 0.005 else "离地")}
