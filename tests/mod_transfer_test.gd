extends RefCounted

const Transfer = preload("res://mods/core/mod_transfer.gd")

class FakeNet extends Node:
	var state := {"active": true, "lobby": 50, "host": 1, "self": 1}
	var handler := Callable()
	var target: Node
	var supported := true
	var inbox: Array = []
	var sent: Array = []
	func mod_file_context() -> Dictionary: return state
	func bind_mod_file_handler(value: Callable) -> bool:
		handler = value
		return true
	func peer_supports_mod_files(peer: int) -> bool: return supported and peer in [1, 2, 3]
	func send_mod_files(peer: int, payload: Dictionary) -> bool:
		if !peer_supports_mod_files(peer) or target == null: return false
		sent.append(payload.duplicate(true))
		target.inbox.append({"peer": state.self, "payload": payload.duplicate(true)})
		return true
	func pump() -> void:
		var pending := inbox.duplicate()
		inbox.clear()
		for message in pending:
			if handler.is_valid(): handler.call(message.payload, message.peer)

static func _pair() -> Dictionary:
	var a := FakeNet.new()
	var b := FakeNet.new()
	b.state = {"active": true, "lobby": 50, "host": 1, "self": 2}
	a.target = b
	b.target = a
	var host := Transfer.new()
	var client := Transfer.new()
	host.initialize(a)
	client.initialize(b)
	var result := {"a": a, "b": b, "host": host, "client": client, "ready": [], "errors": [], "progress": []}
	client.download_ready.connect(func(entries): result.ready.append(entries))
	client.failed.connect(func(error): result.errors.append(error))
	client.progress.connect(func(state): result.progress.append(state))
	return result

static func _tick(pair: Dictionary, turns := 1) -> void:
	for _turn in turns:
		for peer in pair.host._sending:
			pair.host._chunk_after[peer] = 0
		pair.client._next_pull = 0
		pair.host._process(0.0)
		pair.client._process(0.0)
		pair.a.pump()
		pair.b.pump()

static func _dispose(pair: Dictionary) -> void:
	pair.client.cancel()
	pair.host.cancel()
	pair.host.clear_shares()
	pair.client.free()
	pair.host.free()
	pair.a.free()
	pair.b.free()

static func _entry(path: String, id := "user_transfer_fixture") -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	var size := file.get_length()
	file.close()
	return {"id": id, "version": "1.0.0", "path": path, "digest": FileAccess.get_sha256(path), "size": size}

static func _request(pair: Dictionary) -> bool:
	return pair.client.request_downloads(1, [{"id": "user_transfer_fixture", "version": "1.0.0"}])

