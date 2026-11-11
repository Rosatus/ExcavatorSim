class_name SurfaceJobExecutor
extends RefCounted

const Planner := preload("res://scripts/surface_job_planner.gd")
const Solver := preload("res://scripts/assist_rate_solver.gd")
const JOINTS := ["boom_joint", "arm_joint", "bucket_joint"]
var state := "idle"
var reason := ""
var stations: Array = []
var station_index := -1
var vertex_index := 0
var completed_stations := 0
var sampler: DtmSurfaceSampler
var target_surface: LandXmlSurface
var clearance := 0.0
var goal := Vector3.ZERO
var _epoch := ""
var _tick := -1
var _elapsed := 0.0
var _settled := 0.0
var _resume_state := ""
var _identity := ""
var _pass := 0
var _recut := false
var _finish_offset := 0.0
var cutting_tool := BucketSoilTool.new()
var cutting_envelope := VoxelBucketCutter.new()
var envelope_debug := {}
var _envelope_points: Array[Vector3] = []
var _envelope_radii := PackedFloat32Array()
var verification := PackedVector3Array()
var initial_heights := PackedFloat32Array()
var verification_result := {}
var drive_command := Vector2.ZERO
var _stale := 0.0
var _zone_generation := -1
var _heading := Vector3.ZERO
var simple_mode := false
var dump_right := true
var soil_payload := Callable()
var soil_visual := Callable()
var dump_cycles := 0
var skipped_vertices := 0
var _swing_home := 0.0
var _carry_bucket := 0.0
var _after_dump := "approach"
var _pre_dump_goal := Vector3.ZERO
var _dump_release_id := ""
var _continuous_cut := false
var _bite_distance := 0.18
var _sweep_start := Vector3.ZERO
var local_commands: Dictionary = {}
var _local_targets: Dictionary = {}
var _dump_target := 0.0
var safety_height := Callable()
var _corridor_points := PackedVector2Array()
var _corridor_heights: Dictionary = {}
var _corridor_timer := 0.0
var _footprint := 2.5
var transfers := 0
var travel_m := 0.0
var _previous_position := Vector3.ZERO
var _last_remaining := INF
var _stalled_passes := 0
const LOAD_TARGET := 0.85
const SLEW_TAIL_GAIN := 4.0
## Cartesian bucket positioning: conservative tooth deceleration of the boom/
## arm/bucket chain (the tooth reaches ~1 m/s within 0.6 s) and its jerk-reversal lag.
const TASK_DECEL_M_S2 := 2.0
const TASK_LAG_S := 0.12
const TASK_TAIL_SCALE := 1.5
## Arrival gates require rest, not a fixed dwell after entering the window.
const REACHED_SPEED_M_S := 0.02
const REACHED_DWELL_S := 0.05
## Capture, not drive authority: covers the largest precise arrival window
## (6 cm wheel reverse; tracked 5 cm) on each world axis before soil can change.
const CORRIDOR_CAPTURE_MARGIN := 0.06

static func capacity_distance(payload: Dictionary, width: float, depth: float) -> float:
	var capacity := float(payload.get("visual_bucket_capacity_m3", payload.get("bucket_capacity_m3", 0.0)))
	var remaining := maxf(0.0, capacity * LOAD_TARGET - float(payload.get("bucket_volume_m3", 0.0)))
	# Loose material occupies more bucket volume than its in-situ prism.
	return remaining / maxf(width * depth * 1.25, 0.001)

## Time-optimal single-joint slew through the exact accel/jerk command chain:
## a brake-to-rest envelope with jerk-reversal lag, then a linear tail. The
## previous law used half the available deceleration and a 1.8/s tail.
func _joint_command(ctx: EquipmentKinematicsContext, joint: String, target: float) -> float:
	var error := target - float(ctx.joint_positions.get(joint, 0.0))
	var velocity := float(ctx.joint_velocities.get(joint, 0.0))
	var limits: Vector2 = ctx.joint_accel_limits.get(joint, Vector2(0.5, 1.0))
	var ceiling := ctx.effective_ceiling(joint, error)
	var rate := MotionProfile.joint_rate(error, velocity, limits.x, limits.y, ceiling, SLEW_TAIL_GAIN, ctx.delta)
	return ctx.command_for_velocity(joint, rate)

func _joint_reached(ctx: EquipmentKinematicsContext, joint: String, target: float) -> bool:
	return absf(target - float(ctx.joint_positions.get(joint, 0.0))) < 0.001 and absf(float(ctx.joint_velocities.get(joint, 0.0))) < 0.003

