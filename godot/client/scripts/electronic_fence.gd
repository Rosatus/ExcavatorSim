extends Node3D
## Single fence owner. Queries never write the chassis or articulation state.
const Geometry := preload("res://scripts/electronic_fence_geometry.gd")
const View := preload("res://scripts/electronic_fence_view.gd")
var config := Geometry.defaults()
var enabled := false
var config_path := "user://electronic_fence.cfg"
var message := "电子围墙未启用"
var runtime_message := "电子围墙未启用"
var distances := Vector4(INF, INF, INF, INF)
var snapshot := {}
var _vertices := {}
var _model := ""
var _bottom_local := Vector3.ZERO
var _datum_valid := false
var _forward_sign := -1.0
var _config_writable := true
var first_sample := {}
var draft_wall := {}
var markers := PackedVector3Array()
var presentation: Node
var controller: Node
var _view: Node3D
var _elapsed := 0.0

func _ready() -> void:
	# The existing operator menu pauses simulation; previews and status must
	# still respond to settings edits while it is open.
	process_mode = Node.PROCESS_MODE_ALWAYS
	add_to_group("electronic_fence")
	presentation = get_node_or_null("../MotionPresentation")
	controller = get_node_or_null("../ChassisMotionRoot")
	load_config()
	_view = Node3D.new()
	_view.set_script(View)
	_view.fence = self
	add_child(_view)
	if presentation != null:
		presentation.model_replacing.connect(func():
			first_sample.clear()
			draft_wall.clear()
			markers.clear()
			enabled = false
			_vertices.clear()
			_model = ""
			_datum_valid = false)

func load_config() -> void:
	config = Geometry.defaults()
	enabled = false
	_config_writable = true
	var file := ConfigFile.new()
	if file.load(config_path) != OK:
		return
	if int(file.get_value("fence", "version", 1)) != 2:
		var backup := config_path + ".v1.bak"
		if not FileAccess.file_exists(backup):
			if DirAccess.copy_absolute(ProjectSettings.globalize_path(config_path), ProjectSettings.globalize_path(backup)) != OK:
				_config_writable = false
				message = "旧围墙配置备份失败；请保留原文件后重新设置"
				return
		message = "旧版围墙配置已备份，请重新设置角度及世界墙面"
		return
	for key in config:
		var value: Variant = file.get_value("fence", key, config[key])
		if typeof(value) == typeof(config[key]):
			config[key] = value
	for key in ["high", "deep", "warning", "angle_warning", "angle_start", "angle_end"]:
		if not is_finite(float(config[key])):
			config[key] = Geometry.defaults()[key]
			if key in ["high", "deep"]:
				config[key + "_valid"] = false
	config.warning = maxf(0, config.warning)
	config.angle_warning = clampf(config.angle_warning, 0, 180)
	config.angle_start = fposmod(config.angle_start, 360)
	config.angle_end = fposmod(config.angle_end, 360)
	if String(file.get_value("fence", "scene", "")) != scene_identity():
		for key in ["wall_valid", "high_valid", "deep_valid"]:
			config[key] = false
	if not Vector3(config.wall_point).is_finite() or not Vector3(config.wall_normal).is_finite() or not is_equal_approx(Vector3(config.wall_normal).length(), 1.0) or absf(Vector3(config.wall_normal).y) > 0.00001:
		config.wall_valid = false

func scene_identity() -> String:
	var catalog := get_node_or_null("/root/MapCatalog")
	return (get_parent().scene_file_path if get_parent() != null else "") + ":" + (String(catalog.active_map_id) if catalog != null else "training")

func save_config() -> void:
	if not _config_writable:
		message = "旧配置备份失败，未覆盖原文件；修复文件权限后重启"
		return
	var file := ConfigFile.new()
	for key in config:
		file.set_value("fence", key, config[key])
	file.set_value("fence", "scene", scene_identity())
	if file.save(config_path) != OK:
		message = "围墙配置保存失败"

func set_enabled(value: bool) -> bool:
	var reading := get_measurements()
	if value and not reading.valid:
		message = reading.reason
		return false
	if value and not (config.high_on or config.deep_on or config.side_on or config.angle_on):
		message = "请至少开启一项限制"
		return false
	if value and config.block and (controller == null or controller._jolt_runtime == null):
		message = "当前运动模式不支持阻止越界"
		return false
	enabled = value
	return true

