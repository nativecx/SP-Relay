extends CanvasLayer
## ModLoader debug console overlay (F2 by default).
## Live activity feed (every loader/mod/event/net/control line), a debugger-style
## status pane (engine / loader / game / ModNet / events / players), and a command line.
## Toggled by the loader input relay (so the vanilla hide-HUD F2 action is suppressed).
## Render-only: all data comes from ModLoader.log_activity / get_debug_status / run_console_command.

const THEME: Theme = preload("res://assets/theme/primary_theme.tres")

const COLOR_BG: Color = Color(0.05, 0.05, 0.055, 0.94)
const COLOR_PANEL: Color = Color(0.0, 0.0, 0.0, 0.4)
const COLOR_LOG_BG: Color = Color(0.0, 0.0, 0.0, 0.46)
## Game palette: white text, dim white, the theme warn colour. No accent blue.
const COLOR_ACCENT: Color = Color(1, 1, 1, 1)
const COLOR_DIM: Color = Color(1, 1, 1, 0.55)
const COLOR_TEXT: Color = Color(1, 1, 1, 0.94)
const COLOR_PAUSED: Color = Color(1.0, 0.8, 0.45, 1.0)

## Category tags: white / dim white, warm for warnings, soft red for errors (game palette).
const CAT_COLORS: Dictionary = {
	"CORE": "#ffffff",
	"PATCH": "#ffffff",
	"MOD": "#ffffff",
	"EVENT": "#ffffff",
	"CTRL": "#ffffff",
	"CONFIG": "#d9d9d9",
	"BUS": "#d9d9d9",
	"NET": "#d9d9d9",
	"NET-WARN": "#ffc04d",
	"WARN": "#ffc04d",
	"ERR": "#ff5a52",
	"CONSOLE": "#ffffff",
	"TEST": "#d9d9d9",
}

const FILTERS: Array = [
	["ALL", "all"], ["MODS", "mods"], ["EVENTS", "events"], ["NET", "net"],
	["CTRL", "ctrl"], ["WARN", "warn"], ["CORE", "core"],
]

var loader: Node = null
var is_open: bool = false

var _root_panel: Panel = null
var _header_status: Label = null
var _hint_label: Label = null
var _log_view: RichTextLabel = null
var _status_view: RichTextLabel = null
var _command_edit: LineEdit = null
var _filter_buttons: Dictionary = {}
var _pause_button: Button = null
var _new_label: Label = null
var _font: SystemFont = null

var _filter: String = "all"
var _paused: bool = false
var _pending_new: int = 0
var _history: Array = []
var _history_index: int = -1
var _status_timer: float = 0.0
var _previous_mouse_mode: int = -1
var _built: bool = false


func initialize(loader_node: Node) -> void:
	loader = loader_node

func _ready() -> void:
	layer = 1400
	process_mode = Node.PROCESS_MODE_ALWAYS
	visible = false
	_font = SystemFont.new()
	_font.font_names = PackedStringArray(["Cascadia Mono", "Consolas", "Courier New", "monospace"])
	_build_shell()
	_built = true
	refresh_settings()

# ---------------------------------------------------------------- open / close

func toggle() -> void:
	if is_open:
		close()
	else:
		open()

func open() -> void:
	if loader == null or is_open:
		return
	is_open = true
	visible = true
	_paused = false
	_pending_new = 0
	_previous_mouse_mode = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_apply_mouse_override(true)
	refresh_settings()
	_render_log()
	_refresh_status()
	if _command_edit != null:
		_command_edit.grab_focus()
	loader.log_activity("CONSOLE", "opened (mouse free; typing blocks gameplay actions)", false)

func close() -> void:
	if !is_open:
		return
	is_open = false
	visible = false
	if _command_edit != null:
		_command_edit.release_focus()
	_apply_mouse_override(false)
	if _previous_mouse_mode >= 0:
		Input.mouse_mode = _previous_mouse_mode
		_previous_mouse_mode = -1
	if loader != null:
		loader.log_activity("CONSOLE", "closed", false)