func _begin_dump(ctx: EquipmentKinematicsContext, next: String) -> void:
	_swing_home = float(ctx.joint_positions.swing_joint)
	_dump_target = _swing_home + (-PI / 2.0 if dump_right else PI / 2.0)
	if station_index >= 0 and bool(stations[station_index].get("sector", false)):
		var pivot: Vector3 = ctx.joint_pivot_world.swing_joint
		var side: Vector3 = Vector3.UP.cross(stations[station_index].forward)
		var safe := false
		for turn in ([-PI / 2.0, PI / 2.0] if dump_right else [PI / 2.0, -PI / 2.0]):
			var drop := pivot + Basis(Vector3.UP, turn) * (ctx.bucket_ref_world - pivot)
			if absf((drop - ctx.chassis_transform.origin).dot(side)) > _footprint + 0.8:
				_dump_target = _swing_home + turn
				safe = true
				break
		if not safe:
			fail("当前姿态没有避开支撑和转场通道的卸土位置")
			return
	_after_dump = next
	_pre_dump_goal = goal
	_carry_bucket = float(ctx.joint_positions.bucket_joint)
	goal = ctx.bucket_ref_world
	goal.y = clearance + 0.5
	transition("dump_lift")

func configure_tool(contract: Dictionary, zone: VoxelWorkZone) -> bool:
	return cutting_tool.configure(contract) and cutting_envelope.configure(contract, zone.voxel_scale_m, zone.layout)

## Use the exact cutter brush geometry, including its voxel-radius dilation.
## This is a read-only envelope query; only the ordinary soil authority cuts.
func _cut_contact(ctx: EquipmentKinematicsContext) -> Vector3:
	var pose := cutting_tool.compose_snapshot(ctx.bucket_link, ctx.bucket_link, true, "envelope")
	var paths := cutting_envelope._build_sy135_native_paths(pose)
	var lowest := ctx.bucket_ref_world
	envelope_debug = {}
	_envelope_points.clear()
	_envelope_radii.clear()
	for path in paths:
		var points: PackedVector3Array = path.points_voxels
		var radii: PackedFloat32Array = path.radii_voxels
		var path_low := INF
		for i in points.size():
			var p: Vector3 = cutting_envelope.layout.voxel_to_world(points[i], cutting_envelope.voxel_scale_m)
			p.y -= radii[i] * cutting_envelope.voxel_scale_m
			_envelope_points.append(p)
			_envelope_radii.append(radii[i] * cutting_envelope.voxel_scale_m)
			path_low = minf(path_low, p.y)
			if p.y < lowest.y:
				lowest = p
		envelope_debug[path.path_id] = path_low
	envelope_debug["point"] = lowest
	return lowest

func active() -> bool:
	return state in ["select", "lift", "navigate", "orient", "approach", "cut", "sweep", "verify", "finish_lift", "dump_lift", "dump_swing", "dump_open", "dump_close", "dump_return"]

func start(plan: Dictionary, surface: LandXmlSurface, measurement: DtmSurfaceSampler,
		physics_snapshot: Dictionary, ctx: EquipmentKinematicsContext, identity: String) -> bool:
	if ctx == null or not String(plan.get("error", "")).is_empty():
		reason = String(plan.get("error", "运动学不可用"))
		return false
	stations = plan.stations.duplicate(true)
	local_commands.clear()
	_local_targets.clear()
	_footprint = float(plan.get("footprint", 2.5))
	transfers = 0
	travel_m = 0.0
	_previous_position = ctx.chassis_transform.origin
	_corridor_points.clear()
	_corridor_heights.clear()
	if plan.has("footprint") and not _capture_corridor(ctx.chassis_transform.origin):
		return false
	verification = plan.get("verification", PackedVector3Array()).duplicate()
	initial_heights = plan.get("initial_heights", PackedFloat32Array()).duplicate()
	verification_result = {}
	target_surface = surface
	sampler = measurement
	_zone_generation = sampler.zone.readiness.generation
	_heading = physics_snapshot.vehicle_forward_world
	_swing_home = float(ctx.joint_positions.get("swing_joint", 0.0))
	dump_cycles = 0
	skipped_vertices = 0
	_stale = 0
	_recut = false
	_continuous_cut = false
	_finish_offset = 0.0
	drive_command = Vector2.ZERO
	_epoch = String(physics_snapshot.get("authority_epoch", ""))
	_identity = identity
	_tick = -1
	completed_stations = 0
	station_index = -1
	clearance = ctx.bucket_ref_world.y
	for station in stations:
		for vertex in station.vertices:
			clearance = maxf(clearance, float(vertex.initial_height) + 0.65)
	reason = ""
	transition("select")
	return true

