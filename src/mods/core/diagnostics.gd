extends RefCounted
## Build a local support report from selected fields. Debug snapshots, logs and
## free-form messages may include paths, player details or private mod settings.

const IDs = preload("res://mods/core/dependencies.gd")
const BuildInfo = preload("res://mods/core/build_info.gd")
const REASONS := {
	"duplicate mod identifier": "duplicate mod ID",
	"Invalid mod ID": "invalid mod ID",
	"Script failed to load": "script load failed",
	"Expected a ModBase script": "missing ModBase interface",
	"missing mod.gd": "missing mod.gd",
	"invalid or missing": "missing or invalid pack asset",
	"invalid or duplicate id": "invalid or duplicate pack ID",
	"oversized": "oversized manifest",
	"invalid items.json": "invalid item manifest",
	"invalid characters.json": "invalid character manifest",
	"invalid mod version": "invalid mod version",
	"depends on itself": "dependency cycle",
	"missing dependency": "missing dependency",
	"dependency disabled": "disabled dependency",
	"dependency cycle": "dependency cycle",
	"dependency unavailable": "unavailable dependency",
	"dependency ": "check dependency versions",
	"conflicts with": "mod conflict",
	"needs ModLoader API": "requires newer API",
	"missing capability": "unsupported feature",
	"not online-safe": "offline only",
}

## Local messages can include detail that does not belong in the exported file.
static func load_failure(plan: Dictionary, id: String) -> String:
	if plan.kept_previous.has(id):
		return "%s kept its previous version. %s" % [id, plan.kept_previous[id]]
	return "%s skipped. %s" % [id, plan.rejected.get(id, "Check the mod files and choose Reload all.")]

static func _category(reason: String) -> String:
	for prefix in REASONS:
		if reason.begins_with(prefix): return REASONS[prefix]
	return "check mod package"

static func _safe_id(id: String) -> String:
	if id.length() > 40 or !IDs.valid_id(id) or id.contains("\n") or id.contains(".."):
		return "[hidden]"
	# User mod IDs derive from filenames, which can include account numbers.
	var digits := 0
	for ch in id:
		if ch >= "0" and ch <= "9": digits += 1
	return "[hidden]" if digits >= 8 else id

static func _version(value: String) -> String:
	var parsed := IDs.parse_version(value)
	if parsed.is_empty(): return "unknown"
	# Avoid long account-like numbers and free-form build suffixes.
	for part in parsed.parts:
		if part >= 10000000: return "unknown"
	return "%d.%d.%d" % parsed.parts

static func _report(loader: Node) -> String:
	var engine := Engine.get_version_info()
	var recovery: Dictionary = loader.get_recovery_status()
	var activity: Dictionary = loader.get_activity_counts()
	var plan: Dictionary = loader.get_dependency_plan()
	var rejected: Dictionary = plan.get("rejected", {})
	var previous: Dictionary = plan.get("kept_previous", {})
	var lines := PackedStringArray([
		"SP Relay %s | API %d" % [BuildInfo.RELAY, loader.get_api_version()],
		"Standard Procedures target: %s" % BuildInfo.GAME,
		"Detected game: %s" % _version(BuildInfo.detected_game()),
		"Godot %d.%d.%d" % [engine.major, engine.minor, engine.patch],
		"Safe mode: %s" % ("yes" if recovery.get("safe_mode", false) else "no"),
		"Recent activity: %d errors, %d warnings" % [activity.get("ERR", 0), activity.get("WARN", 0)],
		"Dependency plan errors: %d" % plan.get("errors", []).size(),
		"Mods: %d discovered, %d rejected" % [loader.mods.size(), rejected.size()],
		"",
	])
	for mod in loader.mods:
		var id: String = mod.mod_id
		var reason: String = loader.get_mod_reason(id)
		var status := "active" if loader.is_mod_enabled(id) else "disabled"
		if !reason.is_empty(): status = "blocked - " + _category(reason)
		if previous.has(id): status += " (kept previous - %s)" % _category(previous[id])
		lines.append("%s %s | %s" % [_safe_id(id), _version(mod.mod_version), status])
	for id in rejected:
		lines.append("%s | rejected - %s" % [_safe_id(id), _category(rejected[id])])
	return "\n".join(lines) + "\n"

static func export_report(loader: Node) -> Dictionary:
	if !is_instance_valid(loader):
		return {"ok": false, "path": "", "error": "Mod loader unavailable."}
	var text := _report(loader)
	var stamp := Time.get_datetime_string_from_system(true).replace(":", "-")
	var base := "user://SP-Relay-diagnostics-" + stamp
	var path := base + ".txt"
	var index := 1
	while FileAccess.file_exists(path):
		path = "%s-%d.txt" % [base, index]
		index += 1
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return {"ok": false, "path": "", "error": "Cannot create report. " + error_string(FileAccess.get_open_error())}
	file.store_string(text)
	file.flush()
	var error := file.get_error()
	file.close()
	if error != OK or FileAccess.get_file_as_string(path) != text:
		DirAccess.remove_absolute(path)
		return {"ok": false, "path": "", "error": "Cannot save report. Check free disk space."}
	return {"ok": true, "path": ProjectSettings.globalize_path(path), "error": ""}
