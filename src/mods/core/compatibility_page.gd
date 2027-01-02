extends ScrollContainer
## Advisory peer inventory and explicitly registered compatibility requirements.

signal install_requested(mod_id: String, version: String)
signal install_all_requested(mods: Array)
signal install_cancel_requested()
signal share_requested()
signal stop_sharing_requested()
signal review_downloads_requested()
signal mod_requested(mod_id: String)
signal status_changed(text: String, warning: bool)

const Relay = preload("res://mods/core/relay_theme.gd")
const Status = preload("res://mods/core/compatibility_status.gd")

var selected_peer: int = 0
var current_report: Dictionary = {}
var pending_installs: Dictionary = {}
var _loader: Node
var _network: Node
var _body := VBoxContainer.new()
var _selector := OptionButton.new()
var _summary := Relay.label("", 18)
var _notice := Relay.label("", 16)
var _install_progress := VBoxContainer.new()
var _progress_label := Relay.label("", 16)
var _progress_bar := ProgressBar.new()
var _progress_cancel: Button
var _progress_review: Button
var _review_ready := false
var _review_requested := false
var _install_active := false
var _cancel_requested := false
var _install_all: Button
var _install_buttons: Array[Button] = []
var _sharing := VBoxContainer.new()
var _sharing_note := Relay.label("", 16)
var _share_button: Button
var _stop_sharing: Button
var _sharing_host := false
var _sharing_available := false
var _sharing_count := 0
var _details := VBoxContainer.new()
var _diagnostics := preload("res://mods/core/peer_diagnostics.gd").new()
var _elapsed: float = 0.0
var _last_host: int = 0
var _display_key := ""
var _peer_ids: Array = []
var _peer_labels: Array = []
var _peer_names: Dictionary = {}
var _names_until: int = 0

func initialize(loader: Node, network: Node = null) -> void:
	_loader = loader
	_network = network
	process_mode = Node.PROCESS_MODE_ALWAYS
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.add_theme_constant_override("separation", 10)
	add_child(_body)
	_body.add_child(Relay.heading("Compatibility status"))
	_paragraph(_body, "Compare active mods with another Relay player. Differences can be optional, including client-only mods. Relay does not kick players for inventory differences.")
	_selector.fit_to_longest_item = false
	_selector.clip_text = true
	_selector.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_selector.add_theme_font_size_override("font_size", 18)
	_selector.item_selected.connect(_select_index)
	_body.add_child(_selector)
	_summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body.add_child(_summary)
	_notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_notice.hide()
	_body.add_child(_notice)
	_sharing.add_theme_constant_override("separation", 6)
	_sharing.hide()
	_body.add_child(_sharing)
	_sharing_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_sharing.add_child(_sharing_note)
	var sharing_actions := HBoxContainer.new()
	sharing_actions.add_theme_constant_override("separation", 8)
	_sharing.add_child(sharing_actions)
	_share_button = Relay.button("Share ZIPs", _request_share)
	sharing_actions.add_child(_share_button)
	_stop_sharing = Relay.button("Stop sharing", _request_stop_sharing)
	sharing_actions.add_child(_stop_sharing)
	_install_progress.add_theme_constant_override("separation", 6)
	_install_progress.hide()
	_body.add_child(_install_progress)
	_progress_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_install_progress.add_child(_progress_label)
	_progress_bar.custom_minimum_size.y = 18
	_progress_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_progress_bar.focus_mode = Control.FOCUS_NONE
	_progress_bar.min_value = 0
	_progress_bar.max_value = 100
	_progress_bar.show_percentage = true
	_progress_bar.add_theme_color_override("font_color", Color.WHITE)
	_progress_bar.add_theme_color_override("font_outline_color", Color.BLACK)
	_progress_bar.add_theme_constant_override("outline_size", 3)
	_install_progress.add_child(_progress_bar)
	var progress_actions := HBoxContainer.new()
	progress_actions.alignment = BoxContainer.ALIGNMENT_END
	progress_actions.add_theme_constant_override("separation", 8)
	_install_progress.add_child(progress_actions)
	_progress_review = Relay.button("Review downloads", _request_review_downloads)
	_progress_review.hide()
	progress_actions.add_child(_progress_review)
	_progress_cancel = Relay.button("Cancel", _request_install_cancel)
	_progress_cancel.size_flags_horizontal = Control.SIZE_SHRINK_END
	progress_actions.add_child(_progress_cancel)
	_details.add_theme_constant_override("separation", 10)
	_body.add_child(_details)
	visibility_changed.connect(func():
		if is_visible_in_tree(): refresh())
	refresh()

