extends RefCounted
## Built-in debug console commands. The loader owns the live mod and command registries.

const Diagnostics = preload("res://mods/core/diagnostics.gd")

const HELP_TEXT := """commands:
  help                        this list
  status                      full debugger status (same as right pane)
  mods                        list mods (on/off, reason, control count)
  mods on|off <id>            toggle a mod (imported mods change on restart)
  mods reload [id|all]        hot-reload native mods from disk
  items                       list registered custom items (item packs)
  items spawn <key> [x y z]   spawn a custom item (default: in front of you)
  items remove <object_id>    remove a spawned item (synced)
  items validate [key]        check registered item scene + backing files
  items export <mod_id>       zip a mod pack to user://mod_exports/<mod_id>.zip
  chars                       list registered custom characters (whole GLB models)
  chars apply <key>           apply a custom character to your player (synced)
  chars clear                 restore your vanilla character
  chars validate [key]        check registered character models + bones
  get <mod_id> [key]          show stored control values
  set <mod_id> <key> <value>  set a control value (typed + clamped)
  events [clear]              event counters / reset them
  net                         ModNet state summary
  patches                     active autoload patches
  log [n]                     last n activity lines (default 30)
  clear                       clear the activity feed
  echo <text>                 print text back
  publish <topic> [payload]   publish on the inter-mod bus
  panic                       disable mods (restart to stop imported mods)
  profiles                    list saved profiles
  dump [name]                 write status + activity log to user://modloader_console_dump.txt"""

var _loader

func _init(loader) -> void:
	_loader = loader

func run(line: String) -> String:
	var raw := line.strip_edges()
	if raw.is_empty():
		return ""
	var ctx: Dictionary = _loader.run_hook("console_input", [raw])
	if bool(ctx.get("cancelled", false)):
		var result := str(ctx.result) if ctx.get("result") != null else ""
		if !result.is_empty():
			_loader.log_activity("CONSOLE", "> " + raw, true)
			_loader.log_activity("CONSOLE", result, false)
		return result
	var edited: Array = ctx.args
	if edited.is_empty() or !(edited[0] is String):
		return ""
	raw = edited[0].strip_edges()
	if raw.is_empty():
		return ""
	var parts := raw.split(" ", false)
	var cmd := parts[0].to_lower()
	if cmd != "clear":
		_loader.log_activity("CONSOLE", "> " + raw, true)
	var out: String = _execute(cmd, parts.slice(1), raw)
	if !out.is_empty():
		_loader.log_activity("CONSOLE", out, false)
	return out

