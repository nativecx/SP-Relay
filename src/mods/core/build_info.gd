extends RefCounted

const RELAY := "1.0.1"
const GAME := "1.0.10"
const Versions = preload("res://mods/core/dependencies.gd")

static func detected_game() -> String:
	var value = ProjectSettings.get_setting("application/config/version", "")
	return game_version(value)

static func game_version(value) -> String:
	if !(value is String): return "unknown"
	var version: String = value.strip_edges().trim_prefix("v")
	var parsed := Versions.parse_version(version)
	if parsed.is_empty() or parsed.precision != 3 or version != "%d.%d.%d" % parsed.parts:
		return "unknown"
	return version

static func warning(version: String) -> String:
	if version == GAME: return ""
	if version == "unknown": return "Game version unknown. Relay supports %s." % GAME
	return "Game %s detected. Relay supports %s." % [version, GAME]