func transition(next: String) -> void:
	state = next
	_elapsed = 0
	_settled = 0

func cancel(why := "operator_cancelled") -> void:
	local_commands.clear()
	drive_command = Vector2.ZERO
	state = "cancelled"
	reason = why

func fail(why: String) -> void:
	local_commands.clear()
	drive_command = Vector2.ZERO
	state = "failed"
	reason = why

func pause(why: String) -> void:
	local_commands.clear()
	drive_command = Vector2.ZERO
	if active():
		_resume_state = state
		state = "paused"
		reason = why

func resume() -> bool:
	if state != "paused":
		return false
	transition(_resume_state)
	reason = ""
	return true

func snapshot() -> Dictionary:
	return {"state": state, "reason": reason, "station": station_index,
		"transfers": transfers, "travel_m": travel_m,
		"count": stations.size(), "completed": completed_stations, "vertex": vertex_index,
		"verification": verification_result, "dump_cycles": dump_cycles, "simple_mode": simple_mode, "skipped_vertices": skipped_vertices}

func verify_surface() -> bool:
	if verification.is_empty() or initial_heights.size() != verification.size():
		fail("复测计划不完整")
		return false
	var points := PackedVector2Array()
	for p in verification:
		points.append(Vector2(p.x, p.z))
	var heights := sampler.heights_at(points)
	var low := INF
	var high := -INF
	var accepted := true
	for i in heights.size():
		if not is_finite(heights[i]):
			fail("最终复测缺失")
			return false
		var error := heights[i] - verification[i].y
		accepted = accepted and Planner.grade_accepted(verification[i].y, initial_heights[i], heights[i])
		low = minf(low, error)
		high = maxf(high, error)
	verification_result = {"samples": heights.size(), "minimum_error_m": low, "maximum_error_m": high}
	if not accepted:
		fail("整面复测未达标：%+.3f ～ %+.3f m" % [low, high])
		return false
	return true

