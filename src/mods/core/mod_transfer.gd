extends Node
## Explicitly shared original ZIPs. Remote data stays quarantined until local review.

signal progress(state: Dictionary)
signal download_ready(entries: Array)
signal failed(message: String)

const IDs = preload("res://mods/core/dependencies.gd")
const MAX_FILE := 128 * 1024 * 1024
const MAX_BATCH := 256 * 1024 * 1024
const CHUNK := 8192
const TIMEOUT_MS := 60000
const PULL_INTERVAL_MS := 70
const REQUEST_INTERVAL_MS := 1000
const MAX_SENDERS := 4
const MAX_PEERS := 32

var _net: Node
var _bound := false
var _context: Callable
var _context_key := ""
var _shares := {}
var _sending := {}
var _request_after := {}
var _chunk_after := {}
var _receiving := {}
var _download_root := ""
var _download_names: Array[String] = []
var _next_pull := 0
var _completed: Array = []

func initialize(network: Node, context: Callable = Callable()) -> bool:
	if is_instance_valid(_net): return false
	_net = network
	_context = context
	process_mode = Node.PROCESS_MODE_ALWAYS
	_context_key = _key(_session())
	_bound = _net != null and _net.bind_mod_file_handler(_receive)
	return _bound

func _session() -> Dictionary:
	if _context.is_valid(): return _context.call()
	if !is_instance_valid(_net): return {"active": false, "lobby": 0, "host": 0, "self": 0}
	return _net.mod_file_context()

func _key(state: Dictionary) -> String:
	return "%s/%d/%d/%d" % [str(state.get("active", false)), int(state.get("lobby", 0)), int(state.get("host", 0)), int(state.get("self", 0))]

func _sync_context() -> bool:
	var state := _session()
	var key := _key(state)
	if key != _context_key:
		_context_key = key
		var interrupted := !_receiving.is_empty() or !_completed.is_empty()
		cancel()
		clear_shares()
		_request_after.clear()
		_chunk_after.clear()
		if interrupted: failed.emit("The lobby or host changed. The download was cancelled.")
	return bool(state.get("active", false))

static func _id(value) -> bool:
	return value is String and value.begins_with("user_") and IDs.valid_id(value)

static func _version(value) -> bool:
	return value is String and value.length() <= 96 and value.strip_escapes() == value

static func _hex(value, length: int) -> bool:
	if !(value is String) or value.length() != length: return false
	for character in value:
		if !(character >= "0" and character <= "9") and !(character >= "a" and character <= "f"): return false
	return true

func set_shares(entries: Array) -> Dictionary:
	var session := _session()
	if !_sync_context() or int(session.get("host", 0)) <= 0 or int(session.get("host", 0)) != int(session.get("self", 0)):
		return {"ok": false, "error": "Only the current lobby host can share archives."}
	if entries.size() > 64: return {"ok": false, "error": "Share up to 64 original mod archives."}
	var chosen := {}
	var total := 0
	for entry in entries:
		if !(entry is Dictionary) or !_id(entry.get("id")) or !_version(entry.get("version", "")) or chosen.has(entry.id):
			return {"ok": false, "error": "Invalid or duplicate shared mod."}
		var path = entry.get("path", "")
		var digest = entry.get("digest", "")
		var size = entry.get("size", 0)
		if !(path is String) or !_hex(digest, 64) or !(size is int) or size < 22 or size > MAX_FILE:
			return {"ok": false, "error": "Invalid shared archive size or digest."}
		var file := FileAccess.open(path, FileAccess.READ)
		if file == null or file.get_length() != size or FileAccess.get_sha256(path) != digest:
			return {"ok": false, "error": "A shared archive changed. Select the original ZIP again."}
		file.close()
		total += size
		if total > MAX_BATCH: return {"ok": false, "error": "Share up to 256 MiB of original archives."}
		chosen[entry.id] = {"id": entry.id, "version": str(entry.get("version", "")), "path": path, "digest": digest, "size": size}
	clear_shares()
	_shares = chosen
	return {"ok": true, "error": "", "count": chosen.size()}

func get_shares() -> Array:
	var out := []
	var ids := _shares.keys()
	ids.sort()
	for id in ids:
		var row: Dictionary = _shares[id].duplicate()
		row.erase("path")
		out.append(row)
	return out

func clear_shares() -> void:
	for peer in _sending.keys():
		_send(int(peer), {"op": "error", "token": _sending[peer].token, "message": "The host stopped sharing mod archives."})
	_sending.clear()
	_shares.clear()

