class_name VoxelWorkZone
extends Node3D

signal earthform_derivative_ready(field_id: int, revision: int, collision: bool)

var layout := preload("res://scripts/voxel_zone_layout.gd").new()

const WorkZoneConfig = preload("res://scripts/voxel_work_zone_config.gd")
const SUPPORT_APRON_M := 1.0
const CollisionReadiness = preload("res://scripts/voxel_collision_readiness.gd")
const EarthworkProfile = preload("res://scripts/earthwork_terrain_profile.gd")

## Runtime owner of the finite Voxel Tools terrain instance. Excavation policy
## deliberately lives elsewhere; this class owns only module resources,
## coordinate configuration, derivative readiness and reset/teardown.
@export_range(0.1, 0.25, 0.005) var voxel_scale_m := WorkZoneConfig.DEFAULT_VOXEL_SCALE_M
@export var initialize_on_ready := true
## Depth of the designed starter foundation pit (approach-side half). 0 keeps
## the initial soil level with the surrounding grade.
@export_range(0.0, 5.0, 0.1) var starter_pit_depth_m := 0.0
## When true the starter pit occupies the -X half of the zone instead of -Z.
@export var starter_pit_axis_x := false
@export var terrain_profile: StringName = &"pit"
## Applied only when rebuilding the generation; live generator instances are immutable.
@export var earthwork_roughness_enabled := true
@export var collision_viewer_target_path := NodePath("../../ChassisMotionRoot")

var terrain: VoxelTerrain
var _generator: VoxelGeneratorScript
var zone_viewer: VoxelViewer
var collision_viewer: VoxelViewer
var readiness := CollisionReadiness.new()
var initial_ticket: Dictionary = {}
var latest_ticket: Dictionary = {}
var last_error := ""
var reset_count := 0
var earthform_rulers: Array[Array] = []
var last_earthform: RefCounted
var _earthform_receipts: Array[Dictionary] = []
var _earthform_sampler: RefCounted


func _ready() -> void:
	if initialize_on_ready:
		build_runtime()


func _physics_process(_delta: float) -> void:
	var viewer_target := get_node_or_null(collision_viewer_target_path) as Node3D
	if collision_viewer != null and viewer_target != null:
		collision_viewer.global_position = viewer_target.global_position
	poll_surface_readiness()


func poll_surface_readiness() -> void:
	if not _earthform_receipts.is_empty():
		_poll_earthform_collisions()
	if terrain == null or initial_ticket.is_empty() or readiness.is_ready(initial_ticket):
		return
	if terrain.is_area_meshed(initial_ticket["area_voxels"] as AABB):
		readiness.mark_meshed(initial_ticket)
		var probe := layout.ORIGIN_WORLD
		_try_acknowledge_surface(initial_ticket, probe)