## Returns logical joint commands; the host owns drive/equipment arbitration.
func step(delta: float, physics: Dictionary, ctx: EquipmentKinematicsContext,
		identity: String, navigation: WaypointDriver) -> Vector4:
	if not active():
		return Vector4.ZERO
	drive_command = Vector2.ZERO
	local_commands.clear()
	if ctx == null or String(physics.get("authority_epoch", "")) != _epoch or identity != _identity:
		fail("设备或世界已改变")
		return Vector4.ZERO
	if not is_instance_valid(sampler.zone) or sampler.zone.readiness.generation != _zone_generation:
		fail("地形已重置")
		return Vector4.ZERO
	_elapsed += delta
	if _elapsed > 60:
		fail("作业阶段无进展：" + state)
		return Vector4.ZERO
	var tick := int(physics.get("physics_tick", -1))
	if tick <= _tick:
		_stale += delta
		if _stale > 0.25:
			fail("物理状态过期")
		return Vector4.ZERO
	_stale = 0
	_tick = tick
	travel_m += Vector2(ctx.chassis_transform.origin.x - _previous_position.x, ctx.chassis_transform.origin.z - _previous_position.z).length()
	_previous_position = ctx.chassis_transform.origin
	_corridor_timer += delta
	if state == "navigate" and _corridor_timer > 0.25:
		_corridor_timer = 0.0
		if not _corridor_safe():
			fail("转场通道地形已改变或缺测")
			navigation.cancel("unsafe_corridor")
			return Vector4.ZERO
	var payload: Dictionary = soil_payload.call() if soil_payload.is_valid() else {}
	if not simple_mode and state in ["cut", "sweep", "verify"] and float(payload.get("fill_ratio", 0.0)) >= LOAD_TARGET:
		_begin_dump(ctx, "approach")
	if state == "dump_lift" and reached(ctx, delta):
		transition("dump_swing")
	if state in ["dump_swing", "dump_return"]:
		var target := _dump_target if state == "dump_swing" else _swing_home
		if _joint_reached(ctx, "swing_joint", target):
			if state == "dump_swing":
				transition("dump_open")
			else:
				dump_cycles += 1
				if _after_dump == "approach":
					_begin_vertex(ctx)
				elif _after_dump == "verify":
					goal = _pre_dump_goal
					transition("verify")
				else:
					goal = ctx.bucket_ref_world
					goal.y = clearance
					transition(_after_dump)
			return Vector4.ZERO
		return Vector4(_joint_command(ctx, "swing_joint", target), 0, 0, 0)
	if state == "dump_open":
		var visual: Dictionary = soil_visual.call() if soil_visual.is_valid() else {}
		var event_id := String(visual.get("accepted_dump_event_id", ""))
		if not event_id.is_empty() and event_id != _dump_release_id:
			_dump_release_id = event_id
		# Off-zone exports drain the authoritative bucket without a terrain
		# deposit event. Actual remaining payload also covers that valid unload.
		if _elapsed > 0.5 and float(payload.get("bucket_volume_m3", INF)) < 0.003:
			transition("dump_close")
			return Vector4.ZERO
		var gate := float(visual.get("opening_down_dot", -1.0)) >= float(visual.get("effective_dump_threshold", 0.5)) + 0.1
		return Vector4(0, 0, 0, 0.0 if gate else 0.65)
	if state == "dump_close":
		if _joint_reached(ctx, "bucket_joint", _carry_bucket):
			transition("dump_return")
		return Vector4(0, 0, 0, _joint_command(ctx, "bucket_joint", _carry_bucket))
	if state == "select":
		var next := Planner.nearest(stations, ctx.chassis_transform.origin)
		if next < 0:
			if station_index < 0:
				transition("completed")
				return Vector4.ZERO
			goal = ctx.bucket_ref_world
			goal.y = clearance
			transition("finish_lift")
		else:
			station_index = next
			vertex_index = 0
			# A previous cut can cover neighbouring cells. Check before lifting,
			# slewing or travelling to a cell that no longer needs excavation.
			if _skip_finished_vertices():
				return Vector4.ZERO
			_local_targets.clear()
			_last_remaining = INF
			_stalled_passes = 0
	if state == "select":
		_pass = 0
		goal = ctx.bucket_ref_world
		goal.y = clearance
		transition("lift")
	if state == "finish_lift" and reached(ctx, delta):
		if not simple_mode and float(payload.get("bucket_volume_m3", 0.0)) >= 0.003:
			_begin_dump(ctx, "finish_lift")
			return Vector4.ZERO
		if verify_surface():
			transition("completed")
		return Vector4.ZERO
	if state == "lift":
		if reached(ctx, delta):
			var position: Vector3 = stations[station_index].position
			var station_offset := position - ctx.chassis_transform.origin
			station_offset.y = 0
			if station_offset.length() < (0.10 if bool(physics.get("locomotion_mode", "tracked") == "wheeled") else 0.05):
				transition("orient")
			else:
				if not _corridor_safe():
					fail("转场通道地形已改变或缺测")
					return Vector4.ZERO
				var reverse := station_offset.dot(physics.vehicle_forward_world) < 0
				if not navigation.start(PackedVector3Array([position]), physics, {"reverse": reverse}):
					fail("转场路线不可用")
				else:
					transfers += 1
					transition("navigate")
			return Vector4.ZERO
	if state == "navigate":
		if navigation.state == "completed":
			transition("orient")
		elif navigation.state in ["failed", "cancelled"]:
			fail("转场失败：" + navigation.reason)
		return Vector4.ZERO
	if state == "orient":
		if bool(stations[station_index].get("sector", false)):
			return _sector_orient(ctx)
		var forward: Vector3 = physics.vehicle_forward_world
		var f := Vector2(forward.x, forward.z).normalized()
		var right := Vector2(-f.y, f.x)
		var work_point: Vector3 = stations[station_index].vertices[0].target
		var direction := work_point - ctx.chassis_transform.origin
		var desired := Vector2(direction.x, direction.z).normalized()
		var error := atan2(right.dot(desired), f.dot(desired))
		var velocity: Vector3 = physics.linear_velocity
		var yaw := -Vector3(physics.angular_velocity).y
		if Vector2(velocity.x, velocity.z).length() > 0.025:
			return Vector4.ZERO
		if absf(error) < deg_to_rad(0.1) and absf(yaw) < 0.005:
			_settled += delta
			if _settled > 0.3:
				_begin_vertex(ctx)
		else:
			_settled = 0
			var turn := clampf((1.8 * error - 0.6 * yaw) / 3.1, -0.2, 0.2)
			drive_command = Vector2(turn, -turn)
		return Vector4.ZERO
	if state == "approach":
		if reached(ctx, delta):
			var point: Vector3 = stations[station_index].vertices[vertex_index].target
			var actual := sampler.height_at(Vector2(point.x, point.z))
			if not is_finite(actual):
				fail("切削点实测缺失")
				return Vector4.ZERO
			goal = point
			goal += stations[station_index].axis * _finish_offset
			# Simple digging has no bucket-capacity cycle: descend directly to
			# design grade. Normal digging takes a substantial bite, then unloads.
			goal.y = point.y - Planner.TOLERANCE * 0.5 if _recut else (point.y if simple_mode else maxf(point.y, actual - 0.6))
			if not simple_mode:
				var width := float(stations[station_index].vertices[vertex_index].get("lane_width", 1.0))
				var depth := maxf(actual - goal.y, 0.05)
				var last: Vector3 = stations[station_index].vertices[-1].target
				var available := maxf(0.18, (point - last).dot(stations[station_index].axis))
				_bite_distance = clampf(capacity_distance(payload, width, depth), 0.18, minf(0.8, available))
			_recut = false
			transition("cut")
	if state == "cut" and reached(ctx, delta):
		_sweep_start = ctx.bucket_ref_world
		transition("sweep")
	var sweep_distance := (_sweep_start - ctx.bucket_ref_world).dot(stations[station_index].axis) if station_index >= 0 else 0.0
	if state == "sweep" and _elapsed >= 1.0 and (simple_mode or sweep_distance >= _bite_distance) and absf((_cut_contact(ctx) - goal).y) < 0.005:
		if not simple_mode and float(payload.get("bucket_volume_m3", 0.0)) >= 0.003:
			_begin_dump(ctx, "verify")
			return Vector4.ZERO
		transition("verify")
		return Vector4.ZERO
	if state == "verify":
		if _elapsed < 0.3:
			return Vector4.ZERO
		var point: Vector3 = stations[station_index].vertices[vertex_index].target
		var actual := _row_height(vertex_index)
		if not is_finite(actual):
			fail("复测缺失")
		elif actual <= point.y + Planner.TOLERANCE:
			vertex_index += 1
			_pass = 0
			_finish_offset = 0.0
			if vertex_index == stations[station_index].vertices.size():
				stations[station_index].complete = true
				completed_stations += 1
				transition("select")
			else:
				var next_point: Vector3 = stations[station_index].vertices[vertex_index].target
				# Adjacent simple-mode rows share the same cutting plane. Keep the
				# bucket engaged instead of returning to transport clearance.
				if simple_mode and absf(next_point.y - point.y) < 0.02 and next_point.distance_to(point) < 0.3:
					goal = next_point
					_continuous_cut = true
					transition("cut")
				else:
					_begin_vertex(ctx)
		else:
			_pass += 1
			_stalled_passes = _stalled_passes + 1 if actual >= _last_remaining - 0.005 else 0
			_last_remaining = actual
			if _stalled_passes >= 3:
				fail("当前姿态无法继续有效切削，请调整停车位置或缩小设计范围")
				return Vector4.ZERO
			if _pass > 25:
				fail("切削未达到设计面")
			else:
				var next_height := point.y - Planner.TOLERANCE * 0.5 if simple_mode else minf(goal.y - 0.08, actual - 0.6)
				if goal.y <= point.y - Planner.TOLERANCE * 0.49:
					# Re-enter from clear air when the cutter has lost engagement;
					# oscillating inside its own cleared cavity cannot admit a cut.
					_recut = true
					# Change the entry footprint instead of repeating an identical
					# sweep inside an already cleared cavity. Grade stays bounded.
					_finish_offset = 0.12 if _pass % 2 == 0 else -0.12
					_begin_vertex(ctx)
					return Vector4.ZERO
				goal = point
				goal += stations[station_index].axis * _finish_offset
				# SDF interpolation and brush admission need a measured finish
				# correction. Bound it inside half the accepted grade tolerance.
				goal.y = maxf(point.y - Planner.TOLERANCE * 0.5, next_height)
				if not simple_mode:
					# Re-enter after unloading instead of traversing to the next
					# bite directly from the raised transport pose.
					_begin_vertex(ctx)
				else:
					transition("cut")
		return Vector4.ZERO
	if state not in ["lift", "approach", "cut", "sweep", "finish_lift", "dump_lift"]:
		return Vector4.ZERO
	var offset := goal - ctx.bucket_ref_world
	var axis: Vector3 = stations[station_index].axis
	if state in ["lift", "finish_lift", "dump_lift"]:
		axis = ctx.horizontal
	if state in ["approach", "cut", "sweep"] and absf(offset.dot(Vector3(-axis.z, 0, axis.x))) > 0.12:
		fail("目标超出当前作业平面")
		return Vector4.ZERO
	var contact := _cut_contact(ctx) if state in ["cut", "sweep"] else ctx.bucket_ref_world
	if state in ["cut", "sweep"]:
		if bool(stations[station_index].get("sector", false)):
			var forward: Vector3 = stations[station_index].forward
			if not _support_clear(ctx.chassis_transform.origin, forward):
				fail("切削包络接近底盘支撑区，已停止")
				return Vector4.ZERO
		offset = goal - contact
	var columns := ctx.rate_columns(contact, JOINTS)
	var tooth_columns := ctx.rate_columns(ctx.bucket_ref_world, JOINTS)
	var normal := Vector3.ZERO
	var tangent := Vector3.ZERO
	for i in 3:
		normal[i] = Vector3(columns[JOINTS[i]]).y
		tangent[i] = Vector3(tooth_columns[JOINTS[i]]).dot(axis)
	var transport := ctx.chassis_point_velocity(ctx.bucket_ref_world) + ctx.tool_point_velocity
	var cutting := state in ["cut", "sweep"]
	# Enter outboard, then pull the teeth towards the machine as depth grows.
	# The complete brush envelope still limits vertical depth; a switching
	# lowest brush must not drag the axial control reference around the bucket.
	var axial_goal := goal
	if state == "cut" and not _continuous_cut:
		axial_goal += axis * 0.45 * clampf((contact.y - goal.y) / maxf(clearance - goal.y, 0.1), 0.0, 1.0)
	var axial_error := (axial_goal - ctx.bucket_ref_world).dot(axis)
	# Loaded cuts retain the validated carry trajectory; faster Cartesian
	# motion changes bucket pitch and can spill material onto finished rows.
	var gain := 3.0 if simple_mode else 2.0
	var travel_speed := 1.1 if simple_mode else 0.65
	var cut_speed := 0.6 if simple_mode else 0.3
	# Brake-to-rest profile on each task axis using the measured joint-driven
	# tool velocity. The old saturated P law (gain 2-3/s) crawled through an
	# exponential tail and still ignored the jerk-limited actuator lag.
	var joint_rates := Vector3.ZERO
	for i in 3:
		joint_rates[i] = float(ctx.joint_velocities.get(JOINTS[i], 0.0))
	var vertical_rate := normal.dot(joint_rates)
	var axial_rate := tangent.dot(joint_rates)
	var vertical_limit := cut_speed if cutting and offset.y < 0.0 else travel_speed
	var vertical := MotionProfile.approach_rate(offset.y, vertical_rate, vertical_limit, TASK_DECEL_M_S2, gain * TASK_TAIL_SCALE, TASK_LAG_S)
	var axial := -0.18 if state == "sweep" else MotionProfile.approach_rate(axial_error, axial_rate, travel_speed, TASK_DECEL_M_S2, gain * TASK_TAIL_SCALE, TASK_LAG_S)
	var solved := Solver.solve_surface(normal, tangent,
		vertical - transport.y,
		axial - transport.dot(axis), 0.04, ctx, JOINTS,
		ctx.tooth_contact_preference(_envelope_points, Vector3.UP) if cutting else Vector3.ZERO)
	var command: Vector3 = solved.commands
	return Vector4(0, command.x, command.y, command.z)

