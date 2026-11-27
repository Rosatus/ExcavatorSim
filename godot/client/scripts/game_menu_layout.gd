extends RefCounted

const GameSkin := preload("res://scripts/game_ui_theme.gd")
const MachineShowcase := preload("res://scripts/machine_showcase.gd")
enum Page { SITE, EQUIPMENT, GUIDANCE, DISPLAY, GUIDE, DIAGNOSTICS }
const PAGE_TITLES := ["作业现场", "设备与操控", "作业辅助", "画面与声音", "操作指南", "工程诊断"]

static func build(ui: CanvasLayer, variant: String = GameSkin.VARIANT_DEBUG) -> Dictionary:
	var panel := ui.get_node("StatusPanel") as PanelContainer
	var old := panel.get_node("Margin/VBox") as VBoxContainer
	var guide := ui.get_node("GuidePanel") as PanelContainer
	var root := Control.new()
	root.name = "MenuRoot"
	ui.add_child(root)
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.theme = GameSkin.create(variant)
	var shade := ColorRect.new()
	var backdrop := ShaderMaterial.new()
	backdrop.shader = preload("res://shaders/menu_atmosphere.gdshader")
	shade.material = backdrop
	shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(shade)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	panel.reparent(root)
	panel.add_theme_stylebox_override("panel", GameSkin.box(Color.TRANSPARENT, 0, 0))
	panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	var layout := HBoxContainer.new()
	layout.add_theme_constant_override("separation", 36)
	panel.add_child(layout)
	var presentation := ui.get_node_or_null("../MotionPresentation") as MotionPresentation
	var rig := ui.get_node_or_null(ui.attachment_rig_path) as AttachmentRig
	var showcase := MachineShowcase.new()
	showcase.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	showcase.size_flags_stretch_ratio = 0.55
	layout.add_child(showcase)
	showcase.bind(presentation, rig)
	var body := VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	layout.add_child(body)
	var header := HBoxContainer.new()
	header.custom_minimum_size.y = 52
	body.add_child(header)
	var title := old.get_node("Title") as Label
	move(title, header)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.autowrap_mode = TextServer.AUTOWRAP_OFF
	title.add_theme_font_override("font", GameSkin.typeface(700))
	title.add_theme_font_size_override("font_size", 40)
	var model := GameSkin.caption("")
	model.autowrap_mode = TextServer.AUTOWRAP_OFF
	model.size_flags_horizontal = Control.SIZE_SHRINK_END
	header.add_child(model)
	var status := old.get_node("Header/LifecycleBadge") as Label
	status.reparent(header)
	status.add_theme_font_size_override("font_size", 15)
	var hardware: PanelContainer
	var lamp := old.get_node("Tools/PC001HandshakeStatus") as Control
	if GameSkin.is_console_variant(variant):
		var link_label := GameSkin.caption("PC001")
		link_label.autowrap_mode = TextServer.AUTOWRAP_OFF
		header.add_child(link_label)
		lamp.reparent(header)
	else:
		hardware = PanelContainer.new()
		hardware.name = "HardwareDock"
		hardware.theme = GameSkin.work_surface(variant, true)
		hardware.add_theme_stylebox_override("panel", GameSkin.instrument_plate(8, 0.92))
		ui.add_child(hardware)
		hardware.position = Vector2(28, 54)
		hardware.custom_minimum_size.x = 320
		var dock := VBoxContainer.new()
		hardware.add_child(dock)
		var connection := HBoxContainer.new()
		dock.add_child(connection)
		var protocol_label := GameSkin.caption("TCP / CAN")
		protocol_label.autowrap_mode = TextServer.AUTOWRAP_OFF
		connection.add_child(protocol_label)
		lamp.reparent(connection)
		var commands := HBoxContainer.new()
		dock.add_child(commands)
		for key in ["CANOutputToggle", "GatewayRestartButton"]:
			var button := old.get_node("Tools/" + key) as Button
			move(button, commands)
			button.focus_mode = Control.FOCUS_NONE
	var resume := Button.new()
	resume.name = "Resume"
	resume.text = "继续驾驶"
	resume.custom_minimum_size = Vector2(136, 42)
	var tabs := TabContainer.new()
	tabs.name = "Pages"
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_child(tabs)
	var result := {"root": root, "panel": panel, "tabs": tabs, "resume": resume, "hardware": hardware, "variant": variant, "model": model, "showcase": showcase, "page_heading": title}

	var site := page(tabs, Page.SITE)
	var terrain := section(site[0], "训练场地")
	result.map_selector = selector(terrain, "MapSelector")
	move(old.get_node("AdvancedPanel/EarthworkRoughness"), terrain)
	var soil := section(site[1], "土方作业")
	move(old.get_node("Tools/BucketPassthrough"), soil)
	move(old.get_node("AdvancedPanel/SimpleDigging"), setting_row(soil, "简易挖掘"))
	move(old.get_node("AdvancedPanel/OffzoneSoil"), soil)
	var reset := section(site[1], "重新开始")
	reset.add_child(GameSkin.caption("清空地形改动与斗内土量，将车辆复位。"))
	var reset_button := old.get_node("Actions/Reset") as Button
	move(reset_button, reset)
	GameSkin.apply_danger(reset_button)
	reset_button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN

	var equipment := page(tabs, Page.EQUIPMENT)
	var inline_showcase := MachineShowcase.new()
	inline_showcase.name = "InlineMachineShowcase"
	inline_showcase.compact = true
	inline_showcase.custom_minimum_size.y = 242
	equipment[0].add_child(inline_showcase)
	inline_showcase.bind(presentation, rig)
	var fit_showcase := func():
		showcase.visible = panel.size.x >= 1150
		inline_showcase.visible = not showcase.visible
	panel.resized.connect(fit_showcase)
	fit_showcase.call()
	var machine := section(equipment[0], "机型与属具")
	move(old.get_node("Header/ModelSelector"), setting_row(machine, "机型"))
	result.coupler_selector = selector(machine, "CouplerSelector", "快换")
	result.attachment_selector = selector(machine, "AttachmentSelector", "属具")
	var travel := section(equipment[0], "行驶设置")
	move(old.get_node("AdvancedPanel/RaceMode"), travel)
	section(equipment[1], "输入设备").add_child(preload("res://scripts/can_input_settings.gd").new())

	var guidance := page(tabs, Page.GUIDANCE)
	var instruments := section(guidance[0], "施工仪表")
	result.instruments = instruments
	var readouts := section(guidance[0], "驾驶位测量")
	result.elevation_toggle = toggle(readouts, "ElevationGuidanceToggle", "高程引导", "查看齿尖相对高程，可将当前高程设为基准。")
	result.clearance_toggle = toggle(readouts, "ToothClearanceToggle", "齿尖离地标尺", "量取切削刃到实际地面的垂直距离，入土后显示深度。")
	var assist := section(guidance[1], "辅助控制")
	for path in ["Tools/LevelAssist", "Tools/SlopeAssist", "AdvancedPanel/RelaxedAssist"]:
		move(old.get_node(path), assist)

	var display := page(tabs, Page.DISPLAY)
	var video := section(display[0], "渲染画质")
	result.quality_selector = selector(video, "QualitySelector", "画质预设")
	result.render_scale_selector = selector(video, "RenderScaleSelector", "渲染倍率")
	result.reconstruction_selector = selector(video, "ReconstructionSelector", "画面重建")
	video.add_child(GameSkin.caption("选择画质预设会重设 3D 渲染倍率。降低倍率可减轻显卡负担。"))
	result.video_settings_status = GameSkin.caption("")
	video.add_child(result.video_settings_status)
	var window := section(display[0], "窗口与帧率")
	result.window_mode_selector = selector(window, "WindowModeSelector", "显示模式")
	result.fps_limit_selector = selector(window, "FpsLimitSelector", "帧率上限")
	var view := section(display[1], "视角与界面")
	var camera_row := old.get_node("CameraRow") as HBoxContainer
	move(camera_row, view)
	camera_row.add_theme_constant_override("separation", 12)
	(camera_row.get_node("Mode") as Label).custom_minimum_size.x = 98
	result.theme_selector = selector(view, "ThemeSelector", "界面主题")
	result.input_guide = toggle(view, "ShowInputGuide", "展开驾驶键位图", "行驶时显示完整键位或手柄图。F1 快速切换。")
	move(old.get_node("Tools/MuteAudio"), section(display[1], "声音"))

	var manual := page(tabs, Page.GUIDE)
	var guide_body := guide.get_node("Margin/VBox")
	var bindings := section(manual[0], "操纵键位")
	for key in ["Device", "Controls"]:
		move(guide_body.get_node(key), bindings)
	var tips := section(manual[1], "作业提示")
	for key in ["Intro", "Recovery"]:
		move(guide_body.get_node(key), tips)
	move(old.get_node("ControlHint"), tips)
	move(guide_body.get_node("Close"), tips)
	# Compact summary and full bindings share the guide; the original modal stays hidden.
	guide.hide()
	old.get_node("AutomaticSoilHint").reparent(guide_body)

	var diagnostics := page(tabs, Page.DIAGNOSTICS)
	var capture := section(diagnostics[0], "性能分析")
	result.capture = capture
	move(old.get_node("AdvancedPanel/CuttingDiagnostics"), capture)
	var test_tools := section(diagnostics[0], "测试工具")
	for path in ["Tools/TestGraphics", "AdvancedPanel/UnlimitedBucketCapacity", "Tools/TimedCANTrigger"]:
		move(old.get_node(path), test_tools)
	if hardware == null:
		for key in ["CANOutputToggle", "GatewayRestartButton"]:
			move(old.get_node("Tools/" + key), test_tools)
	var telemetry := section(diagnostics[1], "运行状态")
	move(old.get_node("AdvancedPanel"), telemetry)
	for key in ["Operation", "BucketStatus", "BucketFill", "Warning"]:
		move(old.get_node(key), telemetry)
	var icons: Array[Texture2D] = []
	for index in tabs.get_tab_count():
		icons.append(GameSkin.tool_icon(index))
		tabs.set_tab_icon_max_width(index, 18)
	var fit_icons := func():
		for index in tabs.get_tab_count():
			tabs.set_tab_icon(index, icons[index] if tabs.size.x >= 800 else null)
	tabs.resized.connect(fit_icons)
	fit_icons.call()

	var footer := HBoxContainer.new()
	body.add_child(HSeparator.new())
	body.add_child(footer)
	var hint := GameSkin.caption("")
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	footer.add_child(hint)
	var completion := old.get_node("Completion") as Label
	move(completion, footer)
	completion.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	completion.add_theme_font_size_override("font_size", 13)
	footer.add_child(resume)
	GameSkin.apply_primary(resume, GameSkin.accent_for(variant), GameSkin.on_accent_for(variant))
	result.hint = hint
	old.get_parent().queue_free()
	return result


