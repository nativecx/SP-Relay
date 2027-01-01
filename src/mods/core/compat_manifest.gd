extends RefCounted
## Read foreign loader metadata as data only. Never evaluate override.cfg or load scripts here.
const IDs = preload("res://mods/core/dependencies.gd")
const Packages = preload("res://mods/core/packages.gd")
const DESCRIPTORS := ["mod.json", "autoload.txt"]
const LOADERS := ["modloader", "spmodloader"]
const MAX_METADATA := 1048576

static func _fail(message: String) -> Dictionary:
	return {"ok": false, "error": message}

# Installed scripts live in user://. Only rewrite literals rooted at this mod's own folder.
static func relocate(source: String, stem: String) -> String:
	var local := "mods/" + stem + "/"
	for quote in ['"', "'"]:
		source = source.replace(quote + "res://" + local, quote + "user://" + local)
	return source

static func is_descriptor(name: String) -> bool:
	return name.begins_with("mods/") and name.count("/") == 2 and name.get_file() in DESCRIPTORS

# Bound early autoload startup without constructing native mods for their metadata.
# Invalid candidates may overcount. Matching file/folder IDs collapse because
# discovery rejects both, while IDs from the two source roots count separately.
static func startup_candidate_count(builtin_dir: String, user_dir: String, recovery, reserved_files: Array = []) -> int:
	var count := 0
	var roots := [builtin_dir, user_dir]
	for index in roots.size():
		var is_user := index == 1
		if is_user and recovery != null and recovery.is_safe_mode(): continue
		var dir := DirAccess.open(roots[index])
		if dir == null: continue
		var candidates := {}
		for name in dir.get_files():
			if !name.ends_with(".gd") or (!is_user and reserved_files.has(name)): continue
			var id := ("user_" if is_user else "") + name.get_basename()
			if is_user and recovery != null and recovery.should_skip(id): continue
			candidates[id] = true
		for name in dir.get_directories():
			var path: String = roots[index].path_join(name)
			var recognized := FileAccess.file_exists(path.path_join("mod.gd"))
			if is_user:
				for descriptor in DESCRIPTORS:
					recognized = recognized or FileAccess.file_exists(path.path_join(descriptor))
			if !recognized: continue
			var id := ("user_" if is_user else "") + name
			if is_user and recovery != null and recovery.should_skip(id): continue
			candidates[id] = true
		count += candidates.size()
	return count

# files comes from the ZIP installer's bounded, path-checked central directory.
static func archive(path: String, files: Dictionary, descriptor: String) -> Dictionary:
	var stem := descriptor.get_slice("/", 1)
	var prefix := descriptor.get_base_dir() + "/"
	for name: String in files:
		if name.begins_with(prefix):
			var relative := name.trim_prefix(prefix)
			if relative.to_lower() == "mod.gd" or (name != descriptor and name.get_extension().to_lower() not in ["gd", "md", "txt"]):
				return _fail("Only scripts, documentation and one compatibility manifest are supported. Check " + name)
		elif name.begins_with("SPModLoader/") or name.begins_with("mods/ModLoader/"):
			continue # Bundled loaders are never extracted.
		elif name not in ["override.cfg", "manifest.json", "icon.png"] and (name.contains("/") or name.get_extension().to_lower() not in ["md", "txt"]):
			return _fail("Choose a single script-only mod. Unexpected file: " + name)
	var zip := ZIPReader.new()
	if zip.open(path) != OK:
		return _fail("Cannot read the ZIP file.")
	var result := _read_archive(zip, files, descriptor, stem)
	zip.close()
	if !result.ok:
		return result
	if files.get(prefix + result.entry, 0) == 0:
		return _fail("Missing or empty script: " + result.entry)
	return {"ok": true, "stem": stem, "prefix": prefix, "compat": result}

static func _read_archive(zip: ZIPReader, files: Dictionary, descriptor: String, stem: String) -> Dictionary:
	for name in ["manifest.json", descriptor]:
		if !files.has(name):
			continue
		if files[name] > MAX_METADATA:
			return _fail("Manifest is too large.")
		var bytes := zip.read_file(name)
		if bytes.size() != files[name]:
			return _fail("Cannot read " + name)
		if name == descriptor:
			return _parse(stem, descriptor.get_file(), bytes)
		var package := _json(bytes.get_string_from_utf8())
		if !package.ok:
			return package
	return _fail("Missing mod manifest.")

