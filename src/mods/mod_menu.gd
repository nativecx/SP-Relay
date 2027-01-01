extends CanvasLayer
## SP Relay mod manager (F9 by default). One settings page per mod.
## While open inside a match it flips Human.free_mouse_override so the game
## stops re-capturing the cursor every physics frame.
## Also hosts the shared control-row builder used by the main-menu MODS tab.

const THEME: Theme = preload("res://assets/theme/primary_theme.tres")
const MOD_UTIL: GDScript = preload("res://mods/mod_util.gd")
const ITEM_MENU: GDScript = preload("res://mods/mod_item_menu.gd")
const CHAR_MENU: GDScript = preload("res://mods/mod_char_menu.gd")
const Relay = preload("res://mods/core/relay_theme.gd")
const Installer = preload("res://mods/core/zip_install.gd")
const Diagnostics = preload("res://mods/core/diagnostics.gd")
const PANEL_WIDTH: float = 492.0

var _manager: VBoxContainer
var _selector: OptionButton
var _notice: Label
var _status: Label
var _diagnostics := preload("res://mods/core/diagnostics_page.gd").new()
var _performance := preload("res://mods/core/performance_page.gd").new()
var _pages := TabContainer.new()
var _picker: FileDialog
var _review: VBoxContainer
var _summary: Label
var _install_warning: Label
var _install_button: Button
var _pending_path := ""
var _pending_digest := ""
var _select_after_reload := ""
const COLOR_DIM: Color = Color(1, 1, 1, 0.55)

var loader: Node = null
var root_panel: PanelContainer = null
var tabs: TabContainer = null
var footer_label: Label = null
var hint_label: Label = null

var is_open: bool = false
var _widgets: Dictionary = {}
var _log_labels: Dictionary = {}
var _previous_mouse_mode: int = -1
var _rebuild_queued: bool = false
var _capture_mod_id: String = ""
var _capture_key: String = ""
var _capture_button: Button = null
var _hud_saved: Dictionary = {}   # instance id -> {"node": CanvasItem/CanvasLayer, "was": bool}

static func make_panel_style() -> StyleBoxTexture:
	return MOD_UTIL.make_panel_style()

static func make_title_settings() -> LabelSettings:
	return MOD_UTIL.make_title_settings()

static func tab_title_for(mod) -> String:
	var title: String = str(mod.mod_name)
	for bad in [".", ":", "@", "/", "\"", "%", ",", ";"]:
		title = title.replace(bad, " ")
	title = title.strip_edges()
	if title.is_empty():
		title = str(mod.mod_id)
	return title

static func version_and_author(mod) -> String:
	var version := "v%s" % mod.mod_version
	if mod.has_method("_start_compat"):
		if mod.mod_version == "0.0.0": version = "Unknown version"
		if mod.mod_author == "unknown": return version
	return "%s · %s" % [version, mod.mod_author]

static func startup_note(active: bool, requested: bool, font_size: int) -> Label:
	var status := "Running now." if active else "Currently off."
	if active != requested:
		status += " Restart the game to turn this mod %s." % ("on" if requested else "off")
	else:
		status += " Changes take effect after a game restart."
	var note := Relay.label(status, font_size)
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return note

