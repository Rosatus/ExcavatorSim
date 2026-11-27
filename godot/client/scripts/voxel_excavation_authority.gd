class_name VoxelExcavationAuthority
extends RefCounted

const CutWorker = preload("res://scripts/voxel_cut_worker.gd")
const CutPreparation = preload("res://scripts/voxel_cut_preparation.gd")
const CutProposal = preload("res://scripts/voxel_cut_proposal.gd")
const CutTransaction = preload("res://scripts/voxel_cut_transaction.gd")
const SoilOperationProposal = preload("res://scripts/voxel_soil_operation_proposal.gd")
const BucketCutter = preload("res://scripts/voxel_bucket_cutter.gd")
const MaterialField = preload("res://scripts/voxel_soil_material_field.gd")
var layout := preload("res://scripts/voxel_zone_layout.gd").new()

const WorkZoneConfig = preload("res://scripts/voxel_work_zone_config.gd")
const TimingWindow = preload("res://scripts/voxel_timing_window.gd")
const DepositSurface = preload("res://scripts/soil_deposit_surface.gd")
const Earthform = preload("res://scripts/earthform_profile.gd")
const EarthformPatch = preload("res://scripts/earthform_patch.gd")
const MAX_DEPOSIT_SURFACE_SAMPLES := 32768

const SCHEMA_VERSION := "voxel-excavation-authority-v3"
const COMMIT_PERIOD_S := 0.05
const MAX_QUEUE_DEPTH := 12
const MAX_COALESCED_CUT_TICKS := 3
const MAX_JOURNAL_ROWS := 256
const MAX_STAGED_SAMPLES := 262144
const MAX_PROPOSAL_CAPSULES := 4096
const MAX_NATIVE_PATHS := 64
const MAX_NATIVE_PATH_INPUTS := 256
const MAX_NATIVE_COVERAGE_CELLS := 4096
const MAX_NATIVE_COVERAGE_PROBES := 16384
const MAX_NATIVE_DEPOSIT_PROBES := 4096
const MAX_NATIVE_DEPOSIT_PATHS := 2
const NATIVE_COVERAGE_STEP_VOXELS := 1.5
# Applied clearance radius must exceed the half-diagonal of a voxel cell
# (sqrt(3)/2 ~= 0.866) so every voxel center adjacent to the declared
# clearance region is carved to air; a radius below that leaves solid
# lattice samples inside the bucket envelope.
const CLEARANCE_APPLY_RADIUS_VOXELS := 0.88
const MAX_SUPPORT_CLEANUP_COLUMNS := 512
const MAX_SUPPORT_CLEANUP_SAMPLES := 16384
const NATIVE_DIGEST_SAMPLE_LIMIT := 128
const DIAGNOSTIC_SNAPSHOT_PERIOD_USEC := 250000
const SDF_HALO_VOXELS := 2
const CAPACITY_SEARCH_STEPS := 14
const SDF_CHANNEL_MASK := 1 << VoxelBuffer.CHANNEL_SDF
const VOLUME_EPSILON_M3 := 0.000001
const MAX_SOIL_QUEUE_DEPTH := 12
const REPOSE_ANGLE_DEG := 35.0
const DEPOSIT_MIN_RADIUS_VOXELS := 1.0
const DEPOSIT_MAX_RADIUS_VOXELS := 4.0
const DEPOSIT_MAX_HEIGHT_VOXELS := 8.0
const DUMP_BATCH_PERIOD_S := 0.1
const MIN_DUMP_VOLUME_VOXELS := 0.01
const DUMP_GATE_CONFIRMATION_S := 0.12
const Release = preload("res://scripts/bucket_soil_release.gd")
const DUMP_LANDING_NEIGHBORHOOD_VOXELS := 4.0
const READINESS_WORK_TIMEOUT_FRAMES := 600
const NATIVE_COVERAGE_OFFSETS: Array[Vector3i] = [
	Vector3i.ZERO,
	Vector3i.RIGHT,
	Vector3i.UP,
]

const OffzoneLayer = preload("res://scripts/offzone_soil_layer.gd")
var offzone_enabled := false
var offzone_layer: OffzoneSoilLayer
var _offzone_elapsed := 0.0
var _offzone_mass := 0
var _offzone_origin := Vector3.ZERO
var _offzone_changed := false


func set_offzone_enabled(value: bool) -> void:
	offzone_enabled = value
	_offzone_mass = 0
	_offzone_elapsed = 0.0


func _ensure_offzone_layer() -> bool:
	if is_instance_valid(offzone_layer):
		return true
	var ground := _work_zone.get_node_or_null("../../StaticMap/Ground")
	if ground == null:
		return false
	offzone_layer = OffzoneLayer.new()
	offzone_layer.name = "OffzoneSoilLayer"
	_work_zone.get_parent().add_child(offzone_layer)
	return offzone_layer.configure(ground, layout, _contract)


func _submit_offzone_dump(pose: Dictionary, amount: int, delta_s: float) -> Dictionary:
	_cancel_uncommitted_dumps("offzone_receiver")
	if not _ensure_offzone_layer():
		return _reject_submission("offzone_ground_unavailable")
	var opening := (pose.get("current", {}) as Dictionary).get("opening", Transform3D.IDENTITY) as Transform3D
	if opening.origin.distance_to(_offzone_origin) > 0.5:
		_offzone_elapsed = 0.0
		_offzone_mass = 0
	_offzone_origin = opening.origin
	_offzone_mass = mini(material_field.bucket_mass_q, _offzone_mass + amount)
	_offzone_elapsed += clampf(delta_s, 0.0, DUMP_BATCH_PERIOD_S)
	if _offzone_elapsed + 0.000001 < DUMP_BATCH_PERIOD_S:
		return {"accepted": true, "reason": "offzone_dump_pending", "operation": "dump"}
	var result := offzone_layer.deposit(opening.origin, _offzone_mass, material_field)
	_offzone_elapsed = 0.0
	_offzone_mass = 0
	if bool(result.get("accepted", false)):
		var transaction := CutTransaction.new()
		data_revision += 1
		transaction.transaction_id = "offzone:%d:%d" % [generation, data_revision]
		transaction.generation = generation
		transaction.revision = data_revision
		transaction.accepted_mass_q = int(result["accepted_mass_q"])
		transaction.accepted_volume_m3 = float(result["accepted_volume_m3"])
		transaction.release_world = opening.origin
		transaction.release_transform_world = opening
		transaction.release_normal_world = Release.opening_normal(pose)
		transaction.release_direction_world = Vector3.DOWN
		transaction.deposit_world = result["landing_world"]
		transaction.release_fill_ratio = material_field.visual_fill_ratio()
		_publish_accepted_dump_event(transaction)
		_offzone_changed = true
	return result


var configured := false
var generation := -1
var data_revision := 0
var mesh_revision := 0
var collision_revision := 0
var model_id := ""
var tool_hash := ""
var last_error := ""
var diagnostics_enabled := false
## Recording can time existing operations without enabling diagnostic SDF reads.
var performance_timing_enabled := false
## Zero keeps the synchronous contract for deterministic standalone callers.
## Product enables a budget shared by all physics callbacks in a rendered frame.
var cut_preparation_budget_usec := 0
var threaded_cut_preparation := false
var _cut_worker: Node
var _worker_coverage_usec := 0
var _worker_edit_usec := 0
var preparation_sample: Dictionary = {}
var _preparing_cut: VoxelCutProposal
var _cut_preparation: VoxelCutPreparation
var _preparation_revision := -1
var _preparation_frame := -1
var _preparation_spent_usec := 0
var _preparation_slice_max_usec := 0
var _preparation_started_usec := 0
var _preparation_latency_max_usec := 0
var _preparation_completed := 0
var _preparation_restarts := 0
var cutter := BucketCutter.new()
var material_field := MaterialField.new()

var _work_zone: VoxelWorkZone
var _tool: VoxelTool
var _contract: Dictionary = {}
var _queue: Array[VoxelCutProposal] = []
var _soil_queue: Array[VoxelSoilOperationProposal] = []
var _pending_dump: VoxelSoilOperationProposal
var _pending_dump_elapsed_s := 0.0
var _pending_dump_key := ""
var _release_published_since_step := false
var _journal: Array[Dictionary] = []
var _seen_inputs: Dictionary = {}
var _seen_order: Array[String] = []
var _readiness_work: Array[Dictionary] = []
var _commit_accumulator_s := 0.0
var _engaged := false
var _last_submitted_tick := -1
var _last_submitted_motion_sequence := -1
var _next_sequence := 0
var _last_transaction: Dictionary = {}
var _last_cutter_result: Dictionary = {}
var _submitted_count := 0
var _accepted_proposal_count := 0
var _committed_count := 0
var _rejected_count := 0
var _coalesced_count := 0
var _capacity_clipped_count := 0
var _duplicate_count := 0
var _stale_count := 0
var _peak_queue_depth := 0
var _affected_samples_total := 0
var _affected_cells_total := 0
var _commit_usec_total := 0
var _commit_usec_max := 0
var _native_committed_count := 0
var _native_path_total := 0
var _native_overburden_path_total := 0
var _native_deposit_committed_count := 0
var _dump_batch_flush_count := 0
var _dump_batch_coalesced_count := 0
var _readiness_coalesced_count := 0
var _readiness_retired_stale := 0
var _readiness_timed_out := 0
var _rejection_reasons: Dictionary = {}
var _operation_counts: Dictionary = {"cut": 0, "deposit": 0}
var _accepted_dump_event_id := ""
var _accepted_dump_event: Dictionary = {}
var _dump_release_world := Vector3.ZERO
var _dump_released_fill_ratio := 0.0
var _dump_pose_valid := false
var _opening_down_dot := -1.0
var _contract_dump_threshold := SoilContractDescriptor.MIN_DUMP_OPENING_DOWN_DOT
var _effective_dump_threshold := SoilContractDescriptor.MIN_DUMP_OPENING_DOWN_DOT
var _dump_gate_enabled := true
var _dump_gate_raw_active := false
var _dump_gate_active := false
var _dump_gate_hold_s := 0.0
var _dump_cancelled_count := 0
var _dump_cancelled_mass_q := 0
var _last_dump_cancel_reason := ""
var _rejected_dump_event_id := ""
var _rejected_dump_world := Vector3.ZERO
var _proposal_timing_usec := TimingWindow.new()
var _commit_timing_usec := TimingWindow.new()
var _rejected_commit_timing_usec := TimingWindow.new()
var _coverage_timing_usec := TimingWindow.new()
var _material_timing_usec := TimingWindow.new()
var _native_edit_timing_usec := TimingWindow.new()
var _digest_timing_usec := TimingWindow.new()
var _readiness_issue_timing_usec := TimingWindow.new()
var _status_digest_timing_usec := TimingWindow.new()
var _proposal_allocation_proxy := TimingWindow.new()
var _commit_allocation_proxy := TimingWindow.new()
var _operation_commit_timing: Dictionary = {}
var _timed_commit_count := 0
var _diagnostic_snapshot_cache: Dictionary = {}
var _diagnostic_snapshot_usec := 0
var _coverage_min := Vector3i.ZERO
var _coverage_size := Vector3i.ZERO
var _coverage_axis_ranks: Array[PackedInt32Array] = []
var _coverage_buffer: VoxelBuffer
var _coverage_buffer_size := Vector3i.ZERO
var _contact_buffer: VoxelBuffer
var _contact_buffer_size := Vector3i.ZERO


func configure(work_zone: VoxelWorkZone, contract: Dictionary, target_generation: int, capacity_override_m3: float = 0.0) -> bool:
	clear()
	if work_zone == null or work_zone.terrain == null:
		return _fail("voxel_work_zone_unavailable")
	var candidate_model := String(contract.get("model_id", ""))
	var descriptor := SoilContractDescriptor.from_dictionary_for_test(contract)
	if candidate_model.is_empty() or not descriptor.is_valid_for(candidate_model):
		return _fail("invalid_soil_contract:%s" % descriptor.validation_error())
	if target_generation < 0:
		return _fail("invalid_generation")
	var voxel_tool := work_zone.get_voxel_tool()
	if voxel_tool == null:
		return _fail("voxel_tool_unavailable")
	voxel_tool.channel = VoxelBuffer.CHANNEL_SDF
	layout = work_zone.layout
	if not cutter.configure(contract, work_zone.voxel_scale_m, layout):
		return _fail("cutter_configuration_failed:%s" % cutter.validation_error)
	if not material_field.configure(contract, target_generation, capacity_override_m3):
		return _fail("material_field_configuration_failed")
	_work_zone = work_zone
	_work_zone.earthform_derivative_ready.connect(_on_earthform_derivative)
	_tool = voxel_tool
	_configure_coverage_index()
	_work_zone.readiness.set_diagnostics_enabled(diagnostics_enabled)
	_contract = contract.duplicate(true)
	model_id = candidate_model
	tool_hash = cutter.tool_hash
	generation = target_generation
	configured = true
	return true


func _on_earthform_derivative(field_id: int, revision: int, collision: bool) -> void:
	if field_id != material_field.get_instance_id():
		return
	mesh_revision = maxi(mesh_revision, revision)
	if collision:
		collision_revision = maxi(collision_revision, revision)


func earthform_busy() -> bool:
	return _preparing_cut != null or not _queue.is_empty() or not _soil_queue.is_empty() or _pending_dump != null


func begin_earthform(form: Earthform, machine: Vector2, support_radius: float) -> Dictionary:
	if not configured or earthform_busy() or not _work_zone.readiness.is_ready(_work_zone.initial_ticket):
		return {"error": "土体正在更新，请稍后生成"}
	var problem := form.problem(layout.editable_world_bounds(_work_zone.voxel_scale_m), _work_zone.voxel_scale_m, machine, support_radius)
	if not problem.is_empty():
		return {"error": problem}
	var patch := EarthformPatch.new()
	if not patch.prepare(_work_zone, form):
		return {"error": "这片土层尚未加载，请稍后生成"}
	patch.generation = generation
	patch.revision = data_revision
	patch.field_id = material_field.get_instance_id()
	return {"patch": patch}


func commit_earthform(patch: EarthformPatch) -> String:
	if not configured or earthform_busy() or patch.field_id != material_field.get_instance_id() or patch.generation != generation or patch.revision != data_revision or patch.zone_generation != _work_zone.readiness.generation:
		return "作业面已更新，请按当前地形重新生成"
	if patch.progress() < 1.0 or not _tool.is_area_editable(patch.area):
		return "土层尚未就绪，请稍后重试"
	if patch.heights.is_empty():
		return "此处已达到这组尺寸，可移动端点或调整截面"
	_tool.paste(patch.origin, patch.after, SDF_CHANNEL_MASK)
	material_field.rebase_earthform(patch, _work_zone.voxel_scale_m)
	for key in patch.heights:
		if layout.formed_surface_heights.has(key):
			patch.previous_heights[key] = layout.formed_surface_heights[key]
		layout.formed_surface_heights[key] = patch.heights[key]
	var footprint := Rect2i(Vector2i(patch.origin.x - 1, patch.origin.z - 1), Vector2i(patch.size.x + 1, patch.size.z + 1))
	layout.formed_surface_bounds = layout.formed_surface_bounds.merge(footprint) if layout.formed_surface_bounds.has_area() else footprint
	_work_zone.earthform_rulers.append(patch.form.ruler_groups())
	_work_zone.last_earthform = patch
	data_revision += 1
	_work_zone.track_earthform_collision(patch.area, patch.probe, material_field.get_instance_id(), data_revision)
	return ""


func undo_earthform(machine: Vector2, support_radius: float) -> String:
	var patch := _work_zone.last_earthform as EarthformPatch if configured else null
	if patch == null or patch.zone_generation != _work_zone.readiness.generation:
		return "本次场地没有可撤销的布置"
	if earthform_busy() or not _tool.is_area_editable(patch.area):
		return "土体正在更新，请稍后撤销"
	if patch.form.footprint_distance(machine) <= support_radius + _work_zone.voxel_scale_m:
		return "请先将机械移出这段沟坡，再撤销布置"
	var restored := patch.restore_buffer(_tool)
	var cells := material_field.earthform_cells(patch)
	var same_field := material_field.get_instance_id() == patch.field_id
	if restored == null or cells != (patch.field_after if same_field else {}):
		return "这片土体已有后续作业，已保留当前地形"
	_tool.paste(patch.origin, restored, SDF_CHANNEL_MASK)
	if same_field:
		material_field.restore_earthform_cells(patch.field_before)
	for key in patch.heights:
		if patch.previous_heights.has(key):
			layout.formed_surface_heights[key] = patch.previous_heights[key]
		else:
			layout.formed_surface_heights.erase(key)
	_work_zone.earthform_rulers.pop_back()
	_work_zone.last_earthform = null
	data_revision += 1
	_work_zone.track_earthform_collision(patch.area, patch.probe, material_field.get_instance_id(), data_revision)
	return ""


func set_bucket_capacity_override_for_testing(capacity_override_m3: float) -> Dictionary:
	if not configured:
		return {"accepted": false, "reason": "authority_unavailable"}
	return material_field.set_bucket_capacity_override_for_testing(capacity_override_m3)


## Simple-digging mode: the dump gate can never open, so no dump proposal is
## built and staged deposit transactions fail admission — contained soil
## cannot leave the bucket by any path. Cutting is unaffected.
func set_dump_gate_enabled(value: bool) -> void:
	_dump_gate_enabled = value
	if not value:
		_offzone_mass = 0
		_offzone_elapsed = 0.0
		_dump_gate_raw_active = false
		_dump_gate_active = false
		_dump_gate_hold_s = 0.0
		_cancel_uncommitted_dumps("dump_gate_disabled")


func clear() -> void:
	if is_instance_valid(_work_zone) and _work_zone.earthform_derivative_ready.is_connected(_on_earthform_derivative):
		_work_zone.earthform_derivative_ready.disconnect(_on_earthform_derivative)
	if is_instance_valid(offzone_layer):
		offzone_layer.get_parent().remove_child(offzone_layer)
		offzone_layer.queue_free()
	offzone_layer = null
	_offzone_mass = 0
	_offzone_elapsed = 0.0
	_offzone_changed = false
	if is_instance_valid(_cut_worker):
		_cut_worker.abandon()
	_cut_worker = null
	_worker_coverage_usec = 0
	_worker_edit_usec = 0
	_preparing_cut = null
	_cut_preparation = null
	_preparation_revision = -1
	_preparation_frame = -1
	_preparation_spent_usec = 0
	_preparation_slice_max_usec = 0
	_preparation_started_usec = 0
	_preparation_latency_max_usec = 0
	_preparation_completed = 0
	_preparation_restarts = 0
	preparation_sample.clear()
	_release_published_since_step = false
	configured = false
	generation = -1
	data_revision = 0
	mesh_revision = 0
	collision_revision = 0
	model_id = ""
	tool_hash = ""
	last_error = ""
	_work_zone = null
	_tool = null
	_coverage_axis_ranks.clear()
	_coverage_buffer = null
	_coverage_buffer_size = Vector3i.ZERO
	_contact_buffer = null
	_contact_buffer_size = Vector3i.ZERO
	_contract.clear()
	_queue.clear()
	_soil_queue.clear()
	_pending_dump = null
	_pending_dump_elapsed_s = 0.0
	_pending_dump_key = ""
	_journal.clear()
	_seen_inputs.clear()
	_seen_order.clear()
	_readiness_work.clear()
	_commit_accumulator_s = 0.0
	_engaged = false
	_last_submitted_tick = -1
	_last_submitted_motion_sequence = -1
	_next_sequence = 0
	_last_transaction.clear()
	_last_cutter_result.clear()
	_submitted_count = 0
	_accepted_proposal_count = 0
	_committed_count = 0
	_rejected_count = 0
	_coalesced_count = 0
	_capacity_clipped_count = 0
	_duplicate_count = 0
	_stale_count = 0
	_peak_queue_depth = 0
	_affected_samples_total = 0
	_affected_cells_total = 0
	_commit_usec_total = 0
	_commit_usec_max = 0
	_native_committed_count = 0
	_native_path_total = 0
	_native_overburden_path_total = 0
	_native_deposit_committed_count = 0
	_dump_batch_flush_count = 0
	_dump_batch_coalesced_count = 0
	_readiness_coalesced_count = 0
	_readiness_retired_stale = 0
	_readiness_timed_out = 0
	_rejection_reasons.clear()
	_operation_counts = {"cut": 0, "deposit": 0}
	_accepted_dump_event_id = ""
	_accepted_dump_event.clear()
	_dump_release_world = Vector3.ZERO
	_dump_released_fill_ratio = 0.0
	_dump_pose_valid = false
	_opening_down_dot = -1.0
	_contract_dump_threshold = SoilContractDescriptor.MIN_DUMP_OPENING_DOWN_DOT
	_effective_dump_threshold = SoilContractDescriptor.MIN_DUMP_OPENING_DOWN_DOT
	_dump_gate_raw_active = false
	_dump_gate_active = false
	_dump_gate_hold_s = 0.0
	_dump_cancelled_count = 0
	_dump_cancelled_mass_q = 0
	_last_dump_cancel_reason = ""
	_rejected_dump_event_id = ""
	_rejected_dump_world = Vector3.ZERO
	_reset_timing_telemetry()