func refresh_settings() -> void:
	if _hint_label != null and loader != null:
		_hint_label.text = "[%s] / Esc close  ·  Enter runs command  ·  Up/Down history" % loader.get_console_key_name()

func command_has_focus() -> bool:
	return _command_edit != null and is_instance_valid(_command_edit) and _command_edit.has_focus()

# ---------------------------------------------------------------- shell

func _build_shell() -> void:
	_root_panel = Panel.new()
	_root_panel.name = "ConsoleRoot"
	_root_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root_panel.theme = THEME
	_root_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	var root_style: StyleBoxFlat = StyleBoxFlat.new()
	root_style.bg_color = COLOR_BG
	root_style.border_color = Color(1, 1, 1, 0.22)
	root_style.set_border_width_all(2)
	root_style.set_corner_radius_all(4)
	_root_panel.add_theme_stylebox_override("panel", root_style)
	add_child(_root_panel)

	var margin: MarginContainer = MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 14)
	margin.add_theme_constant_override("margin_right", 14)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	_root_panel.add_child(margin)

	var root: VBoxContainer = VBoxContainer.new()
	root.add_theme_constant_override("separation", 6)
	margin.add_child(root)

	# --- header row
	var header: HBoxContainer = HBoxContainer.new()
	header.add_theme_constant_override("separation", 10)
	root.add_child(header)
	var title: Label = Label.new()
	title.text = "MODLOADER DEBUG CONSOLE"
	title.add_theme_font_override("font", _font)
	title.add_theme_font_size_override("font_size", 17)
	title.add_theme_color_override("font_color", COLOR_ACCENT)
	header.add_child(title)
	# action buttons sit next to the title (left side): the top-right corner is covered by
	# external performance overlays (NVIDIA / Steam FPS counters)
	_pause_button = _small_button("PAUSE", _on_pause_pressed, 74)
	header.add_child(_pause_button)
	header.add_child(_small_button("CLEAR", _on_clear_pressed, 64))
	header.add_child(_small_button("DUMP", _on_dump_pressed, 64))
	header.add_child(_small_button("CLOSE", _on_close_pressed, 64))
	_header_status = Label.new()
	_header_status.text = ""
	_header_status.add_theme_font_override("font", _font)
	_header_status.add_theme_font_size_override("font_size", 12)
	_header_status.add_theme_color_override("font_color", COLOR_DIM)
	_header_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_header_status.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_header_status.clip_text = true
	header.add_child(_header_status)
	_hint_label = Label.new()
	_hint_label.text = "[F2] / Esc close"
	_hint_label.add_theme_font_override("font", _font)
	_hint_label.add_theme_font_size_override("font_size", 11)
	_hint_label.add_theme_color_override("font_color", COLOR_DIM)
	_hint_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	header.add_child(_hint_label)

	# --- filter row
	var filters: HBoxContainer = HBoxContainer.new()
	filters.add_theme_constant_override("separation", 6)
	root.add_child(filters)
	for entry in FILTERS:
		var label: String = str(entry[0])
		var fid: String = str(entry[1])
		var btn: Button = _small_button(label, _set_filter.bind(fid), 74)
		filters.add_child(btn)
		_filter_buttons[fid] = btn
	_new_label = Label.new()
	_new_label.text = ""
	_new_label.add_theme_font_override("font", _font)
	_new_label.add_theme_font_size_override("font_size", 12)
	_new_label.add_theme_color_override("font_color", COLOR_PAUSED)
	_new_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_new_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	filters.add_child(_new_label)
	_update_filter_buttons()

	# --- body: log feed + debugger status pane
	var body: HBoxContainer = HBoxContainer.new()
	body.add_theme_constant_override("separation", 8)
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(body)

	var log_panel: PanelContainer = PanelContainer.new()
	log_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	log_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	log_panel.add_theme_stylebox_override("panel", _panel_style(COLOR_LOG_BG))
	body.add_child(log_panel)
	var log_margin: MarginContainer = MarginContainer.new()
	log_margin.add_theme_constant_override("margin_left", 8)
	log_margin.add_theme_constant_override("margin_right", 8)
	log_margin.add_theme_constant_override("margin_top", 6)
	log_margin.add_theme_constant_override("margin_bottom", 6)
	log_panel.add_child(log_margin)
	_log_view = RichTextLabel.new()
	_log_view.name = "LogView"
	_log_view.bbcode_enabled = true
	_log_view.scroll_active = true
	_log_view.scroll_following = true
	_log_view.selection_enabled = true
	_log_view.focus_mode = Control.FOCUS_CLICK
	_log_view.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_log_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_log_view.add_theme_font_override("normal_font", _font)
	_log_view.add_theme_font_override("bold_font", _font)
	_log_view.add_theme_font_size_override("normal_font_size", 12)
	_log_view.add_theme_font_size_override("bold_font_size", 12)
	_log_view.add_theme_color_override("default_color", COLOR_TEXT)
	log_margin.add_child(_log_view)

	var status_panel: PanelContainer = PanelContainer.new()
	status_panel.custom_minimum_size = Vector2(440, 0)
	status_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	status_panel.add_theme_stylebox_override("panel", _panel_style(COLOR_PANEL))
	body.add_child(status_panel)
	var status_margin: MarginContainer = MarginContainer.new()
	status_margin.add_theme_constant_override("margin_left", 10)
	status_margin.add_theme_constant_override("margin_right", 10)
	status_margin.add_theme_constant_override("margin_top", 6)
	status_margin.add_theme_constant_override("margin_bottom", 6)
	status_panel.add_child(status_margin)
	_status_view = RichTextLabel.new()
	_status_view.name = "StatusView"
	_status_view.bbcode_enabled = true
	_status_view.scroll_active = true
	_status_view.selection_enabled = true
	_status_view.focus_mode = Control.FOCUS_CLICK
	_status_view.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_status_view.add_theme_font_override("normal_font", _font)
	_status_view.add_theme_font_override("bold_font", _font)
	_status_view.add_theme_font_size_override("normal_font_size", 12)
	_status_view.add_theme_font_size_override("bold_font_size", 12)
	_status_view.add_theme_color_override("default_color", COLOR_TEXT)
	status_margin.add_child(_status_view)

	# --- command line
	var cmd_row: HBoxContainer = HBoxContainer.new()
	cmd_row.add_theme_constant_override("separation", 8)
	root.add_child(cmd_row)
	var prompt: Label = Label.new()
	prompt.text = ">"
	prompt.add_theme_font_override("font", _font)
	prompt.add_theme_font_size_override("font_size", 15)
	prompt.add_theme_color_override("font_color", COLOR_ACCENT)
	cmd_row.add_child(prompt)
	_command_edit = LineEdit.new()
	_command_edit.name = "CommandEdit"
	_command_edit.placeholder_text = "type help  ·  mods  ·  net  ·  status  ·  events  ·  set <mod> <key> <value>  ·  clear  ·  dump"
	_command_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_command_edit.add_theme_font_override("font", _font)
	_command_edit.add_theme_font_size_override("font_size", 13)
	_command_edit.text_submitted.connect(_on_command_submitted)
	_command_edit.gui_input.connect(_on_command_gui_input)
	cmd_row.add_child(_command_edit)