func net() -> Node:
	if is_instance_valid(_network): return _network
	return get_node_or_null("/root/ModNet") if is_inside_tree() else null

func peer_name(peer_id: int) -> String:
	if is_instance_valid(_loader) and Time.get_ticks_msec() >= _names_until:
		_names_until = Time.get_ticks_msec() + 1000
		_peer_names.clear()
		for row in _loader.get_peer_diagnostics():
			var id := str(row.get("id", ""))
			_peer_names[id] = str(row.get("name", id)).left(96)
	return str(_peer_names.get(str(peer_id), str(peer_id)))

func _local_inventory() -> Dictionary:
	var mods := {}
	for mod in _loader.mods:
		var id: String = str(mod.mod_id)
		mods[id] = {"version": str(mod.mod_version), "active": _loader.is_mod_enabled(id),
			"requested": bool(_loader.mod_enabled.get(id, false)), "imported": mod.has_method("_start_compat")}
	for id in pending_installs:
		if !mods.has(id):
			mods[id] = {"version": str(pending_installs[id]), "active": false,
				"requested": bool(_loader.mod_enabled.get(id, true)), "imported": true}
	return {"mods": mods, "signatures": _diagnostics.signatures(_loader), "api": _loader.get_api_version()}

func mark_pending_install(mod_id: String, version: String) -> void:
	if is_instance_valid(_loader) and _loader.has_method("_defer_mod_until_restart"):
		_loader._defer_mod_until_restart(mod_id)
	pending_installs[mod_id] = version
	refresh()

func show_message(value: String, failed: bool = false) -> void:
	_notice.text = value
	_notice.add_theme_color_override("font_color", Relay.ERROR if failed else Relay.GREEN)
	_notice.visible = !value.is_empty()

func missing_install_list() -> Array:
	var out := []
	for row in current_report.get("rows", []):
		var id := str(row.get("id", ""))
		if row.get("kind", "") == "missing" and id.begins_with("user_"):
			out.append({"id": id, "version": str(row.get("version", ""))})
	out.sort_custom(func(a, b): return str(a.id) < str(b.id))
	return out

func _request_install_all() -> void:
	if _install_active or !current_report.get("complete", false): return
	var mods := missing_install_list()
	_request_download(mods)

func _request_download(mods: Array) -> void:
	if _install_active or !current_report.get("complete", false): return
	if mods.is_empty(): return
	var eligible := missing_install_list()
	var chosen := []
	for mod in mods:
		if mod in eligible and !chosen.has(mod): chosen.append(mod.duplicate(true))
	if chosen.is_empty(): return
	chosen.sort_custom(func(a, b): return str(a.id) < str(b.id))
	set_install_progress({"active": true, "phase": "preparing", "completed": 0, "total": chosen.size()})
	install_all_requested.emit(chosen)

func set_sharing_state(is_host: bool, count: int, available: bool = true) -> void:
	_sharing_host = is_host
	_sharing_available = available
	_sharing_count = maxi(0, count)
	_sharing.visible = is_host
	_sharing_note.text = "Share original mod ZIPs only when you have permission. Players review downloads before installation. Sharing does not verify that scripts are trustworthy."
	if _sharing_count > 0: _sharing_note.text += "\nSharing %d archive(s) in this lobby." % _sharing_count
	_stop_sharing.visible = _sharing_count > 0
	_update_install_controls()

func _request_share() -> void:
	if _sharing_host and _sharing_available and !_install_active: share_requested.emit()

func _request_stop_sharing() -> void:
	if _sharing_host and _sharing_count > 0: stop_sharing_requested.emit()

func _request_install_cancel() -> void:
	if !_install_active or _cancel_requested: return
	_cancel_requested = true
	_progress_cancel.disabled = true
	install_cancel_requested.emit()

func _request_review_downloads() -> void:
	if !_install_active or !_review_ready or _review_requested: return
	_review_requested = true
	_progress_review.disabled = true
	review_downloads_requested.emit()