func submit_pose(pose_snapshot: Dictionary, identity: Dictionary, delta_s: float = 1.0 / 60.0) -> Dictionary:
	cutter.performance_timing_enabled = performance_timing_enabled
	cutter.performance_sample.clear()
	_submitted_count += 1
	if not configured:
		return _reject_submission("authority_unavailable")
	var identity_generation := int(identity.get("generation", -1))
	var tick := int(identity.get("physics_tick", -1))
	var motion_sequence := int(identity.get("motion_sequence", -1))
	var epoch := String(identity.get("authority_epoch", ""))
	if identity_generation != generation or tick < 0 or motion_sequence < 0 or epoch.is_empty():
		_stale_count += 1
		return _reject_submission("stale_identity")
	if tick <= _last_submitted_tick or motion_sequence <= _last_submitted_motion_sequence:
		_stale_count += 1
		return _reject_submission("stale_tick" if tick <= _last_submitted_tick else "stale_motion_sequence")
	_last_submitted_tick = tick
	_last_submitted_motion_sequence = motion_sequence
	_next_sequence = maxi(_next_sequence, motion_sequence + 1)
	_update_dump_gate_diagnostics(pose_snapshot, delta_s)
	if not _dump_gate_raw_active:
		_offzone_elapsed = 0.0
		_offzone_mass = 0
		_cancel_uncommitted_dumps("dump_gate_closed_before_commit")
	var proposal_started_usec := _diagnostic_clock_usec()
	var dump_result := _build_dump_proposal(pose_snapshot, identity, delta_s)
	if bool(dump_result.get("export", false)):
		if offzone_enabled:
			return _submit_offzone_dump(pose_snapshot, int(dump_result["mass_q"]), delta_s)
		_cancel_uncommitted_dumps("release_outside_receiver")
		var amount := int(dump_result["mass_q"])
		if not material_field.export_bucket_mass(amount):
			return _reject_submission("material_commit_invariant")
		_release_published_since_step = true
		_engaged = false
		return {"accepted": true, "operation": "dump", "reason": "dump_exported", "exported_mass_q": amount}
	_offzone_elapsed = 0.0
	_offzone_mass = 0
	if bool(dump_result.get("attempted", false)):
		var dump_candidate := dump_result.get("proposal") as VoxelSoilOperationProposal
		_record_proposal_telemetry(
			proposal_started_usec,
			1 + dump_candidate.shapes.size() if dump_candidate != null else 1,
		)
		_engaged = false
		if not bool(dump_result.get("accepted", false)):
			_cancel_uncommitted_dumps("dump_admission_invalid_before_commit")
			var dump_reason := String(dump_result.get("reason", "dump_rejected"))
			_record_rejected_dump(dump_reason, dump_result.get("release_world", Vector3.ZERO) as Vector3, identity)
			return _reject_submission(dump_reason)
		var dump_proposal := dump_result.get("proposal") as VoxelSoilOperationProposal
		if dump_proposal == null or not dump_proposal.is_valid() or dump_proposal.tool_hash != tool_hash:
			_record_rejected_dump("invalid_dump_proposal", dump_result.get("release_world", Vector3.ZERO) as Vector3, identity)
			return _reject_submission("invalid_dump_proposal")
		if _seen_inputs.has(dump_proposal.input_hash):
			_duplicate_count += 1
			return _reject_submission("duplicate_dump_proposal")
		var pending_result: Dictionary = _stage_pending_dump(dump_proposal)
		if not bool(pending_result.get("accepted", false)):
			_record_rejected_dump("soil_queue_full", dump_proposal.release_world, identity)
			return _reject_submission("soil_queue_full")
		_remember_input(dump_proposal.input_hash)
		if bool(pending_result.get("staged", true)):
			_accepted_proposal_count += 1
		return {
			"accepted": true,
			"reason": String(pending_result.get("reason", "dump_pending")),
			"operation": "dump",
			"input_hash": dump_proposal.input_hash,
			"queue_depth": _queue.size() + _soil_queue.size(),
			"pending_dump": _pending_dump != null,
		}
	var pile_cut: Dictionary = {}
	if is_instance_valid(offzone_layer):
		pile_cut = offzone_layer.cut_pose(pose_snapshot, identity, material_field)
		if bool(pile_cut.get("changed", false)):
			_offzone_changed = true
			data_revision += 1
	proposal_started_usec = _diagnostic_clock_usec()
	# No edits occur inside build_proposal. Share repeated rounded contact cells
	# only within this call, never across ticks, commits or generation changes.
	var contact_samples: Dictionary = {}
	var result := cutter.build_proposal(
		pose_snapshot,
		generation,
		tick,
		motion_sequence,
		epoch,
		_engaged,
		_sample_sdf_world,
		_sample_contact_sdf_world.bind(contact_samples),
		_has_solid_contact_voxels,
	)
	var cut_candidate := result.get("proposal") as VoxelCutProposal
	_record_proposal_telemetry(
		proposal_started_usec,
		1 + cut_candidate.capsules.size() + cut_candidate.clearance_capsules.size() \
			+ cut_candidate.native_paths.size() if cut_candidate != null else 1,
	)
	_last_cutter_result = _sanitized_cutter_result(result)
	_engaged = bool(result.get("engaged", false))
	if not bool(result.get("accepted", false)):
		if bool(pile_cut.get("changed", false)):
			return pile_cut
		return _reject_submission(String(result.get("reason", "cutter_rejected")))
	var proposal := result.get("proposal") as VoxelCutProposal
	if proposal == null or not proposal.is_valid() or proposal.tool_hash != tool_hash:
		return _reject_submission("invalid_proposal")
	if _seen_inputs.has(proposal.input_hash):
		_duplicate_count += 1
		return _reject_submission("duplicate_proposal")
	_remember_input(proposal.input_hash)
	if not _coalesce_or_enqueue(proposal):
		return _reject_submission("queue_full")
	_accepted_proposal_count += 1
	return {
		"accepted": true,
		"reason": "queued",
		"operation": "cut",
		"input_hash": proposal.input_hash,
		"queue_depth": _queue.size() + _soil_queue.size(),
	}


func step_fixed(delta: float) -> Dictionary:
	preparation_sample.clear()
	var result := _step_fixed_impl(delta)
	if _offzone_changed:
		result["changed"] = true
		_offzone_changed = false
	result["release_changed"] = _release_published_since_step
	_release_published_since_step = false
	return result


func _step_fixed_impl(delta: float) -> Dictionary:
	_poll_readiness()
	if not configured or not is_finite(delta) or delta < 0.0:
		return {"changed": false, "reason": "authority_unavailable"}
	_commit_accumulator_s += delta
	if _pending_dump != null:
		_pending_dump_elapsed_s += delta
		if _pending_dump_elapsed_s + 0.000001 >= DUMP_BATCH_PERIOD_S:
			_flush_pending_dump_to_queue()
	if _preparing_cut == null and _queue.is_empty() and _soil_queue.is_empty() and _pending_dump == null:
		return {"changed": false, "reason": "idle"}
	# Wait for the pending dump batch to reach its publication deadline.
	if _preparing_cut == null and _queue.is_empty() and _pending_dump != null and _soil_operation_queue_depth("deposit") == 0:
		return {
			"changed": false,
			"reason": "dump_batch_coalescing",
			"pending_dump_age_s": _pending_dump_elapsed_s,
		}
	if _preparing_cut == null and _commit_accumulator_s + 0.000001 < COMMIT_PERIOD_S:
		return {"changed": false, "reason": "coalescing", "queue_depth": _queue.size() + _soil_queue.size()}
	var transaction: VoxelCutTransaction
	if _preparing_cut != null:
		transaction = _advance_preparing_cut()
	else:
		_commit_accumulator_s = fmod(_commit_accumulator_s, COMMIT_PERIOD_S)
		if _queue.is_empty() and not _soil_queue.is_empty():
			transaction = _commit_soil_proposal(_dequeue_next_soil_proposal())
		elif not _queue.is_empty():
			var proposal := _queue.pop_front() as VoxelCutProposal
			if cut_preparation_budget_usec > 0 and not proposal.native_paths.is_empty():
				_preparing_cut = proposal
				_preparation_started_usec = Time.get_ticks_usec()
				transaction = _advance_preparing_cut()
			else:
				transaction = _commit_proposal(proposal)
	if transaction == null:
		return {"changed": false, "reason": "cut_preparing" if _preparing_cut != null else "idle"}
	_record_transaction_telemetry(transaction)
	_last_transaction = transaction.to_dictionary()
	_append_journal(_last_transaction)
	if not transaction.accepted():
		_record_rejection(transaction.rejection_reason)
		return {"changed": false, "reason": transaction.rejection_reason, "transaction": _last_transaction.duplicate(true)}
	return {"changed": true, "reason": "committed", "transaction": _last_transaction.duplicate(true)}


func has_pending_cut_preparation() -> bool:
	return _preparing_cut != null


func _preparation_frame_id() -> int:
	return Engine.get_process_frames()


func _advance_preparing_cut() -> VoxelCutTransaction:
	var frame := _preparation_frame_id()
	if frame != _preparation_frame:
		_preparation_frame = frame
		_preparation_spent_usec = 0
	if _preparation_spent_usec >= cut_preparation_budget_usec:
		return null
	var started := Time.get_ticks_usec()
	var previous_coverage := _cut_preparation.coverage_usec if _cut_preparation != null and not threaded_cut_preparation else 0
	var previous_edit := _cut_preparation.edit_usec if _cut_preparation != null and not threaded_cut_preparation else 0
	var transaction := _advance_preparing_cut_impl(started + cut_preparation_budget_usec - _preparation_spent_usec)
	var elapsed := Time.get_ticks_usec() - started
	_preparation_spent_usec += elapsed
	_preparation_slice_max_usec = maxi(_preparation_slice_max_usec, elapsed)
	preparation_sample = {
		"total_usec": elapsed,
		"coverage_usec": maxi(0, _cut_preparation.coverage_usec - previous_coverage) if _cut_preparation != null and not threaded_cut_preparation else 0,
		"edit_usec": maxi(0, _cut_preparation.edit_usec - previous_edit) if _cut_preparation != null and not threaded_cut_preparation else 0,
	}
	if transaction != null:
		if threaded_cut_preparation and _cut_preparation != null \
				and (not is_instance_valid(_cut_worker) or _cut_worker.completed()):
			_worker_coverage_usec += _cut_preparation.coverage_usec
			_worker_edit_usec += _cut_preparation.edit_usec
		if is_instance_valid(_cut_worker):
			_cut_worker.abandon()
		_cut_worker = null
		_preparation_latency_max_usec = maxi(_preparation_latency_max_usec, Time.get_ticks_usec() - _preparation_started_usec)
		_preparation_completed += 1
		_preparing_cut = null
		_cut_preparation = null
	return transaction


func _advance_preparing_cut_impl(deadline_usec: int) -> VoxelCutTransaction:
	var proposal := _preparing_cut
	var started := _diagnostic_clock_usec()
	if proposal.generation != generation or proposal.model_id != model_id or proposal.tool_hash != tool_hash:
		return _reject_transaction(_new_cut_transaction(proposal), "stale_or_wrong_tool", started)
	if not cutter.uses_native_paths() or proposal.native_paths.size() > MAX_NATIVE_PATHS:
		return _reject_transaction(_new_cut_transaction(proposal), "native_path_work_budget", started)
	# Other operation types remain ordered behind this job. A defensive revision
	# guard also prevents a direct/test mutation from publishing an old snapshot.
	if _cut_preparation != null and _preparation_revision != data_revision:
		if is_instance_valid(_cut_worker):
			_cut_worker.abandon()
		_cut_worker = null
		_cut_preparation = null
		_preparation_restarts += 1
	if _cut_preparation == null:
		_cut_preparation = CutPreparation.new()
		_cut_preparation.configure(_native_edit_paths(proposal), _coverage_min, _coverage_size, _coverage_axis_ranks)
		_preparation_revision = data_revision
	if threaded_cut_preparation:
		return _advance_threaded_cut(proposal, started)
	_cut_preparation.advance_coverage(deadline_usec)
	if not _cut_preparation.coverage_done or Time.get_ticks_usec() >= deadline_usec:
		return null
	if _cut_preparation.buffer == null:
		var window := _integer_window_without_halo(proposal.area_voxels)
		var origin := window["origin"] as Vector3i
		var size := window["size"] as Vector3i
		if size.x <= 0 or size.y <= 0 or size.z <= 0 or not _tool.is_area_editable(AABB(Vector3(origin), Vector3(size))):
			return _reject_transaction(_new_cut_transaction(proposal), "voxel_area_not_editable", started)
		_cut_preparation.coordinates = _solid_coordinates_from_buffer(_cut_preparation.unique, origin, size)
		if _cut_preparation.coordinates.is_empty():
			return _reject_transaction(_new_cut_transaction(proposal), "no_sdf_change", started)
		# Include the native cone rasterizer's one-voxel margin, plus rounding.
		# Keep the native halo inside semantic terrain ownership.
		var area := cutter._native_path_bounds(_cut_preparation.paths).grow(2.0).intersection(layout.voxel_bounds(_work_zone.voxel_scale_m))
		var buffer_window := _integer_window_without_halo(area)
		var buffer_origin := buffer_window["origin"] as Vector3i
		var buffer_size := buffer_window["size"] as Vector3i
		if buffer_size.x * buffer_size.y * buffer_size.z > MAX_STAGED_SAMPLES:
			return _reject_transaction(_new_cut_transaction(proposal), "staged_window_budget", started)
		if not _tool.is_area_editable(AABB(Vector3(buffer_origin), Vector3(buffer_size))):
			return _reject_transaction(_new_cut_transaction(proposal), "voxel_area_not_editable", started)
		var snapshot := VoxelBuffer.new()
		snapshot.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
		snapshot.create(buffer_size.x, buffer_size.y, buffer_size.z)
		_tool.copy(buffer_origin, snapshot, SDF_CHANNEL_MASK, false)
		_cut_preparation.begin_edit(snapshot, buffer_origin, _tool.get_sdf_scale(), _tool.get_sdf_strength())
	_cut_preparation.advance_edit(deadline_usec)
	if not _cut_preparation.edit_done or Time.get_ticks_usec() >= deadline_usec:
		return null
	# No yield inside publication: material validation uses current bucket stock,
	# then one SDF paste, ledger commit and truthful readiness registration.
	return _commit_proposal(proposal, _cut_preparation)


func _advance_threaded_cut(proposal: VoxelCutProposal, started: int) -> VoxelCutTransaction:
	if is_instance_valid(_cut_worker):
		if not _cut_worker.completed():
			return null
		if _cut_preparation.coordinates.is_empty():
			return _reject_transaction(_new_cut_transaction(proposal), "no_sdf_change", started)
		return _commit_proposal(proposal, _cut_preparation)
	var window := _integer_window_without_halo(proposal.area_voxels)
	var origin := window["origin"] as Vector3i
	var size := window["size"] as Vector3i
	if size.x <= 0 or size.y <= 0 or size.z <= 0 or not _tool.is_area_editable(AABB(Vector3(origin), Vector3(size))):
		return _reject_transaction(_new_cut_transaction(proposal), "voxel_area_not_editable", started)
	var area := cutter._native_path_bounds(_cut_preparation.paths).grow(2.0).intersection(layout.voxel_bounds(_work_zone.voxel_scale_m))
	var buffer_window := _integer_window_without_halo(area)
	var buffer_origin := buffer_window["origin"] as Vector3i
	var buffer_size := buffer_window["size"] as Vector3i
	if buffer_size.x * buffer_size.y * buffer_size.z > MAX_STAGED_SAMPLES:
		return _reject_transaction(_new_cut_transaction(proposal), "staged_window_budget", started)
	if not _tool.is_area_editable(AABB(Vector3(buffer_origin), Vector3(buffer_size))):
		return _reject_transaction(_new_cut_transaction(proposal), "voxel_area_not_editable", started)
	var snapshot := VoxelBuffer.new()
	snapshot.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	snapshot.create(buffer_size.x, buffer_size.y, buffer_size.z)
	_tool.copy(buffer_origin, snapshot, SDF_CHANNEL_MASK, false)
	_cut_preparation.accounting_origin = origin
	_cut_preparation.accounting_size = size
	_cut_preparation.begin_edit(snapshot, buffer_origin, _tool.get_sdf_scale(), _tool.get_sdf_strength())
	_cut_worker = CutWorker.new()
	_work_zone.get_tree().root.add_child(_cut_worker)
	_cut_worker.start(_cut_preparation)
	return null


func flush_for_test() -> Dictionary:
	if _pending_dump != null and not _flush_pending_dump_to_queue():
		return {"changed": false, "reason": "soil_queue_full"}
	return step_fixed(COMMIT_PERIOD_S)


func get_payload_snapshot() -> Dictionary:
	var grid := _contract.get("cell_grid", [1, 1, 1]) as Array
	var center := _bucket_center_local()
	var status := material_field.get_status_snapshot(grid, center)
	status["source"] = "voxel_bucket_v1"
	status["ledger_identity"] = "voxel:%d:%d" % [generation, data_revision]
	status["world_generation"] = generation
	return status


func set_diagnostics_enabled(enabled: bool) -> void:
	if diagnostics_enabled == enabled:
		return
	diagnostics_enabled = enabled
	_reset_timing_telemetry()
	if _work_zone != null:
		_work_zone.readiness.set_diagnostics_enabled(enabled)


