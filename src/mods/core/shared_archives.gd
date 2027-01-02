extends RefCounted
## Explicitly selected original ZIPs. No installed scripts or settings are exported.

const Installer = preload("res://mods/core/zip_install.gd")
const IDs = preload("res://mods/core/dependencies.gd")
const MAX_FILES := 64
const MAX_TOTAL := 256 * 1024 * 1024

var _pending := {}
var _roots: Array[String] = []

static func _fail(message: String) -> Dictionary:
	return {"ok": false, "error": message}

func review(paths: Array, loader) -> Dictionary:
	_pending.clear()
	if loader == null or paths.is_empty() or paths.size() > MAX_FILES:
		return _fail("Choose between 1 and 64 original mod ZIPs.")
	var entries := []
	var seen := {}
	var total := 0
	for value in paths:
		if !(value is String): return _fail("Choose original ZIP files.")
		var path: String = value
		var info := Installer.inspect(path, true)
		if !info.ok: return info
		var id: String = info.id
		if !id.begins_with("user_") or !IDs.valid_id(id):
			return _fail("Only installed user mods can be shared.")
		var mod = loader.get_mod(id)
		if mod == null or !loader.is_mod_enabled(id):
			return _fail("%s must be installed and running before its ZIP can be shared." % id)
		if seen.has(id): return _fail("Choose one original ZIP for %s." % id)
		seen[id] = true
		var expected := Installer.matches_expected(info, id, str(mod.mod_version))
		if !expected.ok: return expected
		var file := FileAccess.open(path, FileAccess.READ)
		if file == null: return _fail("Could not read the selected archive.")
		var length := file.get_length()
		file.close()
		total += length
		if length < 22 or length > Installer.MAX_BYTES or total > MAX_TOTAL:
			return _fail("Share up to 128 MiB per ZIP and 256 MiB in total.")
		entries.append({"id": id, "version": str(info.version), "path": path,
			"digest": str(info.digest), "size": length, "version_verified": bool(expected.version_verified)})
	entries.sort_custom(func(a, b): return str(a.id) < str(b.id))
	_pending = {"ok": true, "error": "", "entries": entries, "total": total,
		"token": Crypto.new().generate_random_bytes(12).hex_encode()}
	return _pending.duplicate(true)

func prepare(reviewed: Dictionary) -> Dictionary:
	if _pending.is_empty() or !reviewed.get("ok", false) or str(reviewed.get("token", "")) != str(_pending.token):
		return _fail("Review the original ZIPs again before sharing them.")
	# Bind confirmation to the data checked by review, independent of UI mutation.
	var selected: Dictionary = _pending.duplicate(true)
	_pending.clear()
	var root := "user://relay_share_" + Crypto.new().generate_random_bytes(12).hex_encode()
	if DirAccess.make_dir_absolute(root) != OK:
		return _fail("Could not create the temporary sharing folder.")
	_roots.append(root)
	var dir := DirAccess.open("user://")
	if dir == null or dir.is_link(root.get_file()):
		cleanup(root)
		return _fail("The temporary sharing folder is unavailable.")
	var entries := []
	for entry in selected.entries:
		var source: String = entry.path
		var file := FileAccess.open(source, FileAccess.READ)
		if file == null:
			cleanup(root)
			return _fail("A selected ZIP is no longer available. Review it again.")
		var length := file.get_length()
		file.close()
		if length != int(entry.size) or FileAccess.get_sha256(source) != str(entry.digest):
			cleanup(root)
			return _fail("A selected ZIP changed. Review it again before sharing.")
		# Preserve a root mod.gd archive's filename-derived identity.
		var destination := root.path_join(str(entry.id).trim_prefix("user_") + ".zip")
		if DirAccess.copy_absolute(source, destination) != OK:
			cleanup(root)
			return _fail("Could not copy the selected archive for sharing.")
		var snapshot := Installer.inspect(destination, true)
		if !snapshot.ok or str(snapshot.get("digest", "")) != str(entry.digest) or str(snapshot.get("id", "")) != str(entry.id):
			cleanup(root)
			return _fail("Could not verify the sharing copy. Review the original ZIP again.")
		entries.append({"id": str(entry.id), "version": str(entry.version), "path": destination,
			"digest": str(entry.digest), "size": int(entry.size)})
	return {"ok": true, "error": "", "entries": entries, "total": int(selected.total), "root": root}

func cleanup(root: String) -> void:
	if !_roots.has(root): return
	_roots.erase(root)
	var parent := DirAccess.open("user://")
	if parent == null: return
	if parent.is_link(root.get_file()):
		DirAccess.remove_absolute(root)
		return
	var dir := DirAccess.open(root)
	if dir == null: return
	dir.include_hidden = true
	# The helper creates flat ZIP snapshots only. Do not traverse unexpected entries.
	for file in dir.get_files(): DirAccess.remove_absolute(root.path_join(file))
	DirAccess.remove_absolute(root)

func clear() -> void:
	_pending.clear()
	for root in _roots.duplicate(): cleanup(root)