func set_install_progress(value: Dictionary) -> void:
	var active := bool(value.get("active", false))
	if active and !_install_active:
		_cancel_requested = false
	_install_active = active
	var total := maxi(0, int(value.get("total", 0)))
	var completed := clampi(int(value.get("completed", 0)), 0, total)
	var bytes := maxi(0, int(value.get("bytes", 0)))
	var received := clampi(int(value.get("received", 0)), 0, bytes)
	var phase := str(value.get("phase", "preparing"))
	var labels := {"preparing": "Preparing", "downloading": "Downloading", "checking": "Checking archives",
		"ready": "Ready for review", "review": "Waiting for review", "reviewing": "Reviewing downloads",
		"installing": "Installing", "complete": "Complete",
		"cancelled": "Cancelled", "error": "Stopped"}
	var title := str(labels.get(phase, "Preparing"))
	var id := str(value.get("mod_id", ""))
	if !id.is_empty(): title += " " + id
	var detail := "%d / %d mods" % [completed, total]
	var fraction := 0.0
	if bytes > 0:
		detail += " · %s / %s" % [String.humanize_size(received), String.humanize_size(bytes)]
		if phase == "downloading": fraction = float(received) / float(bytes)
	_progress_bar.value = clampf(100.0 * (float(completed) + fraction) / float(total), 0, 100) if total > 0 else 0
	_progress_label.text = title + "\n" + detail
	var message := str(value.get("message", ""))
	if !message.is_empty(): _progress_label.text += "\n" + message
	_progress_label.add_theme_color_override("font_color", Relay.ERROR if value.get("error", false) else Color.WHITE)
	_progress_cancel.visible = active
	_progress_cancel.disabled = _cancel_requested
	_review_ready = active and phase == "ready"
	if !_review_ready: _review_requested = false
	_progress_review.visible = _review_ready
	_progress_review.disabled = _review_requested
	_install_progress.show()
	_update_install_controls()

func _request_install(id: String, version: String) -> void:
	if !_install_active: install_requested.emit(id, version)

func _update_install_controls() -> void:
	_selector.disabled = _install_active or _peer_ids.is_empty()
	if is_instance_valid(_install_all):
		_install_all.disabled = _install_active or !current_report.get("complete", false)
	for button in _install_buttons:
		if is_instance_valid(button):
			button.disabled = _install_active or (button.get_meta("requires_complete", false) and !current_report.get("complete", false))
	if is_instance_valid(_share_button): _share_button.disabled = _install_active or !_sharing_available

func report_for_peer(peer: Dictionary) -> Dictionary:
	if !is_instance_valid(_loader): return {}
	var network := net()
	var requirements: Dictionary = network.get_compatibility_report(int(peer.get("id", 0))) if network != null else {}
	return Status.evaluate(peer, _local_inventory(), requirements)

func _process(delta: float) -> void:
	_elapsed += delta
	if _elapsed < 1.0: return
	_elapsed = 0.0
	refresh()

func select_peer(peer_id: int) -> void:
	if _install_active: return
	selected_peer = peer_id
	_display_key = ""
	refresh()

func _select_index(index: int) -> void:
	if index < 0 or index >= _peer_ids.size(): return
	select_peer(int(_peer_ids[index]))

func refresh() -> void:
	if !is_instance_valid(_loader): return
	var network := net()
	var peers: Array = network.get_peer_list() if network != null else []
	var host_id: int = network._host_id() if network != null else 0
	var ids := []
	var labels := []
	for peer in peers:
		var id: int = int(peer.get("id", 0))
		ids.append(id)
		labels.append(peer_name(id) + (" (host)" if id == host_id else ""))
	if host_id != _last_host or !ids.has(selected_peer):
		selected_peer = host_id if ids.has(host_id) else (int(ids[0]) if !ids.is_empty() else 0)
		_last_host = host_id
	if ids != _peer_ids or labels != _peer_labels:
		_peer_ids = ids
		_peer_labels = labels
		_selector.clear()
		for label in labels: _selector.add_item(label)
	_selector.disabled = _install_active or ids.is_empty()
	if ids.has(selected_peer): _selector.select(ids.find(selected_peer))
	else: _selector.text = "No multiplayer peers"
	var peer := {}
	for candidate in peers:
		if int(candidate.get("id", 0)) == selected_peer:
			peer = candidate
			break
	current_report = report_for_peer(peer) if !peer.is_empty() else {}
	var display_key := str(selected_peer) + JSON.stringify(current_report)
	if display_key == _display_key: return
	_display_key = display_key
	_render()

func _paragraph(parent: Node, value: String, color := Relay.DIM) -> Label:
	var label := Relay.label(value, 16, color)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(label)
	return label