# During staged installation the temporary folder does not have its final name yet.
static func folder(path: String, stem: String = "") -> Dictionary:
	if stem.is_empty():
		stem = path.trim_suffix("/").get_file()
	var descriptor := ""
	for name in DESCRIPTORS:
		if FileAccess.file_exists(path.path_join(name)):
			if !descriptor.is_empty():
				return _fail("Keep only one of mod.json and autoload.txt.")
			descriptor = name
	if descriptor.is_empty() or FileAccess.file_exists(path.path_join("mod.gd")):
		return _fail("Expected a compatibility manifest without mod.gd.")
	var file := FileAccess.open(path.path_join(descriptor), FileAccess.READ)
	if file == null or file.get_length() > MAX_METADATA:
		return _fail("Unreadable or oversized " + descriptor)
	var result := _parse(stem, descriptor, file.get_buffer(file.get_length()))
	if !result.ok:
		return result
	var script := FileAccess.open(path.path_join(result.entry), FileAccess.READ)
	if script == null or script.get_length() == 0:
		return _fail("Missing or empty script: " + result.entry)
	return result

static func _json(source: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(source) != OK or !(json.data is Dictionary):
		return _fail("Expected a JSON object in the mod manifest.")
	for key in ["requires", "dependencies"]:
		var required = json.data.get(key, [])
		if !(required is Array) or !required.is_empty():
			return _fail("This mod requires other packages. Choose a standalone mod.")
	return {"ok": true, "manifest": json.data}

static func _parse(stem: String, descriptor: String, bytes: PackedByteArray) -> Dictionary:
	if !Packages.safe(stem) or !IDs.valid_id("user_" + stem) or stem.to_lower() in LOADERS:
		return _fail("Invalid or reserved mod folder name.")
	var source := bytes.get_string_from_utf8().trim_prefix("\uFEFF")
	var manifest: Dictionary
	if descriptor == "autoload.txt":
		var declaration := RegEx.new()
		declaration.compile(r'^\s*\[autoload\]\s+([A-Za-z_][A-Za-z_0-9]*)\s*=\s*"\*(res://[^"\r\n]+)"\s*$')
		var line := declaration.search(source)
		if line == null:
			return _fail("Expected [autoload] and one named *res:// script in autoload.txt.")
		var id := line.get_string(1)
		manifest = {"id": id, "name": id, "autoloads": [{"name": id, "path": line.get_string(2)}]}
	else:
		var parsed := _json(source)
		if !parsed.ok:
			return parsed
		manifest = parsed.manifest
	return _validate(stem, manifest)

static func _validate(stem: String, manifest: Dictionary) -> Dictionary:
	for key in ["id", "name", "author", "game_version", "version"]:
		var value = manifest.get(key, "")
		var limit := 128 if key == "version" else 64
		if !(value is String) or value.length() > limit or value.strip_escapes() != value:
			return _fail("Invalid mod metadata: " + key)
	if !IDs.valid_id(manifest.get("id", "")) or manifest.id.to_lower() in LOADERS:
		return _fail("Invalid or reserved mod id.")
	if manifest.get("name", manifest.id).strip_edges().is_empty():
		return _fail("The mod name is empty.")
	var description = manifest.get("description", "")
	if !(description is String) or description.length() > 4096:
		return _fail("Invalid mod description.")
	if manifest.has("version") and IDs.parse_version(manifest.version).is_empty():
		return _fail("Invalid mod version.")
	if manifest.has("entry") == manifest.has("autoloads"):
		return _fail("Declare either entry or one autoload in mod.json.")
	var kind := "entry"
	var node_name: String = manifest.id
	var entry = manifest.get("entry")
	if manifest.has("autoloads"):
		kind = "autoload"
		var items = manifest.autoloads
		if !(items is Array) or items.size() != 1 or !(items[0] is Dictionary):
			return _fail("Only one autoload is supported.")
		var prefix := "res://mods/" + stem + "/"
		if !(items[0].get("name") is String) or !(items[0].get("path") is String) or !items[0].path.begins_with(prefix):
			return _fail("The autoload must point inside " + prefix)
		node_name = items[0].name
		entry = items[0].path.trim_prefix(prefix)
		if !node_name.is_valid_ascii_identifier() or ProjectSettings.has_setting("autoload/" + node_name):
			return _fail("Invalid or conflicting autoload name.")
	if !IDs.valid_id(node_name) or node_name.contains(".") or node_name.to_lower() in LOADERS:
		return _fail("Invalid or reserved node name.")
	if !(entry is String) or !Packages.safe(entry) or !entry.ends_with(".gd") or entry.to_lower() == "mod.gd":
		return _fail("Expected a relative .gd entry inside the mod folder.")
	return {"ok": true, "error": "", "kind": kind, "entry": entry, "node_name": node_name, "manifest": manifest}
