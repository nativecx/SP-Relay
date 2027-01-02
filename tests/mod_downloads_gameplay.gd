extends RefCounted
## Controller integration uses a fixture transport and the actual quick panel and installer.

const ZIP = preload("res://tests/zip_install_test.gd")
const Installer = preload("res://mods/core/zip_install.gd")

class FixtureNet extends Node:
	var _test_mode := true
	var host := 100
	var peers: Array = []
	func _host_id() -> int: return host
	func _self_id() -> int: return 1
	func _lobby_active() -> bool: return true
	func bind_mod_file_handler(_handler: Callable) -> bool: return true
	func get_peer_list() -> Array: return peers.duplicate(true)
	func get_peer_info(id: int) -> Dictionary:
		for peer in peers:
			if peer.id == id: return peer.duplicate(true)
		return {}
	func get_compatibility_report(_id: int) -> Dictionary: return {"owners": {}}

class FixtureTransfer extends Node:
	var requests: Array = []
	var paths: Array = []
	var cancelled := 0
	var released := 0
	func get_shares() -> Array: return []
	func clear_shares() -> void: pass
	func request_downloads(host: int, mods: Array) -> bool:
		requests.append({"host": host, "mods": mods.duplicate(true)})
		return true
	func cancel() -> void:
		cancelled += 1
		_clear()
	func release_downloads() -> void:
		released += 1
		_clear()
	func _clear() -> void:
		for path in paths: DirAccess.remove_absolute(path)
		paths.clear()
	func stage(entries: Array, folder: String) -> Array:
		var out := []
		DirAccess.make_dir_recursive_absolute(folder)
		for entry in entries:
			var path: String = folder.path_join(str(entry.path).get_file())
			DirAccess.copy_absolute(entry.path, path)
			paths.append(path)
			var copy: Dictionary = entry.duplicate(true)
			copy.path = path
			out.append(copy)
		return out

static func _entry(folder: String, stem: String, proof: String, version := "1.2.0") -> Dictionary:
	var path := folder.path_join(stem + ".zip")
	var script := ZIP.SCRIPT + "func _init():\n\tmod_version = \"%s\"\n\tFileAccess.open('%s', FileAccess.WRITE).store_string('executed')\n" % [version, proof]
	ZIP._write_zip(path, {stem + ".gd": script})
	return {"id": "user_" + stem, "version": version, "path": path, "digest": FileAccess.get_sha256(path)}

static func _peer(entries: Array) -> Dictionary:
	var mods := []
	var versions := {}
	for entry in entries:
		mods.append(entry.id)
		versions[entry.id] = entry.version
	return {"id": 100, "synced": true, "mods": mods, "caps": [],
		"compatibility_metadata": {"legacy": false, "api": 8, "versions": versions}}

static func _remove_staged(entries: Array, page: Node, loader: Node) -> void:
	for entry in entries:
		DirAccess.remove_absolute("user://mods/" + str(entry.id).trim_prefix("user_") + ".gd")
		page.pending_installs.erase(entry.id)
		loader.mod_enabled.erase(entry.id)
		loader._next_launch_installs.erase(entry.id)
	page.refresh()