static func build_control_row(loader_node: Node, mod_id: String, def: Dictionary, widgets: Dictionary, capture_cb: Callable, font_size: int = 0) -> Control:
	## Shared builder for one control definition. widgets is the per-mod
	## dictionary used by sync_control / sync_choice.
	var type: String = def.get("type", "")
	var key: String = def.get("key", "")
	match type:
		"label":
			var lab: Label = Label.new()
			lab.text = def.get("text", "")
			lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			lab.add_theme_font_size_override("font_size", 15 if font_size > 0 else 11)
			lab.add_theme_color_override("font_color", COLOR_DIM)
			return lab
		"heading":
			var head: Label = Label.new()
			head.text = str(def.get("text", "")).to_upper()
			head.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			head.add_theme_font_size_override("font_size", 18 if font_size > 0 else 20)
			return head
		"separator":
			return HSeparator.new()
		"button":
			var btn: Button = Relay.button("") if font_size > 0 else Button.new()
			btn.text = str(def.get("label", "Button")).to_upper()
			var cb: Callable = def.get("callback", Callable())
			btn.pressed.connect(func(): loader_node.fire_button(mod_id, cb))
			return btn
		"toggle":
			var row: HBoxContainer = HBoxContainer.new()
			var lab: Label = Label.new()
			lab.text = def.get("label", key)
			lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			if font_size > 0:
				lab.add_theme_font_size_override("font_size", font_size)
			row.add_child(lab)
			var check: CheckButton = CheckButton.new()
			check.button_pressed = bool(loader_node.get_value(mod_id, key, def.get("default", false)))
			row.add_child(check)
			check.toggled.connect(func(on: bool): loader_node.set_value(mod_id, key, on))
			widgets[key] = {"node": check, "value_label": null}
			return row
		"slider":
			var col: VBoxContainer = VBoxContainer.new()
			var top: HBoxContainer = HBoxContainer.new()
			col.add_child(top)
			var lab: Label = Label.new()
			lab.text = def.get("label", key)
			lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			if font_size > 0:
				lab.add_theme_font_size_override("font_size", font_size)
			top.add_child(lab)
			var value: float = float(loader_node.get_value(mod_id, key, def.get("default", 0.0)))
			var value_label: Label = Label.new()
			value_label.text = "%.2f" % value
			if font_size > 0:
				value_label.add_theme_font_size_override("font_size", font_size)
			value_label.add_theme_color_override("font_color", COLOR_DIM)
			top.add_child(value_label)
			var slider: HSlider = HSlider.new()
			slider.min_value = float(def.get("min", 0.0))
			slider.max_value = float(def.get("max", 1.0))
			slider.step = float(def.get("step", 0.01))
			slider.value = value
			slider.custom_minimum_size = Vector2(0, 20)
			col.add_child(slider)
			slider.value_changed.connect(func(v: float):
				value_label.text = "%.2f" % v
				loader_node.set_value(mod_id, key, v)
			)
			widgets[key] = {"node": slider, "value_label": value_label}
			return col
		"choice":
			var row: HBoxContainer = HBoxContainer.new()
			var lab: Label = Label.new()
			lab.text = def.get("label", key)
			lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			if font_size > 0:
				lab.add_theme_font_size_override("font_size", font_size)
			row.add_child(lab)
			var opt: OptionButton = OptionButton.new()
			opt.custom_minimum_size = Vector2(180, 0)
			opt.fit_to_longest_item = false
			opt.clip_text = true
			for option_text in def.get("options", []):
				opt.add_item(str(option_text))
			var selected: int = int(loader_node.get_value(mod_id, key, def.get("default", 0)))
			if opt.item_count > 0:
				opt.select(clampi(selected, 0, opt.item_count - 1))
			row.add_child(opt)
			opt.item_selected.connect(func(index: int): loader_node.set_value(mod_id, key, index))
			widgets[key] = {"node": opt, "value_label": null}
			return row
		"text":
			var row: HBoxContainer = HBoxContainer.new()
			var lab: Label = Label.new()
			lab.text = def.get("label", key)
			lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			if font_size > 0:
				lab.add_theme_font_size_override("font_size", font_size)
			row.add_child(lab)
			var edit: LineEdit = LineEdit.new()
			edit.text = str(loader_node.get_value(mod_id, key, def.get("default", "")))
			edit.placeholder_text = str(def.get("placeholder", ""))
			edit.custom_minimum_size = Vector2(180, 0)
			row.add_child(edit)
			edit.text_changed.connect(func(t: String): loader_node.set_value(mod_id, key, t))
			widgets[key] = {"node": edit, "value_label": null, "kind": "text"}
			return row
		"keybind":
			var row: HBoxContainer = HBoxContainer.new()
			var lab: Label = Label.new()
			lab.text = def.get("label", key)
			lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			if font_size > 0:
				lab.add_theme_font_size_override("font_size", font_size)
			row.add_child(lab)
			var btn: Button = Relay.button("") if font_size > 0 else Button.new()
			btn.custom_minimum_size = Vector2(150, 0)
			btn.text = OS.get_keycode_string(int(loader_node.get_value(mod_id, key, def.get("default", KEY_NONE))))
			row.add_child(btn)
			btn.pressed.connect(func(): capture_cb.call(mod_id, key, btn))
			widgets[key] = {"node": btn, "value_label": null, "kind": "keybind"}
			return row
		"color":
			var row_c: HBoxContainer = HBoxContainer.new()
			var lab_c: Label = Label.new()
			lab_c.text = def.get("label", key)
			lab_c.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			lab_c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			if font_size > 0:
				lab_c.add_theme_font_size_override("font_size", font_size)
			row_c.add_child(lab_c)
			var picker: ColorPickerButton = ColorPickerButton.new()
			picker.custom_minimum_size = Vector2(120, 28)
			var def_col = loader_node.get_value(mod_id, key, def.get("default", Color.WHITE))
			picker.color = def_col if def_col is Color else Color.WHITE
			row_c.add_child(picker)
			picker.color_changed.connect(func(c: Color): loader_node.set_value(mod_id, key, c))
			widgets[key] = {"node": picker, "value_label": null, "kind": "color"}
			return row_c
		"custom":
			# ModBase.add_custom(builder): builder() -> Control, re-run on every rebuild
			var builder: Callable = def.get("builder", Callable())
			if !builder.is_valid():
				return null
			var built = builder.call()
			return built if built is Control else null
	return null

