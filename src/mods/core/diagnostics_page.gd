extends ScrollContainer
## F9 support page. Only the opt-in switch schedules network activity.

signal status_changed(text: String, warning: bool)

const Relay = preload("res://mods/core/relay_theme.gd")
const BuildInfo = preload("res://mods/core/build_info.gd")
const Reports = preload("res://mods/core/diagnostics.gd")
const Recovery = preload("res://mods/core/recovery.gd")
const RELEASES := "https://github.com/nativecx/SP-Relay/releases/latest"

var _loader: Node
var _checker := preload("res://mods/core/release_checker.gd").new()
var _body := VBoxContainer.new()
var _updates := CheckButton.new()
var _release: Button
var _check_status: Label
var _issues: Label
var _saved: Label
var _folder: Button
var _enabled := false
var _compatibility := ""
var _issue_count := 0
var _recovery := VBoxContainer.new()
var _recovery_note := Relay.label("", 16)
var _recovery_result := Relay.label("", 16)
var _actions := VBoxContainer.new()
var _recovery_notice := ""
var _choices := {}

func _paragraph(value: String, color := Relay.DIM) -> Label:
	var label := Relay.label(value, 16, color)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body.add_child(label)
	return label

func initialize(loader: Node) -> void:
	_loader = loader
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.add_theme_constant_override("separation", 12)
	add_child(_body)
	add_child(_checker)
	_checker.changed.connect(_show_status)
	_body.add_child(_recovery)
	_recovery.add_theme_constant_override("separation", 8)
	_recovery.add_child(Relay.heading("Startup recovery"))
	for label in [_recovery_note, _recovery_result]:
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_recovery.add_child(label)
	_recovery_result.hide()
	_recovery.add_child(_actions)
	_recovery.add_child(HSeparator.new())
	var game := BuildInfo.detected_game()
	_compatibility = BuildInfo.warning(game)
	_body.add_child(Relay.heading("Game version"))
	_paragraph("SP Relay %s   ·   API %d" % [BuildInfo.RELAY, loader.get_api_version()])
	if _compatibility.is_empty():
		_paragraph("Standard Procedures %s is supported." % game, Relay.GREEN)
	else:
		_paragraph(_compatibility + " Check for a compatible Relay release before playing.", Relay.ERROR)
	_body.add_child(HSeparator.new())
	_body.add_child(Relay.heading("Bug reports"))
	_paragraph("Save versions, mod IDs, load status and error counts locally. Review the file before sharing it.")
	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 8)
	_body.add_child(buttons)
	buttons.add_child(Relay.button("Export diagnostics", _export))
	_folder = Relay.button("Open folder", _open_folder)
	_folder.hide()
	buttons.add_child(_folder)
	_saved = _paragraph("")
	_saved.hide()
	_body.add_child(HSeparator.new())
	_updates.add_theme_font_size_override("font_size", 18)
	_updates.text = "Check for Relay updates on GitHub"
	_updates.toggled.connect(func(on: bool): _loader.set_loader_setting("check_updates", on))
	_body.add_child(_updates)
	_check_status = _paragraph("")
	_release = Relay.button("View release on GitHub", _open_release)
	_release.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_body.add_child(_release)
	_body.add_child(HSeparator.new())
	_body.add_child(Relay.heading("Mod loading"))
	_issues = _paragraph("")
	refresh_mods()
	refresh_settings()

func refresh_settings() -> void:
	var enabled := is_same(_loader.loader_settings.get("check_updates"), true)
	_updates.set_pressed_no_signal(enabled)
	if enabled == _enabled: return
	_enabled = enabled
	if !_enabled:
		_checker.cancel_check()
	elif !_loader._selftest:
		_checker.check()

