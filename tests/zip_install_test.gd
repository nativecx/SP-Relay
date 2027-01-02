extends RefCounted

const Installer = preload("res://mods/core/zip_install.gd")
const Compat = preload("res://mods/core/compat_manifest.gd")
const SCRIPT := "extends \"res://mods/mod_base.gd\"\n"
const MODS := "user://mods/"

static func _write_zip(path: String, entries: Dictionary) -> bool:
	var zip := ZIPPacker.new()
	if zip.open(path) != OK:
		return false
	for name in entries:
		if zip.start_file(name) != OK or zip.write_file(entries[name].to_utf8_buffer()) != OK or zip.close_file() != OK:
			zip.close()
			return false
	return zip.close() == OK

static func _contains(path: String, expected: String) -> bool:
	return FileAccess.file_exists(path) and FileAccess.get_file_as_string(path) == expected

static func _refused(result: Dictionary) -> bool:
	return result.get("ok") == false and !str(result.get("error", "")).is_empty()

static func _rejected_zip(path: String, entries: Dictionary) -> bool:
	if !_write_zip(path, entries):
		return false
	return _refused(Installer.inspect(path)) and _refused(Installer.install(path, FileAccess.get_sha256(path)))

static func _write_count_fixture(path: String) -> bool:
	if DirAccess.make_dir_recursive_absolute(path.get_base_dir()) != OK: return false
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null: return false
	var written := file.store_string("fixture")
	file.close()
	return written

static func _startup_count_checks(check: Callable, stem: String) -> void:
	var root := "user://" + stem + "_count"
	var builtin := root.path_join("builtin")
	var user := root.path_join("user")
	var fixtures := ["builtin/user_native.gd", "builtin/mod_loader.gd", "builtin/folder/mod.gd",
		"builtin/ignored/mod.json", "user/native.gd", "user/native/mod.gd",
		"user/auto/autoload.txt", "user/entry/mod.json", "user/folder/mod.gd",
		"user/ignored/README.md", "user/README.txt"]
	var written := true
	for path in fixtures:
		written = _write_count_fixture(root.path_join(path)) and written
	check.call("startup count fixtures written", written)
	if !written:
		Installer._cleanup(root)
		return
	var recovery := preload("res://mods/core/recovery.gd").new()
	var reserved := ["mod_loader.gd"]
	check.call("startup count includes native and compatibility candidates without loading scripts",
		Compat.startup_candidate_count(builtin, user, recovery, reserved) == 6)
	check.call("startup count conservatively includes reserved builtin scripts when no exclusions are passed",
		Compat.startup_candidate_count(builtin, user, recovery) == 7)
	recovery._session_skips.append("user_auto")
	check.call("startup count omits recovery-skipped user mods",
		Compat.startup_candidate_count(builtin, user, recovery, reserved) == 5)
	recovery._status.safe_mode = true
	check.call("startup count safe mode keeps only native builtin candidates",
		Compat.startup_candidate_count(builtin, user, recovery, reserved) == 2)
	check.call("startup count tolerates missing folders",
		Compat.startup_candidate_count(root.path_join("absent"), root.path_join("missing"), null) == 0)
	var capacity := root.path_join("capacity")
	for index in 256:
		written = _write_count_fixture(capacity.path_join("candidate_%d.gd" % index)) and written
	check.call("startup count includes every candidate at the global mod limit", written
		and Compat.startup_candidate_count(capacity, root.path_join("missing"), null) == 256)
	written = _write_count_fixture(capacity.path_join("candidate_256.gd")) and written
	check.call("startup count detects candidates beyond the global mod limit", written
		and Compat.startup_candidate_count(capacity, root.path_join("missing"), null) == 257)
	Installer._cleanup(root)

