extends CanvasLayer
## Core-owned "Items" overlay + per-mod item section builder (game style, API 6).
##
## Where it shows up:
##  - Inside every mod's own tab (MODS page + F9 panel): the items the mod registered,
##    with a SPAWN button. Enabled in a match (F9 panel), browse-only in the main menu.
##  - ADMIN MENU (in-match): a MOD ITEMS page (tab buttons ITEMS / MOD ITEMS in the right
##    column) lists every registered item as game buttons; the admin menu filter works on it.
##  - In a match: pause menu -> SPAWN ITEM opens the full-page ITEMS overlay (Spawn /
##    Remove last, Esc closes). Clicking SPAWN closes the overlay so the item is visible.
##
## Style: the game's own theme (assets/theme/primary_theme.tres), the same opaque black
## backdrop + panel_bg page as the main menu tabs, CustomButton buttons, white / dim text.

const MOD_UTIL: GDScript = preload("res://mods/mod_util.gd")
const THEME: Theme = preload("res://assets/theme/primary_theme.tres")
const BTN_SCENE: PackedScene = preload("res://interface/custom_button.tscn")
const COLOR_DIM: Color = Color(1, 1, 1, 0.66)
const COLOR_FAINT: Color = Color(1, 1, 1, 0.46)

var loader: Node = null
var is_open: bool = false
var _list: VBoxContainer = null
var _status_label: Label = null
var _remove_btn: Button = null
var _remove_all_btn: Button = null
var _last_ids: Array = []
var _previous_mouse_mode: int = -1


func initialize(loader_node: Node) -> void:
	loader = loader_node


func _ready() -> void:
	layer = 127
	visible = false
	_build_shell()


# ---------------------------------------------------------------- shell (overlay)

func _build_shell() -> void:
	var root: Control = Control.new()
	root.name = "root"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.theme = THEME
	root.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(root)

	# opaque backdrop first (same look as the main menu: black page + panel_bg)
	var backdrop: ColorRect = ColorRect.new()
	backdrop.name = "backdrop"
	backdrop.color = Color(0.0, 0.0, 0.0, 0.97)
	backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	root.add_child(backdrop)

	var panel: Panel = Panel.new()
	panel.name = "panel"
	panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	panel.add_theme_stylebox_override("panel", MOD_UTIL.make_panel_style())
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	root.add_child(panel)

	var margin: MarginContainer = MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 64)
	margin.add_theme_constant_override("margin_right", 64)
	margin.add_theme_constant_override("margin_top", 30)
	margin.add_theme_constant_override("margin_bottom", 26)
	panel.add_child(margin)

	var col: VBoxContainer = VBoxContainer.new()
	col.add_theme_constant_override("separation", 8)
	margin.add_child(col)

	var header: HBoxContainer = HBoxContainer.new()
	col.add_child(header)
	var title: Label = Label.new()
	title.text = "ITEMS"
	title.label_settings = MOD_UTIL.make_title_settings()
	header.add_child(title)
	var spacer: Control = Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(spacer)
	var hint: Label = Label.new()
	hint.text = "[Esc] close"
	hint.add_theme_font_size_override("font_size", 12)
	hint.add_theme_color_override("font_color", COLOR_DIM)
	hint.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(hint)

	var sub: Label = Label.new()
	sub.text = "Spawn custom items from your mod packs. Spawned items sync to modded clients that run the same pack."
	sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sub.add_theme_font_size_override("font_size", 13)
	sub.add_theme_color_override("font_color", COLOR_DIM)
	col.add_child(sub)
	col.add_child(HSeparator.new())

	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	col.add_child(scroll)
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 10)
	scroll.add_child(_list)

	var footer: HBoxContainer = HBoxContainer.new()
	footer.add_theme_constant_override("separation", 10)
	col.add_child(footer)
	_status_label = Label.new()
	_status_label.text = ""
	_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_label.clip_text = true
	_status_label.add_theme_font_size_override("font_size", 12)
	_status_label.add_theme_color_override("font_color", COLOR_DIM)
	_status_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	footer.add_child(_status_label)
	_remove_btn = _make_button("REMOVE LAST", 180.0)
	_remove_btn.pressed.connect(remove_last_spawned)
	footer.add_child(_remove_btn)
	_remove_all_btn = _make_button("REMOVE ALL", 170.0)
	_remove_all_btn.pressed.connect(remove_all_spawned)
	footer.add_child(_remove_all_btn)
	var close_btn: Button = _make_button("CLOSE", 150.0)
	close_btn.pressed.connect(func():
		if loader != null:
			loader.close_item_menu())
	footer.add_child(close_btn)
	_update_footer()


