extends SceneTree

const Profile = preload("res://scripts/earthwork_terrain_profile.gd")
const Generator = preload("res://scripts/voxel_pit_generator.gd")
const Layout = preload("res://scripts/voxel_zone_layout.gd")
var failures: Array[String] = []


func _initialize() -> void:
	_check_shape_and_boundaries()
	_check_access_road()
	_check_untrimmed_faces()
	_check_north_style_and_switch()
	_check_generation_and_layout()
	for failure in failures:
		push_error(failure)
	print("earthwork_profile_test: ", "PASS" if failures.is_empty() else "FAIL")
	quit(0 if failures.is_empty() else 1)


func check(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)


func _check_shape_and_boundaries() -> void:
	# Forty-metre long, twelve-metre deep top provides a continuous work pad.
	for x in range(-20, 21):
		for z in range(-4, 9):
			check(is_equal_approx(Profile.surface_height_m(x, z), 6.0), "Top platform dimensions/height changed")
	# The south face has distinct 1:1.5 and 1:2 cut/grade sections.
	check(is_equal_approx(Profile.target_surface_height_m(-12.0, -8.5), 3.0), "West grading target must be 1:1.5")
	check(is_equal_approx(Profile.target_surface_height_m(12.0, -10.0), 3.0), "East grading target must be 1:2")
	# Independent samples along each new face verify the full slope ratio,
	# not only one midpoint, and catch overlap from the separate ramp/connector.
	for height in [0.0, 1.5, 3.0, 4.5, 6.0]:
		check(is_equal_approx(Profile.target_surface_height_m(-14, 14.0 - height), height), "North target must be 1:1")
		check(is_equal_approx(Profile.target_surface_height_m(-27.5 + height * 1.25, 2), height), "West target must be 1:1.25")
		check(is_equal_approx(Profile.target_surface_height_m(34.5 - height * 1.75, 4), height), "East target must be 1:1.75")
	check(is_zero_approx(Profile.surface_height_m(Profile.SPAWN_POSITION.x, Profile.SPAWN_POSITION.z)), "Spawn ground must be level")
	for axis in range(-41, 42):
		for boundary in [-41.0, -40.0, -39.0, 39.0, 40.0, 41.0]:
			check(is_zero_approx(Profile.surface_height_m(axis, boundary)), "North/south seam or apron is not at grade")
			check(is_zero_approx(Profile.surface_height_m(boundary, axis)), "West/east seam or apron is not at grade")
	# A dense finite-difference check catches discontinuities between merged
	# embankments and the two different slope sections, not only anchor heights.
	for ix in range(-80, 81):
		for iz in range(-80, 81):
			var x := ix * 0.5
			var z := iz * 0.5
			var h: float = Profile.surface_height_m(x, z)
			check(h >= 0.0 and h <= 6.0, "Surface exceeds the authored height range")
			check(absf(Profile.surface_height_m(x + 0.01, z) - h) <= 0.035,
				"Surface discontinuity along X")
			check(absf(Profile.surface_height_m(x, z + 0.01) - h) <= 0.035,
				"Surface discontinuity along Z")
			var excess: float = h - Profile.target_surface_height_m(x, z)
			check(excess >= -0.00001 and excess <= 0.90001, "Rough soil must only add bounded material above target")
			check(h == Profile.surface_height_m(x, z), "Initial soil must be deterministic across resets")


func _check_untrimmed_faces() -> void:
	# Cover each named face separately: roughening only one face would still
	# satisfy a whole-site maximum test, but would not supply five grading tasks.
	var faces := [Rect2(-17, -11, 12, 5), Rect2(5, -13, 11, 6),
		Rect2(-17, 9, 20, 4), Rect2(-26, -1, 5, 6), Rect2(26, 3, 7, 12)]
	for face_index in faces.size():
		var rect: Rect2 = faces[face_index]
		var minimum := INF
		var maximum := 0.0
		var peak := Vector2.ZERO
		for ix in range(ceili(rect.size.x * 4.0)):
			for iz in range(ceili(rect.size.y * 4.0)):
				var point := rect.position + Vector2(ix, iz) * 0.25
				var excess: float = Profile.roughness_height_m(point.x, point.y)
				minimum = minf(minimum, excess)
				if excess > maximum:
					maximum = excess
					peak = point
		check(maximum > 0.5, "Each face must contain visible cuttable excess")
		check(maximum - minimum > 0.4, "Excess must vary rather than uniformly offset the face")
		# Prove that native generation actually fills the volume between target
		# and initial surface. These are real quarter-metre voxel samples.
		var generator = Generator.new()
		generator.terrain_profile = &"earthwork"
		generator.scale_m = 0.25
		generator.half_size = Vector2(40, 40)
		var target: float = Profile.target_surface_height_m(peak.x, peak.y)
		var sample_y := (floorf(target / 0.25) + 1.0) * 0.25
		var buffer := VoxelBuffer.new()
		buffer.create(1, 1, 1)
		buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_32_BIT)
		generator._generate_block(buffer, Vector3i(roundi(peak.x * 4), roundi(sample_y * 4), roundi(peak.y * 4)), 0)
		check(sample_y > target and buffer.get_voxel_f(0, 0, 0, VoxelBuffer.CHANNEL_SDF) < 0.0,
			"Excess above nominal finished slope must be native solid SDF")
		print("ROUGH_FACE ", face_index, " peak=", peak, " target=", target, " excess=", maximum)


