extends RefCounted
## Shared SP Relay appearance for the in-game manager.
const INK := Color("#101012")
const SURFACE := Color("#202023")
const LINE := Color("#39393e")
const TEXT := Color("#f7f6f3")
const DIM := Color("#b0b0b8")
const RED := Color("#f45145")
const GREEN := Color("#a4d5b4")
const ERROR := Color("#ff9189")

static func box(color: Color, border: Color = Color.TRANSPARENT, x := 0, y := 0, radius := 5) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(radius)
	style.border_color = border
	if border.a > 0:
		style.set_border_width_all(1)
	style.content_margin_left = x
	style.content_margin_right = x
	style.content_margin_top = y
	style.content_margin_bottom = y
	return style

static func label(value: String, size: int, color: Color = TEXT, bold := false) -> Label:
	var node := Label.new()
	node.text = value
	node.add_theme_font_size_override("font_size", size)
	node.add_theme_color_override("font_color", color)
	if bold:
		node.theme_type_variation = "RelayHeading"
	return node

static func button(value: String, action: Callable, primary := false) -> Button:
	var node := Button.new()
	node.text = value
	node.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	node.pressed.connect(action)
	if primary:
		node.add_theme_stylebox_override("normal", box(TEXT, Color.TRANSPARENT, 14, 8))
		node.add_theme_stylebox_override("hover", box(Color.WHITE, Color.TRANSPARENT, 14, 8))
		node.add_theme_stylebox_override("pressed", box(DIM, Color.TRANSPARENT, 14, 8))
		for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
			node.add_theme_color_override(state, INK)
	return node

static func divider() -> ColorRect:
	var line := ColorRect.new()
	line.color = LINE
	line.custom_minimum_size.y = 1
	return line

static func logo() -> Control:
	var mark := Control.new()
	mark.custom_minimum_size = Vector2(30, 30)
	mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mark.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	mark.draw.connect(func():
		for stripe in 3:
			var left := stripe * 7.5
			mark.draw_colored_polygon(PackedVector2Array([Vector2(left, 7), Vector2(left + 6, 7),
				Vector2(left + 14, 23), Vector2(left + 8, 23)]), RED))
	return mark

# Rasterize the small switch and slider thumb once for all controls in this menu.
static func _icon(width: int, height: int, track: Color, center: int, radius: float) -> ImageTexture:
	var image := Image.create_empty(width, height, false, Image.FORMAT_RGBA8)
	var half := height * 0.5
	for x in width:
		for y in height:
			var pos := Vector2(x + 0.5, y + 0.5)
			var distance := pos.distance_to(Vector2(clampf(pos.x, half, width - half), half))
			var color := Color(track, track.a * clampf(half + 0.5 - distance, 0, 1))
			var dot := clampf(radius + 0.5 - pos.distance_to(Vector2(center, half)), 0, 1)
			image.set_pixel(x, y, color.blend(Color(1, 1, 1, dot)))
	return ImageTexture.create_from_image(image)

static func create() -> Theme:
	var theme := Theme.new()
	var font := SystemFont.new()
	font.font_names = PackedStringArray(["Segoe UI", "Arial"])
	theme.default_font = font
	theme.default_font_size = 14
	var strong: SystemFont = font.duplicate()
	strong.font_weight = 700
	theme.set_type_variation("RelayHeading", "Label")
	theme.set_font("font", "RelayHeading", strong)
	theme.set_color("font_color", "Label", TEXT)
	for kind in ["Button", "OptionButton"]:
		theme.set_stylebox("normal", kind, box(SURFACE, LINE, 12, 7))
		theme.set_stylebox("hover", kind, box(Color("#2e2e32"), DIM, 12, 7))
		theme.set_stylebox("pressed", kind, box(INK, LINE, 12, 7))
		theme.set_stylebox("focus", kind, box(Color.TRANSPARENT, DIM))
		theme.set_font("font", kind, strong)
		theme.set_color("font_color", kind, TEXT)
	for state in ["normal", "hover", "pressed", "hover_pressed", "disabled"]:
		theme.set_stylebox(state, "CheckButton", StyleBoxEmpty.new())
	var on := _icon(36, 20, RED, 26, 7.2)
	var off := _icon(36, 20, Color("#49494f"), 10, 7.2)
	theme.set_icon("checked", "CheckButton", on)
	theme.set_icon("unchecked", "CheckButton", off)
	var knob := _icon(14, 14, Color.TRANSPARENT, 7, 6.5)
	for state in ["grabber", "grabber_highlight", "grabber_disabled"]:
		theme.set_icon(state, "HSlider", knob)
	theme.set_stylebox("slider", "HSlider", box(LINE, Color.TRANSPARENT, 0, 2, 2))
	for state in ["grabber_area", "grabber_area_highlight"]:
		theme.set_stylebox(state, "HSlider", box(RED, Color.TRANSPARENT, 0, 2, 2))
	theme.set_stylebox("scroll", "VScrollBar", box(Color.TRANSPARENT, Color.TRANSPARENT, 4, 0))
	for state in ["grabber", "grabber_highlight", "grabber_pressed"]:
		theme.set_stylebox(state, "VScrollBar", box(Color("#48484e"), Color.TRANSPARENT, 3, 8, 3))
	return theme
