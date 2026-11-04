class_name TerrainState
extends RefCounted

## Godot-owned, deterministic terrain authority.  Meshes are always derived
## from snapshots of these two Float32 layers.
const ALGORITHM_VERSION := "godot-terrain-state-v4-level-work-zone"
const DEFAULT_SEED := 24681357
const DEFAULT_ROWS := 129
const DEFAULT_COLUMNS := 129
const DEFAULT_SPACING_M := 0.5
const MAX_CELLS := 50000
const WORK_PAD_HALF_EXTENT_M := 10.0
## A level driving apron meets the voxel's initial grade without a height seam.
const VOXEL_APRON_WIDTH_M := 6.0
const VOXEL_APRON_BLEND_M := 4.0
## One-cell normal/seam halo published with every dirty rectangle so derived
## mesh/collider consumers can rebuild normals and shared chunk edges.
const DIRTY_HALO_CELLS := 1

# Public terrain snapshot/API field; retain its established name.
@warning_ignore("shadowed_global_identifier")
var seed: int
var rows: int
var columns: int
var spacing_m: float
var origin_xz := Vector2.ZERO
var terrain_epoch := ""
var terrain_revision := 0
var world_generation := 0

var stable_heights := PackedFloat32Array()
var loose_depth := PackedFloat32Array()
var _baseline_stable := PackedFloat32Array()
var _pending_brushes: Array[Dictionary] = []
var _last_enqueued_sequence := -1
## Dirty bookkeeping for incremental derived updates. Rectangles live in grid
## space as Rect2i(position=(min_column, min_row), size=(columns, rows)).
## _dirty_revision records which terrain_revision the rectangles describe;
## reset invalidates them so the next snapshot requests a full refresh.
var _dirty_revision := -1
var _dirty_rect_cells := Rect2i()
var _dirty_rect_with_halo := Rect2i()
var _last_apply_changed := false
var _fail_next_cell_patch_apply_for_test := false


func _init(seed_value: int = DEFAULT_SEED, requested_rows: int = DEFAULT_ROWS, requested_columns: int = DEFAULT_COLUMNS, requested_spacing_m: float = DEFAULT_SPACING_M) -> void:
	seed = clampi(seed_value, 0, 0xffffffff)
	rows = clampi(requested_rows, 2, 201)
	columns = clampi(requested_columns, 2, 201)
	if rows * columns > MAX_CELLS:
		# Keep the whole-column count within MAX_CELLS.
		@warning_ignore("integer_division")
		columns = maxi(2, MAX_CELLS / rows)
	spacing_m = clampf(requested_spacing_m, 0.25, 1.0)
	origin_xz = Vector2(-0.5 * float(columns - 1) * spacing_m, -0.5 * float(rows - 1) * spacing_m)
	terrain_epoch = _sha256(("%s|%d|%d|%d|%.6f" % [ALGORITHM_VERSION, seed, rows, columns, spacing_m]).to_utf8_buffer())
	_generate_baseline()


