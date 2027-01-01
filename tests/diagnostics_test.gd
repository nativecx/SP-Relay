extends RefCounted

const Diagnostics = preload("res://mods/core/diagnostics.gd")
const BuildInfo = preload("res://mods/core/build_info.gd")
const Page = preload("res://mods/core/diagnostics_page.gd")

class FakeChecker extends "res://mods/core/release_checker.gd":
	var requests := 0
	func check() -> void:
		requests += 1
		_finish("Update available", true)

class FakeLoader extends Node:
	var loader_settings := {"check_updates": false}
	var _selftest := false
	var mods := [
		{"mod_id": "local_freedom", "mod_version": "1.3.0+PRIVATE"},
		{"mod_id": "user_test-2", "mod_version": "1.2.3"},
		{"mod_id": "user_12345678901234567", "mod_version": "123456789.1.0"},
	]
	var mod_settings := {"name": "PRIVATE"}
	var activity_log := [{"text": "PRIVATE"}]
	var recovery := {"safe_mode": true, "previous_owner": "PRIVATE", "suspect": "", "skipped_mods": []}
	var writes := []
	var save_ok := true

	func get_api_version() -> int: return 8
	func get_recovery_status() -> Dictionary: return recovery.duplicate(true)
	func set_recovery_skipped(id: String, skipped: bool) -> bool:
		writes.append([id, skipped])
		if !save_ok: return false
		if skipped: recovery.skipped_mods.append(id)
		else: recovery.skipped_mods.erase(id)
		return true
	func get_activity_counts() -> Dictionary: return {"WARN": 4, "ERR": 2, "PRIVATE": 7}
	func is_mod_enabled(id: String) -> bool: return id == "local_freedom"
	func get_mod_reason(id: String) -> String:
		return "missing dependency: PRIVATE" if id == "user_test-2" else ""

	func get_dependency_plan() -> Dictionary:
		return {"errors": ["PRIVATE"], "kept_previous": {"local_freedom": "Script failed to load: PRIVATE"}, "rejected": {
			"user_broken": "Script failed to load: PRIVATE",
			"user_duplicate": "duplicate mod identifier PRIVATE",
			"C:/PRIVATE": "Invalid mod ID",
			"user_unsafe\nPRIVATE": "PRIVATE",
			"user_" + "x".repeat(45): "PRIVATE",
		}}

static func _check_recovery(check: Callable) -> void:
	var loader := FakeLoader.new()
	var page := Page.new()
	page.initialize(loader)
	check.call("safe mode alone offers restart without blaming a mod", page._recovery.visible
		and page._recovery_note.text.contains("Restart normally") and page._actions.get_child_count() == 0)
	loader.recovery.skip_error = true
	page.refresh_mods()
	check.call("damaged skip list offers explicit recovery reset", page._recovery_note.text.contains("--mod-recovery-reset"))
	loader.recovery.skip_error = false
	loader.recovery.safe_mode = false
	page.refresh_mods()
	check.call("routine startup hides recovery", !page._recovery.visible and page._recovery_notice.is_empty())
	loader.recovery.safe_mode = true
	loader.recovery.suspect = "user_C:/PRIVATE/mod.gd"
	loader.recovery.skipped_mods = ["local_freedom", "user_../PRIVATE", "user_bad\n", "user_", 123]
	page.refresh_mods()
	check.call("recovery excludes invalid IDs, paths and marker details", page._actions.get_child_count() == 0
		and !page._recovery_note.text.contains("PRIVATE") and !page._recovery_notice.contains("PRIVATE"))
	loader.recovery.previous_stage = "enable"
	loader.recovery.suspect = "user_test-2"
	loader.recovery.skipped_mods = ["user_other"]
	page.refresh_mods()
	var skip: Button = page._actions.get_child(0).get_child(1)
	page.refresh_mods()
	check.call("recovery presents a clue and waits for a choice", page._recovery_note.text.contains("clue")
		and page._recovery_note.text.contains("enabling user_test-2") and page._recovery_note.text.contains("restart")
		and skip.text == "SKIP" and loader.writes.is_empty() and page._actions.get_child_count() == 2)
	skip.pressed.emit()
	var restore: Button = page._actions.get_child(0).get_child(1)
	check.call("skip targets the suspect once and offers restore", loader.writes == [["user_test-2", true]]
		and restore.text == "RESTORE" and page._actions.get_child_count() == 2 and page._recovery_result.text.contains("on restart"))
	loader.save_ok = false
	restore.pressed.emit()
	check.call("failed restore leaves both IDs skipped and offers retry", page._recovery_result.text.contains("Could not save")
		and loader.recovery.skipped_mods == ["user_other", "user_test-2"] and restore.text == "RESTORE")
	loader.save_ok = true
	restore.pressed.emit()
	check.call("restoring one mod keeps the other skipped", loader.writes.back() == ["user_test-2", false]
		and loader.recovery.skipped_mods == ["user_other"] and page._actions.get_child(0).get_child(1).text == "SKIP")
	page.free()
	loader.recovery.safe_mode = false
	loader.recovery.suspect = ""
	page = Page.new()
	page.initialize(loader)
	check.call("skipped mods remain restorable after normal startup", page._recovery.visible and page._actions.get_child_count() == 1
		and page._actions.get_child(0).get_child(0).text == "user_other")
	page._actions.get_child(0).get_child(1).pressed.emit()
	check.call("last restore keeps restart confirmation without stale actions", page._recovery.visible and page._recovery_notice.is_empty()
		and page._actions.get_child_count() == 0 and page._recovery_result.text.contains("user_other on restart"))
	page.free()
	loader.free()

