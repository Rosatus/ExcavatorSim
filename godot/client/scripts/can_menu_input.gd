extends RefCounted
## UI-only edges, independent of motion ownership and SceneTree pause.
const CURSOR_DEADZONE := 0.25
var _session := ""
var _released := {"remote_mode": false, "horn": false}
var _centered := false
var _open := false
var _map_cursor := false
var _cursor_moving := false

func reset() -> void:
	_released = {"remote_mode": false, "horn": false}
	_centered = false
	_cursor_moving = false

func sample(status: Dictionary, focused: bool, menu_open: bool, map_cursor: bool = false) -> Dictionary:
	var result := {"toggle": false, "accept": false, "direction": Vector2i.ZERO, "cursor_axis": Vector2.ZERO, "cursor_started": false}
	var session := str(status.get("session", ""))
	if session != _session:
		reset()
		_session = session
	if map_cursor != _map_cursor:
		_centered = false
		_cursor_moving = false
		_map_cursor = map_cursor
	if menu_open != _open:
		_centered = false
		_released.horn = false
		_open = menu_open
	if not focused or not status.get("enabled", false) or not status.get("connected", false):
		reset()
		return result
	for name in ["remote_mode", "horn"]:
		if not _valid(status, name, "buttons"):
			_released[name] = false
			continue
		var pressed: bool = status.buttons[name]
		if not pressed:
			_released[name] = true
		elif _released[name]:
			_released[name] = false
			if name == "remote_mode":
				result.toggle = true
			elif menu_open:
				result.accept = true
	if not menu_open or not _valid(status, "left_x", "axes") or not _valid(status, "left_y", "axes"):
		_centered = false
		_cursor_moving = false
		return result
	# Protocol positive X=left, positive Y=backward (screen down).
	var axis := Vector2(-float(status.axes.left_x), float(status.axes.left_y))
	if map_cursor:
		if axis.length() <= CURSOR_DEADZONE:
			_centered = true
			_cursor_moving = false
		elif _centered:
			result.cursor_axis = axis.limit_length()
			result.cursor_started = not _cursor_moving
			_cursor_moving = true
	elif maxf(absf(axis.x), absf(axis.y)) < 0.3:
		_centered = true
	elif _centered and maxf(absf(axis.x), absf(axis.y)) >= 0.5:
		_centered = false
		result.direction = Vector2i(int(signf(axis.x)), 0) if absf(axis.x) > absf(axis.y) else Vector2i(0, int(signf(axis.y)))
	return result

func _valid(status: Dictionary, name: String, table: String) -> bool:
	return status.get(table, {}).has(name) and not status.get("stale", []).has(name) and not status.get("invalid", []).has(name)
