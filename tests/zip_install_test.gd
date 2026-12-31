extends RefCounted

const Installer = preload("res://mods/core/zip_install.gd")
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