func _support_clear(origin: Vector3, forward: Vector3) -> bool:
	# The cutter dilates every path point in all directions, not only down.
	# Its near edge must stay outside support even when its centre is clear.
	for i in _envelope_points.size():
		if (_envelope_points[i] - origin).dot(forward) - _envelope_radii[i] < _footprint:
			return false
	return true

func reached(ctx: EquipmentKinematicsContext, delta: float) -> bool:
	var error := ctx.bucket_ref_world - goal
	# Tooth speed from the joint chain plus chassis transport; arrival must be
	# at rest so the next phase starts without inherited momentum.
	var speed := (ctx.chassis_point_velocity(ctx.bucket_ref_world) + ctx.tool_point_velocity + _joint_tool_velocity(ctx)).length()
	var inside := false
	if state == "cut":
		var contact_error := _cut_contact(ctx) - goal
		var axis: Vector3 = stations[station_index].axis
		inside = absf(contact_error.y) < 0.005 and absf(error.dot(axis)) < 0.015
	else:
		inside = error.length() < 0.035
	if inside and speed < REACHED_SPEED_M_S:
		_settled += delta
	else:
		_settled = 0
	return _settled > REACHED_DWELL_S

func _joint_tool_velocity(ctx: EquipmentKinematicsContext) -> Vector3:
	var columns := ctx.rate_columns(ctx.bucket_ref_world, JOINTS)
	var velocity := Vector3.ZERO
	for joint in JOINTS:
		velocity += Vector3(columns[joint]) * float(ctx.joint_velocities.get(joint, 0.0))
	return velocity