## Materializes an isolated terrain authority from an immutable surface
## snapshot. Shadow simulations use this instead of borrowing the product
## TerrainState, so their scheduler can exercise the real terrain transaction
## path without acquiring product write authority.
static func from_surface_snapshot(snapshot: Dictionary) -> TerrainState:
	var snapshot_rows := int(snapshot.get("rows", 0))
	var snapshot_columns := int(snapshot.get("columns", 0))
	var snapshot_spacing := float(snapshot.get("spacing_m", 0.0))
	var surface: PackedFloat32Array = snapshot.get("surface", PackedFloat32Array())
	if snapshot_rows < 2 or snapshot_columns < 2 or surface.size() != snapshot_rows * snapshot_columns:
		return null
	var snapshot_stable: PackedFloat32Array = snapshot.get("stable_heights", surface)
	var snapshot_loose: PackedFloat32Array = snapshot.get("loose_depth", PackedFloat32Array())
	if snapshot_stable.size() != surface.size():
		return null
	if snapshot_loose.is_empty():
		snapshot_loose.resize(surface.size())
	elif snapshot_loose.size() != surface.size():
		return null
	var clone := TerrainState.new(
		int(snapshot.get("seed", DEFAULT_SEED)),
		snapshot_rows,
		snapshot_columns,
		snapshot_spacing,
	)
	clone.origin_xz = snapshot.get("origin_xz", clone.origin_xz) as Vector2
	clone.terrain_epoch = String(snapshot.get("terrain_epoch", clone.terrain_epoch))
	clone.terrain_revision = maxi(0, int(snapshot.get("terrain_revision", 0)))
	clone.world_generation = maxi(0, int(snapshot.get("world_generation", 0)))
	clone.stable_heights = snapshot_stable.duplicate()
	clone._baseline_stable = snapshot_stable.duplicate()
	clone.loose_depth = snapshot_loose.duplicate()
	clone._pending_brushes.clear()
	clone._last_enqueued_sequence = -1
	clone._dirty_revision = -1
	clone._dirty_rect_cells = Rect2i()
	clone._dirty_rect_with_halo = Rect2i()
	return clone


func enqueue_brush(sequence: int, center_xz: Vector2, radius_m: float, delta_m: float, normalize_center := false) -> bool:
	if sequence <= _last_enqueued_sequence or radius_m <= 0.0 or _has_pending_cell_patch():
		return false
	if not _is_finite(center_xz.x) or not _is_finite(center_xz.y) or not _is_finite(radius_m) or not _is_finite(delta_m):
		return false
	_pending_brushes.append({
		"kind": "brush",
		"sequence": sequence,
		"center_xz": center_xz,
		"radius_m": radius_m,
		"delta_m": delta_m,
		"normalize_center": normalize_center,
	})
	_last_enqueued_sequence = sequence
	return true


## Queues one already-canonical absolute layer patch. Cell patches are isolated
## from legacy brushes so their base revision and original-value precondition
## cannot be invalidated inside a mixed batch.
func enqueue_cell_patch(sequence: int, patch: Dictionary) -> bool:
	if sequence <= _last_enqueued_sequence or not _pending_brushes.is_empty():
		return false
	var snapshot := cell_patch_read_snapshot()
	var validation := SoilCellPatch.validate_for_snapshot(patch, snapshot)
	if not bool(validation.get("valid", false)) or not _validate_cell_patch_safety(patch):
		return false
	_pending_brushes.append({
		"kind": "cell_patch",
		"sequence": sequence,
		"patch": patch.duplicate(true),
	})
	_last_enqueued_sequence = sequence
	return true


func validate_cell_patch(patch: Dictionary) -> Dictionary:
	var validation := SoilCellPatch.validate_for_snapshot(patch, cell_patch_read_snapshot())
	if not bool(validation.get("valid", false)):
		return validation
	if not _validate_cell_patch_safety(patch):
		return {"valid": false, "reason": "safety_floor_invalid"}
	return {"valid": true, "reason": "ok"}


