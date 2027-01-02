extends RefCounted
## Install one trusted mod per archive. Nothing is discovered until the final rename.
const Packages = preload("res://mods/core/packages.gd")
const Compat = preload("res://mods/core/compat_manifest.gd")
const IDs = preload("res://mods/core/dependencies.gd")
const ROOT := "user://mods"
const MAX_BYTES := 128 * 1024 * 1024
const MAX_ENTRY := 64 * 1024 * 1024
const MAX_FILES := 4096
const MAX_VERSION_SOURCE := 1048576

static func _fail(message: String) -> Dictionary:
	return {"ok": false, "error": message}

# ZIPReader returns a whole file at once, so bound the expanded sizes before reading.
# Accept ordinary single-volume ZIPs with stored or deflated entries.
static func _index(file: FileAccess) -> Dictionary:
	var length := file.get_length()
	if length < 22 or length > MAX_BYTES:
		return _fail("Choose a ZIP up to 128 MiB.")
	var start := maxi(0, length - 65557)
	file.seek(start)
	var tail := file.get_buffer(length - start)
	var end := tail.size() - 22
	while end >= 0:
		if tail.decode_u32(end) == 0x06054b50 and end + 22 + tail.decode_u16(end + 20) == tail.size():
			break
		end -= 1
	if end < 0 or tail.decode_u32(end + 4) != 0:
		return _fail("Invalid or multi-volume ZIP.")
	var count := tail.decode_u16(end + 10)
	var offset := tail.decode_u32(end + 16)
	var limit := start + end
	if count < 1 or count > MAX_FILES or count != tail.decode_u16(end + 8) or offset + tail.decode_u32(end + 12) != limit:
		return _fail("Invalid ZIP directory or too many entries.")
	var sizes := {}
	var seen := {}
	var total := 0
	file.seek(offset)
	for i in count:
		var header := file.get_buffer(46)
		if header.size() != 46 or header.decode_u32(0) != 0x02014b50:
			return _fail("Damaged ZIP directory.")
		if header.decode_u16(8) & 1 or header.decode_u16(10) not in [0, 8]:
			return _fail("Encrypted or unsupported ZIP format.")
		var size := header.decode_u32(24)
		total += size
		if size > MAX_ENTRY or total > MAX_BYTES:
			return _fail("Limit is 64 MiB per file and 128 MiB unpacked.")
		var n := header.decode_u16(28)
		if n == 0 or n > 512:
			return _fail("Invalid ZIP filename.")
		var raw := file.get_buffer(n)
		var entry := raw.get_string_from_utf8()
		var key := entry.trim_suffix("/").to_lower()
		if raw.size() != n or raw.has(0) or entry.to_utf8_buffer() != raw or !Packages.safe(key) or seen.has(key):
			return _fail("Unsafe or duplicate ZIP entry.")
		seen[key] = true
		sizes[entry] = size
		file.seek(file.get_position() + header.decode_u16(30) + header.decode_u16(32))
	if file.get_position() != limit:
		return _fail("Damaged ZIP directory.")
	return {"ok": true, "sizes": sizes, "total": total}

static func _available(stem: String) -> bool:
	var parent := DirAccess.open("user://")
	if parent == null or parent.is_link("mods"):
		return false
	if !DirAccess.dir_exists_absolute(ROOT):
		return !FileAccess.file_exists(ROOT)
	var dir := DirAccess.open(ROOT)
	if dir == null:
		return false
	dir.include_hidden = true
	for existing in dir.get_files() + dir.get_directories():
		if existing.to_lower() in [stem.to_lower(), stem.to_lower() + ".gd"]:
			return false
	return true