static func apply_widget_disabled(node, disabled: bool) -> void:
	if node == null or !is_instance_valid(node):
		return
	if node is BaseButton:
		node.disabled = disabled
	elif node is LineEdit:
		node.editable = !disabled
	elif node is Slider:
		node.editable = !disabled

static func sync_widget_value(widgets: Dictionary, key: String, value) -> void:
	if !widgets.has(key):
		return
	var entry: Dictionary = widgets[key]
	var node = entry.get("node")
	if node == null or !is_instance_valid(node):
		return
	var kind: String = entry.get("kind", "")
	if kind == "keybind" and node is Button:
		node.text = OS.get_keycode_string(int(value))
		return
	if kind == "color" and node is ColorPickerButton:
		if value is Color:
			node.color = value
		return
	if node is LineEdit:
		node.text = str(value)
		return
	if node is BaseButton:
		node.set_pressed_no_signal(bool(value))
	elif node is HSlider:
		node.set_value_no_signal(float(value))
		var value_label = entry.get("value_label")
		if value_label and is_instance_valid(value_label):
			value_label.text = "%.2f" % float(value)
	elif node is OptionButton:
		if node.item_count > 0:
			node.select(clampi(int(value), 0, node.item_count - 1))

static func sync_widget_choice(widgets: Dictionary, key: String, options: Array, selected_index: int) -> void:
	if !widgets.has(key):
		return
	var entry: Dictionary = widgets[key]
	var node = entry.get("node")
	if node == null or !(node is OptionButton):
		return
	node.clear()
	for option_text in options:
		node.add_item(str(option_text))
	if node.item_count > 0:
		node.select(clampi(selected_index, 0, node.item_count - 1))

func initialize(loader_node: Node) -> void:
	loader = loader_node
	_diagnostics.status_changed.connect(func(value: String, warning: bool):
		_status.text = value
		_status.add_theme_color_override("font_color", Relay.ERROR if warning else Relay.GREEN)
		_status.visible = !value.is_empty())
	_diagnostics.initialize(loader)
	_performance.initialize(loader)

func _ready() -> void:
	layer = 128
	visible = false
	_build_shell()

func _input(event: InputEvent) -> void:
	if !_capture_mod_id.is_empty():
		if event is InputEventKey and event.pressed and !event.echo:
			get_viewport().set_input_as_handled()
			var kc: int = event.keycode
			if kc == KEY_ESCAPE:
				_cancel_key_capture()
			else:
				_finish_key_capture(kc)
		return
	if loader == null or loader.capturing_key:
		return
	if event is InputEventKey and event.pressed and !event.echo:
		var panel_key: int = loader.get_panel_keycode()
		if event.keycode == panel_key or event.physical_keycode == panel_key:
			toggle()
			get_viewport().set_input_as_handled()

func toggle() -> void:
	if is_open:
		close()
	else:
		open()

func open() -> void:
	if loader == null: return
	is_open = true
	visible = true
	_message("")
	hint_label.text = "[%s]" % loader.get_panel_key_name()
	_previous_mouse_mode = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_patch_human_mouse_override(true)
	_hide_game_hud()
	rebuild()
	if loader != null:
		loader.emit_event("mod_menu_opened", [])

