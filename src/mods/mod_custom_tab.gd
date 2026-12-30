extends "res://main/menu_tab.gd"
## Core-owned page for mods that add their own tab to the main menu.
## Built by ModLoader.add_main_menu_tab(title, builder) / ModBase.add_menu_tab().
## The builder Callable receives a VBoxContainer and fills it (or returns a
## Control that gets added). It is called again every time the tab is opened.

const MENU: GDScript = preload("res://mods/mod_menu.gd")
const THEME: Theme = preload("res://assets/theme/primary_theme.tres")
const COLOR_DIM: Color = Color(1, 1, 1, 0.55)

var title_text: String = "MOD"
var builder: Callable = Callable()
var content: VBoxContainer = null


func setup(tab_title: String, content_builder: Callable) -> void:
	title_text = tab_title
	builder = content_builder
	theme = THEME
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_build_shell()

func on_switch(current: bool) -> void:
	if current:
		rebuild()

func rebuild() -> void:
	if content == null:
		return
	for child in content.get_children():
		content.remove_child(child)
		child.queue_free()
	if builder.is_valid():
		var result = builder.call(content)
		if result is Control:
			content.add_child(result)

func _build_shell() -> void:
	var base_panel: Panel = Panel.new()
	base_panel.name = "base_panel"
	base_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	base_panel.add_theme_stylebox_override("panel", MENU.make_panel_style())
	base_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(base_panel)

	var margin: MarginContainer = MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 28)
	margin.add_theme_constant_override("margin_right", 28)
	margin.add_theme_constant_override("margin_top", 16)
	# leave the bottom-left corner clear for the main menu's X BackButton
	margin.add_theme_constant_override("margin_bottom", 72)
	base_panel.add_child(margin)

	var root: VBoxContainer = VBoxContainer.new()
	root.add_theme_constant_override("separation", 8)
	margin.add_child(root)

	var title: Label = Label.new()
	title.text = title_text.to_upper()
	title.label_settings = MENU.make_title_settings()
	root.add_child(title)

	var sep: HSeparator = HSeparator.new()
	root.add_child(sep)

	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root.add_child(scroll)
	content = VBoxContainer.new()
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_theme_constant_override("separation", 8)
	scroll.add_child(content)