static func run(loader: Node, report: Array) -> void:
	var check := func(label, ok, details := ""): report.append(["host downloads " + label, ok, details])
	var menu = loader.menu
	var page = menu._network
	var controller = menu._downloads
	var previous := {"net": page._network, "transfer": controller.transfer, "context": controller._context,
		"open": menu.is_open, "tab": menu._pages.current_tab, "menu_process": menu.is_processing(),
		"page_process": page.is_processing(), "controller_process": controller.is_processing(),
		"pending": page.pending_installs.duplicate(true), "enabled": loader.mod_enabled.duplicate(true),
		"read_only": loader._config.read_only, "safe_mode": loader._recovery._status.safe_mode,
		"host": controller._host, "elapsed": controller._elapsed, "next_launch": loader._next_launch_installs.duplicate()}
	menu.set_process(false)
	page.set_process(false)
	controller.set_process(false)
	if menu.is_open: menu.close()
	var network := FixtureNet.new()
	var transport := FixtureTransfer.new()
	page._network = network
	controller.transfer = transport
	controller._context = "1/100"
	var folder := "user://relay_downloads_gameplay_" + Crypto.new().generate_random_bytes(6).hex_encode()
	DirAccess.make_dir_recursive_absolute(folder)
	var stem := folder.get_file()
	var proof := folder.path_join("executed")
	var entries := [_entry(folder, stem + "_a", proof), _entry(folder, stem + "_b", proof)]
	var requested := []
	for entry in entries: requested.append({"id": entry.id, "version": entry.version})
	network.peers = [_peer(entries)]
	page._last_host = 0
	page.refresh()
	page.select_peer(100)
	var prior_mods: Array = loader.mods.duplicate()
	var installed_a := "user://mods/" + stem + "_a.gd"
	var installed_b := "user://mods/" + stem + "_b.gd"

	loader._config.read_only = true
	controller._request_all(requested)
	check.call("refuses read-only settings before requesting bytes", transport.requests.is_empty() and !controller.is_busy())
	loader._config.read_only = false
	loader._recovery._status.safe_mode = true
	controller._request_all(requested)
	check.call("refuses safe mode before requesting bytes", transport.requests.is_empty() and !controller.is_busy())
	loader._recovery._status.safe_mode = false
	controller._request_all(requested)
	check.call("freezes requested ids and versions for the current host", transport.requests.size() == 1
		and transport.requests[0].host == 100 and transport.requests[0].mods == requested and controller.is_busy())
	controller.cancel()
	check.call("cancellation clears work without installing or executing", !controller.is_busy() and transport.cancelled > 0
		and !FileAccess.file_exists(installed_a) and !FileAccess.file_exists(proof))

	controller._request_all(requested)
	var staged: Array = transport.stage(entries, folder.path_join("quarantine"))
	controller._downloads_ready([staged[0], staged[0]])
	controller.cancel()
	controller._request_all(requested)
	await loader.get_tree().process_frame
	await loader.get_tree().process_frame
	check.call("cancelled archive-check coroutine cannot fail a new download batch", controller.is_busy() and controller._batch == requested
		and controller._ready_entries.is_empty())
	controller.cancel()
	controller._request_all(requested)
	staged = transport.stage(entries, folder.path_join("quarantine"))
	await controller._downloads_ready([staged[0], staged[0]])
	check.call("rejects duplicate archives and releases quarantine", !controller.is_busy() and controller._ready_entries.is_empty()
		and !FileAccess.file_exists(staged[0].path) and page._notice.text.contains("duplicate"))
	controller._request_all(requested)
	staged = transport.stage(entries, folder.path_join("quarantine"))
	staged[0].id = "user_unrequested_fixture"
	await controller._downloads_ready(staged)
	check.call("refuses unrequested archive identity", !controller.is_busy() and page._notice.text.contains("unexpected"))
	var wrong := _entry(folder, stem + "_a", proof, "2.0.0")
	controller._request_all(requested)
	staged = transport.stage([wrong, entries[1]], folder.path_join("quarantine"))
	await controller._downloads_ready(staged)
	check.call("refuses a known archive version mismatch", !controller.is_busy() and page._notice.text.contains("version 1.2.0")
		and !FileAccess.file_exists(installed_a))
	entries[0] = _entry(folder, stem + "_a", proof)

	controller._request_all(requested)
	staged = transport.stage(entries, folder.path_join("quarantine"))
	await controller._downloads_ready(staged)
	check.call("verified files stay quarantined until explicit review", controller.is_busy() and !controller._reviewing
		and page._progress_review.visible and FileAccess.file_exists(staged[0].path) and !FileAccess.file_exists(installed_a)
		and !FileAccess.file_exists(proof) and loader.mods == prior_mods)
	controller.review_downloads()
	check.call("final consent lists every mod with checksums and restart warning", menu._review.visible and menu._operation_confirm.is_valid()
		and menu._summary.text.contains(entries[0].id) and menu._summary.text.contains(entries[1].id)
		and menu._summary.text.contains(entries[0].digest) and menu._install_warning.text.contains("next launch")
		and menu._install_button.text == "INSTALL ALL" and !FileAccess.file_exists(installed_a))
	menu._cancel_install()
	check.call("declining final consent cancels and removes quarantined files", !controller.is_busy() and !menu._review.visible
		and !FileAccess.file_exists(staged[0].path) and !FileAccess.file_exists(installed_a))
	menu.close()
	controller._request_all(requested)
	staged = transport.stage(entries, folder.path_join("quarantine"))
	await controller._downloads_ready(staged)
	controller.review_downloads()
	menu._confirm_install()
	for frame in 5: await loader.get_tree().process_frame
	check.call("confirmed batch installs both mods for restart without executing scripts", !controller.is_busy()
		and FileAccess.file_exists(installed_a) and FileAccess.file_exists(installed_b) and !FileAccess.file_exists(proof)
		and loader.mods == prior_mods and loader.get_mod(entries[0].id) == null and !loader.is_mod_enabled(entries[0].id))
	var config := ConfigFile.new()
	var loaded := config.load(loader.CONFIG_PATH) == OK
	check.call("persists both enable choices and restart-pending rows", loaded and page.pending_installs.has(entries[0].id)
		and page.pending_installs.has(entries[1].id) and config.get_value("enabled", entries[0].id, false)
		and config.get_value("enabled", entries[1].id, false) and transport.released > 0
		and !FileAccess.file_exists(staged[0].path) and page._progress_label.text.contains("Installed 2"))
	check.call("queued native mods remain excluded from discovery during hot reload", loader._next_launch_installs.has(entries[0].id)
		and loader._next_launch_installs.has(entries[1].id)
		and loader._load_mod(installed_a, stem + "_a", true, "user://mods") == null
		and loader._load_mod(installed_b, stem + "_b", true, "user://mods") == null
		and !FileAccess.file_exists(proof) and loader.mods == prior_mods)
	check.call("restart deferral accepts only valid absent user mods", !loader._defer_mod_until_restart("local_freedom")
		and !loader._defer_mod_until_restart("user_../invalid") and !loader._defer_mod_until_restart("user_"))
	_remove_staged(entries, page, loader)

	menu.close()
	controller._request_all(requested)
	staged = transport.stage(entries, folder.path_join("quarantine"))
	await controller._downloads_ready(staged)
	# An existing second destination is a conflict discovered again at installation.
	var conflict := FileAccess.open(installed_b, FileAccess.WRITE)
	conflict.store_string("preserve existing file")
	conflict.close()
	controller.review_downloads()
	menu._confirm_install()
	for frame in 5: await loader.get_tree().process_frame
	check.call("partial failure reports one installed and preserves the conflicting file", !controller.is_busy()
		and FileAccess.file_exists(installed_a) and FileAccess.get_file_as_string(installed_b) == "preserve existing file"
		and page._notice.text.contains("Installed 1 of 2") and page.pending_installs.has(entries[0].id)
		and !page.pending_installs.has(entries[1].id) and !FileAccess.file_exists(proof) and loader.mods == prior_mods)
	check.call("partial batch preserves restart-only exclusion for the completed mod", loader._next_launch_installs.has(entries[0].id)
		and !loader._next_launch_installs.has(entries[1].id)
		and loader._load_mod(installed_a, stem + "_a", true, "user://mods") == null and !FileAccess.file_exists(proof))
	_remove_staged(entries, page, loader)

	# Restore every replaced controller dependency before subsequent suite reloads.
	controller.cancel()
	menu._cancel_install()
	page.pending_installs = previous.pending
	page._network = previous.net
	page._last_host = 0
	page.set_install_progress({"active": false, "phase": "cancelled"})
	page._install_progress.hide()
	page.refresh()
	page.show_message("")
	controller.transfer = previous.transfer
	controller._context = previous.context
	controller._host = previous.host
	controller._elapsed = previous.elapsed
	loader.mod_enabled = previous.enabled
	loader._next_launch_installs = previous.next_launch
	loader._config.read_only = previous.read_only
	loader._recovery._status.safe_mode = previous.safe_mode
	loader._save_config()
	menu.close()
	if previous.open:
		menu.open()
		menu._pages.current_tab = previous.tab
	controller.set_process(previous.controller_process)
	page.set_process(previous.page_process)
	menu.set_process(previous.menu_process)
	network.free()
	transport.free()
	Installer._cleanup(folder)
