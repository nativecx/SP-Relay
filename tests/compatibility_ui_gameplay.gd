extends RefCounted
## Inventory UI checks use local fixtures and never alter the running lobby.

const Page = preload("res://mods/core/compatibility_page.gd")

class FixtureMod extends RefCounted:
	var mod_id := "user_disabled"
	var mod_version := "1.0.0"

class FixtureLoader extends Node:
	var mods: Array = [FixtureMod.new()]
	var mod_enabled := {"user_disabled": false}
	func is_mod_enabled(_id: String) -> bool: return false
	func get_api_version() -> int: return 8
	func get_registered_items() -> Array: return []
	func get_registered_characters() -> Array: return []
	func get_registered_emotes() -> Array: return []
	func get_peer_diagnostics() -> Array:
		return [{"id": "100", "name": "[b]Player[/b]"}, {"id": "200", "name": "Other player"}]

class FixtureNet extends Node:
	var host_id: int = 100
	var peers: Array = [
		{"id": 100, "synced": true, "mods": ["user_shared", "user_disabled"], "caps": [],
			"compatibility_metadata": {"legacy": false, "api": 8, "versions": {"user_shared": "1.2.0", "user_disabled": "1.0.0"}}},
		{"id": 200, "synced": false, "mods": [], "caps": []}]
	func _host_id() -> int: return host_id
	func get_peer_list() -> Array: return peers.duplicate(true)
	func get_compatibility_report(_peer: int) -> Dictionary: return {"owners": {}}

