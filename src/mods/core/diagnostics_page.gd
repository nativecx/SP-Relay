extends ScrollContainer
## F9 support page. Only the opt-in switch schedules network activity.

signal status_changed(text: String, warning: bool)

const Relay = preload("res://mods/core/relay_theme.gd")
const BuildInfo = preload("res://mods/core/build_info.gd")
const Reports = preload("res://mods/core/diagnostics.gd")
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

func _paragraph(value: String, color := Relay.DIM) -> Label:
	var label := Relay.label(value, 14, color)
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
	var game := BuildInfo.detected_game()
	_compatibility = BuildInfo.warning(game)
	_body.add_child(Relay.label("Diagnostics", 21, Relay.TEXT, true))
	_paragraph("SP Relay %s   ·   API %d" % [BuildInfo.RELAY, loader.get_api_version()])
	if _compatibility.is_empty():
		_paragraph("Standard Procedures %s is supported." % game, Relay.GREEN)
	else:
		_paragraph(_compatibility + " Check for a compatible Relay release before playing.", Relay.ERROR)
	_body.add_child(Relay.divider())
	_body.add_child(Relay.label("Bug reports", 16, Relay.TEXT, true))
	_paragraph("Save versions, mod IDs, load status and error counts locally. Review the file before sharing it.")
	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 8)
	_body.add_child(buttons)
	buttons.add_child(Relay.button("Export diagnostics", _export, true))
	_folder = Relay.button("Open folder", _open_folder)
	_folder.hide()
	buttons.add_child(_folder)
	_saved = _paragraph("")
	_saved.hide()
	_body.add_child(Relay.divider())
	_updates.text = "Check for Relay updates on GitHub"
	_updates.toggled.connect(func(on: bool): _loader.set_loader_setting("check_updates", on))
	_body.add_child(_updates)
	_check_status = _paragraph("")
	_release = Relay.button("View release on GitHub", _open_release)
	_release.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_body.add_child(_release)
	_body.add_child(Relay.divider())
	_body.add_child(Relay.label("Mod loading", 16, Relay.TEXT, true))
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
	var plan: Dictionary = _loader.get_dependency_plan()
	var issues := PackedStringArray()
	if _loader.get_recovery_status().safe_mode:
		issues.append("Safe mode skipped user mods. Restart normally to load them.")
	for id in plan.rejected:
		issues.append("%s (skipped)\n%s" % [id, plan.rejected[id]])
	for id in plan.kept_previous:
		issues.append("%s (kept previous version)\n%s" % [id, plan.kept_previous[id]])
	for mod in _loader.mods:
		var reason: String = _loader.get_mod_reason(mod.mod_id)
		if !reason.is_empty(): issues.append("%s (blocked)\n%s" % [mod.mod_id, reason])
	_issue_count = issues.size()
	_issues.text = "No loading issues detected." if issues.is_empty() else "Fix the issues below, then choose Reload all.\n\n" + "\n\n".join(issues)
	_issues.add_theme_color_override("font_color", Relay.GREEN if issues.is_empty() else Relay.ERROR)
	_show_status()
	return _issue_count

func _show_status() -> void:
	_check_status.text = _checker.message if _enabled else "Off. Enabling this contacts GitHub now and at startup. Downloads are manual."
	_release.visible = _enabled and _checker.update_available
	var lines := PackedStringArray()
	if !_compatibility.is_empty(): lines.append(_compatibility)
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
