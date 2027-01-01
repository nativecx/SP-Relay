extends "res://main/menu_tab.gd"
## MODS page injected into the main menu's TabContainer.
## Game theme (primary_theme + panel_bg). Loader settings + profiles on top,
## then one TabContainer tab per mod so each mod's options live on their own tab.

const MENU: GDScript = preload("res://mods/mod_menu.gd")
const ITEM_MENU: GDScript = preload("res://mods/mod_item_menu.gd")
const CHAR_MENU: GDScript = preload("res://mods/mod_char_menu.gd")
const THEME: Theme = preload("res://assets/theme/primary_theme.tres")
const COLOR_DIM: Color = Color(1, 1, 1, 0.55)
const LOADER_CAPTURE_ID: String = "__loader__"

var loader: Node = null
var mods_tabs: TabContainer = null
var footer_label: Label = null
var hint_label: Label = null
var auto_modded_check: CheckButton = null
var panel_key_button: Button = null
var panic_key_button: Button = null
var console_key_button: Button = null
var online_guard_check: CheckButton = null
var status_label: Label = null
var _status_timer: float = 0.0
var _profile_option: OptionButton = null
var _profile_name_edit: LineEdit = null
var _profile_partial: CheckButton = null

var _widgets: Dictionary = {}
var _log_labels: Dictionary = {}
var _built: bool = false
var _rebuild_queued: bool = false
var _capture_mod_id: String = ""
var _capture_key: String = ""
var _capture_button: Button = null


func setup(loader_node: Node) -> void:
	loader = loader_node
	theme = THEME
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_build_shell()
	_built = true
	rebuild()
	_refresh_profiles()

func on_switch(current: bool) -> void:
	if !current:
		_cancel_key_capture()
	elif _built:
		rebuild()
		_refresh_profiles()

func on_mods_changed() -> void:
	if !is_inside_tree() or !visible or _rebuild_queued: return
	_rebuild_queued = true
	_do_deferred_rebuild.call_deferred()

func _do_deferred_rebuild() -> void:
	_rebuild_queued = false
	if visible:
		rebuild()

func refresh_loader_settings() -> void:
	if loader == null:
		return
	if auto_modded_check != null and is_instance_valid(auto_modded_check):
		auto_modded_check.set_pressed_no_signal(bool(loader.loader_settings.get("auto_modded_tag", true)))
	if panel_key_button != null and is_instance_valid(panel_key_button) and _capture_mod_id.is_empty():
		panel_key_button.text = loader.get_panel_key_name()
	if panic_key_button != null and is_instance_valid(panic_key_button) and _capture_mod_id.is_empty():
		panic_key_button.text = loader.get_panic_key_name()
	if console_key_button != null and is_instance_valid(console_key_button) and _capture_mod_id.is_empty():
		console_key_button.text = loader.get_console_key_name()
	if hint_label != null and is_instance_valid(hint_label):
		hint_label.text = "%s — quick panel  ·  %s — debug console" % [loader.get_panel_key_name(), loader.get_console_key_name()]
	if online_guard_check != null and is_instance_valid(online_guard_check):
		online_guard_check.set_pressed_no_signal(bool(loader.loader_settings.get("auto_disable_online_unsafe", true)))
	_update_status_label()

func _process(delta: float) -> void:
	if !visible or loader == null:
		return
	_status_timer -= delta
	if _status_timer > 0.0:
		return
	_status_timer = 0.5
	_update_status_label()

func _update_status_label() -> void:
	if status_label == null or !is_instance_valid(status_label):
		return
	var patch_names: Array = []
	if loader.has_method("get_active_patches"):
		patch_names = loader.get_active_patches().keys()
	patch_names.sort()
	var modnet_text: String = "ModNet: n/a"
	if ModNet != null and is_instance_valid(ModNet):
		var synced: Array = ModNet.get_synced_peers()
		var pending: int = 0
		if ModNet.has_method("get_peer_list"):
			for pinfo in ModNet.get_peer_list():
				if !bool(pinfo.get("synced", false)):
					pending += 1
		modnet_text = "ModNet: %d synced, %d pending" % [synced.size(), pending]
	status_label.text = "Patches: %s  ·  %s" % [(", ".join(PackedStringArray(patch_names)) if !patch_names.is_empty() else "none"), modnet_text]