func close() -> void:
	_cancel_install()
	_pages.current_tab = 0
	if _picker != null and _picker.visible:
		_picker.hide()
	_cancel_key_capture()
	is_open = false
	visible = false
	_restore_game_hud()
	_patch_human_mouse_override(false)
	if _previous_mouse_mode >= 0:
		Input.mouse_mode = _previous_mouse_mode
		_previous_mouse_mode = -1
	if loader != null:
		loader._flush_config()
		loader.emit_event("mod_menu_closed", [])

func _hide_game_hud() -> void:
	## Hide the in-match HUD (group "hidehud" + the local human's own UI canvas) while
	## the F9 panel is open so its text never shows through / over / beside the panel.
	## Restored on close unless the player had already hidden the HUD themselves
	## (Globals.hud_hidden / Local Freedom toggle).
	if !is_inside_tree() or (Globals != null and Globals.hud_hidden):
		return
	for node in get_tree().get_nodes_in_group("hidehud"):
		if node == null or !is_instance_valid(node):
			continue
		var iid: int = node.get_instance_id()
		if !_hud_saved.has(iid):
			_hud_saved[iid] = {"node": node, "was": bool(node.visible)}
		if node.visible:
			node.visible = false
	_hide_local_human_ui()

func _hide_local_human_ui() -> void:
	## human_user_interface (CanvasLayer) carries ui_canvas: on-screen key hints, vitals,
	## inventory slots and the held-item name. It is NOT in the "hidehud" group and its
	## script only reacts to Globals.hud_hidden, so hide the CanvasLayer itself while the
	## panel is open. Tracked in _hud_saved under a string key ("kind": "human_hud").
	if Globals == null or Network == null:
		return
	var human: Node = Globals.get_human_by_id(Network.steam_id)
	if human == null or !is_instance_valid(human):
		return
	var hui: Node = human.get_node_or_null("human_user_interface")
	if hui == null or !is_instance_valid(hui):
		return
	var key: String = "human_hud:%d" % hui.get_instance_id()
	if !_hud_saved.has(key):
		_hud_saved[key] = {"node": hui, "was": bool(hui.visible), "kind": "human_hud"}
	if hui.visible:
		hui.visible = false

func _sync_hud_hidden_meta() -> void:
	## Globals.hide_hud() snapshots each hidehud node's current visibility into its
	## "init_visible" meta so Globals.show_hud() can bring it back later. While this panel
	## is open those nodes are hidden by us, so a hide_hud() called now (F2 / Local Freedom
	## Hide HUD) would snapshot false and the HUD could never come back. Rewrite the snapshot
	## to the visibility the nodes had before the panel hid them.
	for iid in _hud_saved.keys():
		var rec = _hud_saved[iid]
		if rec is Dictionary and rec.get("node") != null and is_instance_valid(rec.node):
			if rec.node.has_meta("init_visible"):
				rec.node.set_meta("init_visible", bool(rec.get("was", true)))

func _restore_game_hud() -> void:
	var still_hidden: bool = Globals != null and Globals.hud_hidden
	if still_hidden:
		_sync_hud_hidden_meta()
	for key in _hud_saved.keys():
		var rec = _hud_saved[key]
		if rec is Dictionary and rec.get("node") != null and is_instance_valid(rec.node):
			if str(rec.get("kind", "")) == "human_hud":
				# human_user_interface.gd re-hides ui_canvas itself every frame from
				# Globals.hud_hidden / human.alive, so restore the CanvasLayer to the state
				# it would have had without us (false if the human died while panel was open).
				var hui: Node = rec.node
				var hui_human = hui.get("human")
				var alive_ok: bool = true
				var auth_ok: bool = true
				if hui_human != null and is_instance_valid(hui_human):
					if "alive" in hui_human:
						alive_ok = bool(hui_human.alive)
					if "authority" in hui_human:
						auth_ok = bool(hui_human.authority)
				hui.visible = bool(rec.get("was", true)) and alive_ok and auth_ok
			else:
				# if the player hid the HUD (Local Freedom toggle / hide_hud) while the panel was
				# open, the saved "was visible" state is stale - keep the HUD hidden
				rec.node.visible = false if still_hidden else bool(rec.get("was", true))
	_hud_saved.clear()