func build_runtime() -> bool:
	last_error = ""
	if terrain != null or zone_viewer != null or collision_viewer != null:
		_teardown_runtime()
	if not _module_contract_available():
		last_error = "Voxel Tools 1.7 classes are unavailable"
		return false
	layout.terrain_profile = terrain_profile
	layout.earthwork_roughness_enabled = earthwork_roughness_enabled
	layout.formed_surface_heights.clear()
	layout.formed_surface_bounds = Rect2i()
	layout.formed_surface_scale_m = voxel_scale_m
	earthform_rulers.clear()
	last_earthform = null
	_earthform_receipts.clear()

	var format := VoxelFormat.new()
	format.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	_generator = preload("res://scripts/voxel_pit_generator.gd").new()
	_generator.scale_m = voxel_scale_m
	_generator.half_size = Vector2(layout.SIZE_WORLD_M.x, layout.SIZE_WORLD_M.z) * 0.5
	_generator.depth_m = starter_pit_depth_m
	_generator.pit_on_x_half = starter_pit_axis_x
	_generator.terrain_profile = terrain_profile
	_generator.earthwork_roughness_enabled = earthwork_roughness_enabled
	var generator := _generator
	# Native block bounds round outward. Generate a finite apron under hard
	# ground and clip its presentation to the exact semantic rectangle.
	# Terrain3D heightmap holes also remove neighboring collision triangles.
	# A hidden, immutable one-metre apron bridges that native grid seam.
	generator.apron_m = SUPPORT_APRON_M
	var mesher := VoxelMesherTransvoxel.new()
	mesher.texturing_mode = VoxelMesherTransvoxel.TEXTURES_NONE
	mesher.transitions_enabled = false

	terrain = VoxelTerrain.new()
	terrain.name = "VoxelTerrain"
	# Construction runs inside the paused operator menu. Native mesh and
	# collider tasks still need the terrain's notifications to publish edits.
	terrain.process_mode = Node.PROCESS_MODE_ALWAYS
	terrain.transform = layout.terrain_transform(voxel_scale_m)
	terrain.format = format
	terrain.generator = generator
	terrain.mesher = mesher
	terrain.bounds = layout.voxel_bounds(voxel_scale_m).grow(ceilf(generator.apron_m / voxel_scale_m) + 1.0)
	terrain.mesh_block_size = WorkZoneConfig.MESH_BLOCK_SIZE_VOXELS
	terrain.max_view_distance = ceili(maxf(layout.SIZE_WORLD_M.x, layout.SIZE_WORLD_M.z) / voxel_scale_m)
	terrain.generate_collisions = true
	terrain.collision_layer = WorkZoneConfig.TERRAIN_COLLISION_LAYER
	terrain.collision_mask = WorkZoneConfig.TERRAIN_COLLISION_MASK
	if terrain_profile == &"earthwork":
		terrain.render_layers_mask |= EarthworkProfile.ROAD_DECAL_RECEIVER_LAYER
	terrain.material_override = _make_soil_material()
	add_child(terrain)

	zone_viewer = VoxelViewer.new()
	zone_viewer.name = "ZoneViewer"
	zone_viewer.position = layout.ORIGIN_WORLD
	zone_viewer.view_distance = terrain.max_view_distance
	var vertical_extent := maxf(layout.MAX_WORLD.y - layout.ORIGIN_WORLD.y, layout.ORIGIN_WORLD.y - layout.MIN_WORLD.y)
	zone_viewer.view_distance_vertical_ratio = maxf(0.4, vertical_extent / (zone_viewer.view_distance * voxel_scale_m))
	zone_viewer.requires_visuals = true
	zone_viewer.requires_collisions = true
	add_child(zone_viewer)

	collision_viewer = VoxelViewer.new()
	collision_viewer.name = "ChassisCollisionViewer"
	collision_viewer.position = layout.ORIGIN_WORLD
	collision_viewer.view_distance = ceili(12.0 / voxel_scale_m)
	collision_viewer.view_distance_vertical_ratio = 0.5
	collision_viewer.requires_visuals = false
	collision_viewer.requires_collisions = true
	add_child(collision_viewer)

	initial_ticket = readiness.issue(support_voxel_bounds(), &"initial_surface")
	latest_ticket = initial_ticket
	return true


func reset_zone() -> bool:
	readiness.reset()
	reset_count += 1
	return build_runtime()


func issue_edit_ticket(area_voxels: AABB, purpose: StringName = &"edit") -> Dictionary:
	latest_ticket = readiness.issue(area_voxels, purpose)
	return latest_ticket


func poll_ticket_meshed(ticket: Dictionary) -> bool:
	if terrain == null or ticket.is_empty():
		return false
	if not terrain.is_area_meshed(ticket["area_voxels"] as AABB):
		return false
	return readiness.mark_meshed(ticket)


func acknowledge_ticket_query(ticket: Dictionary) -> bool:
	return readiness.acknowledge_query(ticket)


func retire_ticket(ticket: Dictionary, reason: StringName) -> bool:
	return readiness.retire(ticket, reason)


func get_ticket_status(ticket: Dictionary) -> Dictionary:
	return readiness.status(ticket)


func support_voxel_bounds() -> AABB:
	var bounds: AABB = layout.voxel_bounds(voxel_scale_m)
	var apron := Vector3(SUPPORT_APRON_M / voxel_scale_m, 0.0, SUPPORT_APRON_M / voxel_scale_m)
	return AABB(bounds.position - apron, bounds.size + apron * 2.0)


