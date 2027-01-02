extends RefCounted
## Actual ModNet envelopes and capability negotiation, inside disposable gameplay tests.

const Transport = preload("res://mods/core/mod_transfer.gd")
const Net = preload("res://mods/mod_net.gd")

static func _tick(nodes: Dictionary, host: Node, client: Node, turns := 1) -> void:
	for _turn in turns:
		for peer in host._sending:
			host._chunk_after[peer] = 0
		client._next_pull = 0
		for network in nodes.values(): network._process(0.1)
		host._process(0.0)
		client._process(0.0)

static func run(loader: Node, report: Array) -> void:
	var check := func(label, ok, details := ""): report.append([label, ok, details])
	var nodes := {}
	for id in [8001, 8002, 8003]:
		var network := Net.new()
		network.name = "ArchiveNet" + str(id)
		loader.add_child(network)
		network.set_process(false)
		network.begin_test(id, id == 8001, [8001, 8002, 8003], 8001)
		nodes[id] = network
	for id in nodes:
		var route := func(target: int, bytes: PackedByteArray, sender: int):
			if nodes.has(target): nodes[target].test_net_inbox.append({"identity": sender, "payload": bytes})
		nodes[id].test_net_route = route.bind(id)
	var host := Transport.new()
	var client := Transport.new()
	loader.add_child(host)
	loader.add_child(client)
	host.set_process(false)
	client.set_process(false)
	check.call("archive transport binds actual ModNet endpoints", host.initialize(nodes[8001]) and client.initialize(nodes[8002]))
	_tick(nodes, host, client, 24)
	check.call("archive capability negotiates through real ModNet hello", nodes[8001].peer_supports_mod_files(8002) and nodes[8002].peer_supports_mod_files(8001))
	check.call("peer without transfer handler stays unsupported", nodes[8001].get_synced_peers().has(8003) and !nodes[8001].peer_supports_mod_files(8003))
	check.call("targeted archive packets refuse unsupported peers", !nodes[8001].send_mod_files(8003, {"op": "probe"}))
	var source := "user://mod_transfer_gameplay_" + Crypto.new().generate_random_bytes(8).hex_encode() + ".zip"
	var zip := ZIPPacker.new()
	zip.open(source)
	zip.start_file("mod.gd")
	zip.write_file('extends Node\nvar mod_version = "1.0.0"\n'.to_utf8_buffer())
	zip.close_file()
	zip.start_file("data.bin")
	zip.write_file(Crypto.new().generate_random_bytes(25000))
	zip.close_file()
	zip.close()
	var file := FileAccess.open(source, FileAccess.READ)
	var archive_size := file.get_length()
	file.close()
	var entry := {"id": "user_transfer_gameplay_fixture", "version": "1.0.0", "size": archive_size,
		"digest": FileAccess.get_sha256(source), "path": source}
	check.call("host shares explicitly chosen archive in actual transport", host.set_shares([entry]).ok)
	var ready := []
	var errors := []
	client.download_ready.connect(func(entries): ready.append(entries))
	client.failed.connect(func(message): errors.append(message))
	check.call("actual ModNet starts requested archive download", client.request_downloads(8001, [{"id": entry.id, "version": entry.version}]))
	_tick(nodes, host, client, 32)
	check.call("actual targeted packets transfer all archive chunks", ready.size() == 1 and errors.is_empty(), str(errors))
	if ready.size() == 1:
		var received: Dictionary = ready[0][0]
		check.call("actual ModNet transfer preserves original bytes and canonical filename", FileAccess.get_sha256(received.path) == entry.digest and str(received.path).get_file() == "transfer_gameplay_fixture.zip")
		client.release_downloads()
	# A relayed core packet must neither reach the archive handler nor be forwarded.
	for network in nodes.values(): network.test_net_inbox.clear()
	nodes[8001]._handle_pkt(8002, {"t": "pkt", "mid": 900001, "origin": 8002, "chan": "relay_files", "relay": true,
		"payload": {"op": "request", "token": "a".repeat(24), "mods": [{"id": entry.id, "version": entry.version}]}})
	check.call("archive channel refuses generic host relay", host._sending.is_empty() and nodes[8002].test_net_inbox.is_empty() and nodes[8003].test_net_inbox.is_empty())
	host._request_after.clear()
	client.request_downloads(8001, [{"id": entry.id, "version": entry.version}])
	_tick(nodes, host, client, 4)
	var temporary: String = client._download_root
	client.cancel()
	_tick(nodes, host, client, 4)
	check.call("actual cancellation reaches host and removes partial bytes", !temporary.is_empty() and !DirAccess.dir_exists_absolute(temporary) and host._sending.is_empty())
	host._request_after.clear()
	client.request_downloads(8001, [{"id": entry.id, "version": entry.version}])
	_tick(nodes, host, client, 2)
	nodes[8002].test_net_verified.erase(8001)
	client._process(0.0)
	check.call("actual verified member loss cancels download", errors.size() == 1 and client._receiving.is_empty() and client._download_root.is_empty())
	client.cancel()
	host.clear_shares()
	client.free()
	host.free()
	for network in nodes.values(): network.free()
	DirAccess.remove_absolute(source)
