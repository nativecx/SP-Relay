extends Node
## Consent and installation UI for the bounded host archive transport.

const Archives = preload("res://mods/core/shared_archives.gd")
const Installer = preload("res://mods/core/zip_install.gd")
const Transfer = preload("res://mods/core/mod_transfer.gd")
const MAX_BATCH_BYTES := 256 * 1024 * 1024

var transfer: Node
var _menu: Node
var _archives := Archives.new()
var _share_picker: FileDialog
var _elapsed := 0.0
var _context := ""
var _batch: Array = []
var _ready_entries: Array = []
var _busy := false
var _reviewing := false
var _generation := 0
var _host := 0
var _shared_root := ""

func initialize(menu: Node) -> void:
	_menu = menu
	process_mode = Node.PROCESS_MODE_ALWAYS
	_menu._network.install_all_requested.connect(_request_all)
	_menu._network.install_cancel_requested.connect(cancel)
	_menu._network.share_requested.connect(_choose_shares)
	_menu._network.stop_sharing_requested.connect(_stop_sharing)
	_menu._network.review_downloads_requested.connect(review_downloads)
	_refresh_transport()

func is_busy() -> bool:
	return _busy or _reviewing

func _net() -> Node:
	return _menu._network.net() if is_instance_valid(_menu) else null

func _key() -> String:
	var net := _net()
	if net == null or !net._lobby_active(): return ""
	var lobby_id: int = 1 if net._test_mode else int(Network.lobby_id)
	return "%d/%d" % [lobby_id, net._host_id()]

func _refresh_transport() -> void:
	var net := _net()
	if net == null or !net.has_method("bind_mod_file_handler"): return
	if transfer == null:
		transfer = Transfer.new()
		add_child(transfer)
		if !transfer.initialize(net):
			transfer.queue_free()
			transfer = null
			return
		transfer.progress.connect(_show_progress)
		transfer.download_ready.connect(_downloads_ready)
		transfer.failed.connect(_fail)
	var key := _key()
	if key != _context:
		if !_context.is_empty():
			cancel()
			_stop_sharing()
		_context = key
	var host: bool = !key.is_empty() and net._host_id() == net._self_id()
	_menu._network.set_sharing_state(host, transfer.get_shares().size(), !is_busy())

func _process(delta: float) -> void:
	_elapsed += delta
	if _elapsed < 1.0: return
	_elapsed = 0.0
	_refresh_transport()

func _show_progress(state: Dictionary) -> void:
	_menu._network.set_install_progress(state)

func _message(value: String, error: bool = false) -> void:
	_menu._network.show_message(value, error)

func _choose_shares() -> void:
	if is_busy(): return
	var net := _net()
	if net == null or _key().is_empty() or net._host_id() != net._self_id():
		_message("Only the current lobby host can share mod ZIPs.", true)
		return
	if _share_picker == null:
		_share_picker = FileDialog.new()
		_share_picker.title = "Choose original mod ZIPs you have permission to share"
		_share_picker.file_mode = FileDialog.FILE_MODE_OPEN_FILES
		_share_picker.access = FileDialog.ACCESS_FILESYSTEM
		_share_picker.use_native_dialog = true
		_share_picker.add_filter("*.zip", "ZIP archives")
		_share_picker.files_selected.connect(_review_shares)
		add_child(_share_picker)
	_share_picker.popup_centered_clamped(Vector2i(720, 480))

func _review_shares(paths: PackedStringArray) -> void:
	if is_busy(): return
	var reviewed: Dictionary = _archives.review(Array(paths), _menu.loader)
	if !reviewed.ok:
		_message(reviewed.error, true)
		return
	var context := _key()
	if context.is_empty() or _net()._host_id() != _net()._self_id(): return
	_reviewing = true
	var lines := PackedStringArray()
	for entry in reviewed.entries:
		lines.append("%s  %s  (%s)" % [entry.id, entry.version if !entry.version.is_empty() else "unknown version", String.humanize_size(entry.size)])
	_menu.review_operation("Share these mod ZIPs?", "\n".join(lines),
		"Only share files you have permission to redistribute. These original ZIPs will be available to verified Relay players in this lobby. Archives can include documentation and bundled loader code. Review their contents first. Sharing stops when you leave or the host changes. A matching checksum does not establish trust.",
		"Allow sharing", _confirm_shares.bind(reviewed, context), _dismiss_review)

