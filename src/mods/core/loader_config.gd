extends ConfigFile
## Keep Godot variants (including colors and keycodes) across config and profile saves.

const VERSION := 1
const DEFAULT_SETTINGS := {"quick_panel_key": KEY_F9, "auto_modded_tag": true, "panic_key": KEY_F12,
	"auto_disable_online_unsafe": true, "debug_console_key": KEY_F2, "check_updates": false}

var read_only := false
var _path: String
var _rotate := false

func _init(path: String) -> void:
	_path = ProjectSettings.globalize_path(path)

func read_settings() -> String:
	clear()
	_rotate = false
	read_only = false
	var err := self.load(_path)
	if err == ERR_FILE_NOT_FOUND:
		return ""
	_rotate = err == OK
	if !_rotate:
		clear()
		if self.load(_path + ".bak") != OK:
			clear()
			return "Cannot read modloader.cfg or its backup. Using defaults."
	# Schema zero has the same layout as version one.
	var version = get_value("meta", "version", 0)
	if !(version is int) or version < 0 or version > VERSION:
		read_only = true
		clear()
		return "Unsupported modloader.cfg version. Settings will remain unchanged on disk."
	if !_rotate:
		# A restored backup may predate a decision to turn update checks off.
		set_value("loader", "check_updates", false)
		return "Restored settings from modloader.cfg.bak. Update checks are off."
	return ""

func populate(section: String, target: Dictionary) -> void:
	if !has_section(section): return
	for key in get_section_keys(section):
		var value = get_value(section, key)
		match section:
			"mod_versions":
				if !(value is int) or value < 0: continue
			"user_order":
				if !key.begins_with("user_") or !(value is int) or abs(value) > 99: continue
			"enabled":
				if !(value is bool): continue
			"values", "mod_settings":
				if !(value is Dictionary): continue
			"profiles":
				if !valid_profile(value): continue
		target[key] = value

static func valid_profile(profile) -> bool:
	if !(profile is Dictionary): return false
	var enabled = profile.get("enabled", {})
	var values = profile.get("values", {})
	if !(enabled is Dictionary) or !(values is Dictionary): return false
	for id in enabled:
		if !(id is String) or !(enabled[id] is bool): return false
	for id in values:
		if !(id is String) or !(values[id] is Dictionary): return false
	return true

static func sanitize(settings: Dictionary) -> void:
	settings.check_updates = is_same(settings.get("check_updates"), true)
	for key in ["auto_modded_tag", "auto_disable_online_unsafe"]:
		var value = settings.get(key)
		if value is int or value is float:
			settings[key] = value != 0
		elif !(value is bool):
			settings[key] = DEFAULT_SETTINGS[key]
	var used := []
	for key in ["quick_panel_key", "panic_key", "debug_console_key"]:
		var code = settings.get(key)
		if !(code is int) or code <= KEY_NONE or used.has(code):
			for fallback in [DEFAULT_SETTINGS[key], KEY_F9, KEY_F12, KEY_F2]:
				if !used.has(fallback):
					code = fallback
					break
		settings[key] = code
		used.append(code)

func write_settings(sections: Dictionary) -> Error:
	if read_only: return ERR_UNAVAILABLE
	clear()
	set_value("meta", "version", VERSION)
	for section in sections:
		for key in sections[section]:
			set_value(section, key, sections[section][key])
	var temp := _path + ".tmp"
	var err := save(temp)
	if err != OK: return err
	# Only a primary that loaded successfully can replace the known-good backup.
	if _rotate and FileAccess.file_exists(_path):
		err = DirAccess.copy_absolute(_path, _path + ".bak")
		if err != OK: return err
	err = DirAccess.rename_absolute(temp, _path)
	if err == OK: _rotate = true
	return err