## Builds the exact immutable post-commit snapshot without mutating authority.
## TerrainCollider uses this during the cell-patch preparation phase.
func preview_cell_patch(patch: Dictionary) -> Dictionary:
	var validation := validate_cell_patch(patch)
	if not bool(validation.get("valid", false)):
		return {}
	var candidate_stable := stable_heights.duplicate()
	var candidate_loose := loose_depth.duplicate()
	for value in patch.get("rows", []):
		var row := value as Dictionary
		var index := int(row["index"])
		candidate_stable[index] = float(row["target_stable_height"])
		candidate_loose[index] = float(row["target_loose_depth"])
	var surface := PackedFloat32Array()
	surface.resize(candidate_stable.size())
	for index in surface.size():
		surface[index] = candidate_stable[index] + candidate_loose[index]
	var dirty := SoilCellPatch.dirty_rect(patch.get("rows", []) as Array, columns)
	var dirty_min := dirty.position
	var dirty_max := dirty.position + dirty.size - Vector2i.ONE
	var halo_min := Vector2i(maxi(dirty_min.x - DIRTY_HALO_CELLS, 0), maxi(dirty_min.y - DIRTY_HALO_CELLS, 0))
	var halo_max := Vector2i(mini(dirty_max.x + DIRTY_HALO_CELLS, columns - 1), mini(dirty_max.y + DIRTY_HALO_CELLS, rows - 1))
	var candidate_revision := terrain_revision + 1
	var bytes := surface_to_bytes(surface)
	return {
		"algorithm_version": ALGORITHM_VERSION,
		"seed": seed,
		"rows": rows,
		"columns": columns,
		"spacing_m": spacing_m,
		"origin_xz": origin_xz,
		"terrain_epoch": terrain_epoch,
		"terrain_revision": candidate_revision,
		"world_generation": world_generation,
		"full_refresh": false,
		"dirty_rect_cells": dirty,
		"dirty_rect_with_halo": Rect2i(halo_min, halo_max - halo_min + Vector2i.ONE),
		"dirty_revision": candidate_revision,
		"surface": surface,
		"stable_heights": candidate_stable,
		"loose_depth": candidate_loose,
		"surface_bytes": bytes,
		"snapshot_sha256": _sha256(bytes),
	}


func next_brush_sequence() -> int:
	return _last_enqueued_sequence + 1


func step_fixed() -> bool:
	if _pending_brushes.is_empty():
		return false
	_pending_brushes.sort_custom(func(left: Dictionary, right: Dictionary) -> bool: return int(left["sequence"]) < int(right["sequence"]))
	var changed := false
	var batch_min := Vector2i(2147483647, 2147483647)
	var batch_max := Vector2i(-2147483648, -2147483648)
	for command in _pending_brushes:
		var brush_rect := Rect2i()
		if String(command.get("kind", "brush")) == "cell_patch" and _fail_next_cell_patch_apply_for_test:
			_fail_next_cell_patch_apply_for_test = false
			_last_apply_changed = false
		elif String(command.get("kind", "brush")) == "cell_patch":
			brush_rect = _apply_cell_patch(command["patch"] as Dictionary)
		else:
			brush_rect = _apply_brush(command)
		if brush_rect.size.x > 0 and brush_rect.size.y > 0:
			batch_min = batch_min.min(brush_rect.position)
			batch_max = batch_max.max(brush_rect.position + brush_rect.size - Vector2i.ONE)
		if _last_apply_changed:
			changed = true
	_pending_brushes.clear()
	if changed:
		# One accepted fixed-step batch advances the revision exactly once so
		# each scheduler flush produces one contiguous, patchable identity.
		terrain_revision += 1
		_publish_dirty_bounds(batch_min, batch_max)
	return changed


func fail_next_cell_patch_apply_for_test() -> void:
	_fail_next_cell_patch_apply_for_test = true


func reset() -> void:
	stable_heights = _baseline_stable.duplicate()
	loose_depth = PackedFloat32Array()
	loose_depth.resize(_baseline_stable.size())
	_pending_brushes.clear()
	_last_enqueued_sequence = -1
	_dirty_revision = -1
	_dirty_rect_cells = Rect2i()
	_dirty_rect_with_halo = Rect2i()
	terrain_revision += 1
	world_generation += 1


## Scalar terrain identity only: no surface synthesis, byte encoding, layer
## duplication or hashing. For consumers (truth publisher, telemetry gates)
## that only need epoch/revision identity.
func identity_snapshot() -> Dictionary:
	return {
		"terrain_epoch": terrain_epoch,
		"terrain_revision": terrain_revision,
		"world_generation": world_generation,
	}