func get_visual_snapshot() -> Dictionary:
	# Detached gameplay projection: no payload, terrain statistics, readiness
	# scans or timing-window sorting. Effects and audio pull this frequently.
	return {
		"last_transaction": _last_transaction.duplicate(true),
		"accepted_dump_event_id": _accepted_dump_event_id,
		"accepted_dump_event": _accepted_dump_event.duplicate(true),
		"dump_release_world": _dump_release_world,
		"dump_released_fill_ratio": _dump_released_fill_ratio,
		"dump_pose_valid": _dump_pose_valid,
		"opening_down_dot": _opening_down_dot,
		"contract_dump_threshold": _contract_dump_threshold,
		"effective_dump_threshold": _effective_dump_threshold,
		"dump_gate_active": _dump_gate_active,
		"rejected_dump_event_id": _rejected_dump_event_id,
		"rejected_dump_world": _rejected_dump_world,
	}


func get_status_snapshot(refresh_diagnostics: bool = false) -> Dictionary:
	var status_started_usec := _diagnostic_clock_usec()
	var payload := get_payload_snapshot() if configured else {}
	var oldest_age_ticks := 0
	var oldest_tick := _last_submitted_tick
	if _preparing_cut != null:
		oldest_tick = mini(oldest_tick, _preparing_cut.fixed_tick_begin)
	if not _queue.is_empty():
		oldest_tick = mini(oldest_tick, _queue[0].fixed_tick_begin)
	if not _soil_queue.is_empty():
		oldest_tick = mini(oldest_tick, _soil_queue[0].fixed_tick_begin)
	if _pending_dump != null:
		oldest_tick = mini(oldest_tick, _pending_dump.fixed_tick_begin)
	oldest_age_ticks = maxi(0, _last_submitted_tick - oldest_tick)
	var status := {
		"schema_version": SCHEMA_VERSION,
		"diagnostics_enabled": diagnostics_enabled,
		"configured": configured,
		"generation": generation,
		"data_revision": data_revision,
		"mesh_revision": mesh_revision,
		"collision_revision": collision_revision,
		"offzone_enabled": offzone_enabled,
		"offzone_soil": offzone_layer.get_status_snapshot() if is_instance_valid(offzone_layer) else {},
		"model_id": model_id,
		"tool_hash": tool_hash,
		"queue_depth": _queue.size() + _soil_queue.size() + (1 if _preparing_cut != null else 0),
		"cut_preparation": {
			"pending": _preparing_cut != null,
			"budget_usec": cut_preparation_budget_usec,
			"threaded": threaded_cut_preparation,
			"worker_coverage_usec": _worker_coverage_usec,
			"worker_edit_usec": _worker_edit_usec,
			"age_usec": Time.get_ticks_usec() - _preparation_started_usec if _preparing_cut != null else 0,
			"oldest_age_ticks": oldest_age_ticks,
			"slice_max_usec": _preparation_slice_max_usec,
			"latency_max_usec": _preparation_latency_max_usec,
			"completed": _preparation_completed,
			"restarts": _preparation_restarts,
		},
		"cut_queue_depth": _queue.size() + (1 if _preparing_cut != null else 0),
		"soil_queue_depth": _soil_queue.size(),
		"queue_capacity": MAX_QUEUE_DEPTH + MAX_SOIL_QUEUE_DEPTH,
		"cut_queue_capacity": MAX_QUEUE_DEPTH,
		"soil_queue_capacity": MAX_SOIL_QUEUE_DEPTH,
		"deposit_queue_depth": _soil_operation_queue_depth("deposit"),
		"pending_dump_count": 1 if _pending_dump != null else 0,
		"pending_dump_mass_q": _pending_dump.requested_mass_q if _pending_dump != null else 0,
		"pending_dump_age_s": _pending_dump_elapsed_s if _pending_dump != null else 0.0,
		"pending_dump_release_transform_world": _pending_dump.release_transform_world if _pending_dump != null else Transform3D.IDENTITY,
		"pending_dump_admission_tick": _pending_dump.admission_tick if _pending_dump != null else -1,
		"dump_batch_period_s": DUMP_BATCH_PERIOD_S,
		"dump_gate_confirmation_s": DUMP_GATE_CONFIRMATION_S,
		"dump_batch_flush_count": _dump_batch_flush_count,
		"dump_batch_coalesced_count": _dump_batch_coalesced_count,
		"dump_cancelled_count": _dump_cancelled_count,
		"dump_cancelled_mass_q": _dump_cancelled_mass_q,
		"last_dump_cancel_reason": _last_dump_cancel_reason,
		"dump_admission_policy": "bounded_deposit_fifo",
		"peak_queue_depth": _peak_queue_depth,
		"oldest_age_ticks": oldest_age_ticks,
		"pending_readiness_count": _readiness_work.size(),
		"readiness_retired_stale": _readiness_retired_stale,
		"readiness_timed_out": _readiness_timed_out,
		"submitted": _submitted_count,
		"accepted_proposals": _accepted_proposal_count,
		"committed": _committed_count,
		"rejected": _rejected_count,
		"coalesced": _coalesced_count,
		"capacity_clipped": _capacity_clipped_count,
		"duplicates": _duplicate_count,
		"stale": _stale_count,
		"affected_samples": _affected_samples_total,
		"affected_cells": _affected_cells_total,
		"commit_usec_total": _commit_usec_total,
		"commit_usec_max": _commit_usec_max,
		"commit_usec_average": float(_commit_usec_total) / float(_timed_commit_count) if _timed_commit_count > 0 else 0.0,
		"native_committed": _native_committed_count,
		"native_path_total": _native_path_total,
		"native_overburden_path_total": _native_overburden_path_total,
		"native_deposit_committed": _native_deposit_committed_count,
		"readiness_coalesced": _readiness_coalesced_count,
		"cut_accounting_mode": "sparse_coverage_approximate" if cutter.uses_native_paths() else "exact_sdf_volume",
		"deposit_accounting_mode": "native_sparse_deposit_approximate",
		"engaged": _engaged,
		"last_error": last_error,
		"last_cutter_result": _last_cutter_result.duplicate(true),
		"rejection_reasons": _rejection_reasons.duplicate(true),
		"operation_counts": _operation_counts.duplicate(true),
		"dump_gate_raw_active": _dump_gate_raw_active,
		"dump_gate_hold_s": _dump_gate_hold_s,
		"journal_size": _journal.size(),
		"payload": payload,
	}
	# Keep diagnostics and selected-world/UI payload reads on one typed status
	# surface without allowing payload fields to overwrite authority counters.
	status.merge(payload, false)
	status.merge(get_visual_snapshot())
	if not diagnostics_enabled:
		status.merge({"readiness": {}, "voxel_statistics": {}, "phase_timings_usec": {}, "allocation_proxies": {}})
		return status
	if refresh_diagnostics or _diagnostic_snapshot_cache.is_empty() \
			or status_started_usec - _diagnostic_snapshot_usec >= DIAGNOSTIC_SNAPSHOT_PERIOD_USEC:
		_diagnostic_snapshot_cache = {
			"readiness": _work_zone.readiness.get_status_snapshot() if _work_zone != null else {},
			"voxel_statistics": _work_zone.terrain.get_statistics() if _work_zone != null and _work_zone.terrain != null else {},
			"phase_timings_usec": _phase_timing_snapshot(),
			"allocation_proxies": {
				"unit": "object_count_proxy_not_bytes",
				"proposal": _proposal_allocation_proxy.snapshot(),
				"commit": _commit_allocation_proxy.snapshot(),
			},
		}
		_diagnostic_snapshot_usec = status_started_usec
		_status_digest_timing_usec.record(_diagnostic_clock_usec() - status_started_usec)
		(_diagnostic_snapshot_cache["phase_timings_usec"] as Dictionary)["status_digest"] = _status_digest_timing_usec.snapshot()
	status.merge(_diagnostic_snapshot_cache.duplicate(true))
	return status


func _diagnostic_clock_usec() -> int:
	return Time.get_ticks_usec() if diagnostics_enabled or performance_timing_enabled else 0


func _reset_timing_telemetry() -> void:
	_commit_usec_total = 0
	_commit_usec_max = 0
	_timed_commit_count = 0
	_diagnostic_snapshot_cache.clear()
	_diagnostic_snapshot_usec = 0
	for window in [
		_proposal_timing_usec,
		_commit_timing_usec,
		_rejected_commit_timing_usec,
		_coverage_timing_usec,
		_material_timing_usec,
		_native_edit_timing_usec,
		_digest_timing_usec,
		_readiness_issue_timing_usec,
		_status_digest_timing_usec,
		_proposal_allocation_proxy,
		_commit_allocation_proxy,
	]:
		(window as VoxelTimingWindow).clear()
	_operation_commit_timing.clear()
	for operation in ["cut", "deposit"]:
		_operation_commit_timing[operation] = TimingWindow.new()


func _record_proposal_telemetry(started_usec: int, allocation_proxy: int) -> void:
	if not diagnostics_enabled:
		return
	_proposal_timing_usec.record(_diagnostic_clock_usec() - started_usec)
	_proposal_allocation_proxy.record(allocation_proxy)


func _record_transaction_telemetry(transaction: VoxelCutTransaction) -> void:
	if transaction == null or (not diagnostics_enabled and not performance_timing_enabled):
		return
	if not transaction.accepted():
		if diagnostics_enabled:
			_rejected_commit_timing_usec.record(transaction.commit_usec)
		return
	_timed_commit_count += 1
	if not diagnostics_enabled:
		return
	_commit_timing_usec.record(transaction.commit_usec)
	_record_nonzero_timing(_coverage_timing_usec, transaction.coverage_usec)
	_record_nonzero_timing(_material_timing_usec, transaction.material_usec)
	_record_nonzero_timing(_native_edit_timing_usec, transaction.native_edit_usec)
	_record_nonzero_timing(_digest_timing_usec, transaction.digest_usec)
	_record_nonzero_timing(_readiness_issue_timing_usec, transaction.readiness_issue_usec)
	# Godot does not expose per-transaction allocator bytes here. This explicit
	# object-count proxy tracks the variable-size collections that dominate the
	# proposal/commit path without pretending to be a byte measurement.
	_commit_allocation_proxy.record(
		transaction.coverage_candidate_count + transaction.coverage_new_count \
			+ transaction.native_path_count + transaction.affected_cells
	)
	var operation_window_value: Variant = _operation_commit_timing.get(transaction.operation)
	if operation_window_value is VoxelTimingWindow:
		(operation_window_value as VoxelTimingWindow).record(transaction.commit_usec)


func _record_nonzero_timing(window: VoxelTimingWindow, value_usec: int) -> void:
	if value_usec > 0:
		window.record(value_usec)


func _phase_timing_snapshot() -> Dictionary:
	var operation_commit: Dictionary = {}
	for operation_value in _operation_commit_timing.keys():
		var operation := String(operation_value)
		var window_value: Variant = _operation_commit_timing.get(operation_value)
		if window_value is VoxelTimingWindow:
			operation_commit[operation] = (window_value as VoxelTimingWindow).snapshot()
	return {
		"window_size": VoxelTimingWindow.DEFAULT_CAPACITY,
		"proposal_generation": _proposal_timing_usec.snapshot(),
		"commit": _commit_timing_usec.snapshot(),
		"rejected_commit": _rejected_commit_timing_usec.snapshot(),
		"commit_by_operation": operation_commit,
		"coverage": _coverage_timing_usec.snapshot(),
		"material_accounting": _material_timing_usec.snapshot(),
		"native_edit": _native_edit_timing_usec.snapshot(),
		"digest": _digest_timing_usec.snapshot(),
		"readiness_issue": _readiness_issue_timing_usec.snapshot(),
		"status_digest": _status_digest_timing_usec.snapshot(),
	}


func get_journal_snapshot() -> Array[Dictionary]:
	return _journal.duplicate(true)


func _coalesce_or_enqueue(proposal: VoxelCutProposal) -> bool:
	if not _queue.is_empty():
		var index := _queue.size() - 1
		var pending := _queue[index]
		# A deferred job must not let its successor grow with every incoming tick.
		# Keep the original 20Hz batch horizon and preserve later sweeps separately.
		var within_batch := cut_preparation_budget_usec <= 0 or proposal.fixed_tick_end - pending.fixed_tick_begin < MAX_COALESCED_CUT_TICKS
		var merged_native_paths: Array[Dictionary] = []
		if within_batch:
			merged_native_paths = _merge_native_paths(pending.native_paths, proposal.native_paths)
		if pending.generation != proposal.generation or pending.model_id != proposal.model_id \
				or pending.authority_epoch != proposal.authority_epoch:
			pass
		elif within_batch and pending.area_voxels.intersects(proposal.area_voxels) \
				and pending.fixed_tick_end < proposal.fixed_tick_begin \
				and pending.sequence < proposal.sequence \
				and pending.capsules.size() + pending.clearance_capsules.size() \
					+ proposal.capsules.size() + proposal.clearance_capsules.size() <= MAX_PROPOSAL_CAPSULES \
				and pending.native_paths.size() + proposal.native_paths.size() <= MAX_NATIVE_PATH_INPUTS \
				and merged_native_paths.size() <= MAX_NATIVE_PATHS:
			_queue[index] = CutProposal.create({
			"generation": generation,
			"fixed_tick_begin": mini(pending.fixed_tick_begin, proposal.fixed_tick_begin),
			"fixed_tick_end": maxi(pending.fixed_tick_end, proposal.fixed_tick_end),
			"sequence": maxi(pending.sequence, proposal.sequence),
			"model_id": model_id,
			"authority_epoch": proposal.authority_epoch,
			"tool_hash": tool_hash,
			"area_voxels": pending.area_voxels.merge(proposal.area_voxels),
			"capsules": pending.capsules + proposal.capsules,
			"clearance_capsules": pending.clearance_capsules + proposal.clearance_capsules,
			"native_paths": merged_native_paths,
			"probe_world": proposal.probe_world,
			"quality_flags": ["coalesced", "continuous_half_voxel_subdivision", "constrained_clearance"],
			})
			_coalesced_count += 1
			return true
	if _queue.size() + (1 if _preparing_cut != null else 0) >= MAX_QUEUE_DEPTH:
		return false
	_queue.append(proposal.duplicate_typed())
	_peak_queue_depth = maxi(_peak_queue_depth, _queue.size() + (1 if _preparing_cut != null else 0))
	return true


func _merge_native_paths(first: Array[Dictionary], second: Array[Dictionary]) -> Array[Dictionary]:
	var merged: Array[Dictionary] = []
	var indexes: Dictionary = {}
	for path in first:
		var copy := path.duplicate(true)
		indexes[String(copy.get("path_id", ""))] = merged.size()
		merged.append(copy)
	for path in second:
		var path_id := String(path.get("path_id", ""))
		var role := String(path.get("role", ""))
		if not indexes.has(path_id):
			indexes[path_id] = merged.size()
			merged.append(path.duplicate(true))
			continue
		var index := int(indexes[path_id])
		var target := merged[index]
		if String(target.get("role", "")) != role:
			continue
		var target_points := target.get("points_voxels", PackedVector3Array()) as PackedVector3Array
		var target_radii := target.get("radii_voxels", PackedFloat32Array()) as PackedFloat32Array
		var incoming_points := path.get("points_voxels", PackedVector3Array()) as PackedVector3Array
		var incoming_radii := path.get("radii_voxels", PackedFloat32Array()) as PackedFloat32Array
		for point_index in incoming_points.size():
			if point_index == 0 and not target_points.is_empty() \
					and target_points[target_points.size() - 1].is_equal_approx(incoming_points[point_index]):
				continue
			target_points.append(incoming_points[point_index])
			target_radii.append(incoming_radii[point_index])
		target["points_voxels"] = target_points
		target["radii_voxels"] = target_radii
		merged[index] = target
	return merged


func _stage_pending_dump(proposal: VoxelSoilOperationProposal) -> Dictionary:
	var landing_key := _dump_landing_key(proposal.deposit_world)
	if _pending_dump != null and (
		_pending_dump_key != landing_key
		or _pending_dump.generation != proposal.generation
		or _pending_dump.authority_epoch != proposal.authority_epoch
	):
		if not _flush_pending_dump_to_queue():
			return {"accepted": false, "reason": "soil_queue_full", "staged": false}
	var available_mass_q := maxi(0, material_field.bucket_mass_q - _queued_deposit_mass_q())
	if available_mass_q <= 0:
		return {"accepted": true, "reason": "dump_mass_already_reserved", "staged": false}
	if _pending_dump == null:
		var initial_mass_q := mini(proposal.requested_mass_q, available_mass_q)
		_pending_dump = _resized_dump_proposal(proposal, initial_mass_q, proposal.fixed_tick_begin, 0)
		if _pending_dump == null:
			return {"accepted": false, "reason": "invalid_dump_batch", "staged": false}
		_pending_dump_elapsed_s = 0.0
		_pending_dump_key = landing_key
	else:
		var merged_mass_q := mini(
			available_mass_q,
			_pending_dump.requested_mass_q + proposal.requested_mass_q,
		)
		var merged := _resized_dump_proposal(
			proposal,
			merged_mass_q,
			_pending_dump.fixed_tick_begin,
			roundi(_pending_dump_elapsed_s * 1000000.0),
		)
		if merged == null:
			return {"accepted": false, "reason": "invalid_dump_batch", "staged": false}
		merged.support_query_usec += _pending_dump.support_query_usec
		_pending_dump = merged
		_dump_batch_coalesced_count += 1
	if _pending_dump.requested_mass_q >= available_mass_q:
		# Commit a full batch on the next fixed step.
		_pending_dump_elapsed_s = DUMP_BATCH_PERIOD_S
	return {"accepted": true, "reason": "dump_pending", "staged": true}


func _flush_pending_dump_to_queue() -> bool:
	if _pending_dump == null:
		return true
	var fields := _pending_dump.to_dictionary()
	fields["batch_wait_usec"] = roundi(_pending_dump_elapsed_s * 1000000.0)
	var queued := SoilOperationProposal.create(fields)
	if not queued.is_valid() or not _coalesce_or_enqueue_soil(queued):
		return false
	_pending_dump = null
	_pending_dump_elapsed_s = 0.0
	_pending_dump_key = ""
	_dump_batch_flush_count += 1
	return true


func _cancel_uncommitted_dumps(reason: String) -> int:
	var cancelled_count := 0
	var cancelled_mass_q := 0
	if _pending_dump != null:
		cancelled_count += 1
		cancelled_mass_q += _pending_dump.requested_mass_q
		_pending_dump = null
		_pending_dump_elapsed_s = 0.0
		_pending_dump_key = ""
	for index in range(_soil_queue.size() - 1, -1, -1):
		if _soil_queue[index].operation != "deposit":
			continue
		cancelled_count += 1
		cancelled_mass_q += _soil_queue[index].requested_mass_q
		_soil_queue.remove_at(index)
	if cancelled_count > 0:
		_dump_cancelled_count += cancelled_count
		_dump_cancelled_mass_q += cancelled_mass_q
		_last_dump_cancel_reason = reason
	return cancelled_count


func _queued_deposit_mass_q() -> int:
	var total := 0
	for proposal in _soil_queue:
		if proposal.operation == "deposit":
			total += proposal.requested_mass_q
	return total


func _dump_landing_key(deposit_world: Vector3) -> String:
	var deposit_voxels := layout.world_to_voxel(deposit_world, _work_zone.voxel_scale_m)
	return "%d,%d" % [
		floori(deposit_voxels.x / DUMP_LANDING_NEIGHBORHOOD_VOXELS),
		floori(deposit_voxels.z / DUMP_LANDING_NEIGHBORHOOD_VOXELS),
	]


