extends RefCounted

const VARIANT_DEBUG := "debug"
const VARIANT_INDUSTRIAL := "industrial"
const VARIANT_SANY := "sany"
const VARIANTS: Array[String] = [VARIANT_DEBUG, VARIANT_INDUSTRIAL, VARIANT_SANY]

const INK := Color("0b1522")
const PAPER := Color("f4f7fb")
const MUTED := Color("afc1d3")
const ACCENT := Color("8bddff")
const AMBER := Color("ffcc66")
const SURFACE := Color("101d2d")
const FIELD := Color("213247")
const RULE := Color("42556a")
const ACCENT_SANY := Color("e82e24")
const DANGER := Color("ff8a7a")
static var _themes: Dictionary[String, Theme] = {}
static var _typefaces: Dictionary[int, SystemFont] = {}

## Console variants share the industrial layout and chrome; only the palette
## accent differs (amber industrial, SANY brand red for the SANY theme).
static func is_console_variant(variant: String) -> bool:
	return variant == VARIANT_INDUSTRIAL or variant == VARIANT_SANY


static func accent_for(variant: String) -> Color:
	return ACCENT_SANY if variant == VARIANT_SANY else (AMBER if variant == VARIANT_INDUSTRIAL else ACCENT)


## Lettering that sits directly on the accent plate: the amber plate takes dark
## ink, while the SANY red plate needs paper white to stay readable.
static func on_accent_for(variant: String) -> Color:
	return PAPER if variant == VARIANT_SANY else INK

static func box(color: Color, radius: int = 8, padding: int = 14) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(radius)
	style.set_content_margin_all(padding)
	return style


