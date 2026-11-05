extends RefCounted

## Immutable authored surface shared by voxel generation and map dressing.
## Coordinates are metres relative to the work-zone grade datum. The entire
## profile returns to grade before the +/-40 m semantic soil boundary.
const SIZE_M := Vector2(80.0, 80.0)
const HEIGHT_M := 6.0
const ROAD_WIDTH_M := 6.0
## Additional receiver bit keeps road decals off vehicles and worksite props.
## Terrain retains its ordinary visibility layer; this is not a physics layer.
const ROAD_DECAL_RECEIVER_LAYER := 1 << 19
const SPAWN_POSITION := Vector3(-31.0, 0.0, -28.0)
const TOP_MIN := Vector2(-20.0, -4.0)
const TOP_MAX := Vector2(20.0, 8.0)
const RAMP_START := Vector3(-24.0, 0.0, 24.0)
const RAMP_END := Vector3(16.0, 6.0, 24.0)


static func surface_height_m(x: float, z: float, roughness_enabled: bool = true) -> float:
	var target := target_surface_height_m(x, z)
	return target + _excess_height_m(x, z, target) if roughness_enabled else target


## Nominal finished grade, retained separately from the initial untrimmed soil.
## Signs describe this slope; excavation removes the excess above it.
static func target_surface_height_m(x: float, z: float) -> float:
	# Two long south-facing grading sections, with a smooth transition between
	# 1:1.5 and 1:2. The test faces are deliberately steeper than the access road.
	var south_run := lerpf(9.0, 12.0, smoothstep(-3.0, 3.0, x))
	# West face 1:1.25, north face 1:1. The west toe stays clear of the
	# six-metre access road; the northern test section is reached from the top
	# or the flat gap before the separate machinery ramp.
	var main_height := minf(HEIGHT_M, (x + 27.5) / 1.25)
	main_height = minf(main_height, (29.0 - x) / 1.5)
	main_height = minf(main_height, (z + 4.0 + south_run) * (HEIGHT_M / south_run))
	main_height = minf(main_height, 14.0 - z)
	# Forty metres of 15% grade gives a six-metre-wide level cross section.
	# Soil shoulders (1:1.5) support the road; it is not an immutable mesh laid
	# over editable ground. At x=16 it joins the broad eastern turning platform.
	var ramp_height := clampf((x - RAMP_START.x) * 0.15, 0.0, HEIGHT_M)
	ramp_height -= maxf(absf(z - 24.0) - ROAD_WIDTH_M * 0.5, 0.0) * (HEIGHT_M / 9.0)
	ramp_height = minf(ramp_height, (33.0 - x) * (HEIGHT_M / 9.0))
	# Eight-metre-wide turning/connecting platform between the ramp and top.
	var connector_height := HEIGHT_M
	# The east outer face provides a fifth grading ratio, 1:1.75. Retain the
	# western connector shoulder so the entire existing uphill route is level
	# across its width and connected to the main work platform.
	connector_height -= maxf(16.0 - x, 0.0) / 1.5 + maxf(x - 24.0, 0.0) / 1.75
	connector_height = minf(connector_height,
		HEIGHT_M - maxf(maxf(-z, z - 27.0), 0.0) * (HEIGHT_M / 9.0))
	return maxf(0.0, maxf(main_height, maxf(ramp_height, connector_height)))


static func roughness_height_m(x: float, z: float) -> float:
	return _excess_height_m(x, z, target_surface_height_m(x, z))


static func _excess_height_m(x: float, z: float, target: float) -> float:
	# Only the five authored grading faces receive material. Keep the machinery
	# ramp, top connector, parking pad and toe approaches exactly as designed.
	# Face windows fade near corners instead of drawing rectangular seams.
	var grade_weight := smoothstep(0.6, 1.4, target) * (1.0 - smoothstep(4.7, 5.6, target))
	if grade_weight <= 0.0:
		return 0.0
	var north := _face_window(x, -20.0, 6.0, 2.0) * _face_window(z, 8.0, 14.0, 0.6)
	if north > 0.0:
		# Keep the preferred C face exactly as authored, including its fade.
		return 0.9 * north * grade_weight * _north_patch(x, z)
	# Sample the same C template in coordinates attached to each face. Its
	# cross-slope coordinate runs from 8 at the crest to 14 at the toe. Mapping
	# target elevation makes the C lobes follow every target ratio rather than
	# slicing a world-XZ wave at unrelated angles. Tangential distances stay in
	# metres; only the main south face's central transition blends two repeats.
	var cross_slope := 14.0 - target
	var south := _face_window(x, -20.0, 19.0, 2.0) * _face_window(z, -16.0, -4.0, 1.0)
	if south > 0.0:
		var patch := lerpf(_north_patch(x, cross_slope), _north_patch(x - 24.0, cross_slope),
			smoothstep(-3.0, 3.0, x))
		return 0.9 * south * grade_weight * patch
	var west := _face_window(x, -27.5, -20.0, 0.7) * _face_window(z, -3.0, 7.0, 1.5)
	if west > 0.0:
		return 0.9 * west * grade_weight * _north_patch(z - 16.0, cross_slope)
	var east := _face_window(x, 24.0, 34.5, 1.0) * _face_window(z, 0.0, 18.0, 2.0)
	if east > 0.0:
		return 0.9 * east * grade_weight * _north_patch(z - 16.0, cross_slope)
	return 0.0


static func _north_patch(x: float, z: float) -> float:
	# Original C-face shape, immutable and shared by the other four faces.
	var u := x + 0.45 * sin(z * 0.45)
	var v := z + 0.4 * sin(x * 0.38)
	var noise := 0.5 * sin(u * 1.65 + v * 0.36)
	noise += 0.3 * sin(v * 1.85 - u * 0.2) + 0.2 * sin(u * 0.72 - v * 0.95)
	return smoothstep(-0.35, 0.65, noise)


static func _face_window(value: float, lower: float, upper: float, fade: float) -> float:
	return smoothstep(lower, lower + fade, value) * (1.0 - smoothstep(upper - fade, upper, value))


static func route_points() -> Array[Vector3]:
	return [SPAWN_POSITION, Vector3(-33.0, 0.0, -24.0),
		Vector3(-33.0, 0.0, 24.0), RAMP_START, RAMP_END,
		Vector3(20.0, 6.0, 24.0), Vector3(20.0, 6.0, 4.0), Vector3(0.0, 6.0, 4.0)]