func _base_pose() -> Transform3D:
	if presentation == null:
		return Transform3D.IDENTITY
	var base: Node3D = presentation.get_frame_node("base_link")
	if base == null:
		return Transform3D.IDENTITY
	var rest: Transform3D = presentation._rest_presentation_locals.get("base_link", Transform3D.IDENTITY)
	return base.global_transform * rest.affine_inverse()

func _ensure_datum() -> void:
	if presentation == null:
		return
	var model: String = presentation.get_active_model_id()
	if model == _model and _datum_valid:
		return
	_model = model
	_datum_valid = false
	var descriptor := PhysicsRigDescriptor.load_for_model(model)
	var swing: Node3D = presentation.get_frame_node("upper_structure_link")
	if descriptor == null or swing == null or not descriptor.is_valid_for(model, descriptor.model_version()):
		return
	_forward_sign = 1.0 if String(descriptor._data.tracks.get("local_forward_axis", "-Z")) == "+Z" else -1.0
	for body in descriptor.bodies():
		if body.name == "chassis":
			# Configured rigid chassis underside, never a terrain sample.
			_bottom_local = _base_pose().affine_inverse() * swing.global_position
			_bottom_local.y = float(body.shape.center_m[1]) - float(body.shape.size_m[1]) * 0.5
			_datum_valid = _bottom_local.is_finite()

func bottom_point() -> Vector3:
	_ensure_datum()
	return _base_pose() * _bottom_local

func datum() -> Transform3D:
	_ensure_datum()
	if presentation == null:
		return Transform3D.IDENTITY
	var swing: Node3D = presentation.get_frame_node("upper_structure_link")
	return Transform3D(_base_pose().basis.orthonormalized(), swing.global_position) if swing != null else Transform3D.IDENTITY

func forward() -> Vector3:
	return datum().basis.z * _forward_sign

func boxes() -> Array:
	var result: Array = []
	if presentation == null:
		return result
	var boom: Node3D = presentation.get_frame_node("boom_link")
	if boom != null:
		_collect(boom, "boom_link", result)
	return result

func _collect(node: Node, frame: String, result: Array) -> void:
	for key in ["arm_link", "bucket_link"]:
		if node == presentation.get_frame_node(key):
			frame = key
	if node is MeshInstance3D and node.is_visible_in_tree() and node.mesh != null:
		# Visual mesh bounds include linkage and mounted tool children; exclude
		# generated soil/diagnostics (only imported MeshInstances have a mesh here).
		if not node.has_meta("fence_exclude") and not "fill" in String(node.name).to_lower():
			var mesh: Mesh = node.mesh
			if not _vertices.has(mesh):
				var unique := {}
				for surface in mesh.get_surface_count():
					var arrays := mesh.surface_get_arrays(surface)
					if arrays.is_empty():
						continue
					for vertex in arrays[Mesh.ARRAY_VERTEX]:
						unique[vertex] = true
				_vertices[mesh] = PackedVector3Array(unique.keys())
			var points := PackedVector3Array()
			for vertex in _vertices[mesh]:
				points.append(node.global_transform * vertex)
			result.append({"frame": frame, "points": points, "bucket": frame == "bucket_link"})
	for child in node.get_children():
		_collect(child, frame, result)

func current_points() -> PackedVector3Array:
	var points := PackedVector3Array()
	for box in boxes():
		points.append_array(box.points)
	return points

func reference_point() -> Variant:
	if presentation == null:
		return null
	var contract: Dictionary = presentation.get_soil_contract()
	var edge: Dictionary = contract.get("proxies", {}).get("cutting_edge", {})
	var center: Array = edge.get("center_godot", [])
	var node: Node3D = presentation.get_soil_frame_node("bucket_link")
	if node == null or center.size() != 3:
		return null
	return node.global_transform * Vector3(float(center[0]), float(center[1]), float(center[2]))

func get_measurements() -> Dictionary:
	var d := datum()
	var points := PackedVector3Array()
	var bucket := PackedVector3Array()
	for part in boxes():
		points.append_array(part.points)
		if part.bucket:
			bucket.append_array(part.points)
	var reading := Geometry.measure(points, bucket, d, bottom_point(), forward(), config)
	if not _datum_valid or points.is_empty():
		reading.valid = false
		reading.reason = "机型车底基准或工作装置轮廓不可用"
		reading.clearances = Vector4(-INF, -INF, -INF, -INF)
	reading.severity = Geometry.severity(reading.clearances, config)
	reading.state = ["安全", "接近", "触界", "越界"][reading.severity] if reading.valid else "无效"
	reading.boundary_states = {}
	for i in 4:
		var key: String = Geometry.KEYS[i]
		var isolated := Vector4(INF, INF, INF, INF)
		isolated[i] = reading.clearances[i]
		reading.boundary_states[key] = "关闭" if not config[key + "_on"] else ("无效" if isolated[i] == -INF else ["安全", "接近", "触界", "越界"][Geometry.severity(isolated, config)])
	return reading