func refresh_loader_settings() -> void:
	if hint_label != null and is_instance_valid(hint_label) and loader != null:
		hint_label.text = "[%s]" % loader.get_panel_key_name()
		_diagnostics.refresh_settings()

func _patch_human_mouse_override(value: bool) -> void:
	## The player node force-captures the mouse every physics frame while
	## possessing a Human. The game's own escape hatch is Human.free_mouse_override
	## (used by the wallet / newspaper UIs), so flip that while the panel is open.
	## The loader gate reference-counts holders (F9 panel, console, Items menu, Emote
	## Wheel, vanilla UIs) so two overlays opened in any order restore the cursor
	## correctly when the last one closes.
	if loader == null or !loader.has_method("push_mouse_override"):
		return
	if value:
		loader.push_mouse_override("mod_menu")
	else:
		loader.pop_mouse_override("mod_menu")

func _process(_delta: float) -> void:
	if !is_open: return
	# keep the cursor free even if the local Human respawned while the panel is open
	if Globals.get_level() != null:
		_patch_human_mouse_override(true)
		_hide_game_hud()
		if Globals.hud_hidden and !_hud_saved.is_empty():
			_sync_hud_hidden_meta()
		if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

func on_mods_changed() -> void:
	if !is_open or _rebuild_queued: return
	_rebuild_queued = true
	_do_deferred_rebuild.call_deferred()

func _do_deferred_rebuild() -> void:
	_rebuild_queued = false
	if is_open:
		rebuild()

# ---------------------------------------------------------------- key capture

func _begin_key_capture(mod_id: String, key: String, button: Button) -> void:
	_cancel_key_capture()
	_capture_mod_id = mod_id
	_capture_key = key
	_capture_button = button
	button.text = "PRESS A KEY..."
	loader.capturing_key = true

func _finish_key_capture(keycode: int) -> void:
	var mod_id: String = _capture_mod_id
	var key: String = _capture_key
	var button: Button = _capture_button
	_capture_mod_id = ""
	_capture_key = ""
	_capture_button = null
	loader.capturing_key = false
	loader.set_value(mod_id, key, keycode)
	if button != null and is_instance_valid(button):
		button.text = OS.get_keycode_string(keycode)

func _cancel_key_capture() -> void:
	if _capture_mod_id.is_empty():
		return
	if _capture_button != null and is_instance_valid(_capture_button):
		var value = loader.get_value(_capture_mod_id, _capture_key, KEY_NONE)
		_capture_button.text = OS.get_keycode_string(int(value))
	_capture_mod_id = ""
	_capture_key = ""
	_capture_button = null
	loader.capturing_key = false

# ---------------------------------------------------------------- shell