static func run() -> Array:
	var checks := []
	var check := func(label, ok): checks.append({"name": label, "passed": ok})
	_check_recovery(check)
	check.call("current game version recognized", BuildInfo.warning(BuildInfo.game_version("v1.0.10")).is_empty())
	check.call("warn for older and newer releases", BuildInfo.warning("1.0.9").contains("1.0.10") and BuildInfo.warning("1.0.11").contains("1.0.11"))
	for value in [null, "", "beta", 1, "1.0.10-rc", "1.0.10+PRIVATE"]:
		check.call("unrecognized game version %s" % str(value), BuildInfo.warning(BuildInfo.game_version(value)).contains("unknown"))
	var failure := Diagnostics.export_report(null)
	check.call("diagnostics fail cleanly without a loader", !failure.ok and failure.path.is_empty() and !failure.error.is_empty())
	var loader := FakeLoader.new()
	var page := Page.new()
	page._checker.free()
	var checker := FakeChecker.new()
	page._checker = checker
	page.initialize(loader)
	check.call("diagnostics list skipped mods and fallback versions", page._issues.text.contains("user_broken (skipped)") and page._issues.text.contains("kept previous version"))
	check.call("no release request without consent", checker.requests == 0 and !page._release.visible)
	loader.loader_settings.check_updates = true
	page.refresh_settings()
	page.refresh_mods()
	page.refresh_settings()
	check.call("enabling requests once across refreshes", checker.requests == 1 and page._release.visible)
	loader.loader_settings.check_updates = false
	page.refresh_settings()
	check.call("opting out hides release link", !page._release.visible and checker.message.is_empty())
	page.free()
	loader.loader_settings.check_updates = true
	var startup := Page.new()
	startup._checker.free()
	var startup_checker := FakeChecker.new()
	startup._checker = startup_checker
	startup.initialize(loader)
	check.call("saved opt-in requests once at startup", startup_checker.requests == 1 and startup._updates.button_pressed)
	startup.free()
	var first := Diagnostics.export_report(loader)
	loader.mods.clear()
	var second := Diagnostics.export_report(loader)
	loader.free()
	check.call("diagnostics exported to separate local text files",
		first.ok and second.ok and first.path != second.path and first.path.is_absolute_path()
		and first.path.begins_with(ProjectSettings.globalize_path("user://SP-Relay-diagnostics-")) and first.path.ends_with(".txt"))
	if first.ok:
		var text := FileAccess.get_file_as_string(first.path)
		check.call("diagnostics report reload fallback without raw errors", text.contains("kept previous - script load failed"))
		check.call("diagnostics include versions and safe mode",
			text.contains("SP Relay 1.0.3 | API 8") and text.contains("Standard Procedures target: 1.0.10")
			and text.contains("Godot ") and text.contains("Safe mode: yes"))
		check.call("diagnostics count recent errors and package rejections",
			text.contains("2 errors, 4 warnings") and text.contains("Dependency plan errors: 1") and text.contains("3 discovered, 5 rejected"))
		check.call("diagnostics distinguish active, disabled and blocked mods",
			text.contains("local_freedom 1.3.0 | active") and text.contains("user_test-2 1.2.3 | blocked - missing dependency")
			and text.contains("[hidden] unknown | disabled"))
		check.call("diagnostics identify common rejection categories",
			text.contains("user_broken | rejected - script load failed") and text.contains("user_duplicate | rejected - duplicate mod ID"))
		check.call("diagnostics omit paths, account IDs, raw messages and unsafe identifiers",
			!text.contains("PRIVATE") and !text.contains("123456789") and !text.contains("C:/")
			and !text.contains("user_unsafe") and !text.contains("x".repeat(40)))
		DirAccess.remove_absolute(first.path)
	if second.ok: DirAccess.remove_absolute(second.path)
	return checks