func _execute(cmd: String, rest: PackedStringArray, raw: String) -> String:
	match cmd:
		"help":
			return _console_help_text()
		"status":
			return _loader.get_debug_status_text()
		"mods":
			return _cmd_mods(rest)
		"items":
			return _cmd_items(rest)
		"chars":
			return _cmd_chars(rest)
		"emotes":
			return _cmd_emotes(rest)
		"emote":
			return _cmd_emote(rest)
		"get":
			if rest.is_empty():
				return "usage: get <mod_id> [key]"
			return _cmd_get(rest[0], rest[1] if rest.size() >= 2 else "")
		"set":
			if rest.size() < 3:
				return "usage: set <mod_id> <key> <value>"
			# Split only the fixed fields so the value keeps its internal spacing.
			return _cmd_set(rest[0], rest[1], raw.split(" ", false, 3)[3])
		"events":
			if !rest.is_empty() and rest[0].to_lower() == "clear":
				_loader._event_counts.clear()
				return "event counters cleared"
			return "event counters:\n" + _format_event_counts()
		"net":
			return _cmd_net()
		"patches":
			var active_patches: Dictionary = _loader.get_active_patches()
			if active_patches.is_empty():
				return "no autoload patches active"
			var pbits := PackedStringArray()
			for k in active_patches.keys():
				pbits.append("/root/%s <- %s" % [str(k), str(active_patches[k])])
			return "\n".join(pbits)
		"log":
			var count: int = 30
			if !rest.is_empty() and rest[0].is_valid_int():
				count = clampi(int(rest[0]), 1, _loader.ACTIVITY_LIMIT)
			var entries: Array = _loader.get_activity_log(count)
			if entries.is_empty():
				return "(activity log is empty)"
			return _format_activity(entries)
		"clear":
			_loader.clear_activity_log()
			return ""
		"echo":
			var msg: String = raw.substr(4).strip_edges()
			return msg if !msg.is_empty() else "(echo: nothing to echo)"
		"publish":
			if rest.is_empty():
				return "usage: publish <topic> [payload]"
			var topic: String = rest[0]
			var payload := raw.split(" ", false, 2)[2].strip_edges() if rest.size() > 1 else ""
			var reached: int = _loader.publish(topic, null if payload.is_empty() else payload)
			return "published '%s' -> %d subscriber(s)" % [topic, reached]
		"panic":
			var n: int = _loader.trigger_panic()
			if _loader.mods.any(func(mod): return _is_imported(mod) and _loader.is_mod_enabled(mod.mod_id)):
				return "PANIC: disabled %d mod(s). Restart the game to stop imported mods." % n
			return "PANIC: disabled %d mod(s)" % n
		"profiles":
			var names: Array = _loader.get_profile_names()
			if names.is_empty():
				return "no profiles saved"
			return "profiles: " + ", ".join(PackedStringArray(names))
		"dump":
			var fname: String = "user://modloader_console_dump.txt"
			if !rest.is_empty():
				fname = "user://modloader_console_dump_%s.txt" % _loader._slug(rest[0])
			var ok: bool = _write_console_dump(fname)
			return ("dumped to %s" % ProjectSettings.globalize_path(fname)) if ok else ("dump failed (could not write %s)" % fname)
	# mod-defined commands (ModBase.register_console_command)
	if _loader._console_commands.has(cmd):
		var cdef: Dictionary = _loader._console_commands[cmd]
		if !_loader._mod_owner_active(str(cdef.get("owner", ""))):
			return "'%s' is unavailable (owning mod '%s' is disabled)" % [cmd, str(cdef.get("owner", ""))]
		var result = cdef.get("cb", Callable()).call(rest)
		return str(result) if result != null else ""
	return "unknown command '%s' - type help" % cmd

func _console_help_text() -> String:
	var commands: Array = _loader.get_console_commands()
	if commands.is_empty():
		return HELP_TEXT
	var lines := PackedStringArray([HELP_TEXT, "mod commands:"])
	for command in commands:
		lines.append("  %-27s %s%s" % [command.name, command.help, "" if command.active else "  (owner disabled)"])
	return "\n".join(lines)

func _validate_entries(rest: PackedStringArray, kind: String, registry: Callable, validate: Callable) -> String:
	var keys := PackedStringArray()
	if rest.size() >= 2:
		keys.append(rest[1])
	else:
		for entry in registry.call():
			keys.append(str(entry.get("key", "")))
	if keys.is_empty():
		return "(no emotes registered)" if kind == "emote" else "(no custom %ss registered)" % kind
	var lines := PackedStringArray()
	var failed := 0
	for key in keys:
		var result: Dictionary = validate.call(key)
		if result.get("ok", false):
			lines.append("OK   %s  hash=%s" % [key, str(result.get("hash", ""))])
		else:
			failed += 1
			lines.append("FAIL %s  %s" % [key, ", ".join(PackedStringArray(result.get("problems", [])))])
	return "validated %d %s(s), %d failed:\n%s" % [keys.size(), kind, failed, "\n".join(lines)]

