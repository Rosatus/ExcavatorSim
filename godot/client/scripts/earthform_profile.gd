extends RefCounted

## A straight, horizontal design axis in world X/Z. Width is perpendicular to
## the axis; all distances are metres and ratios express 1 vertical : N horizontal.
var ramp := false
var start := Vector2.ZERO
var direction := Vector2.RIGHT
var datum := 0.0
var run := 6.0
var width := 1.0
var depth := 1.0
var ratio := 1.0
var left_angle := 45.0
var right_angle := 45.0
var grade_percent := 0.0
var drawn := false
# Coordinates in metres, relative to the left rim or the toe.
var knots := PackedVector2Array()
var allowance := 0.0


func copy_profile() -> RefCounted:
	var p = get_script().new()
	p.ramp = ramp
	p.start = start
	p.direction = direction
	p.datum = datum
	p.run = run
	p.width = width
	p.depth = depth
	p.ratio = ratio
	p.left_angle = left_angle
	p.right_angle = right_angle
	p.grade_percent = grade_percent
	p.drawn = drawn
	p.knots = knots.duplicate()
	p.allowance = allowance
	return p


func end_point() -> Vector2:
	return start + direction * run


func rise() -> float:
	if drawn and ramp and not knots.is_empty():
		return knots[-1].y
	return run / ratio if ramp and ratio > 0.0 else 0.0


func slope_length() -> float:
	if drawn and ramp:
		var total := 0.0
		for i in range(1, knots.size()):
			total += knots[i].distance_to(knots[i-1])
		return total
	return Vector2(run, rise()).length()


func set_slope_length(metres: float) -> void:
	run = metres * ratio / sqrt(1.0 + ratio * ratio)


func mouth_width() -> float:
	if drawn and not ramp:
		return knots[-1].x if knots.size() > 1 else 0.0
	return width if ramp else width + wall_run(left_angle) + wall_run(right_angle)


func wall_run(angle: float) -> float:
	return 0.0 if angle == 90.0 else depth / tan(deg_to_rad(angle))


func local_height(x: float) -> float:
	if knots.is_empty():
		return 0.0
	for i in range(1, knots.size()):
		var a := knots[i-1]
		var b := knots[i]
		if x <= b.x and b.x > a.x:
			return lerpf(a.y, b.y, clampf((x-a.x)/(b.x-a.x), 0, 1))
	return knots[-1].y


func update_drawn_dimensions() -> void:
	if ramp:
		run = knots[-1].x if knots.size() > 1 else 0.0
	else:
		depth = 0.0
		for p in knots:
			depth = maxf(depth, -p.y)


func section_offset(along: float) -> float:
	return 0.0 if ramp else along * grade_percent / 100.0


func corners() -> PackedVector2Array:
	var side := direction.orthogonal() * mouth_width() * 0.5
	return PackedVector2Array([start - side, end_point() - side, end_point() + side, start + side])


func footprint_distance(point: Vector2) -> float:
	var relative := point - start
	var along := relative.dot(direction)
	var across := absf(relative.dot(direction.orthogonal()))
	return Vector2(maxf(0.0, maxf(-along, along - run)), maxf(0.0, across - mouth_width() * 0.5)).length()


func stock_at(along: float, across: float) -> float:
	if allowance <= 0 or run <= 0.0:
		return 0.0
	var u := clampf(along / run, 0.0, 1.0)
	var height := rise() if ramp else depth
	var variation := 0.76 + 0.24 * cos(3.0 * TAU * u + (absf(across) * 1.7 if ramp else 0.0))
	var stock := minf(allowance, minf(width * 0.24, height * 0.35)) * sin(PI * u) * variation
	if ramp:
		stock *= clampf((width * 0.5 - absf(across)) / maxf(width * 0.2, 0.001), 0.0, 1.0)
	return stock


