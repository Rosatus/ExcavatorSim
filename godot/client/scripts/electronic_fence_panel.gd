extends VBoxContainer
## Settings content hosted by the non-modal fence dashboard.
var fence: Node
var status: Label
var values := {}
var enable_toggle: CheckButton

func _ready() -> void:
	fence = get_tree().get_first_node_in_group("electronic_fence")
	if fence == null:
		return
	var title := Label.new()
	title.text = "电子围墙 · 动臂至属具"
	add_child(title)
	var toggle := CheckButton.new()
	enable_toggle = toggle
	toggle.text = "启用电子围墙"
	toggle.button_pressed = fence.enabled
	toggle.toggled.connect(func(value: bool):
		if not fence.set_enabled(value):
			toggle.set_pressed_no_signal(false))
	add_child(toggle)
	choice("方案", "scheme", ["2D 圆柱围墙", "3D 固定平面墙"])
	check("预警并阻止越界（关闭则仅预警）", "block")
	check("显示围墙（关闭仍保护）", "show")
	for item in [["high", "限高", "high_on"], ["deep", "限深", "deep_on"], ["radius", "限远／平面墙", "side_on"]]:
		check(item[1], item[2])
		number(item[1] + "距离（米，限远仅 2D）", item[0], 100.0)
		var key: String = item[0]
		button("以当前外形设置" + item[1], func():
			fence.capture_limit(key)
			values[key].set_value_no_signal(float(fence.config[key])))
	number("预警距离（米）", "warning", 10.0)
	choice("3D 建墙竖向", "vertical", ["世界竖直", "设置时底盘法向"])
	button("正对墙：采样并预览", func(): fence.sample_wall(false))
	button("两点法：采样第一／第二点", func(): fence.sample_wall(true))
	button("确认预览墙面", func(): fence.confirm_wall())
	button("取消采样／预览", func():
		fence.first_sample.clear()
		fence.draft_wall.clear()
		fence.markers.clear())
	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(status)

func _process(_delta: float) -> void:
	if status != null and fence != null:
		enable_toggle.set_pressed_no_signal(fence.enabled)
		status.text = fence.runtime_message + "\n" + fence.message + "\n2D 随底盘；3D 侧墙固定于世界。高深始终沿底盘法向。\n两点取样期间请保持底盘不动。淡紫色为待确认墙面。"

func check(title: String, key: String) -> void:
	var widget := CheckButton.new()
	widget.text = title
	widget.button_pressed = bool(fence.config[key])
	widget.toggled.connect(func(value: bool):
		fence.config[key] = value
		if key == "side_on" and value and fence.enabled and not fence.set_enabled(true):
			fence.config[key] = false
			widget.set_pressed_no_signal(false)
		if key == "block" and value and fence.enabled and not fence.set_enabled(true):
			fence.config[key] = false
			widget.set_pressed_no_signal(false)
		fence.save_config())
	add_child(widget)

func choice(title: String, key: String, items: Array) -> void:
	var widget := OptionButton.new()
	for item in items:
		widget.add_item(title + "：" + item)
	widget.select(int(fence.config[key]))
	widget.item_selected.connect(func(index: int):
		fence.config[key] = index
		fence.first_sample.clear()
		fence.draft_wall.clear()
		if key == "scheme":
			fence.enabled = false
		fence.save_config())
	add_child(widget)

func number(title: String, key: String, maximum: float) -> void:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = title
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(label)
	var widget := SpinBox.new()
	widget.max_value = maximum
	widget.step = 0.01
	widget.value = float(fence.config[key])
	widget.custom_minimum_size.x = 130
	widget.value_changed.connect(func(value: float):
		fence.config[key] = value
		fence.save_config())
	values[key] = widget
	row.add_child(widget)
	add_child(row)

func button(title: String, callback: Callable) -> void:
	var widget := Button.new()
	widget.text = title
	widget.pressed.connect(callback)
	add_child(widget)
