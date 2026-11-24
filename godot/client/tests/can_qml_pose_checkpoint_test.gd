extends SceneTree

const MAIN_SCENE := "res://scenes/main.tscn"
const CAPTURE_HELPER := preload("res://tests/visual_evidence_capture.gd")
const FRAME_NAMES := [
	"base_link", "upper_structure_link", "boom_link", "arm_link", "bucket_link",
]
const JOINT_NAMES := ["swing_joint", "boom_joint", "arm_joint", "bucket_joint"]
const TARGET_RAD := deg_to_rad(10.0)
const TRANSFORM_EPSILON := 2.0e-4
const QML_PROFILE_NEUTRAL_RELATION_DEG := [35.0, -90.0, -50.0]

var failures: Array[String] = []
var model_id := "sy135"
var packets: Array[Dictionary] = []


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	if OS.get_environment("CAN_POSE_MODEL") in ["sy80u", "sy155w"]:
		model_id = OS.get_environment("CAN_POSE_MODEL")
	await _capture_case("neutral", -1)
	for joint_index in JOINT_NAMES.size():
		await _capture_case("%s_positive" % JOINT_NAMES[joint_index], joint_index)
	if model_id == "sy80u":
		await _capture_case("swing_left", -1, 65.0)
		await _capture_case("swing_right", -1, -51.0)
	if model_id == "sy155w":
		await _capture_case("fold_positive", -1, 10.0)
		await _capture_case("fold_negative", -1, -30.0)
	if OS.get_environment("CAN_ELEVATION_CAPTURE") == "1":
		await _capture_case("lowered", -1)
		await _capture_case("extended", -1)
		await _capture_case("curled", -1)
		await _capture_case("return_zero", -1)
	var output := OS.get_environment("CAN_POSE_OUTPUT")
	if not output.is_empty():
		var file := FileAccess.open(output, FileAccess.WRITE)
		file.store_string(JSON.stringify(packets))
	_finish()


func _capture_case(label: String, joint_index: int, side_deg: float = 0.0) -> void:
	var scene := load(MAIN_SCENE).instantiate() as Node3D
	if scene == null:
		_fail("%s: main scene did not instantiate" % label)
		return
	root.add_child(scene)
	current_scene = scene
	await process_frame
	await physics_frame
	var helper = CAPTURE_HELPER.new()
	var configured: Dictionary = await helper.configure_product_for_capture(scene, model_id, "low")
	if not bool(configured.get("ok", false)):
		_fail("%s: product configuration failed: %s" % [label, configured])
		await _free_scene(scene)
		return
	var session := scene.get_node("ProductSession") as ProductSession
	var chassis := scene.get_node("ChassisMotionRoot") as TrackedChassisController
	if not session.request_start():
		_fail("%s: product session did not start" % label)
		await _free_scene(scene)
		return
	session.set_focused(true)
	chassis.set_equipment_commands_for_test(Vector4.ZERO)
	for _frame in 4:
		await physics_frame
	var runtime := scene.get_node_or_null("JoltChassisTrackRuntime") as JoltChassisTrackRuntime
	if runtime == null:
		_fail("%s: authoritative runtime missing" % label)
		await _free_scene(scene)
		return
	if OS.get_environment("CAN_ELEVATION_CAPTURE") == "1":
		# Give tracks the same settled datum before every stationary comparison.
		for tick in 150: await physics_frame
	if joint_index >= 0:
		await _drive_joint(chassis, runtime, joint_index)
	if label == "lowered":
		for tick in 18:
			chassis.set_equipment_commands_for_test(Vector4(0, -0.45, 0, 0))
			await physics_frame
		chassis.set_equipment_commands_for_test(Vector4.ZERO)
		for tick in 25: await physics_frame
	if label == "return_zero":
		await _drive_joint(chassis, runtime, 3)
		for tick in 360:
			var joint: Dictionary = runtime.get_post_step_snapshot().joints[3]
			var error := float(joint.position_rad)
			chassis.set_equipment_commands_for_test(Vector4(0, 0, 0, clampf(-3.0 * error, -0.5, 0.5)))
			await physics_frame
			if absf(error) < 0.0002: break
		chassis.set_equipment_commands_for_test(Vector4.ZERO)
		for tick in 16: await physics_frame
	if label in ["extended", "curled"]:
		await _drive_joint(chassis, runtime, 1)
		await _drive_joint(chassis, runtime, 2)
		if label == "curled":
			await _drive_joint(chassis, runtime, 3)
	if side_deg != 0.0:
		var presentation := scene.get_node("MotionPresentation") as MotionPresentation
		var axis_id := "boom_fold" if model_id == "sy155w" else "boom_swing"
		if not presentation.set_local_axis_angle_for_test(axis_id, side_deg):
			_fail("side swing could not be configured")
	var snapshot := runtime.get_post_step_snapshot()
	var bridge := root.get_node_or_null("CanTelemetryBridge")
	if bridge == null:
		_fail("%s: CanTelemetryBridge autoload missing" % label)
		await _free_scene(scene)
		return
	# The product owns one main scene. This test intentionally rebuilds it for
	# isolated joint cases, so invalidate the autoload's one-shot node cache.
	bridge.set("_resolved", false)
	bridge.set("_presentation", null)
	bridge.set("_chassis", null)
	bridge.call("_resolve_once")
	var packet: PackedByteArray = bridge.call("_build_packet", Time.get_ticks_msec())
	if packet.size() > 8:
		var expected_version := 3 if model_id == "sy155w" else 2
		var expected_model := 3 if model_id == "sy155w" else (2 if model_id == "sy80u" else 1)
		if packet[4] != expected_version or packet.decode_u16(6) != expected_model:
			_fail("telemetry model/version does not match active presentation")
	packets.append({"label": label, "model": model_id, "packet_hex": packet.hex_encode(), "side_deg": side_deg})
	_assert_checkpoint(label, scene, snapshot, packet, side_deg == 0.0)
	if OS.get_environment("CAN_ELEVATION_CAPTURE") == "1":
		if not session.request_coupler_switch("rigid"):
			_fail("rigid mount failed")
		var rigid: PackedByteArray = bridge.call("_build_packet", Time.get_ticks_msec())
		packets[-1]["rigid_packet_hex"] = rigid.hex_encode()
	helper.release_product_after_capture(scene)
	await _free_scene(scene)