func _resized_dump_proposal(
	base: VoxelSoilOperationProposal,
	requested_mass_q: int,
	fixed_tick_begin: int,
	batch_wait_usec: int
) -> VoxelSoilOperationProposal:
	if base == null or base.shapes.is_empty() or requested_mass_q <= 0:
		return null
	var base_shape := base.shapes[0]
	var old_radius_voxels := float(base_shape.get("radius_voxels", DEPOSIT_MIN_RADIUS_VOXELS))
	var support_voxels := (base_shape.get("a_voxels", Vector3.ZERO) as Vector3) \
		- Vector3.UP * old_radius_voxels * 0.2
	var support_world := layout.voxel_to_world(support_voxels, _work_zone.voxel_scale_m)
	var shape_data := _deposit_shape_for_mass(requested_mass_q, support_world)
	if shape_data.is_empty():
		return null
	var flags: Array[String] = base.quality_flags.duplicate()
	flags.append("native_repose_profile")
	return SoilOperationProposal.create({
		"generation": base.generation,
		"fixed_tick_begin": fixed_tick_begin,
		"fixed_tick_end": base.fixed_tick_end,
		"sequence": base.sequence,
		"model_id": base.model_id,
		"authority_epoch": base.authority_epoch,
		"tool_hash": base.tool_hash,
		"operation": "deposit",
		"area_voxels": shape_data.get("area_voxels", AABB()) as AABB,
		"shapes": [shape_data.get("shape", {}) as Dictionary],
		"requested_mass_q": requested_mass_q,
		"release_world": base.release_world,
		"deposit_world": shape_data.get("deposit_world", support_world) as Vector3,
		"release_fill_ratio": base.release_fill_ratio,
		"release_transform_world": base.release_transform_world,
		"release_normal_world": base.release_normal_world,
		"release_direction_world": base.release_direction_world,
		"admission_tick": base.admission_tick,
		"support_query_usec": base.support_query_usec,
		"batch_wait_usec": batch_wait_usec,
		"quality_flags": flags,
	})


func _deposit_shape_for_mass(requested_mass_q: int, support_world: Vector3) -> Dictionary:
	if requested_mass_q <= 0 or not support_world.is_finite():
		return {}
	var deposit_volume_m3 := material_field.volume_for_mass_q(requested_mass_q)
	var repose_slope := maxf(0.2, tan(deg_to_rad(REPOSE_ANGLE_DEG)))
	var minimum_radius_m := _work_zone.voxel_scale_m * DEPOSIT_MIN_RADIUS_VOXELS
	var maximum_radius_m := _work_zone.voxel_scale_m * DEPOSIT_MAX_RADIUS_VOXELS
	var radius_world := clampf(
		pow(maxf(VOLUME_EPSILON_M3, 3.0 * deposit_volume_m3 / (PI * repose_slope)), 1.0 / 3.0),
		minimum_radius_m,
		maximum_radius_m,
	)
	var height_world := clampf(
		3.0 * deposit_volume_m3 / maxf(PI * radius_world * radius_world, VOLUME_EPSILON_M3),
		_work_zone.voxel_scale_m,
		_work_zone.voxel_scale_m * DEPOSIT_MAX_HEIGHT_VOXELS,
	)
	var radius_voxels := radius_world / _work_zone.voxel_scale_m
	var base_world := support_world + Vector3.UP * radius_world * 0.2
	var top_world := support_world + Vector3.UP * maxf(height_world, radius_world * 0.8)
	var shape := {
		"mode": "add",
		"a_voxels": layout.world_to_voxel(base_world, _work_zone.voxel_scale_m),
		"b_voxels": layout.world_to_voxel(top_world, _work_zone.voxel_scale_m),
		"radius_voxels": radius_voxels,
	}
	var area := _merge_shape_area(AABB(), shape)
	return {
		"shape": shape,
		"area_voxels": area,
		"deposit_world": base_world.lerp(top_world, 0.5),
	}


func _coalesce_or_enqueue_soil(proposal: VoxelSoilOperationProposal) -> bool:
	# Dump batches are already coalesced before publication. Only deposits may
	# enter the product soil queue; there is no background compaction work.
	if proposal.operation != "deposit" or _soil_queue.size() >= MAX_SOIL_QUEUE_DEPTH:
		return false
	_soil_queue.append(proposal.duplicate_typed())
	_peak_queue_depth = maxi(_peak_queue_depth, _queue.size() + _soil_queue.size())
	return true


func _dequeue_next_soil_proposal() -> VoxelSoilOperationProposal:
	return _soil_queue.pop_front()


func _soil_operation_queue_depth(operation: String) -> int:
	var count := 0
	for proposal in _soil_queue:
		if proposal.operation == operation:
			count += 1
	return count


func _new_cut_transaction(proposal: VoxelCutProposal) -> VoxelCutTransaction:
	var transaction := CutTransaction.new()
	transaction.generation = proposal.generation
	transaction.sequence = proposal.sequence
	transaction.fixed_tick_begin = proposal.fixed_tick_begin
	transaction.fixed_tick_end = proposal.fixed_tick_end
	transaction.model_id = proposal.model_id
	transaction.operation = "cut"
	transaction.area_voxels = proposal.area_voxels
	transaction.input_hash = proposal.input_hash
	transaction.transaction_id = _transaction_id(transaction.operation, proposal.sequence, proposal.input_hash)
	return transaction


func _commit_proposal(proposal: VoxelCutProposal, prepared: VoxelCutPreparation = null) -> VoxelCutTransaction:
	var started := _diagnostic_clock_usec()
	var transaction := _new_cut_transaction(proposal)
	if proposal.generation != generation or proposal.model_id != model_id or proposal.tool_hash != tool_hash:
		return _reject_transaction(transaction, "stale_or_wrong_tool", started)
	if not proposal.native_paths.is_empty():
		return _commit_native_proposal(proposal, transaction, started, prepared)
	var window := _integer_window(proposal.area_voxels)
	var origin := window["origin"] as Vector3i
	var size := window["size"] as Vector3i
	var sample_count := size.x * size.y * size.z
	if sample_count <= 0 or sample_count > MAX_STAGED_SAMPLES:
		return _reject_transaction(transaction, "staged_window_budget", started)
	var edit_area := AABB(Vector3(origin), Vector3(size))
	if not _tool.is_area_editable(edit_area):
		return _reject_transaction(transaction, "voxel_area_not_editable", started)
	var buffer := VoxelBuffer.new()
	buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	buffer.create(size.x, size.y, size.z)
	_tool.copy(origin, buffer, SDF_CHANNEL_MASK, false)
	var original := _buffer_values(buffer, size)
	transaction.pre_sdf_digest = _digest_values(original) if diagnostics_enabled else ""
	var full_values := original.duplicate()
	var shapes := proposal.capsules.duplicate()
	# Clearance applies at a radius floor that covers the voxel lattice
	# half-diagonal; the declared capsule radius alone can leave solid
	# centers inside the bucket envelope. Copies keep the proposal
	# contract's declared geometry untouched.
	for capsule in proposal.clearance_capsules:
		var applied := capsule.duplicate()
		applied["radius_voxels"] = maxf(
			float(capsule.get("radius_voxels", 0.0)),
			CLEARANCE_APPLY_RADIUS_VOXELS
		)
		shapes.append(applied)
	if shapes.size() > MAX_PROPOSAL_CAPSULES:
		return _reject_transaction(transaction, "capsule_work_budget", started)
	var changed_indices := PackedInt32Array()
	var changed_samples := _apply_shapes(full_values, size, origin, shapes, changed_indices)
	if changed_samples <= 0:
		return _reject_transaction(transaction, "no_sdf_change", started)
	var full_cells := _cell_changes(original, full_values, size, origin, changed_indices)
	var requested_volume := _sum_removed_volume(full_cells)
	transaction.requested_volume_m3 = requested_volume
	transaction.requested_mass_q = material_field.mass_q_for_volume(requested_volume)
	if requested_volume <= VOLUME_EPSILON_M3 or transaction.requested_mass_q <= 0:
		return _reject_transaction(transaction, "sub_quantum_change", started)
	var final_values := full_values
	var final_cells := full_cells
	# Geometry continues at full capacity; only captured inventory is capped.
	var represented_mass_q := material_field.mass_q_for_volume(_sum_removed_volume(final_cells))
	var accepted_target_q := represented_mass_q
	transaction.represented_mass_q = represented_mass_q
	transaction.mass_discretization_error_q = represented_mass_q - accepted_target_q
	transaction.mass_discretization_tolerance_q = material_field.mass_q_for_volume(pow(_work_zone.voxel_scale_m, 3.0))
	if absi(transaction.mass_discretization_error_q) > transaction.mass_discretization_tolerance_q:
		return _reject_transaction(transaction, "mass_discretization_tolerance", started)
	_assign_cell_mass(final_cells, accepted_target_q)
	var material_stage := material_field.stage_cut(final_cells, accepted_target_q, true)
	if not bool(material_stage.get("valid", false)):
		return _reject_transaction(transaction, String(material_stage.get("reason", "material_stage_failed")), started)
	transaction.accepted_mass_q = int(material_stage.get("accepted_mass_q", 0))
	transaction.captured_mass_q = int(material_stage.get("captured_mass_q", transaction.accepted_mass_q))
	transaction.discarded_mass_q = int(material_stage.get("discarded_mass_q", 0))
	transaction.capacity_clipped = transaction.discarded_mass_q > 0
	if transaction.capacity_clipped:
		_capacity_clipped_count += 1
	if transaction.accepted_mass_q != accepted_target_q:
		return _reject_transaction(transaction, "material_geometry_mass_mismatch", started)
	if not material_field.can_commit_cut(material_stage):
		return _reject_transaction(transaction, "material_commit_invariant", started)
	transaction.accepted_volume_m3 = material_field.volume_for_mass_q(transaction.accepted_mass_q)
	transaction.affected_cells = final_cells.size()
	transaction.affected_samples = changed_indices.size()
	_write_values(buffer, size, final_values)
	transaction.post_sdf_digest = _digest_values(final_values) if diagnostics_enabled else ""
	if original == final_values:
		return _reject_transaction(transaction, "unchanged_sdf_digest", started)
	var pre_hit_y := _ray_surface_y(proposal.probe_world)
	_tool.paste(origin, buffer, SDF_CHANNEL_MASK)
	# can_commit_cut() was validated immediately before paste with no intervening
	# material mutation; the following commit therefore has no reject branch.
	material_field.commit_cut(material_stage)
	data_revision += 1
	transaction.revision = data_revision
	transaction.commit_usec = _diagnostic_clock_usec() - started
	var cleanup := _apply_support_cleanup(edit_area)
	transaction.support_cleanup_usec = int(cleanup.get("usec", 0))
	transaction.support_deleted_samples = int(cleanup.get("deleted_samples", 0))
	transaction.support_columns = int(cleanup.get("columns", 0))
	_committed_count += 1
	_operation_counts["cut"] = int(_operation_counts.get("cut", 0)) + 1
	_affected_samples_total += transaction.affected_samples
	_affected_cells_total += transaction.affected_cells
	_commit_usec_total += transaction.commit_usec
	_commit_usec_max = maxi(_commit_usec_max, transaction.commit_usec)
	var readiness_started := _diagnostic_clock_usec()
	var cleanup_area := cleanup.get("area", AABB()) as AABB
	_issue_readiness_work(
		edit_area if cleanup_area.size == Vector3.ZERO else edit_area.merge(cleanup_area),
		data_revision,
		&"voxel_bucket_cut",
		proposal.probe_world,
		pre_hit_y,
		"lower",
	)
	transaction.readiness_issue_usec = _diagnostic_clock_usec() - readiness_started
	var commit_before_readiness := transaction.commit_usec
	transaction.commit_usec = _diagnostic_clock_usec() - started
	_commit_usec_total += transaction.commit_usec - commit_before_readiness
	_commit_usec_max = maxi(_commit_usec_max, transaction.commit_usec)
	return transaction


func _native_edit_paths(proposal: VoxelCutProposal) -> Array[Dictionary]:
	# Clearance capsules mark the bucket-envelope volume that must be air after
	# the commit. Convert them into two-point paths so they share the same
	# coverage ledger and native removal pass as ordinary cut paths; their
	# displaced soil is credited like any other cut mass instead of vanishing.
	var edit_paths := proposal.native_paths
	if not proposal.clearance_capsules.is_empty():
		edit_paths = proposal.native_paths.duplicate()
		for capsule in proposal.clearance_capsules:
			var clearance_radius := maxf(
				float(capsule.get("radius_voxels", 0.0)),
				CLEARANCE_APPLY_RADIUS_VOXELS
			)
			edit_paths.append({
				"path_id": String(capsule.get("source", "clearance")),
				"role": "clearance",
				"components": ["clearance"],
				"points_voxels": PackedVector3Array([
					capsule.get("a_voxels", Vector3.ZERO) as Vector3,
					capsule.get("b_voxels", Vector3.ZERO) as Vector3,
				]),
				"radii_voxels": PackedFloat32Array([clearance_radius, clearance_radius]),
			})
	return edit_paths


func _commit_native_proposal(
	proposal: VoxelCutProposal,
	transaction: VoxelCutTransaction,
	started_usec: int,
	prepared: VoxelCutPreparation = null
) -> VoxelCutTransaction:
	if not cutter.uses_native_paths() or proposal.native_paths.size() > MAX_NATIVE_PATHS:
		return _reject_transaction(transaction, "native_path_work_budget", started_usec)
	var window := _integer_window_without_halo(proposal.area_voxels)
	var origin := window.get("origin", Vector3i.ZERO) as Vector3i
	var size := window.get("size", Vector3i.ZERO) as Vector3i
	if size.x <= 0 or size.y <= 0 or size.z <= 0:
		return _reject_transaction(transaction, "native_edit_area_empty", started_usec)
	var edit_area := AABB(Vector3(origin), Vector3(size))
	if not _tool.is_area_editable(edit_area):
		return _reject_transaction(transaction, "voxel_area_not_editable", started_usec)
	var phase_started := _diagnostic_clock_usec()
	var geometry_candidates: Dictionary = {}
	var edit_paths := _native_edit_paths(proposal) if prepared == null else prepared.paths
	transaction.clearance_path_count = proposal.clearance_capsules.size()
	var coverage_coordinates: Array[Vector3i]
	if prepared == null:
		coverage_coordinates = _native_coverage_coordinates(edit_paths, origin, size, geometry_candidates)
	else:
		coverage_coordinates = prepared.coordinates
		geometry_candidates = prepared.geometry_candidates
	transaction.coverage_usec = _diagnostic_clock_usec() - phase_started
	transaction.coverage_candidate_count = coverage_coordinates.size()
	if coverage_coordinates.is_empty():
		return _reject_transaction(transaction, "no_sdf_change", started_usec)
	phase_started = _diagnostic_clock_usec()
	transaction.pre_sdf_digest = _native_sample_digest(coverage_coordinates) if diagnostics_enabled else ""
	transaction.digest_usec += _diagnostic_clock_usec() - phase_started
	var voxel_volume_m3 := pow(_work_zone.voxel_scale_m, 3.0)
	phase_started = _diagnostic_clock_usec()
	var material_stage := material_field.stage_approximate_cut(coverage_coordinates, voxel_volume_m3, true)
	# Sparse credit may include the edge of a cell that an earlier brush did
	# not remove. Credit deduplication is not evidence that geometry is empty.
	var geometry_only := not bool(material_stage.get("valid", false)) \
		and material_field.has_credited_cut_coordinates(coverage_coordinates)
	if geometry_only and not _has_geometry_candidate(geometry_candidates, coverage_coordinates):
		return _reject_transaction(transaction, "no_sdf_change", started_usec)
	if not bool(material_stage.get("valid", false)) and not geometry_only:
		return _reject_transaction(transaction, String(material_stage.get("reason", "material_stage_failed")), started_usec)
	if not geometry_only and not material_field.can_commit_approximate_cut(material_stage):
		return _reject_transaction(transaction, "material_commit_invariant", started_usec)
	if geometry_only:
		material_stage = {}
	transaction.material_usec += _diagnostic_clock_usec() - phase_started
	transaction.accounting_mode = "sparse_coverage_approximate"
	transaction.requested_mass_q = int(material_stage.get("requested_mass_q", 0))
	transaction.accepted_mass_q = int(material_stage.get("accepted_mass_q", 0))
	transaction.captured_mass_q = int(material_stage.get("captured_mass_q", transaction.accepted_mass_q))
	transaction.discarded_mass_q = int(material_stage.get("discarded_mass_q", 0))
	transaction.represented_mass_q = transaction.requested_mass_q
	transaction.capacity_clipped = bool(material_stage.get("capacity_clipped", false))
	transaction.mass_discretization_error_q = transaction.requested_mass_q - transaction.accepted_mass_q
	transaction.accepted_volume_m3 = material_field.volume_for_mass_q(transaction.accepted_mass_q)
	transaction.requested_volume_m3 = material_field.volume_for_mass_q(transaction.requested_mass_q)
	transaction.coverage_new_count = (material_stage.get("mutations", []) as Array).size()
	transaction.affected_cells = transaction.coverage_new_count
	transaction.affected_samples = coverage_coordinates.size()
	transaction.native_path_count = proposal.native_paths.size()
	for path in proposal.native_paths:
		if String(path.get("role", "")) == "overburden_cleanup" \
				or (path.get("components", []) as Array).has("overburden_cleanup"):
			transaction.overburden_path_count += 1
	var pre_hit_y := _ray_surface_y(proposal.probe_world)
	_tool.channel = VoxelBuffer.CHANNEL_SDF
	_tool.mode = VoxelTool.MODE_REMOVE
	phase_started = _diagnostic_clock_usec()
	if prepared != null:
		_tool.paste(prepared.buffer_origin, prepared.buffer, SDF_CHANNEL_MASK)
	elif layout.voxel_bounds(_work_zone.voxel_scale_m).encloses(cutter._native_path_bounds(edit_paths).grow(2.0)):
		for path in edit_paths:
			_tool.do_path(path["points_voxels"], path["radii_voxels"])
	else:
		# Clip native rasterization too, not just its mass-accounting window.
		# A private buffer makes crossing the finite terrain edge an ordinary cut.
		var area := cutter._native_path_bounds(edit_paths).grow(2.0).intersection(layout.voxel_bounds(_work_zone.voxel_scale_m))
		var clipped_window := _integer_window_without_halo(area)
		var clipped_origin := clipped_window["origin"] as Vector3i
		var clipped_size := clipped_window["size"] as Vector3i
		if clipped_size.x * clipped_size.y * clipped_size.z > MAX_STAGED_SAMPLES or not _tool.is_area_editable(AABB(Vector3(clipped_origin), Vector3(clipped_size))):
			return _reject_transaction(transaction, "voxel_area_not_editable", started_usec)
		var snapshot := VoxelBuffer.new()
		snapshot.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
		snapshot.create(clipped_size.x, clipped_size.y, clipped_size.z)
		_tool.copy(clipped_origin, snapshot, SDF_CHANNEL_MASK, false)
		var job := CutPreparation.new()
		job.paths = edit_paths
		job.begin_edit(snapshot, clipped_origin, _tool.get_sdf_scale(), _tool.get_sdf_strength())
		while not job.edit_done:
			job.advance_edit(Time.get_ticks_usec() + 1000000)
		_tool.paste(clipped_origin, snapshot, SDF_CHANNEL_MASK)
	transaction.native_geometry_only = geometry_only
	transaction.native_edit_usec = _diagnostic_clock_usec() - phase_started
	phase_started = _diagnostic_clock_usec()
	transaction.post_sdf_digest = _native_sample_digest(coverage_coordinates) if diagnostics_enabled else ""
	transaction.digest_usec += _diagnostic_clock_usec() - phase_started
	# The material stage is validated before the irreversible native edit. The
	# native API is synchronous and has no reject result, so this commit cannot
	# race another material mutation inside the single authority transaction.
	phase_started = _diagnostic_clock_usec()
	if not geometry_only:
		material_field.commit_approximate_cut(material_stage)
	transaction.material_usec += _diagnostic_clock_usec() - phase_started
	data_revision += 1
	transaction.revision = data_revision
	if transaction.capacity_clipped:
		_capacity_clipped_count += 1
	_committed_count += 1
	_native_committed_count += 1
	_native_path_total += transaction.native_path_count
	_native_overburden_path_total += transaction.overburden_path_count
	_operation_counts["cut"] = int(_operation_counts.get("cut", 0)) + 1
	_affected_samples_total += transaction.affected_samples
	_affected_cells_total += transaction.affected_cells
	var cleanup := _apply_support_cleanup(edit_area)
	transaction.support_cleanup_usec = int(cleanup.get("usec", 0))
	transaction.support_deleted_samples = int(cleanup.get("deleted_samples", 0))
	transaction.support_columns = int(cleanup.get("columns", 0))
	phase_started = _diagnostic_clock_usec()
	var cleanup_area := cleanup.get("area", AABB()) as AABB
	_issue_readiness_work(
		edit_area if cleanup_area.size == Vector3.ZERO else edit_area.merge(cleanup_area),
		data_revision,
		&"voxel_bucket_cut_native",
		proposal.probe_world,
		pre_hit_y,
		"lower",
	)
	transaction.readiness_issue_usec = _diagnostic_clock_usec() - phase_started
	transaction.commit_usec = _diagnostic_clock_usec() - started_usec
	_commit_usec_total += transaction.commit_usec
	_commit_usec_max = maxi(_commit_usec_max, transaction.commit_usec)
	return transaction


