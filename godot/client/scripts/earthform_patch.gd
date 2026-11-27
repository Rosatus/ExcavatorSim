extends RefCounted

const Profile = preload("res://scripts/earthform_profile.gd")
const SDF := VoxelBuffer.CHANNEL_SDF
const MASK := 1 << SDF

var form: Profile
var origin: Vector3i
var size: Vector3i
var area: AABB
var before: VoxelBuffer
var after: VoxelBuffer
var heights: Dictionary = {}
var previous_heights: Dictionary = {}
var field_before: Dictionary = {}
var field_after: Dictionary = {}
var field_id := 0
var generation := -1
var revision := -1
var zone_generation := -1
var probe := Vector2.ZERO
var _largest_change := 0.0
var _column := 0
var _scale := 0.0
var _world_origin := Vector3.ZERO
var _changed_columns := PackedByteArray()


func prepare(zone: VoxelWorkZone, profile: Profile) -> bool:
	form = profile.copy_profile()
	_scale = zone.voxel_scale_m
	zone_generation = zone.readiness.generation
	var layout := zone.layout
	var editable := layout.editable_world_bounds(_scale)
	var points := form.corners()
	var low := points[0]
	var high := low
	for point in points:
		low = low.min(point)
		high = high.max(point)
	# An extra unmodified cell surrounds the interpolation band for material
	# and undo checks. Clip all samples to the finite editable volume.
	var lo := layout.world_to_voxel(Vector3(low.x, editable.position.y, low.y), _scale)
	var hi := layout.world_to_voxel(Vector3(high.x, editable.end.y, high.y), _scale)
	var minimum := Vector3i(layout.world_to_voxel(editable.position, _scale).ceil())
	var maximum := Vector3i(layout.world_to_voxel(editable.end, _scale).ceil()) - Vector3i.ONE
	origin = (Vector3i(lo.floor()) - Vector3i(2, 0, 2)).max(minimum)
	size = (Vector3i(hi.ceil()) + Vector3i(2, 0, 2)).min(maximum) - origin + Vector3i.ONE
	if size.x <= 0 or size.y < 3 or size.z <= 0:
		return false
	area = AABB(Vector3(origin), Vector3(size))
	var tool := zone.get_voxel_tool()
	if tool == null or not tool.is_area_editable(area):
		return false
	_world_origin = layout.voxel_to_world(Vector3(origin), _scale)
	_changed_columns.resize(size.x * size.z)
	before = read_buffer(tool)
	after = new_buffer()
	after.copy_channel_from(before, SDF)
	return true


func new_buffer() -> VoxelBuffer:
	var buffer := VoxelBuffer.new()
	buffer.set_channel_depth(SDF, VoxelBuffer.DEPTH_16_BIT)
	buffer.create(size.x, size.y, size.z)
	return buffer


func read_buffer(tool: VoxelTool) -> VoxelBuffer:
	var buffer := new_buffer()
	tool.copy(origin, buffer, MASK, false)
	return buffer


func progress() -> float:
	return float(_column) / maxi(1, size.x * size.z)


## Pure private staging. The product calls this with a small frame budget so
## rotation, cancellation, and progress remain responsive even on large sites.
func advance(budget_usec: int) -> bool:
	var deadline := Time.get_ticks_usec() + budget_usec
	while _column < size.x * size.z:
		@warning_ignore("integer_division")
		var z := _column / size.x
		_apply_column(_column % size.x, z)
		_column += 1
		if Time.get_ticks_usec() >= deadline:
			break
	return _column == size.x * size.z


func _apply_column(x: int, z: int) -> void:
	var point := Vector2(_world_origin.x + x * _scale, _world_origin.z + z * _scale)
	if form.footprint_distance(point) > _scale:
		return
	var planes := form.column_planes(point)
	var previous := INF
	var current := INF
	var old_height := NAN
	var new_height := NAN
	for y in range(size.y - 1, -1, -1):
		var height := _world_origin.y + y * _scale
		var old := before.get_voxel_f(x, y, z, SDF)
		var value := old
		# The bounded sky and foundation shell must keep their sign/distance
		# smooth even underneath a tall wall. Only the interpolation halo needs
		# CSG above a ramp's surface or below a trench's floor.
		if form.ramp and height <= planes.y + _scale * 2.0:
			var top := height - planes.y
			value = minf(old, maxf(planes.x, top) / _scale)
		elif not form.ramp and height >= planes.y - _scale * 2.0:
			var cavity := maxf(planes.x, planes.y - height)
			value = maxf(old, -cavity / _scale)
		if not is_equal_approx(old, value):
			after.set_voxel_f(value, x, y, z, SDF)
			value = after.get_voxel_f(x, y, z, SDF)
			if value != old:
				_changed_columns[z * size.x + x] = 1
		if is_nan(old_height) and previous > 0 and old <= 0 and is_finite(previous):
			old_height = height - _scale * old / (previous - old)
		if is_nan(new_height) and current > 0 and value <= 0 and is_finite(current):
			new_height = height - _scale * value / (current - value)
		previous = old
		current = value
	if not is_finite(old_height) or not is_finite(new_height):
		return
	var change := absf(new_height - old_height)
	if change < _scale * 0.001:
		return
	heights[Vector2i(origin.x + x, origin.z + z)] = new_height
	if change > _largest_change:
		_largest_change = change
		probe = point


func touches_cell(coordinate: Vector3i) -> bool:
	var p := coordinate - origin
	if p.y < -1 or p.y >= size.y:
		return false
	for x in range(maxi(p.x, 0), mini(p.x + 2, size.x)):
		for z in range(maxi(p.z, 0), mini(p.z + 2, size.z)):
			if _changed_columns[z * size.x + x]:
				return true
	return false


## The bounding box of a diagonal trench also contains unworked ground.
## Merge the old footprint into today's data and preserve neighboring jobs.
func restore_buffer(tool: VoxelTool) -> VoxelBuffer:
	var current := read_buffer(tool)
	var actual := current.get_channel_as_byte_array(SDF)
	var built := after.get_channel_as_byte_array(SDF)
	if actual == built:
		return before
	for z in size.z:
		var row := z * size.x
		var x := 0
		while x < size.x:
			var begin := _changed_columns.find(1, row + x)
			if begin < 0 or begin >= row + size.x:
				break
			var end := _changed_columns.find(0, begin)
			if end < 0 or end > row + size.x:
				end = row + size.x
			var first_byte := begin * size.y * 2
			var end_byte := end * size.y * 2
			if actual.slice(first_byte, end_byte) != built.slice(first_byte, end_byte):
				return null
			var low := Vector3i(begin - row, 0, z)
			current.copy_channel_from_area(before, low, Vector3i(end - row, size.y, z + 1), low, SDF)
			x = end - row
	return current


## Rebase only existing sparse bucket-material entries at cells whose actual
## solid fraction was changed by construction. Fresh soil is read from SDF.
func occupied_change(coordinate: Vector3i) -> float:
	var base := coordinate - origin
	var fraction := 0.0
	for dx in 2:
		for dz in 2:
			for dy in 2:
				var p := base + Vector3i(dx, dy, dz)
				if p.x < 0 or p.y < 0 or p.z < 0 or p.x >= size.x or p.y >= size.y or p.z >= size.z:
					continue
				var a := clampf(0.5 - before.get_voxel_f(p.x, p.y, p.z, SDF), 0, 1)
				var b := clampf(0.5 - after.get_voxel_f(p.x, p.y, p.z, SDF), 0, 1)
				fraction += (b - a) * 0.125
	return fraction