# A preview reads a declared literal as text. It never loads a mod script for metadata.
static func _script_version(path: String, entry: String, sizes: Dictionary) -> String:
	if int(sizes.get(entry, 0)) > MAX_VERSION_SOURCE:
		return ""
	var zip := ZIPReader.new()
	if zip.open(path) != OK:
		return ""
	var bytes := zip.read_file(entry)
	zip.close()
	if bytes.size() != int(sizes.get(entry, 0)) or bytes.has(0):
		return ""
	var source := bytes.get_string_from_utf8()
	# Triple-quoted strings may contain assignment examples. Leave their version unknown.
	if source.contains('"""') or source.contains("'''"):
		return ""
	# Multiple assignments and expressions cannot supply a reliable declared version.
	var assignments := RegEx.new()
	assignments.compile(r'(?m)^[ \t]*(?:self\.)?mod_version[ \t]*=')
	if assignments.search_all(source).size() != 1:
		return ""
	var literal := RegEx.new()
	literal.compile("(?m)^[ \\t]*(?:self\\.)?mod_version[ \\t]*=[ \\t]*([\"'])([^\"'\\r\\n]{1,96})\\1[ \\t]*(?:#[^\\r\\n]*)?\\r?$")
	var found := literal.search(source)
	if found == null or IDs.parse_version(found.get_string(2)).is_empty():
		return ""
	return found.get_string(2)

static func matches_expected(info: Dictionary, expected_id: String, expected_version: String = "") -> Dictionary:
	if !info.get("ok", false):
		return info
	if !expected_id.is_empty() and str(info.get("id", "")) != expected_id:
		return _fail("Choose a ZIP for %s. This archive contains %s." % [expected_id, info.get("id", "an unknown mod")])
	var actual := str(info.get("version", ""))
	var known := !actual.is_empty() and actual != "0.0.0"
	var expected_known := !expected_version.is_empty() and expected_version != "0.0.0"
	if expected_known and known and actual != expected_version:
		return _fail("Choose %s version %s. This archive declares %s." % [expected_id, expected_version, actual])
	return {"ok": true, "error": "", "version": actual, "version_verified": expected_known and known}

# Sharing validates an original archive whose mod may already be installed.
# Installation always uses the default and retains existing-copy refusal.
static func inspect(path: String, allow_existing: bool = false) -> Dictionary:
	if path.get_extension().to_lower() != "zip":
		return _fail("Select a ZIP file.")
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return _fail("Cannot open this archive.")
	var index := _index(file)
	file.close()
	if !index.ok:
		return index
	var digest := FileAccess.get_sha256(path)
	if digest.is_empty():
		return _fail("Could not verify the ZIP file.")
	var files := {}
	var folders := {}
	var descriptor := ""
	for name: String in index.sizes:
		if name.ends_with("/"):
			folders[name.trim_suffix("/").to_lower()] = true
			continue
		files[name] = index.sizes[name]
		if Compat.is_descriptor(name):
			if !descriptor.is_empty():
				return _fail("Choose one mod with either mod.json or autoload.txt.")
			descriptor = name
		var parent := name.get_base_dir()
		while !parent.is_empty():
			folders[parent.to_lower()] = true
			parent = parent.get_base_dir()
	if files.is_empty():
		return _fail("The archive is empty.")
	var first: String = files.keys()[0]
	var single := files.size() == 1 and !first.contains("/") and first.ends_with(".gd") and first != "mod.gd"
	var prefix := ""
	var compat := {}
	var stem := path.get_file().get_basename().trim_prefix("user_")
	if single:
		stem = first.get_basename()
	elif !descriptor.is_empty():
		var layout := Compat.archive(path, files, descriptor)
		if !layout.ok:
			return layout
		prefix = layout.prefix
		stem = layout.stem
		compat = layout.compat
	elif !files.has("mod.gd"):
		stem = first.get_slice("/", 0)
		prefix = stem + "/"
		if !files.has(prefix + "mod.gd"):
			return _fail("Expected a Relay mod or mods/<name>/mod.json or autoload.txt.")
	if !Packages.safe(stem) or !IDs.valid_id("user_" + stem):
		return _fail("Use a short mod name with letters, numbers, dots, dashes or underscores.")
	if !allow_existing and !_available(stem):
		return _fail("Cannot install %s. Check the mods folder for an existing copy." % stem)
	var entries := {}
	var total := 0
	for name: String in files:
		if folders.has(name.to_lower()):
			return _fail("Choose an archive containing just one mod.")
		if !name.begins_with(prefix):
			if !compat.is_empty():
				continue
			return _fail("Choose an archive containing just one mod.")
		var relative := name.trim_prefix(prefix)
		if relative in ["items.json", "characters.json"] and files[name] > 1048576:
			return _fail("Manifest is too large.")
		entries[name] = relative
		total += files[name]
	if compat.is_empty() and files[first if single else prefix + "mod.gd"] == 0:
		return _fail("The mod script is empty.")
	var version := str(compat.get("manifest", {}).get("version", "")) if !compat.is_empty() else _script_version(path, first if single else prefix + "mod.gd", index.sizes)
	if FileAccess.get_sha256(path) != digest:
		return _fail("The archive changed. Select it again.")
	var result := {"ok": true, "error": "", "id": "user_" + stem, "count": entries.size(), "digest": digest,
		"stem": stem, "single": single, "entries": entries, "total": total, "sizes": index.sizes, "version": version}
	if !compat.is_empty():
		result.compat = compat
	return result