func submit_track_compaction(_chassis_status: Dictionary) -> Dictionary:
	# Track compaction is removed; retain a deterministic legacy seam.
	return {"accepted": false, "reason": "track_compaction_disabled"}


func _update_dump_gate_diagnostics(pose_snapshot: Dictionary, delta_s: float) -> void:
	_dump_pose_valid = bool(pose_snapshot.get("valid", false))
	# Simple-digging mode never opens the gate: no proposal can be built and
	# staged deposit transactions keep failing admission, so contained soil
	# can only ever stay in the bucket.
	if not _dump_gate_enabled:
		_opening_down_dot = -1.0
		_dump_gate_raw_active = false
		_dump_gate_active = false
		_dump_gate_hold_s = 0.0
		return
	var contract := pose_snapshot.get("contract", {}) as Dictionary
	var interaction := contract.get("interaction", {}) as Dictionary
	_contract_dump_threshold = float(interaction.get(
		"dump_opening_down_dot",
		SoilContractDescriptor.MIN_DUMP_OPENING_DOWN_DOT,
	))
	_effective_dump_threshold = Release.threshold(interaction)
	var opening_normal := Release.opening_normal(pose_snapshot)
	if not _dump_pose_valid or not opening_normal.is_finite() or opening_normal.length_squared() < 0.99:
		_opening_down_dot = -1.0
		_dump_gate_raw_active = false
		_dump_gate_active = false
		_dump_gate_hold_s = 0.0
		return
	_opening_down_dot = opening_normal.normalized().dot(Vector3.DOWN)
	_dump_gate_raw_active = _opening_down_dot >= _effective_dump_threshold
	var current := pose_snapshot.get("current", {}) as Dictionary
	# Retain material while cutting or while the outlet is buried. A transient
	# down-facing pose during a scoop is not a free-air unload operation.
	if _engaged or not _queue.is_empty() or not current.has("opening"):
		_dump_gate_raw_active = false
	elif _dump_gate_raw_active:
		var opening := current["opening"] as Transform3D
		var outlet_world := opening.origin + opening_normal * 0.12
		var editable := layout.editable_world_bounds(_work_zone.voxel_scale_m)
		# Air above the bounded voxel volume is a valid release source. Querying
		# unloaded/out-of-volume SDF there can return zero and falsely close it.
		if not layout.owns_world_xz(Vector2(outlet_world.x, outlet_world.z)):
			pass # There is no voxel soil outside the finite volume to bury the lip.
		elif outlet_world.y < editable.position.y:
			_dump_gate_raw_active = false
		elif outlet_world.y < editable.end.y:
			var outlet := layout.world_to_voxel(outlet_world, _work_zone.voxel_scale_m)
			if _tool.get_voxel_f(Vector3i(roundi(outlet.x), roundi(outlet.y), roundi(outlet.z))) <= 0.0:
				_dump_gate_raw_active = false
	if _dump_gate_raw_active:
		_dump_gate_hold_s = minf(
			DUMP_GATE_CONFIRMATION_S,
			_dump_gate_hold_s + clampf(delta_s, 0.0, DUMP_BATCH_PERIOD_S),
		)
	else:
		_dump_gate_hold_s = 0.0
	_dump_gate_active = _dump_gate_raw_active \
		and _dump_gate_hold_s + 0.000001 >= DUMP_GATE_CONFIRMATION_S


func _minimum_dump_mass_q() -> int:
	# Surface plans, interpolation and 16-bit SDF cannot represent arbitrarily
	# small deposits. Retain this sub-visual stock; never cycle it through flight
	# repeatedly or discard it from the conservation ledger.
	return maxi(1, material_field.mass_q_for_volume(pow(_work_zone.voxel_scale_m, 3.0) * MIN_DUMP_VOLUME_VOXELS))


func _build_dump_proposal(pose_snapshot: Dictionary, identity: Dictionary, delta_s: float) -> Dictionary:
	if material_field.bucket_mass_q <= 0 or not bool(pose_snapshot.get("valid", false)):
		return {"attempted": false}
	var contract := pose_snapshot.get("contract", {}) as Dictionary
	var opening_normal := Release.opening_normal(pose_snapshot)
	if not opening_normal.is_finite() or opening_normal.length_squared() < 0.99:
		return {"attempted": false}
	opening_normal = opening_normal.normalized()
	var opening_down_dot := opening_normal.dot(Vector3.DOWN)
	var dump_threshold := _effective_dump_threshold
	if not _dump_gate_active:
		return {"attempted": false}
	var current := pose_snapshot.get("current", {}) as Dictionary
	var opening := current.get("opening", Transform3D.IDENTITY) as Transform3D
	var release_world := opening.origin
	var release_direction := (opening_normal * 0.65 + Vector3.DOWN * 0.85).normalized()
	var editable := layout.editable_world_bounds(_work_zone.voxel_scale_m)
	var contract_capacity := float(contract.get("heaped_capacity_m3", 0.0))
	var exposure := clampf((opening_down_dot - dump_threshold) / maxf(0.01, 1.0 - dump_threshold), 0.0, 1.0)
	var release_volume := contract_capacity * lerpf(0.35, 1.4, exposure) * clampf(delta_s, 0.0, 0.1)
	var requested_mass_q := mini(material_field.bucket_mass_q, material_field.mass_q_for_volume(release_volume))
	# The receiving terrain must be inside the work zone; the bucket may be
	# higher than its upper Y bound. This used to strand soil until boom-lowering.
	if release_world.x < editable.position.x or release_world.x >= editable.end.x \
			or release_world.z < editable.position.z or release_world.z >= editable.end.z \
			or release_world.y < editable.position.y:
		return {"export": requested_mass_q > 0, "mass_q": requested_mass_q, "attempted": false}
	if material_field.bucket_mass_q < _minimum_dump_mass_q():
		return {"attempted": false}
	var support_started_usec := _diagnostic_clock_usec()
	var support := _find_sdf_support_world(release_world)
	var support_query_usec := _diagnostic_clock_usec() - support_started_usec
	if not bool(support.get("valid", false)):
		return {"attempted": true, "accepted": false, "reason": "dump_support_unavailable", "release_world": release_world}
	var support_world := support.get("position", Vector3.ZERO) as Vector3
	if not layout.is_world_position_editable(support_world, _work_zone.voxel_scale_m):
		return {"attempted": true, "accepted": false, "reason": "dump_out_of_zone", "release_world": release_world}
	if requested_mass_q <= 0:
		return {"attempted": true, "accepted": false, "reason": "dump_sub_quantum", "release_world": release_world}
	var shape_data := _deposit_shape_for_mass(requested_mass_q, support_world)
	var shape := shape_data.get("shape", {}) as Dictionary
	var area := shape_data.get("area_voxels", AABB()) as AABB
	var deposit_world := shape_data.get("deposit_world", support_world) as Vector3
	if shape.is_empty() or area.size == Vector3.ZERO:
		return {"attempted": true, "accepted": false, "reason": "dump_sub_quantum", "release_world": release_world}
	if not _area_is_editable_world_voxel(area):
		return {"attempted": true, "accepted": false, "reason": "dump_protected_boundary", "release_world": release_world}
	var sequence := int(identity.get("motion_sequence", _next_sequence))
	var proposal := SoilOperationProposal.create({
		"generation": generation,
		"fixed_tick_begin": int(identity.get("physics_tick", -1)),
		"fixed_tick_end": int(identity.get("physics_tick", -1)),
		"sequence": sequence,
		"model_id": model_id,
		"authority_epoch": String(identity.get("authority_epoch", "")),
		"tool_hash": tool_hash,
		"operation": "deposit",
		"area_voxels": area,
		"shapes": [shape],
		"requested_mass_q": requested_mass_q,
		"release_world": release_world,
		"deposit_world": deposit_world,
		"release_fill_ratio": clampf(material_field.visual_fill_ratio(), 0.0, 1.0),
		"release_transform_world": opening,
		"release_normal_world": opening_normal,
		"release_direction_world": release_direction,
		"admission_tick": int(identity.get("physics_tick", -1)),
		"support_query_usec": support_query_usec,
		"quality_flags": ["opening_validated", "sdf_support", "stable_terrain", "native_repose_profile"],
	})
	return {"attempted": true, "accepted": proposal.is_valid(), "reason": "accepted", "proposal": proposal, "release_world": release_world}


func _publish_accepted_dump_event(transaction: VoxelCutTransaction) -> void:
	_release_published_since_step = true
	_accepted_dump_event_id = transaction.transaction_id
	_dump_release_world = transaction.release_world
	_dump_released_fill_ratio = transaction.release_fill_ratio
	_accepted_dump_event = {
		"schema_version": "voxel-soil-release-event-v1",
		"event_id": transaction.transaction_id,
		"transaction_id": transaction.transaction_id,
		"generation": transaction.generation,
		"revision": transaction.revision,
		"admission_tick": transaction.admission_tick,
		"accepted_volume_m3": transaction.accepted_volume_m3,
		"accepted_mass_q": transaction.accepted_mass_q,
		"release_transform_world": transaction.release_transform_world,
		"release_world": transaction.release_world,
		"landing_world": transaction.deposit_world,
		"release_duration_s": DUMP_BATCH_PERIOD_S,
		"release_committed": true,
		"terrain_stable": true,
		"published_usec": Time.get_ticks_usec(),
		"opening_normal_world": transaction.release_normal_world,
		"direction_world": transaction.release_direction_world,
		"fill_ratio": transaction.release_fill_ratio,
	}


func _find_sdf_support_world(world_position: Vector3) -> Dictionary:
	var voxel_xz := layout.world_to_voxel(world_position, _work_zone.voxel_scale_m)
	var bounds := layout.voxel_bounds(_work_zone.voxel_scale_m)
	var x := roundi(voxel_xz.x)
	var z := roundi(voxel_xz.z)
	var top := mini(floori(voxel_xz.y), floori(bounds.end.y) - WorkZoneConfig.PROTECTED_SHELL_VOXELS - 1)
	var bottom := ceili(bounds.position.y) + WorkZoneConfig.PROTECTED_SHELL_VOXELS
	var prior_sdf := 1.0
	for y in range(top, bottom - 1, -1):
		var sdf := _tool.get_voxel_f(Vector3i(x, y, z))
		if y == top and sdf <= 0.0:
			return {"valid": false}
		if sdf <= 0.0 and prior_sdf > 0.0:
			var gradient := maxf(0.0001, prior_sdf - sdf)
			var surface_y := float(y) - sdf / gradient
			return {"valid": true, "gradient": gradient,
				"position": layout.voxel_to_world(Vector3(x, surface_y, z), _work_zone.voxel_scale_m)}
		prior_sdf = sdf
	return {"valid": false}


func _commit_soil_proposal(proposal: VoxelSoilOperationProposal) -> VoxelCutTransaction:
	var started := _diagnostic_clock_usec()
	var transaction := CutTransaction.new()
	transaction.generation = proposal.generation
	transaction.sequence = proposal.sequence
	transaction.fixed_tick_begin = proposal.fixed_tick_begin
	transaction.fixed_tick_end = proposal.fixed_tick_end
	transaction.model_id = proposal.model_id
	transaction.operation = proposal.operation
	transaction.area_voxels = proposal.area_voxels
	transaction.input_hash = proposal.input_hash
	transaction.transaction_id = _transaction_id(proposal.operation, proposal.sequence, proposal.input_hash)
	transaction.release_world = proposal.release_world
	transaction.deposit_world = proposal.deposit_world
	transaction.release_fill_ratio = proposal.release_fill_ratio
	transaction.release_transform_world = proposal.release_transform_world
	transaction.release_normal_world = proposal.release_normal_world
	transaction.release_direction_world = proposal.release_direction_world
	transaction.admission_tick = proposal.admission_tick
	transaction.support_query_usec = proposal.support_query_usec
	transaction.batch_wait_usec = proposal.batch_wait_usec
	if proposal.generation != generation or proposal.model_id != model_id or proposal.tool_hash != tool_hash:
		return _reject_transaction(transaction, "stale_or_wrong_tool", started)
	if proposal.operation != "deposit" or not proposal.is_valid():
		return _reject_transaction(transaction, "unsupported_or_invalid_operation", started)
	if proposal.operation == "deposit" and not _dump_gate_active:
		return _reject_transaction(transaction, "dump_gate_closed_before_commit", started)
	if proposal.operation == "deposit" and material_field.bucket_mass_q <= 0:
		return _reject_transaction(transaction, "bucket_empty", started)
	if proposal.operation == "deposit" and not proposal.quality_flags.has("exact_sdf_diagnostic"):
		return _commit_surface_deposit_proposal(proposal, transaction, started)
	var window := _integer_window(proposal.area_voxels)
	var origin := window.get("origin", Vector3i.ZERO) as Vector3i
	var size := window.get("size", Vector3i.ZERO) as Vector3i
	var sample_count := size.x * size.y * size.z
	if sample_count <= 0 or sample_count > MAX_STAGED_SAMPLES:
		return _reject_transaction(transaction, "staged_window_budget", started)
	var edit_area := AABB(Vector3(origin), Vector3(size))
	if not _tool.is_area_editable(edit_area):
		return _reject_transaction(transaction, "voxel_area_not_editable", started)
	var buffer := VoxelBuffer.new()
	buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	buffer.create(size.x, size.y, size.z)
	_tool.copy(origin, buffer, SDF_CHANNEL_MASK, false)
	var original := _buffer_values(buffer, size)
	transaction.pre_sdf_digest = _digest_values(original) if diagnostics_enabled else ""
	var final_values := original.duplicate()
	var material_stage: Dictionary = {}
	var affected_cells: Array[Dictionary] = []
	if proposal.operation == "deposit":
		var full_values := original.duplicate()
		if _apply_soil_shapes(full_values, size, origin, proposal.shapes) <= 0:
			return _reject_transaction(transaction, "no_sdf_change", started)
		var full_cells := _cell_additions(original, full_values, size, origin)
		var full_mass_q := _sum_added_mass_q(full_cells)
		var target_q := mini(proposal.requested_mass_q, material_field.bucket_mass_q)
		transaction.requested_mass_q = target_q
		transaction.requested_volume_m3 = material_field.volume_for_mass_q(target_q)
		if full_mass_q > target_q:
			final_values = _fit_values_to_added_mass(original, full_values, size, origin, target_q)
		else:
			final_values = full_values
		affected_cells = _cell_additions(original, final_values, size, origin)
		var represented_q := _sum_added_mass_q(affected_cells)
		var accepted_target_q := mini(target_q, represented_q)
		if accepted_target_q <= 0:
			return _reject_transaction(transaction, "sub_quantum_change", started)
		_assign_added_cell_mass(affected_cells, accepted_target_q)
		material_stage = material_field.stage_deposit(affected_cells, accepted_target_q)
		transaction.represented_mass_q = represented_q
		transaction.mass_discretization_error_q = represented_q - accepted_target_q
		transaction.mass_discretization_tolerance_q = material_field.mass_q_for_volume(pow(_work_zone.voxel_scale_m, 3.0))
	else:
		return _reject_transaction(transaction, "unsupported_operation", started)
	if not bool(material_stage.get("valid", false)):
		return _reject_transaction(transaction, String(material_stage.get("reason", "material_stage_failed")), started)
	if absi(transaction.mass_discretization_error_q) > transaction.mass_discretization_tolerance_q:
		return _reject_transaction(transaction, "mass_geometry_discretization", started)
	transaction.accepted_mass_q = int(material_stage.get("accepted_mass_q", 0))
	if transaction.accepted_mass_q <= 0:
		return _reject_transaction(transaction, "no_accounted_material", started)
	var can_commit := material_field.can_commit_deposit(material_stage)
	if not can_commit:
		return _reject_transaction(transaction, "material_commit_invariant", started)
	transaction.accepted_volume_m3 = material_field.volume_for_mass_q(transaction.accepted_mass_q)
	transaction.affected_cells = affected_cells.size()
	transaction.affected_samples = _changed_sample_count(original, final_values)
	_write_values(buffer, size, final_values)
	transaction.post_sdf_digest = _digest_values(final_values) if diagnostics_enabled else ""
	if original == final_values:
		return _reject_transaction(transaction, "unchanged_sdf_digest", started)
	var pre_hit_y := _ray_surface_y(proposal.deposit_world)
	_tool.paste(origin, buffer, SDF_CHANNEL_MASK)
	material_field.commit_deposit(material_stage)
	data_revision += 1
	transaction.revision = data_revision
	transaction.commit_usec = _diagnostic_clock_usec() - started
	_committed_count += 1
	_operation_counts[proposal.operation] = int(_operation_counts.get(proposal.operation, 0)) + 1
	_affected_samples_total += transaction.affected_samples
	_affected_cells_total += transaction.affected_cells
	_commit_usec_total += transaction.commit_usec
	_commit_usec_max = maxi(_commit_usec_max, transaction.commit_usec)
	# Deposits are finalized as stable repose geometry; never seed a settle frontier.
	if proposal.operation == "deposit":
		_publish_accepted_dump_event(transaction)
	var readiness_started := _diagnostic_clock_usec()
	var expected_support := _find_sdf_support_world(proposal.deposit_world)
	_issue_readiness_work(
		edit_area,
		data_revision,
		StringName("voxel_%s" % proposal.operation),
		proposal.deposit_world,
		pre_hit_y,
		"expected",
		(expected_support.get("position", Vector3(0.0, INF, 0.0)) as Vector3).y if bool(expected_support.get("valid", false)) else INF,
	)
	transaction.readiness_issue_usec = _diagnostic_clock_usec() - readiness_started
	var commit_before_readiness := transaction.commit_usec
	transaction.commit_usec = _diagnostic_clock_usec() - started
	_commit_usec_total += transaction.commit_usec - commit_before_readiness
	_commit_usec_max = maxi(_commit_usec_max, transaction.commit_usec)
	return transaction


