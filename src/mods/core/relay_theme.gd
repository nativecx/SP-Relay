extends RefCounted
## F9 controls inherit the game's primary theme from the panel.
const DIM := Color(1, 1, 1, 0.72)
const GREEN := Color(0.7, 1, 0.7)
const ERROR := Color(1, 0.6, 0.55)
const BUTTON_PATH := "res://interface/custom_button.tscn"

static var _button_scene: PackedScene

static func label(value: String, size: int, color := Color.WHITE) -> Label:
	var node := Label.new()
	node.text = value
	node.add_theme_font_size_override("font_size", size)
	node.add_theme_color_override("font_color", color)
	return node

static func heading(value: String) -> Label:
	var node := label(value.to_upper(), 20)
	node.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return node

static func button(value: String, action := Callable()) -> Button:
	# The offline test project has no game scenes.
	if _button_scene == null and ResourceLoader.exists(BUTTON_PATH):
		_button_scene = load(BUTTON_PATH)
	var node: Button = _button_scene.instantiate() if _button_scene else Button.new()
	node.text = value.to_upper()
	node.custom_minimum_size.y = 32
	node.add_theme_font_size_override("font_size", 18)
	if action.is_valid(): node.pressed.connect(action)
	return node