func _build_shell() -> void:
	root_panel = PanelContainer.new()
	root_panel.name = "Panel"
	root_panel.set_anchors_preset(Control.PRESET_RIGHT_WIDE)
	root_panel.offset_left = -(PANEL_WIDTH + 20.0)
	root_panel.offset_right = -20.0
	root_panel.offset_top = 20.0
	root_panel.offset_bottom = -20.0
	root_panel.theme = THEME
	# Keep the game world from showing through SP's translucent panel texture.
	var backdrop := StyleBoxFlat.new()
	backdrop.bg_color = Color.BLACK
	root_panel.add_theme_stylebox_override("panel", backdrop)
	add_child(root_panel)
	var frame := PanelContainer.new()
	var background := make_panel_style()
	background.set_content_margin_all(16)
	frame.add_theme_stylebox_override("panel", background)
	root_panel.add_child(frame)
	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 8)
	frame.add_child(outer)

	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 8)
	outer.add_child(header)
	var title := Label.new()
	title.text = "SP RELAY"
	title.label_settings = make_title_settings()
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)
	hint_label = Relay.label("", 16, Relay.DIM)
	header.add_child(hint_label)
	header.add_child(Relay.button("Close", close))

	_pages.name = "Pages"
	_pages.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_pages.tab_alignment = TabBar.ALIGNMENT_CENTER
	_pages.add_theme_font_size_override("font_size", 20)
	var inset := THEME.get_stylebox("panel", "Panel").duplicate() as StyleBox
	inset.set_content_margin_all(8)
	_pages.add_theme_stylebox_override("panel", inset)
	outer.add_child(_pages)
	_manager = VBoxContainer.new()
	_manager.name = "MODS"
	_manager.add_theme_constant_override("separation", 8)
	_pages.add_child(_manager)
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 10)
	_manager.add_child(actions)
	_selector = OptionButton.new()
	_selector.name = "ModSelector"
	_selector.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_selector.fit_to_longest_item = false
	_selector.clip_text = true
	_selector.tooltip_text = "Choose an installed mod"
	_selector.item_selected.connect(func(index: int): tabs.current_tab = index)
	actions.add_child(_selector)
	actions.add_child(Relay.button("Install ZIP", _choose_zip))
	_status = Relay.label("", 16)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_manager.add_child(_status)
	_notice = Relay.label("", 16)
	_notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_notice.visible = false
	_manager.add_child(_notice)

	tabs = TabContainer.new()
	tabs.name = "ModTabs"
	tabs.tabs_visible = false
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tabs.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	tabs.tab_changed.connect(func(index: int):
		if index >= 0 and index < _selector.item_count:
			_selector.select(index))
	_manager.add_child(tabs)
	_manager.add_child(HSeparator.new())
	var footer := HBoxContainer.new()
	footer.add_theme_constant_override("separation", 8)
	_manager.add_child(footer)
	footer_label = Relay.label("", 16, Relay.DIM)
	footer_label.clip_text = true
	footer_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	footer.add_child(footer_label)
	footer.add_child(Relay.button("Mods folder", _show_folder))
	footer.add_child(Relay.button("Reload all", _reload_all))
	_build_review(outer)
	_performance.name = "PERFORMANCE"
	_pages.add_child(_performance)
	_diagnostics.name = "DIAGNOSTICS"
	_pages.add_child(_diagnostics)
	_pages.tab_changed.connect(func(index: int):
		_cancel_key_capture()
		if index == _diagnostics.get_index():
			_diagnostics.refresh_mods()
			_diagnostics.scroll_vertical = 0)

func _build_review(outer: VBoxContainer) -> void:
	_review = VBoxContainer.new()
	_review.visible = false
	_review.add_theme_constant_override("separation", 16)
	_review.size_flags_vertical = Control.SIZE_EXPAND_FILL
	outer.add_child(_review)
	_review.add_child(Relay.heading("Install this mod?"))
	_summary = Relay.label("", 15)
	_summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_summary.max_lines_visible = 6
	_review.add_child(_summary)
	_install_warning = Relay.label("", 15, Relay.DIM)
	_install_warning.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_review.add_child(_install_warning)
	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_END
	buttons.add_theme_constant_override("separation", 10)
	_review.add_child(buttons)
	buttons.add_child(Relay.button("Cancel", _cancel_install))
	_install_button = Relay.button("", _confirm_install)
	buttons.add_child(_install_button)

func _show_folder() -> void:
	if DirAccess.make_dir_recursive_absolute(loader.USER_DIR) != OK or OS.shell_open(ProjectSettings.globalize_path(loader.USER_DIR)) != OK:
		_message("Could not open the mods folder.", true)

func _message(value: String, failed := false) -> void:
	_notice.text = value
	_notice.add_theme_color_override("font_color", Relay.ERROR if failed else Relay.GREEN)
	_notice.visible = !value.is_empty()

func _reload_all() -> void:
	_cancel_key_capture()
	loader.reload_mods()
	var issues := _diagnostics.refresh_mods()
	var message := "Reloaded %d mods." % loader.mods.size()
	if loader.mods.any(func(mod): return mod.has_method("_start_compat")):
		message = "Reloaded native mods. Restart to reload imported mods."
	_message(message if issues == 0 else "")

func _choose_zip() -> void:
	_cancel_key_capture()
	if loader.get_recovery_status().safe_mode:
		_message("Safe mode is active. Restart normally to install user mods.", true)
		return
	if _picker == null:
		_picker = FileDialog.new()
		_picker.title = "Install a mod from ZIP"
		_picker.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		_picker.access = FileDialog.ACCESS_FILESYSTEM
		_picker.use_native_dialog = true
		_picker.add_filter("*.zip", "ZIP archives")
		_picker.file_selected.connect(_preview_zip)
		add_child(_picker)
	_picker.popup_centered_clamped(Vector2i(720, 480))