func _confirm_shares(reviewed: Dictionary, context: String) -> void:
	_reviewing = false
	if context != _key() or context.is_empty() or _net()._host_id() != _net()._self_id():
		_message("The lobby changed. Choose the archives again.", true)
		return
	var prepared: Dictionary = _archives.prepare(reviewed)
	if !prepared.ok:
		_message(prepared.error, true)
		return
	var result: Dictionary = transfer.set_shares(prepared.entries)
	if !result.ok:
		_stop_sharing()
		_message(result.error, true)
		return
	if !_shared_root.is_empty(): _archives.cleanup(_shared_root)
	_shared_root = str(prepared.root)
	_message("Sharing %d mod ZIP(s) with this lobby. You can stop sharing at any time." % prepared.entries.size())
	_refresh_transport()

func _dismiss_review() -> void:
	_reviewing = false

func _stop_sharing() -> void:
	if transfer != null: transfer.clear_shares()
	_archives.clear()
	_shared_root = ""
	if is_instance_valid(_menu):
		var net := _net()
		var hosting: bool = net != null and !_key().is_empty() and net._host_id() == net._self_id()
		_menu._network.set_sharing_state(hosting, 0, !is_busy())

func _request_all(mods: Array) -> void:
	if is_busy(): return
	_refresh_transport()
	var net := _net()
	if transfer == null or net == null or _key().is_empty():
		_fail("Join a Relay lobby before downloading mods.")
		return
	if _menu.loader.get_recovery_status().safe_mode or _menu.loader._config.read_only:
		_fail("Restart with writable settings outside safe mode before installing mods.")
		return
	_host = net._host_id()
	if _host == net._self_id() or _menu._network.selected_peer != _host:
		_fail("Downloads are available from the lobby host. Select the host to continue.")
		return
	_menu._network.refresh()
	var report: Dictionary = _menu._network.current_report
	if !report.get("complete", false) or mods.is_empty() or mods.size() > 64:
		_fail("Wait for a complete host inventory before downloading mods.")
		return
	var available := {}
	for row in report.get("rows", []):
		if row.kind == "missing" and str(row.id).begins_with("user_"):
			available[row.id] = str(row.version)
	var selected := []
	var seen := {}
	for mod in mods:
		if !(mod is Dictionary) or !available.has(mod.get("id", "")) or seen.has(mod.id) or str(mod.get("version", "")) != available[mod.id]:
			_fail("The missing mod list changed. Review the host inventory again.")
			return
		seen[mod.id] = true
		selected.append({"id": str(mod.id), "version": str(mod.version)})
	_batch = selected
	_busy = true
	_generation += 1
	if !transfer.request_downloads(_host, _batch):
		_fail("The host cannot provide downloads. Both players need this Relay build, and the host must choose Share ZIPs first.")

func _downloads_ready(entries: Array) -> void:
	if !_busy: return
	var generation := _generation
	var reviewed := []
	var total := 0
	var seen := {}
	for entry in entries:
		if generation != _generation: return
		if !(entry is Dictionary) or seen.has(entry.get("id", "")):
			_fail("The host returned duplicate or invalid archives.")
			return
		seen[entry.get("id", "")] = true
		var expected := {}
		for mod in _batch:
			if mod.id == entry.get("id", ""): expected = mod
		if expected.is_empty():
			_fail("The host returned an unexpected mod.")
			return
		var info := Installer.inspect(str(entry.path))
		var match_result := Installer.matches_expected(info, expected.id, expected.version)
		if !match_result.ok or str(info.get("digest", "")) != str(entry.get("digest", "")):
			_fail(str(match_result.get("error", "")) if !match_result.ok else "A downloaded archive changed.")
			return
		total += int(info.total)
		if total > MAX_BATCH_BYTES:
			_fail("Downloaded mods exceed the 256 MiB unpacked batch limit.")
			return
		reviewed.append({"id": expected.id, "version": expected.version, "path": entry.path,
			"digest": info.digest, "version_verified": match_result.version_verified})
		_show_progress({"active": true, "phase": "checking", "completed": reviewed.size(), "total": entries.size(), "mod_id": expected.id})
		await get_tree().process_frame
	if generation != _generation: return
	if reviewed.size() != _batch.size():
		_fail("The host did not provide every requested mod.")
		return
	_ready_entries = reviewed
	_show_progress({"active": true, "phase": "ready", "completed": reviewed.size(), "total": reviewed.size(),
		"message": "Downloads verified. Review before installing. Open F9, then Network, if this panel is closed."})
	if _menu.is_open: review_downloads()