func _input(event: InputEvent) -> void:
	if !visible:
		return
	if _capture_mod_id.is_empty():
		return
	if event is InputEventKey and event.pressed and !event.echo:
		get_viewport().set_input_as_handled()
		var kc: int = event.keycode if event.keycode != KEY_NONE else event.physical_keycode
		if kc == KEY_ESCAPE:
			_cancel_key_capture()
		elif kc > KEY_NONE:
			_finish_key_capture(kc)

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
	root.add_theme_constant_override("separation", 6)
	margin.add_child(root)

	var header: HBoxContainer = HBoxContainer.new()
	root.add_child(header)
	var title: Label = Label.new()
	title.text = "MODS"
	title.label_settings = MENU.make_title_settings()
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)
	hint_label = Label.new()
	hint_label.text = "F9 — quick panel  ·  F2 — debug console"
	hint_label.add_theme_font_size_override("font_size", 13)
	hint_label.add_theme_color_override("font_color", COLOR_DIM)
	hint_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	header.add_child(hint_label)

	var sep: HSeparator = HSeparator.new()
	root.add_child(sep)

	# loader-level settings row
	var loader_row: HBoxContainer = HBoxContainer.new()
	loader_row.add_theme_constant_override("separation", 12)
	root.add_child(loader_row)
	online_guard_check = CheckButton.new()
	online_guard_check.text = "Block non-safe mods online"
	online_guard_check.tooltip_text = "Auto-disables mods marked online_safe = false while in an online lobby"
	online_guard_check.button_pressed = bool(loader.loader_settings.get("auto_disable_online_unsafe", true))
	loader_row.add_child(online_guard_check)
	online_guard_check.toggled.connect(func(on: bool): loader.set_loader_setting("auto_disable_online_unsafe", on))
	auto_modded_check = CheckButton.new()
	auto_modded_check.text = "Auto-tag lobbies as MODDED when hosting"
	auto_modded_check.button_pressed = bool(loader.loader_settings.get("auto_modded_tag", true))
	auto_modded_check.tooltip_text = "Ticks the game's own 'Modded Lobby' checkbox for you on the Host tab."
	loader_row.add_child(auto_modded_check)
	auto_modded_check.toggled.connect(func(on: bool): loader.set_loader_setting("auto_modded_tag", on))
	# hotkeys row: quick panel / panic / debug console (the loader keeps the three distinct)
	var keys_row: HBoxContainer = HBoxContainer.new()
	keys_row.add_theme_constant_override("separation", 12)
	root.add_child(keys_row)
	keys_row.add_child(_key_label("Quick panel key", "Toggles the mod panel in-game"))
	panel_key_button = _key_button(loader.get_panel_key_name(), 120)
	keys_row.add_child(panel_key_button)
	panel_key_button.pressed.connect(func(): _begin_key_capture(LOADER_CAPTURE_ID, "quick_panel_key", panel_key_button))
	var panic_hint := "Disable native mods immediately. Restart the game to stop imported mods."
	keys_row.add_child(_key_label("Panic key", panic_hint))
	panic_key_button = _key_button(loader.get_panic_key_name(), 120)
	panic_key_button.tooltip_text = panic_hint
	keys_row.add_child(panic_key_button)
	panic_key_button.pressed.connect(func(): _begin_key_capture(LOADER_CAPTURE_ID, "panic_key", panic_key_button))
	keys_row.add_child(_key_label("Debug console key", "Opens the ModLoader debug console in-game"))
	console_key_button = _key_button(loader.get_console_key_name(), 120)
	console_key_button.tooltip_text = "Activity feed, status pane and commands"
	keys_row.add_child(console_key_button)
	console_key_button.pressed.connect(func(): _begin_key_capture(LOADER_CAPTURE_ID, "debug_console_key", console_key_button))

	# profiles + hot reload row
	var profiles_row: HBoxContainer = HBoxContainer.new()
	profiles_row.add_theme_constant_override("separation", 8)
	root.add_child(profiles_row)
	var prof_label: Label = Label.new()
	prof_label.text = "Profile"
	prof_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	profiles_row.add_child(prof_label)
	_profile_option = OptionButton.new()
	_profile_option.custom_minimum_size = Vector2(160, 0)
	_profile_option.clip_text = true
	profiles_row.add_child(_profile_option)
	_profile_option.item_selected.connect(_on_profile_selected)
	_profile_name_edit = LineEdit.new()
	_profile_name_edit.placeholder_text = "profile name"
	_profile_name_edit.custom_minimum_size = Vector2(160, 0)
	profiles_row.add_child(_profile_name_edit)
	var save_btn: Button = Button.new()
	save_btn.text = "SAVE"
	save_btn.tooltip_text = "Snapshot all mod states + control values under this name"
	save_btn.pressed.connect(_on_profile_save)
	profiles_row.add_child(save_btn)
	var apply_btn: Button = Button.new()
	apply_btn.text = "APPLY"
	apply_btn.tooltip_text = "Apply the selected profile"
	apply_btn.pressed.connect(_on_profile_apply)
	profiles_row.add_child(apply_btn)
	var del_btn: Button = Button.new()
	del_btn.text = "DELETE"
	del_btn.pressed.connect(_on_profile_delete)
	profiles_row.add_child(del_btn)
	_profile_partial = CheckButton.new()
	_profile_partial.text = "Partial"
	_profile_partial.tooltip_text = "APPLY only touches mods present in the profile; their values are merged into current settings"
	profiles_row.add_child(_profile_partial)
	var spacer2: Control = Control.new()
	spacer2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	profiles_row.add_child(spacer2)
	var reload_btn: Button = Button.new()
	reload_btn.text = "RELOAD MODS"
	reload_btn.tooltip_text = "Reload native mods. Imported mods need a game restart."
	reload_btn.pressed.connect(func(): loader.reload_mods())
	profiles_row.add_child(reload_btn)

	# one tab per mod
	status_label = Label.new()
	status_label.add_theme_font_size_override("font_size", 11)
	status_label.add_theme_color_override("font_color", COLOR_DIM)
	root.add_child(status_label)

	mods_tabs = TabContainer.new()
	mods_tabs.name = "ModTabs"
	mods_tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mods_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mods_tabs.add_theme_font_size_override("font_size", 20)
	mods_tabs.add_theme_constant_override("tab_separation", 14)
	mods_tabs.add_theme_constant_override("side_margin", 4)
	mods_tabs.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	root.add_child(mods_tabs)

	footer_label = Label.new()
	footer_label.add_theme_color_override("font_color", COLOR_DIM)
	footer_label.add_theme_font_size_override("font_size", 11)
	footer_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(footer_label)

