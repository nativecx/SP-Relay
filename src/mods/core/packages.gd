extends RefCounted

const IDs = preload("res://mods/core/dependencies.gd")
const MANIFESTS = ["items", "characters"]

static func safe(path: String) -> bool:
	if path.is_empty() or path.length() > 512: return false
	for part in path.split("/"):
		if part.is_empty() or part.ends_with(".") or part.ends_with(" ") or !part.is_valid_filename(): return false
		var stem := part.get_slice(".", 0).to_lower()
		if stem in ["con", "aux", "nul", "prn"] or (stem.length() == 4 and stem.left(3) in ["com", "lpt"] and stem.right(1).is_valid_int()): return false
	return true

static func _fail(message: String) -> Dictionary:
	return {"ok": false, "error": message}

static func archive(path: String) -> Dictionary:
	var zip := ZIPReader.new()
	if zip.open(path) != OK: return _fail("cannot open archive")
	var result := _inspect_zip(zip)
	zip.close()
	return result

static func _inspect_zip(zip: ZIPReader) -> Dictionary:
	var files := zip.get_files()
	var seen := {}
	if files.size() > 4096: return _fail("too many entries")
	for entry in files:
		var key := entry.trim_suffix("/").to_lower()
		if !safe(key) or seen.has(key): return _fail("unsafe or duplicate entry " + entry)
		seen[key] = true
	if files.size() == 1 and files[0].ends_with(".gd") and !files[0].contains("/"):
		return {"ok": true, "error": ""}
	return _check(func(file): return files.has(file), func(file): return zip.read_file(file))

static func folder(root: String) -> Dictionary:
	return _check(func(file): return FileAccess.file_exists(root.path_join(file)), func(file): return FileAccess.get_file_as_bytes(root.path_join(file)))

static func _check(exists: Callable, read: Callable) -> Dictionary:
	if !exists.call("mod.gd"): return _fail("missing mod.gd")
	for kind in MANIFESTS:
		var filename: String = kind + ".json"
		if !exists.call(filename): continue
		var bytes: PackedByteArray = read.call(filename)
		if bytes.size() > 1048576: return _fail("oversized " + filename)
		var json := JSON.new()
		if json.parse(bytes.get_string_from_utf8()) != OK or !(json.data is Dictionary) or !(json.data.get(kind) is Array): return _fail("invalid " + filename)
		var seen := {}
		for row in json.data[kind]:
			if !(row is Dictionary) or !(row.get("id") is String) or !IDs.valid_id(row.id) or seen.has(row.id.to_lower()): return _fail("invalid or duplicate id in " + filename)
			seen[row.id.to_lower()] = true
			for field in ["model", "icon", "script"]:
				if field != "model" and row.get(field, "") == "": continue
				var ref = row.get(field)
				if !(ref is String) or !safe(ref) or !exists.call(ref): return _fail("invalid or missing %s in %s" % [field, filename])
	return {"ok": true, "error": ""}