static func _compat_install(check: Callable, path: String, folder: String, payload: Dictionary, extras: Dictionary, kind: String, node: String, expected: Dictionary = {}) -> void:
	var entries := extras.duplicate()
	for name in payload:
		entries["mods/" + folder + "/" + name] = payload[name]
	var dest := MODS + folder
	var label := folder + " "
	if !_write_zip(path, entries):
		check.call(label + "write fixture", false)
		return
	var preview := Installer.inspect(path)
	var compat: Dictionary = preview.get("compat", {})
	check.call(label + "preview uses mod folder and declared node", preview.ok and preview.id == "user_" + folder
		and compat.get("kind") == kind and compat.get("node_name") == node and compat.get("entry") == "start.gd"
		and !DirAccess.dir_exists_absolute(dest))
	if !preview.ok:
		print("Preview failed: ", preview.error)
		return
	var result := Installer.install(path, preview.digest)
	check.call(label + "install uses preview ID", result.ok and result.id == preview.id)
	if !result.ok:
		print("Install failed: ", result.error)
		return
	var exact := DirAccess.get_files_at(dest).size() == payload.size() and DirAccess.get_directories_at(dest).is_empty()
	for name in payload:
		exact = exact and _contains(dest.path_join(name), expected.get(name, payload[name]))
	check.call(label + "install only selected files and relocate own script paths", exact and !FileAccess.file_exists(MODS + "override.cfg")
		and !DirAccess.dir_exists_absolute(MODS + "ModLoader") and !DirAccess.dir_exists_absolute(MODS + "SPModLoader"))
	var installed := Compat.folder(dest)
	check.call(label + "discovery matches preview", installed.ok and installed.kind == kind and installed.node_name == node
		and installed.entry == "start.gd" and installed.manifest == compat.get("manifest"))
	check.call(label + "refuse existing mod", _refused(Installer.install(path, preview.digest)))
	DirAccess.remove_absolute(dest.path_join("start.gd"))
	check.call(label + "discovery rechecks entry", _refused(Compat.folder(dest)))
	for name in payload:
		if name != "start.gd": DirAccess.remove_absolute(dest.path_join(name))
	DirAccess.remove_absolute(dest)

static func _compat_checks(check: Callable, stem: String) -> void:
	# Marketplace filenames contain spaces and change with each release.
	var path := "user://Example Pack 42 1.2.3 " + stem + ".zip"
	var script := "extends Node\n"
	var ignored_config := '[autoload]\nOther="*res://other.gd"\n'
	var entry := {"id": "ExampleEntry", "name": "Example Entry", "version": "1.2.3", "entry": "start.gd"}
	var refs := script + 'const Own = preload("res://mods/ExampleEntry/helper.gd")\n'
	refs += "const Path = 'res://mods/ExampleEntry/helper.gd'\n"
	refs += 'const Game = "res://main/game.gd"\nconst Other = "res://mods/ExampleEntryOther/helper.gd"\n'
	_compat_install(check, path, "ExampleEntry", {"mod.json": JSON.stringify(entry), "start.gd": refs, "helper.gd": "extends RefCounted\n"},
		{"icon.png": "icon", "manifest.json": "{}", "override.cfg": ignored_config, "README.md": "manual", "SPModLoader/loader.gd": script},
		"entry", "ExampleEntry", {"start.gd": refs.replace("res://mods/ExampleEntry/", "user://mods/ExampleEntry/")})
	var autoload := {"name": "ExampleAuto", "path": "res://mods/ExampleAuto/start.gd"}
	var manifest := {"id": "example_auto", "name": "Example Auto", "version": "1.2.3", "requires": [], "autoloads": [autoload]}
	_compat_install(check, path, "ExampleAuto", {"mod.json": JSON.stringify(manifest), "start.gd": script, "README.txt": "manual"},
		{"override.cfg": ignored_config, "mods/ModLoader/loader.gd": script, "mods/ModLoader/v1.2.3/loader.gd": script}, "autoload", "ExampleAuto")
	var text := '[autoload]\r\nExampleText="*res://mods/ExampleText/start.gd"\r\n'
	_compat_install(check, path, "ExampleText", {"autoload.txt": text, "start.gd": script, "INSTALL.md": "manual"}, {}, "autoload", "ExampleText")

	var prefix := "mods/ExampleAuto/"
	var valid := {prefix + "start.gd": script, prefix + "mod.json": JSON.stringify(manifest)}
	var invalid := {
		"malformed mod.json": {prefix + "mod.json": "{"},
		"oversized mod.json": {prefix + "mod.json": JSON.stringify(manifest) + " ".repeat(1048576)},
		"package dependencies": {"manifest.json": '{"dependencies":["Other"]}'},
		"reserved loader node": {prefix + "mod.json": JSON.stringify(entry.merged({"id": "SPModLoader"}, true))},
		"entry outside mod": {prefix + "mod.json": JSON.stringify(entry.merged({"entry": "../start.gd"}, true))},
		"missing entry": {prefix + "mod.json": JSON.stringify(entry.merged({"entry": "missing.gd"}, true))},
		"both entry and autoloads": {prefix + "mod.json": JSON.stringify(manifest.merged({"entry": "start.gd"}))},
		"multiple autoloads": {prefix + "mod.json": JSON.stringify(manifest.merged({"autoloads": [autoload, autoload]}, true))},
		"unsupported dependencies": {prefix + "mod.json": JSON.stringify(manifest.merged({"requires": ["Other"]}, true))},
		"native and compatibility entries": {prefix + "mod.gd": SCRIPT},
		"two mod folders": {"mods/ExampleText/autoload.txt": text, "mods/ExampleText/start.gd": script},
		"native library in mod": {prefix + "extra.dll": "fixture"},
		"unsafe path in ignored loader": {"mods/ModLoader/../escape.gd": script},
	}
	for reason in invalid:
		check.call("reject " + reason, _rejected_zip(path, valid.merged(invalid[reason], true)))
	check.call("reject autoload targeting another folder", _rejected_zip(path, {prefix + "autoload.txt": text, prefix + "start.gd": script}))
	check.call("reject multiple autoload.txt directives", _rejected_zip(path, {
		"mods/ExampleText/autoload.txt": text + 'Other="*res://mods/ExampleText/start.gd"\n', "mods/ExampleText/start.gd": script}))
	DirAccess.remove_absolute(path)