func _check_access_road() -> void:
	# Full six-metre width has a level cross section and 15% longitudinal grade.
	for step in range(161):
		var x := -24.0 + step * 0.25
		var expected := step * 0.25 * 0.15
		for z in [21.0, 22.5, 24.0, 25.5, 27.0]:
			check(is_equal_approx(Profile.surface_height_m(x, z), expected), "Access ramp is not continuously 6 m wide at 15% grade")
	# Flat western approach stays clear of the main mound, including road edges.
	for z in range(-28, 25):
		for x in [-36.0, -33.0, -30.0]:
			check(is_zero_approx(Profile.surface_height_m(x, z)), "Western approach is obstructed")
	# Connector has enough width for a machine to turn and reach the main top.
	for z in range(4, 25):
		for x in [17.0, 20.0, 23.0]:
			check(is_equal_approx(Profile.surface_height_m(x, z), 6.0), "Top connector lacks a continuous six-metre passage")
	var route: Array[Vector3] = Profile.route_points()
	for point in route:
		check(is_equal_approx(Profile.surface_height_m(point.x, point.z), point.y), "Authored route disagrees with voxel surface")


func _check_north_style_and_switch() -> void:
	# Preserve the user-selected C face against its previously shipped formula,
	# including the edges. Other faces must reproduce its interior patches at
	# equal target heights after orienting the template to the face.
	for ix in range(-80, 25):
		for iz in range(32, 57):
			var x := ix * 0.25
			var z := iz * 0.25
			var target: float = Profile.target_surface_height_m(x, z)
			var weight := smoothstep(-20.0, -18.0, x) * (1.0 - smoothstep(4.0, 6.0, x))
			weight *= smoothstep(8.0, 8.6, z) * (1.0 - smoothstep(13.4, 14.0, z))
			var grade := smoothstep(0.6, 1.4, target) * (1.0 - smoothstep(4.7, 5.6, target))
			var u := x + 0.45 * sin(z * 0.45)
			var v := z + 0.4 * sin(x * 0.38)
			var noise := 0.5 * sin(u * 1.65 + v * 0.36)
			noise += 0.3 * sin(v * 1.85 - u * 0.2) + 0.2 * sin(u * 0.72 - v * 0.95)
			var original := 0.9 * weight * grade * smoothstep(-0.35, 0.65, noise)
			check(is_equal_approx(Profile.roughness_height_m(x, z), original), "Preferred C-face shape must stay unchanged")
	for height in [1.5, 2.5, 3.5, 4.5]:
		for along in [-14.0, -13.0, -12.0]:
			var expected: float = Profile.roughness_height_m(along, 14.0 - height)
			check(is_equal_approx(Profile.roughness_height_m(along, -13.0 + height * 1.5), expected), "South A must reuse C template")
			check(is_equal_approx(Profile.roughness_height_m(along + 24.0, -16.0 + height * 2.0), expected), "South B must reuse C template")
			check(is_equal_approx(Profile.roughness_height_m(-27.5 + height * 1.25, along + 16.0), expected), "West D must rotate C template")
			check(is_equal_approx(Profile.roughness_height_m(34.5 - height * 1.75, along + 16.0), expected), "East E must rotate C template")
	for x in range(-40, 41):
		for z in range(-40, 41):
			check(Profile.surface_height_m(x, z, false) == Profile.target_surface_height_m(x, z),
				"Disabled roughness must exactly restore target grade")
			check(Profile.surface_height_m(x, z, true) == Profile.surface_height_m(x, z),
				"Existing callers retain enabled roughness by default")


func _check_generation_and_layout() -> void:
	var layout := Layout.new()
	layout.configure_area(Vector3.ZERO, Profile.SIZE_M, 1.5, 6.0, 10.0)
	check(layout.MIN_WORLD == Vector3(-40, -6, -40), "Earthwork below-grade extent changed")
	check(layout.MAX_WORLD == Vector3(40, 10, 40), "Earthwork lacks height for soil and deposits")
	check(layout.is_world_position_editable(Vector3(0, 6, 0), 0.2), "Top is not editable")
	var legacy := Layout.new()
	legacy.configure_area(Vector3(0, 1.1, 0), Vector2(18, 28))
	check(is_equal_approx(legacy.MAX_WORLD.y, 5.1) and is_equal_approx(legacy.MIN_WORLD.y, -4.9), "Legacy map vertical bounds changed")
	var generator = Generator.new()
	generator.terrain_profile = &"earthwork"
	generator.scale_m = 0.2
	generator.half_size = Vector2(40, 40)
	var buffer := VoxelBuffer.new()
	buffer.create(4, 4, 4)
	buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_32_BIT)
	# Samples straddle the six-metre top rather than only the old grade plane.
	generator._generate_block(buffer, Vector3i(0, 28, 0), 0)
	check(buffer.get_voxel_f(0, 0, 0, VoxelBuffer.CHANNEL_SDF) < -1.9, "Top soil is absent in actual generated SDF")
	check(absf(buffer.get_voxel_f(0, 2, 0, VoxelBuffer.CHANNEL_SDF)) < 0.001, "Generated surface is not six metres high")
	check(buffer.get_voxel_f(0, 3, 0, VoxelBuffer.CHANNEL_SDF) > 0.9, "Air above top is incorrectly filled")
	var old_generator = Generator.new()
	check(is_zero_approx(old_generator.surface_height_m(0, 0)), "Default training profile changed")
	old_generator.depth_m = 1.5
	check(is_equal_approx(old_generator.surface_height_m(0, -5), -1.5), "Construction starter pit changed")