func surface_snapshot() -> Dictionary:
	var surface := get_surface()
	var bytes := surface_to_bytes(surface)
	return {
		"algorithm_version": ALGORITHM_VERSION,
		"seed": seed,
		"rows": rows,
		"columns": columns,
		"spacing_m": spacing_m,
		"origin_xz": origin_xz,
		"terrain_epoch": terrain_epoch,
		"terrain_revision": terrain_revision,
		"world_generation": world_generation,
		"full_refresh": not is_dirty_rect_current(),
		"dirty_rect_cells": _dirty_rect_cells,
		"dirty_rect_with_halo": _dirty_rect_with_halo,
		"dirty_revision": _dirty_revision,
		"surface": surface,
		"stable_heights": stable_heights.duplicate(),
		"loose_depth": loose_depth.duplicate(),
		"surface_bytes": bytes,
		"snapshot_sha256": _sha256(bytes),
	}


## Lightweight synchronous view for the pure sweep and cell-patch validator.
## Packed arrays are copy-on-write; the caller may read them only inside the
## current fixed-step transaction and must never retain or mutate them. Unlike
## a presentation snapshot this performs no full surface synthesis, byte
## encoding, layer duplication or SHA-256 pass.
func cell_patch_read_snapshot() -> Dictionary:
	return {
		"algorithm_version": ALGORITHM_VERSION,
		"seed": seed,
		"rows": rows,
		"columns": columns,
		"spacing_m": spacing_m,
		"origin_xz": origin_xz,
		"terrain_epoch": terrain_epoch,
		"terrain_revision": terrain_revision,
		"world_generation": world_generation,
		"stable_heights": stable_heights,
		"loose_depth": loose_depth,
	}


func get_surface() -> PackedFloat32Array:
	var result := PackedFloat32Array()
	result.resize(stable_heights.size())
	for index in result.size():
		result[index] = stable_heights[index] + loose_depth[index]
	return result


## True when the published dirty rectangles describe exactly the transition
## into the current terrain_revision. Consumers combine this with their own
## applied identity to decide between patch and full materialization.
func is_dirty_rect_current() -> bool:
	return _dirty_revision == terrain_revision


func get_dirty_rect_cells() -> Rect2i:
	return _dirty_rect_cells


func get_dirty_rect_with_halo() -> Rect2i:
	return _dirty_rect_with_halo


## Public safety-floor query for bounded absolute-target terrain writers. The
## baseline remains private; callers receive only the permitted minimum for one
## validated cell and cannot mutate the stored baseline.
func minimum_stable_height_for_index(index: int) -> float:
	if index < 0 or index >= _baseline_stable.size():
		return NAN
	return _baseline_stable[index] - 3.0


func is_inside_grid(world_xz: Vector2) -> bool:
	return world_xz.x >= origin_xz.x and world_xz.y >= origin_xz.y \
		and world_xz.x <= origin_xz.x + float(columns - 1) * spacing_m \
		and world_xz.y <= origin_xz.y + float(rows - 1) * spacing_m


func sample_surface_at(world_xz: Vector2) -> float:
	if not is_inside_grid(world_xz):
		return NAN
	var column := clampi(roundi((world_xz.x - origin_xz.x) / spacing_m), 0, columns - 1)
	var row := clampi(roundi((world_xz.y - origin_xz.y) / spacing_m), 0, rows - 1)
	var index := row * columns + column
	return stable_heights[index] + loose_depth[index]


func sample_surface_bilinear_at(world_xz: Vector2) -> float:
	if not is_inside_grid(world_xz):
		return NAN
	var grid_x := (world_xz.x - origin_xz.x) / spacing_m
	var grid_z := (world_xz.y - origin_xz.y) / spacing_m
	var column0 := clampi(floori(grid_x), 0, columns - 1)
	var row0 := clampi(floori(grid_z), 0, rows - 1)
	var column1 := mini(column0 + 1, columns - 1)
	var row1 := mini(row0 + 1, rows - 1)
	var weight_x := clampf(grid_x - float(column0), 0.0, 1.0)
	var weight_z := clampf(grid_z - float(row0), 0.0, 1.0)
	var top_left := stable_heights[row0 * columns + column0] + loose_depth[row0 * columns + column0]
	var top_right := stable_heights[row0 * columns + column1] + loose_depth[row0 * columns + column1]
	var bottom_left := stable_heights[row1 * columns + column0] + loose_depth[row1 * columns + column0]
	var bottom_right := stable_heights[row1 * columns + column1] + loose_depth[row1 * columns + column1]
	return lerpf(lerpf(top_left, top_right, weight_x), lerpf(bottom_left, bottom_right, weight_x), weight_z)