## Re-measure the full planned width, including shoulders, from current SDF.
## Shared by post-cut verification and pre-entry admission: a long sweep may
## already have finished several later rows, but its distance alone proves nothing.
func _row_height(index: int) -> float:
	var vertex: Dictionary = stations[station_index].vertices[index]
	var point: Vector3 = vertex.target
	var actual := sampler.height_at(Vector2(point.x, point.z))
	if not is_finite(actual):
		return NAN
	var axis: Vector3 = vertex.get("sample_axis", stations[station_index].axis)
	var side := Vector3(-axis.z, 0, axis.x)
	var half_width := float(vertex.get("lane_width", 1.0)) * 0.5
	for sample in verification:
		if absf((sample - point).dot(axis)) < 0.01 and absf((sample - point).dot(side)) < half_width:
			var measured := sampler.height_at(Vector2(sample.x, sample.z))
			if not is_finite(measured):
				return NAN
			actual = maxf(actual, measured)
	return actual

## True means this station is finished or measurement failed; no motion needed.
func _skip_finished_vertices() -> bool:
	# Never lower into a row merely because it was present in the initial plan.
	# Recheck after unloading too: deposits may have changed previously cut rows.
	while vertex_index < stations[station_index].vertices.size():
		var actual := _row_height(vertex_index)
		if not is_finite(actual):
			fail("进刀前复测缺失")
			return true
		var point: Vector3 = stations[station_index].vertices[vertex_index].target
		if actual > point.y + Planner.TOLERANCE:
			break
		vertex_index += 1
		skipped_vertices += 1
		_pass = 0
		_recut = false
		_finish_offset = 0.0
	if vertex_index == stations[station_index].vertices.size():
		stations[station_index].complete = true
		completed_stations += 1
		transition("select")
		return true
	return false

