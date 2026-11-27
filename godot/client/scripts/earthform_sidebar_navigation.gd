extends RefCounted

## The survey sidebar uses the actual widgets, including their disabled state,
## numeric bounds and button callbacks. No steering or global input is sent.
const STEPS := [1.0, 0.1, 0.01]
var active := false
var selected: Control
var _rows: Array = []
var _step_index: Dictionary = {}


func configure(rows: Array, length_field: SpinBox) -> void:
	_rows = rows
	_step_index[length_field] = 0


func close() -> void:
	active = false
	if is_instance_valid(selected):
		var owner := selected.get_viewport().gui_get_focus_owner()
		if owner == selected or (owner != null and selected.is_ancestor_of(owner)):
			owner.release_focus()


func select(item: Control) -> bool:
	if not _available(item):
		return false
	selected = item
	if item is SpinBox:
		item.get_line_edit().grab_focus()
	else:
		item.grab_focus()
	return true


func move(direction: Vector2i) -> void:
	var row := _row_of(selected)
	if row < 0 or direction == Vector2i.ZERO:
		return
	if direction.y != 0:
		for offset in range(1, _rows.size() + 1):
			var group: Array = _rows[wrapi(row + offset * direction.y, 0, _rows.size())]
			var candidate: Control = null
			for item: Control in group:
				if _available(item):
					if candidate == null or (item is BaseButton and item.button_pressed):
						candidate = item
			if candidate != null:
				select(candidate)
				return
	elif selected is SpinBox and _available(selected):
		var spin := selected as SpinBox
		spin.value += direction.x * step_value()
	else:
		var group: Array = _rows[row]
		for offset in range(1, group.size() + 1):
			var item: Control = group[wrapi(group.find(selected) + offset * direction.x, 0, group.size())]
			if _available(item):
				select(item)
				return


func accept() -> void:
	if not _available(selected):
		return
	if selected is SpinBox:
		_step_index[selected] = (int(_step_index.get(selected, 1)) + 1) % STEPS.size()
	elif selected is BaseButton:
		var button := selected as BaseButton
		if button.toggle_mode:
			button.button_pressed = not button.button_pressed
		button.pressed.emit()


func step_value() -> float:
	return STEPS[int(_step_index.get(selected, 1))]


func _row_of(item: Control) -> int:
	for i in _rows.size():
		for member: Control in _rows[i]:
			if member == item:
				return i
	return -1


func _available(item: Control) -> bool:
	if not is_instance_valid(item) or not item.is_visible_in_tree():
		return false
	if item is BaseButton:
		return not item.disabled
	return item is SpinBox and item.editable