func current_clearance() -> Vector4:
	return get_measurements().clearances

func _process(delta: float) -> void:
	_elapsed += delta
	if _elapsed < 0.1:
		return
	_elapsed = 0
	snapshot = get_measurements()
	distances = snapshot.clearances
	if enabled:
		runtime_message = (snapshot.state if snapshot.valid else snapshot.reason) + (" · 阻止越界" if config.block else " · 仅预警")
	else:
		runtime_message = "电子围墙未启用"

func set_angle_range(start: float, end: float) -> bool:
	if not is_finite(start) or not is_finite(end) or fposmod(end - start, 360.0) < Geometry.ANGLE_EPS:
		message = "角度起止不能相同；不限制请关闭角度限制"
		return false
	config.angle_start = fposmod(start, 360)
	config.angle_end = fposmod(end, 360)
	save_config()
	return true

func set_height(key: String, relative_m: float) -> bool:
	_ensure_datum()
	if not key in ["high", "deep"] or not _datum_valid or not is_finite(relative_m):
		message = "高度或车底基准无效"
		return false
	config[key] = bottom_point().y + relative_m
	config[key + "_valid"] = true
	save_config()
	message = "墙面已固定世界高度；输入值相对设置时车底"
	return true

func capture_limit(key: String) -> void:
	var reading := get_measurements()
	if key in ["angle_start", "angle_end"]:
		var angle := float(reading.angle_deg)
		if not is_finite(angle):
			message = "角度投影方向无效"
			return
		set_angle_range(angle if key == "angle_start" else config.angle_start, angle if key == "angle_end" else config.angle_end)
		return
	if key not in ["high", "deep"] or not is_finite(float(reading.get(key + "_m", NAN))):
		message = "对应轮廓不可用"
		return
	set_height(key, reading[key + "_m"])

func sample_wall(_two_points: bool = false) -> void:
	var d := datum()
	var extreme := Geometry.furthest(current_points(), d.origin, Vector3.UP)
	if extreme.is_empty() or not _datum_valid:
		message = "工作装置或基准不可用"
		return
	var upper: Node3D = presentation.get_frame_node("upper_structure_link")
	if upper == null:
		message = "上车朝向不可用"
		return
	var heading := upper.global_basis.z * _forward_sign
	heading.y = 0.0
	draft_wall = Geometry.wall(extreme.point, heading, d.origin)
	if draft_wall.has("error"):
		message = draft_wall.error
		draft_wall.clear()
		return
	markers = PackedVector3Array([extreme.point])
	message = "前墙已按最远点与上车朝向预览；可能已有轮廓越界，确认后固定于世界"

func confirm_wall() -> void:
	if draft_wall.is_empty():
		message = "请先完成有效墙面采样"
		return
	config.merge(draft_wall, true)
	draft_wall.clear()
	save_config()
	message = "前墙已固定于世界"