static func _expected_checks(check: Callable, stem: String) -> void:
	var name := stem + "_expected"
	var id := "user_" + name
	var path := "user://" + name + ".zip"
	var proof := "user://" + name + "_executed"
	var source := SCRIPT + "func _init():\n\tmod_version = \"1.2.3\"\n\tFileAccess.open('" + proof + "', FileAccess.WRITE).store_string('executed')\n"
	check.call("write expected-version fixture", _write_zip(path, {name + ".gd": source}))
	var info := Installer.inspect(path)
	var match_version := Installer.matches_expected(info, id, "1.2.3")
	check.call("preview reads native declared version without executing code", info.ok and info.version == "1.2.3" and !FileAccess.file_exists(proof))
	check.call("expected ID and version match", match_version.ok and match_version.version_verified)
	check.call("wrong requested mod is refused", _refused(Installer.matches_expected(info, "user_other", "1.2.3")))
	check.call("wrong requested version is refused", _refused(Installer.matches_expected(info, id, "1.2.4")))
	check.call("install rechecks expected ID before publishing", _refused(Installer.install(path, info.digest, "user_other", "1.2.3")) and !FileAccess.file_exists(MODS + name + ".gd"))
	check.call("install rechecks expected version before publishing", _refused(Installer.install(path, info.digest, id, "1.2.4")) and !FileAccess.file_exists(MODS + name + ".gd"))
	var unknown := Installer.matches_expected({"ok": true, "id": id, "version": ""}, id, "1.2.3")
	var placeholder := Installer.matches_expected({"ok": true, "id": id, "version": "0.0.0"}, id, "1.2.3")
	check.call("unknown versions require an unverified review", unknown.ok and !unknown.version_verified and placeholder.ok and !placeholder.version_verified)
	check.call("unknown peer version cannot be verified", !Installer.matches_expected(info, id, "0.0.0").version_verified)
	var native_cases := {
		"single quoted declaration": ["func _init():\n\tmod_version = '1.2.3' # declared\n", "1.2.3"],
		"dynamic version": ["func _init():\n\tmod_version = compute_version()\n", ""],
		"multiple assignments": ["func _init():\n\tmod_version = '1.2.3'\n\tmod_version = compute_version()\n", ""],
		"expression after literal": ["func _init():\n\tmod_version = '1.2.3' + '-custom'\n", ""],
		"commented version": ["# mod_version = '1.2.3'\n", ""],
		"invalid version": ["func _init():\n\tmod_version = 'example'\n", ""],
		"multiline example assignment": ["const EXAMPLE = \"\"\"\nmod_version = '1.2.3'\n\"\"\"\n", ""],
		"single-quoted multiline example": ["const EXAMPLE = '''\nmod_version = \"1.2.3\"\n'''\n", ""],
		"mismatched assignment quotes": ["func _init():\n\tmod_version = '1.2.3\"\n", ""],
	}
	for label in native_cases:
		var fixture: Array = native_cases[label]
		check.call("expected metadata handles " + label, _write_zip(path, {name + ".gd": SCRIPT + fixture[0]}) and Installer.inspect(path).get("version") == fixture[1])
	var manifest := {"id": "Expected", "version": "1.2.3", "entry": "main.gd"}
	check.call("write compatibility version fixture", _write_zip(path, {"mods/" + name + "/mod.json": JSON.stringify(manifest), "mods/" + name + "/main.gd": "extends Node\n"}))
	info = Installer.inspect(path)
	check.call("compatibility archive exposes declared manifest version", info.ok and info.version == "1.2.3" and Installer.matches_expected(info, id, "1.2.3").version_verified)
	var result := Installer.install(path, info.digest, id, "1.2.3")
	check.call("matching archive installs through checked path", result.ok and result.id == id and !FileAccess.file_exists(proof))
	Installer._cleanup(MODS + name)
	DirAccess.remove_absolute(path)

