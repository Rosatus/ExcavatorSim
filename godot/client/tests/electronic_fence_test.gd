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

func test_actual_equipment() -> void:
	var host := Node3D.new()
	root.add_child(host)
	var visual_root := Node3D.new()
	visual_root.name = "PresentationRoot"
	host.add_child(visual_root)
	var client := MotionClient.new()
	client.name = "MotionClient"
	client.auto_connect = false
	client.auto_reconnect = false
	client.desired_model_id = "sy135"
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
	var descriptor: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://resources/physics/sy135_physics_rig.json"))
	check(runtime._articulation.configure(descriptor, Transform3D.IDENTITY), "actual rig configured")
	apply_frames(presentation, runtime._articulation.accepted_frames())
	var fence := Node3D.new()
	fence.set_script(Fence)
	fence.config_path = "user://fence_test_isolated.cfg"
	host.add_child(fence)
	fence.set_process(false)
	check(fence.boxes().size() >= 3, "full boom arm bucket meshes discovered")
	var geometry: Array = fence.boxes()
	var frames := runtime._articulation.accepted_frames()
	check(fence._frames_clearance(frames, frames, geometry, fence.datum()).is_equal_approx(fence.current_clearance()), "predicted and live geometry agree")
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
	var outside_before: Vector3 = fence.current_clearance()
	runtime._articulation.set_commands(Vector4(0, -1, 0.4, 0))
	var outside_proposal := runtime._articulation.propose_step(1.0 / 60, Transform3D.IDENTITY, true)
	outside_proposal = fence.constrain_proposal(runtime, outside_proposal, 1.0 / 60)
	runtime._articulation.accept_step(outside_proposal, 1.0)
	apply_frames(presentation, runtime._articulation.accepted_frames())
	check(G.permitted(outside_before, fence.current_clearance()), "compound command never deepens initial overlap")
	fence.config.block = false
	var proposal := runtime._articulation.propose_step(1.0 / 60, Transform3D.IDENTITY, true)
	check(fence.constrain_proposal(runtime, proposal, 1.0 / 60) == proposal, "warning mode no mutation")
	fence.config.high = initial_height
	fence.save_config()
	fence.config.high = 99.0
	fence.load_config()
	check(not fence.enabled and is_equal_approx(float(fence.config.high), initial_height), "restart loads config disabled")
	var panel := VBoxContainer.new()
	panel.set_script(FencePanel)
	host.add_child(panel)
	check(panel.get_child_count() > 15, "menu controls composed")
	# 3D preview is transactional and does not replace the live wall.
	fence.config.scheme = 1
	fence.sample_wall(false)
	check(not fence.draft_wall.is_empty() and not fence.config.wall_valid, "front sample previews only")
	fence.confirm_wall()
	check(fence.config.wall_valid, "wall confirmation commits")
	var saved_wall: Vector3 = fence.config.wall_point
	fence.sample_wall(true)
	check(not fence.first_sample.is_empty(), "first point captured")
	fence.sample_wall(true)
	check(fence.draft_wall.is_empty() and fence.config.wall_point == saved_wall, "duplicate sample preserves valid wall")
	fence.sample_wall(true)
	visual_root.position.x += 0.01
	fence.sample_wall(true)
	check(fence.first_sample.is_empty() and fence.draft_wall.is_empty(), "moving chassis rejects two point capture")
	visual_root.position.x -= 0.01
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
	check(fence.distances.z < 0 and "已越界" in fence.runtime_message, "passive displacement triggers violation alarm")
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
	fence.config.scheme = 0
	fence.config.side_on = false
	fence.config.high_on = true
	fence.capture_limit("high")
	var before_local: Vector3 = fence.current_clearance()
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
	check(not fence.enabled and not fence.config.wall_valid, "map change invalidates saved world wall")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(fence.config_path))
	host.free()

func _init() -> void:
	call_deferred("run")

func check(value: bool, label: String) -> void:
	if not value:
		failures.append(label)

func run() -> void:
	var c := G.defaults()
	c.high = 3.0
	c.deep = 2.0
	c.radius = 4.0
	var points := PackedVector3Array([Vector3(3, 2, 0), Vector3(0, -1, 0)])
	var before := G.clearance(points, Vector3.ZERO, Vector3.UP, c)
	check(before.is_equal_approx(Vector3.ONE), "cylinder distances")
	var pose := Transform3D(Basis(Vector3.FORWARD, 0.4), Vector3(3, 2, 7))
	var tilted := PackedVector3Array()
	for p in points:
		tilted.append(pose * p)
	check(G.clearance(tilted, pose.origin, pose.basis.y, c).is_equal_approx(before), "chassis tilted cylinder")
	check(not G.permitted(before, Vector3(-0.1, 1, 1)), "crossing blocked")
	check(G.permitted(Vector3(-1, 1, 1), Vector3(-0.5, 1, 1)), "outside retreat")
	check(not G.permitted(Vector3(-1, 1, 1), Vector3(-1.1, 1, 1)), "outside worsening")
	check(not G.permitted(Vector3(-1, 1, 1), Vector3(-0.5, -0.1, 1)), "retreat cannot cross another face")
	check(G.permitted(before, before), "tangent permitted")
	var wall := G.two_point_wall(Vector3(4, 0, -2), Vector3(4, 1, 2), Vector3.UP, Vector3.ZERO)
	check(wall.get("wall_valid", false), "two point wall valid")
	c.merge(wall, true)
	c.scheme = 1
	check(G.clearance(points, Vector3.ZERO, Vector3.UP, c).z == 1.0, "fixed wall distance")
	check(G.clearance(points, Vector3(1, 0, 0), Vector3.UP, c).z == 1.0, "wall independent of datum translation")
	check(G.two_point_wall(Vector3.ZERO, Vector3.UP, Vector3.UP, Vector3.RIGHT).has("error"), "vertical degenerate")
	check(G.wall(Vector3.ZERO, Vector3.UP, Vector3.ZERO).has("error"), "ambiguous safe side")
	var tilted_wall := G.two_point_wall(Vector3(4, 0, -2), Vector3(4, 1, 2), pose.basis.y, Vector3.ZERO)
	check(absf(Vector3(tilted_wall.wall_normal).dot(pose.basis.y)) < 0.00001, "tilted wall contains chassis vertical")
	var extrema := G.extremities(points, Vector3.ZERO, Vector3.UP)
	check(extrema.high == 2.0 and extrema.deep == 1.0 and extrema.radius == 3.0, "current extrema")
	c.high_on = false
	check(is_inf(G.clearance(points, Vector3.ZERO, Vector3.UP, c).x), "independent face switch")
	# Parse all integration owners and the real scene without launching gameplay.
	for path in ["res://scripts/jolt_chassis_track_runtime.gd", "res://scripts/attachment_rig.gd", "res://scripts/motion_presentation.gd", "res://scripts/game_menu_layout.gd", "res://scenes/main.tscn"]:
		check(load(path) != null, "load " + path)
	test_actual_equipment()
	if failures.is_empty():
		print("ELECTRONIC_FENCE_TEST_PASS")
	else:
		for failure in failures:
			printerr(failure)
	quit(0 if failures.is_empty() else 1)