# ---------------------------------------------------------------- mod tabs

func rebuild() -> void:
	if mods_tabs == null or loader == null: return
	var keep_mod_id: String = ""
	var current_index: int = mods_tabs.current_tab
	if mods_tabs.get_tab_count() > 0:
		var current_page: Node = mods_tabs.get_current_tab_control()
		if current_page != null and current_page.has_meta("mod_id"):
			keep_mod_id = str(current_page.get_meta("mod_id"))
	_cancel_key_capture()
	for child in mods_tabs.get_children():
		mods_tabs.remove_child(child)
		child.queue_free()
	_widgets.clear()
	_log_labels.clear()
	var select_index: int = clampi(current_index, 0, maxi(0, loader.mods.size() - 1))
	var index: int = 0
	for mod in loader.mods:
		var page: Control = _build_mod_page(mod)
		mods_tabs.add_child(page)
		if mod.mod_id == keep_mod_id:
			select_index = index
		index += 1
	if mods_tabs.get_tab_count() > 0:
		mods_tabs.current_tab = clampi(select_index, 0, mods_tabs.get_tab_count() - 1)
	footer_label.text = "%d mod(s) loaded  ·  drop-in folder: %s" % [loader.mods.size(), ProjectSettings.globalize_path(loader.USER_DIR)]
	refresh_loader_settings()

