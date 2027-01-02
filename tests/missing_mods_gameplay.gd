extends RefCounted
## Quick-panel integration, executed only by the disposable gameplay suite.

class FixtureNet extends Node:
	var _test_mode := true
	var active := true
	var host_id := 100
	var peers: Array = []
	func _host_id() -> int: return host_id
	func _self_id() -> int: return 1
	func _lobby_active() -> bool: return active
	func get_peer_list() -> Array: return peers.duplicate(true)
	func get_peer_info(peer_id: int) -> Dictionary:
		for peer in peers:
			if peer.id == peer_id: return peer.duplicate(true)
		return {}
	func get_compatibility_report(_peer_id: int) -> Dictionary: return {"owners": {}}

static func _peer(id: int = 100) -> Dictionary:
	return {"id": id, "synced": true, "mods": ["user_missing_menu_fixture"], "caps": [],
		"compatibility_metadata": {"legacy": false, "api": 8, "versions": {"user_missing_menu_fixture": "1.2.0"}}}

static func run(loader: Node, report: Array) -> void:
	var check := func(label, ok, details := ""): report.append([label, ok, details])
	var menu = loader.menu
	var page = menu._network
	var network := FixtureNet.new()
	var original_net: Node = page._network
	var original_open: bool = menu.is_open
	var original_tab: int = menu._pages.current_tab
	var downloads_processing: bool = menu._downloads.is_processing()
	menu._downloads.set_process(false)
	var menu_processing: bool = menu.is_processing()
	var page_processing: bool = page.is_processing()
	var pending: Dictionary = page.pending_installs.duplicate(true)
	var next_launch: Dictionary = loader._next_launch_installs.duplicate()
	var original_seen: Dictionary = menu._network_seen.duplicate(true)
	var original_context: String = menu._network_context
	var original_peer: int = menu._network_peer
	menu.set_process(false)
	page.set_process(false)
	if menu.is_open: menu.close()
	page._network = network
	menu._network_seen.clear()
	menu._network_context = ""
	menu._network_banner.hide()
	var mouse_before: int = Input.mouse_mode
	network.peers = [_peer()]
	network.peers[0].synced = false
	menu._poll_missing_mods()
	check.call("missing mods notice waits for a completed handshake", !menu._network_banner.visible and menu._network_seen.is_empty())
	network.peers[0].synced = true
	network.peers[0].compatibility_metadata.legacy = true
	menu._poll_missing_mods()
	check.call("legacy Relay metadata produces no automatic notice", !menu._network_banner.visible and menu._network_seen.is_empty())
	network.peers[0].compatibility_metadata.legacy = false
	menu._poll_missing_mods()
	check.call("completed mismatch shows a nonintrusive notice", menu._network_banner.visible and menu._network_peer == 100
		and menu._network_seen.size() == 1 and !menu.is_open and Input.mouse_mode == mouse_before)
	menu._network_banner.hide()
	menu._poll_missing_mods()
	menu._poll_missing_mods()
	check.call("dismissed mismatch stays suppressed across repeated handshakes", !menu._network_banner.visible and menu._network_seen.size() == 1)
	network.peers[0].mods.append("user_changed_inventory_fixture")
	menu._poll_missing_mods()
	check.call("changed peer inventory receives one new notice", menu._network_banner.visible and menu._network_seen.size() == 2)
	menu._network_banner.hide()
	network.host_id = 200
	network.peers = [_peer(200)]
	menu._poll_missing_mods()
	check.call("host migration clears prior prompt history", menu._network_banner.visible and menu._network_peer == 200 and menu._network_seen.size() == 1)
	network.active = false
	network.peers.clear()
	menu._poll_missing_mods()
	check.call("lobby departure clears notices and prompt history", !menu._network_banner.visible and menu._network_seen.is_empty())
	network.active = true
	network.host_id = 100
	network.peers = [_peer()]
	menu._poll_missing_mods()
	check.call("rejoining allows the mismatch notice again", menu._network_banner.visible and menu._network_seen.size() == 1)
	network.peers[0].synced = false
	menu._poll_missing_mods()
	check.call("peer loss removes its visible notice", !menu._network_banner.visible)
	network.peers = [_peer()]
	menu.show_missing_mods(100)
	var saved_mouse: int = menu._previous_mouse_mode
	menu.show_missing_mods(100)
	check.call("repeated missing mods navigation preserves saved mouse mode", menu.is_open and menu._previous_mouse_mode == saved_mouse
		and menu._pages.current_tab == page.get_index())

	var zip := preload("res://tests/zip_install_test.gd")
	var path := "user://missing_menu_fixture.zip"
	var installed_path := "user://mods/missing_menu_fixture.gd"
	var proof := "user://missing_menu_fixture_executed"
	var id := "user_missing_menu_fixture"
	var script: String = zip.SCRIPT + "func _init():\n\tmod_version = \"1.2.0\"\n\tFileAccess.open('user://missing_menu_fixture_executed', FileAccess.WRITE).store_string('executed')\n"
	var written: bool = zip._write_zip(path, {"missing_menu_fixture.gd": script})
	menu._expected_id = "user_another_mod"
	menu._expected_version = "1.2.0"
	menu._preview_zip(path)
	check.call("missing mod preview refuses a different mod id", written and menu._pending_path.is_empty()
		and !menu._review.visible and !FileAccess.file_exists(installed_path) and !FileAccess.file_exists(proof))
	menu._expected_id = id
	menu._expected_version = "2.0.0"
	menu._preview_zip(path)
	check.call("missing mod preview refuses a known version mismatch", menu._pending_path.is_empty()
		and !menu._review.visible and !FileAccess.file_exists(installed_path) and !FileAccess.file_exists(proof))
	menu._expected_version = "1.2.0"
	menu._preview_zip(path)
	check.call("matching missing mod ZIP requests explicit restart-only consent", menu._review.visible
		and menu._pending_path == path and menu._install_button.text == "INSTALL FOR NEXT LAUNCH"
		and !FileAccess.file_exists(installed_path) and !FileAccess.file_exists(proof))
	var prior_mods: Array = loader.mods.duplicate()
	menu._confirm_install()
	await loader.get_tree().process_frame
	await loader.get_tree().process_frame
	var config := ConfigFile.new()
	check.call("missing native mod installs without reload discovery or script execution", FileAccess.file_exists(installed_path)
		and !FileAccess.file_exists(proof) and loader.get_mod(id) == null and loader.mods == prior_mods
		and !loader.is_mod_enabled(id) and loader.mod_enabled.get(id, false))
	check.call("missing mod enable preference is saved for next launch", config.load(loader.CONFIG_PATH) == OK
		and is_same(config.get_value("enabled", id, false), true))
	check.call("missing native mod stays inert when hot reload attempts discovery", loader._next_launch_installs.has(id)
		and loader._load_mod(installed_path, "missing_menu_fixture", true, "user://mods") == null
		and !FileAccess.file_exists(proof) and loader.mods == prior_mods)
	var restart := false
	for row in page.current_report.get("rows", []):
		if row.id == id: restart = row.kind == "restart"
	check.call("successful missing mod installation becomes restart pending", restart and page._notice.text.contains("next launch"))
	menu._show_mod(id)
	check.call("reviewing staged mod keeps restart guidance on Network", menu._pages.current_tab == page.get_index()
		and page._notice.text.contains("restart"))

	# Remove the staged fixture before any later suite reload can discover it.
	DirAccess.remove_absolute(installed_path)
	DirAccess.remove_absolute(path)
	if FileAccess.file_exists(proof): DirAccess.remove_absolute(proof)
	loader.mod_enabled.erase(id)
	loader._next_launch_installs = next_launch
	loader._save_config()
	page.pending_installs = pending
	page._network = original_net
	page._last_host = 0
	page.refresh()
	page.show_message("")
	menu._network_banner.hide()
	menu._network_seen = original_seen
	menu._network_context = original_context
	menu._network_peer = original_peer
	menu.close()
	if original_open:
		menu.open()
		menu._pages.current_tab = original_tab
	menu._downloads.set_process(downloads_processing)
	menu.set_process(menu_processing)
	page.set_process(page_processing)
	network.free()