func estimate_brush_volume(center_xz: Vector2, radius_m: float, delta_m: float) -> float:
	if radius_m <= 0.0 or not _is_finite(center_xz.x) or not _is_finite(center_xz.y) or not _is_finite(radius_m) or not _is_finite(delta_m):
		return 0.0
	var volume := 0.0
	var cell_area := spacing_m * spacing_m
	var bounds := _brush_cell_bounds(center_xz, radius_m)
	for row in range(bounds.position.y, bounds.end.y):
		var z := origin_xz.y + float(row) * spacing_m
		for column in range(bounds.position.x, bounds.end.x):
			var x := origin_xz.x + float(column) * spacing_m
			var distance := Vector2(x, z).distance_to(center_xz)
			if distance > radius_m:
				continue
			var amount := delta_m * (1.0 - distance / radius_m)
			if is_zero_approx(amount):
				continue
			var index := row * columns + column
			if amount > 0.0:
				volume += amount * cell_area
				continue
			var remaining := -amount
			var loose_taken := minf(loose_depth[index], remaining)
			remaining -= loose_taken
			var stable_floor := _baseline_stable[index] - 3.0
			var stable_taken := minf(maxf(0.0, stable_heights[index] - stable_floor), remaining)
			volume += (loose_taken + stable_taken) * cell_area
	return volume


func surface_to_bytes(surface: PackedFloat32Array) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(surface.size() * 4)
	for index in surface.size():
		bytes.encode_float(index * 4, surface[index])
	return bytes


func get_pending_count() -> int:
	return _pending_brushes.size()


func get_last_enqueued_sequence() -> int:
	return _last_enqueued_sequence


func _generate_baseline() -> void:
	_baseline_stable = PackedFloat32Array()
	_baseline_stable.resize(rows * columns)
	for row in rows:
		var z := origin_xz.y + float(row) * spacing_m
		for column in columns:
			var x := origin_xz.x + float(column) * spacing_m
			_baseline_stable[row * columns + column] = construction_site_baseline_height(Vector2(x, z))
	stable_heights = _baseline_stable.duplicate()
	loose_depth = PackedFloat32Array()
	loose_depth.resize(_baseline_stable.size())


static func construction_site_baseline_height(position: Vector2) -> float:
	var dx := maxf(absf(position.x) - WORK_PAD_HALF_EXTENT_M, 0.0)
	var dz := maxf(absf(position.y) - WORK_PAD_HALF_EXTENT_M, 0.0)
	var outside_distance := Vector2(dx, dz).length()
	var context_weight := smoothstep(0.0, 3.0, outside_distance)
	var zone_distance := Vector2(
		maxf(maxf(VoxelWorkZoneConfig.MIN_WORLD.x - position.x, 0.0), position.x - VoxelWorkZoneConfig.MAX_WORLD.x),
		maxf(maxf(VoxelWorkZoneConfig.MIN_WORLD.z - position.y, 0.0), position.y - VoxelWorkZoneConfig.MAX_WORLD.z)
	).length()
	var apron_weight := smoothstep(VOXEL_APRON_WIDTH_M, VOXEL_APRON_WIDTH_M + VOXEL_APRON_BLEND_M, zone_distance)
	return _construction_site_context_offset(position) * context_weight * apron_weight


