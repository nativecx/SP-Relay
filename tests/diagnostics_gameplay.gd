extends RefCounted
## Runs only in the isolated game copy with outbound update checks disabled.

const BuildInfo = preload("res://mods/core/build_info.gd")

static func run(loader: Node, report: Array) -> void:
	var menu = loader.menu
	var page = menu._diagnostics
	var check := func(label, ok, details := ""): report.append([label, ok, details])
	var version := BuildInfo.detected_game()
	check.call("runtime detects the supported game", version == BuildInfo.GAME and page._compatibility.is_empty(), version)
	var zip := preload("res://tests/zip_install_test.gd")
	var path_preview := "user://panel_preview.zip"
	var written := zip._write_zip(path_preview, {"panel_preview.gd": zip.SCRIPT})
	menu._preview_zip(path_preview)
	await loader.get_tree().process_frame
	await loader.get_tree().process_frame
	check.call("ZIP preview replaces tabs within the quick panel", written and menu._review.is_visible_in_tree()
		and !menu._pages.visible and menu.root_panel.size.x <= menu.PANEL_WIDTH + 1 and menu._summary.text.contains("user_panel_preview"))
	menu._cancel_install()
	check.call("cancelling ZIP review restores Mods without installing", menu._manager.is_visible_in_tree()
		and menu._pending_path.is_empty() and menu._pending_digest.is_empty() and !FileAccess.file_exists("user://mods/panel_preview.gd"))
	DirAccess.remove_absolute(path_preview)
	var key: Button = menu._widgets.local_freedom.tp_key.node
	var original := key.text
	key.pressed.emit()
	var capturing: bool = loader.capturing_key
	menu._pages.current_tab = page.get_index()
	check.call("switching F9 tabs cancels key capture", capturing and !loader.capturing_key and key.text == original)
	await loader.get_tree().process_frame
	await loader.get_tree().process_frame
	check.call("F9 opens Diagnostics within panel width", page.is_visible_in_tree() and !menu._manager.visible and menu.root_panel.size.x <= menu.PANEL_WIDTH + 1, str(menu.root_panel.size))
	check.call("update checks default to off", !page._updates.button_pressed and !page._checker.checking and !page._release.visible)
	var rejected: bool = !loader.set_loader_setting("check_updates", "true")
	for value in [1, "true", {}, null]:
		loader.loader_settings.check_updates = value
		loader._sanitize_loader_settings()
		rejected = rejected and is_same(loader.loader_settings.check_updates, false)
	check.call("invalid config cannot opt in to GitHub", rejected)
	page._updates.button_pressed = true
	var config := ConfigFile.new()
	check.call("update preference saved without test traffic", config.load(loader.CONFIG_PATH) == OK and is_same(config.get_value("loader", "check_updates"), true) and !page._checker.checking)
	page._checker._finish("SP Relay 2.0.0 is available.", true)
	menu.refresh_loader_settings()
	menu.rebuild()
	check.call("release notice survives menu refresh", page._release.visible and menu._status.text.contains("2.0.0"))
	page._updates.button_pressed = false
	check.call("disabling checks clears notice and saves preference", !page._release.visible and !menu._status.text.contains("2.0.0") and config.load(loader.CONFIG_PATH) == OK and is_same(config.get_value("loader", "check_updates"), false))
	page._export()
	var path := "user://" + str(page._saved.text).trim_prefix("Saved ")
	var exported: bool = page._folder.visible and FileAccess.file_exists(path) and FileAccess.get_file_as_string(path).contains("Detected game: " + version)
	check.call("F9 exports a local report including the detected build", exported, page._saved.text)
	if exported: DirAccess.remove_absolute(path)
	menu._pages.current_tab = 0
	check.call("Back to mods preserves manager tabs", !page.visible and menu._manager.visible and menu.tabs.get_tab_count() == loader.mods.size())
	var compat_path := "user://panel_compat_preview.zip"
	var compat_folder := "user://mods/panel_compat"
	var compat_id := "user_panel_compat"
	var proof := "user://panel_compat_executed"
	var fixture := "extends Node\nfunc _init():\n\tFileAccess.open('%s', FileAccess.WRITE).store_string('executed')\n" % proof
	var entry := {"id": "PanelCompat", "name": "Panel Compatibility", "entry": "main.gd"}
	var compat_written := zip._write_zip(compat_path, {"mods/panel_compat/main.gd": fixture,
		"mods/panel_compat/mod.json": JSON.stringify(entry)})
	menu._preview_zip(compat_path)
	check.call("import preview explains restart and skipped override before consent", compat_written and menu._review.visible
		and menu._install_button.text == "INSTALL FOR NEXT LAUNCH" and menu._install_warning.text.contains("override.cfg")
		and menu._summary.text.contains("PanelCompat") and !DirAccess.dir_exists_absolute(compat_folder))
	menu._confirm_install()
	await loader.get_tree().process_frame
	await loader.get_tree().process_frame
	var imported = loader.get_mod(compat_id)
	check.call("confirming imported ZIP queues startup without executing its script", imported != null
		and loader.mod_enabled.get(compat_id, false) and !loader.is_mod_enabled(compat_id) and !FileAccess.file_exists(proof)
		and menu._notice.text.contains("Restart"))
	var selected: Control = menu.tabs.get_current_tab_control()
	var toggle_ok := false
	if selected != null and selected.get_meta("mod_id", "") == compat_id:
		for toggle in selected.find_children("*", "CheckButton", true, false):
			if toggle.text == "Next launch" and toggle.button_pressed: toggle_ok = true
	check.call("imported panel shows the queued launch state", toggle_ok)
	loader.set_mod_enabled(compat_id, false)
	loader._remove_dir_recursive_absolute(compat_folder)
	DirAccess.remove_absolute(compat_path)
	loader.reload_mods()
	# Let the queued panel rebuild and retired controls finish before the next
	# test captures widget references that it will use across frames.
	await loader.get_tree().process_frame
	await loader.get_tree().process_frame