func _build_mod_page(mod) -> Control:
	var mod_id: String = mod.mod_id
	var enabled: bool = loader.is_mod_enabled(mod_id)
	var imported: bool = mod.has_method("_start_compat")
	_widgets[mod_id] = {}
	var widgets: Dictionary = _widgets[mod_id]

	var page: MarginContainer = MarginContainer.new()
	page.name = MENU.tab_title_for(mod)
	page.set_meta("mod_id", mod_id)
	page.add_theme_constant_override("margin_left", 8)
	page.add_theme_constant_override("margin_right", 8)
	page.add_theme_constant_override("margin_top", 10)
	page.add_theme_constant_override("margin_bottom", 4)
	var box: VBoxContainer = VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	page.add_child(box)

	var head: HBoxContainer = HBoxContainer.new()
	box.add_child(head)
	var toggle: CheckButton = CheckButton.new()
	toggle.text = "Next launch" if imported else "Enabled"
	toggle.button_pressed = bool(loader.mod_enabled.get(mod_id, false)) if imported else enabled
	head.add_child(toggle)
	toggle.toggled.connect(func(on: bool): loader.set_mod_enabled(mod_id, on))
	var spacer: Control = Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(spacer)
	var sub_label: Label = Label.new()
	sub_label.text = "%s · %s" % [MENU.version_and_author(mod), mod_id]
	if imported:
		sub_label.tooltip_text = sub_label.text
		sub_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		sub_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sub_label.add_theme_font_size_override("font_size", 12)
	sub_label.add_theme_color_override("font_color", COLOR_DIM)
	sub_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	head.add_child(sub_label)
	if imported:
		box.add_child(MENU.startup_note(enabled, toggle.button_pressed, 13))
	else:
		var reload_btn: Button = Button.new()
		reload_btn.text = "RELOAD"
		reload_btn.tooltip_text = "Hot-reload this mod from disk (other mods keep running)"
		reload_btn.add_theme_font_size_override("font_size", 12)
		reload_btn.pressed.connect(func(): loader.reload_mod(mod_id))
		head.add_child(reload_btn)

	if !mod.mod_description.is_empty():
		var desc: Label = Label.new()
		desc.text = mod.mod_description
		desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		desc.add_theme_font_size_override("font_size", 13)
		desc.add_theme_color_override("font_color", COLOR_DIM)
		box.add_child(desc)

	var reason: String = loader.get_mod_reason(mod_id)
	if !reason.is_empty():
		var reason_label: Label = Label.new()
		reason_label.text = "BLOCKED — " + reason
		reason_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		reason_label.add_theme_font_size_override("font_size", 13)
		reason_label.add_theme_color_override("font_color", Color(1.0, 0.55, 0.4))
		box.add_child(reason_label)
	var warnings: Array = loader.get_mod_warnings(mod_id)
	if !warnings.is_empty():
		var warn_label: Label = Label.new()
		warn_label.text = "Notes: " + "; ".join(PackedStringArray(warnings))
		warn_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		warn_label.add_theme_font_size_override("font_size", 13)
		warn_label.add_theme_color_override("font_color", Color(1.0, 0.8, 0.45))
		box.add_child(warn_label)

	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	box.add_child(scroll)
	var columns: HBoxContainer = HBoxContainer.new()
	columns.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	columns.add_theme_constant_override("separation", 24)
	scroll.add_child(columns)
	var controls: VBoxContainer = VBoxContainer.new()
	controls.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	controls.size_flags_stretch_ratio = 1.25
	controls.add_theme_constant_override("separation", 4)
	if !enabled:
		controls.modulate = Color(1, 1, 1, 0.45)
	columns.add_child(controls)
	for def: Dictionary in loader.mod_controls.get(mod_id, []):
		var row: Control = MENU.build_control_row(loader, mod_id, def, widgets, _begin_key_capture, 0)
		if row:
			controls.add_child(row)
		if def.get("type", "") in loader.CONTROL_VALUE_TYPES and widgets.has(def.get("key", "")):
			MENU.apply_widget_disabled(widgets[def.get("key", "")].get("node"), bool(def.get("disabled", false)))
	var items_section: Control = ITEM_MENU.build_mod_items(loader, mod_id, Callable(loader, "_spawn_item_from_mod_ui"))
	if items_section != null:
		controls.add_child(items_section)
	var chars_section: Control = CHAR_MENU.build_mod_characters(loader, mod_id, Callable(loader, "_on_mod_character_ui"))
	if chars_section != null:
		controls.add_child(chars_section)
	var side: Control = Control.new()
	side.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	side.size_flags_stretch_ratio = 0.9
	side.mouse_filter = Control.MOUSE_FILTER_IGNORE
	columns.add_child(side)

	var log_head: Label = Label.new()
	log_head.text = "LOG"
	log_head.add_theme_font_size_override("font_size", 11)
	log_head.add_theme_color_override("font_color", COLOR_DIM)
	box.add_child(log_head)
	var log_label: Label = Label.new()
	log_label.text = loader.get_log_display(mod_id)
	log_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	log_label.add_theme_font_size_override("font_size", 11)
	log_label.add_theme_color_override("font_color", Color(0.7, 0.85, 0.75, 0.85))
	box.add_child(log_label)
	_log_labels[mod_id] = log_label
	return page