func _sample_deposit_surface_domain(center: Vector2i, radius: int, previous: Dictionary) -> Dictionary:
	var scale_m := _work_zone.voxel_scale_m
	var bounds := layout.voxel_bounds(scale_m)
	var top := floori(bounds.end.y) - WorkZoneConfig.PROTECTED_SHELL_VOXELS - 1
	var bottom := ceili(bounds.position.y) + WorkZoneConfig.PROTECTED_SHELL_VOXELS
	var side := radius * 2 + 1
	var origin := Vector3i(center.x - radius, bottom, center.y - radius)
	var sy := top - bottom + 1
	var buffer := VoxelBuffer.new()
	buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	buffer.create(side, sy, side)
	# One native read per domain. Scanning scalar terrain queries would lock/
	# look up a block for every air voxel above every receiving column.
	_tool.copy(origin, buffer, SDF_CHANNEL_MASK, false)
	# Signed 16-bit SDF has no positive value below this threshold. Classify
	# once natively, then find each column's last solid sample without a
	# GDScript loop over its air height. The two interpolated SDF reads stay exact.
	var mask := VoxelBuffer.new()
	mask.set_channel_depth(VoxelBuffer.CHANNEL_TYPE, VoxelBuffer.DEPTH_8_BIT)
	mask.create(side, sy, side)
	mask.op_select_less_src_f_dst_i_values(buffer, VoxelBuffer.CHANNEL_SDF, 0.000001, 1, 0, VoxelBuffer.CHANNEL_TYPE)
	var solid := mask.get_channel_as_byte_array(VoxelBuffer.CHANNEL_TYPE)
	var heights := PackedFloat64Array()
	var gradients := PackedFloat32Array()
	heights.resize(side * side)
	gradients.resize(side * side)
	var previous_side := int(previous.get("side", 0))
	# The centered domain grows in whole-cell pairs.
	@warning_ignore("integer_division")
	var inset := (side - previous_side) / 2
	var previous_heights := previous.get("heights", PackedFloat64Array()) as PackedFloat64Array
	var previous_gradients := previous.get("gradients", PackedFloat32Array()) as PackedFloat32Array
	var editable := layout.editable_world_bounds(scale_m)
	for z in side:
		for x in side:
			var i := z * side + x
			if previous_side > 0 and x >= inset and z >= inset and x < inset + previous_side and z < inset + previous_side:
				var old_i := (z - inset) * previous_side + x - inset
				heights[i] = previous_heights[old_i]
				gradients[i] = previous_gradients[old_i]
				continue
			var world := layout.voxel_to_world(Vector3(origin.x + x, top, origin.z + z), scale_m)
			if not editable.has_point(world):
				heights[i] = INF
				continue
			var column_offset := (z * side + x) * sy
			var hit_y := solid.slice(column_offset, column_offset + sy).rfind(1)
			if hit_y < 0 or hit_y == sy - 1:
				return {"valid": false, "reason": "dump_surface_support_unavailable"}
			var sdf := buffer.get_voxel_f(x, hit_y, z, VoxelBuffer.CHANNEL_SDF)
			var prior := buffer.get_voxel_f(x, hit_y + 1, z, VoxelBuffer.CHANNEL_SDF)
			var gradient := maxf(0.0001, prior - sdf)
			heights[i] = float(bottom + hit_y) - sdf / gradient
			gradients[i] = gradient
	return {"valid": true, "origin": Vector3i(origin.x, 0, origin.z), "side": side,
		"heights": heights, "gradients": gradients}


func _plan_surface_deposit(release_world: Vector3, volume_voxels: float) -> Dictionary:
	var scale_m := _work_zone.voxel_scale_m
	var landing := layout.world_to_voxel(release_world, scale_m)
	var center := Vector2i(roundi(landing.x), roundi(landing.z))
	var radius := DepositSurface.INITIAL_RADIUS
	# Reuse samples only within this transaction. Later cuts/deposits must be
	# reflected by fresh SDF reads; this is not another persistent heightfield.
	var sampled := {}
	while radius <= DepositSurface.MAX_RADIUS:
		sampled = _sample_deposit_surface_domain(center, radius, sampled)
		if not bool(sampled.get("valid", false)):
			return sampled
		var origin := sampled["origin"] as Vector3i
		var planned := DepositSurface.plan(sampled["heights"], int(sampled["side"]),
			Vector2(landing.x - origin.x, landing.z - origin.z), volume_voxels,
			tan(deg_to_rad(REPOSE_ANGLE_DEG)))
		if planned.is_empty():
			return {"valid": false, "reason": "dump_surface_support_unavailable"}
		if not bool(planned["boundary_active"]):
			planned.merge(sampled)
			return planned
		radius *= 2
	# This is a computational bound, not a claim that the receiving soil is full.
	return {"valid": false, "reason": "dump_surface_domain_budget"}


func _commit_surface_deposit_proposal(
	proposal: VoxelSoilOperationProposal,
	transaction: VoxelCutTransaction,
	started_usec: int
) -> VoxelCutTransaction:
	var scale_m := _work_zone.voxel_scale_m
	var voxel_volume := pow(scale_m, 3.0)
	var target_mass := mini(proposal.requested_mass_q, material_field.bucket_mass_q)
	var planned := _plan_surface_deposit(proposal.release_world,
		material_field.volume_for_mass_q(target_mass) / voxel_volume)
	if not bool(planned.get("valid", false)):
		return _reject_transaction(transaction, String(planned.get("reason", "dump_surface_support_unavailable")), started_usec)
	var additions := planned["additions"] as PackedFloat64Array
	var heights := planned["heights"] as PackedFloat64Array
	var gradients := planned["gradients"] as PackedFloat32Array
	var side := int(planned["side"])
	var patch_origin := planned["origin"] as Vector3i
	var columns: Array[Dictionary] = []
	var area := AABB()
	var represented_volume := 0.0
	var highest_addition := 0.0
	var probe_world := proposal.release_world
	for z in range(1, side - 1):
		for x in range(1, side - 1):
			var i := z * side + x
			var added := additions[i]
			if added <= 0.000001:
				continue
			var coordinate := Vector3i(patch_origin.x + x, 0, patch_origin.z + z)
			# The solver and writer share the exact same sampled support. Never
			# interpolate a low column's thickness onto a higher neighbouring rim.
			var base := heights[i]
			var top := base + added
			var column_area := AABB(Vector3(coordinate.x - 1, floorf(base) - 2, coordinate.z - 1),
				Vector3(3, ceilf(top) - floorf(base) + 5, 3))
			area = column_area if columns.is_empty() else area.merge(column_area)
			columns.append({"coordinate": coordinate, "base": base, "top": top,
				"gradient": gradients[i]})
			represented_volume += added * voxel_volume
			if added > highest_addition:
				highest_addition = added
				probe_world = layout.voxel_to_world(Vector3(coordinate.x, top + 2.0, coordinate.z), scale_m)
	if columns.is_empty():
		return _reject_transaction(transaction, "dump_sub_quantum", started_usec)
	var window := _integer_window_without_halo(area)
	var origin := window["origin"] as Vector3i
	var size := window["size"] as Vector3i
	var world_area := AABB(layout.voxel_to_world(Vector3(origin), scale_m), Vector3(size) * scale_m)
	if size.x * size.y * size.z > MAX_DEPOSIT_SURFACE_SAMPLES:
		return _reject_transaction(transaction, "dump_surface_sample_budget", started_usec)
	if not layout.editable_world_bounds(scale_m).encloses(world_area) or not _tool.is_area_editable(area):
		return _reject_transaction(transaction, "dump_surface_out_of_zone", started_usec)
	var accepted_mass := mini(target_mass, material_field.mass_q_for_volume(represented_volume))
	if accepted_mass <= 0:
		return _reject_transaction(transaction, "sub_quantum_change", started_usec)
	var volume_scale := minf(1.0, material_field.volume_for_mass_q(accepted_mass) / represented_volume)
	var buffer := VoxelBuffer.new()
	buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	buffer.create(size.x, size.y, size.z)
	_tool.copy(origin, buffer, SDF_CHANNEL_MASK, false)
	var changes: Array[Dictionary] = []
	var changed_samples := 0
	for column in columns:
		var coordinate := column["coordinate"] as Vector3i
		var base := float(column["base"])
		var top := base + (float(column["top"]) - base) * volume_scale
		var gradient := float(column["gradient"])
		for y in range(floori(base) - 1, ceili(top) + 2):
			var local := Vector3i(coordinate.x, y, coordinate.z) - origin
			var before := buffer.get_voxel_f(local.x, local.y, local.z, VoxelBuffer.CHANNEL_SDF)
			# A supported slab, not an infinite column: old cavities below the
			# sampled surface are never filled as a side effect of a deposit.
			var slab := maxf((float(y) - top) * gradient, (base - 1.0 - y) * gradient)
			var after := minf(before, clampf(slab, -1.0, 1.0))
			if after < before - 0.000001:
				buffer.set_voxel_f(after, local.x, local.y, local.z, VoxelBuffer.CHANNEL_SDF)
				changed_samples += 1
		for y in range(floori(base), ceili(top)):
			var added_volume := maxf(0.0, minf(top, y + 1.0) - maxf(base, y)) * voxel_volume
			if added_volume <= 0.0:
				continue
			changes.append({"coordinate": Vector3i(coordinate.x, y, coordinate.z),
				"pre_fraction": clampf(base - y, 0.0, 1.0),
				"post_fraction": clampf(top - y, 0.0, 1.0),
				"cell_volume_m3": voxel_volume, "added_volume_m3": added_volume})
	if changed_samples == 0 or changes.is_empty():
		return _reject_transaction(transaction, "no_sdf_change", started_usec)
	_assign_added_cell_mass(changes, accepted_mass)
	var staged := material_field.stage_deposit(changes, accepted_mass)
	if not material_field.can_commit_deposit(staged):
		return _reject_transaction(transaction, "material_commit_invariant", started_usec)
	transaction.coverage_usec = _diagnostic_clock_usec() - started_usec
	transaction.area_voxels = area
	transaction.deposit_world = probe_world - Vector3.UP * scale_m * 2.0
	transaction.accounting_mode = "surface_patch_deposit_approximate"
	transaction.requested_mass_q = proposal.requested_mass_q
	transaction.accepted_mass_q = accepted_mass
	transaction.represented_mass_q = accepted_mass
	transaction.requested_volume_m3 = material_field.volume_for_mass_q(proposal.requested_mass_q)
	transaction.accepted_volume_m3 = material_field.volume_for_mass_q(accepted_mass)
	transaction.capacity_clipped = accepted_mass < proposal.requested_mass_q
	transaction.affected_samples = changed_samples
	transaction.affected_cells = changes.size()
	var pre_hit_y := _ray_surface_y(probe_world)
	var edit_started := _diagnostic_clock_usec()
	_tool.paste(origin, buffer, SDF_CHANNEL_MASK)
	transaction.native_edit_usec = _diagnostic_clock_usec() - edit_started
	material_field.commit_deposit(staged)
	data_revision += 1
	transaction.revision = data_revision
	_committed_count += 1
	_operation_counts["deposit"] = int(_operation_counts.get("deposit", 0)) + 1
	_affected_samples_total += changed_samples
	_affected_cells_total += changes.size()
	if transaction.capacity_clipped:
		_capacity_clipped_count += 1
	_publish_accepted_dump_event(transaction)
	var visible_landing := _find_sdf_support_world(proposal.release_world)
	if bool(visible_landing.get("valid", false)):
		_accepted_dump_event["landing_world"] = visible_landing["position"]
	var readiness_started := _diagnostic_clock_usec()
	_issue_readiness_work(area, data_revision, &"voxel_deposit_surface", probe_world,
		pre_hit_y, "expected", transaction.deposit_world.y)
	transaction.readiness_issue_usec = _diagnostic_clock_usec() - readiness_started
	transaction.commit_usec = _diagnostic_clock_usec() - started_usec
	_commit_usec_total += transaction.commit_usec
	_commit_usec_max = maxi(_commit_usec_max, transaction.commit_usec)
	return transaction


func _commit_native_deposit_proposal(
	proposal: VoxelSoilOperationProposal,
	transaction: VoxelCutTransaction,
	started_usec: int
) -> VoxelCutTransaction:
	var paths := _native_deposit_paths(proposal.shapes)
	if paths.is_empty() or paths.size() > MAX_NATIVE_DEPOSIT_PATHS:
		return _reject_transaction(transaction, "native_deposit_path_budget", started_usec)
	var window := _integer_window_without_halo(proposal.area_voxels)
	var origin := window.get("origin", Vector3i.ZERO) as Vector3i
	var size := window.get("size", Vector3i.ZERO) as Vector3i
	if size.x <= 0 or size.y <= 0 or size.z <= 0:
		return _reject_transaction(transaction, "native_edit_area_empty", started_usec)
	var edit_area := AABB(Vector3(origin), Vector3(size))
	if not _tool.is_area_editable(edit_area):
		return _reject_transaction(transaction, "voxel_area_not_editable", started_usec)
	var phase_started_usec := _diagnostic_clock_usec()
	var deposit_coordinates := _native_deposit_coordinates(paths, origin, size)
	transaction.coverage_usec = _diagnostic_clock_usec() - phase_started_usec
	transaction.coverage_candidate_count = deposit_coordinates.size()
	if deposit_coordinates.is_empty():
		return _reject_transaction(transaction, "no_deposit_capacity", started_usec)
	var voxel_volume_m3 := pow(_work_zone.voxel_scale_m, 3.0)
	var cell_capacity_q := maxi(1, material_field.mass_q_for_volume(voxel_volume_m3))
	var accepted_target_q := mini(
		mini(proposal.requested_mass_q, material_field.bucket_mass_q),
		deposit_coordinates.size() * cell_capacity_q,
	)
	if accepted_target_q <= 0:
		return _reject_transaction(transaction, "bucket_empty", started_usec)
	var deposit_changes: Array[Dictionary] = []
	var remaining_q := accepted_target_q
	for coordinate in deposit_coordinates:
		if remaining_q <= 0:
			break
		var cell_mass_q := mini(cell_capacity_q, remaining_q)
		deposit_changes.append({
			"coordinate": coordinate,
			"pre_fraction": 0.0,
			"post_fraction": float(cell_mass_q) / float(cell_capacity_q),
			"cell_volume_m3": voxel_volume_m3,
			"added_volume_m3": material_field.volume_for_mass_q(cell_mass_q),
			"added_mass_q": cell_mass_q,
		})
		remaining_q -= cell_mass_q
	phase_started_usec = _diagnostic_clock_usec()
	var material_stage := material_field.stage_deposit(deposit_changes, accepted_target_q)
	if not bool(material_stage.get("valid", false)):
		return _reject_transaction(transaction, String(material_stage.get("reason", "material_stage_failed")), started_usec)
	if not material_field.can_commit_deposit(material_stage):
		return _reject_transaction(transaction, "material_commit_invariant", started_usec)
	transaction.material_usec += _diagnostic_clock_usec() - phase_started_usec
	transaction.accounting_mode = "native_sparse_deposit_approximate"
	transaction.requested_mass_q = proposal.requested_mass_q
	transaction.accepted_mass_q = int(material_stage.get("accepted_mass_q", 0))
	transaction.represented_mass_q = transaction.accepted_mass_q
	transaction.capacity_clipped = transaction.accepted_mass_q < proposal.requested_mass_q
	transaction.mass_discretization_error_q = 0
	transaction.mass_discretization_tolerance_q = cell_capacity_q
	transaction.requested_volume_m3 = material_field.volume_for_mass_q(proposal.requested_mass_q)
	transaction.accepted_volume_m3 = material_field.volume_for_mass_q(transaction.accepted_mass_q)
	transaction.coverage_new_count = (material_stage.get("mutations", []) as Array).size()
	transaction.affected_cells = transaction.coverage_new_count
	transaction.affected_samples = deposit_coordinates.size()
	transaction.native_path_count = paths.size()
	phase_started_usec = _diagnostic_clock_usec()
	transaction.pre_sdf_digest = _native_sample_digest(deposit_coordinates) if diagnostics_enabled else ""
	transaction.digest_usec += _diagnostic_clock_usec() - phase_started_usec
	var pre_hit_y := _ray_surface_y(proposal.deposit_world)
	_tool.channel = VoxelBuffer.CHANNEL_SDF
	_tool.mode = VoxelTool.MODE_ADD
	phase_started_usec = _diagnostic_clock_usec()
	for path in paths:
		var points := path.get("points_voxels", PackedVector3Array()) as PackedVector3Array
		var radii := path.get("radii_voxels", PackedFloat32Array()) as PackedFloat32Array
		_tool.do_path(points, radii)
	transaction.native_edit_usec = _diagnostic_clock_usec() - phase_started_usec
	phase_started_usec = _diagnostic_clock_usec()
	transaction.post_sdf_digest = _native_sample_digest(deposit_coordinates) if diagnostics_enabled else ""
	transaction.digest_usec += _diagnostic_clock_usec() - phase_started_usec
	# Admission and the complete material mutation are frozen before native edit.
	# VoxelTool has no reject/rollback result, so publication has no conditional
	# branch after this point.
	phase_started_usec = _diagnostic_clock_usec()
	material_field.commit_deposit(material_stage)
	transaction.material_usec += _diagnostic_clock_usec() - phase_started_usec
	data_revision += 1
	transaction.revision = data_revision
	if transaction.capacity_clipped:
		_capacity_clipped_count += 1
	_committed_count += 1
	_native_committed_count += 1
	_native_deposit_committed_count += 1
	_native_path_total += transaction.native_path_count
	_operation_counts["deposit"] = int(_operation_counts.get("deposit", 0)) + 1
	_affected_samples_total += transaction.affected_samples
	_affected_cells_total += transaction.affected_cells
	_publish_accepted_dump_event(transaction)
	phase_started_usec = _diagnostic_clock_usec()
	_issue_readiness_work(
		edit_area,
		data_revision,
		&"voxel_deposit_native",
		proposal.deposit_world,
		pre_hit_y,
		"raise",
	)
	transaction.readiness_issue_usec = _diagnostic_clock_usec() - phase_started_usec
	transaction.commit_usec = _diagnostic_clock_usec() - started_usec
	_commit_usec_total += transaction.commit_usec
	_commit_usec_max = maxi(_commit_usec_max, transaction.commit_usec)
	return transaction


func _native_deposit_paths(shapes: Array[Dictionary]) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for shape in shapes:
		if String(shape.get("mode", "")) != "add" or result.size() >= MAX_NATIVE_DEPOSIT_PATHS:
			continue
		var a := shape.get("a_voxels", Vector3.ZERO) as Vector3
		var b := shape.get("b_voxels", a) as Vector3
		var base_radius := float(shape.get("radius_voxels", 0.0))
		if not a.is_finite() or not b.is_finite() or base_radius <= 0.0:
			continue
		if a.is_equal_approx(b):
			b = a + Vector3.UP * maxf(base_radius, DEPOSIT_MIN_RADIUS_VOXELS)
		var points := PackedVector3Array([a, b])
		var radii := PackedFloat32Array([
			base_radius,
			maxf(0.55, base_radius * 0.28),
		])
		result.append({
			"path_id": "native_deposit_%d" % result.size(),
			"role": "repose_mound",
			"points_voxels": points,
			"radii_voxels": radii,
		})
	return result