func _preview_zip(path: String) -> void:
	if !is_open:
		return
	var info := Installer.inspect(path)
	if !info.ok:
		_message(info.error, true)
		return
	_pending_path = path
	_pending_digest = info.digest
	_summary.text = "%s\n%s\n%d file(s)   ·   %s unpacked" % [info.id, path.get_file(), info.count, String.humanize_size(info.total)]
	_install_warning.text = "Only install mods you trust. Scripts run with your Windows account’s permissions and can affect multiplayer.\n\n"
	if info.has("compat"):
		var format_label := "Autoload" if info.compat.kind == "autoload" else "SPModLoader entry"
		_summary.text = "%s   ·   %s\n" % [format_label, info.compat.node_name] + _summary.text
		_install_warning.text += "Relay reloads native mods now and starts this mod on the next game launch. It skips bundled loaders and leaves override.cfg untouched."
		_install_button.text = "INSTALL FOR NEXT LAUNCH"
	else:
		_install_warning.text += "Installing reloads native mods and may enable this one immediately."
		_install_button.text = "INSTALL AND RELOAD"
	_pages.hide()
	_review.show()

func _cancel_install() -> void:
	_pending_path = ""
	_pending_digest = ""
	_review.hide()
	_pages.show()

func _confirm_install() -> void:
	if !is_open or _pending_path.is_empty():
		return
	var path := _pending_path
	var digest := _pending_digest
	_cancel_install()
	var result := Installer.install(path, digest)
	if !result.ok:
		_message(result.error, true)
		return
	var id: String = result.id
	loader.reload_mods()
	var mod = loader.get_mod(id)
	if mod == null:
		_message("Installed. " + Diagnostics.load_failure(loader.get_dependency_plan(), id), true)
		return
	_select_after_reload = id
	on_mods_changed()
	var imported: bool = mod.has_method("_start_compat")
	if imported:
		loader.set_mod_enabled(id, true)
	var reason: String = loader.get_mod_reason(id)
	if !reason.is_empty():
		_message("Installed %s. %s" % [id, reason], true)
	elif imported:
		_message("Installed %s. Restart the game to apply your selection." % id)
	else:
		_message("Installed %s." % id)

func rebuild() -> void:
	if tabs == null or loader == null:
		return
	_diagnostics.refresh_mods()
	_cancel_key_capture()
	var current := tabs.get_current_tab_control()
	var keep := _select_after_reload
	_select_after_reload = ""
	var scroll_y := 0
	if keep.is_empty() and current != null:
		keep = current.get_meta("mod_id", "")
		var old_scroll := current.find_child("SettingsScroll", true, false) as ScrollContainer
		if old_scroll:
			scroll_y = old_scroll.scroll_vertical
	for child in tabs.get_children():
		tabs.remove_child(child)
		child.queue_free()
	_selector.clear()
	_widgets.clear()
	_log_labels.clear()
	var selected := 0
	var enabled_count := 0
	for mod in loader.mods:
		var index := _selector.item_count
		if loader.is_mod_enabled(mod.mod_id):
			enabled_count += 1
		_selector.add_item(tab_title_for(mod))
		_selector.set_item_tooltip(index, mod.mod_id)
		var page := _build_mod_page(mod)
		tabs.add_child(page, true)
		if mod.mod_id == keep:
			selected = index
			var scroll := page.find_child("SettingsScroll", true, false) as ScrollContainer
			if scroll:
				scroll.set_deferred("scroll_vertical", scroll_y)
	_selector.disabled = _selector.item_count == 0
	if _selector.disabled:
		_selector.text = "No mods installed"
	else:
		tabs.current_tab = selected
		_selector.select(selected)
	footer_label.text = "%d/%d enabled" % [enabled_count, loader.mods.size()]

