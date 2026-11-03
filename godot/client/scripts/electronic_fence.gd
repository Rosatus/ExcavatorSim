extends Node3D
## Single fence owner. Queries never write the chassis or articulation state.
const Geometry := preload("res://scripts/electronic_fence_geometry.gd")
const View := preload("res://scripts/electronic_fence_view.gd")
var config := Geometry.defaults()
var enabled := false
var config_path := "user://electronic_fence.cfg"
var message := "电子围墙未启用"
var runtime_message := "电子围墙未启用"
var distances := Vector3(INF, INF, INF)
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
			draft_wall.clear())

func load_config() -> void:
	var file := ConfigFile.new()
	if file.load(config_path) == OK:
		for key in config:
			var value: Variant = file.get_value("fence", key, config[key])
			if typeof(value) == typeof(config[key]):
				config[key] = value
		if String(file.get_value("fence", "scene", "")) != scene_identity():
			config.wall_valid = false
	# Enablement is deliberately never persisted.
	enabled = false
	for key in ["high", "deep", "radius", "warning"]:
		if not is_finite(float(config[key])) or float(config[key]) < 0:
			config[key] = Geometry.defaults()[key]
	if not Vector3(config.wall_point).is_finite() or not Vector3(config.wall_normal).is_finite() or not is_equal_approx(Vector3(config.wall_normal).length(), 1.0):
		config.wall_valid = false
	config.scheme = clampi(int(config.scheme), 0, 1)
	config.vertical = clampi(int(config.vertical), 0, 1)

func scene_identity() -> String:
	var catalog := get_node_or_null("/root/MapCatalog")
	return (get_parent().scene_file_path if get_parent() != null else "") + ":" + (String(catalog.active_map_id) if catalog != null else "training")

func save_config() -> void:
	var file := ConfigFile.new()
	for key in config:
		file.set_value("fence", key, config[key])
	file.set_value("fence", "scene", scene_identity())
	if file.save(config_path) != OK:
		message = "围墙配置保存失败"

func set_enabled(value: bool) -> bool:
	if value and (current_points().is_empty() or (int(config.scheme) == 1 and config.side_on and not config.wall_valid)):
		message = "工作装置不可用或尚未定义平面墙"
		return false
	if value and config.block and (controller == null or controller._jolt_runtime == null):
		message = "当前运动模式不支持阻止越界"
		return false
	enabled = value
	return true

func datum() -> Transform3D:
	if presentation == null:
		return Transform3D.IDENTITY
	var base: Node3D = presentation.get_frame_node("base_link")
	var swing: Node3D = presentation.get_frame_node("upper_structure_link")
	if base == null or swing == null:
		return Transform3D.IDENTITY
	return Transform3D(base.global_basis.orthonormalized(), swing.global_position)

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
			var bounds: AABB = node.mesh.get_aabb()
			var points := PackedVector3Array()
			for i in 8:
				points.append(node.global_transform * bounds.get_endpoint(i))
			result.append({"frame": frame, "points": points})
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

func current_clearance() -> Vector3:
	var d := datum()
	return Geometry.clearance(current_points(), d.origin, d.basis.y, config)

func _process(delta: float) -> void:
	_elapsed += delta
	if _elapsed < 0.1:
		return
	_elapsed = 0
	distances = current_clearance()
	if enabled:
		var closest := minf(distances.x, minf(distances.y, distances.z))
		runtime_message = "已越界" if closest < -Geometry.CONTACT_M else ("触及边界" if closest <= Geometry.CONTACT_M else ("接近边界" if closest <= float(config.warning) else "围墙保护中"))
		runtime_message += " · 阻止越界" if config.block else " · 仅预警"
	else:
		runtime_message = "电子围墙未启用"

func capture_limit(key: String) -> void:
	var points := current_points()
	if points.is_empty():
		message = "工作装置几何不可用"
		return
	var d := datum()
	var ext := Geometry.extremities(points, d.origin, d.basis.y)
	config[key] = maxf(0, float(ext[key]))
	markers = PackedVector3Array([ext[key + "_point"]])
	save_config()
	message = "已按当前完整工作装置设置边界"