## Sweep joint-space FK, not endpoint chord interpolation. Boxes are cached
## once per proposal; adaptive substeps bound angular movement to 0.25 degrees.
func constrain_proposal(runtime: Node, proposal: Dictionary, delta: float) -> Dictionary:
	if not enabled or not config.block:
		return proposal
	var articulation: RefCounted = runtime._articulation
	var initial: Dictionary = articulation._positions.duplicate()
	var target: Dictionary = proposal.positions.duplicate()
	var body: Transform3D = runtime._body.global_transform
	var previous: Dictionary = articulation.frames_at_chassis(body)
	var geometry := boxes()
	if geometry.is_empty():
		return articulation._stationary_proposal(body, "fence_geometry_unavailable")
	var d := datum()
	var baseline := _frames_clearance(previous, previous, geometry, d)
	# Resolve per-axis so a blocked boom does not prevent a safe arm reversal.
	var accepted := initial.duplicate()
	for joint in target:
		var difference := float(target[joint]) - float(initial[joint])
		if absf(difference) < 0.0000001:
			continue
		var candidate := accepted.duplicate()
		candidate[joint] = target[joint]
		var end: Dictionary = articulation.frames_for_positions(body, candidate)
		var clearance := _frames_clearance(end, previous, geometry, d)
		var braking_scale := 1.0
		for i in 4:
			if clearance[i] < baseline[i] - Geometry.EPS and baseline[i] > 0:
				# Approach braking is independent of warning preference.
				braking_scale = minf(braking_scale, clampf(baseline[i] / (5.0 if i == 3 else 0.20), 0.0, 1.0))
		candidate[joint] = float(accepted[joint]) + difference * braking_scale
		var steps := maxi(1, int(ceil(absf(difference) / deg_to_rad(0.25))))
		var safe := 0.0
		for step in range(1, steps + 1):
			var fraction := float(step) / steps
			var probe := accepted.duplicate()
			probe[joint] = lerpf(float(accepted[joint]), float(candidate[joint]), fraction)
			var frames: Dictionary = articulation.frames_for_positions(body, probe)
			if not Geometry.permitted(baseline, _frames_clearance(frames, previous, geometry, d)):
				var low := safe
				var high := fraction
				for iteration in 14:
					var mid := (low + high) * 0.5
					probe[joint] = lerpf(float(accepted[joint]), float(candidate[joint]), mid)
					frames = articulation.frames_for_positions(body, probe)
					if Geometry.permitted(baseline, _frames_clearance(frames, previous, geometry, d)):
						low = mid
					else:
						high = mid
				safe = low
				break
			safe = fraction
		accepted[joint] = lerpf(float(accepted[joint]), float(candidate[joint]), safe)
		baseline = _frames_clearance(articulation.frames_for_positions(body, accepted), previous, geometry, d)
	# The runtime interpolates the accepted joint vector simultaneously. Check
	# that actual path too, even when sequential coordinate choices were safe.
	var total_angle := 0.0
	for joint in accepted:
		total_angle += absf(float(accepted[joint]) - float(initial[joint]))
	var sweep_steps := maxi(1, int(ceil(total_angle / deg_to_rad(0.1))))
	var original_clearance := _frames_clearance(previous, previous, geometry, d)
	var safe_fraction := 0.0
	for step in range(1, sweep_steps + 1):
		var fraction := float(step) / sweep_steps
		var probe := initial.duplicate()
		for joint in probe:
			probe[joint] = lerpf(float(initial[joint]), float(accepted[joint]), fraction)
		if not Geometry.permitted(original_clearance, _frames_clearance(articulation.frames_for_positions(body, probe), previous, geometry, d)):
			break
		safe_fraction = fraction
	if safe_fraction < 1.0:
		for joint in accepted:
			accepted[joint] = lerpf(float(initial[joint]), float(accepted[joint]), safe_fraction)
	var result := proposal.duplicate(true)
	result.positions = accepted
	result.frames = articulation.frames_for_positions(body, accepted)
	for joint in accepted:
		if not is_equal_approx(float(accepted[joint]), float(target[joint])):
			result.velocities[joint] = (float(accepted[joint]) - float(initial[joint])) / maxf(delta, 0.001)
			result.accelerations[joint] = 0.0
			result.targets[joint] = accepted[joint]
	return result

func _frames_clearance(frames: Dictionary, _previous: Dictionary, geometry: Array, _d: Transform3D) -> Vector4:
	var points := PackedVector3Array()
	var bucket := PackedVector3Array()
	var projected: Dictionary = presentation.project_fence_frames(frames)
	for part in geometry:
		var source: Node3D = presentation.get_frame_node(part.frame)
		var correction: Transform3D = projected[part.frame] * source.global_transform.affine_inverse()
		for p in part.points:
			var moved: Vector3 = correction * p
			points.append(moved)
			if part.bucket:
				bucket.append(moved)
	var base: Transform3D = frames.base_link
	var d := Transform3D(base.basis.orthonormalized(), projected.upper_structure_link.origin)
	return Geometry.measure(points, bucket, d, base * _bottom_local, base.basis.z * _forward_sign, config).clearances