func _peer_ready(peer: int) -> bool:
	return _bound and is_instance_valid(_net) and _net.peer_supports_mod_files(peer)

func _send(peer: int, payload: Dictionary) -> bool:
	return _peer_ready(peer) and _net.send_mod_files(peer, payload)

func request_downloads(host: int, mods: Array) -> bool:
	if !_sync_context() or !_receiving.is_empty(): return false
	var state := _session()
	if host <= 0 or host != int(state.get("host", 0)) or host == int(state.get("self", 0)) or !_peer_ready(host):
		failed.emit("The host needs a Relay version that supports mod downloads.")
		return false
	var requested := _requested(mods)
	if requested.is_empty():
		failed.emit("Choose between 1 and 64 missing user mods.")
		return false
	release_downloads()
	var token := Crypto.new().generate_random_bytes(12).hex_encode()
	_receiving = {"peer": host, "token": token, "requested": requested, "files": [], "index": 0,
		"offset": 0, "received": 0, "bytes": 0, "last": Time.get_ticks_msec(), "stream": null}
	_emit_progress("preparing", "Waiting for the host's shared archives.")
	if !_send(host, {"op": "request", "token": token, "mods": requested}):
		_fail("Could not request the host's shared archives.")
		return false
	return true

static func _requested(mods: Array) -> Array:
	if mods.is_empty() or mods.size() > 64: return []
	var out := []
	var ids := {}
	for row in mods:
		if !(row is Dictionary) or !_id(row.get("id")) or !_version(row.get("version", "")) or ids.has(row.id): return []
		ids[row.id] = true
		out.append({"id": row.id, "version": str(row.get("version", ""))})
	out.sort_custom(func(a, b): return a.id < b.id)
	return out

func _receive(payload: Dictionary, peer: int) -> void:
	if !_sync_context() or !_peer_ready(peer) or payload.size() > 8: return
	var op = payload.get("op", "")
	var token = payload.get("token", "")
	if !(op is String) or !_hex(token, 24): return
	if op == "request":
		_offer(payload, peer)
		return
	if op == "pull":
		_chunk(payload, peer)
		return
	if op == "cancel" or op == "done":
		if _sending.has(peer) and _sending[peer].token == token: _sending.erase(peer)
		return
	if _receiving.is_empty() or peer != _receiving.peer or token != _receiving.token: return
	if peer != int(_session().get("host", 0)): return
	if op == "manifest": _manifest(payload)
	elif op == "chunk": _accept_chunk(payload)
	elif op == "error":
		if payload.get("reason", "") == "retry":
			_fail("The host is busy. Wait a moment and try the download again.")
		else:
			_fail("The host could not provide all requested mods. Ask them to share the matching original ZIPs.")

func _offer(payload: Dictionary, peer: int) -> void:
	var state := _session()
	if int(state.get("host", 0)) != int(state.get("self", 0)): return
	if _sending.size() >= MAX_SENDERS and !_sending.has(peer):
		_send(peer, {"op": "error", "token": payload.token, "reason": "retry"})
		return
	var mods = payload.get("mods", [])
	if !(mods is Array): return
	var requested := _requested(mods)
	if requested.is_empty(): return
	var now := Time.get_ticks_msec()
	if now < int(_request_after.get(peer, 0)):
		# Return a bounded error so an immediate Cancel / retry cannot hang waiting.
		_send(peer, {"op": "error", "token": payload.token, "reason": "retry"})
		return
	if !_request_after.has(peer) and _request_after.size() >= MAX_PEERS: return
	_request_after[peer] = now + REQUEST_INTERVAL_MS
	var files := []
	var total := 0
	for row in requested:
		var share: Dictionary = _shares.get(row.id, {})
		if share.is_empty() or (row.version not in ["", "0.0.0"] and share.version not in ["", "0.0.0"] and row.version != share.version):
			_send(peer, {"op": "error", "token": payload.token, "message": "Matching original ZIPs are not shared."})
			return
		total += int(share["size"])
		if total > MAX_BATCH: return
		var metadata := share.duplicate()
		metadata.erase("path")
		files.append(metadata)
	_sending[peer] = {"token": payload.token, "files": files, "index": 0, "offset": 0, "last": now}
	_send(peer, {"op": "manifest", "token": payload.token, "files": files})