func _native_deposit_coordinates(
	paths: Array[Dictionary],
	origin: Vector3i,
	size: Vector3i
) -> Array[Vector3i]:
	var result: Array[Vector3i] = []
	var probes := 0
	for z in size.z:
		for y in size.y:
			for x in size.x:
				if probes >= MAX_NATIVE_DEPOSIT_PROBES:
					return result
				probes += 1
				var coordinate := origin + Vector3i(x, y, z)
				var point := Vector3(coordinate) + Vector3.ONE * 0.5
				if not _point_inside_native_deposit_paths(point, paths):
					continue
				if _tool.get_voxel_f(coordinate) <= 0.0:
					continue
				result.append(coordinate)
	return result


func _point_inside_native_deposit_paths(point: Vector3, paths: Array[Dictionary]) -> bool:
	for path in paths:
		var points := path.get("points_voxels", PackedVector3Array()) as PackedVector3Array
		var radii := path.get("radii_voxels", PackedFloat32Array()) as PackedFloat32Array
		for segment_index in range(points.size() - 1):
			var a := points[segment_index]
			var b := points[segment_index + 1]
			var segment := b - a
			var length_squared := segment.length_squared()
			var alpha := clampf((point - a).dot(segment) / length_squared, 0.0, 1.0) \
				if length_squared > 0.000001 else 0.0
			var radius := lerpf(radii[segment_index], radii[segment_index + 1], alpha)
			if point.distance_to(a.lerp(b, alpha)) <= radius + 0.5:
				return true
	return false


func _issue_readiness_work(
	edit_area: AABB,
	target_revision: int,
	purpose: StringName,
	probe_world: Vector3,
	pre_hit_y: float,
	query_mode: String,
	expected_hit_y: float = INF
) -> void:
	var merged_area := edit_area
	var merged_existing := true
	while merged_existing:
		merged_existing = false
		for index in range(_readiness_work.size() - 1, -1, -1):
			var existing := _readiness_work[index]
			var existing_area := existing.get("edit_area", AABB()) as AABB
			if existing_area.size == Vector3.ZERO \
					or not _readiness_work_is_compatible(existing, purpose, query_mode, probe_world) \
					or not _areas_share_mesh_block(existing_area, merged_area):
				continue
			merged_area = merged_area.merge(existing_area)
			_readiness_work.remove_at(index)
			_readiness_coalesced_count += 1
			merged_existing = true
	var ticket := _work_zone.issue_edit_ticket(merged_area, purpose)
	_readiness_work.append({
		"kind": String(purpose),
		"edit_area": merged_area,
		"revision": target_revision,
		"ticket": ticket,
		"probe_world": probe_world,
		"pre_hit_y": pre_hit_y,
		"query_mode": query_mode,
		"expected_hit_y": expected_hit_y,
		"meshed_frame": -1,
		"issued_frame": Engine.get_physics_frames(),
	})


func _areas_share_mesh_block(first: AABB, second: AABB) -> bool:
	var first_keys := WorkZoneConfig.mesh_block_keys_for_area(first)
	var second_lookup: Dictionary = {}
	for block_key in WorkZoneConfig.mesh_block_keys_for_area(second):
		second_lookup[block_key] = true
	for block_key in first_keys:
		if second_lookup.has(block_key):
			return true
	return false


func _readiness_work_is_compatible(
	existing: Dictionary,
	purpose: StringName,
	query_mode: String,
	probe_world: Vector3
) -> bool:
	if String(existing.get("kind", "")) != String(purpose) \
			or String(existing.get("query_mode", "")) != query_mode:
		return false
	var existing_probe := existing.get("probe_world", Vector3(INF, INF, INF)) as Vector3
	if not existing_probe.is_finite() or not probe_world.is_finite() or _work_zone == null:
		return false
	return WorkZoneConfig.mesh_block_key(layout.world_to_voxel(existing_probe, _work_zone.voxel_scale_m)) \
		== WorkZoneConfig.mesh_block_key(layout.world_to_voxel(probe_world, _work_zone.voxel_scale_m))


func _apply_soil_shapes(values: PackedFloat32Array, size: Vector3i, origin: Vector3i, shapes: Array[Dictionary]) -> int:
	var changed := 0
	var flags := PackedByteArray()
	flags.resize(values.size())
	for shape in shapes:
		var mode := String(shape.get("mode", ""))
		var radius := float(shape.get("radius_voxels", 0.0))
		var influence := radius + 1.0
		var a := shape.get("a_voxels", Vector3.ZERO) as Vector3
		var b := shape.get("b_voxels", a) as Vector3
		var local_min := Vector3i(floor(a.min(b).x - influence), floor(a.min(b).y - influence), floor(a.min(b).z - influence)) - origin
		var local_max := Vector3i(ceil(a.max(b).x + influence), ceil(a.max(b).y + influence), ceil(a.max(b).z + influence)) - origin
		local_min = local_min.max(Vector3i.ZERO)
		local_max = local_max.min(size - Vector3i.ONE)
		for z in range(local_min.z, local_max.z + 1):
			for y in range(local_min.y, local_max.y + 1):
				for x in range(local_min.x, local_max.x + 1):
					var position := Vector3(origin + Vector3i(x, y, z))
					var distance := _distance_to_segment(position, a, b)
					if distance > influence:
						continue
					var index := _index(x, y, z, size)
					var shape_sdf := distance - radius
					var next := minf(values[index], shape_sdf) if mode == "add" else maxf(values[index], -shape_sdf)
					next = clampf(next, -1.0, 1.0)
					if absf(next - values[index]) <= 0.000001:
						continue
					values[index] = next
					if flags[index] == 0:
						flags[index] = 1
						changed += 1
	return changed


func _cell_additions(before: PackedFloat32Array, after: PackedFloat32Array, size: Vector3i, origin: Vector3i) -> Array[Dictionary]:
	var changes: Array[Dictionary] = []
	var cell_volume := pow(_work_zone.voxel_scale_m, 3.0)
	for z in range(size.z - 1):
		for y in range(size.y - 1):
			for x in range(size.x - 1):
				var pre := _cell_solid_fraction(before, size, x, y, z)
				var post := _cell_solid_fraction(after, size, x, y, z)
				if post - pre <= 0.000001:
					continue
				changes.append({
					"coordinate": origin + Vector3i(x, y, z),
					"pre_fraction": pre,
					"post_fraction": post,
					"cell_volume_m3": cell_volume,
					"added_volume_m3": (post - pre) * cell_volume,
					"added_mass_q": 0,
				})
	return changes


func _fit_values_to_added_mass(before: PackedFloat32Array, full: PackedFloat32Array, size: Vector3i, origin: Vector3i, target_mass_q: int) -> PackedFloat32Array:
	var low := 0.0
	var high := 1.0
	for _iteration in CAPACITY_SEARCH_STEPS:
		var alpha := (low + high) * 0.5
		var candidate := _blend_values(before, full, alpha)
		var mass_q := _sum_added_mass_q(_cell_additions(before, candidate, size, origin))
		if mass_q <= target_mass_q:
			low = alpha
		else:
			high = alpha
	var low_values := _blend_values(before, full, low)
	var high_values := _blend_values(before, full, high)
	var low_mass_q := _sum_added_mass_q(_cell_additions(before, low_values, size, origin))
	var high_mass_q := _sum_added_mass_q(_cell_additions(before, high_values, size, origin))
	return high_values if absi(high_mass_q - target_mass_q) < absi(low_mass_q - target_mass_q) else low_values


func _sum_added_mass_q(changes: Array[Dictionary]) -> int:
	var total := 0
	for change in changes:
		total += material_field.mass_q_for_volume(float(change.get("added_volume_m3", 0.0)))
	return total


func _assign_added_cell_mass(changes: Array[Dictionary], target_mass_q: int) -> void:
	var assigned := 0
	for index in changes.size():
		var value := maxi(0, target_mass_q - assigned) if index == changes.size() - 1 else mini(
			material_field.mass_q_for_volume(float(changes[index].get("added_volume_m3", 0.0))),
			maxi(0, target_mass_q - assigned),
		)
		changes[index]["added_mass_q"] = value
		assigned += value


func _solid_point_for_cell(coordinate: Vector3i) -> Vector3:
	var best := Vector3(coordinate) + Vector3.ONE * 0.5
	var best_sdf := _tool.get_voxel_f(Vector3i(round(best.x), round(best.y), round(best.z)))
	for z in 2:
		for y in 2:
			for x in 2:
				var point := coordinate + Vector3i(x, y, z)
				var sdf := _tool.get_voxel_f(point)
				if sdf < best_sdf:
					best_sdf = sdf
					best = Vector3(point)
	return best


func _merge_shape_area(current: AABB, shape: Dictionary) -> AABB:
	var a := shape.get("a_voxels", Vector3.ZERO) as Vector3
	var b := shape.get("b_voxels", a) as Vector3
	var radius := float(shape.get("radius_voxels", 0.0)) + 1.0
	var area := AABB(a.min(b) - Vector3.ONE * radius, a.max(b) - a.min(b) + Vector3.ONE * radius * 2.0)
	return area if current.size == Vector3.ZERO else current.merge(area)


func _area_is_editable_world_voxel(area: AABB) -> bool:
	var editable := layout.editable_world_bounds(_work_zone.voxel_scale_m)
	var world_min := layout.voxel_to_world(area.position, _work_zone.voxel_scale_m)
	var world_max := layout.voxel_to_world(area.end, _work_zone.voxel_scale_m)
	return editable.has_point(world_min) and editable.has_point(world_max - Vector3.ONE * 0.000001)


func _transaction_id(operation: String, sequence: int, input_hash: String) -> String:
	return "%d:%d:%s:%s" % [generation, sequence, operation, input_hash.left(12)]


func _record_rejected_dump(reason: String, release_world: Vector3, identity: Dictionary) -> void:
	_rejected_dump_event_id = "%d:%d:dump-rejected:%s" % [
		generation,
		int(identity.get("motion_sequence", -1)),
		reason,
	]
	_rejected_dump_world = release_world


func _integer_window(area: AABB) -> Dictionary:
	var bounds := layout.voxel_bounds(_work_zone.voxel_scale_m)
	var minimum := Vector3i(floor(area.position.x), floor(area.position.y), floor(area.position.z)) - Vector3i.ONE * SDF_HALO_VOXELS
	var maximum := Vector3i(ceil(area.end.x), ceil(area.end.y), ceil(area.end.z)) + Vector3i.ONE * SDF_HALO_VOXELS
	var bounds_min := Vector3i(ceil(bounds.position.x), ceil(bounds.position.y), ceil(bounds.position.z))
	var bounds_max := Vector3i(floor(bounds.end.x), floor(bounds.end.y), floor(bounds.end.z))
	minimum = minimum.max(bounds_min)
	maximum = maximum.min(bounds_max)
	return {"origin": minimum, "size": maximum - minimum}


func _integer_window_without_halo(area: AABB) -> Dictionary:
	var bounds := layout.voxel_bounds(_work_zone.voxel_scale_m)
	var minimum := Vector3i(floor(area.position.x), floor(area.position.y), floor(area.position.z))
	var maximum := Vector3i(ceil(area.end.x), ceil(area.end.y), ceil(area.end.z))
	var bounds_min := Vector3i(ceil(bounds.position.x), ceil(bounds.position.y), ceil(bounds.position.z))
	var bounds_max := Vector3i(floor(bounds.end.x), floor(bounds.end.y), floor(bounds.end.z))
	minimum = minimum.max(bounds_min)
	maximum = maximum.min(bounds_max)
	return {"origin": minimum, "size": maximum - minimum}


func _configure_coverage_index() -> void:
	var bounds := layout.voxel_bounds(_work_zone.voxel_scale_m)
	_coverage_min = Vector3i(ceil(bounds.position.x), ceil(bounds.position.y), ceil(bounds.position.z))
	var maximum := Vector3i(floor(bounds.end.x), floor(bounds.end.y), floor(bounds.end.z))
	_coverage_size = maximum - _coverage_min
	_coverage_axis_ranks.clear()
	for axis in 3:
		var labels := PackedStringArray()
		for offset in _coverage_size[axis]:
			labels.append("%d," % (_coverage_min[axis] + offset))
		labels.sort()
		var ranks := PackedInt32Array()
		ranks.resize(labels.size())
		for rank in labels.size():
			ranks[labels[rank].trim_suffix(",").to_int() - _coverage_min[axis]] = rank
		_coverage_axis_ranks.append(ranks)


func _has_geometry_candidate(candidates: Dictionary, coordinates: Array[Vector3i]) -> bool:
	# Candidates were collected inside the existing bounded coverage walk.
	# Intersect with its current-solid result, without a segments x cells scan.
	for coordinate in coordinates:
		if candidates.has(coordinate):
			return true
	return false


func _native_coverage_coordinates(
	paths: Array[Dictionary],
	origin: Vector3i,
	size: Vector3i,
	geometry_candidates: Dictionary = {}
) -> Array[Vector3i]:
	var job := CutPreparation.new()
	job.configure(paths, _coverage_min, _coverage_size, _coverage_axis_ranks)
	job.advance_coverage(0x7FFFFFFFFFFFFFFF)
	geometry_candidates.clear()
	geometry_candidates.merge(job.geometry_candidates)
	return _solid_coordinates_from_buffer(job.unique, origin, size)


func _solid_coordinates_from_buffer(unique: Dictionary, origin: Vector3i, size: Vector3i) -> Array[Vector3i]:
	var result: Array[Vector3i] = []
	if unique.is_empty():
		return result
	var read_min := origin + size
	var read_max := origin - Vector3i.ONE
	for coordinate_value in unique.values():
		var coordinate := coordinate_value as Vector3i
		var local := coordinate - origin
		if local.x < 0 or local.y < 0 or local.z < 0 \
				or local.x >= size.x or local.y >= size.y or local.z >= size.z:
			continue
		read_min = read_min.min(coordinate)
		read_max = read_max.max(coordinate)
	if read_max.x < read_min.x or read_max.y < read_min.y or read_max.z < read_min.z:
		return result
	var read_size := read_max - read_min + Vector3i.ONE
	if _coverage_buffer == null:
		_coverage_buffer = VoxelBuffer.new()
		_coverage_buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	if _coverage_buffer_size != read_size:
		_coverage_buffer.create(read_size.x, read_size.y, read_size.z)
		_coverage_buffer_size = read_size
	# Every read overwrites the entire tight region. Reuse storage, never SDF.
	_tool.copy(read_min, _coverage_buffer, SDF_CHANNEL_MASK, false)
	var keys := unique.keys()
	keys.sort()
	# The channel is stored [z][x][y] (Y innermost) as signed 16-bit snorm, so
	# sdf<=0 maps exactly to raw<=0. Testing the two bytes directly avoids one
	# engine-boundary get_voxel_f call per probe.
	var raw := _coverage_buffer.get_channel_as_byte_array(VoxelBuffer.CHANNEL_SDF)
	var sx := _coverage_buffer_size.x
	var sy := _coverage_buffer_size.y
	for key_value in keys:
		var coordinate := unique[key_value] as Vector3i
		var local := coordinate - origin
		if local.x < 0 or local.y < 0 or local.z < 0 \
				or local.x >= size.x or local.y >= size.y or local.z >= size.z:
			continue
		var read_local := coordinate - read_min
		var byte_index := ((read_local.z * sx + read_local.x) * sy + read_local.y) * 2
		var hi := raw[byte_index + 1]
		if hi < 0x80 and (hi != 0 or raw[byte_index] != 0):
			continue
		result.append(coordinate)
		if result.size() >= MAX_NATIVE_COVERAGE_CELLS:
			break
	return result


func _native_sample_digest(coordinates: Array[Vector3i]) -> String:
	var rows: Array[String] = []
	var count := mini(coordinates.size(), NATIVE_DIGEST_SAMPLE_LIMIT)
	for index in count:
		var coordinate := coordinates[index]
		rows.append("%d,%d,%d:%.6f" % [
			coordinate.x,
			coordinate.y,
			coordinate.z,
			_tool.get_voxel_f(coordinate),
		])
	return "|".join(rows).sha256_text()


func _buffer_values(buffer: VoxelBuffer, size: Vector3i) -> PackedFloat32Array:
	var values := PackedFloat32Array()
	values.resize(size.x * size.y * size.z)
	for z in size.z:
		for y in size.y:
			for x in size.x:
				values[_index(x, y, z, size)] = buffer.get_voxel_f(x, y, z, VoxelBuffer.CHANNEL_SDF)
	return values


func _write_values(buffer: VoxelBuffer, size: Vector3i, values: PackedFloat32Array) -> void:
	for z in size.z:
		for y in size.y:
			for x in size.x:
				buffer.set_voxel_f(values[_index(x, y, z, size)], x, y, z, VoxelBuffer.CHANNEL_SDF)


func _apply_shapes(values: PackedFloat32Array, size: Vector3i, origin: Vector3i, shapes: Array[Dictionary], changed_out: PackedInt32Array = PackedInt32Array()) -> int:
	var changed := 0
	var changed_flags := PackedByteArray()
	changed_flags.resize(values.size())
	for shape in shapes:
		var radius := float(shape.get("radius_voxels", 0.0))
		var influence := radius + 1.0
		var a := shape.get("a_voxels", Vector3.ZERO) as Vector3
		var b := shape.get("b_voxels", Vector3.ZERO) as Vector3
		var local_min := Vector3i(floor(a.min(b).x - influence), floor(a.min(b).y - influence), floor(a.min(b).z - influence)) - origin
		var local_max := Vector3i(ceil(a.max(b).x + influence), ceil(a.max(b).y + influence), ceil(a.max(b).z + influence)) - origin
		local_min = local_min.max(Vector3i.ZERO)
		local_max = local_max.min(size - Vector3i.ONE)
		for z in range(local_min.z, local_max.z + 1):
			for y in range(local_min.y, local_max.y + 1):
				for x in range(local_min.x, local_max.x + 1):
					var position := Vector3(origin + Vector3i(x, y, z))
					var distance := _distance_to_segment(position, a, b)
					if distance > influence:
						continue
					var index := _index(x, y, z, size)
					var removal_sdf := radius - distance
					if removal_sdf <= values[index] + 0.000001:
						continue
					values[index] = clampf(removal_sdf, -1.0, 1.0)
					if changed_flags[index] == 0:
						changed_flags[index] = 1
						changed += 1
						changed_out.append(index)
	return changed