func _make_button(text: String, min_width: float) -> Button:
	var btn: Button = BTN_SCENE.instantiate()
	btn.text = text
	btn.custom_minimum_size = Vector2(min_width, 36)
	return btn


# ---------------------------------------------------------------- open / close

func open() -> void:
	if loader == null:
		return
	is_open = true
	visible = true
	_status_label.text = ""
	_previous_mouse_mode = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_patch_human_mouse_override(true)
	rebuild()


func close() -> void:
	is_open = false
	visible = false
	_patch_human_mouse_override(false)
	if _previous_mouse_mode >= 0:
		Input.mouse_mode = _previous_mouse_mode
		_previous_mouse_mode = -1
	# Always resync the gameplay input guard here: SPAWN closes the overlay directly
	# (not through loader.close_item_menu), and without this every action stayed
	# suspended after the first spawn - the player could not move.
	if loader != null and loader.has_method("_sync_console_input_guard"):
		loader._sync_console_input_guard()


func _patch_human_mouse_override(value: bool) -> void:
	## The player force-captures the mouse every physics frame while possessing a Human;
	## Human.free_mouse_override is the game's own escape hatch (wallet / newspaper UIs).
	## Routed through the loader's shared gate so stacked overlays restore correctly.
	if loader == null or !loader.has_method("push_mouse_override"):
		return
	if value:
		loader.push_mouse_override("item_menu")
	else:
		loader.pop_mouse_override("item_menu")


func _process(_delta: float) -> void:
	if !is_open:
		return
	# keep the cursor free even if the local Human respawned while the overlay is open
	if Globals.get_level() != null:
		_patch_human_mouse_override(true)
		if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


# ---------------------------------------------------------------- rows + actions

func rebuild() -> void:
	if _list == null:
		return
	for c in _list.get_children():
		_list.remove_child(c)
		c.queue_free()
	var items: Array = loader.get_registered_items() if loader != null else []
	if items.is_empty():
		_list.add_child(_empty_label())
	else:
		var in_level: bool = loader != null and bool(loader.item_spawn_available())
		var last_key: String = str(loader.get_last_spawned_item_key()) if loader != null else ""
		for it in items:
			_list.add_child(_make_row(it, in_level, _on_row_spawn, last_key))
	_update_footer()


func on_items_changed() -> void:
	if is_open:
		rebuild()


func spawn_from_menu(item_key: String) -> String:
	## Spawns one registered item in front of the local player, closes the overlay on
	## success and returns the ModNet object id ("" when refused / not in a match).
	if loader == null or !bool(loader.item_spawn_available()):
		_set_status("Join a match to spawn items.")
		return ""
	var key: String = str(item_key)
	var oid: String = str(loader.spawn_item_in_front(key))
	if oid.is_empty():
		_set_status("Could not spawn that item.")
		return ""
	_last_ids.append(oid)
	_set_status("Spawned %s." % _display_name(key))
	_update_footer()
	if is_open:
		close()
	return oid


func remove_last_spawned() -> void:
	while !_last_ids.is_empty():
		var oid: String = str(_last_ids.pop_back())
		var node = ModNet.get_synced_object(oid) if ModNet != null else null
		if node != null:
			loader.remove_mod_item(oid)
			_set_status("Removed last spawned item.")
			_update_footer()
			return
	_set_status("Nothing to remove.")
	_update_footer()


func remove_all_spawned() -> void:
	## Removes every spawned item this overlay still tracks (live ones only).
	var removed: int = 0
	while !_last_ids.is_empty():
		var oid: String = str(_last_ids.pop_back())
		var node = ModNet.get_synced_object(oid) if ModNet != null else null
		if node != null:
			loader.remove_mod_item(oid)
			removed += 1
	_set_status(("Removed %d spawned item(s)." % removed) if removed > 0 else "Nothing to remove.")
	_update_footer()


func _on_row_spawn(item_key: String) -> void:
	spawn_from_menu(item_key)


func _set_status(text: String) -> void:
	if _status_label != null and is_instance_valid(_status_label):
		_status_label.text = text


