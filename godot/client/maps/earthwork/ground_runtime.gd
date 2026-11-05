extends Terrain3D

## Independent native exterior. The host enables its hole before tree entry;
## standalone scene previews show the designed surface without requiring voxels.
const Profile = preload("res://scripts/earthwork_terrain_profile.gd")
const HALF_EXTENT_M := 200.0
const VOXEL_HALF_EXTENT_M := 40.0
const REGION_SAMPLES := 256

var excavation_enabled := false


func _ready() -> void:
	render_layers |= Profile.ROAD_DECAL_RECEIVER_LAYER
	# Resources are instance-local: changing the seam cannot alter training.
	material = preload("res://assets/terrain/terrain3d_worksite_material.tres").duplicate(true)
	material.set_shader_param("voxel_seam_rect", Vector4(-40, -40, 40, 40)
		if excavation_enabled else Vector4.ZERO)
	for region_z in range(-1, 1):
		for region_x in range(-1, 1):
			_import_region(region_x, region_z)
	data.calc_height_range(true)
	# Native collision exists only after entering the tree. Rebuild after all
	# control holes are imported; otherwise the former central plane survives.
	collision.set_mode(3)
	collision.layer = 1
	collision.mask = 1
	collision.update()


func _import_region(region_x: int, region_z: int) -> void:
	var heights := PackedByteArray()
	var controls := PackedByteArray()
	heights.resize(REGION_SAMPLES * REGION_SAMPLES * 4)
	controls.resize(heights.size())
	for z in REGION_SAMPLES:
		for x in REGION_SAMPLES:
			var world_x := float(region_x * REGION_SAMPLES + x)
			var world_z := float(region_z * REGION_SAMPLES + z)
			var byte_offset := (z * REGION_SAMPLES + x) * 4
			heights.encode_float(byte_offset, surface_height_m(world_x, world_z))
			# Keep outer padding as native holes, not a hidden collision shelf.
			var outside := absf(world_x) > HALF_EXTENT_M or absf(world_z) > HALF_EXTENT_M
			# Adjacent native triangles expand this hole to the semantic edge.
			# The immutable voxel collision apron bridges that one-metre grid.
			var inside := absf(world_x) < VOXEL_HALF_EXTENT_M and absf(world_z) < VOXEL_HALF_EXTENT_M
			if outside or (excavation_enabled and inside):
				controls.encode_u32(byte_offset, 4)
	var height_map := Image.create_from_data(REGION_SAMPLES, REGION_SAMPLES, false, Image.FORMAT_RF, heights)
	var control_map := Image.create_from_data(REGION_SAMPLES, REGION_SAMPLES, false, Image.FORMAT_RF, controls)
	data.import_images([height_map, control_map, null], Vector3(region_x * REGION_SAMPLES, 0, region_z * REGION_SAMPLES))


static func surface_height_m(x: float, z: float) -> float:
	if absf(x) <= VOXEL_HALF_EXTENT_M and absf(z) <= VOXEL_HALF_EXTENT_M:
		return Profile.surface_height_m(x, z)
	# A broad level apron makes every voxel edge meet exactly at zero. Distant
	# low rolling hills frame the work area without competing with the test slope.
	var distance_from_site := maxf(absf(x), absf(z))
	var blend := smoothstep(50.0, 95.0, distance_from_site)
	var hill := 4.0 + 3.5 * sin(x * 0.025 + 0.8) * cos(z * 0.021)
	hill += 1.5 * sin(x * 0.047 - z * 0.031)
	return maxf(0.0, hill) * blend
