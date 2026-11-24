extends RefCounted
## Presentation only. All distances and states come from the fence owner.
const KEYS := ["angle", "side", "high", "deep"]
const TITLES := {"angle": "回转角度", "side": "前墙", "high": "上墙", "deep": "下墙 · 属具"}
const RAW := {"angle": "angular_margin_deg", "side": "front_distance_m", "high": "upper_margin_m", "deep": "lower_margin_m"}
const SAFE := Color("76ddbc")
const NEAR := Color("f4cb70")
const CONTACT := Color("ff9b63")
const BREACH := Color("ff737d")
const INVALID := Color("bca8db")
const MUTED := Color("899ca9")
const PREVIEW := Color("c7a0ff")
const FOCUS := Color("a3d9f5")
const PAPER := Color("e9f1f4")

static func color(state: String) -> Color:
	return {"安全": SAFE, "接近": NEAR, "触界": CONTACT, "越界": BREACH, "无效": INVALID, "未设置": INVALID}.get(state, MUTED)

static func formatted(value: float, degrees: bool = false) -> String:
	if not is_finite(value):
		return "—"
	# Avoid a negative zero while preserving real negative (penetration) values.
	if absf(value) < (0.05 if degrees else 0.0005):
		value = 0.0
	return ("%.1f°" if degrees else "%.3f m") % value

static func configured(key: String, config: Dictionary) -> bool:
	if key == "angle":
		return absf(fposmod(float(config.angle_end) - float(config.angle_start), 360.0)) > 0.00001
	return bool(config.get("wall_valid" if key == "side" else key + "_valid", false))

static func state(key: String, config: Dictionary, reading: Dictionary) -> String:
	if not configured(key, config):
		return "未设置"
	if not bool(config[key + "_on"]):
		return "关闭"
	if not bool(reading.get("valid", false)) and not is_finite(float(reading.get(RAW[key], NAN))):
		return "无效"
	return String(reading.get("boundary_states", {}).get(key, "无效"))

static func summary(config: Dictionary, reading: Dictionary, enabled: bool) -> Dictionary:
	var alerts: Array = []
	var worst := 0
	var worst_state := "安全"
	var count := 0
	for key in KEYS:
		if not config[key + "_on"]:
			continue
		count += 1
		var current := state(key, config, reading)
		var rank: int = {"安全": 0, "接近": 1, "触界": 2, "越界": 3, "未设置": 4, "无效": 4}.get(current, 0)
		if rank > 0:
			alerts.append({"text": TITLES[key] + " " + current, "rank": rank})
		if rank > worst:
			worst = rank
			worst_state = current
	var title := "保护已关闭"
	if enabled:
		title = "保护中 · " + worst_state if reading.get("valid", false) else "保护异常 · 数据无效"
	alerts.sort_custom(func(a: Dictionary, b: Dictionary): return a.rank > b.rank)
	var names: Array[String] = []
	for alert in alerts: names.append(alert.text)
	return {"title": title, "color": (color(worst_state) if reading.get("valid", false) else INVALID) if enabled else MUTED,
		"detail": " / ".join(names) if not names.is_empty() else ("%d 项限制已选择" % count if count > 0 else "先设置边界，再打开对应限制"), "count": count}