func _on_close_pressed() -> void:
	if loader != null and loader.has_method("close_console"):
		loader.close_console()
	else:
		close()

func _small_button(text: String, cb: Callable, min_width: float = 0.0) -> Button:
	var btn: Button = Button.new()
	btn.text = text
	btn.focus_mode = Control.FOCUS_NONE
	btn.custom_minimum_size = Vector2(min_width, 24)
	btn.add_theme_font_override("font", _font)
	btn.add_theme_font_size_override("font_size", 11)
	btn.pressed.connect(cb)
	return btn

func _panel_style(bg: Color) -> StyleBoxFlat:
	var style: StyleBoxFlat = StyleBoxFlat.new()
	style.bg_color = bg
	style.border_color = Color(1, 1, 1, 0.14)
	style.set_border_width_all(1)
	style.set_corner_radius_all(3)
	return style

# ---------------------------------------------------------------- mouse / input guard

func _apply_mouse_override(value: bool) -> void:
	## Same escape hatch the F9 panel uses: the local Human stops re-capturing the mouse.
	## Routed through the loader's shared gate so stacked overlays restore correctly.
	if loader == null or !loader.has_method("push_mouse_override"):
		return
	if value:
		loader.push_mouse_override("console")
	else:
		loader.pop_mouse_override("console")

