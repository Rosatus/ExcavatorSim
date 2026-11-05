extends "res://tests/voxel_excavation_authority_test.gd"

const Earthwork = preload("res://scripts/earthwork_terrain_profile.gd")
const ZoneLayout = preload("res://scripts/voxel_zone_layout.gd")
const Cutter = preload("res://scripts/voxel_bucket_cutter.gd")


func _run() -> void:
	var failures: Array[String] = []
	var layout := ZoneLayout.new()
	layout.configure_area(Vector3.ZERO, Earthwork.SIZE_M, 1.5, 6.0, 10.0)
	layout.terrain_profile = &"earthwork"
	var contract := SoilContractDescriptor.load_for_model("sy135").to_dictionary()
	var cutter := Cutter.new()
	_expect(cutter.configure(contract, 0.2, layout), "raised-soil cutter configures", failures)
	var touching := Transform3D(Basis.IDENTITY, Vector3(0, 5.55, 0))
	var tool: Dictionary = _pose_from_transforms(contract,
		Transform3D(Basis.IDENTITY, touching.origin - Vector3.UP * 0.04), touching, "raised-lift")["soil_tool"]
	_expect(cutter._within_lift_exit_envelope(tool), "lift above zero remains eligible inside six-metre soil", failures)
	var solid_sampler := func(_point: Vector3) -> Dictionary:
		return {"valid": true, "sdf": -1.0}
	_expect(cutter._has_lift_exit_contact(tool, solid_sampler), "raised lower envelope samples remaining roof soil", failures)
	var inner := cutter._find_region(tool, "inner_shell")
	_check_roof_endpoints(cutter._overburden_cleanup_paths(inner, true), layout, 0.2, "raised inner roof", failures)
	_check_roof_endpoints(cutter._lip_bridge_paths(tool, true), layout, 0.2, "raised lip roof", failures)
	var high := Transform3D(Basis.IDENTITY, Vector3(0, 7.5, 0))
	var air_tool: Dictionary = _pose_from_transforms(contract,
		Transform3D(Basis.IDENTITY, high.origin - Vector3.UP * 0.04), high, "raised-air")["soil_tool"]
	_expect(not cutter._within_lift_exit_envelope(air_tool), "air above six-metre surface ends lift episode", failures)
	_expect(not cutter._has_lift_exit_contact(air_tool, solid_sampler), "above-profile bucket cannot claim roof contact", failures)
	# The eastern cut face has a varying height within the bucket footprint;
	# each cleanup column must end at its own surface, not the centre's height.
	var slope := Transform3D(Basis.IDENTITY, Vector3(12, 2.0, -10))
	var slope_tool: Dictionary = _pose_from_transforms(contract,
		Transform3D(Basis.IDENTITY, slope.origin - Vector3.UP * 0.04), slope, "slope-lift")["soil_tool"]
	_expect(cutter._within_lift_exit_envelope(slope_tool), "sloping footprint retains lift episode", failures)
	_check_roof_endpoints(cutter._overburden_cleanup_paths(cutter._find_region(slope_tool, "inner_shell"), true),
		layout, 0.2, "sloped inner roof", failures)
	_check_roof_endpoints(cutter._lip_bridge_paths(slope_tool, true), layout, 0.2, "sloped lip roof", failures)
	# Disabling bumps must also lower the original-surface cleanup envelope;
	# cleanup cannot use the retired rough generation's higher roof.
	layout.earthwork_roughness_enabled = false
	_expect(is_equal_approx(layout.original_surface_height_at(Vector2(-17, 12)),
		Earthwork.target_surface_height_m(-17, 12)), "smooth mode uses the target as original surface", failures)
	_check_roof_endpoints(cutter._overburden_cleanup_paths(cutter._find_region(slope_tool, "inner_shell"), true),
		layout, 0.2, "smooth original surface roof", failures)
	# Translation to a nonzero map datum must not change local surface shape.
	var shifted := ZoneLayout.new()
	shifted.configure_area(Vector3(100, 7, 200), Earthwork.SIZE_M, 1.5, 6.0, 10.0)
	shifted.terrain_profile = &"earthwork"
	_expect(is_equal_approx(shifted.original_surface_height_at(Vector2(100, 200)), 13.0),
		"original surface respects shifted map datum", failures)
	# Legacy pit cleanup intentionally reaches the unexcavated grade plane.
	var legacy := ZoneLayout.new()
	legacy.configure_area(Vector3(0, 1.1, 0), Vector2(18, 28))
	_expect(is_equal_approx(legacy.original_surface_height_at(Vector2(0, -5)), 1.1),
		"legacy original surface remains grade rather than starter-pit floor", failures)
	cutter.layout = legacy
	_expect(not cutter._within_lift_exit_envelope(tool), "legacy grade does not inherit raised map envelope", failures)
	for failure in failures:
		push_error(failure)
	print("earthwork_cleanup_test: ", "PASS" if failures.is_empty() else "FAIL")
	quit(0 if failures.is_empty() else 1)


func _check_roof_endpoints(paths: Array[Dictionary], layout: VoxelZoneLayout, scale_m: float,
		label: String, failures: Array[String]) -> void:
	var columns := 0
	for path in paths:
		if String(path.get("role", "")) != "overburden_cleanup":
			continue
		var points := path["points_voxels"] as PackedVector3Array
		for index in range(0, points.size() - 1, 2):
			var a: Vector3 = layout.voxel_to_world(points[index], scale_m)
			var b: Vector3 = layout.voxel_to_world(points[index + 1], scale_m)
			var upper := a if a.y > b.y else b
			var expected: float = layout.original_surface_height_at(Vector2(upper.x, upper.z)) + scale_m * 0.5
			_expect(absf(upper.y - expected) < 0.001, "%s follows each original surface column" % label, failures)
			columns += 1
	_expect(columns > 0, "%s emits cleanup above the old flat grade" % label, failures)