## Used by the existing owners of local joints and tiltrotator. They supply
## a reversible candidate setter; only the owner writes the accepted pose.
func constrain_local(apply_fraction: Callable) -> void:
	if not enabled or not config.block:
		apply_fraction.call(1.0)
		return
	apply_fraction.call(0.0)
	var before := current_clearance()
	apply_fraction.call(1.0)
	var after := current_clearance()
	var demand := 1.0
	for face in 4:
		if after[face] < before[face] - Geometry.EPS and before[face] > 0:
			demand = minf(demand, clampf(before[face] / (5.0 if face == 3 else 0.20), 0.0, 1.0))
	var safe := 0.0
	for i in range(1, 9):
		var fraction := float(i) / 8.0 * demand
		apply_fraction.call(fraction)
		if not Geometry.permitted(before, current_clearance()):
			var high := fraction
			for iteration in 12:
				var middle := (safe + high) * 0.5
				apply_fraction.call(middle)
				if Geometry.permitted(before, current_clearance()):
					safe = middle
				else:
					high = middle
			break
		safe = fraction
	apply_fraction.call(safe)

## Query future chassis transforms with the same attached geometry. Never
## teleports the body. Runtime owns applying the returned command/velocity cap.
func _travel_clearance(geometry: Array, d: Transform3D, movement: Vector3, turn: Basis) -> Vector4:
	var points := PackedVector3Array()
	var bucket := PackedVector3Array()
	for part in geometry:
		for p in part.points:
			var moved: Vector3 = d.origin + turn * (p - d.origin) + movement
			points.append(moved)
			if part.bucket:
				bucket.append(moved)
	var next := Transform3D(turn * d.basis, d.origin + movement)
	var bottom := d.origin + turn * (bottom_point() - d.origin) + movement
	return Geometry.measure(points, bucket, next, bottom, next.basis.z * _forward_sign, config).clearances

func travel_scale(runtime: Node, direction: float, yaw: float) -> float:
	if not enabled or not config.block:
		return 1.0
	var d := datum()
	var geometry := boxes()
	var baseline := current_clearance()
	var movement: Vector3 = runtime._vehicle_forward_world() * direction * 0.20
	var scale := 1.0
	for step in range(1, 9):
		var fraction := float(step) / 8.0
		var after := _travel_clearance(geometry, d, movement * fraction, Basis(d.basis.y, yaw * 0.03 * fraction))
		if not Geometry.permitted(baseline, after):
			scale = minf(scale, float(step - 1) / 8.0)
		for i in 4:
			if after[i] < baseline[i] - Geometry.EPS:
				scale = minf(scale, clampf(baseline[i] / (5.0 if i == 3 else 0.5), 0, 1))
	return scale

func limit_chassis_velocity(runtime: Node) -> void:
	if not enabled or not config.block:
		return
	var body: RigidBody3D = runtime._body
	var up := body.global_basis.y.normalized()
	var geometry := boxes()
	var d := datum()
	var baseline := current_clearance()
	# Remove only wall-closing planar velocity; leave gravity/pitch/roll to Jolt.
	for face in 3:
		if not config[Geometry.KEYS[face] + "_on"]:
			continue
		var normal: Vector3 = [Vector3.UP, Vector3.DOWN, config.wall_normal][face]
		var planar := normal - up * normal.dot(up)
		var length := planar.length()
		if length < 0.001:
			continue
		planar /= length
		var cap := maxf(0, baseline[face]) / 0.25
		var closing := body.linear_velocity.dot(planar) * length
		if closing > cap:
			body.linear_velocity -= planar * ((closing - cap) / length)
	# Check yaw along a path against all fixed planes; chassis-relative angle
	# is unchanged by rigid chassis yaw, as required.
	var yaw := body.angular_velocity.dot(up)
	var scale := 1.0
	for step in range(1, 9):
		var fraction := float(step) / 8.0
		var after := _travel_clearance(geometry, d, Vector3.ZERO, Basis(up, yaw * 0.25 * fraction))
		if not Geometry.permitted(baseline, after):
			scale = float(step - 1) / 8.0
			break
	body.angular_velocity -= up * yaw * (1.0 - scale)
	# Sequential plane projections can reintroduce closing velocity on another
	# plane on slopes. Validate the combined active planar/yaw path as well.
	var planar_velocity := body.linear_velocity - up * body.linear_velocity.dot(up)
	yaw = body.angular_velocity.dot(up)
	var safe := 0.0
	for step in range(1, 9):
		var fraction := float(step) / 8.0
		var after := _travel_clearance(geometry, d, planar_velocity * 0.25 * fraction, Basis(up, yaw * 0.25 * fraction))
		if not Geometry.permitted(baseline, after):
			break
		safe = fraction
	body.linear_velocity -= planar_velocity * (1.0 - safe)
	body.angular_velocity -= up * yaw * (1.0 - safe)