static func _construction_site_context_offset(position: Vector2) -> float:
	var gentle_grade := 0.07 * sin(position.x * 0.12) * cos(position.y * 0.09)
	var north_spoil := 1.55 * _gaussian(position, Vector2(-16.5, -13.0), Vector2(4.6, 3.8))
	var east_spoil := 1.15 * _gaussian(position, Vector2(16.0, -11.0), Vector2(4.0, 3.4))
	var west_berm := 0.85 * _gaussian(position, Vector2(-18.0, 10.5), Vector2(2.4, 8.5))
	var damp_low := -0.32 * _gaussian(position, Vector2(15.0, 16.0), Vector2(7.0, 6.0))
	return gentle_grade + north_spoil + east_spoil + west_berm + damp_low


static func _gaussian(position: Vector2, center: Vector2, sigma: Vector2) -> float:
	var dx := (position.x - center.x) / sigma.x
	var dz := (position.y - center.y) / sigma.y
	return exp(-0.5 * (dx * dx + dz * dz))


## Applies one brush bounded to its clamped grid rectangle. Returns the touched
## cell rectangle (empty when the brush misses the grid) and records whether any
## cell actually changed in _last_apply_changed.
func _apply_brush(command: Dictionary) -> Rect2i:
	var center: Vector2 = command["center_xz"]
	var radius: float = command["radius_m"]
	var delta: float = command["delta_m"]
	var normalize_center := bool(command.get("normalize_center", false))
	_last_apply_changed = false
	var bounds := _brush_cell_bounds(center, radius)
	if bounds.size.x <= 0 or bounds.size.y <= 0:
		return Rect2i()
	# Center-exact normalization: rasterized falloff plus bilinear sampling
	# otherwise yields only a fraction of the requested delta at the brush
	# center, which breaks the analytic dig invariant (surface must yield
	# exactly as deep as the edge presses). Distribute the exact center drop
	# across the four surrounding cells proportionally to their squared
	# bilinear weights; all other cells keep the plain falloff.
	var corner_amounts := {}
	if normalize_center and not is_zero_approx(delta):
		var grid_x := (center.x - origin_xz.x) / spacing_m
		var grid_z := (center.y - origin_xz.y) / spacing_m
		var column0 := clampi(floori(grid_x), 0, columns - 1)
		var row0 := clampi(floori(grid_z), 0, rows - 1)
		var column1 := mini(column0 + 1, columns - 1)
		var row1 := mini(row0 + 1, rows - 1)
		var weight_x := clampf(grid_x - float(column0), 0.0, 1.0)
		var weight_z := clampf(grid_z - float(row0), 0.0, 1.0)
		var weights := {
			row0 * columns + column0: (1.0 - weight_x) * (1.0 - weight_z),
			row0 * columns + column1: weight_x * (1.0 - weight_z),
			row1 * columns + column0: (1.0 - weight_x) * weight_z,
			row1 * columns + column1: weight_x * weight_z,
		}
		var squared_sum := 0.0
		for weight_value in weights.values():
			squared_sum += float(weight_value) * float(weight_value)
		if squared_sum > 0.000001:
			for index_key in weights:
				corner_amounts[index_key] = delta * float(weights[index_key]) / squared_sum
	for row in range(bounds.position.y, bounds.end.y):
		var z := origin_xz.y + float(row) * spacing_m
		for column in range(bounds.position.x, bounds.end.x):
			var x := origin_xz.x + float(column) * spacing_m
			var distance := Vector2(x, z).distance_to(center)
			if distance > radius:
				continue
			var index := row * columns + column
			var amount: float = delta * (1.0 - distance / radius)
			if corner_amounts.has(index):
				amount = corner_amounts[index]
			if is_zero_approx(amount):
				continue
			if amount > 0.0:
				loose_depth[index] += amount
				_last_apply_changed = true
			else:
				var remaining := -amount
				var loose_taken := minf(loose_depth[index], remaining)
				if loose_taken > 0.0:
					loose_depth[index] -= loose_taken
					remaining -= loose_taken
					_last_apply_changed = true
				if remaining > 0.0:
					var lowered := maxf(_baseline_stable[index] - 3.0, stable_heights[index] - remaining)
					if lowered != stable_heights[index]:
						stable_heights[index] = lowered
						_last_apply_changed = true
	return bounds