func _cmd_items(rest: PackedStringArray) -> String:
	if rest.is_empty():
		var all_items: Array = _loader.get_registered_items()
		if all_items.is_empty():
			return "(no custom items registered)"
		var rows := PackedStringArray()
		for it in all_items:
			var sz = it.get("size", Vector3.ZERO)
			rows.append("%s  '%s'  owner=%s  hash=%s  size=%.2fx%.2fx%.2f" % [str(it.get("key", "")), str(it.get("name", "")), str(it.get("owner", "")), str(it.get("hash", "")), float(sz.x), float(sz.y), float(sz.z)])
		return "registered items (%d):\n%s" % [all_items.size(), "\n".join(rows)]
	var sub: String = rest[0].to_lower()
	if sub == "spawn":
		if rest.size() < 2:
			return "usage: items spawn <mod_id:item_id> [x y z]"
		var key: String = rest[1]
		var pos: Vector3 = _console_spawn_point()
		if rest.size() >= 5 and rest[2].is_valid_float() and rest[3].is_valid_float() and rest[4].is_valid_float():
			pos = Vector3(float(rest[2]), float(rest[3]), float(rest[4]))
		var oid: String = _loader.spawn_mod_item(key, pos, _camera_yaw())
		if oid.is_empty():
			return "could not spawn '%s' (unknown item or refused)" % key
		return "spawned '%s' as '%s' at %s" % [key, oid, str(pos)]
	if sub == "remove":
		if rest.size() < 2:
			return "usage: items remove <object_id>"
		var rid: String = rest[1]
		var modnet = _loader.get_node_or_null("/root/ModNet")
		var existed: bool = modnet != null and modnet.has_method("get_synced_object") and modnet.get_synced_object(rid) != null
		_loader.remove_mod_item(rid)
		return ("removed '%s'" % rid) if existed else ("no spawned object '%s'" % rid)
	if sub == "validate":
		return _validate_entries(rest, "item", _loader.get_registered_items, _loader.validate_mod_item)
	if sub == "export":
		if rest.size() < 2:
			return "usage: items export <mod_id> [dest.zip]"
		var res: Dictionary = _loader.export_mod_pack(rest[1], rest[2] if rest.size() >= 3 else "")
		if !bool(res.get("ok", false)):
			return "export failed: %s" % str(res.get("error", "unknown error"))
		return "exported %d file(s) to %s (%s)" % [int(res.get("files", 0)), str(res.get("path", "")), ProjectSettings.globalize_path(str(res.get("path", "")))]
	return "usage: items | items spawn <key> [x y z] | items remove <object_id> | items validate [key] | items export <mod_id> [dest.zip]"

func _cmd_chars(rest: PackedStringArray) -> String:
	if rest.is_empty():
		var all_chars: Array = _loader.get_registered_characters()
		if all_chars.is_empty():
			return "(no custom characters registered)"
		var active_key: String = _loader.get_active_character_key()
		var rows := PackedStringArray()
		for ch in all_chars:
			var sz = ch.get("size", Vector3.ZERO)
			rows.append("%s%s  '%s'  owner=%s  mode=%s  bone=%s  hash=%s  size=%.2fx%.2fx%.2f" % ["* " if str(ch.get("key", "")) == active_key else "  ", str(ch.get("key", "")), str(ch.get("name", "")), str(ch.get("owner", "")), str(ch.get("mode", "")), str(ch.get("attach_bone", "")), str(ch.get("hash", "")), float(sz.x), float(sz.y), float(sz.z)])
		return "registered characters (%d, * = active):\n%s" % [all_chars.size(), "\n".join(rows)]
	var sub: String = rest[0].to_lower()
	if sub == "validate":
		return _validate_entries(rest, "character", _loader.get_registered_characters, _loader.validate_mod_character)
	if sub == "apply":
		if rest.size() < 2:
			return "usage: chars apply <mod_id:char_id>"
		var key: String = rest[1]
		if _loader.apply_character(key, true):
			return "applied character '%s'" % key
		return "could not apply '%s' (unknown character or refused)" % key
	if sub == "clear":
		_loader.clear_character(true)
		return "character cleared"
	return "usage: chars | chars apply <key> | chars clear | chars validate [key]"

