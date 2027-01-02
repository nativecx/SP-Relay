extends RefCounted
## Explicit original-archive sharing uses snapshots and never instantiates mod code.

const Shares = preload("res://mods/core/shared_archives.gd")
const Installer = preload("res://mods/core/zip_install.gd")
const ZIP = preload("res://tests/zip_install_test.gd")

class FixtureMod extends RefCounted:
	var mod_version := "1.2.0"

class FixtureLoader extends RefCounted:
	var mods := {}
	var enabled := {}
	func get_mod(id: String): return mods.get(id)
	func is_mod_enabled(id: String) -> bool: return bool(enabled.get(id, false))

static func run() -> Array:
	var results := []
	var check := func(label, passed): results.append({"name": "shared archives: " + label, "passed": passed})
	var folder := "user://shared_archives_test_" + Crypto.new().generate_random_bytes(6).hex_encode()
	DirAccess.make_dir_absolute(folder)
	var name := folder.get_file()
	var id := "user_" + name
	var archive := folder.path_join(name + ".zip")
	var installed := "user://mods/" + name + ".gd"
	var proof := folder.path_join("executed")
	var script := "extends RefCounted\nfunc _init():\n\tmod_version = \"1.2.0\"\n\tFileAccess.open('" + proof + "', FileAccess.WRITE).store_string('executed')\n"
	var written := ZIP._write_zip(archive, {name + ".gd": script})
	DirAccess.make_dir_recursive_absolute("user://mods")
	var local_file := FileAccess.open(installed, FileAccess.WRITE)
	local_file.store_string("existing copy")
	local_file.close()
	var loader := FixtureLoader.new()
	var mod := FixtureMod.new()
	loader.mods[id] = mod
	loader.enabled[id] = true
	var shares := Shares.new()
	check.call("fixtures write without executing source", written and !FileAccess.file_exists(proof))
	check.call("normal inspection still refuses installed copies", !Installer.inspect(archive).ok)
	var inspected := Installer.inspect(archive, true)
	check.call("sharing validation allows existing id without relaxing install", inspected.ok and inspected.id == id
		and !Installer.install(archive, str(inspected.get("digest", ""))).ok
		and FileAccess.get_file_as_string(installed) == "existing copy")
	check.call("empty archive selection refused", !shares.review([], loader).ok)
	check.call("non-file archive selection refused", !shares.review([42], loader).ok)
	var too_many := []
	for count in 65: too_many.append(archive)
	check.call("selection count bounded", !shares.review(too_many, loader).ok)
	loader.mods.clear()
	check.call("archive for absent mod refused", !shares.review([archive], loader).ok)
	loader.mods[id] = mod
	loader.enabled[id] = false
	check.call("archive for inactive mod refused", !shares.review([archive], loader).ok)
	loader.enabled[id] = true
	check.call("duplicate mod archives refused", !shares.review([archive, archive], loader).ok)
	mod.mod_version = "2.0.0"
	check.call("known version mismatch refused", !shares.review([archive], loader).ok)
	mod.mod_version = "1.2.0"
	var reviewed := shares.review([archive], loader)
	check.call("review binds running user id and declared version", reviewed.ok and reviewed.entries.size() == 1
		and reviewed.entries[0].id == id and reviewed.entries[0].version == "1.2.0"
		and reviewed.entries[0].version_verified and reviewed.total > 0)
	check.call("review never instantiates selected script", !FileAccess.file_exists(proof))
	shares.review([], loader)
	check.call("failed review revokes previous unconfirmed selection", !shares.prepare(reviewed).ok)
	reviewed = shares.review([archive], loader)
	var changed := FileAccess.open(archive, FileAccess.READ_WRITE)
	changed.seek_end()
	changed.store_string("changed after review")
	changed.close()
	check.call("changed archive cannot be prepared after consent", !shares.prepare(reviewed).ok)
	ZIP._write_zip(archive, {name + ".gd": script})
	reviewed = shares.review([archive], loader)
	var forged := reviewed.duplicate(true)
	forged.token = "forged"
	check.call("unreviewed preparation refused", !shares.prepare(forged).ok)
	# UI changes cannot replace the internally reviewed file or identity.
	reviewed.entries[0].path = "user://not-selected.zip"
	reviewed.entries[0].id = "user_unselected"
	var prepared := shares.prepare(reviewed)
	check.call("sharing copy uses reviewed identity and digest", prepared.ok and prepared.entries.size() == 1
		and prepared.entries[0].id == id and FileAccess.file_exists(prepared.entries[0].path)
		and FileAccess.get_sha256(prepared.entries[0].path) == FileAccess.get_sha256(archive))
	check.call("sharing copy stays outside active mod directory", prepared.ok and !str(prepared.root).begins_with("user://mods/")
		and !FileAccess.file_exists(proof))
	if prepared.ok:
		var expected_digest: String = prepared.entries[0].digest
		ZIP._write_zip(archive, {name + ".gd": script + "# changed source after snapshot\n"})
		check.call("prepared snapshot is independent of later source changes", FileAccess.get_sha256(prepared.entries[0].path) == expected_digest
			and FileAccess.get_sha256(archive) != expected_digest)
	check.call("confirmation can only be consumed once", !shares.prepare(reviewed).ok)
	var foreign := folder.path_join("keep")
	DirAccess.make_dir_absolute(foreign)
	shares.cleanup(foreign)
	check.call("cleanup ignores directories the helper does not own", DirAccess.dir_exists_absolute(foreign))
	if prepared.ok:
		var snapshot: String = prepared.entries[0].path
		shares.cleanup(prepared.root)
		check.call("cleanup removes owned sharing snapshots", !FileAccess.file_exists(snapshot) and !DirAccess.dir_exists_absolute(prepared.root))
	var root_archive := folder.path_join("root_fixture.zip")
	ZIP._write_zip(root_archive, {"mod.gd": script})
	loader.mods.user_root_fixture = mod
	loader.enabled.user_root_fixture = true
	reviewed = shares.review([root_archive], loader)
	prepared = shares.prepare(reviewed)
	check.call("root mod.gd archive keeps filename-derived identity", prepared.ok and prepared.entries[0].id == "user_root_fixture"
		and prepared.entries[0].path.get_file() == "root_fixture.zip" and Installer.inspect(prepared.entries[0].path, true).id == "user_root_fixture")
	var unknown_archive := folder.path_join("unknown_fixture.zip")
	ZIP._write_zip(unknown_archive, {"unknown_fixture.gd": "extends RefCounted\n"})
	loader.mods.user_unknown_fixture = mod
	loader.enabled.user_unknown_fixture = true
	reviewed = shares.review([unknown_archive], loader)
	check.call("unknown archive version remains explicit for sharing consent", reviewed.ok
		and reviewed.entries[0].version.is_empty() and !reviewed.entries[0].version_verified)
	var root_before: String = prepared.get("root", "")
	shares.clear()
	check.call("clear revokes pending consent and removes all snapshots", !shares.prepare(reviewed).ok
		and (root_before.is_empty() or !DirAccess.dir_exists_absolute(root_before)))
	DirAccess.remove_absolute(installed)
	Installer._cleanup(folder)
	return results