func _build_mod_page(mod) -> Control:
	var mod_id: String = mod.mod_id
	var enabled: bool = loader.is_mod_enabled(mod_id)
	var imported: bool = mod.has_method("_start_compat")
	_widgets[mod_id] = {}
	var widgets: Dictionary = _widgets[mod_id]
	var page := VBoxContainer.new()
	page.name = tab_title_for(mod)
	page.set_meta("mod_id", mod_id)
	page.add_theme_constant_override("separation", 10)

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 10)
	page.add_child(head)
	var toggle := CheckButton.new()
	toggle.text = "Next launch" if imported else ("Enabled" if enabled else "Disabled")
	toggle.add_theme_font_size_override("font_size", 18)
	toggle.button_pressed = bool(loader.mod_enabled.get(mod_id, false)) if imported else enabled
	toggle.toggled.connect(func(on: bool): loader.set_mod_enabled(mod_id, on))
	head.add_child(toggle)
	var author := Relay.label(version_and_author(mod), 15, Relay.DIM)
	author.tooltip_text = author.text
	author.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	author.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	head.add_child(author)
	var details := Relay.button("Details")
	details.toggle_mode = true
	head.add_child(details)
	if !imported:
		head.add_child(Relay.button("Reload", func():
			var ok: bool = loader.reload_mod(mod_id)
			_message("Mod reloaded." if ok else Diagnostics.load_failure(loader.get_dependency_plan(), mod_id), !ok)))
	page.add_child(HSeparator.new())
	var scroll := ScrollContainer.new()
	scroll.name = "SettingsScroll"
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	page.add_child(scroll)
	var body := VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 12)
	scroll.add_child(body)
	if imported:
		body.add_child(startup_note(enabled, toggle.button_pressed, 16))

	var about := VBoxContainer.new()
	about.add_theme_constant_override("separation", 8)
	about.visible = !enabled
	details.button_pressed = about.visible
	if about.visible: details.text = "HIDE"
	details.toggled.connect(func(show_details: bool):
		details.text = "HIDE" if show_details else "DETAILS"
		about.visible = show_details
		scroll.scroll_vertical = 0)
	body.add_child(about)
	var desc := Relay.label(mod.mod_description, 16, Relay.DIM)
	desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desc.visible = !desc.text.is_empty()
	about.add_child(desc)
	about.add_child(Relay.heading("Activity"))
	var log_label := Relay.label(loader.get_log_display(mod_id), 13, Relay.GREEN)
	log_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	about.add_child(log_label)
	_log_labels[mod_id] = log_label
	var reason: String = loader.get_mod_reason(mod_id)
	var notes: Array = loader.get_mod_warnings(mod_id)
	if !reason.is_empty() or !notes.is_empty():
		if !reason.is_empty():
			notes = [reason] + notes
		var warning := Relay.label("\n".join(PackedStringArray(notes)), 13, Relay.ERROR)
		warning.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		body.add_child(warning)

	var controls := VBoxContainer.new()
	controls.add_theme_constant_override("separation", 14)
	if !enabled:
		controls.modulate = Color(1, 1, 1, 0.45)
	body.add_child(controls)
	for def: Dictionary in loader.mod_controls.get(mod_id, []):
		var row: Control = build_control_row(loader, mod_id, def, widgets, _begin_key_capture, 18)
		if row:
			controls.add_child(row)
		if def.get("type", "") in loader.CONTROL_VALUE_TYPES and widgets.has(def.get("key", "")):
			apply_widget_disabled(widgets[def.get("key", "")].get("node"), bool(def.get("disabled", false)))
	var items_section: Control = ITEM_MENU.build_mod_items(loader, mod_id, Callable(loader, "_spawn_item_from_mod_ui"))
	if items_section != null:
		controls.add_child(items_section)
	var chars_section: Control = CHAR_MENU.build_mod_characters(loader, mod_id, Callable(loader, "_on_mod_character_ui"))
	if chars_section != null:
		controls.add_child(chars_section)
	return page

func update_mod_log(mod_id: String, text: String) -> void:
	if _log_labels.has(mod_id) and is_instance_valid(_log_labels[mod_id]):
		_log_labels[mod_id].text = text

func sync_control(mod_id: String, key: String, value) -> void:
	if _widgets.has(mod_id):
		sync_widget_value(_widgets[mod_id], key, value)

func sync_choice(mod_id: String, key: String, options: Array, selected_index: int) -> void:
	if _widgets.has(mod_id):
		sync_widget_choice(_widgets[mod_id], key, options, selected_index)

func set_control_disabled(mod_id: String, key: String, disabled: bool) -> void:
	if _widgets.has(mod_id) and _widgets[mod_id].has(key):
		apply_widget_disabled(_widgets[mod_id][key].get("node"), disabled)