func _update_footer() -> void:
	if _remove_btn != null and is_instance_valid(_remove_btn):
		_remove_btn.disabled = _last_ids.is_empty()
	if _remove_all_btn != null and is_instance_valid(_remove_all_btn):
		_remove_all_btn.disabled = _last_ids.is_empty()


func _display_name(item_key: String) -> String:
	if loader != null:
		for it in loader.get_registered_items():
			if str(it.get("key", "")) == item_key:
				return str(it.get("name", item_key))
	return item_key


# ---------------------------------------------------------------- per-mod item section (MODS tab + F9 panel)

static func _empty_label() -> Label:
	var lab: Label = Label.new()
	lab.text = "No custom items registered. Enable an item pack mod and press RELOAD MODS."
	lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lab.add_theme_font_size_override("font_size", 12)
	lab.add_theme_color_override("font_color", COLOR_DIM)
	return lab


static func _make_row(item: Dictionary, in_level: bool, on_spawn: Callable, last_key: String = "") -> Control:
	var row: HBoxContainer = HBoxContainer.new()
	row.name = "item_row_" + str(item.get("item_id", "item"))
	row.add_theme_constant_override("separation", 14)
	var icon = item.get("icon")
	if icon is Texture2D:
		var icon_rect: TextureRect = TextureRect.new()
		icon_rect.texture = icon
		icon_rect.custom_minimum_size = Vector2(52, 52)
		icon_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon_rect.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(icon_rect)
	var info: VBoxContainer = VBoxContainer.new()
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info.add_theme_constant_override("separation", 1)
	row.add_child(info)
	var name_row: HBoxContainer = HBoxContainer.new()
	name_row.add_theme_constant_override("separation", 8)
	info.add_child(name_row)
	var name_label: Label = Label.new()
	name_label.text = str(item.get("name", item.get("item_id", "Item")))
	name_label.add_theme_font_size_override("font_size", 18)
	name_row.add_child(name_label)
	var key: String = str(item.get("key", ""))
	if !last_key.is_empty() and key == last_key:
		var last_label: Label = Label.new()
		last_label.name = "last_spawned_tag"
		last_label.text = "LAST SPAWNED"
		last_label.add_theme_font_size_override("font_size", 11)
		last_label.add_theme_color_override("font_color", COLOR_DIM)
		last_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		name_row.add_child(last_label)
	var desc: String = str(item.get("description", "")).strip_edges()
	if !desc.is_empty():
		var desc_label: Label = Label.new()
		desc_label.text = desc
		desc_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		desc_label.add_theme_font_size_override("font_size", 12)
		desc_label.add_theme_color_override("font_color", COLOR_DIM)
		info.add_child(desc_label)
	var sz = item.get("size", Vector3.ZERO)
	var meta_label: Label = Label.new()
	meta_label.text = "%s  ·  %.2f x %.2f x %.2f m  ·  %s" % [str(item.get("owner", "")), float(sz.x), float(sz.y), float(sz.z), str(item.get("hash", ""))]
	meta_label.add_theme_font_size_override("font_size", 11)
	meta_label.add_theme_color_override("font_color", COLOR_FAINT)
	info.add_child(meta_label)
	var btn: Button = BTN_SCENE.instantiate()
	btn.text = "SPAWN"
	btn.custom_minimum_size = Vector2(150, 34)
	btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn.disabled = !in_level
	if on_spawn.is_valid():
		btn.pressed.connect(func(): on_spawn.call(key))
	row.add_child(btn)
	return row


static func build_mod_items(loader_node, mod_id: String, on_spawn: Callable) -> Control:
	## Items registered by `mod_id`, shown inside that mod's own tab. Returns null when
	## the mod owns no items (no section added).
	if loader_node == null or mod_id.is_empty():
		return null
	var mine: Array = []
	for it in loader_node.get_registered_items():
		if str(it.get("owner", "")) == mod_id:
			mine.append(it)
	if mine.is_empty():
		return null
	var col: VBoxContainer = VBoxContainer.new()
	col.name = "mod_items_section"
	col.add_theme_constant_override("separation", 8)
	var head: Label = Label.new()
	head.text = "ITEMS"
	head.add_theme_font_size_override("font_size", 18)
	col.add_child(head)
	var in_level: bool = bool(loader_node.item_spawn_available())
	var last_key: String = str(loader_node.get_last_spawned_item_key())
	for it in mine:
		col.add_child(_make_row(it, in_level, on_spawn, last_key))
	return col