func _begin_vertex(_ctx: EquipmentKinematicsContext) -> void:
	if _skip_finished_vertices():
		return
	_continuous_cut = false
	goal = stations[station_index].vertices[vertex_index].target
	goal += stations[station_index].axis * _finish_offset
	goal += stations[station_index].axis * 0.45
	goal.y = clearance
	transition("approach")


func _capture_corridor(origin: Vector3) -> bool:
	_corridor_points.clear()
	_corridor_heights.clear()
	if not safety_height.is_valid():
		reason = "安全通道测量不可用"
		return false
	# Sector parking can advance first and then retreat past the initial pose.
	# Capture every planned leg, not only the farthest endpoint on one side.
	var positions := {origin: true}
	for station in stations:
		positions[station.position] = true
	var samples := {}
	var previous := origin
	for position in positions:
		for point in _corridor_baseline_samples(previous, position):
			samples[point] = true
		previous = position
	var low := INF
	var high := -INF
	for point in samples:
		var height: float = safety_height.call(point)
		if not is_finite(height):
			reason = "安全通道存在缺测"
			return false
		_corridor_points.append(point)
		_corridor_heights[point] = height
		low = minf(low, height)
		high = maxf(high, height)
	if high - low > 0.25:
		reason = "安全通道不平整，请重新选择停车位置"
		return false
	return true


func _corridor_baseline_samples(from: Vector3, to: Vector3) -> PackedVector2Array:
	# A real chassis may track or settle beside the ideal line. Capture a bounded
	# centre band now; never invent a baseline from changed ground during travel.
	# Its 12 cm width is smaller than one grid cell, so at each line fraction
	# the four extreme corners cover every possible snapped centre in the band.
	var centers := {}
	for x in [-CORRIDOR_CAPTURE_MARGIN, CORRIDOR_CAPTURE_MARGIN]:
		for z in [-CORRIDOR_CAPTURE_MARGIN, CORRIDOR_CAPTURE_MARGIN]:
			var shift := Vector3(x, 0.0, z)
			for center in _corridor_line_centers(from + shift, to + shift):
				centers[center] = true
	var points := PackedVector2Array()
	for center in centers:
		var position := Vector3(center.x, 0.0, center.y)
		points.append_array(Planner.corridor_samples(position, position, _footprint))
	return points


