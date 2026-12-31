extends RefCounted

const Config = preload("res://mods/core/loader_config.gd")

static func run() -> Array:
	var results := []
	var check := func(label, ok): results.append({"name": "config " + label, "passed": ok})
	var path := "user://settings_%d.cfg" % Time.get_ticks_usec()
	var cfg := Config.new(path)
	var settings := {"quick_panel_key": KEY_F12, "panic_key": KEY_F12, "debug_console_key": KEY_F9, "check_updates": 1}
	Config.sanitize(settings)
	check.call("resolves chained key collisions", settings.quick_panel_key == KEY_F12 and settings.panic_key != KEY_F12 and settings.debug_console_key != KEY_F12 and settings.panic_key != settings.debug_console_key)
	check.call("numeric opt-in is rejected", is_same(settings.check_updates, false))
	var profile := {"values": {"demo": {"accent": Color.RED}}}
	var sections := {"enabled": {"demo": false, "wrong": "false"}, "profiles": {"partial": profile, "bad": {"enabled": []}, "bad_flag": {"enabled": {"demo": "true"}}, "bad_values": {"values": {"demo": 1}}}}
	check.call("writes schema one", cfg.write_settings(sections) == OK and cfg.read_settings().is_empty())
	var profiles := {}
	var enabled := {}
	cfg.populate("profiles", profiles)
	cfg.populate("enabled", enabled)
	check.call("only valid partial profiles and typed colors roundtrip", profiles == {"partial": profile})
	check.call("malformed enabled flags are ignored", enabled == {"demo": false})
	cfg.set_value("meta", "version", Config.VERSION + 1)
	cfg.save(path)
	var saved := FileAccess.get_file_as_string(path)
	check.call("newer schema stays untouched", !cfg.read_settings().is_empty() and cfg.read_only and cfg.write_settings({}) != OK and FileAccess.get_file_as_string(path) == saved)
	DirAccess.rename_absolute(ProjectSettings.globalize_path(path), ProjectSettings.globalize_path(path + ".bak"))
	check.call("missing primary starts fresh", cfg.read_settings().is_empty() and !cfg.read_only and cfg.get_sections().is_empty())
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path + ".bak"))
	return results