# ---------------------------------------------------------------- ADMIN MENU page (in-match, game style)

static func install_admin_menu(loader_node, admin_menu: Control) -> bool:
	## Adds a MOD ITEMS page to the game's ADMIN MENU (gamemode_manager/interface/admin_menu):
	## two tab buttons in the right column (ITEMS = vanilla grid, MOD ITEMS = registered mod
	## items grid) and a second HFlowContainer inside the same ScrollContainer. The admin
	## menu's own filter LineEdit filters both grids. Idempotent (meta mod_items_installed).
	if admin_menu == null or !is_instance_valid(admin_menu) or loader_node == null:
		return false
	if admin_menu.has_meta("mod_items_installed"):
		refresh_admin_menu(loader_node, admin_menu)
		return true
	var main: Node = admin_menu.get_node_or_null("main")
	if main == null:
		return false
	var scroll: Node = main.get_node_or_null("ScrollContainer")
	var vanilla_box: Node = main.get_node_or_null("ScrollContainer/spawnable_item_box")
	var side: Node = main.get_node_or_null("VBoxContainer")
	var filter_edit: LineEdit = main.get_node_or_null("filter") as LineEdit
	if scroll == null or vanilla_box == null or side == null:
		return false
	var mod_box: HFlowContainer = HFlowContainer.new()
	mod_box.name = "mod_items_box"
	mod_box.visible = false
	mod_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mod_box.add_theme_constant_override("h_separation", 8)
	mod_box.add_theme_constant_override("v_separation", 8)
	scroll.add_child(mod_box)
	var sep: HSeparator = HSeparator.new()
	sep.name = "mod_items_sep"
	side.add_child(sep)
	var tabs: HBoxContainer = HBoxContainer.new()
	tabs.name = "mod_items_tabs"
	tabs.add_theme_constant_override("separation", 8)
	side.add_child(tabs)
	var btn_scene: PackedScene = load("res://interface/custom_button.tscn")
	var vanilla_btn: Button = btn_scene.instantiate()
	vanilla_btn.name = "items_tab_vanilla"
	vanilla_btn.text = "ITEMS"
	vanilla_btn.custom_minimum_size = Vector2(16, 32)
	vanilla_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tabs.add_child(vanilla_btn)
	var mod_btn: Button = btn_scene.instantiate()
	mod_btn.name = "items_tab_mod"
	mod_btn.text = "MOD ITEMS"
	mod_btn.custom_minimum_size = Vector2(16, 32)
	mod_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tabs.add_child(mod_btn)
	var remove_all_btn: Button = btn_scene.instantiate()
	remove_all_btn.name = "mod_items_remove_all"
	remove_all_btn.text = "REMOVE SPAWNED"
	remove_all_btn.custom_minimum_size = Vector2(16, 30)
	remove_all_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	side.add_child(remove_all_btn)
	side.move_child(sep, 0)
	side.move_child(tabs, 1)
	side.move_child(remove_all_btn, 2)
	vanilla_btn.pressed.connect(func(): show_admin_page(loader_node, admin_menu, false))
	mod_btn.pressed.connect(func(): show_admin_page(loader_node, admin_menu, true))
	remove_all_btn.pressed.connect(func(): loader_node._on_admin_remove_mod_items(""))
	if filter_edit != null:
		filter_edit.text_changed.connect(func(text: String): filter_admin_mod_items(admin_menu, text))
	admin_menu.set_meta("mod_items_installed", true)
	show_admin_page(loader_node, admin_menu, false)
	return true