func _drive_joint(
	chassis: TrackedChassisController,
	runtime: JoltChassisTrackRuntime,
	joint_index: int,
) -> void:
	var command := Vector4.ZERO
	match joint_index:
		0: command.x = 1.0
		1: command.y = 1.0
		2: command.z = 1.0
		3: command.w = 1.0
	for _frame in 360:
		chassis.set_equipment_commands_for_test(command)
		await physics_frame
		var joints := runtime.get_post_step_snapshot().get("joints", []) as Array
		if joints.size() == JOINT_NAMES.size():
			var position_rad := float((joints[joint_index] as Dictionary).get("position_rad", 0.0))
			if position_rad >= TARGET_RAD:
				break
	chassis.set_equipment_commands_for_test(Vector4.ZERO)
	for _frame in 8:
		await physics_frame
	var final_joints := runtime.get_post_step_snapshot().get("joints", []) as Array
	if final_joints.size() != JOINT_NAMES.size():
		_fail("%s: joint snapshot missing" % JOINT_NAMES[joint_index])
		return
	var final_position := float((final_joints[joint_index] as Dictionary).get("position_rad", 0.0))
	if final_position < TARGET_RAD * 0.95:
		_fail("%s did not reach +10 degrees: %.4f rad" % [JOINT_NAMES[joint_index], final_position])