func _corridor_line_centers(from: Vector3, to: Vector3) -> PackedVector2Array:
	# Runtime sampling snaps each support disk to the 0.25 m world grid. Include
	# every snapped centre crossed by the planned line, so changing the sampling
	# phase while moving cannot invent an uncaptured edge cell on a diagonal.
	var start := Vector2(from.x, from.z)
	var finish := Vector2(to.x, to.z)
	var delta := finish - start
	var crossings: Array[float] = [0.0, 1.0]
	for axis in 2:
		if is_zero_approx(delta[axis]):
			continue
		var low := mini(floori(start[axis] / 0.25), floori(finish[axis] / 0.25))
		var high := maxi(ceili(start[axis] / 0.25), ceili(finish[axis] / 0.25))
		for cell in range(low, high + 1):
			var fraction := ((float(cell) + 0.5) * 0.25 - start[axis]) / delta[axis]
			if fraction > 0.0 and fraction < 1.0:
				crossings.append(fraction)
	crossings.sort()
	var centers := {}
	for index in crossings.size():
		centers[start.lerp(finish, crossings[index]).snapped(Vector2(0.25, 0.25))] = true
		if index > 0:
			var midpoint := (crossings[index - 1] + crossings[index]) * 0.5
			centers[start.lerp(finish, midpoint).snapped(Vector2(0.25, 0.25))] = true
	return PackedVector2Array(centers.keys())


func _corridor_safe() -> bool:
	if _corridor_points.is_empty():
		return true # Legacy caller, no sector policy.
	if not safety_height.is_valid():
		return false
	var to := _previous_position
	if station_index >= 0:
		to = stations[station_index].position
	# A vacated station may subsequently be cut. Only the CURRENT support
	# and next travel corridor must remain intact, not the whole past route.
	for point in Planner.corridor_samples(_previous_position, to, _footprint):
		if not _corridor_heights.has(point):
			return false
		var height: float = safety_height.call(point)
		var baseline: float = _corridor_heights[point]
		if not is_finite(height) or not is_finite(baseline) or absf(height - baseline) > 0.15:
			return false
	return true


func _sector_orient(ctx: EquipmentKinematicsContext) -> Vector4:
	var point: Vector3 = stations[station_index].vertices[vertex_index].target
	var radial := point - ctx.chassis_transform.origin
	radial.y = 0
	var axes: Dictionary = ctx.external.get("local_axes", {})
	if _local_targets.is_empty():
		for id in axes:
			var axis: Dictionary = axes[id]
			var desired := 0.0
			if id == "boom_fold":
				# Far work unfolds, near work folds. Settle before Cartesian motion.
				desired = lerpf(0.14, 0.02, clampf((radial.length() - 3.0) / 2.0, 0, 1))
			elif id == "boom_swing":
				desired = clampf(Vector3(stations[station_index].forward).signed_angle_to(radial.normalized(), Vector3.UP) * 0.3, -0.3, 0.3)
			_local_targets[id] = clampf(desired, float(axis.min), float(axis.max))
	var local_ready := true
	for id in _local_targets:
		var axis: Dictionary = axes[id]
		var local_error := float(_local_targets[id]) - float(axis.angle)
		local_commands[id] = clampf(local_error * 2.5 / float(axis.rate), -0.25, 0.25)
		local_ready = local_ready and absf(local_error) < 0.002
	if not local_ready:
		return Vector4.ZERO
	local_commands.clear()
	var direction := point - Vector3(ctx.joint_pivot_world.boom_joint)
	direction.y = 0
	var heading := ctx.horizontal
	heading.y = 0
	var error := heading.normalized().signed_angle_to(direction.normalized(), Vector3.UP)
	var target := float(ctx.joint_positions.swing_joint) + error
	if absf(error) < 0.002 and absf(float(ctx.joint_velocities.swing_joint)) < 0.003:
		_settled += ctx.delta
		if _settled > 0.1:
			stations[station_index].axis = heading.normalized()
			_swing_home = float(ctx.joint_positions.swing_joint)
			_begin_vertex(ctx)
	else:
		_settled = 0
	return Vector4(_joint_command(ctx, "swing_joint", target), 0, 0, 0)