static func show_admin_page(loader_node, admin_menu: Control, show_mod: bool) -> void:
	## Switches the admin menu grid between the vanilla items page and the MOD ITEMS page.
	if admin_menu == null or !is_instance_valid(admin_menu):
		return
	var main: Node = admin_menu.get_node_or_null("main")
	if main == null:
		return
	var vanilla_box: Control = main.get_node_or_null("ScrollContainer/spawnable_item_box") as Control
	var mod_box: Control = main.get_node_or_null("ScrollContainer/mod_items_box") as Control
	var vanilla_btn: Button = main.get_node_or_null("VBoxContainer/mod_items_tabs/items_tab_vanilla") as Button
	var mod_btn: Button = main.get_node_or_null("VBoxContainer/mod_items_tabs/items_tab_mod") as Button
	admin_menu.set_meta("mod_items_page", 1 if show_mod else 0)
	if mod_box != null:
		mod_box.visible = show_mod
	if vanilla_box != null:
		vanilla_box.visible = !show_mod
	if vanilla_btn != null:
		vanilla_btn.modulate = Color(1, 1, 1, 0.45) if show_mod else Color(1, 1, 1, 1)
	if mod_btn != null:
		mod_btn.modulate = Color(1, 1, 1, 1) if show_mod else Color(1, 1, 1, 0.45)
	if show_mod:
		refresh_admin_menu(loader_node, admin_menu)
		var filter_edit: LineEdit = main.get_node_or_null("filter") as LineEdit
		if filter_edit != null:
			filter_admin_mod_items(admin_menu, filter_edit.text)


static func refresh_admin_menu(loader_node, admin_menu: Control) -> void:
	## Rebuilds the MOD ITEMS grid from the live item registry (called on page switch and
	## whenever mods / registered items change).
	if admin_menu == null or !is_instance_valid(admin_menu) or !admin_menu.has_meta("mod_items_installed") or loader_node == null:
		return
	var main: Node = admin_menu.get_node_or_null("main")
	var mod_box: HFlowContainer = main.get_node_or_null("ScrollContainer/mod_items_box") as HFlowContainer if main != null else null
	if mod_box == null:
		return
	for c in mod_box.get_children():
		mod_box.remove_child(c)
		c.queue_free()
	var items: Array = loader_node.get_registered_items()
	for it in items:
		var key: String = str(it.get("key", ""))
		var tile: VBoxContainer = VBoxContainer.new()
		tile.name = "mod_item_tile_" + str(it.get("item_id", "item"))
		tile.add_theme_constant_override("separation", 3)
		tile.set_meta("item_key", key)
		tile.set_meta("item_search", (key + " " + str(it.get("name", "")) + " " + str(it.get("description", ""))).to_lower())
		var btn: Button = BTN_SCENE.instantiate()
		btn.name = "spawn"
		btn.text = str(it.get("name", it.get("item_id", "Item"))).to_upper()
		btn.custom_minimum_size = Vector2(190, 46)
		btn.tooltip_text = "%s - %s" % [str(it.get("owner", "")), str(it.get("description", ""))]
		btn.pressed.connect(func(): loader_node._on_admin_spawn_mod_item(key))
		tile.add_child(btn)
		var rem_btn: Button = BTN_SCENE.instantiate()
		rem_btn.name = "remove"
		rem_btn.text = "REMOVE LAST"
		rem_btn.custom_minimum_size = Vector2(190, 26)
		rem_btn.add_theme_font_size_override("font_size", 11)
		rem_btn.disabled = loader_node.get_spawned_mod_item_ids(key).is_empty()
		rem_btn.pressed.connect(func(): loader_node._on_admin_remove_mod_items(key))
		tile.add_child(rem_btn)
		mod_box.add_child(tile)
	if items.is_empty():
		var empty: Label = _empty_label()
		empty.name = "mod_items_empty"
		mod_box.add_child(empty)
	var rem_all: Button = main.get_node_or_null("VBoxContainer/mod_items_remove_all") as Button
	if rem_all != null:
		rem_all.disabled = loader_node.get_spawned_mod_item_ids("").is_empty()
	var filter_edit: LineEdit = main.get_node_or_null("filter") as LineEdit
	if filter_edit != null:
		filter_admin_mod_items(admin_menu, filter_edit.text)


static func filter_admin_mod_items(admin_menu: Control, text: String) -> void:
	## The admin menu's own LineEdit filters the MOD ITEMS grid too (key / name / description).
	if admin_menu == null or !is_instance_valid(admin_menu):
		return
	var main: Node = admin_menu.get_node_or_null("main")
	var mod_box: Node = main.get_node_or_null("ScrollContainer/mod_items_box") if main != null else null
	if mod_box == null:
		return
	var needle: String = str(text).strip_edges().to_lower()
	for c in mod_box.get_children():
		if c is Control and c.has_meta("item_search"):
			c.visible = needle.is_empty() or str(c.get_meta("item_search", "")).contains(needle)
