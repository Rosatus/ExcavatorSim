extends RefCounted

const GameSkin := preload("res://scripts/game_ui_theme.gd")
const PAPER := Color("f2eee5")
const MUTED := Color("a8afb3")
const AMBER := Color("efb64d")

static func accent_for(variant: String) -> Color:
	return GameSkin.ACCENT_SANY if variant == GameSkin.VARIANT_SANY else AMBER

static func on_accent_for(variant: String) -> Color:
	return PAPER if variant == GameSkin.VARIANT_SANY else Color("15191d")

static func create(variant: String) -> Theme:
	var theme := Theme.new()
	theme.default_font_size = 17
	theme.set_color("font_color", "Label", PAPER)
	theme.set_constant("separation", "VBoxContainer", 12)
	theme.set_constant("separation", "HBoxContainer", 12)
	if GameSkin.is_console_variant(variant):
		theme.set_stylebox("separator", "HSeparator", GameSkin.box(Color(0.55, 0.60, 0.62, 0.35), 0, 0))
	return theme