func _assert_checkpoint(
	label: String,
	scene: Node3D,
	snapshot: Dictionary,
	packet: PackedByteArray,
	compare_authority: bool = true,
) -> void:
	var expected_size := 204 if model_id == "sy155w" else 176
	if packet.size() != expected_size:
		_fail("%s: packet size %d != %d" % [label, packet.size(), expected_size])
		return
	var authoritative := {"base_link": snapshot.get("body_transform", Transform3D.IDENTITY)}
	for value in snapshot.get("kinematic_frames", []):
		var row := value as Dictionary
		authoritative[String(row.get("name", ""))] = row.get("transform", Transform3D.IDENTITY)
	# The promoted bodywork keeps its authored slew and boom mount positions.
	# Check those positions against the asset contract while retaining independent
	# post-step orientations for every authority link.
	if model_id == "sy135":
		var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://resources/visual/sy135neo_visual_manifest.json"))
		for child in FRAME_NAMES.slice(1):
			var spec: Dictionary = manifest.local_kinematics.frame_contracts[child]
			var xyz: Array = spec.parent_local_position
			var transform: Transform3D = authoritative[child]
			transform.origin = authoritative[spec.parent_frame] * Vector3(xyz[0], xyz[1], xyz[2])
			authoritative[child] = transform
	var presentation := scene.get_node("MotionPresentation") as MotionPresentation
	var buffer := StreamPeerBuffer.new()
	var packet_quats: Dictionary = {}
	buffer.big_endian = false
	buffer.data_array = packet
	buffer.seek(16)
	var frame_names := FRAME_NAMES.duplicate()
	if model_id == "sy155w":
		frame_names.append("boom_fold")
	for frame_name in frame_names:
		var packet_quat := Quaternion(
			buffer.get_float(), buffer.get_float(), buffer.get_float(), buffer.get_float()
		).normalized()
		var packet_origin := Vector3(buffer.get_float(), buffer.get_float(), buffer.get_float())
		packet_quats[frame_name] = packet_quat
		var node := (presentation.get_local_axis_node(frame_name) if frame_name == "boom_fold"
			else presentation.get_frame_node(frame_name)) as Node3D
		if node == null or (frame_name != "boom_fold" and not authoritative.has(frame_name)):
			_fail("%s: frame %s missing" % [label, frame_name])
			continue
		var visual_transform := node.global_transform
		# Side swing is an existing presentation-local articulation layer.
		if compare_authority and frame_name != "boom_fold":
			var truth_transform := authoritative[frame_name] as Transform3D
			_assert_transform_close(label, frame_name, visual_transform, truth_transform)
		if packet_origin.distance_to(visual_transform.origin) > TRANSFORM_EPSILON:
			_fail("%s: %s packet origin differs from presentation" % [label, frame_name])
		var visual_quat := visual_transform.basis.orthonormalized().get_rotation_quaternion().normalized()
		if absf(packet_quat.dot(visual_quat)) < 1.0 - TRANSFORM_EPSILON:
			_fail("%s: %s packet quaternion differs from presentation" % [label, frame_name])
	if label == "neutral" and model_id != "sy155w":
		_assert_qml_profile_neutral_relations(packet_quats)
	var joint_values: Array[String] = []
	for value in snapshot.get("joints", []):
		var joint := value as Dictionary
		joint_values.append("%s=%.6f" % [joint.get("name", ""), joint.get("position_rad", 0.0)])
	print("CAN_QML_CHECKPOINT %s %s" % [label, ",".join(joint_values)])


func _assert_qml_profile_neutral_relations(packet_quats: Dictionary) -> void:
	var pairs := [
		["upper_structure_link", "boom_link"],
		["boom_link", "arm_link"],
		["arm_link", "bucket_link"],
	]
	for index in pairs.size():
		var parent := packet_quats[pairs[index][0]] as Quaternion
		var child := packet_quats[pairs[index][1]] as Quaternion
		var relation := (parent.inverse() * child).normalized()
		if relation.w < 0.0:
			relation = Quaternion(-relation.x, -relation.y, -relation.z, -relation.w)
		if absf(relation.y) > TRANSFORM_EPSILON or absf(relation.z) > TRANSFORM_EPSILON:
			_fail("neutral relation %s->%s is not local-X" % pairs[index])
			continue
		var actual_deg := rad_to_deg(2.0 * atan2(relation.x, relation.w))
		var expected_deg := float(QML_PROFILE_NEUTRAL_RELATION_DEG[index])
		if absf(actual_deg - expected_deg) > 0.02:
			_fail(
				"neutral relation %s->%s %.4f != profile %.4f deg"
				% [pairs[index][0], pairs[index][1], actual_deg, expected_deg]
			)


func _assert_transform_close(
	label: String,
	frame_name: String,
	actual: Transform3D,
	expected: Transform3D,
) -> void:
	if actual.origin.distance_to(expected.origin) > TRANSFORM_EPSILON:
		_fail("%s: %s authoritative origin mismatch" % [label, frame_name])
	var actual_quat := actual.basis.orthonormalized().get_rotation_quaternion().normalized()
	var expected_quat := expected.basis.orthonormalized().get_rotation_quaternion().normalized()
	if absf(actual_quat.dot(expected_quat)) < 1.0 - TRANSFORM_EPSILON:
		_fail("%s: %s authoritative rotation mismatch" % [label, frame_name])


func _free_scene(scene: Node3D) -> void:
	scene.queue_free()
	await process_frame
	# Allow the fixed machine-feedback AudioStreamGenerator pool to release its
	# playback reference before the next isolated product scene is created.
	await create_timer(0.05).timeout
	if current_scene == scene:
		current_scene = null


func _fail(message: String) -> void:
	failures.append(message)
	push_error(message)


func _finish() -> void:
	if failures.is_empty():
		print("CAN QML pose checkpoint test passed")
		quit(0)
		return
	for failure in failures:
		print("FAIL: %s" % failure)
	quit(1)