func _process(delta: float) -> void:
	if !is_open:
		return
	if command_has_focus():
		_release_gameplay_actions()
	if Globals.main != null and is_instance_valid(Globals.main) and Globals.main.world != null and Globals.get_level() != null:
		_apply_mouse_override(true)
		if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_status_timer -= delta
	if _status_timer <= 0.0:
		_status_timer = 0.25
		_refresh_status()

func _release_gameplay_actions() -> void:
	## While the command LineEdit has focus, keep game actions from staying held
	## (typing "wasd" must not walk the character / fire the weapon).
	for action in InputMap.get_actions():
		var a: String = str(action)
		if a.begins_with("ui_"):
			continue
		if Input.is_action_pressed(a):
			Input.action_release(a)

# ---------------------------------------------------------------- activity feed

func on_activity(entry: Dictionary) -> void:
	if !is_open or _log_view == null:
		return
	if _paused:
		_pending_new += 1
		_update_pause_label()
		return
	if !_entry_matches(entry):
		return
	_log_view.append_text(_entry_to_bbcode(entry))

func on_activity_cleared() -> void:
	_pending_new = 0
	_update_pause_label()
	if is_open:
		_render_log()

func _render_log() -> void:
	if _log_view == null or loader == null:
		return
	var entries: Array = loader.get_activity_log()
	var parts: PackedStringArray = PackedStringArray()
	for entry in entries:
		if entry is Dictionary and _entry_matches(entry):
			parts.append(_entry_to_bbcode(entry))
	_log_view.clear()
	_log_view.append_text("".join(parts))
	_pending_new = 0
	_update_pause_label()

func _entry_matches(entry: Dictionary) -> bool:
	var cat: String = str(entry.get("cat", ""))
	match _filter:
		"mods":
			return cat.begins_with("MOD")
		"events":
			return cat == "EVENT"
		"net":
			return cat.begins_with("NET")
		"ctrl":
			return cat == "CTRL" or cat == "BUS"
		"warn":
			return cat.contains("WARN") or cat == "ERR"
		"core":
			return cat == "CORE" or cat == "PATCH" or cat == "CONFIG" or cat == "CONSOLE" or cat.begins_with("CORE")
	return true

func _entry_to_bbcode(entry: Dictionary) -> String:
	var cat: String = str(entry.get("cat", "?"))
	var color: String = str(CAT_COLORS.get(cat, "#ffffff"))
	var body: String = _escape(str(entry.get("text", ""))).replace("\n", "\n          ")
	return "[color=#ffffff88]%s[/color] [color=%s]%-8s[/color] %s\n" % [str(entry.get("time", "--:--:--")), color, cat.left(8), body]

func _escape(text: String) -> String:
	return text.replace("[", "[lb]")

func _set_filter(fid: String) -> void:
	_filter = fid
	_update_filter_buttons()
	_render_log()

func _update_filter_buttons() -> void:
	for fid in _filter_buttons.keys():
		var btn: Button = _filter_buttons[fid]
		if btn != null and is_instance_valid(btn):
			btn.modulate = Color(1, 1, 1, 1) if str(fid) == _filter else Color(1, 1, 1, 0.5)

func _on_pause_pressed() -> void:
	_paused = !_paused
	if !_paused:
		_render_log()
	_update_pause_label()