static func run() -> Array:
	# scripts/test.ps1 uses a disposable user profile. Never load the fixture scripts.
	var checks := []
	var check := func(label, ok): checks.append({"name": "ZIP install " + label, "passed": ok})
	var stem := "zip_test_%d" % Time.get_ticks_usec()
	var path := "user://user_" + stem + ".zip"
	var single := stem + "_single"
	var file := MODS + single + ".gd"
	var folder := MODS + stem
	var wrapper := "user_" + stem + "_wrapped"
	var wrapped := MODS + wrapper
	var asset := "assets/cube.glb"
	var source := {"mod.gd": SCRIPT, "items.json": '{"items":[{"id":"cube","model":"assets/cube.glb"}]}', asset: "fixture"}

	check.call("write single script", _write_zip(path, {single + ".gd": SCRIPT}))
	var preview := Installer.inspect(path)
	var digest := FileAccess.get_sha256(path)
	check.call("preview preserves script basename without installing", preview.ok and preview.id == "user_" + single and preview.count == 1 and preview.digest == digest and !FileAccess.file_exists(file))
	var result := Installer.install(path, digest)
	if !result.ok: print("Single script install failed: ", result.error)
	check.call("single script keeps filename", result.ok and result.id == "user_" + single and _contains(file, SCRIPT))
	check.call("refuse overwrite of installed script", _rejected_zip(path, {single + ".gd": SCRIPT + "# replacement"}) and _contains(file, SCRIPT))
	check.call("existing script blocks same-ID folder", _rejected_zip(path, {single + "/mod.gd": SCRIPT}) and !DirAccess.dir_exists_absolute(MODS + single))

	check.call("write root pack", _write_zip(path, source))
	preview = Installer.inspect(path)
	digest = FileAccess.get_sha256(path)
	check.call("root pack trims export prefix and counts assets", preview.ok and preview.id == "user_" + stem and preview.count == 3 and preview.digest == digest and !DirAccess.dir_exists_absolute(folder))
	check.call("write changed but valid pack", _write_zip(path, {"mod.gd": SCRIPT + "# changed"}))
	check.call("reject changes after preview", Installer.inspect(path).ok and _refused(Installer.install(path, digest)) and !DirAccess.dir_exists_absolute(folder))
	check.call("restore root pack fixture", _write_zip(path, source))
	result = Installer.install(path, FileAccess.get_sha256(path))
	if !result.ok: print("Root pack install failed: ", result.error)
	check.call("root pack preserves relative paths", result.ok and result.id == "user_" + stem and _contains(folder + "/mod.gd", SCRIPT) and _contains(folder + "/" + asset, "fixture") and _contains(folder + "/items.json", source["items.json"]))
	check.call("existing folder blocks same-ID script", _rejected_zip(path, {stem + ".gd": SCRIPT}) and !FileAccess.file_exists(folder + ".gd"))

	check.call("write wrapped pack", _write_zip(path, {wrapper + "/mod.gd": SCRIPT, wrapper + "/" + asset: "wrapped"}))
	preview = Installer.inspect(path)
	result = Installer.install(path, FileAccess.get_sha256(path))
	if !result.ok: print("Wrapped pack install failed: ", result.error)
	check.call("wrapper name is preserved exactly once", preview.ok and preview.id == "user_" + wrapper and result.ok and result.id == preview.id and _contains(wrapped + "/mod.gd", SCRIPT) and _contains(wrapped + "/" + asset, "wrapped"))
	check.call("native packs retain native discovery", !preview.has("compat"))
	_compat_checks(check, stem)
	_expected_checks(check, stem)
	_startup_count_checks(check, stem)

	var bad := "user://" + stem + "_bad.zip"
	var escape := stem + "_escape.gd"
	var broken := FileAccess.open(bad, FileAccess.WRITE)
	if broken != null:
		broken.store_string("not a ZIP file")
		broken.close()
	check.call("reject malformed ZIP", broken != null and _refused(Installer.inspect(bad)) and _refused(Installer.install(bad, FileAccess.get_sha256(bad))))
	check.call("reject unsafe paths", _rejected_zip(bad, {"mod.gd": SCRIPT, "../" + escape: SCRIPT}) and !FileAccess.file_exists(MODS + escape))
	check.call("reject malformed manifest before publishing files", _write_zip(bad, {"mod.gd": SCRIPT, "items.json": "{"}) and _refused(Installer.install(bad, FileAccess.get_sha256(bad))))
	check.call("reject missing entry point", _rejected_zip(bad, {"readme.txt": "no script", asset: "fixture"}))
	check.call("refused packs leave no destination", !DirAccess.dir_exists_absolute(MODS + stem + "_bad"))

	for target in [path, bad, file, folder + "/mod.gd", folder + "/items.json", folder + "/" + asset, folder + "/assets", folder, wrapped + "/mod.gd", wrapped + "/" + asset, wrapped + "/assets", wrapped]:
		DirAccess.remove_absolute(target)
	return checks
