extends RefCounted
## Namespaced JSON documents with versioned migrations and recoverable atomic writes.
## Stores JSON values only. Mod scripts already execute with local process access.

const FORMAT_VERSION: int = 1
const MAX_BYTES: int = 1048576
const MAX_DEPTH: int = 24
const MAX_VALUES: int = 10000
const MAX_SCHEMA_VERSION: int = 1000000
const DEFAULT_ROOT: String = "user://modloader_data"
const RESERVED_NAMES: Array[String] = ["con", "prn", "aux", "nul", "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9", "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9"]

var root_path: String = DEFAULT_ROOT

func _init(root: String = DEFAULT_ROOT) -> void:
	root_path = root.trim_suffix("/")

static func is_valid_name(value: String) -> bool:
	if value.is_empty() or value.length() > 96 or RESERVED_NAMES.has(value.to_lower()):
		return false
	for index in value.length():
		var code: int = value.unicode_at(index)
		if !(code >= 97 and code <= 122) and !(code >= 48 and code <= 57) and code != 95 and code != 45:
			return false
	return true

func get_document_path(owner: String, slot: String) -> String:
	if !is_valid_name(owner) or !is_valid_name(slot) or root_path.is_empty():
		return ""
	return root_path.path_join(owner).path_join(slot + ".json")

func read_data(owner: String, slot: String, target_version: int = 0, migrations: Dictionary = {}) -> Dictionary:
	var path: String = get_document_path(owner, slot)
	if path.is_empty():
		return _failure("Invalid document namespace")
	if target_version < 0 or target_version > MAX_SCHEMA_VERSION:
		return _failure("Invalid target schema version")
	var found: bool = false
	var selected: Dictionary = {}
	var source: String = ""
	# A completed pending write survives an interrupted final rename.
	for candidate in [path, path + ".tmp", path + ".bak"]:
		if !FileAccess.file_exists(candidate):
			continue
		found = true
		var result: Dictionary = _read_candidate(candidate, owner, slot)
		if bool(result.get("ok", false)):
			selected = result
			source = candidate
			break
	if selected.is_empty():
		if found:
			return _failure("Document and recovery copies are unreadable", true)
		return {"ok": true, "data": {}, "version": maxi(target_version, 1), "found": false, "recovered": false, "migrated": false, "error": ""}
	var version: int = int(selected.version)
	var data: Dictionary = selected.data.duplicate(true)
	if target_version > 0 and version > target_version:
		return _failure("Stored schema is newer than the requested schema", true)
	var migrated: bool = false
	# Every step is checked before any file is changed.
	for next_version in range(version + 1, target_version + 1):
		var callback = migrations.get(next_version, migrations.get(str(next_version)))
		if !(callback is Callable) or !callback.is_valid():
			return _failure("Missing migration to schema %d" % next_version, true)
		var updated = callback.call(data.duplicate(true))
		if !(updated is Dictionary) or !_valid_json(updated, 0, [0]):
			return _failure("Migration to schema %d returned invalid data" % next_version, true)
		data = updated.duplicate(true)
		version = next_version
		migrated = true
	var recovered: bool = source != path
	var repair_error: String = ""
	if migrated or recovered:
		var write_result: Dictionary = write_data(owner, slot, data, version)
		if !bool(write_result.get("ok", false)):
			if migrated:
				return _failure("Could not persist migrated data. " + str(write_result.get("error", "")), true)
			repair_error = str(write_result.get("error", ""))
	return {"ok": true, "data": data, "version": version, "found": true, "recovered": recovered, "migrated": migrated, "source": source, "repair_error": repair_error, "error": ""}