static func run(loader: Node, report: Array) -> void:
	var check := func(label, ok, details := ""): report.append([label, ok, details])
	var fixtures := FixtureLoader.new()
	var network := FixtureNet.new()
	var page := Page.new()
	var menu = loader.menu
	var previous: int = menu._pages.current_tab
	var tabs_visible: bool = menu._pages.tabs_visible
	menu._pages.tabs_visible = false
	page.name = "NETWORK TEST"
	menu._pages.add_child(page)
	page.initialize(fixtures, network)
	menu._pages.current_tab = page.get_index()
	await loader.get_tree().process_frame
	await loader.get_tree().process_frame
	check.call("compatibility page defaults to host within quick panel width", page.selected_peer == 100
		and page.is_visible_in_tree() and menu.root_panel.size.x <= menu.PANEL_WIDTH + 1, str(menu.root_panel.size))
	check.call("peer names remain literal plain text", page._selector.get_item_text(0) == "[b]Player[/b] (host)"
		and page._details.find_children("*", "RichTextLabel", true, false).is_empty())
	var installed := []
	var reviewed := []
	page.install_requested.connect(func(id, version): installed.append([id, version]))
	page.mod_requested.connect(func(id): reviewed.append(id))
	for button in page._details.find_children("*", "Button", true, false):
		if button.text == "INSTALL ZIP": button.pressed.emit()
		elif button.text == "REVIEW INSTALLED MOD": button.pressed.emit()
	check.call("missing mod ZIP action pins advertised id and version", installed == [["user_shared", "1.2.0"]])
	check.call("disabled mod action requests review without enabling code", reviewed == ["user_disabled"]
		and !fixtures.mod_enabled.user_disabled)
	var bulk := []
	var cancelled := []
	var share_actions := []
	var review_actions := []
	page.install_all_requested.connect(func(mods): bulk.append(mods))
	page.install_cancel_requested.connect(func(): cancelled.append(true))
	page.share_requested.connect(func(): share_actions.append("share"))
	page.stop_sharing_requested.connect(func(): share_actions.append("stop"))
	page.review_downloads_requested.connect(func(): review_actions.append(true))
	page.set_sharing_state(false, 0)
	page._request_share()
	check.call("sharing controls stay hidden for clients", !page._sharing.visible and share_actions.is_empty())
	page.set_sharing_state(true, 2)
	page._share_button.pressed.emit()
	page._stop_sharing.pressed.emit()
	check.call("host controls explicitly request share and stop", share_actions == ["share", "stop"]
		and page._sharing.visible and page._sharing_note.text.contains("2 archive") and page._stop_sharing.visible)
	page.set_sharing_state(false, 0)
	var saved_report: Dictionary = page.current_report.duplicate(true)
	page.current_report.rows.append_array([
		{"id": "user_z", "version": "3.0.0", "kind": "missing"},
		{"id": "builtin_missing", "version": "1.0.0", "kind": "missing"},
		{"id": "user_restart", "version": "1.0.0", "kind": "restart"},
		{"id": "user_version", "version": "2.0.0", "kind": "version"}])
	page._render()
	page._install_all.pressed.emit()
	var expected_bulk := [{"id": "user_shared", "version": "1.2.0"}, {"id": "user_z", "version": "3.0.0"}]
	check.call("Install All freezes sorted missing user mods only", bulk.size() == 1 and bulk[0] == expected_bulk)
	page.current_report.rows[0].version = "changed-after-click"
	page._request_install_all()
	page._request_install("user_shared", "1.2.0")
	check.call("active bulk install blocks repeat and conflicting install actions", bulk.size() == 1
		and bulk[0] == expected_bulk and installed.size() == 1 and page._selector.disabled and page._install_all.disabled
		and page._install_buttons.all(func(button): return button.disabled))
	page.select_peer(200)
	check.call("active bulk install keeps selected peer pinned", page.selected_peer == 100)
	page.set_install_progress({"active": true, "phase": "downloading", "completed": 1, "total": 3,
		"received": 512, "bytes": 1024, "mod_id": "user_shared"})
	page.refresh()
	check.call("download progress reflects bytes without an editable slider", is_equal_approx(page._progress_bar.value, 50.0)
		and page._progress_bar is ProgressBar and page._progress_bar.mouse_filter == Control.MOUSE_FILTER_IGNORE
		and page._progress_bar.focus_mode == Control.FOCUS_NONE and page._progress_label.text.begins_with("Downloading user_shared")
		and page._progress_label.text.contains("1 / 3 mods") and page._install_progress.visible)
	page._progress_cancel.pressed.emit()
	page._request_install_cancel()
	check.call("progress cancellation emits once and disables Cancel", cancelled == [true] and page._progress_cancel.disabled)
	page.set_install_progress({"active": false, "phase": "complete", "completed": 99, "total": 3,
		"message": "Restart when ready."})
	check.call("completed progress stays visible and unlocks controls", page._progress_bar.value == 100
		and page._install_progress.visible and !page._progress_cancel.visible and !page._selector.disabled
		and page._progress_label.text.contains("Restart when ready."))
	page.set_install_progress({"active": true, "phase": "checking", "completed": -10, "total": 3, "received": -1, "bytes": -1})
	check.call("archive work uses actual clamped progress without download wording", page._progress_bar.value == 0
		and page._progress_label.text.begins_with("Checking archives") and !page._progress_cancel.disabled)
	page.set_install_progress({"active": false, "phase": "cancelled", "completed": 0, "total": 3})
	page.current_report = saved_report.duplicate(true)
	page._request_download([{"id": "user_shared", "version": "1.2.0"}])
	check.call("individual Download uses the same guarded batch flow", bulk.size() == 2
		and bulk[1] == [{"id": "user_shared", "version": "1.2.0"}] and page._install_active)
	page.set_install_progress({"active": true, "phase": "ready", "completed": 1, "total": 1,
		"message": "Press F9 to review."})
	page._progress_review.pressed.emit()
	page._request_review_downloads()
	check.call("download consent waits behind an explicit one-time review action", page._progress_review.visible
		and page._progress_review.disabled and review_actions == [true]
		and page._progress_label.text.begins_with("Ready for review"))
	page.set_install_progress({"active": false, "phase": "cancelled", "completed": 0, "total": 1})
	page.current_report = saved_report.duplicate(true)
	page.current_report.complete = false
	page._request_install_all()
	check.call("incomplete inventory cannot start Install All", bulk.size() == 2 and !page._install_active)
	page.current_report = saved_report
	page.refresh()
	page.mark_pending_install("user_shared", "1.2.0")
	var queued := false
	for row in page.current_report.rows:
		if row.id == "user_shared": queued = row.kind == "restart"
	check.call("staged missing mod changes to restart pending without loading", queued and fixtures.mods.size() == 1)
	page.show_message("Installed for next launch.")
	page.refresh()
	check.call("network install result survives inventory refresh", page._notice.visible
		and page._notice.text == "Installed for next launch.")
	page.select_peer(200)
	check.call("pending peer reports waiting without automatic mismatch", page.selected_peer == 200
		and page.current_report.state == "waiting" and !page.current_report.actionable)
	network.host_id = 200
	page.select_peer(100)
	check.call("host migration resets comparison to the current host", page.selected_peer == 200)
	network.peers.clear()
	page.refresh()
	check.call("leaving clears compatibility rows and selection", page.selected_peer == 0
		and page.current_report.is_empty() and page._selector.disabled)
	menu._pages.current_tab = previous
	menu._pages.tabs_visible = tabs_visible
	menu._pages.remove_child(page)
	page.free()
	fixtures.free()
	network.free()