func _manifest(payload: Dictionary) -> void:
	if !_receiving.files.is_empty(): return
	var files = payload.get("files")
	if !(files is Array) or files.size() != _receiving.requested.size():
		_fail("The host sent an invalid archive list.")
		return
	var total := 0
	for index in files.size():
		var row = files[index]
		var wanted: Dictionary = _receiving.requested[index]
		if (!(row is Dictionary) or row.size() > 5 or row.get("id") != wanted.id or !_id(row.get("id")) or !_version(row.get("version", ""))
			or !_hex(row.get("digest"), 64) or !(row.get("size") is int) or row["size"] < 22 or row["size"] > MAX_FILE):
			_fail("The host sent invalid archive metadata.")
			return
		if wanted.version not in ["", "0.0.0"] and str(row.get("version", "")) not in ["", "0.0.0"] and wanted.version != row.version:
			_fail("The host's archive version differs from the selected missing mod.")
			return
		total += int(row["size"])
		if total > MAX_BATCH:
			_fail("The requested archives exceed 256 MiB.")
			return
	_download_root = "user://relay_download_" + Crypto.new().generate_random_bytes(12).hex_encode()
	if DirAccess.make_dir_absolute(_download_root) != OK:
		_fail("Could not create a temporary download folder.")
		return
	var parent := DirAccess.open("user://")
	if parent == null or parent.is_link(_download_root.get_file()):
		_fail("The temporary download folder is unavailable.")
		return
	_download_names.clear()
	for metadata in files:
		_download_names.append(str(metadata.id).trim_prefix("user_") + ".zip")
	_receiving.files = files.duplicate(true)
	_receiving.bytes = total
	_receiving.last = Time.get_ticks_msec()
	_next_pull = Time.get_ticks_msec()
	_emit_progress("downloading", "Downloading original ZIP archives from the host.")

func _chunk(payload: Dictionary, peer: int) -> void:
	if !_sending.has(peer) or _sending[peer].token != payload.token: return
	var state: Dictionary = _sending[peer]
	var index = payload.get("index")
	var offset = payload.get("offset")
	if !(index is int) or !(offset is int) or index != state.index or offset != state.offset or index >= state.files.size(): return
	var now := Time.get_ticks_msec()
	if now < int(_chunk_after.get(peer, 0)): return
	if !_chunk_after.has(peer) and _chunk_after.size() >= MAX_PEERS: return
	_chunk_after[peer] = now + PULL_INTERVAL_MS
	var metadata: Dictionary = state.files[index]
	var share: Dictionary = _shares.get(metadata.id, {})
	if share.is_empty(): return
	var file := FileAccess.open(share.path, FileAccess.READ)
	if file == null or file.get_length() != metadata["size"]:
		_send(peer, {"op": "error", "token": state.token, "message": "The shared ZIP changed."})
		_sending.erase(peer)
		return
	file.seek(offset)
	var bytes := file.get_buffer(mini(CHUNK, int(metadata["size"]) - offset))
	file.close()
	if bytes.is_empty(): return
	if !_send(peer, {"op": "chunk", "token": state.token, "index": index, "offset": offset, "data": bytes}): return
	state.last = now
	state.offset += bytes.size()
	if state.offset == metadata["size"]:
		state.index += 1
		state.offset = 0

func _accept_chunk(payload: Dictionary) -> void:
	var index = payload.get("index")
	var offset = payload.get("offset")
	var bytes = payload.get("data")
	if !(index is int) or !(offset is int) or !(bytes is PackedByteArray) or _receiving.files.is_empty(): return
	if index != _receiving.index or offset != _receiving.offset or index >= _receiving.files.size(): return
	var metadata: Dictionary = _receiving.files[index]
	if bytes.is_empty() or bytes.size() != mini(CHUNK, int(metadata["size"]) - offset):
		_fail("The host sent an invalid archive chunk.")
		return
	var file: FileAccess = _receiving.stream
	if file == null:
		# Canonical expected stem preserves native ZIP identity without trusting a remote path.
		var parent := DirAccess.open("user://")
		var dir := DirAccess.open(_download_root)
		var name := str(metadata.id).trim_prefix("user_") + ".zip"
		if parent == null or parent.is_link(_download_root.get_file()) or dir == null or dir.is_link(name):
			_fail("The temporary download folder changed. No mods were installed.")
			return
		file = FileAccess.open(_download_root.path_join(name), FileAccess.WRITE)
		if file == null:
			_fail("Could not write the downloaded archive.")
			return
		_receiving.stream = file
	file.store_buffer(bytes)
	if file.get_error() != OK:
		_fail("Could not write the downloaded archive.")
		return
	_receiving.offset += bytes.size()
	_receiving.received += bytes.size()
	_receiving.last = Time.get_ticks_msec()
	_next_pull = Time.get_ticks_msec() + PULL_INTERVAL_MS
	_emit_progress("downloading", "Downloading original ZIP archives from the host.")
	if _receiving.offset != metadata["size"]: return
	file.flush()
	file.close()
	_receiving.stream = null
	var path := _download_root.path_join(str(metadata.id).trim_prefix("user_") + ".zip")
	_emit_progress("checking", "Verifying the downloaded ZIP digest.")
	if FileAccess.get_sha256(path) != metadata.digest:
		_fail("A downloaded archive failed verification. No mods were installed.")
		return
	var complete := metadata.duplicate()
	complete.path = path
	complete.expected_version = _receiving.requested[index].version
	_completed.append(complete)
	_receiving.index += 1
	_receiving.offset = 0
	if _receiving.index < _receiving.files.size(): return
	_send(int(_receiving.peer), {"op": "done", "token": _receiving.token})
	_emit_progress("review", "Downloads verified. Review the archives before installation.", false)
	_receiving.clear()
	download_ready.emit(_completed.duplicate(true))