func _render() -> void:
	_install_all = null
	_install_buttons.clear()
	for child in _details.get_children():
		_details.remove_child(child)
		child.queue_free()
	if current_report.is_empty():
		_summary.text = "Join an online lobby to compare mods."
		_summary.add_theme_color_override("font_color", Relay.DIM)
		_paragraph(_details, "Vanilla players and older Relay versions may have no comparable inventory.")
		status_changed.emit("", false)
		return
	var warning: bool = bool(current_report.get("actionable", false))
	_summary.text = str(current_report.get("summary", "Waiting for peer inventory."))
	_summary.add_theme_color_override("font_color", Relay.ERROR if warning else Color.WHITE)
	var network := net()
	if network != null:
		for peer in network.get_peer_list():
			if int(peer.get("id", 0)) != selected_peer: continue
			var descriptor: Dictionary = peer.get("compatibility_metadata", {})
			if !descriptor.get("legacy", true):
				_paragraph(_details, "Relay API %d locally, %d on this player." % [_loader.get_api_version(), int(descriptor.get("api", 0))])
			break
	var requirements: Array = current_report.get("requirements", [])
	if !requirements.is_empty():
		_details.add_child(Relay.heading("Declared requirements"))
		_paragraph(_details, "Your local mods report these unmet requirements on the selected player.")
		for requirement in requirements:
			_paragraph(_details, str(requirement.get("owner", "Mod")), Relay.ERROR)
			for reason in requirement.get("reasons", []): _paragraph(_details, str(reason))
	var rows: Array = current_report.get("rows", [])
	var missing := rows.filter(func(row): return row.kind in ["missing", "disabled", "restart"])
	_details.add_child(Relay.heading("Missing Mods"))
	if missing.is_empty():
		_paragraph(_details, "No missing active mods detected." if current_report.get("complete", false) else "Waiting for a complete inventory before confirming missing mods.")
	else:
		_paragraph(_details, "These mods are active on the selected player. Review whether your session needs them. Download ZIPs shared by the lobby host, or select an original archive from your computer.")
		var installable := missing_install_list()
		if !installable.is_empty():
			_install_all = Relay.button("Install All (%d)" % installable.size(), _request_install_all)
			_install_all.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
			_details.add_child(_install_all)
		for row in missing: _mod_row(row)
	var differences := rows.filter(func(row): return row.kind in ["version", "content", "unknown"])
	if !differences.is_empty():
		_details.add_child(Relay.heading("Other differences"))
		for row in differences: _mod_row(row)
	var extras: Array = current_report.get("local_extras", [])
	if !extras.is_empty():
		_details.add_child(Relay.heading("Only active locally"))
		_paragraph(_details, "The selected player does not advertise these mods. This can be normal for client-only mods.")
		for id in extras: _paragraph(_details, str(id))
	_details.add_child(HSeparator.new())
	_paragraph(_details, "Checks compare declared versions and registered items, characters and emotes. Script source and runtime settings are unverified. Downloaded ZIPs require your review before installation. Only install scripts you trust.")
	status_changed.emit(_summary.text, warning)
	_update_install_controls()

func _mod_row(row: Dictionary) -> void:
	var group := VBoxContainer.new()
	group.add_theme_constant_override("separation", 4)
	_details.add_child(group)
	var id: String = str(row.id)
	var version: String = str(row.get("version", ""))
	_paragraph(group, id, Color.WHITE)
	var note := ""
	match str(row.kind):
		"missing": note = "Missing locally."
		"disabled": note = "Installed and currently disabled. Review its controls to enable it."
		"restart": note = "A launch change is pending. Restart the game when your session is finished."
		"version": note = "Different version. Local %s, player %s." % [str(row.get("local_version", "Unknown")), version]
		"content": note = "Registered content differs."
		"unknown": note = "Version or registered content could not be compared."
	if row.kind != "version":
		note += " Player version %s." % (version if !version.is_empty() and version != "0.0.0" else "unknown")
	_paragraph(group, note)
	if row.kind == "missing" and id.begins_with("user_"):
		var actions := HBoxContainer.new()
		actions.add_theme_constant_override("separation", 8)
		group.add_child(actions)
		var download := Relay.button("Download", _request_download.bind([{"id": id, "version": version}]))
		download.set_meta("requires_complete", true)
		download.disabled = _install_active or !current_report.get("complete", false)
		_install_buttons.append(download)
		actions.add_child(download)
		var button := Relay.button("Install ZIP", _request_install.bind(id, version))
		button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		button.disabled = _install_active
		_install_buttons.append(button)
		actions.add_child(button)
	elif row.kind in ["disabled", "restart", "version", "content"]:
		var button := Relay.button("Review installed mod", func(): mod_requested.emit(id))
		button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		group.add_child(button)