func write_data(owner: String, slot: String, data: Dictionary, version: int = 1) -> Dictionary:
	var path: String = get_document_path(owner, slot)
	if path.is_empty():
		return _failure("Invalid document namespace")
	if version < 1 or version > MAX_SCHEMA_VERSION:
		return _failure("Invalid schema version")
	if !_valid_json(data, 0, [0]):
		return _failure("Data must contain bounded finite JSON values")
	var envelope: Dictionary = {"format": FORMAT_VERSION, "owner": owner, "slot": slot, "version": version, "data": data}
	var text: String = JSON.stringify(envelope, "", true, true)
	if text.to_utf8_buffer().size() > MAX_BYTES:
		return _failure("Document exceeds the storage size limit")
	var absolute: String = ProjectSettings.globalize_path(path)
	var temp: String = absolute + ".tmp"
	var backup: String = absolute + ".bak"
	var error: int = DirAccess.make_dir_recursive_absolute(absolute.get_base_dir())
	if error != OK:
		return _failure("Could not create data directory. " + error_string(error))
	var file: FileAccess = FileAccess.open(temp, FileAccess.WRITE)
	if file == null:
		return _failure("Could not open pending data file. " + error_string(FileAccess.get_open_error()))
	file.store_string(text)
	file.flush()
	error = file.get_error()
	file.close()
	if error != OK or !bool(_read_candidate(temp, owner, slot).get("ok", false)):
		return _failure("Could not verify pending data file")
	if FileAccess.file_exists(absolute):
		if bool(_read_candidate(absolute, owner, slot).get("ok", false)):
			if FileAccess.file_exists(backup):
				error = DirAccess.remove_absolute(backup)
				if error != OK:
					return _failure("Could not rotate previous backup. " + error_string(error))
			error = DirAccess.rename_absolute(absolute, backup)
		else:
			# Preserve a valid backup when the current file is corrupt.
			error = DirAccess.remove_absolute(absolute)
		if error != OK:
			return _failure("Could not rotate current data file. " + error_string(error))
	error = DirAccess.rename_absolute(temp, absolute)
	if error != OK:
		# Both the completed pending write and previous backup remain readable.
		return _failure("Could not commit data file. " + error_string(error))
	return {"ok": true, "version": version, "bytes": text.to_utf8_buffer().size(), "error": ""}

func delete_data(owner: String, slot: String) -> Dictionary:
	var path: String = get_document_path(owner, slot)
	if path.is_empty():
		return _failure("Invalid document namespace")
	var errors: Array[String] = []
	for candidate in [path, path + ".tmp", path + ".bak"]:
		if FileAccess.file_exists(candidate):
			var error: int = DirAccess.remove_absolute(ProjectSettings.globalize_path(candidate))
			if error != OK:
				errors.append(error_string(error))
	return {"ok": errors.is_empty(), "error": ". ".join(errors)}

func list_data(owner: String) -> Array[String]:
	var names: Array[String] = []
	if !is_valid_name(owner):
		return names
	var directory: DirAccess = DirAccess.open(root_path.path_join(owner))
	if directory == null:
		return names
	for entry in directory.get_files():
		var slot: String = ""
		if entry.ends_with(".json"):
			slot = entry.trim_suffix(".json")
		elif entry.ends_with(".json.tmp"):
			slot = entry.trim_suffix(".json.tmp")
		elif entry.ends_with(".json.bak"):
			slot = entry.trim_suffix(".json.bak")
		if is_valid_name(slot) and !names.has(slot):
			names.append(slot)
	names.sort()
	return names

func _read_candidate(path: String, owner: String, slot: String) -> Dictionary:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return _failure("Cannot read data file", true)
	if file.get_length() > MAX_BYTES:
		file.close()
		return _failure("Stored document exceeds the size limit", true)
	var text: String = file.get_as_text()
	file.close()
	var parser: JSON = JSON.new()
	if parser.parse(text) != OK or !(parser.data is Dictionary):
		return _failure("Invalid JSON document", true)
	var envelope: Dictionary = parser.data
	var version = envelope.get("version")
	if envelope.get("format") != FORMAT_VERSION or envelope.get("owner") != owner or envelope.get("slot") != slot:
		return _failure("Document namespace or format does not match", true)
	if !(version is int or version is float):
		return _failure("Invalid stored schema version", true)
	if !is_finite(float(version)) or float(version) != floor(float(version)) or version < 1 or version > MAX_SCHEMA_VERSION:
		return _failure("Invalid stored schema version", true)
	if !(envelope.get("data") is Dictionary) or !_valid_json(envelope.data, 0, [0]):
		return _failure("Invalid stored data", true)
	return {"ok": true, "version": int(version), "data": envelope.data}

func _valid_json(value, depth: int, budget: Array) -> bool:
	budget[0] += 1
	if depth > MAX_DEPTH or budget[0] > MAX_VALUES:
		return false
	if value == null or value is bool:
		return true
	if value is int:
		# JSON numbers must survive a double-precision decoder without rounding.
		return value >= -9007199254740991 and value <= 9007199254740991
	if value is float:
		return is_finite(value)
	if value is String:
		return value.length() <= MAX_BYTES
	if value is Array:
		for item in value:
			if !_valid_json(item, depth + 1, budget):
				return false
		return true
	if value is Dictionary:
		for key in value:
			if !(key is String) or key.length() > 4096 or !_valid_json(value[key], depth + 1, budget):
				return false
		return true
	return false

func _failure(message: String, found: bool = false) -> Dictionary:
	return {"ok": false, "data": {}, "version": 0, "found": found, "recovered": false, "migrated": false, "error": message}
