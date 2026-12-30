extends RefCounted
## Optional ModNet compatibility requirements. Legacy peers remain usable unless a
## mod explicitly requires a version, API level, or capability they cannot prove.

const MAX_ENTRIES: int = 64
const MAX_NAME_LENGTH: int = 96
const MAX_RANGE_LENGTH: int = 192

static func valid_name(value: String, limit: int = MAX_NAME_LENGTH) -> bool:
	if value.is_empty() or value.length() > limit:
		return false
	for character in value:
		if !(character >= "a" and character <= "z") and !(character >= "A" and character <= "Z") and !(character >= "0" and character <= "9") and !character in ["_", "-", ".", ":"]:
			return false
	return true

static func normalize(value: Dictionary) -> Dictionary:
	for key in value:
		if !key in ["mods", "min_api", "capabilities"]:
			return {"ok": false, "error": "unknown compatibility field"}
	var mods = value.get("mods", {})
	var capabilities = value.get("capabilities", [])
	var minimum = value.get("min_api", 0)
	if !(mods is Dictionary) or mods.size() > MAX_ENTRIES or !(capabilities is Array) or capabilities.size() > MAX_ENTRIES:
		return {"ok": false, "error": "compatibility entry limit or type"}
	if !(minimum is int) or minimum < 0 or minimum > 1000000:
		return {"ok": false, "error": "invalid minimum API version"}
	var clean_mods: Dictionary = {}
	for mod_id in mods:
		if !(mod_id is String) or !valid_name(mod_id) or !(mods[mod_id] is String) or str(mods[mod_id]).length() > MAX_RANGE_LENGTH:
			return {"ok": false, "error": "invalid required mod or version range"}
		if !preload("res://mods/core/dependencies.gd").validate_range(mods[mod_id]):
			return {"ok": false, "error": "invalid version range"}
		clean_mods[mod_id] = str(mods[mod_id]).strip_edges()
	var clean_caps: Array = []
	for capability in capabilities:
		if !(capability is String) or !valid_name(capability, 64):
			return {"ok": false, "error": "invalid required capability"}
		if !clean_caps.has(capability):
			clean_caps.append(capability)
	clean_caps.sort()
	return {"ok": true, "error": "", "requirements": {"mods": clean_mods, "min_api": minimum, "capabilities": clean_caps}}

static func metadata(value, advertised_mods: Array) -> Dictionary:
	if value == null:
		return {"ok": true, "legacy": true, "api": 0, "versions": {}}
	if !(value is Dictionary) or value.size() > 2:
		return {"ok": false, "error": "invalid compatibility metadata"}
	var api = value.get("api", 0)
	var versions = value.get("versions", {})
	if !(api is int) or api < 0 or api > 1000000 or !(versions is Dictionary) or versions.size() > MAX_ENTRIES:
		return {"ok": false, "error": "invalid compatibility API or versions"}
	var clean_versions: Dictionary = {}
	for mod_id in versions:
		if !(mod_id is String) or !valid_name(mod_id) or !advertised_mods.has(mod_id) or !(versions[mod_id] is String) or str(versions[mod_id]).length() > 96:
			return {"ok": false, "error": "invalid compatibility mod version"}
		clean_versions[mod_id] = versions[mod_id]
	return {"ok": true, "legacy": false, "api": api, "versions": clean_versions}

static func evaluate(requirements: Dictionary, advertised_mods: Array, capabilities: Array, descriptor: Dictionary, satisfies: Callable = Callable()) -> Dictionary:
	var normalized: Dictionary = normalize(requirements)
	if !normalized.get("ok", false):
		return {"compatible": false, "legacy": descriptor.get("legacy", true), "reasons": [normalized.get("error", "invalid requirements")], "missing_mods": [], "version_mismatches": [], "missing_capabilities": []}
	var req: Dictionary = normalized["requirements"]
	var reasons: Array = []
	var missing_mods: Array = []
	var version_mismatches: Array = []
	var missing_caps: Array = []
	var versions: Dictionary = descriptor.get("versions", {})
	for mod_id in req["mods"]:
		var range_text: String = str(req["mods"][mod_id])
		if !advertised_mods.has(mod_id):
			missing_mods.append(mod_id)
			reasons.append("missing required mod '%s'" % mod_id)
		elif !range_text in ["", "*"]:
			var version: String = str(versions.get(mod_id, ""))
			if version.is_empty() or !satisfies.is_valid() or !bool(satisfies.call(version, range_text)):
				version_mismatches.append({"mod_id": mod_id, "required": range_text, "actual": version})
				reasons.append("mod '%s' requires %s, peer advertises %s" % [mod_id, range_text, version if !version.is_empty() else "no version"])
	if int(descriptor.get("api", 0)) < int(req["min_api"]):
		reasons.append("requires API %d, peer advertises %d" % [req["min_api"], int(descriptor.get("api", 0))])
	for capability in req["capabilities"]:
		if !capabilities.has(capability):
			missing_caps.append(capability)
			reasons.append("missing required capability '%s'" % capability)
	return {"compatible": reasons.is_empty(), "legacy": descriptor.get("legacy", true), "reasons": reasons, "missing_mods": missing_mods, "version_mismatches": version_mismatches, "missing_capabilities": missing_caps}
