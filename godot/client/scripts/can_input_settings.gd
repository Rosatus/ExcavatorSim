extends VBoxContainer
## Input source and axis configuration for the equipment page.
var _status: Label
var _elapsed := 0.0

func _ready() -> void:
	name = "CanControllerSettings"
	var router := ControllerInputRouter.instance()
	if router == null:
		return
	var source := OptionButton.new()
	source.name = "InputSourceSelector"
	for text in ["自动切换（回中后接管）", "锁定键盘", "锁定普通手柄", "锁定 CAN 手柄"]:
		source.add_item("输入来源：" + text)
	var modes := ["auto", "keyboard", "gamepad", "can"]
	source.select(modes.find(router.source_mode))
	source.item_selected.connect(func(index: int) -> void: router.set_source_mode(modes[index]))
	add_child(source)
	var row := HBoxContainer.new()
	var caption := Label.new()
	caption.text = "CAN 轴死区"
	row.add_child(caption)
	var zone := SpinBox.new()
	zone.name = "CanDeadzone"
	zone.min_value = 0.01
	zone.max_value = 0.35
	zone.step = 0.01
	zone.value = router.deadzone
	zone.value_changed.connect(func(value: float) -> void:
		router.deadzone = value
		router.reset_arming()
		router.save_settings())
	row.add_child(zone)
	add_child(row)
	var labels := {"left_x": "左摇杆横向", "left_y": "左摇杆纵向", "right_x": "右摇杆横向", "right_y": "右摇杆纵向", "left_travel": "左履带", "right_travel": "右履带", "left_aux": "左滚轮", "right_aux": "右滚轮"}
	var reversals := HFlowContainer.new()
	for axis_name in labels:
		var checkbox := CheckButton.new()
		checkbox.text = labels[axis_name] + "反向"
		checkbox.name = "Reverse_" + axis_name
		checkbox.set_pressed_no_signal(router.reverse.get(axis_name, false))
		checkbox.toggled.connect(func(value: bool) -> void:
			router.reverse[axis_name] = value
			router.reset_arming()
			router.save_settings())
		reversals.add_child(checkbox)
	add_child(reversals)
	for axis_name in ["left_aux", "right_aux"]:
		var binding := OptionButton.new()
		binding.name = "AuxBinding_" + axis_name
		for function_name in ["倾斜", "旋转", "偏摆臂", "双节臂", "禁用"]:
			binding.add_item(labels[axis_name] + "默认：" + function_name)
		binding.select(ControllerInputRouter.AUX_FUNCTIONS.find(router.aux_bindings[axis_name]))
		binding.item_selected.connect(func(index: int) -> void:
			router.aux_bindings[axis_name] = ControllerInputRouter.AUX_FUNCTIONS[index]
			router.reset_arming()
			router.save_settings())
		add_child(binding)
	var note := preload("res://scripts/game_ui_theme.gd").caption("切换输入来源或轴向后，将操纵杆回中再接管。脚踏控制履带，滚轮功能随选择开关切换。")
	add_child(note)
	var details := Button.new()
	details.text = "查看实时输入"
	details.toggle_mode = true
	add_child(details)
	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.add_theme_font_size_override("font_size", 14)
	_status.hide()
	add_child(_status)
	details.toggled.connect(func(open: bool):
		_status.visible = open
		details.text = "收起实时输入" if open else "查看实时输入"
		if open: _refresh())

func _process(delta: float) -> void:
	if not is_instance_valid(_status) or not _status.is_visible_in_tree():
		return
	_elapsed += delta
	if _elapsed >= 0.2:
		_elapsed = 0.0
		_refresh()

func _refresh() -> void:
	var router := ControllerInputRouter.instance()
	if router == null or not is_instance_valid(_status):
		return
	var state := router.get_status_snapshot()
	_status.text = router.status_text()
	_status.text += "\n通道：%s · 过期：%s · 无效：%s" % [str(state.channel), str(state.stale), str(state.invalid)]
	var axis_text := PackedStringArray()
	for axis_name in state.axes:
		axis_text.append("%s %.2f" % [axis_name, state.axes[axis_name]])
	_status.text += "\n" + " / ".join(axis_text)
	_status.text += "\n开关（仅诊断，须结合过期/无效标记）：" + str(state.buttons)