static func install(path: String, digest: String, expected_id: String = "", expected_version: String = "") -> Dictionary:
	var info := inspect(path)
	if !info.ok:
		return info
	if digest != info.digest:
		return _fail("The archive changed. Select it again.")
	var expected := matches_expected(info, expected_id, expected_version)
	if !expected.ok:
		return expected
	var stage := "user://relay_install_" + Crypto.new().generate_random_bytes(12).hex_encode()
	if DirAccess.make_dir_absolute(stage) != OK:
		return _fail("Cannot create a temporary folder.")
	var result := _extract(path, info, stage)
	_cleanup(stage)
	return result

static func _extract(path: String, info: Dictionary, stage: String) -> Dictionary:
	var snapshot := stage.path_join("source.zip")
	var content := stage.path_join("content")
	if DirAccess.copy_absolute(path, snapshot) != OK or FileAccess.get_sha256(snapshot) != info.digest:
		return _fail("Could not copy and verify the archive.")
	var zip := ZIPReader.new()
	if zip.open(snapshot) != OK:
		return _fail("Cannot read the ZIP file.")
	var names := zip.get_files()
	if names.size() != info.sizes.size():
		return _fail("Unexpected ZIP contents.")
	for name in names:
		if !info.sizes.has(name):
			return _fail("Invalid ZIP filename.")
	var remaining := MAX_BYTES
	for name: String in info.entries:
		var target := content.path_join(info.entries[name])
		if DirAccess.make_dir_recursive_absolute(target.get_base_dir()) != OK:
			return _fail("Cannot create the mod folder.")
		var bytes := zip.read_file(name)
		if bytes.size() != info.sizes[name]:
			return _fail("Could not unpack " + name)
		if info.has("compat") and name.ends_with(".gd"):
			var script := bytes.get_string_from_utf8()
			if bytes.has(0) or (!bytes.is_empty() and script.is_empty()):
				return _fail("Expected a plain UTF-8 script: " + name)
			var relocated := Compat.relocate(script, info.stem)
			if relocated != script:
				bytes = relocated.to_utf8_buffer()
		remaining -= bytes.size()
		if bytes.size() > MAX_ENTRY or remaining < 0:
			return _fail("The installed files exceed the ZIP size limits.")
		var output := FileAccess.open(target, FileAccess.WRITE)
		if output == null or (!bytes.is_empty() and !output.store_buffer(bytes)):
			return _fail("Cannot write " + name)
		output.flush()
		if output.get_error() != OK or output.get_length() != bytes.size():
			return _fail("Could not finish writing " + name)
		output.close()
	zip.close()
	var source := content
	var dest := ROOT.path_join(info.stem)
	if info.single:
		source = content.path_join(info.stem + ".gd")
		dest += ".gd"
	else:
		var check := Compat.folder(content, info.stem) if info.has("compat") else Packages.folder(content)
		if !check.ok:
			return check
	if DirAccess.make_dir_recursive_absolute(ROOT) != OK or !_available(info.stem):
		return _fail("Could not add the mod. Check the folder and try again.")
	var moved := DirAccess.rename_absolute(source, dest)
	# Windows can briefly lock a newly extracted folder. Recheck for conflicts before retrying.
	if moved == FAILED and OS.has_feature("windows") and !info.single:
		OS.delay_msec(25)
		if _available(info.stem):
			moved = DirAccess.rename_absolute(source, dest)
	if moved != OK:
		return _fail("Could not add the mod. Check the folder and try again.")
	return {"ok": true, "error": "", "id": info.id}

static func _cleanup(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.include_hidden = true
	for file in dir.get_files():
		dir.remove(file)
	for sub in dir.get_directories():
		if !dir.is_link(sub):
			_cleanup(path.path_join(sub))
	DirAccess.remove_absolute(path)
