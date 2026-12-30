extends RefCounted

# The caller supplies the existing self-test fixtures. Keep all traffic on a
# private loopback node so this test cannot affect the active ModNet transport.
static func late_join(owner: String, report: Array) -> void:
	var net := preload("res://mods/mod_net.gd").new()
	if !net.begin_test(101, true, [101, 102], 101):
		report.append(["late join loopback available", false, "test transport unavailable"])
		net.free()
		return
	var delivered := []
	net.test_net_route = func(_pid, bytes):
		var msg = bytes_to_var(bytes)
		if msg.t == "snap" and msg.data.get("teststate") == 7: delivered.append("snapshot")
		if msg.t == "pkt" and msg.payload.get("id") == "probe": delivered.append("item")
	net.add_snapshot_provider("teststate", func(): return 7, owner)
	var item := Node3D.new()
	net._synced_objects["probe"] = {"item_key":owner + ":probe", "owner":101, "owner_mod":owner, "node":item}
	var contract := net.register_compatibility_requirements(owner, {"mods": {owner: "^1.2"}})
	var peer := net._ensure_peer(102)
	net._apply_hello(102, peer, {"mods":[], "caps":["core.sync.v1"]}, "hi")
	var hello := {"mods":[owner], "caps":["core.sync.v1"], "compatibility":{"api":8, "versions":{owner:"2.0.0"}}}
	net._apply_hello(102, peer, hello, "hi")
	report.append(["late join waits for compatible metadata", contract.ok and peer.synced and delivered.is_empty(), str(delivered)])
	hello.compatibility.versions[owner] = "1.3.0"
	net._apply_hello(102, peer, hello, "hi")
	net._apply_hello(102, peer, hello, "ack")
	report.append(["late join delivers one item and one snapshot", delivered.count("item") == 1 and delivered.count("snapshot") == 1, str(delivered)])
	net._synced_objects.clear()
	item.free()
	net.end_test()
	net.free()

static func reload_dependency(loader, report: Array) -> void:
	var parent := "user_selftest_dep"
	var child := "user_selftest_dep_child"
	var body := "func _init():" + char(10) + char(9) + "mod_version = '%s'" + char(10)
	for manual in [false, true]:
		loader._make_probe_mod("selftest_dep", body % "2.0.0")
		var suspended: bool = loader.reload_mod(parent) and !loader.is_mod_enabled(child) and loader.get_mod_reason(child).contains("2.0.0") and loader._config.get_value("enabled", child, false)
		if manual: loader.set_mod_enabled(child, false)
		loader._make_probe_mod("selftest_dep", body % "1.0.0")
		var restored: bool = loader.reload_mod(parent) and loader.is_mod_enabled(child) != manual and loader.get_mod_reason(child).is_empty()
		report.append(["dependency reload preserves explicit disable" if manual else "dependency reload restores suspended child", suspended and restored, loader.get_mod_reason(child)])
	loader.set_mod_enabled(child, true)
