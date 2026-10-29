extends RefCounted
## Signed clearance is positive inside. All points are world-space metres.
## Convex boundary tests on mesh-local boxes conservatively contain each mesh.
const EPS := 0.00001
const CONTACT_M := 0.002

static func defaults() -> Dictionary:
	return {"scheme": 0, "block": false, "show": true, "warning": 0.3,
		"high_on": true, "deep_on": true, "side_on": true,
		"high": 6.0, "deep": 4.0, "radius": 8.0, "vertical": 0,
		"wall_valid": false, "wall_point": Vector3.ZERO, "wall_normal": Vector3.FORWARD}

static func clearance(points: PackedVector3Array, origin: Vector3, up: Vector3, config: Dictionary) -> Vector3:
	var result := Vector3(INF, INF, INF)
	for point in points:
		var offset := point - origin
		var height := offset.dot(up)
		if config.high_on:
			result.x = minf(result.x, float(config.high) - height)
		if config.deep_on:
			result.y = minf(result.y, float(config.deep) + height)
		if config.side_on:
			var side := float(config.radius) - (offset - up * height).length()
			if int(config.scheme) == 1:
				side = -(point - Vector3(config.wall_point)).dot(Vector3(config.wall_normal)) if config.wall_valid else INF
			result.z = minf(result.z, side)
	return result

static func permitted(before: Vector3, after: Vector3) -> bool:
	for i in 3:
		# Initially outside: never worsen any violated boundary or add a new one.
		# Tolerance is an absolute boundary allowance, never a per-tick
		# allowance that could accumulate into slow motion through a wall.
		if after[i] < minf(before[i], -EPS):
			return false
	return true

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

static func two_point_wall(a: Vector3, b: Vector3, vertical: Vector3, origin: Vector3) -> Dictionary:
	var line := b - a
	if line.length() < 0.02 or line.normalized().cross(vertical).length() < 0.01:
		return {"error": "两点重合或连线接近所选竖向，请重新采样"}
	return wall(a, line.cross(vertical), origin)

static func extremities(points: PackedVector3Array, origin: Vector3, up: Vector3) -> Dictionary:
	var result := {"high": -INF, "deep": -INF, "radius": 0.0}
	for p in points:
		var offset := p - origin
		var h := offset.dot(up)
		for key in ["high", "deep", "radius"]:
			var value: float = h if key == "high" else (-h if key == "deep" else (offset - up * h).length())
			if value > float(result[key]):
				result[key] = value
				result[key + "_point"] = p
	return result
