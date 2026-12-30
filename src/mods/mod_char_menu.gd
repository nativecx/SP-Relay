extends RefCounted
## ModCharMenu - game-styled per-mod CHARACTERS section (whole-character GLB models).
##
## Appended to each mod's own tab on the main-menu MODS page and the in-match F9 panel
## (same pattern as the ITEMS section). One row per character: name, description,
## mode/bone/size/hash and an APPLY / RESTORE button that toggles the character on the
## local player (synced to pack peers when in a lobby).

const BTN_SCENE: PackedScene = preload("res://interface/custom_button.tscn")
const COLOR_DIM: Color = Color(1, 1, 1, 0.55)
const COLOR_FAINT: Color = Color(1, 1, 1, 0.35)


static func build_mod_characters(loader_node, mod_id: String, on_toggle: Callable) -> Control:
	## Characters registered by `mod_id`, shown inside that mod's own tab. Returns null
	## when the mod owns no characters (no section added).
	if loader_node == null or mod_id.is_empty():
		return null
	var mine: Array = []
	for ch in loader_node.get_registered_characters():
		if str(ch.get("owner", "")) == mod_id:
			mine.append(ch)
	if mine.is_empty():
		return null
	var col: VBoxContainer = VBoxContainer.new()
	col.name = "mod_characters_section"
	col.add_theme_constant_override("separation", 8)
	var head: Label = Label.new()
	head.text = "CHARACTERS"
	head.add_theme_font_size_override("font_size", 18)
	col.add_child(head)
	for ch in mine:
		col.add_child(_make_char_row(loader_node, ch, on_toggle))
	return col


static func _make_char_row(loader_node, ch: Dictionary, on_toggle: Callable) -> Control:
	var key: String = str(ch.get("key", ""))
	var row: HBoxContainer = HBoxContainer.new()
	row.name = "character_row_" + str(ch.get("char_id", "character"))
	row.add_theme_constant_override("separation", 14)
	var info: VBoxContainer = VBoxContainer.new()
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info.add_theme_constant_override("separation", 1)
	row.add_child(info)
	var name_row: HBoxContainer = HBoxContainer.new()
	name_row.add_theme_constant_override("separation", 8)
	info.add_child(name_row)
	var name_label: Label = Label.new()
	name_label.text = str(ch.get("name", ch.get("char_id", "Character")))
	name_label.add_theme_font_size_override("font_size", 18)
	name_row.add_child(name_label)
	var active_tag: Label = Label.new()
	active_tag.name = "active_tag"
	active_tag.text = "ACTIVE"
	active_tag.add_theme_font_size_override("font_size", 11)
	active_tag.add_theme_color_override("font_color", COLOR_DIM)
	active_tag.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	active_tag.visible = str(loader_node.get_active_character_key()) == key
	name_row.add_child(active_tag)
	var desc: String = str(ch.get("description", "")).strip_edges()
	if !desc.is_empty():
		var desc_label: Label = Label.new()
		desc_label.text = desc
		desc_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		desc_label.add_theme_font_size_override("font_size", 12)
		desc_label.add_theme_color_override("font_color", COLOR_DIM)
		info.add_child(desc_label)
	var sz = ch.get("size", Vector3.ZERO)
	var mode_txt: String = str(ch.get("mode", "rigid"))
	if mode_txt == "rigid":
		mode_txt = "rigid on %s" % str(ch.get("attach_bone", "hips"))
	var meta_label: Label = Label.new()
	meta_label.text = "%s  ·  %s  ·  %.2f x %.2f x %.2f m  ·  %s" % [str(ch.get("owner", "")), mode_txt, float(sz.x), float(sz.y), float(sz.z), str(ch.get("hash", ""))]
	meta_label.add_theme_font_size_override("font_size", 11)
	meta_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	if ch.get("version",1) == 2:
		meta_label.text += "\nV2   %d sockets   %d collision shapes" % [ch.sockets,ch.shapes]
	meta_label.add_theme_color_override("font_color", COLOR_FAINT)
	info.add_child(meta_label)
	var btn: Button = BTN_SCENE.instantiate()
	btn.name = "char_toggle"
	btn.text = "RESTORE" if str(loader_node.get_active_character_key()) == key else "APPLY"
	btn.custom_minimum_size = Vector2(150, 34)
	btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn.pressed.connect(func():
		if on_toggle.is_valid():
			on_toggle.call(key)
		var active: bool = str(loader_node.get_active_character_key()) == key
		btn.text = "RESTORE" if active else "APPLY"
		active_tag.visible = active)
	row.add_child(btn)
	return row