func review_downloads() -> void:
	if !is_busy() or _ready_entries.is_empty() or _reviewing: return
	if _key() != _context or _net()._host_id() != _host:
		_fail("The host changed. Download the mods again.")
		return
	_reviewing = true
	var lines := PackedStringArray()
	var unknown := false
	for entry in _ready_entries:
		lines.append("%s  %s\nSHA-256 %s" % [entry.id, entry.version if !entry.version.is_empty() else "unknown version", entry.digest])
		unknown = unknown or !entry.version_verified
	var warning := "Only install scripts you trust. The host supplied these files, and scripts run with your Windows account's permissions. Matching checksums confirm the received bytes. They do not prove safety or identical source on the host. Installation takes effect on your next launch without reloading this session."
	if unknown: warning += "\n\nSome archive versions could not be verified. Confirm their versions with the author or host."
	_menu.review_operation("Install downloaded mods?", "\n\n".join(lines), warning,
		"Install All", _install_ready, cancel)

func _install_ready() -> void:
	_reviewing = false
	if !_busy or _ready_entries.is_empty(): return
	var generation := _generation
	var entries := _ready_entries.duplicate(true)
	var completed := 0
	for entry in entries:
		if generation != _generation: return
		if _menu.loader.get_recovery_status().safe_mode or _menu.loader._config.read_only:
			_fail("Installation stopped because settings are read-only or safe mode is active. Already installed mods remain queued for the next launch.")
			return
		if _key() != _context or _net()._host_id() != _host:
			_fail("The lobby changed. Already installed mods remain queued for the next launch.")
			return
		_show_progress({"active": true, "phase": "installing", "completed": completed, "total": entries.size(), "mod_id": entry.id})
		await get_tree().process_frame
		if generation != _generation: return
		if _key() != _context or _net()._host_id() != _host or _menu.loader.get_recovery_status().safe_mode or _menu.loader._config.read_only:
			_fail("Installation conditions changed. Already installed mods remain queued for the next launch.")
			return
		var result := Installer.install(entry.path, entry.digest, entry.id, entry.version)
		if !result.ok:
			_fail("Installed %d of %d. %s Already installed mods remain queued for the next launch." % [completed, entries.size(), result.error])
			return
		_menu.loader.mod_enabled[entry.id] = true
		_menu.loader._save_config()
		_menu._network.mark_pending_install(entry.id, entry.version)
		completed += 1
	_busy = false
	_ready_entries.clear()
	_batch.clear()
	transfer.release_downloads()
	_show_progress({"active": false, "phase": "complete", "completed": completed, "total": entries.size(),
		"message": "Installed %d mod(s). Leave the lobby and restart the game when ready." % completed})

func _close_review() -> void:
	if is_instance_valid(_menu) and _menu._operation_cancel.is_valid() and _menu._operation_cancel.get_object() == self:
		_menu._operation_cancel = Callable()
		_menu._cancel_install()

func cancel() -> void:
	_close_review()
	_generation += 1
	var had_work := is_busy()
	_busy = false
	_reviewing = false
	_ready_entries.clear()
	_batch.clear()
	if transfer != null: transfer.cancel()
	if had_work:
		_show_progress({"active": false, "phase": "cancelled", "message": "Cancelled. Already installed mods remain queued for the next launch."})

func _fail(message: String) -> void:
	_close_review()
	_generation += 1
	_busy = false
	_reviewing = false
	_ready_entries.clear()
	_batch.clear()
	if transfer != null: transfer.cancel()
	_show_progress({"active": false, "phase": "error", "message": message, "error": true})
	_message(message, true)

func _exit_tree() -> void:
	_archives.clear()
