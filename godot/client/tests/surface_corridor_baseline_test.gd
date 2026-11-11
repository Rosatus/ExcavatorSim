extends SceneTree

var failures: Array[String] = []


func _init() -> void:
	call_deferred("run")


func check(value: bool, description: String) -> void:
	if not value:
		failures.append(description)


func make_job(origin: Vector3, destination: Vector3) -> SurfaceJobExecutor:
	var job := SurfaceJobExecutor.new()
	job._footprint = 1.0
	job._previous_position = origin
	job.stations = [{"position": destination}]
	job.station_index = 0
	return job


func run() -> void:
	var job := make_job(Vector3.ZERO, Vector3.BACK)
	job.safety_height = func(p: Vector2) -> float: return 0.1 * (p.x + 1.0)
	check(job._capture_corridor(Vector3.ZERO), "20 cm cross slope is admissible")
	check(job._corridor_safe(), "unchanged cross slope keeps its per-point baseline")
	job.safety_height = func(p: Vector2) -> float:
		return 0.0 if p.x > 0.25 else 0.1 * (p.x + 1.0)
	check(not job._corridor_safe(), "20 cm high-side loss cannot hide against the low-side baseline")
	job.safety_height = func(p: Vector2) -> float:
		return 0.1 * (p.x + 1.0) + (0.2 if p.x < -0.25 else 0.0)
	check(not job._corridor_safe(), "20 cm local deposit invalidates support too")
	job.safety_height = func(p: Vector2) -> float: return NAN if p.x > 0.5 else 0.0
	check(not job._corridor_safe(), "missing current side measurement fails closed")
	check(not job._capture_corridor(Vector3.ZERO), "missing initial measurement rejects admission")
	job.safety_height = func(_p: Vector2) -> float: return 1.0
	check(job._capture_corridor(Vector3.ZERO) and job._corridor_safe(), "recapture replaces every previous baseline")
	job.stations[0].position = Vector3(0, 0, 4)
	check(not job._corridor_safe(), "uncaptured support is rejected even on level ground")
	job = make_job(Vector3.ZERO, Vector3.BACK)
	job.safety_height = func(p: Vector2) -> float: return 0.2 * p.x
	check(not job._capture_corridor(Vector3.ZERO), "initial height range over 25 cm is still rejected")
	check_two_sided_route()
	check_moving_sample_phase()
	check_tracking_margin()
	check_margin_support_damage()
	for failure in failures:
		push_error(failure)
	print("SURFACE_CORRIDOR_BASELINE ", "PASS" if failures.is_empty() else "FAIL")
	quit(0 if failures.is_empty() else 1)


func check_two_sided_route() -> void:
	var job := make_job(Vector3.ZERO, Vector3(0, 0, 2))
	job.stations.append({"position": Vector3(0, 0, -1)})
	job.safety_height = func(p: Vector2) -> float: return NAN if p.y < -1.5 else 0.0
	check(not job._capture_corridor(Vector3.ZERO), "initial admission measures the retreat beyond the starting pose")
	job.safety_height = func(_p: Vector2) -> float: return 0.0
	check(job._capture_corridor(Vector3.ZERO), "advance and retreat have a complete initial baseline")
	job.station_index = 1
	job._previous_position = Vector3(0, 0, 2)
	check(job._corridor_safe(), "transfer from advanced parking to opposite-side parking is covered")
	job.safety_height = func(p: Vector2) -> float: return -0.2 if p.y < -1.5 else 0.0
	check(not job._corridor_safe(), "20 cm rear support loss blocks the planned retreat")
	job._previous_position = Vector3.ZERO
	job.safety_height = func(p: Vector2) -> float: return -1.0 if p.y > 1.5 else 0.0
	check(job._corridor_safe(), "vacated forward support may change after it leaves the current corridor")


func check_moving_sample_phase() -> void:
	# A translated diagonal changes which snapped edge cells are requested as
	# the runtime resamples the shorter remaining segment. Baseline capture must
	# cover those cells without extending the lateral support radius.
	for sign in [-1.0, 1.0]:
		var origin: Vector3 = Vector3(0.03, 0, 0.1) * sign
		var destination: Vector3 = Vector3(2.5, 0, 2.2) * sign
		var job := make_job(origin, destination)
		job.safety_height = func(p: Vector2) -> float: return 0.02 * p.x
		check(job._capture_corridor(origin), "translated diagonal corridor admitted")
		for step in 101:
			job._previous_position = origin.lerp(destination, float(step) / 100.0)
			if not job._corridor_safe():
				check(false, "unchanged diagonal support remains captured at step %d sign %.0f" % [step, sign])
				break


func check_tracking_margin() -> void:
	# Cross a world-grid rounding boundary after only 2 cm of physical drift.
	# Include signed coordinates, both sides, and the full 6 cm arrival window.
	for sign in [-1.0, 1.0]:
		var origin: Vector3 = Vector3(0.12, 0, 0.1) * sign
		var destination: Vector3 = Vector3(0.12, 0, 1.1) * sign
		var job := make_job(origin, destination)
		job.safety_height = func(_p: Vector2) -> float: return 0.0
		check(job._capture_corridor(origin), "flat drift corridor admitted")
		for offset in [-0.06, -0.02, 0.0, 0.02, 0.06]:
			job._previous_position = origin + Vector3(offset, 0, 0.2 * sign)
			check(job._corridor_safe(), "bounded lateral drift has an initial baseline")
		job._previous_position = destination + Vector3(0, 0, 0.06 * sign)
		check(job._corridor_safe(), "6 cm overshoot at arrival retains support baseline")
		job._previous_position = destination + Vector3(0.06 * sign, 0, 0)
		check(job._corridor_safe(), "6 cm lateral arrival retains support baseline")
		job._previous_position = origin + Vector3(0.5, 0, 0.2 * sign)
		check(not job._corridor_safe(), "support outside captured band still fails closed")
	# A moving diagonal changes sampling phase as well as lateral position.
	for sign in [-1.0, 1.0]:
		var origin: Vector3 = Vector3(0.125, 0, -0.125) * sign
		var destination: Vector3 = Vector3(2.5, 0, 2.2) * sign
		var job := make_job(origin, destination)
		job.safety_height = func(_p: Vector2) -> float: return 0.0
		check(job._capture_corridor(origin), "half-grid diagonal admitted")
		for step in 26:
			for x in [-0.06, 0.0, 0.06]:
				for z in [-0.06, 0.0, 0.06]:
					job._previous_position = origin.lerp(destination, float(step) / 25.0) + Vector3(x, 0, z)
					check(job._corridor_safe(), "diagonal drift and endpoint offsets remain covered")


func check_margin_support_damage() -> void:
	var origin := Vector3(0.12, 0, 0.1)
	var destination := Vector3(0.12, 0, 1.1)
	var job := make_job(origin, destination)
	job.safety_height = func(p: Vector2) -> float: return NAN if p.x > 1.0 else 0.0
	check(not job._capture_corridor(origin), "missing initial margin support rejects admission")
	job.safety_height = func(_p: Vector2) -> float: return 0.0
	check(job._capture_corridor(origin), "measured margin support admits corridor")
	job._previous_position = origin + Vector3(0.02, 0, 0.2)
	job.safety_height = func(p: Vector2) -> float: return -0.2 if p.x > 1.0 else 0.0
	check(not job._corridor_safe(), "20 cm pit under drifted edge rejects transfer")
	job.safety_height = func(p: Vector2) -> float: return NAN if p.x > 1.0 else 0.0
	check(not job._corridor_safe(), "missing current margin support rejects transfer")