func _cmd_emotes(rest: PackedStringArray) -> String:
	if rest.is_empty():
		var all_e: Array = _loader.get_registered_emotes()
		if all_e.is_empty():
			return "(no emotes registered)"
		var active_e: String = _loader.get_active_emote_key()
		var rows_e := PackedStringArray()
		for em in all_e:
			rows_e.append("%s%s  '%s'  owner=%s  clip=%s  len=%.1fs  hash=%s" % ["* " if str(em.get("key", "")) == active_e else "  ", str(em.get("key", "")), str(em.get("name", "")), str(em.get("owner", "")), str(em.get("clip", "")), float(em.get("length", 0.0)), str(em.get("hash", ""))])
		return "registered emotes (%d, * = active):\n%s" % [all_e.size(), "\n".join(rows_e)]
	var sub: String = rest[0].to_lower()
	if sub == "validate":
		return _validate_entries(rest, "emote", _loader.get_registered_emotes, _loader.validate_mod_emote)
	if sub == "play":
		if rest.size() < 2:
			return "usage: emotes play <key>"
		var epkey: String = _resolve_emote_key(rest[1])
		if _loader.play_emote(epkey, true):
			return "playing emote '%s'" % epkey
		return "could not play '%s' (unknown emote or no live character)" % rest[1]
	if sub == "stop":
		_loader.stop_emote(true)
		return "emote stopped"
	return "usage: emotes | emotes play <key> | emotes stop | emotes validate [key]"

func _resolve_emote_key(raw_key: String) -> String:
	## Exact registry key, or a short emote id / name matching one registered emote.
	if _loader.MOD_EMOTES.has_key(raw_key):
		return raw_key
	var low: String = raw_key.to_lower()
	for em in _loader.get_registered_emotes():
		if str(em.get("emote_id", "")).to_lower() == low or str(em.get("name", "")).to_lower() == low:
			return str(em.get("key", ""))
	return raw_key

func _cmd_emote(rest: PackedStringArray) -> String:
	if rest.is_empty() or rest[0].to_lower() == "stop" or (rest[0].to_lower() == "play" and rest.size() >= 2):
		return _cmd_emotes(rest)
	return _cmd_emotes(PackedStringArray(["play", rest[0]]))

func _camera_yaw() -> float:
	var cam: Camera3D = _loader.get_viewport().get_camera_3d() if _loader.is_inside_tree() else null
	return cam.global_rotation.y if cam != null and is_instance_valid(cam) else 0.0

func _console_spawn_point() -> Vector3:
	var globals = _loader.get_node_or_null("/root/Globals")
	var network = _loader.get_node_or_null("/root/Network")
	if globals != null and network != null and is_instance_valid(globals.main) and globals.main.world != null:
		var human = globals.get_human_by_id(network.steam_id)
		if human != null and is_instance_valid(human):
			return human.global_position + Vector3(0.0, 1.1, 0.0) - human.global_transform.basis.z * 1.3
		var player = globals.get_player_by_id(network.steam_id)
		if player != null and player.camera != null and is_instance_valid(player.camera):
			return player.camera.global_position - player.camera.global_transform.basis.z * 1.4
	return Vector3.ZERO

static func _is_imported(mod) -> bool:
	return mod is Node and mod.has_method("_start_compat")

func _next_launch(id: String) -> String:
	return "next launch: %s" % ("on" if _loader.mod_enabled.get(id, false) else "off")

func _cmd_mods(rest: PackedStringArray) -> String:
	if !rest.is_empty():
		var sub := rest[0].to_lower()
		if sub == "on" or sub == "off":
			if rest.size() < 2:
				return "usage: mods on|off <id>"
			return _cmd_mods_toggle(rest[1], sub == "on")
		if sub == "reload":
			if rest.size() < 2 or rest[1].to_lower() == "all":
				_loader.reload_mods()
				if _loader.mods.any(_is_imported):
					return "reloaded native mods. Restart the game to reload imported mods."
				return "reloaded all mods (%d)" % _loader.mods.size()
			if _is_imported(_loader.get_mod(rest[1])):
				return "Restart the game to reload '%s'." % rest[1]
			if _loader.reload_mod(rest[1]):
				return "reloaded mod '%s'" % rest[1]
			return Diagnostics.load_failure(_loader.get_dependency_plan(), rest[1])
		return "usage: mods | mods on|off <id> | mods reload [id|all]"
	var plan: Dictionary = _loader.get_dependency_plan()
	var lines := PackedStringArray()
	for mod in _loader.mods:
		var id: String = mod.mod_id
		var state: String = "ON " if _loader.is_mod_enabled(id) else "off"
		var reason: String = _loader.get_mod_reason(id)
		var ctrl_n: int = _loader.mod_controls.get(id, []).size()
		var line: String = "[%s] %s v%s (%s) controls=%d" % [state, id, str(mod.mod_version), str(mod.mod_name), ctrl_n]
		if _is_imported(mod):
			line += "  " + _next_launch(id)
		if !reason.is_empty():
			line += "  reason: " + reason
		lines.append(line)
	for id in plan.kept_previous: lines.append(Diagnostics.load_failure(plan, id))
	for id in plan.rejected: lines.append(Diagnostics.load_failure(plan, id))
	return "(no mods loaded)" if lines.is_empty() else "\n".join(lines)

