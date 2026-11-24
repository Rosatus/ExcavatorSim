extends SceneTree
const G := preload("res://scripts/electronic_fence_geometry.gd")
const Fence := preload("res://scripts/electronic_fence.gd")
const FencePanel := preload("res://scripts/electronic_fence_panel.gd")
var failures: Array[String] = []

class FixtureRuntime extends Node:
	var _articulation := KinematicArticulationState.new()
	var _body := RigidBody3D.new()
	func _vehicle_forward_world() -> Vector3:
		return Vector3.FORWARD

func apply_frames(presentation: MotionPresentation, frames: Dictionary) -> void:
	var values: Array = []
	for key in ["upper_structure_link", "boom_link", "arm_link", "bucket_link"]:
		values.append({"name": key, "transform": frames[key]})
	check(presentation.apply_physics_snapshot({"bodies": [{"name": "chassis", "transform": frames.base_link}], "kinematic_frames": values}), "apply actual visual frames")

func test_actual_equipment(model: String) -> void:
	var host := Node3D.new()
	root.add_child(host)
	var visual_root := Node3D.new()
	visual_root.name = "PresentationRoot"
	host.add_child(visual_root)
	var client := MotionClient.new()
	client.name = "MotionClient"
	client.auto_connect = false
	client.auto_reconnect = false
	client.desired_model_id = model
	host.add_child(client)
	var presentation := MotionPresentation.new()
	presentation.name = "MotionPresentation"
	host.add_child(presentation)
	presentation.set_physics_process(false)
	var rig := AttachmentRig.new()
	rig.name = "AttachmentRig"
	rig.motion_presentation_path = NodePath("../MotionPresentation")
	rig.motion_client_path = NodePath("../MotionClient")
	host.add_child(rig)
	rig.set_physics_process(false)
	var runtime := FixtureRuntime.new()
	host.add_child(runtime)
	runtime.add_child(runtime._body)
	var descriptor: Dictionary = PhysicsRigDescriptor.load_for_model(model)._data
	check(runtime._articulation.configure(descriptor, Transform3D.IDENTITY), "actual rig configured")
	apply_frames(presentation, runtime._articulation.accepted_frames())
	var fence := Node3D.new()
	fence.set_script(Fence)
	fence.config_path = "user://fence_test_isolated.cfg"
	host.add_child(fence)
	fence.set_process(false)
	check(fence.boxes().size() >= 3, "full boom arm bucket meshes discovered")
	print("FENCE_VERTEX_COUNT ", model, " ", fence.current_points().size())
	check(fence._datum_valid or fence.get_measurements().valid, "configured model datum")
	check(fence.current_points().size() > fence.boxes().size() * 8, "real vertices replace boxes")
	var snapshot: Dictionary = fence.get_measurements()
	check(is_finite(float(snapshot.high_m)) and is_finite(float(snapshot.deep_m)), "both measurements available without enabling")
	var bottom: Vector3 = fence.bottom_point()
	var old_pose: Transform3D = visual_root.transform
	visual_root.transform = Transform3D(Basis(Vector3.RIGHT, 0.2), Vector3(2, 3, 4))
	check(fence.bottom_point().distance_to(visual_root.transform * bottom) < 0.0001, "bottom rigidly follows tilted chassis")
	visual_root.transform = old_pose
	var geometry: Array = fence.boxes()
	var frames := runtime._articulation.accepted_frames()
	check(fence._frames_clearance(frames, frames, geometry, fence.datum()).is_equal_approx(fence.current_clearance()), "predicted and live geometry agree")
	fence.config.high_on = true
	fence.config.side_on = false
	fence.config.deep_on = false
	fence.capture_limit("high")
	fence.enabled = true
	fence.config.block = true
	var initial_height: float = fence.config.high
	var initial_boom := float(runtime._articulation._positions.boom_joint)
	runtime._articulation.set_commands(Vector4.ZERO)
	runtime._articulation.propose_step(1.0 / 60, Transform3D.IDENTITY, true)
	for tick in 90:
		runtime._articulation.set_commands(Vector4(0, 1, 0, 0))
		var proposal := runtime._articulation.propose_step(1.0 / 60, Transform3D.IDENTITY, true)
		proposal = fence.constrain_proposal(runtime, proposal, 1.0 / 60)
		runtime._articulation.accept_step(proposal, 1.0)
		apply_frames(presentation, runtime._articulation.accepted_frames())
		check(fence.current_clearance().x >= -0.002, "high ceiling blocks actual mesh at tick %d" % tick)
	var blocked_boom := float(runtime._articulation._positions.boom_joint)
	check(absf(blocked_boom - initial_boom) < 0.01, "boom stopped at sampled ceiling")
	for tick in 40:
		runtime._articulation.set_commands(Vector4(0, -1, 0, 0))
		var proposal := runtime._articulation.propose_step(1.0 / 60, Transform3D.IDENTITY, true)
		proposal = fence.constrain_proposal(runtime, proposal, 1.0 / 60)
		runtime._articulation.accept_step(proposal, 1.0)
		apply_frames(presentation, runtime._articulation.accepted_frames())
	check(float(runtime._articulation._positions.boom_joint) < blocked_boom - 0.005, "reverse away from ceiling resumes")
	# Initial overlap still permits retreat and other safe joint motion.
	fence.config.high = float(fence.config.high) - 0.4
	var outside_before: Vector4 = fence.current_clearance()
	runtime._articulation.set_commands(Vector4(0, -1, 0.4, 0))
	var outside_proposal := runtime._articulation.propose_step(1.0 / 60, Transform3D.IDENTITY, true)
	outside_proposal = fence.constrain_proposal(runtime, outside_proposal, 1.0 / 60)
	runtime._articulation.accept_step(outside_proposal, 1.0)
	apply_frames(presentation, runtime._articulation.accepted_frames())
	check(G.permitted(outside_before, fence.current_clearance()), "compound command never deepens initial overlap")
	fence.config.block = false
	var proposal := runtime._articulation.propose_step(1.0 / 60, Transform3D.IDENTITY, true)
	check(fence.constrain_proposal(runtime, proposal, 1.0 / 60) == proposal, "warning mode no mutation")
	# Exercise the real FK guard for both swing directions at narrow limits.
	var saved_config: Dictionary = fence.config.duplicate(true)
	fence.config.high_on = false
	fence.config.angle_on = true
	fence.config.block = true
	var current_angle: float = fence.get_measurements().angle_deg
	check(fence.set_angle_range(current_angle - 5, current_angle + 5), "narrow angular limits accepted")
	check(not fence.set_angle_range(0, 360), "equal angular limits rejected transactionally")
	var angle_before: Vector4 = fence.current_clearance()
	for sign_value in [-1.0, 1.0]:
		var swing_proposal: Dictionary = runtime._articulation._stationary_proposal(Transform3D.IDENTITY, "test")
		swing_proposal.positions.swing_joint += sign_value * 0.3
		var limited: Dictionary = fence.constrain_proposal(runtime, swing_proposal, 1.0 / 60)
		var swing_delta: float = absf(limited.positions.swing_joint - runtime._articulation._positions.swing_joint)
		check(swing_delta < 0.15 and swing_delta > 0.001, "angular guard clips each swing direction")
		check(G.permitted(angle_before, fence._frames_clearance(limited.frames, frames, fence.boxes(), fence.datum())), "FK accepted angle remains inside")
	fence.config = saved_config
	fence.config.high = initial_height
	fence.save_config()
	fence.config.high = 99.0
	fence.load_config()
	check(not fence.enabled and is_equal_approx(float(fence.config.high), initial_height), "restart loads config disabled")
	var panel := VBoxContainer.new()
	panel.set_script(FencePanel)
	host.add_child(panel)
	check(panel.cards.size() == 4 and panel.values.has("angle_start") and panel.values.has("deep"), "four boundary cards and transactional editors composed")
	var saved_switches: Dictionary = fence.config.duplicate(true)
	for key in ["high_on", "deep_on", "side_on", "angle_on"]:
		fence.config[key] = false
	panel.enable_toggle.button_pressed = true
	check(not fence.enabled and not panel.enable_toggle.button_pressed, "empty selection refuses activation")
	check("至少开启" in panel.enable_feedback.text, "activation refusal shown next to master switch immediately")
	fence.config = saved_switches
	# 3D preview is transactional and does not replace the live wall.
	fence.sample_wall(false)
	check(not fence.draft_wall.is_empty() and not fence.config.wall_valid, "front sample previews only")
	fence.confirm_wall()
	check(fence.config.wall_valid, "wall confirmation commits")
	var saved_wall: Vector3 = fence.config.wall_point
	check(fence.get_measurements().front_distance_m <= 0.002, "front capture preserves initial penetration")
	var capture: Dictionary = G.furthest(fence.current_points(), fence.datum().origin, Vector3.UP)
	check(Vector3(fence.config.wall_point).distance_to(capture.point) < 0.00001, "front passes through radial farthest point")
	var upper: Node3D = presentation.get_frame_node("upper_structure_link")
	var heading: Vector3 = upper.global_basis.z * fence._forward_sign
	heading.y = 0.0
	check(absf(Vector3(fence.config.wall_normal).dot(heading.normalized())) > 0.99999, "front normal follows upper horizontal heading")
	check(fence.config.wall_point == saved_wall, "wall stores world coordinate")
	fence.config.side_on = true
	fence.config.high_on = false
	fence.config.block = true
	fence.enabled = true
	# Place wall just ahead of the entire machine's most forward point.
	var nearest_z := INF
	for p in fence.current_points():
		nearest_z = minf(nearest_z, p.z)
	fence.config.wall_point = Vector3(0, 0, nearest_z - 0.05)
	fence.config.wall_normal = Vector3.FORWARD
	check(fence.travel_scale(runtime, 1.0, 0.0) < 0.2, "forward travel brakes near fixed wall")
	check(fence.travel_scale(runtime, -1.0, 0.0) == 1.0, "reverse travel remains available")
	# Passive chassis displacement is observed without teleport correction.
	# The existing overlap then rejects closing demand but retains retreat.
	visual_root.position.z -= 0.10
	fence._process(0.2)
	check(fence.distances.z < 0 and "越界" in fence.runtime_message, "passive displacement triggers violation alarm")
	check(fence.travel_scale(runtime, 1.0, 0.0) == 0.0, "passive overlap blocks further closing drive")
	check(fence.travel_scale(runtime, -1.0, 0.0) == 1.0, "passive overlap permits retreat")
	check(is_equal_approx(visual_root.position.z, -0.10), "fence does not teleport passive displacement")
	visual_root.position.z += 0.10
	runtime._body.linear_velocity = Vector3(1, -0.3, -2)
	fence.limit_chassis_velocity(runtime)
	check(runtime._body.linear_velocity.z >= -0.201, "closing momentum capped before wall")
	check(is_equal_approx(runtime._body.linear_velocity.x, 1.0) and is_equal_approx(runtime._body.linear_velocity.y, -0.3), "tangent and gravity velocity preserved")
	fence.config.show = false
	check(fence.travel_scale(runtime, 1.0, 0.0) < 0.2, "hidden fence still blocks")
	fence.enabled = false
	check(fence.travel_scale(runtime, 1.0, 0.0) == 1.0, "disabled fence passes travel")
	var count: int = fence.current_points().size()
	check(rig.request_tool("gb12"), "mount rotating attachment")
	check(fence.current_points().size() != count, "geometry rebuilt for mounted attachment")
	# Local joint sweep includes the full mounted attachment.
	fence.config.block = true
	fence.enabled = true
	fence.config.side_on = false
	fence.config.high_on = true
	fence.capture_limit("high")
	var before_local: Vector4 = fence.current_clearance()
	rig.set_axes_for_test(Vector2(1, 1))
	rig._physics_process(1.0 / 60)
	check(G.permitted(before_local, fence.current_clearance()), "attachment tilt/rotate cannot deepen violation")
	check(fence.reference_point() is Vector3, "mounted tool has actual reference point")
	# Scene identity prevents a world-fixed wall leaking into another map.
	fence.save_config()
	var file := ConfigFile.new()
	file.load(fence.config_path)
	file.set_value("fence", "scene", "different-map")
	file.save(fence.config_path)
	fence.load_config()
	check(not fence.enabled and not fence.config.wall_valid and not fence.config.high_valid and not fence.config.deep_valid, "map change invalidates all world planes")
	file = ConfigFile.new()
	file.set_value("fence", "high", 12.0)
	file.save(fence.config_path)
	fence.load_config()
	check(not fence.enabled and not fence.config.high_valid and FileAccess.file_exists(fence.config_path + ".v1.bak"), "legacy config backed up without boundary migration")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(fence.config_path + ".v1.bak"))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(fence.config_path))
	host.free()