func refresh_mods() -> int:
	_refresh_recovery(_loader.get_recovery_status())
	var plan: Dictionary = _loader.get_dependency_plan()
	var issues := PackedStringArray()
	for id in plan.rejected:
		issues.append("%s (skipped)\n%s" % [id, plan.rejected[id]])
	for id in plan.kept_previous:
		issues.append("%s (kept previous version)\n%s" % [id, plan.kept_previous[id]])
	for mod in _loader.mods:
		var reason: String = _loader.get_mod_reason(mod.mod_id)
		if !reason.is_empty(): issues.append("%s (blocked)\n%s" % [mod.mod_id, reason])
	_issue_count = issues.size()
	_issues.text = "No other loading issues detected." if !_recovery_notice.is_empty() else "No loading issues detected."
	if !issues.is_empty():
		_issues.text = "Fix the issues below, then choose Reload all.\n\n" + "\n\n".join(issues)
	_issues.add_theme_color_override("font_color", Relay.GREEN if issues.is_empty() else Relay.ERROR)
	_show_status()
	return _issue_count + int(!_recovery_notice.is_empty())

func _refresh_recovery(state: Dictionary) -> void:
	var notes := PackedStringArray()
	var choices := {}
	var suspect = state.get("suspect", "")
	if state.safe_mode:
		notes.append("Safe mode skipped all user mods for this session.")
	if Recovery.valid_user_id(suspect):
		var action := "enabling" if state.get("previous_stage") == "enable" else "loading"
		notes.append("Relay was %s %s when startup stopped. This is a clue. The cause may be elsewhere." % [action, suspect])
		choices[suspect] = false
	for id in state.get("skipped_mods", []):
		if Recovery.valid_user_id(id): choices[id] = true
	if !choices.is_empty():
		notes.append("Changes apply on the next normal restart. Skip leaves files in place and keeps the mod off until you choose Restore.")
	elif state.get("skip_error", false):
		notes.append("Cannot read the skipped mods list. Launch once with -- --mod-recovery-reset to clear the damaged list.")
	elif state.safe_mode:
		notes.append("Restart normally to try loading your mods again.")
	_recovery_notice = ""
	if state.safe_mode:
		_recovery_notice = "Safe mode is active. See Diagnostics for recovery."
	elif !choices.is_empty():
		_recovery_notice = "Review startup choices in Diagnostics."
	_recovery_note.text = "\n".join(notes)
	_recovery_note.visible = !notes.is_empty()
	_recovery.visible = !notes.is_empty() or _recovery_result.visible
	if choices == _choices: return
	_choices = choices
	for child in _actions.get_children():
		_actions.remove_child(child)
		child.queue_free()
	for id in choices:
		var row := HBoxContainer.new()
		var label := Relay.label(id, 16)
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		row.add_child(label)
		row.add_child(Relay.button("Restore" if choices[id] else "Skip", _change_recovery.bind(id, !choices[id])))
		_actions.add_child(row)

func _change_recovery(id: String, skipped: bool) -> void:
	var saved: bool = _loader.set_recovery_skipped(id, skipped)
	if saved:
		_recovery_result.text = ("Relay will skip %s on restart." if skipped else "Relay will try to load %s on restart.") % id
	else:
		_recovery_result.text = "Could not save the recovery choice for %s. Try again." % id
	_recovery_result.add_theme_color_override("font_color", Relay.GREEN if saved else Relay.ERROR)
	_recovery_result.show()
	refresh_mods()
	scroll_vertical = 0

func _show_status() -> void:
	_check_status.text = _checker.message if _enabled else "Off. Enabling this contacts GitHub now and at startup. Downloads are manual."
	_release.visible = _enabled and _checker.update_available
	var lines := PackedStringArray()
	if !_compatibility.is_empty(): lines.append(_compatibility)
	if !_recovery_notice.is_empty(): lines.append(_recovery_notice)
	if _issue_count: lines.append("Mod loading issues (%d). See Diagnostics." % _issue_count)
	var warning := !lines.is_empty()
	if _release.visible: lines.append(_checker.message + " See Diagnostics.")
	status_changed.emit("\n".join(lines), warning)

func _export() -> void:
	var result := Reports.export_report(_loader)
	_folder.visible = result.ok
	_saved.text = "Saved " + result.path.get_file() if result.ok else result.error
	_saved.add_theme_color_override("font_color", Relay.GREEN if result.ok else Relay.ERROR)
	_saved.show()

func _open_folder() -> void:
	if OS.shell_open(ProjectSettings.globalize_path("user://")) != OK:
		_saved.text = "Could not open " + ProjectSettings.globalize_path("user://")

func _open_release() -> void:
	if OS.shell_open(RELEASES) != OK:
		_check_status.text = "Open this link in your browser\n" + RELEASES