# Voxel terrain carries no gravity: a cut can leave solid runs hanging over
# the void it just opened. Soil is allowed to vanish rather than be tracked
# precisely, so after each cut commit every affected column is scanned
# bottom-up and any solid run whose base sits on air is deleted — including
# everything stacked above it, since those runs lose support too. The edit
# stays out of the material ledger (terrain-internal removal, not bucket
# mass), matching the sparse coverage accounting contract.
func _apply_support_cleanup(edit_area: AABB) -> Dictionary:
	var started := _diagnostic_clock_usec()
	var result := {"deleted_samples": 0, "columns": 0, "area": AABB(), "usec": 0}
	var bounds := layout.voxel_bounds(_work_zone.voxel_scale_m)
	var min_x := maxi(floori(edit_area.position.x) - 1, ceili(bounds.position.x))
	var max_x := mini(ceili(edit_area.end.x) + 1, floori(bounds.end.x) - 1)
	var min_z := maxi(floori(edit_area.position.z) - 1, ceili(bounds.position.z))
	var max_z := mini(ceili(edit_area.end.z) + 1, floori(bounds.end.z) - 1)
	var column_count := (max_x - min_x + 1) * (max_z - min_z + 1)
	if column_count > MAX_SUPPORT_CLEANUP_COLUMNS:
		# Clamp the scan rectangle around the edit center; columns outside the
		# budget keep their overhang until a later commit touches them.
		var center_x := roundi(edit_area.get_center().x)
		var center_z := roundi(edit_area.get_center().z)
		var half := int((sqrt(float(MAX_SUPPORT_CLEANUP_COLUMNS)) - 1.0) * 0.5)
		min_x = maxi(min_x, center_x - half)
		max_x = mini(max_x, center_x + half)
		min_z = maxi(min_z, center_z - half)
		max_z = mini(max_z, center_z + half)
	# The lowest buffered row is the support reference under the edit; the
	# scan never writes it, only reads its solidity.
	var floor_y := maxi(floori(edit_area.position.y) - 2, floori(bounds.position.y))
	var top_y := ceili(bounds.end.y) - 1 - WorkZoneConfig.PROTECTED_SHELL_VOXELS
	var origin := Vector3i(min_x, floor_y, min_z)
	var size := Vector3i(max_x - min_x + 1, top_y - floor_y + 1, max_z - min_z + 1)
	if size.y <= 1:
		result["usec"] = _diagnostic_clock_usec() - started
		return result
	var buffer := VoxelBuffer.new()
	buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	buffer.create(size.x, size.y, size.z)
	_tool.copy(origin, buffer, SDF_CHANNEL_MASK, false)
	# Build signs natively, then search occupied runs instead of visiting every
	# air sample in GDScript. Untouched SDF bytes and the support row stay exact.
	var mask := VoxelBuffer.new()
	mask.set_channel_depth(VoxelBuffer.CHANNEL_TYPE, VoxelBuffer.DEPTH_8_BIT)
	mask.create(size.x, size.y, size.z)
	mask.op_select_less_src_f_dst_i_values(buffer, VoxelBuffer.CHANNEL_SDF, 0.000001, 1, 0, VoxelBuffer.CHANNEL_TYPE)
	var raw := mask.get_channel_as_byte_array(VoxelBuffer.CHANNEL_TYPE)
	var deleted := 0
	var columns := 0
	var changed_min := size
	var changed_max := Vector3i.ZERO
	for lx in size.x:
		for lz in size.z:
			columns += 1
			var column_start := (lz * size.x + lx) * size.y
			var column := raw.slice(column_start, column_start + size.y)
			# Native searches skip air runs. Preserve the legacy cap's first-row
			# check on later columns, and never write the support reference row.
			var end_y := size.y if deleted < MAX_SUPPORT_CLEANUP_SAMPLES else 2
			var first_air := column.find(0)
			if first_air < 0 or first_air >= end_y - 1:
				continue
			var run_start := column.find(1, first_air + 1)
			while run_start >= 0 and run_start < end_y:
				var run_end := column.find(0, run_start)
				if run_end < 0:
					run_end = end_y
				run_end = mini(run_end, end_y)
				run_end = mini(run_end, run_start + maxi(1, MAX_SUPPORT_CLEANUP_SAMPLES - deleted))
				buffer.fill_area_f(1.0, Vector3i(lx, run_start, lz), Vector3i(lx + 1, run_end, lz + 1), VoxelBuffer.CHANNEL_SDF)
				deleted += run_end - run_start
				changed_min = changed_min.min(Vector3i(lx, run_start, lz))
				changed_max = changed_max.max(Vector3i(lx + 1, run_end, lz + 1))
				if deleted >= MAX_SUPPORT_CLEANUP_SAMPLES:
					break
				run_start = column.find(1, run_end)
	result["deleted_samples"] = deleted
	result["columns"] = columns
	if deleted > 0:
		var changed_size := changed_max - changed_min
		var patch := VoxelBuffer.new()
		patch.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
		patch.create(changed_size.x, changed_size.y, changed_size.z)
		patch.copy_channel_from_area(buffer, changed_min, changed_max, Vector3i.ZERO, VoxelBuffer.CHANNEL_SDF)
		_tool.paste(origin + changed_min, patch, SDF_CHANNEL_MASK)
		result["area"] = AABB(Vector3(origin + changed_min), Vector3(changed_size))
	result["usec"] = _diagnostic_clock_usec() - started
	return result


func _cell_changes(before: PackedFloat32Array, after: PackedFloat32Array, size: Vector3i, origin: Vector3i, changed_samples: PackedInt32Array = PackedInt32Array()) -> Array[Dictionary]:
	var changes: Array[Dictionary] = []
	var cell_volume := pow(_work_zone.voxel_scale_m, 3.0)
	if changed_samples.is_empty():
		for z in range(size.z - 1):
			for y in range(size.y - 1):
				for x in range(size.x - 1):
					_cell_change_at(before, after, size, origin, x, y, z, cell_volume, changes)
		return changes
	# A cell's solid fraction can only change when one of its eight corners did.
	# Pay the fraction cost only for cells adjacent to a changed sample, then
	# emit them in the same zyx order a full scan would produce.
	var cells_x := size.x - 1
	var cells_y := size.y - 1
	var cells_z := size.z - 1
	var seen := PackedByteArray()
	seen.resize(cells_x * cells_y * cells_z)
	var cell_indices: Array[int] = []
	for sample_index in changed_samples:
		var x := sample_index % size.x
		# Whole-cell/sample indices intentionally discard the remainder.
		@warning_ignore("integer_division")
		var remainder := sample_index / size.x
		var y := remainder % size.y
		# Whole-cell/sample indices intentionally discard the remainder.
		@warning_ignore("integer_division")
		var z := remainder / size.y
		for dz in range(maxi(0, z - 1), mini(z, cells_z - 1) + 1):
			for dy in range(maxi(0, y - 1), mini(y, cells_y - 1) + 1):
				for dx in range(maxi(0, x - 1), mini(x, cells_x - 1) + 1):
					var cell_index := dx + cells_x * (dy + cells_y * dz)
					if seen[cell_index] == 0:
						seen[cell_index] = 1
						cell_indices.append(cell_index)
	cell_indices.sort()
	for cell_index in cell_indices:
		var x := cell_index % cells_x
		# Whole-cell/sample indices intentionally discard the remainder.
		@warning_ignore("integer_division")
		var remainder := cell_index / cells_x
		var y := remainder % cells_y
		# Whole-cell/sample indices intentionally discard the remainder.
		@warning_ignore("integer_division")
		var z := remainder / cells_y
		_cell_change_at(before, after, size, origin, x, y, z, cell_volume, changes)
	return changes


func _cell_change_at(before: PackedFloat32Array, after: PackedFloat32Array, size: Vector3i, origin: Vector3i, x: int, y: int, z: int, cell_volume: float, changes: Array[Dictionary]) -> void:
	var pre := _cell_solid_fraction(before, size, x, y, z)
	var post := _cell_solid_fraction(after, size, x, y, z)
	if pre - post <= 0.000001:
		return
	changes.append({
		"coordinate": origin + Vector3i(x, y, z),
		"pre_fraction": pre,
		"post_fraction": post,
		"cell_volume_m3": cell_volume,
		"removed_volume_m3": (pre - post) * cell_volume,
		"removed_mass_q": 0,
	})


func _cell_solid_fraction(values: PackedFloat32Array, size: Vector3i, x: int, y: int, z: int) -> float:
	var c0 := values[_index(x, y, z, size)]
	var c1 := values[_index(x + 1, y, z, size)]
	var c2 := values[_index(x, y + 1, z, size)]
	var c3 := values[_index(x + 1, y + 1, z, size)]
	var c4 := values[_index(x, y, z + 1, size)]
	var c5 := values[_index(x + 1, y, z + 1, size)]
	var c6 := values[_index(x, y + 1, z + 1, size)]
	var c7 := values[_index(x + 1, y + 1, z + 1, size)]
	var total := (
		_tetra_solid_fraction(c0, c1, c3, c7)
		+ _tetra_solid_fraction(c0, c3, c2, c7)
		+ _tetra_solid_fraction(c0, c2, c6, c7)
		+ _tetra_solid_fraction(c0, c6, c4, c7)
		+ _tetra_solid_fraction(c0, c4, c5, c7)
		+ _tetra_solid_fraction(c0, c5, c1, c7)
	) / 6.0
	return clampf(total, 0.0, 1.0)


func _tetra_solid_fraction(a: float, b: float, c: float, d: float) -> float:
	var vertex_mean := (
		clampf(0.5 - a, 0.0, 1.0)
		+ clampf(0.5 - b, 0.0, 1.0)
		+ clampf(0.5 - c, 0.0, 1.0)
		+ clampf(0.5 - d, 0.0, 1.0)
	) * 0.25
	var centroid_sdf := (a + b + c + d) * 0.25
	return vertex_mean * 0.4 + clampf(0.5 - centroid_sdf, 0.0, 1.0) * 0.6


func _sum_removed_volume(changes: Array[Dictionary]) -> float:
	var total := 0.0
	for change in changes:
		total += float(change.get("removed_volume_m3", 0.0))
	return total


func _assign_cell_mass(changes: Array[Dictionary], target_mass_q: int) -> void:
	var assigned := 0
	for index in changes.size():
		var value := 0
		if index == changes.size() - 1:
			value = maxi(0, target_mass_q - assigned)
		else:
			value = material_field.mass_q_for_volume(float(changes[index].get("removed_volume_m3", 0.0)))
			value = mini(value, maxi(0, target_mass_q - assigned))
		changes[index]["removed_mass_q"] = value
		assigned += value


func _blend_values(before: PackedFloat32Array, full: PackedFloat32Array, alpha: float) -> PackedFloat32Array:
	var result := PackedFloat32Array()
	result.resize(before.size())
	for index in before.size():
		result[index] = lerpf(before[index], full[index], alpha)
	return result


func _changed_sample_count(before: PackedFloat32Array, after: PackedFloat32Array) -> int:
	var changed := 0
	for index in before.size():
		if absf(before[index] - after[index]) > 0.000001:
			changed += 1
	return changed


func _has_solid_contact_voxels(samples: Dictionary) -> bool:
	if not configured or _tool == null or samples.is_empty():
		return false
	var points := samples.keys()
	var minimum: Vector3i = points[0]
	var maximum := minimum
	for point: Vector3i in points:
		minimum = minimum.min(point)
		maximum = maximum.max(point)
	var origin := minimum - Vector3i.ONE
	var size := maximum - minimum + Vector3i.ONE * 3
	# The halo proves precisely the same per-probe neighborhood validity as the
	# scalar sampler. Near unloaded/bounded edges use individual checks instead
	# of rejecting otherwise-valid probes because their larger box is unavailable.
	if size.x * size.y * size.z > MAX_STAGED_SAMPLES \
			or not _tool.is_area_editable(AABB(Vector3(origin), Vector3(size))):
		for point: Vector3i in points:
			if _tool.is_area_editable(AABB(Vector3(point - Vector3i.ONE), Vector3.ONE * 3.0)) \
					and _tool.get_voxel_f(point) <= 0.0:
				return true
		return false
	if _contact_buffer == null:
		_contact_buffer = VoxelBuffer.new()
		_contact_buffer.set_channel_depth(VoxelBuffer.CHANNEL_SDF, VoxelBuffer.DEPTH_16_BIT)
	if _contact_buffer_size != size:
		_contact_buffer.create(size.x, size.y, size.z)
		_contact_buffer_size = size
	# Reuse allocation only: always refresh SDF after preceding cuts/deposits.
	_tool.copy(origin, _contact_buffer, SDF_CHANNEL_MASK, false)
	for point: Vector3i in points:
		var local := point - origin
		if _contact_buffer.get_voxel_f(local.x, local.y, local.z, VoxelBuffer.CHANNEL_SDF) <= 0.0:
			return true
	return false


func _sample_contact_sdf_world(world_position: Vector3, samples: Dictionary) -> Dictionary:
	if not configured or _tool == null or not world_position.is_finite():
		return {"valid": false}
	var voxel_position := layout.world_to_voxel(world_position, _work_zone.voxel_scale_m)
	var point := Vector3i(round(voxel_position.x), round(voxel_position.y), round(voxel_position.z))
	if samples.has(point):
		return samples[point]
	# Preserve the full sampler's three-cell neighborhood validity, including
	# unloaded/boundary cells. Only the six unused gradient reads are omitted.
	var point_area := AABB(Vector3(point - Vector3i.ONE), Vector3.ONE * 3.0)
	var sample := {"valid": false}
	if _tool.is_area_editable(point_area):
		sample = {"valid": true, "sdf": _tool.get_voxel_f(point)}
	samples[point] = sample
	return sample


func _sample_sdf_world(world_position: Vector3) -> Dictionary:
	if not configured or _tool == null or not world_position.is_finite():
		return {"valid": false}
	var voxel_position := layout.world_to_voxel(world_position, _work_zone.voxel_scale_m)
	var point := Vector3i(round(voxel_position.x), round(voxel_position.y), round(voxel_position.z))
	var point_area := AABB(Vector3(point - Vector3i.ONE), Vector3.ONE * 3.0)
	if not _tool.is_area_editable(point_area):
		return {"valid": false}
	var sdf := _tool.get_voxel_f(point)
	var gradient := Vector3(
		_tool.get_voxel_f(point + Vector3i.RIGHT) - _tool.get_voxel_f(point + Vector3i.LEFT),
		_tool.get_voxel_f(point + Vector3i.UP) - _tool.get_voxel_f(point + Vector3i.DOWN),
		_tool.get_voxel_f(point + Vector3i.BACK) - _tool.get_voxel_f(point + Vector3i.FORWARD),
	)
	if gradient.length_squared() < 0.000001:
		gradient = Vector3.UP
	return {"valid": true, "sdf": sdf, "gradient_world": gradient.normalized()}


func _poll_readiness() -> void:
	if _work_zone == null:
		return
	var completed: Array[int] = []
	var current_frame := Engine.get_physics_frames()
	for index in _readiness_work.size():
		var work := _readiness_work[index]
		var ticket := work.get("ticket", {}) as Dictionary
		var ticket_status := _work_zone.get_ticket_status(ticket)
		if bool(ticket_status.get("stale", false)):
			_readiness_retired_stale += 1
			completed.append(index)
			continue
		if current_frame - int(work.get("issued_frame", current_frame)) > READINESS_WORK_TIMEOUT_FRAMES:
			_readiness_timed_out += 1
			_work_zone.retire_ticket(ticket, &"authority_timeout")
			completed.append(index)
			continue
		if int(work.get("meshed_frame", -1)) < 0:
			if _work_zone.poll_ticket_meshed(ticket):
				work["meshed_frame"] = current_frame
				mesh_revision = maxi(mesh_revision, int(work.get("revision", 0)))
			continue
		if current_frame - int(work.get("meshed_frame", 0)) < 2:
			continue
		var pre_hit_y := float(work.get("pre_hit_y", INF))
		var post_hit_y := _ray_surface_y(work.get("probe_world", Vector3.ZERO) as Vector3)
		var query_mode := String(work.get("query_mode", "changed"))
		var query_changed := false
		if query_mode == "lower":
			query_changed = (not is_finite(post_hit_y)) or (is_finite(pre_hit_y) and post_hit_y < pre_hit_y - _work_zone.voxel_scale_m * 0.25)
		elif query_mode == "raise":
			query_changed = is_finite(post_hit_y) and ((not is_finite(pre_hit_y)) or post_hit_y > pre_hit_y + _work_zone.voxel_scale_m * 0.25)
		elif query_mode == "expected":
			var expected_hit_y := float(work.get("expected_hit_y", INF))
			query_changed = (not is_finite(expected_hit_y) and not is_finite(post_hit_y)) \
				or (is_finite(expected_hit_y) and is_finite(post_hit_y) and absf(post_hit_y - expected_hit_y) <= _work_zone.voxel_scale_m * 2.5)
		else:
			query_changed = is_finite(post_hit_y) != is_finite(pre_hit_y) \
				or (is_finite(post_hit_y) and is_finite(pre_hit_y) and absf(post_hit_y - pre_hit_y) > _work_zone.voxel_scale_m * 0.1)
		if query_changed:
			if _work_zone.acknowledge_ticket_query(ticket):
				collision_revision = maxi(collision_revision, int(work.get("revision", 0)))
				completed.append(index)
	for reverse_index in range(completed.size() - 1, -1, -1):
		_readiness_work.remove_at(completed[reverse_index])


func _ray_surface_y(world_position: Vector3) -> float:
	if _work_zone == null or not _work_zone.is_inside_tree() or _work_zone.get_world_3d() == null:
		return INF
	var query := PhysicsRayQueryParameters3D.create(
		Vector3(world_position.x, layout.MAX_WORLD.y - 0.1, world_position.z),
		Vector3(world_position.x, layout.MIN_WORLD.y + 0.1, world_position.z),
		WorkZoneConfig.TERRAIN_COLLISION_LAYER,
	)
	query.collide_with_areas = false
	var hit := _work_zone.get_world_3d().direct_space_state.intersect_ray(query)
	return (hit.get("position", Vector3(0.0, INF, 0.0)) as Vector3).y if not hit.is_empty() else INF


func _digest_values(values: PackedFloat32Array) -> String:
	return values.to_byte_array().hex_encode().sha256_text()


func _distance_to_segment(point: Vector3, a_value: Variant, b_value: Variant) -> float:
	var a := a_value as Vector3
	var b := b_value as Vector3
	var segment := b - a
	var length_squared := segment.length_squared()
	if length_squared <= 0.0000001:
		return point.distance_to(a)
	var alpha := clampf((point - a).dot(segment) / length_squared, 0.0, 1.0)
	return point.distance_to(a + segment * alpha)


func _index(x: int, y: int, z: int, size: Vector3i) -> int:
	return x + size.x * (y + size.y * z)


func _bucket_center_local() -> Vector3:
	var cavity := (_contract.get("proxies", {}) as Dictionary).get("cavity", {}) as Dictionary
	var raw := cavity.get("center_godot", [0.0, 0.0, 0.0]) as Array
	return Vector3(float(raw[0]), float(raw[1]), float(raw[2])) if raw.size() == 3 else Vector3.ZERO


func _sanitized_cutter_result(result: Dictionary) -> Dictionary:
	var copy := result.duplicate(true)
	copy.erase("proposal")
	return copy


func _remember_input(input_hash: String) -> void:
	_seen_inputs[input_hash] = true
	_seen_order.append(input_hash)
	while _seen_order.size() > MAX_JOURNAL_ROWS * 2:
		_seen_inputs.erase(_seen_order.pop_front())


func _append_journal(row: Dictionary) -> void:
	_journal.append(row.duplicate(true))
	while _journal.size() > MAX_JOURNAL_ROWS:
		_journal.pop_front()


func _reject_submission(reason: String) -> Dictionary:
	_record_rejection(reason)
	return {"accepted": false, "reason": reason, "queue_depth": _queue.size()}


func _record_rejection(reason: String) -> void:
	_rejected_count += 1
	_rejection_reasons[reason] = int(_rejection_reasons.get(reason, 0)) + 1


func _reject_transaction(transaction: VoxelCutTransaction, reason: String, started_usec: int) -> VoxelCutTransaction:
	transaction.rejection_reason = reason
	transaction.commit_usec = _diagnostic_clock_usec() - started_usec
	return transaction


func _fail(reason: String) -> bool:
	last_error = reason
	return false