func is_support_ready_at(world_position: Vector3) -> bool:
	# Apron is immutable physical ground outside the semantic soil rectangle.
	# Check its own block readiness; never borrow a clamped interior receipt.
	var minimum: Vector3 = layout.MIN_WORLD
	var maximum: Vector3 = layout.MAX_WORLD
	return world_position.x >= minimum.x - SUPPORT_APRON_M \
		and world_position.x < maximum.x + SUPPORT_APRON_M \
		and world_position.z >= minimum.z - SUPPORT_APRON_M \
		and world_position.z < maximum.z + SUPPORT_APRON_M \
		and readiness.is_point_ready(layout.world_to_voxel(world_position, voxel_scale_m))


func get_voxel_tool() -> VoxelTool:
	return terrain.get_voxel_tool() if terrain != null else null


## Spawn admission checks actual collision coverage, not just a mesh receipt
## or the zone-centre probe. The fixed margin covers every maintained chassis.
func is_spawn_support_ready(world_position: Vector3, margin_m: float = 6.0) -> bool:
	if not initialize_on_ready:
		return true
	var lower := Vector2(maxf(world_position.x - margin_m, layout.MIN_WORLD.x - SUPPORT_APRON_M + 0.05),
		maxf(world_position.z - margin_m, layout.MIN_WORLD.z - SUPPORT_APRON_M + 0.05))
	var upper := Vector2(minf(world_position.x + margin_m, layout.MAX_WORLD.x + SUPPORT_APRON_M - 0.05),
		minf(world_position.z + margin_m, layout.MAX_WORLD.z + SUPPORT_APRON_M - 0.05))
	if lower.x >= upper.x or lower.y >= upper.y:
		return true
	if terrain == null or not is_inside_tree() or not terrain.is_inside_tree() \
			or not readiness.is_ready(initial_ticket):
		return false
	# Sample no farther apart than half a native mesh block (at most 1 m).
	var spacing := minf(1.0, voxel_scale_m * WorkZoneConfig.MESH_BLOCK_SIZE_VOXELS * 0.5)
	var x_steps := maxi(1, ceili((upper.x - lower.x) / spacing))
	var z_steps := maxi(1, ceili((upper.y - lower.y) / spacing))
	for x_index in range(x_steps + 1):
		for z_index in range(z_steps + 1):
			var point := Vector3(lerpf(lower.x, upper.x, float(x_index) / x_steps),
				layout.INITIAL_SURFACE_Y, lerpf(lower.y, upper.y, float(z_index) / z_steps))
			if not _spawn_collision_present(point):
				return false
	return true


func _spawn_collision_present(point: Vector3) -> bool:
	var local_point := point - layout.ORIGIN_WORLD
	var expected_y: float = layout.INITIAL_SURFACE_Y + _generator.surface_height_m(local_point.x, local_point.z)
	if not layout.formed_surface_heights.is_empty():
		expected_y = layout.formed_height_at(Vector2(point.x, point.z), expected_y)
	return _collision_matches(point, expected_y, 0.15)


func _collision_matches(point: Vector3, expected_y: float, tolerance: float) -> bool:
	var query := PhysicsRayQueryParameters3D.create(
		Vector3(point.x, layout.MAX_WORLD.y + 1.0, point.z),
		Vector3(point.x, layout.MIN_WORLD.y - 1.0, point.z),
		WorkZoneConfig.TERRAIN_COLLISION_LAYER)
	query.collide_with_areas = false
	var excluded: Array[RID] = []
	# Props can overlap the soil. Their collision must not certify a missing
	# voxel block; continue below them until this generation's terrain is hit.
	for _attempt in 32:
		query.exclude = excluded
		var hit := get_world_3d().direct_space_state.intersect_ray(query)
		if hit.is_empty():
			return false
		if hit.get("collider") == terrain:
			return absf(float(hit.position.y) - expected_y) <= tolerance
		excluded.append(hit.rid)
	return false


func track_earthform_collision(area: AABB, probe: Vector2, field_id: int, revision: int) -> void:
	if _earthform_sampler == null:
		_earthform_sampler = preload("res://scripts/dtm_surface_sampler.gd").new()
		_earthform_sampler.zone = self
	var ticket := issue_edit_ticket(area, &"earthform")
	_earthform_receipts.append({"ticket": ticket, "probe": probe, "field": field_id,
		"revision": revision, "meshed": false, "frame": Engine.get_physics_frames()})