func _apply_cell_patch(patch: Dictionary) -> Rect2i:
	_last_apply_changed = false
	var validation := SoilCellPatch.validate_for_snapshot(patch, cell_patch_read_snapshot())
	if not bool(validation.get("valid", false)) or not _validate_cell_patch_safety(patch):
		return Rect2i()
	var patch_rows := patch.get("rows", []) as Array
	for value in patch_rows:
		var row := value as Dictionary
		var index := int(row["index"])
		var target_stable := float(row["target_stable_height"])
		var target_loose := float(row["target_loose_depth"])
		if stable_heights[index] != target_stable or loose_depth[index] != target_loose:
			stable_heights[index] = target_stable
			loose_depth[index] = target_loose
			_last_apply_changed = true
	return SoilCellPatch.dirty_rect(patch_rows, columns)


func _validate_cell_patch_safety(patch: Dictionary) -> bool:
	for value in patch.get("rows", []):
		if not value is Dictionary:
			return false
		var row := value as Dictionary
		var index := int(row.get("index", -1))
		if index < 0 or index >= _baseline_stable.size():
			return false
		if float(row.get("target_stable_height", NAN)) < _baseline_stable[index] - 3.0:
			return false
	return true


func _has_pending_cell_patch() -> bool:
	for command in _pending_brushes:
		if String(command.get("kind", "brush")) == "cell_patch":
			return true
	return false


## Clamped grid-cell bounding rectangle for a circular brush. Grid space is
## Rect2i(position=(min_column, min_row), size=(columns, rows)).
func _brush_cell_bounds(center_xz: Vector2, radius_m: float) -> Rect2i:
	if not _is_finite(center_xz.x) or not _is_finite(center_xz.y) or not _is_finite(radius_m) or radius_m <= 0.0:
		return Rect2i()
	var min_column := clampi(floori((center_xz.x - radius_m - origin_xz.x) / spacing_m), 0, columns - 1)
	var max_column := clampi(ceili((center_xz.x + radius_m - origin_xz.x) / spacing_m), 0, columns - 1)
	var min_row := clampi(floori((center_xz.y - radius_m - origin_xz.y) / spacing_m), 0, rows - 1)
	var max_row := clampi(ceili((center_xz.y + radius_m - origin_xz.y) / spacing_m), 0, rows - 1)
	if max_column < min_column or max_row < min_row:
		return Rect2i()
	return Rect2i(min_column, min_row, max_column - min_column + 1, max_row - min_row + 1)


func _publish_dirty_bounds(min_cell: Vector2i, max_cell: Vector2i) -> void:
	if max_cell.x < min_cell.x or max_cell.y < min_cell.y:
		return
	_dirty_rect_cells = Rect2i(min_cell, max_cell - min_cell + Vector2i.ONE)
	var halo_min := Vector2i(
		maxi(min_cell.x - DIRTY_HALO_CELLS, 0),
		maxi(min_cell.y - DIRTY_HALO_CELLS, 0)
	)
	var halo_max := Vector2i(
		mini(max_cell.x + DIRTY_HALO_CELLS, columns - 1),
		mini(max_cell.y + DIRTY_HALO_CELLS, rows - 1)
	)
	_dirty_rect_with_halo = Rect2i(halo_min, halo_max - halo_min + Vector2i.ONE)
	_dirty_revision = terrain_revision


func _sha256(bytes: PackedByteArray) -> String:
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(bytes)
	return hashing.finish().hex_encode()


func _is_finite(value: float) -> bool:
	return not is_nan(value) and not is_inf(value)