## Cross sections of the same planes used for the voxel boolean. X is
## cross-axis distance, Y absolute elevation. Used by both editor views.
func formed_section(u: float) -> PackedVector2Array:
	var along := u * run
	if ramp:
		var profile := PackedVector2Array()
		for fraction in [-0.5, -0.3, 0.0, 0.3, 0.5]:
			var across: float = fraction * width
			profile.append(Vector2(across, datum + (local_height(along) if drawn else u * rise()) + stock_at(along, across)))
		return profile
	var stock := stock_at(along, 0.0)
	var half := mouth_width() * 0.5
	var level := datum + section_offset(along)
	if drawn:
		var section := PackedVector2Array()
		for p in knots:
			section.append(Vector2(p.x - half, level + minf(0, p.y + stock)))
		return section
	var left := -half + wall_run(left_angle)
	var right := half - wall_run(right_angle)
	return PackedVector2Array([Vector2(-half + stock, level), Vector2(left + stock * (1-wall_run(left_angle)/maxf(depth,0.001)), level-depth+stock), Vector2(right - stock * (1-wall_run(right_angle)/maxf(depth,0.001)), level-depth+stock), Vector2(half-stock, level)])



## Each group contains equivalent placements for one design dimension.
## Points are in world metres. Finishing stock never changes the design.
func ruler_groups() -> Array[PackedVector3Array]:
	var groups: Array[PackedVector3Array] = []
	if ramp:
		var path := knots if drawn else PackedVector2Array([Vector2.ZERO, Vector2(run, rise())])
		groups.append(PackedVector3Array([_design_point(0, -width/2, 0), _design_point(0, width/2, 0)]))
		for i in range(1, path.size()):
			var edges := PackedVector3Array()
			for side: float in [-width/2, width/2]:
				edges.append(_design_point(path[i-1].x, side, path[i-1].y))
				edges.append(_design_point(path[i].x, side, path[i].y))
			groups.append(edges)
		var crest := PackedVector3Array()
		for side: float in [-width/2, width/2]:
			crest.append(_design_point(run, side, 0))
			crest.append(_design_point(run, side, rise()))
		groups.append(crest)
	else:
		var design := copy_profile() as RefCounted
		design.allowance = 0
		var section: PackedVector2Array = design.formed_section(0)
		for i in range(1, section.size()):
			var edges := PackedVector3Array()
			for along: float in [0.0, run]:
				for p in [section[i-1], section[i]]:
					edges.append(_design_point(along, p.x, p.y-datum+section_offset(along)))
			groups.append(edges)
		var rims := PackedVector3Array()
		for side: float in [-mouth_width()/2, mouth_width()/2]:
			rims.append(_design_point(0, side, 0))
			rims.append(_design_point(run, side, section_offset(run)))
		groups.append(rims)
		var opening := PackedVector3Array()
		for along: float in [0.0, run]:
			opening.append(_design_point(along, -mouth_width()/2, section_offset(along)))
			opening.append(_design_point(along, mouth_width()/2, section_offset(along)))
		groups.append(opening)
	return groups


func _design_point(along: float, across: float, relative_height: float) -> Vector3:
	var xz := start + direction*along + direction.orthogonal()*across
	return Vector3(xz.x, datum+relative_height, xz.y)


func accepts_segment(a: Vector2, b: Vector2) -> bool:
	if not b.is_finite() or b == a:
		return false
	if ramp:
		return b.x > a.x and b.y >= a.y
	return b.x >= a.x and b.y <= 0