func _poll_earthform_collisions() -> void:
	for i in range(_earthform_receipts.size() - 1, -1, -1):
		var row := _earthform_receipts[i]
		var ticket: Dictionary = row.ticket
		if not readiness.is_current(ticket):
			_earthform_receipts.remove_at(i)
			continue
		if Engine.get_physics_frames() - int(row.frame) > 600:
			retire_ticket(ticket, &"earthform_timeout")
			_earthform_receipts.remove_at(i)
			continue
		if not row.meshed:
			if poll_ticket_meshed(ticket):
				row.meshed = true
				earthform_derivative_ready.emit(row.field, row.revision, false)
			continue
		var point: Vector2 = row.probe
		var expected: float = _earthform_sampler.height_at(point)
		if is_finite(expected) and _collision_matches(Vector3(point.x, expected, point.y), expected, voxel_scale_m * 0.75):
			if acknowledge_ticket_query(ticket):
				earthform_derivative_ready.emit(row.field, row.revision, true)
				_earthform_receipts.remove_at(i)


## Slope-cut preview sink: pushes the analytic profile into the bounded-soil
## material so the real terrain surface itself marks the soil a confirmed pass
## removes. Pure presentation — no voxel data is touched. Unknown keys are
## ignored by the shader so callers can pass the whole pack verbatim.
func set_cut_preview(uniforms: Dictionary) -> void:
	var material := (terrain.material_override as ShaderMaterial) if terrain != null else null
	if material == null:
		return
	for key in uniforms:
		material.set_shader_parameter(String(key), uniforms[key])


func clear_cut_preview() -> void:
	set_cut_preview({"cut_mode": 0})


func get_status_snapshot() -> Dictionary:
	return {
		"generation": readiness.generation,
		"revision": readiness.revision,
		"voxel_scale_m": voxel_scale_m,
		"world_bounds": layout.world_bounds(),
		"voxel_bounds": layout.voxel_bounds(voxel_scale_m),
		"initial_readiness": readiness.status(initial_ticket),
		"readiness": readiness.get_status_snapshot(),
		"statistics": terrain.get_statistics() if terrain != null else {},
		"reset_count": reset_count,
		"last_error": last_error,
	}


func _try_acknowledge_surface(ticket: Dictionary, world_position: Vector3) -> bool:
	if not is_inside_tree() or get_world_3d() == null:
		return false
	# Use the current generator and finite layout bounds: tall soil platforms
	# and elevated map datums cannot be certified by the old fixed +2/-3 ray.
	# The same query rejects overlapping props and retired terrain identities.
	if not _spawn_collision_present(world_position):
		return false
	return readiness.acknowledge_query(ticket)


func _teardown_runtime() -> void:
	# Unregister the old native volume in the same main-thread turn as its viewers.
	# A detached, queued terrain can still receive completed mesh/collider jobs.
	if zone_viewer != null:
		zone_viewer.free()
		zone_viewer = null
	if collision_viewer != null:
		collision_viewer.free()
		collision_viewer = null
	if terrain != null:
		terrain.free()
		terrain = null
	_generator = null
	initial_ticket = {}
	latest_ticket = {}


func _make_soil_material() -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = preload("res://assets/terrain/shaders/voxel_soil_bounded.gdshader")
	var visuals = preload("res://scripts/soil_visual_resources.gd")
	material.set_shader_parameter("texture_albedo", visuals.ALBEDO)
	material.set_shader_parameter("texture_normal", visuals.NORMAL_ROUGHNESS)
	material.set_shader_parameter("soil_bounds", Vector4(layout.MIN_WORLD.x, layout.MIN_WORLD.z, layout.MAX_WORLD.x, layout.MAX_WORLD.z))
	material.set_shader_parameter("initial_surface_y", layout.INITIAL_SURFACE_Y)
	return material


func _module_contract_available() -> bool:
	return ClassDB.class_exists(&"VoxelTerrain") \
		and ClassDB.class_exists(&"VoxelGeneratorFlat") \
		and ClassDB.class_exists(&"VoxelMesherTransvoxel") \
		and ClassDB.class_exists(&"VoxelViewer")