func _update_pause_label() -> void:
	if _pause_button != null and is_instance_valid(_pause_button):
		_pause_button.text = "RESUME" if _paused else "PAUSE"
		_pause_button.modulate = COLOR_PAUSED if _paused else Color.WHITE
	if _new_label != null and is_instance_valid(_new_label):
		if _paused and _pending_new > 0:
			_new_label.text = "feed paused — %d new line(s) waiting" % _pending_new
		elif _paused:
			_new_label.text = "feed paused"
		else:
			_new_label.text = ""

func _on_clear_pressed() -> void:
	if loader != null:
		loader.clear_activity_log()

func _on_dump_pressed() -> void:
	if loader != null:
		_on_command_submitted("dump")

# ---------------------------------------------------------------- status / debugger pane

func _refresh_status() -> void:
	if loader == null or _status_view == null:
		return
	var st: Dictionary = loader.get_debug_status()
	_status_view.text = _format_status_bbcode(st)
	if _header_status != null and is_instance_valid(_header_status):
		var eng: Dictionary = st.get("engine", {})
		var ld: Dictionary = st.get("loader", {})
		var game: Dictionary = st.get("game", {})
		var net: Dictionary = st.get("modnet", {})
		var session: String = "OFFLINE" if bool(game.get("offline", true)) else ("LOBBY %d" % int(game.get("lobby_id", 0)))
		_header_status.text = "%d FPS · %s · mods %d/%d · net %d synced · log %d" % [
			int(eng.get("fps", 0)), session, ld.get("active", []).size(), int(ld.get("mods_total", 0)),
			net.get("synced", []).size(), int(ld.get("activity_lines", 0)),
		]

func _format_status_bbcode(st: Dictionary) -> String:
	var text: String = _status_plain_from_status(st)
	var out: PackedStringArray = PackedStringArray()
	for line in text.split("\n"):
		var l: String = str(line)
		if l in ["ENGINE", "LOADER (MODS)", "GAME", "MODNET", "EVENTS"] or (l == l.to_upper() and l.length() > 0 and l.length() <= 40 and !l.contains(" | ") and !l.contains(":") and l.strip_edges() == l):
			# section title: a bare uppercase line (ENGINE, GAME, MODNET, EVENTS, mod status titles)
			out.append("[b]%s[/b]\n" % _escape(l))
		elif l.begins_with("WARN:") or l.begins_with("  WARN"):
			out.append("[color=#ffb74d]%s[/color]\n" % _escape(l))
		else:
			out.append(_escape(l) + "\n")
	return "".join(out)

func _status_plain_from_status(st: Dictionary) -> String:
	return loader.format_debug_status(st)

# ---------------------------------------------------------------- command line

func _on_command_submitted(text: String) -> void:
	if loader == null:
		return
	var line: String = text.strip_edges()
	if line.is_empty():
		return
	_history.append(line)
	if _history.size() > 50:
		_history.remove_at(0)
	_history_index = -1
	_command_edit.clear()
	var first: String = line.split(" ", false)[0].to_lower() if !line.is_empty() else ""
	loader.run_console_command(line)
	if first == "clear":
		_render_log()
	elif first == "dump":
		_refresh_status()
	if _command_edit != null:
		_command_edit.grab_focus()

func _on_command_gui_input(event: InputEvent) -> void:
	if !(event is InputEventKey) or !event.pressed or event.echo:
		return
	if event.keycode == KEY_UP:
		if _history.is_empty():
			return
		_history_index = clampi((_history.size() - 1) if _history_index < 0 else _history_index - 1, 0, _history.size() - 1)
		_command_edit.text = str(_history[_history_index])
		_command_edit.caret_column = _command_edit.text.length()
		_command_edit.accept_event()
	elif event.keycode == KEY_DOWN:
		if _history_index < 0:
			return
		_history_index += 1
		if _history_index >= _history.size():
			_history_index = -1
			_command_edit.clear()
		else:
			_command_edit.text = str(_history[_history_index])
			_command_edit.caret_column = _command_edit.text.length()
		_command_edit.accept_event()