static func run() -> Array:
	var checks := []
	var check := func(label, ok): checks.append({"name": "mod archive transfer: " + label, "passed": ok})
	var root := "user://transfer_test_" + Crypto.new().generate_random_bytes(8).hex_encode()
	DirAccess.make_dir_absolute(root)
	var path := root.path_join("transfer_fixture.zip")
	var writer := ZIPPacker.new()
	writer.open(path)
	writer.start_file("mod.gd")
	writer.write_file('extends Node\nvar mod_version = "1.0.0"\n'.to_utf8_buffer())
	writer.close_file()
	writer.start_file("payload.bin")
	writer.write_file(Crypto.new().generate_random_bytes(25000))
	writer.close_file()
	writer.close()
	var entry := _entry(path)
	var pair := _pair()
	check.call("client cannot enable sharing", !pair.client.set_shares([entry]).ok)
	check.call("explicit host archive accepted", pair.host.set_shares([entry]).ok)
	check.call("public inventory omits source paths", !pair.host.get_shares()[0].has("path"))
	check.call("digest changed before sharing refused", !pair.host.set_shares([dict(entry, {"digest": "0".repeat(64)})]).ok)
	check.call("request begins", _request(pair))
	check.call("overlapping request refused", !_request(pair))
	_tick(pair, 20)
	check.call("multiple chunks transfer to quarantine", pair.ready.size() == 1 and pair.ready[0].size() == 1 and pair.errors.is_empty())
	if pair.ready.size() == 1:
		var downloaded: Dictionary = pair.ready[0][0]
		check.call("download matches original digest and expected identity", FileAccess.get_sha256(downloaded.path) == entry.digest and downloaded.path.get_file() == "transfer_fixture.zip" and downloaded.expected_version == "1.0.0")
		var folder: String = pair.client._download_root
		check.call("quarantine stays outside active mods", folder.begins_with("user://relay_download_"))
		pair.client.release_downloads()
		check.call("review cleanup removes quarantine", !DirAccess.dir_exists_absolute(folder))
	var monotonic := true
	var last := 0
	for update in pair.progress:
		if update.phase == "downloading":
			monotonic = monotonic and int(update.batch_received) >= last and int(update.received) <= int(update.bytes)
			last = int(update.batch_received)
	check.call("actual byte progress remains monotonic", monotonic and last == entry["size"])
	check.call("immediate retry begins with a fresh token", _request(pair))
	pair.a.pump()
	pair.b.pump()
	check.call("rapid retry receives an immediate busy error", pair.errors.size() == 1 and pair.client._receiving.is_empty() and str(pair.errors[0]).contains("Wait a moment"))
	var token_a := "a".repeat(24)
	var token_b := "b".repeat(24)
	var requested := [{"id": entry.id, "version": entry.version}]
	pair.host._request_after[2] = 0
	pair.host._receive({"op": "request", "token": token_a, "mods": requested}, 2)
	var offers: int = pair.a.sent.filter(func(packet): return packet.op == "manifest").size()
	for attempt in 10:
		pair.host._receive({"op": "request", "token": token_b, "mods": requested}, 2)
	check.call("request floods cannot amplify archive manifests", pair.a.sent.filter(func(packet): return packet.op == "manifest").size() == offers and pair.host._sending[2].token == token_a)
	pair.host._chunk_after[2] = Time.get_ticks_msec() + 10000
	var chunks: int = pair.a.sent.filter(func(packet): return packet.op == "chunk").size()
	pair.host._receive({"op": "cancel", "token": token_a}, 2)
	pair.host._request_after[2] = 0
	pair.host._receive({"op": "request", "token": token_b, "mods": requested}, 2)
	pair.host._receive({"op": "pull", "token": token_b, "index": 0, "offset": 0}, 2)
	check.call("new tokens cannot reset per-peer chunk pacing", pair.a.sent.filter(func(packet): return packet.op == "chunk").size() == chunks and pair.host._sending[2].offset == 0)
	pair.a.state.lobby = 51
	pair.host._process(0.0)
	check.call("session change clears shares and bounded pacing state", pair.host._shares.is_empty() and pair.host._request_after.is_empty() and pair.host._chunk_after.is_empty())
	_dispose(pair)
	pair = _pair()
	_request(pair)
	_tick(pair, 2)
	check.call("host without explicit shares refuses download", pair.errors.size() == 1 and pair.ready.is_empty())
	_dispose(pair)
	pair = _pair()
	pair.b.supported = false
	check.call("legacy host capability refused", !_request(pair) and pair.errors.size() == 1)
	pair.b.supported = true
	check.call("non-host download source refused", !pair.client.request_downloads(3, [{"id": entry.id, "version": entry.version}]))
	check.call("unsafe requested identity refused", !pair.client.request_downloads(1, [{"id": "user_../bad", "version": entry.version}]))
	check.call("duplicate requested identity refused", !pair.client.request_downloads(1, [{"id": entry.id}, {"id": entry.id}]))
	_dispose(pair)
	pair = _pair()
	pair.host.set_shares([entry])
	_request(pair)
	var token: String = pair.client._receiving.token
	var manifest := {"op": "manifest", "token": token, "files": [{"id": entry.id, "version": entry.version, "size": entry["size"], "digest": entry.digest}]}
	pair.client._receive(manifest, 3)
	check.call("wrong peer cannot supply manifest", pair.client._receiving.files.is_empty())
	var wrong_token := manifest.duplicate(true)
	wrong_token.token = "f".repeat(24)
	pair.client._receive(wrong_token, 1)
	check.call("wrong token cannot supply manifest", pair.client._receiving.files.is_empty())
	var malformed := manifest.duplicate(true)
	malformed.files[0]["size"] = Transfer.MAX_FILE + 1
	pair.client._receive(malformed, 1)
	check.call("oversized archive metadata fails closed", pair.errors.size() == 1 and pair.client._download_root.is_empty())
	_dispose(pair)
	pair = _pair()
	pair.host.set_shares([entry])
	_request(pair)
	_tick(pair, 3)
	var quarantine: String = pair.client._download_root
	pair.client.cancel()
	_tick(pair, 3)
	check.call("cancellation removes partial downloads and sender", !quarantine.is_empty() and !DirAccess.dir_exists_absolute(quarantine) and pair.ready.is_empty() and pair.host._sending.is_empty())
	_dispose(pair)
	pair = _pair()
	pair.host.set_shares([entry])
	_request(pair)
	_tick(pair, 2)
	quarantine = pair.client._download_root
	pair.b.state.host = 3
	pair.client._process(0.0)
	check.call("host migration cancels and cleans quarantine", pair.errors.size() == 1 and pair.client._receiving.is_empty() and !DirAccess.dir_exists_absolute(quarantine))
	_dispose(pair)
	pair = _pair()
	_request(pair)
	pair.client._receiving.last = Time.get_ticks_msec() - Transfer.TIMEOUT_MS - 1
	pair.client._process(0.0)
	check.call("stalled transfer times out", pair.errors.size() == 1 and pair.client._receiving.is_empty())
	_dispose(pair)
	pair = _pair()
	pair.host.set_shares([entry])
	_request(pair)
	_tick(pair, 2)
	pair.client._receiving.files[0].digest = "0".repeat(64)
	_tick(pair, 20)
	check.call("digest mismatch prevents review and cleans files", pair.ready.is_empty() and pair.errors.size() == 1 and pair.client._download_root.is_empty())
	_dispose(pair)
	DirAccess.remove_absolute(path)
	DirAccess.remove_absolute(root)
	return checks

static func dict(original: Dictionary, changes: Dictionary) -> Dictionary:
	var result := original.duplicate(true)
	result.merge(changes, true)
	return result