func _init() -> void:
	call_deferred("run")

func check(value: bool, label: String) -> void:
	if not value:
		failures.append(label)

func run() -> void:
	var c := G.defaults()
	c.high_on = true
	c.deep_on = true
	c.side_on = true
	c.angle_on = true
	c.high_valid = true
	c.deep_valid = true
	c.high = 3.0
	c.deep = -2.0
	c.angle_start = 330.0
	c.angle_end = 30.0
	var points := PackedVector3Array([Vector3(0, 2, -3), Vector3(0, -4, 0), Vector3(0, -1, -1)])
	var bucket := PackedVector3Array([Vector3(0, -1, -1)])
	c.merge(G.wall(Vector3(0, 0, -4), Vector3.FORWARD, Vector3.ZERO), true)
	var r := G.measure(points, bucket, Transform3D.IDENTITY, Vector3(0, -0.5, 0), Vector3.FORWARD, c)
	check(r.valid and r.clearances.is_equal_approx(Vector4(1, 1, 1, 30)), "independent metres and angle clearances")
	check(r.high_m == 2.5 and r.deep_m == -0.5, "signed height from bottom, lower excludes arm")
	check(r.angle_deg == 0.0 and r.front_angle_deg == 0.0, "forward zero")
	check(G.clockwise(Vector3.RIGHT, Vector3.FORWARD, Vector3.UP) == 90.0, "clockwise positive")
	check(G.clockwise(Vector3.LEFT, Vector3.FORWARD, Vector3.UP) == 270.0, "counterclockwise wraps")
	check(G.angular_clearance(350, 330, 30) == 20 and G.angular_clearance(180, 330, 30) == -150, "cross-zero interval")
	check(G.angular_clearance(0, 0, 360) == -INF, "equal endpoints invalid")
	var pose := Transform3D(Basis(Vector3.FORWARD, 0.4), Vector3(3, 2, 7))
	var tilted := PackedVector3Array()
	for point in points:
		tilted.append(pose * point)
	var rotated := G.measure(tilted, PackedVector3Array([pose * bucket[0]]), pose, pose * Vector3(0, -0.5, 0), pose.basis * Vector3.FORWARD, c)
	check(absf(rotated.angle_deg) < 0.0001, "angle uses tilted chassis plane")
	check(not is_equal_approx(rotated.clearances.x, r.clearances.x), "ceiling fixed in world during tilt and translation")
	check(G.permitted(Vector4(-1, 1, 1, 1), Vector4(-0.5, 1, 1, 1)), "overlap retreat")
	check(not G.permitted(Vector4(-1, 1, 1, 1), Vector4(-1.1, 1, 1, 1)), "overlap worsening")
	check(not G.permitted(Vector4(-1, 1, 1, 1), Vector4(-0.5, -0.1, 1, 1)), "no new violation during retreat")
	check(not G.permitted(Vector4.ONE, Vector4(1, 1, 1, -1)), "angle protection participates")
	var extreme := G.furthest(points, Vector3.ZERO, Vector3.UP)
	var wall := G.wall(extreme.point, extreme.direction, Vector3.ZERO)
	c.merge(wall, true)
	var tangent := G.measure(points, bucket, Transform3D.IDENTITY, Vector3.ZERO, Vector3.FORWARD, c)
	check(absf(tangent.clearances.z) < 0.0001, "front tangent has zero distance")
	var offset_outline := PackedVector3Array([Vector3(5, 0, -1), Vector3(0, 0, -4)])
	var offset_extreme := G.furthest(offset_outline, Vector3.ZERO, Vector3.UP)
	var heading_wall := G.wall(offset_extreme.point, Vector3.FORWARD, Vector3.ZERO)
	var offset_config := c.duplicate(true)
	offset_config.merge(heading_wall, true)
	check(heading_wall.wall_point == Vector3(5, 0, -1) and heading_wall.wall_normal == Vector3.FORWARD, "new wall keeps farthest point but uses heading normal")
	check(G.measure(offset_outline, bucket, Transform3D.IDENTITY, Vector3.ZERO, Vector3.FORWARD, offset_config).front_distance_m == -3.0, "initial penetration is retained, wall is not shifted")
	points.append(Vector3(0, 0, -3.5))
	check(G.measure(points, bucket, Transform3D.IDENTITY, Vector3.ZERO, Vector3.FORWARD, c).clearances.z == -0.5, "partial crossing reports deepest negative")
	check(not G.measure(points, PackedVector3Array(), Transform3D.IDENTITY, Vector3.ZERO, Vector3.FORWARD, c).valid, "missing attachment invalidates lower plane")
	check(is_nan(G.clockwise(Vector3.UP, Vector3.FORWARD, Vector3.UP)), "degenerate direction invalid")
	check(G.severity(Vector4(INF, INF, INF, 4), c) == 1, "angular warning uses degrees")
	var view := Node3D.new()
	view.set_script(preload("res://scripts/electronic_fence_view.gd"))
	var grid := ImmediateMesh.new()
	grid.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	grid.surface_set_color(Color.WHITE)
	view.wall(grid, Vector3.ZERO, Vector3.FORWARD)
	grid.surface_end()
	var arrays := grid.surface_get_arrays(0)
	check(arrays[Mesh.ARRAY_VERTEX].size() == 49 * 2 * 6, "half-metre grid has 49 ribbons in each direction")
	check(arrays[Mesh.ARRAY_TEX_UV][0].y == 3.0 and arrays[Mesh.ARRAY_TEX_UV][12].y == 2.0, "major and minor line widths encode 3 and 2 pixels")
	view.drawing.free()
	view.hud.free()
	view.alarm.free()
	view.free()
	# Parse all integration owners and the real scene without launching gameplay.
	for path in ["res://scripts/jolt_chassis_track_runtime.gd", "res://scripts/attachment_rig.gd", "res://scripts/motion_presentation.gd", "res://scripts/game_menu_layout.gd", "res://scenes/main.tscn"]:
		check(load(path) != null, "load " + path)
	test_actual_equipment("sy135")
	test_actual_equipment("sy135neo")
	if failures.is_empty():
		print("ELECTRONIC_FENCE_TEST_PASS")
	else:
		for failure in failures:
			printerr(failure)
	quit(0 if failures.is_empty() else 1)