func sample_wall(two_points: bool) -> void:
	var d := datum()
	var vertical: Vector3 = Vector3.UP if int(config.vertical) == 0 else d.basis.y
	if two_points:
		if presentation == null:
			return
		var reference: Variant = reference_point()
		if not reference is Vector3:
			message = "属具参考点不可用"
			return
		var point: Vector3 = reference
		if first_sample.is_empty():
			first_sample = {"point": point, "datum": d, "vertical": vertical,
				"tool": presentation.get_active_attachment_id(), "base": presentation.get_frame_node("base_link").global_transform}
			markers = PackedVector3Array([point])
			message = "已采样第一点；移动工作装置后采样第二点"
			return
		var base: Transform3D = presentation.get_frame_node("base_link").global_transform
		var old: Transform3D = first_sample.base
		if old.origin.distance_to(base.origin) > 0.002 or old.basis.get_rotation_quaternion().angle_to(base.basis.get_rotation_quaternion()) > 0.001 or first_sample.tool != presentation.get_active_attachment_id() or not Vector3(first_sample.vertical).is_equal_approx(vertical):
			first_sample.clear()
			message = "采样期间底盘、属具或竖向已改变，请重新采样"
			return
		draft_wall = Geometry.two_point_wall(first_sample.point, point, vertical, d.origin)
		markers.append(point)
		first_sample.clear()
	else:
		var swing: Node3D = presentation.get_frame_node("upper_structure_link")
		if swing == null:
			return
		var forward: Vector3 = -swing.global_basis.z
		if controller != null and controller._jolt_runtime != null:
			forward *= -controller._jolt_runtime._local_forward_sign()
		var normal := forward - vertical * forward.dot(vertical)
		var furthest := -INF
		var point := d.origin
		for p in current_points():
			var projection := (p - d.origin).dot(forward)
			if projection > furthest:
				furthest = projection
				point = p
		draft_wall = Geometry.wall(point, normal, d.origin)
		markers = PackedVector3Array([point])
	message = String(draft_wall.get("error", "墙面已预览，点击确认墙面使其生效"))
	if draft_wall.has("error"):
		draft_wall.clear()

func confirm_wall() -> void:
	if draft_wall.is_empty():
		message = "请先完成有效墙面采样"
		return
	config.merge(draft_wall, true)
	draft_wall.clear()
	save_config()
	message = "平面墙已固定于世界"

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
		for i in 3:
			if clearance[i] < baseline[i] - Geometry.EPS and baseline[i] > 0:
				# Approach braking is independent of warning preference.
				braking_scale = minf(braking_scale, clampf(baseline[i] / 0.20, 0.0, 1.0))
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

func _frames_clearance(frames: Dictionary, _previous: Dictionary, geometry: Array, _d: Transform3D) -> Vector3:
	var points := PackedVector3Array()
	var projected: Dictionary = presentation.project_fence_frames(frames)
	for box in geometry:
		var source: Node3D = presentation.get_frame_node(box.frame)
		var correction: Transform3D = projected[box.frame] * source.global_transform.affine_inverse()
		for p in box.points:
			points.append(correction * p)
	var origin: Vector3 = projected.upper_structure_link.origin
	var up: Vector3 = projected.base_link.basis.y.normalized()
	return Geometry.clearance(points, origin, up, config)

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
	for face in 3:
		if after[face] < before[face] - Geometry.EPS and before[face] > 0:
			demand = minf(demand, clampf(before[face] / 0.20, 0.0, 1.0))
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
func travel_scale(runtime: Node, direction: float, yaw: float) -> float:
	if not enabled or not config.block or int(config.scheme) != 1 or not config.side_on or not config.wall_valid:
		return 1.0
	var d := datum()
	var points := current_points()
	var baseline := Geometry.clearance(points, d.origin, d.basis.y, config)
	var forward: Vector3 = runtime._vehicle_forward_world()
	var movement := forward * direction * 0.20
	var turn := Basis(d.basis.y, yaw * 0.03)
	var future := PackedVector3Array()
	for p in points:
		future.append(d.origin + turn * (p - d.origin) + movement)
	var clearance := Geometry.clearance(future, d.origin + movement, d.basis.y, config)
	if clearance.z >= baseline.z - Geometry.EPS:
		return 1.0
	return clampf(baseline.z / 0.5, 0.0, 1.0)

func limit_chassis_velocity(runtime: Node) -> void:
	if not enabled or not config.block or int(config.scheme) != 1 or not config.side_on or not config.wall_valid:
		return
	var points := current_points()
	if points.is_empty():
		return
	var body: RigidBody3D = runtime._body
	var up := body.global_basis.y.normalized()
	var normal: Vector3 = config.wall_normal
	var planar_normal := normal - up * normal.dot(up)
	var length := planar_normal.length()
	if length < 0.001:
		return
	planar_normal /= length
	var clearance := INF
	for point in points:
		clearance = minf(clearance, -(point - Vector3(config.wall_point)).dot(normal))
	var cap := maxf(0.0, clearance) / 0.25
	var closing := body.linear_velocity.dot(planar_normal) * length
	if closing > cap:
		body.linear_velocity -= planar_normal * ((closing - cap) / length)
	var yaw := body.angular_velocity.dot(up)
	var angular_closing := 0.0
	for point in points:
		angular_closing = maxf(angular_closing, (up * yaw).cross(point - body.global_position).dot(normal))
	if angular_closing > cap:
		body.angular_velocity -= up * yaw * (1.0 - cap / angular_closing)