static func page(tabs: TabContainer, id: Page) -> Array[VBoxContainer]:
	var scroll := ScrollContainer.new()
	scroll.name = PAGE_TITLES[id]
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	tabs.add_child(scroll)
	var row := BoxContainer.new()
	row.add_theme_constant_override("separation", 30)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(row)
	var fit := func(): row.vertical = scroll.size.x < 800
	scroll.resized.connect(fit)
	fit.call()
	var columns: Array[VBoxContainer] = []
	for i in 2:
		var column := VBoxContainer.new()
		column.add_theme_constant_override("separation", 22)
		column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		if id == Page.SITE and i == 0:
			column.size_flags_stretch_ratio = 1.28
		row.add_child(column)
		columns.append(column)
	return columns


static func section(column: Control, title: String) -> VBoxContainer:
	var fields := VBoxContainer.new()
	fields.add_theme_constant_override("separation", 8)
	column.add_child(fields)
	if fields.get_index() > 0:
		fields.add_child(HSeparator.new())
	var heading := Label.new()
	heading.text = title
	heading.add_theme_font_override("font", GameSkin.typeface(700))
	heading.add_theme_font_size_override("font_size", 19)
	fields.add_child(heading)
	return fields


static func setting_row(parent: Control, title: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = title
	label.custom_minimum_size.x = 98
	row.add_child(label)
	parent.add_child(row)
	return row


static func selector(parent: Control, id: String, title := "") -> OptionButton:
	var option := OptionButton.new()
	option.name = id
	option.fit_to_longest_item = false
	option.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	option.custom_minimum_size.y = 40
	if not title.is_empty():
		parent = setting_row(parent, title)
		option.accessibility_name = title
	option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(option)
	return option


static func toggle(parent: Control, id: String, title: String, hint: String) -> CheckButton:
	var button := CheckButton.new()
	button.name = id
	button.text = title
	button.tooltip_text = hint
	parent.add_child(button)
	return button


static func move(node: Control, parent: Control) -> void:
	node.reparent(parent, false)
	node.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if node is Label:
		node.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