func dimension_problem(voxel: float) -> String:
	if drawn:
		if knots.size() < (2 if ramp else 3) or knots[0] != Vector2.ZERO:
			return "请在剖面中完成选点"
		for i in range(1, knots.size()):
			var p := knots[i]
			if not accepts_segment(knots[i-1], p):
				return "剖面点须向右推进，坡面可逐段上升或水平"
		if not ramp and (knots[-1].y != 0 or mouth_width() < 2*voxel):
			return "请将右沟口落在地面线上，沟口至少宽两个体素"
		if ramp and rise() < voxel:
			return "坡顶至少高出坡脚一个体素"
	if not ramp and (not is_finite(left_angle) or not is_finite(right_angle) or not is_finite(grade_percent) or minf(left_angle,right_angle) <= 0 or maxf(left_angle,right_angle) > 90):
		return "沟壁角须大于 0° 且至多 90°，纵坡须为有效数值"
	if not is_finite(run) or not is_finite(width) or not is_finite(depth) or not is_finite(ratio) or not is_finite(allowance):
		return "请输入有效尺寸"
	if ramp and ratio <= 0:
		return "坡比 1∶N 的 N 须大于 0"
	if ratio < 0 or allowance < 0:
		return "边坡比和精修余土须大于或等于 0"
	var minimum_run := 2.0 * voxel
	if run < minimum_run:
		if ramp:
			var face_length := minimum_run * sqrt(1.0 + 1.0 / (ratio * ratio))
			return "当前坡比下，坡面长至少需要 %s m" % _minimum_text(face_length)
		return "沟长至少需要 %s m，可拉远终点或输入长度" % _minimum_text(minimum_run)
	if (ramp or not drawn) and width < 2.0 * voxel:
		return "%s至少需要 %s m" % ["坡宽" if ramp else "沟底宽", _minimum_text(2.0 * voxel)]
	if not ramp and depth < voxel:
		return "沟深至少需要 %s m" % _minimum_text(voxel)
	return ""


func _minimum_text(metres: float) -> String:
	# Input accepts centimetres. Rounding 0.125 m down would recommend a rejected value.
	return "%.2f" % (ceilf(metres * 100.0) / 100.0)


func problem(bounds: AABB, voxel: float, machine: Vector2, support_radius: float) -> String:
	var sizes := dimension_problem(voxel)
	if not sizes.is_empty():
		return sizes
	if not start.is_finite() or not direction.is_normalized() or not is_finite(datum):
		return "请在可挖区内选择能测到地表的起点"
	var safe := bounds.grow(-voxel)
	for p in corners():
		if p.x < safe.position.x or p.x >= safe.end.x or p.y < safe.position.z or p.y >= safe.end.z:
			return "轮廓超出可挖区，请移回标线内或缩短尺寸"
	if datum + maxf(rise(), section_offset(run)) + (allowance if ramp else 0.0) >= safe.end.y:
		return "坡顶超过土层上限，可缩短坡长或放缓坡比"
	if datum + minf(0, section_offset(run)) - (0.0 if ramp else depth) <= safe.position.y:
		return "沟底超过可挖深度，可减小沟深"
	if support_radius > 0 and footprint_distance(machine) <= support_radius + voxel:
		return "轮廓占用车身支承区，请移动端点或先移车"
	return ""


## Values that stay constant down one voxel column. Wall/bottom planes meet
## at the exact nominal width. A vertical wall also retains finishing stock.
func column_planes(point: Vector2) -> Vector3:
	var offset := point - start
	var along := offset.dot(direction)
	var across := offset.dot(direction.orthogonal())
	var half := mouth_width() * 0.5
	var edge := maxf(-along, along-run)
	var stock := stock_at(along, across)
	if ramp:
		var h := local_height(along) if drawn else clampf(along,0,run)/ratio
		return Vector3(maxf(edge,absf(across)-half), datum+h+stock, 0)
	var x := across + half
	var level := datum + section_offset(clampf(along,0,run))
	if drawn:
		return Vector3(maxf(edge,absf(across)-half), level+minf(0, local_height(x)+stock), 0)
	var left := wall_run(left_angle)
	var right := wall_run(right_angle)
	var h := -depth + stock
	if left > 0:
		h = maxf(h, (stock-x)*depth/left)
	if right > 0:
		h = maxf(h, (stock+x-2*half)*depth/right)
	return Vector3(maxf(edge, absf(across)-half+stock), level+h, 0)
