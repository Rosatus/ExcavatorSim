extends RefCounted
## x/y/z are upper/lower/front metres; w is angular clearance in degrees.
const EPS := 0.00001
const CONTACT_M := 0.002
const ANGLE_EPS := 0.00001
const CONTACT_DEG := 0.01
const KEYS := ["high", "deep", "side", "angle"]

static func defaults() -> Dictionary:
	return {"version": 2, "block": false, "show": true, "warning": 0.3,
		"angle_warning": 5.0, "high_on": false, "deep_on": false,
		"side_on": false, "angle_on": false, "high": 0.0, "deep": 0.0,
		"high_valid": false, "deep_valid": false, "angle_start": 330.0,
		"angle_end": 30.0, "wall_valid": false, "wall_point": Vector3.ZERO,
		"wall_normal": Vector3.FORWARD}

static func clockwise(direction: Vector3, forward: Vector3, up: Vector3) -> float:
	var ray := direction - up * direction.dot(up)
	var f := forward - up * forward.dot(up)
	if ray.length_squared() < 0.00000001 or f.length_squared() < 0.00000001:
		return NAN
	return fposmod(rad_to_deg(atan2(ray.dot(f.normalized().cross(up)), ray.dot(f.normalized()))), 360.0)

static func angular_clearance(angle: float, start: float, end: float) -> float:
	var span := fposmod(end - start, 360.0)
	if not is_finite(angle) or span < ANGLE_EPS:
		return -INF
	var relative := fposmod(angle - start, 360.0)
	return minf(relative, span - relative) if relative <= span else -minf(relative - span, 360.0 - relative)

static func furthest(points: PackedVector3Array, origin: Vector3, up: Vector3) -> Dictionary:
	var result := {}
	var largest := -1.0
	# Stable mesh/vertex order resolves equal extrema deterministically.
	for p in points:
		var offset := p - origin
		var flat := offset - up * offset.dot(up)
		if flat.length_squared() > largest:
			largest = flat.length_squared()
			result = {"point": p, "direction": flat}
	return result

static func measure(points: PackedVector3Array, bucket: PackedVector3Array, datum: Transform3D, bottom: Vector3, forward: Vector3, config: Dictionary) -> Dictionary:
	var result := {"valid": true, "reason": "", "angle_deg": NAN,
		"high_m": NAN, "deep_m": NAN, "front_angle_deg": NAN,
		"clearances": Vector4(INF, INF, INF, INF), "boundaries": config.duplicate(true)}
	var high := -INF
	var low := INF
	var side := INF
	for p in points:
		high = maxf(high, p.y)
		side = minf(side, -(p - Vector3(config.wall_point)).dot(Vector3(config.wall_normal)))
	for p in bucket:
		low = minf(low, p.y)
	result.high_m = high - bottom.y if is_finite(high) else NAN
	result.deep_m = low - bottom.y if is_finite(low) else NAN
	result.front_distance_m = side if config.wall_valid and not points.is_empty() else NAN
	result.upper_margin_m = float(config.high) - high if config.high_valid and is_finite(high) else NAN
	result.lower_margin_m = low - float(config.deep) if config.deep_valid and is_finite(low) else NAN
	var extreme := furthest(points, datum.origin, datum.basis.y)
	if not extreme.is_empty():
		result.angle_deg = clockwise(extreme.direction, forward, datum.basis.y)
	result.angular_margin_deg = angular_clearance(result.angle_deg, config.angle_start, config.angle_end)
	if config.wall_valid:
		var wall_angle := clockwise(config.wall_normal, forward, datum.basis.y)
		result.front_angle_deg = wrapf(wall_angle, -180.0, 180.0) if is_finite(wall_angle) else NAN
	var c: Vector4 = result.clearances
	if config.high_on:
		c.x = float(config.high) - high if config.high_valid and is_finite(high) else -INF
	if config.deep_on:
		c.y = low - float(config.deep) if config.deep_valid and is_finite(low) else -INF
	if config.side_on:
		c.z = side if config.wall_valid and not points.is_empty() else -INF
	if config.angle_on:
		c.w = angular_clearance(result.angle_deg, config.angle_start, config.angle_end)
	for i in 4:
		if c[i] == -INF or is_nan(c[i]):
			result.valid = false
			result.reason += ["上墙未设置或全轮廓不可用；", "下墙未设置或属具不可用；", "前墙未设置或全轮廓不可用；", "角度区间或投影方向无效；"][i]
	result.clearances = c
	return result

static func permitted(before: Vector4, after: Vector4) -> bool:
	for i in 4:
		if is_nan(after[i]) or after[i] == -INF or after[i] < minf(before[i], -(ANGLE_EPS if i == 3 else EPS)):
			return false
	return true

static func severity(clearances: Vector4, config: Dictionary) -> int:
	var level := 0
	for i in 4:
		var contact := CONTACT_DEG if i == 3 else CONTACT_M
		var warning := float(config.angle_warning) if i == 3 else float(config.warning)
		if clearances[i] < -contact:
			level = maxi(level, 3)
		elif clearances[i] <= contact:
			level = maxi(level, 2)
		elif clearances[i] <= warning:
			level = maxi(level, 1)
	return level

static func wall(point: Vector3, normal: Vector3, origin: Vector3) -> Dictionary:
	if not point.is_finite() or not normal.is_finite() or normal.length() < 0.001:
		return {"error": "无法确定墙面法向"}
	var n := normal.normalized()
	var side := (origin - point).dot(n)
	if absf(side) < CONTACT_M:
		return {"error": "回转中心位于墙面上，无法确定安全侧"}
	if side > 0:
		n = -n
	return {"wall_point": point, "wall_normal": n, "wall_valid": true}