static func caption(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", 14)
	label.add_theme_color_override("font_color", MUTED)
	return label


static func instrument_plate(padding: int, opacity := 0.96) -> StyleBoxFlat:
	var plate := box(Color(SURFACE, opacity), 3, padding)
	plate.border_color = RULE
	plate.set_border_width_all(1)
	return plate


static func typeface(weight: int = 400) -> SystemFont:
	if _typefaces.has(weight):
		return _typefaces[weight]
	var font := SystemFont.new()
	font.font_names = PackedStringArray(["Microsoft YaHei UI", "Noto Sans CJK SC", "Noto Sans SC", "sans-serif"])
	font.font_weight = weight
	_typefaces[weight] = font
	return font


static func tool_icon(index: int) -> AtlasTexture:
	var icon := AtlasTexture.new()
	icon.atlas = preload("res://assets/ui/work_tools.png")
	icon.region = Rect2(index * 24, 0, 24, 24)
	return icon


static func work_surface(variant: String, compact := false) -> Theme:
	var key := variant + ("_compact" if compact else "")
	if _themes.has(key): return _themes[key]
	var accent := accent_for(variant)
	var theme := _base_theme(accent)
	theme.default_font = typeface()
	theme.default_font_size = 15 if compact else 16
	var focus := _focus_ring(accent)
	focus.shadow_size = 0
	var pad := 4 if compact else 9
	var radius := 5 if compact else 8
	for kind in ["Button", "OptionButton", "LineEdit", "CheckButton"]:
		var normal := box(Color.TRANSPARENT if kind == "CheckButton" else FIELD, radius, pad)
		var hover := box(Color("314862"), radius, pad)
		var pressed := box(Color.TRANSPARENT if kind == "CheckButton" else Color("3e566e"), radius, pad)
		theme.set_stylebox("normal", kind, normal)
		theme.set_stylebox("hover", kind, hover)
		theme.set_stylebox("pressed", kind, pressed)
		theme.set_stylebox("hover_pressed", kind, pressed)
		theme.set_stylebox("focus", kind, focus)
		theme.set_stylebox("disabled", kind, box(Color("182637"), radius, pad))
		theme.set_color("font_pressed_color", kind, PAPER)
		theme.set_color("font_disabled_color", kind, Color("8291a0"))
	for kind in ["TabContainer", "TabBar"]:
		var selected := box(Color(accent, 0.10), 1, 12)
		selected.border_color = accent
		selected.border_width_bottom = 3
		theme.set_stylebox("tab_selected", kind, selected)
		theme.set_stylebox("tab_unselected", kind, box(Color.TRANSPARENT, 0, 12))
		theme.set_stylebox("tab_hovered", kind, box(FIELD, 3, 12))
		theme.set_color("font_selected_color", kind, PAPER)
		theme.set_color("font_hovered_color", kind, PAPER)
		theme.set_color("font_unselected_color", kind, MUTED)
		theme.set_stylebox("tab_focus", kind, focus)
	var page := box(Color.TRANSPARENT, 0, 0)
	page.border_width_top = 1
	page.border_color = RULE
	page.content_margin_top = 16
	theme.set_stylebox("panel", "TabContainer", page)
	var rule := box(RULE, 0, 0)
	rule.content_margin_bottom = 1
	theme.set_stylebox("separator", "HSeparator", rule)
	theme.set_constant("separation", "VBoxContainer", 8)
	theme.set_stylebox("panel", "PanelContainer", instrument_plate(14))
	theme.set_stylebox("panel", "AcceptDialog", instrument_plate(18))
	_themes[key] = theme
	return theme


static func create(variant: String = VARIANT_DEBUG) -> Theme:
	return work_surface(variant)


static func _base_theme(accent: Color) -> Theme:
	var theme := Theme.new()
	for kind in ["Label", "Button", "OptionButton", "CheckButton", "LineEdit", "TabContainer", "TabBar", "PopupMenu", "TooltipLabel"]:
		theme.set_color("font_color", kind, PAPER)
		theme.set_color("font_hover_color", kind, PAPER)
		theme.set_color("font_focus_color", kind, PAPER)
		theme.set_color("font_disabled_color", kind, Color("5a636a"))
	# Scrollbars, separators, progress, dropdown popups, tooltips, text fields.
	for kind in ["VScrollBar", "HScrollBar"]:
		theme.set_stylebox("scroll", kind, box(Color("14191d"), 3, 0))
		theme.set_stylebox("scroll_focus", kind, box(Color("14191d"), 3, 0))
		theme.set_stylebox("grabber", kind, box(Color("49545c"), 3, 0))
		theme.set_stylebox("grabber_highlight", kind, box(Color("5d6a73"), 3, 0))
		theme.set_stylebox("grabber_pressed", kind, box(accent.darkened(0.15), 3, 0))
	var separator := box(Color(0.55, 0.60, 0.62, 0.35), 0, 0)
	theme.set_stylebox("separator", "VSeparator", separator)
	var bar_bg := box(Color("242c32"), 4, 0)
	bar_bg.border_color = Color(0.62, 0.68, 0.70, 0.16)
	bar_bg.set_border_width_all(1)
	theme.set_stylebox("background", "ProgressBar", bar_bg)
	theme.set_stylebox("fill", "ProgressBar", box(accent, 4, 0))
	var popup := box(Color("1b2126", 0.98), 6, 6)
	popup.border_color = Color(0.62, 0.68, 0.70, 0.28)
	popup.set_border_width_all(1)
	popup.shadow_color = Color(0, 0, 0, 0.5)
	popup.shadow_size = 12
	theme.set_stylebox("panel", "PopupMenu", popup)
	theme.set_stylebox("hover", "PopupMenu", box(Color("31383e"), 4, 4))
	theme.set_color("font_hover_color", "PopupMenu", PAPER)
	theme.set_color("font_accelerator_color", "PopupMenu", MUTED)
	theme.set_color("font_disabled_color", "PopupMenu", Color("5a636a"))
	theme.set_color("font_separator_color", "PopupMenu", MUTED)
	var tip := box(Color("161c20", 0.97), 6, 8)
	tip.border_color = Color(0.62, 0.68, 0.70, 0.3)
	tip.set_border_width_all(1)
	theme.set_stylebox("panel", "TooltipPanel", tip)
	theme.set_color("caret_color", "LineEdit", accent)
	theme.set_color("font_placeholder_color", "LineEdit", Color("69727a"))
	theme.set_color("selection_color", "LineEdit", Color(accent, 0.3))

	# Procedural icons: toggle pills and the dropdown chevron.
	theme.set_icon("checked", "CheckButton", _toggle_icon(true, false, accent))
	theme.set_icon("unchecked", "CheckButton", _toggle_icon(false, false, accent))
	theme.set_icon("checked_disabled", "CheckButton", _toggle_icon(true, true, accent))
	theme.set_icon("unchecked_disabled", "CheckButton", _toggle_icon(false, true, accent))
	theme.set_icon("checked", "CheckBox", _toggle_icon(true, false, accent))
	theme.set_icon("unchecked", "CheckBox", _toggle_icon(false, false, accent))
	theme.set_icon("arrow", "OptionButton", _chevron_icon(accent))
	theme.set_icon("option_arrow", "PopupMenu", _chevron_icon(accent))

	theme.set_constant("separation", "HBoxContainer", 12)
	return theme


static func _focus_ring(accent: Color = ACCENT) -> StyleBoxFlat:
	var focus := box(Color(0, 0, 0, 0), 6, 12)
	focus.border_color = accent
	focus.set_border_width_all(2)
	focus.shadow_color = Color(accent, 0.30)
	focus.shadow_size = 10
	return focus


## Primary call-to-action styling (resume / confirm): accent plate, on-accent ink.
static func apply_primary(button: Button, accent: Color = ACCENT, on_accent: Color = INK) -> void:
	var normal := box(accent, 6, 12)
	normal.border_color = accent.lightened(0.2)
	normal.set_border_width_all(1)
	var hover := box(accent.lightened(0.10), 6, 12)
	hover.border_color = accent.lightened(0.3)
	hover.set_border_width_all(1)
	var pressed := box(accent.darkened(0.16), 6, 12)
	pressed.border_color = accent
	pressed.set_border_width_all(1)
	button.add_theme_stylebox_override("normal", normal)
	button.add_theme_stylebox_override("hover", hover)
	button.add_theme_stylebox_override("pressed", pressed)
	var focus := _focus_ring(PAPER)
	focus.shadow_size = 0
	focus.set_expand_margin_all(3)
	button.add_theme_stylebox_override("focus", focus)
	button.add_theme_color_override("font_color", on_accent)
	button.add_theme_color_override("font_hover_color", on_accent)
	button.add_theme_color_override("font_focus_color", on_accent)
	button.add_theme_color_override("font_pressed_color", on_accent)


## Destructive action styling: quiet red lettering on the regular button plate.
static func apply_danger(button: Button) -> void:
	button.add_theme_color_override("font_color", DANGER)
	button.add_theme_color_override("font_hover_color", Color("ffa89b"))
	var hover := box(Color("352a28"), 6, 12)
	hover.border_color = Color(DANGER, 0.5)
	hover.set_border_width_all(1)
	button.add_theme_stylebox_override("hover", hover)


## Rail navigation item: quiet plate, accent left bar and lettering when active.
static func apply_nav_button(button: Button, accent: Color = ACCENT) -> void:
	var normal := box(SURFACE, 3, 10)
	normal.border_color = Color(0, 0, 0, 0)
	normal.border_width_left = 3
	var hover := box(FIELD, 3, 10)
	hover.border_color = Color(accent, 0.4)
	hover.border_width_left = 3
	var active := box(Color(accent, 0.12), 3, 10)
	active.border_color = accent
	active.border_width_left = 3
	button.add_theme_stylebox_override("normal", normal)
	button.add_theme_stylebox_override("hover", hover)
	button.add_theme_stylebox_override("pressed", active)
	button.add_theme_stylebox_override("focus", _focus_ring(accent))
	button.add_theme_color_override("font_color", MUTED)
	button.add_theme_color_override("font_hover_color", PAPER)
	button.add_theme_color_override("font_pressed_color", accent)
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.toggle_mode = true


## Icons are supersampled 4x then downscaled so the linear texture filter sees
## smooth alpha edges instead of hard pixel steps (prevents blurry UI icons).
static func _toggle_icon(on: bool, disabled := false, accent: Color = ACCENT) -> ImageTexture:
	const SS := 4
	var w := 46 * SS
	var h := 26 * SS
	var r := h / 2.0
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var track := accent if on else Color("39434b")
	var knob := accent.darkened(0.82) if on else Color("aeb8bf")
	if disabled:
		track.a = 0.35
		knob.a = 0.35
	for y in h:
		for x in w:
			var inside := (x >= r and x <= w - r) \
				or Vector2(x, y).distance_to(Vector2(r, r)) <= r \
				or Vector2(x, y).distance_to(Vector2(w - r, r)) <= r
			if inside:
				img.set_pixel(x, y, track)
	var knob_center := Vector2(w - r, r) if on else Vector2(r, r)
	var knob_r := r - 3.0 * SS
	for y in h:
		for x in w:
			if Vector2(x, y).distance_to(knob_center) <= knob_r:
				img.set_pixel(x, y, knob)
	img.resize(46, 26, Image.INTERPOLATE_LANCZOS)
	return ImageTexture.create_from_image(img)


static func _chevron_icon(accent: Color = ACCENT) -> ImageTexture:
	const SS := 4
	var img := Image.create(12 * SS, 8 * SS, false, Image.FORMAT_RGBA8)
	for y in 8 * SS:
		for x in 12 * SS:
			if absf(x - 5.5 * SS) <= 5.5 * SS - y * 0.75:
				img.set_pixel(x, y, accent)
	img.resize(12, 8, Image.INTERPOLATE_LANCZOS)
	return ImageTexture.create_from_image(img)