func update_mod_log(mod_id: String, text: String) -> void:
	if _log_labels.has(mod_id) and is_instance_valid(_log_labels[mod_id]):
		_log_labels[mod_id].text = text

# ---------------------------------------------------------------- profiles

func _selected_profile_name() -> String:
	if _profile_option == null or _profile_option.item_count == 0:
		return ""
	if _profile_option.selected <= 0:
		return ""
	return _profile_option.get_item_text(_profile_option.selected)

func on_profiles_changed() -> void:
	_refresh_profiles()

func _refresh_profiles(select_name: String = "") -> void:
	if _profile_option == null or !is_instance_valid(_profile_option) or loader == null:
		return
	var keep: String = select_name if !select_name.is_empty() else _selected_profile_name()
	_profile_option.clear()
	_profile_option.add_item("—")
	for pname in loader.get_profile_names():
		_profile_option.add_item(str(pname))
	var idx: int = 0
	if !keep.is_empty():
		for i in range(1, _profile_option.item_count):
			if _profile_option.get_item_text(i) == keep:
				idx = i
				break
	_profile_option.select(clampi(idx, 0, _profile_option.item_count - 1))

func _on_profile_selected(index: int) -> void:
	if index > 0 and _profile_name_edit != null and is_instance_valid(_profile_name_edit):
		_profile_name_edit.text = _profile_option.get_item_text(index)

func _on_profile_save() -> void:
	var pname: String = _profile_name_edit.text.strip_edges() if _profile_name_edit != null else ""
	if pname.is_empty():
		pname = _selected_profile_name()
	if pname.is_empty():
		pname = "Profile %d" % (loader.get_profile_names().size() + 1)
	var saved: String = loader.save_profile(pname)
	if !saved.is_empty():
		_profile_name_edit.text = saved
		_refresh_profiles(saved)

func _on_profile_apply() -> void:
	var pname: String = _selected_profile_name()
	if pname.is_empty():
		return
	var partial: bool = _profile_partial != null and is_instance_valid(_profile_partial) and _profile_partial.button_pressed
	loader.apply_profile(pname, partial)
	_refresh_profiles(pname)

func _on_profile_delete() -> void:
	var pname: String = _selected_profile_name()
	if pname.is_empty():
		return
	loader.delete_profile(pname)
	_refresh_profiles()

# ---------------------------------------------------------------- key capture

func _loader_key_name(key: String) -> String:
	match key:
		"panic_key":
			return loader.get_panic_key_name()
		"debug_console_key":
			return loader.get_console_key_name()
	return loader.get_panel_key_name()

func _key_label(text: String, tip: String) -> Label:
	var label: Label = Label.new()
	label.text = text
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.tooltip_text = tip
	return label

func _key_button(text: String, min_width: float) -> Button:
	var button: Button = Button.new()
	button.custom_minimum_size = Vector2(min_width, 0)
	button.text = text
	return button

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
	if mod_id == LOADER_CAPTURE_ID:
		loader.set_loader_setting(key, keycode)
		# shows the key the loader actually kept (a refused key keeps the old binding)
		refresh_loader_settings()
	else:
		loader.set_value(mod_id, key, keycode)
		if button != null and is_instance_valid(button):
			button.text = OS.get_keycode_string(keycode)

func _cancel_key_capture() -> void:
	if _capture_mod_id.is_empty():
		return
	if _capture_button != null and is_instance_valid(_capture_button):
		if _capture_mod_id == LOADER_CAPTURE_ID:
			_capture_button.text = _loader_key_name(_capture_key)
		else:
			var value = loader.get_value(_capture_mod_id, _capture_key, KEY_NONE)
			_capture_button.text = OS.get_keycode_string(int(value))
	_capture_mod_id = ""
	_capture_key = ""
	_capture_button = null
	loader.capturing_key = false

# ---------------------------------------------------------------- widget sync

func sync_control(mod_id: String, key: String, value) -> void:
	if _widgets.has(mod_id):
		MENU.sync_widget_value(_widgets[mod_id], key, value)

func sync_choice(mod_id: String, key: String, options: Array, selected_index: int) -> void:
	if _widgets.has(mod_id):
		MENU.sync_widget_choice(_widgets[mod_id], key, options, selected_index)

func set_control_disabled(mod_id: String, key: String, disabled: bool) -> void:
	if _widgets.has(mod_id) and _widgets[mod_id].has(key):
		MENU.apply_widget_disabled(_widgets[mod_id][key].get("node"), disabled)