func _cmd_mods_toggle(id: String, want: bool) -> String:
	var mod = _loader.get_mod(id)
	if mod == null:
		return "unknown mod '%s'" % id
	if _is_imported(mod):
		_loader.set_mod_enabled(id, want)
		return "'%s' currently %s, %s" % [id, "on" if _loader.is_mod_enabled(id) else "off", _next_launch(id)]
	if want and _loader.is_mod_enabled(id):
		return "'%s' is already enabled" % id
	if !want and !_loader.is_mod_enabled(id):
		return "'%s' is already disabled" % id
	_loader.set_mod_enabled(id, want)
	if want and !_loader.is_mod_enabled(id):
		return "could not enable '%s': %s" % [id, _loader.get_mod_reason(id)]
	return "'%s' %s" % [id, "enabled" if _loader.is_mod_enabled(id) else "disabled"]

func _cmd_get(mod_id: String, key: String) -> String:
	var mod = _loader.get_mod(mod_id)
	if mod == null:
		return "unknown mod '%s'" % mod_id
	var state: Dictionary = _loader.mod_states.get(mod_id, {})
	if !key.is_empty():
		var def: Dictionary = _loader.find_control_def(mod_id, key)
		if def.is_empty():
			return "no control '%s' on '%s'" % [key, mod_id]
		var val = state.get(key, def.get("default"))
		return "%s.%s = %s (type=%s default=%s)" % [mod_id, key, _loader._compact_value(val), str(def.get("type", "?")), _loader._compact_value(def.get("default"))]
	var lines := PackedStringArray()
	lines.append("%s v%s (%s) active=%s" % [mod_id, str(mod.mod_version), str(mod.mod_name), str(_loader.is_mod_enabled(mod_id))])
	if _is_imported(mod):
		lines.append("  " + _next_launch(mod_id))
	for def2 in _loader.mod_controls.get(mod_id, []):
		var d: Dictionary = def2
		var k: String = str(d.get("key", ""))
		var t: String = str(d.get("type", ""))
		if t == "button":
			lines.append("  [button] %s" % str(d.get("label", k)))
		elif t in _loader.CONTROL_VALUE_TYPES:
			lines.append("  %s = %s (default %s, type %s)" % [k, _loader._compact_value(state.get(k, d.get("default"))), _loader._compact_value(d.get("default")), t])
	var settings: Dictionary = _loader.mod_settings.get(mod_id, {})
	for sk in settings.keys():
		lines.append("  setting %s = %s" % [str(sk), _loader._compact_value(settings[sk])])
	return "\n".join(lines)