func _emit_progress(phase: String, message: String, active := true) -> void:
	var requested: Array = _receiving.get("requested", [])
	var files: Array = _receiving.get("files", [])
	var index := int(_receiving.get("index", 0))
	var mod_id := ""
	var size := 0
	if !requested.is_empty(): mod_id = str(requested[mini(index, requested.size() - 1)].get("id", ""))
	if index < files.size(): size = int(files[index]["size"])
	progress.emit({"active": active, "phase": phase, "completed": index + (1 if phase == "checking" else 0),
		"total": requested.size(), "received": _receiving.get("offset", 0), "bytes": size,
		"batch_received": _receiving.get("received", 0), "batch_bytes": _receiving.get("bytes", 0),
		"mod_id": mod_id, "message": message})

func _process(_delta: float) -> void:
	if !_bound or !is_instance_valid(_net): return
	if !_sync_context(): return
	var now := Time.get_ticks_msec()
	for peer in _request_after.keys():
		if !_peer_ready(int(peer)):
			_request_after.erase(peer)
			_chunk_after.erase(peer)
	for peer in _sending.keys():
		if !_peer_ready(int(peer)) or now - int(_sending[peer].last) > TIMEOUT_MS: _sending.erase(peer)
	if _receiving.is_empty(): return
	if !_peer_ready(int(_receiving.peer)):
		_fail("The host disconnected. The download was cancelled.")
		return
	if now - int(_receiving.last) > TIMEOUT_MS:
		_fail("The mod download timed out. No mods were installed.")
		return
	if _receiving.files.is_empty() or _next_pull < 0 or now < _next_pull: return
	_next_pull = -1
	if !_send(int(_receiving.peer), {"op": "pull", "token": _receiving.token, "index": _receiving.index, "offset": _receiving.offset}):
		_fail("Could not continue the mod download.")

func _fail(message: String) -> void:
	cancel()
	progress.emit({"active": false, "phase": "error", "completed": 0, "total": 0, "received": 0, "bytes": 0,
		"mod_id": "", "message": message, "error": true})
	failed.emit(message)

func cancel() -> void:
	if !_receiving.is_empty():
		_send(int(_receiving.peer), {"op": "cancel", "token": _receiving.token})
		var file: FileAccess = _receiving.get("stream")
		if file != null: file.close()
	_receiving.clear()
	_next_pull = 0
	release_downloads()

func release_downloads() -> void:
	_completed.clear()
	if _download_root.is_empty(): return
	var root := _download_root
	_download_root = ""
	var names := _download_names.duplicate()
	_download_names.clear()
	# This directory is generated locally and can contain only our direct ZIP files.
	if !root.begins_with("user://relay_download_") or root.trim_prefix("user://").contains("/"): return
	var parent := DirAccess.open("user://")
	if parent == null: return
	if parent.is_link(root.get_file()):
		DirAccess.remove_absolute(root)
		return
	var dir := DirAccess.open(root)
	if dir == null: return
	# Only locally chosen flat archive names belong to this transfer.
	for name in names: dir.remove(str(name))
	DirAccess.remove_absolute(root)

func _exit_tree() -> void:
	cancel()
	clear_shares()
	if _bound and is_instance_valid(_net): _net.bind_mod_file_handler(Callable())
	_bound = false
