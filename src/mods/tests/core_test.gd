extends RefCounted
const D = preload("res://mods/core/dependencies.gd")
const Net = preload("res://mods/core/network_contract.gd")
const Packages = preload("res://mods/core/packages.gd")
const PeerDiagnostics = preload("res://mods/core/peer_diagnostics.gd")

static func run() -> Array:
	var checks := preload("res://mods/tests/core_data_test.gd").run()
	var check := func(label, ok): checks.append({"name": label, "passed": ok})
	for row in [["1.2.3", "^1.1", true], ["2.0", "^1.0", false], ["0.3", "^0.2", false], ["1.4", "1.2 - 1.5", true], ["1.2.9", "1.2.x", true], ["1.3", "~1.2", false], ["2.5", ">= 2 <3 || 4", true], ["1.1.0-rc.1", ">=1", false], ["1.0.0", "invalid", false]]:
		check.call("range " + str(row), D.version_satisfies(row[0], row[1]) == row[2])
	var records := [{"id":"child", "dependencies":["base@^1"]}, {"id":"base"}, {"id":"aaa"}]
	var plan := D.resolve(records)
	check.call("stable dependency order", plan.ok and plan.order == ["aaa", "base", "child"])
	records[1].version = "2.0"
	check.call("wrong version", D.resolve(records).blocked.has("child"))
	check.call("duplicate id", D.resolve([records[0], records[1], records[1]]).blocked.has("base"))
	check.call("missing API capability", !D.resolve([{"id":"a", "required_capabilities":["future"]}]).ok)
	check.call("cycle and downstream", D.resolve([{"id":"a","dependencies":["b"]},{"id":"b","dependencies":["a"]},{"id":"c","dependencies":["a"]}]).blocked.size() == 3)
	check.call("optional dependency mismatch warns", D.resolve([{"id":"other", "optional_dependencies":{"base":"^1"}}, records[1]]).warnings.other.size() == 1)
	check.call("active conflict", D.resolve([{"id":"other", "conflicts":{"base":"^2"}}, records[1]], 8, ["base", "other"]).blocked.size() == 2)
	check.call("reject malformed contract", !Net.normalize({"mods":{"base":"garbage"}}).ok)
	var req := {"mods":{"base":"^1"}, "capabilities":["sync"], "min_api":8}
	var meta := Net.metadata({"api":8,"versions":{"base":"1.4"}}, ["base"])
	check.call("compatible peer", Net.evaluate(req, ["base"], ["sync"], meta, D.version_satisfies).compatible)
	check.call("missing capability", !Net.evaluate(req, ["base"], [], meta, D.version_satisfies).compatible)
	check.call("legacy peer opt in only", !Net.evaluate(req, ["base"], ["sync"], Net.metadata(null, []), D.version_satisfies).compatible and Net.evaluate({}, [], [], Net.metadata(null, [])).compatible)
	check.call("invalid metadata", !Net.metadata({"versions":{"extra":"1"}}, []).ok)
	var signature := "pack8.0123456789ab.aaaaaaaaaaaaaaaa"
	var peer := {"mods": ["good", "other", "extra", "old"], "synced": true, "caps": [signature]}
	var local := {"good": signature, "other": signature.left(19) + "bbbbbbbbbbbbbbbb", "old": "pack8.bbbbbbbbbbbb.cccccccccccccccc", "absent": "none"}
	var diff := PeerDiagnostics.compare(peer, local)
	check.call("peer diagnostics distinguish matching, different, missing, extra and unknown packs", diff.match == ["good"] and diff.different == ["other"] and diff.missing == ["absent"] and diff.extra == ["extra"] and diff.unknown == ["old"])
	peer.synced = false
	diff = PeerDiagnostics.compare(peer, local)
	check.call("peer diagnostics wait for synchronization", diff.values().all(func(group): return group.is_empty()))
	for path in ["../a", "C:/a", "/file", "foo//bar", "folder/CON.txt", "folder/a.", "a" + char(92) + "b"]:
		check.call("reject " + path, !Packages.safe(path))
	var temp := "user://core_%d.zip" % Time.get_ticks_usec()
	for manifest in ['{"items":[{"id":"a","model":"box.glb"}]}', '{', '{"items":[{"id":"a","model":"no.glb"}]}', '{"items":[{"id":"a","model":"box.glb"},{"id":"a","model":"box.glb"}]}']:
		var zip := ZIPPacker.new()
		zip.open(temp)
		var files := {"mod.gd":"extends Node", "items.json":manifest, "box.glb":"stub"}
		for file in files:
			zip.start_file(file)
			zip.write_file(files[file].to_utf8_buffer())
			zip.close_file()
		zip.close()
		check.call("ZIP manifest " + manifest, Packages.archive(temp).ok == (manifest.count("box.glb") == 1))
	for extra in ["../escape.gd", "MOD.GD", "NUL.txt"]:
		var invalid_zip := ZIPPacker.new()
		invalid_zip.open(temp)
		for file in ["mod.gd", extra]:
			invalid_zip.start_file(file)
			invalid_zip.write_file("extends Node".to_utf8_buffer())
			invalid_zip.close_file()
		invalid_zip.close()
		check.call("ZIP rejects " + extra, !Packages.archive(temp).ok)
	DirAccess.remove_absolute(temp)
	return checks