func _cmd_set(mod_id: String, key: String, raw_value: String) -> String:
	if _loader.get_mod(mod_id) == null:
		return "unknown mod '%s'" % mod_id
	var def: Dictionary = _loader.find_control_def(mod_id, key)
	if def.is_empty():
		return "no control '%s' on '%s'" % [key, mod_id]
	var raw: String = raw_value.strip_edges()
	var type: String = str(def.get("type", ""))
	var value = raw
	if type == "toggle":
		var low: String = raw.to_lower()
		if low in ["true", "1", "on", "yes"]:
			value = true
		elif low in ["false", "0", "off", "no"]:
			value = false
		else:
			return "toggle expects true/false"
	elif type == "choice" and !raw.is_valid_int():
		var opts = def.get("options", [])
		var found: int = -1
		if opts is Array:
			for i in opts.size():
				if str(opts[i]).to_lower() == raw.to_lower():
					found = i
					break
		if found < 0:
			return "choice expects index 0..%d or option text; options=%s" % [maxi(0, opts.size() - 1) if opts is Array else 0, str(opts)]
		value = found
	elif type == "slider" and !raw.is_valid_float():
		return "slider expects a number"
	elif type == "keybind":
		var kc: int = OS.find_keycode_from_string(raw)
		if kc == KEY_NONE and !raw.is_valid_int():
			return "keybind expects a key name (e.g. F8) or keycode int"
		value = kc if kc != KEY_NONE else int(raw)
	_loader.set_value(mod_id, key, value)
	var stored = _loader.mod_states.get(mod_id, {}).get(key, value)
	return "%s.%s = %s" % [mod_id, key, _loader._compact_value(stored)]

func _format_event_counts() -> String:
	var counts: Dictionary = _loader.get_event_counts()
	if counts.is_empty():
		return "(no events emitted yet)"
	var keys: Array = counts.keys()
	keys.sort()
	var bits := PackedStringArray()
	for k in keys:
		bits.append("%s x%d" % [str(k), int(counts[k])])
	return "\n".join(bits)

func _cmd_net() -> String:
	var modnet = _loader.get_node_or_null("/root/ModNet")
	if modnet == null:
		return "ModNet autoload not present"
	var lines := PackedStringArray()
	var synced: Array = modnet.get_synced_peers() if modnet.has_method("get_synced_peers") else []
	var peers: Array = modnet.get_peer_list() if modnet.has_method("get_peer_list") else []
	lines.append("session: %s | test_mode: %s" % ["active" if bool(modnet.get("_had_session")) else "idle", str(bool(modnet.get("_test_mode")))])
	lines.append("synced peers: %s" % (str(synced) if !synced.is_empty() else "none"))
	for pr in peers:
		var pd: Dictionary = pr
		lines.append("  peer %d: %s | mods=%s | caps=%s" % [int(pd.get("id", 0)), "synced" if bool(pd.get("synced", false)) else "pending", str(pd.get("mods", [])), str(pd.get("caps", []))])
	var cmds = modnet.get("_commands")
	if cmds is Dictionary and !cmds.is_empty():
		var ckeys: Array = cmds.keys()
		ckeys.sort()
		lines.append("commands: " + ", ".join(PackedStringArray(ckeys)))
	var chans = modnet.get("_channels")
	if chans is Dictionary and !chans.is_empty():
		lines.append("channels: " + ", ".join(PackedStringArray(chans.keys())))
	var prov = modnet.get("_snapshot_providers")
	var cons = modnet.get("_snapshot_consumers")
	var seen = modnet.get("_seen_order")
	var rejected = modnet.get("_rejected_commands")
	lines.append("snapshots: %d provider(s), %d consumer key(s)" % [prov.size() if prov is Dictionary else 0, cons.size() if cons is Dictionary else 0])
	lines.append("seen messages: %d | rejected commands: %d" % [seen.size() if seen is Array else 0, int(rejected) if rejected != null else 0])
	return "\n".join(lines)

func _format_activity(entries: Array) -> String:
	var lines := PackedStringArray()
	for entry in entries:
		lines.append("%s %-8s %s" % [str(entry.get("time", "")), str(entry.get("cat", "")), str(entry.get("text", ""))])
	return "\n".join(lines)

func _write_console_dump(path: String) -> bool:
	var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_line("ModLoader console dump - %s" % Time.get_datetime_string_from_system())
	f.store_line("")
	f.store_line(_loader.get_debug_status_text())
	f.store_line("")
	var entries: Array = _loader.get_activity_log()
	f.store_line("RECENT ACTIVITY (%d line(s))" % entries.size())
	if !entries.is_empty():
		f.store_line(_format_activity(entries))
	f.close()
	return true
