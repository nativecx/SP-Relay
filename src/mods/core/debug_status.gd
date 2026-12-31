extends RefCounted
## Collect and format the in-game debugger snapshot, including mod status providers.

static func get_mod_status(loader: Node, mod_id: String) -> Dictionary:
	var mod = loader.get_mod(mod_id)
	if mod == null:
		return {}
	return {
		"id": mod_id,
		"name": str(mod.mod_name),
		"version": str(mod.mod_version),
		"author": str(mod.mod_author),
		"active": loader.is_mod_enabled(mod_id),
		"enabled": bool(loader.mod_enabled.get(mod_id, false)),
		"reason": loader.get_mod_reason(mod_id),
		"warnings": loader.get_mod_warnings(mod_id),
		"controls": loader.mod_controls.get(mod_id, []).size(),
		"settings": loader.mod_settings.get(mod_id, {}).duplicate(true),
		"online_safe": mod.get("online_safe") == true,
		"source": str(mod.source_path),
	}

static func get_debug_status(loader: Node) -> Dictionary:
	## Snapshot of everything the console/debugger needs: engine, loader, game,
	## modnet, events and players. Safe at any point (boot, menu, in-match).
	var st: Dictionary = {}
	var fps: float = Engine.get_frames_per_second()
	st["engine"] = {
		"fps": int(round(fps)),
		"frames": Engine.get_process_frames(),
		"version": str(Engine.get_version_info().get("string", "")),
		"debug": OS.is_debug_build(),
		"platform": OS.get_name(),
		"window": "%dx%d" % [int(DisplayServer.window_get_size().x), int(DisplayServer.window_get_size().y)],
		"time_scale": Engine.time_scale,
		"paused": loader.get_tree().paused,
		"uptime": float(Time.get_ticks_msec()) / 1000.0,
	}
	var active_ids: Array = loader._active.keys()
	active_ids.sort()
	var mod_rows: Array = []
	for mod in loader.mods:
		var id: String = mod.mod_id
		mod_rows.append({
			"id": id, "name": str(mod.mod_name), "version": str(mod.mod_version),
			"active": loader.is_mod_enabled(id), "reason": loader.get_mod_reason(id),
			"online_safe": mod.get("online_safe") == true,
			"controls": loader.mod_controls.get(id, []).size(),
		})
	st["loader"] = {
		"api_version": loader.get_api_version(),
		"mods_total": loader.mods.size(),
		"active": active_ids,
		"mods": mod_rows,
		"patches": loader.get_active_patches(),
		"panel_key": loader.get_panel_key_name(),
		"console_key": loader.get_console_key_name(),
		"panic_key": loader.get_panic_key_name(),
		"activity_lines": loader.activity_log.size(),
		"last_seq": loader._activity_seq,
		"log_counts": loader.get_activity_counts(),
		"selftest": loader._selftest,
		"console_open": loader.is_console_open(),
		"suspended_actions": loader._suspended_action_events.size(),
		"hide_hud_parked": loader._hide_hud_removed.size(),
	}
	var globals := loader.get_node("/root/Globals")
	var network := loader.get_node("/root/Network")
	var world_ok: bool = globals.main != null and is_instance_valid(globals.main) and globals.main.world != null
	var level = globals.get_level() if world_ok else null
	var gm = globals.gamemode
	var phase_txt: String = "-"
	if gm != null and is_instance_valid(gm):
		phase_txt = str(gm.current_phase)
	var local_h = globals.get_human_by_id(network.steam_id) if world_ok else null
	st["game"] = {
		"offline": network.is_offline_lobby,
		"lobby_id": network.lobby_id,
		"steam_id": network.steam_id,
		"is_host": network.is_host,
		"host_id": network.get_host_member_id(),
		"members": network.lobby_members.size(),
		"world": world_ok,
		"in_level": level != null,
		"level": (str(level.name) if level != null else ""),
		"phase": phase_txt,
		"local_human": local_h != null,
		"hud_hidden": globals.hud_hidden,
		"menu_open": loader.is_menu_open(),
		"console_open": loader.is_console_open(),
	}
	var mn = loader.get_node_or_null("/root/ModNet")
	if mn != null and mn.has_method("get_peer_list"):
		var cmds = mn.get("_commands")
		var chans = mn.get("_channels")
		var prov = mn.get("_snapshot_providers")
		var cons = mn.get("_snapshot_consumers")
		var seen = mn.get("_seen_order")
		var rejected = mn.get("_rejected_commands")
		st["modnet"] = {
			"present": true,
			"session": bool(mn.get("_had_session")),
			"test_mode": bool(mn.get("_test_mode")),
			"synced": mn.get_synced_peers() if mn.has_method("get_synced_peers") else [],
			"peers": mn.get_peer_list(),
			"commands": cmds.keys() if cmds is Dictionary else [],
			"channels": chans.keys() if chans is Dictionary else [],
			"providers": prov.keys() if prov is Dictionary else [],
			"consumers": cons.keys() if cons is Dictionary else [],
			"seen": seen.size() if seen is Array else 0,
			"rejected_commands": int(rejected) if rejected != null else 0,
		}
	else:
		st["modnet"] = {"present": false, "session": false, "test_mode": false, "synced": [], "peers": [], "commands": [], "channels": [], "providers": [], "consumers": [], "seen": 0, "rejected_commands": 0}
	st["events"] = loader.get_event_counts()
	st["players"] = _collect_player_rows(globals, network) if world_ok else []
	return st

static func _collect_player_rows(globals: Node, network: Node) -> Array:
	var rows: Array = []
	for p in globals.get_all_players():
		if p == null or !is_instance_valid(p):
			continue
		var pid_v: int = int(p.id)
		var row: Dictionary = {"id": pid_v, "name": str(p.name)}
		if network.lobby_members.has(pid_v):
			row["display"] = str(globals.get_displayname_by_id(pid_v))
		if p.avatar != null and is_instance_valid(p.avatar):
			row["avatar"] = str(p.avatar.name)
			var h = globals.get_human_by_id(pid_v)
			if h != null and is_instance_valid(h):
				row["human"] = true
				row["team"] = int(h.team)
		var dev: String = "none"
		if p.comms_center != null and is_instance_valid(p.comms_center) and p.comms_center.current_comms_device != null:
			dev = str(p.comms_center.current_comms_device.name)
		row["comms"] = dev
		rows.append(row)
	return rows

static func _format_player_row(pd: Dictionary) -> String:
	var label: String = str(pd.get("display", pd.get("name", "?")))
	var bits: String = "%d %s" % [int(pd.get("id", 0)), label]
	if pd.has("avatar"):
		bits += " | avatar %s" % str(pd.get("avatar", ""))
		if bool(pd.get("human", false)):
			bits += " | team %d" % int(pd.get("team", 0))
	else:
		bits += " | no avatar"
	bits += " | comms %s" % str(pd.get("comms", "none"))
	return bits

static func format_debug_status(loader: Node, st: Dictionary) -> String:
	## Plain-text debugger snapshot (section titles are uppercase lines).
	var lines: PackedStringArray = PackedStringArray()
	var eng: Dictionary = st.get("engine", {})
	var ld: Dictionary = st.get("loader", {})
	var game: Dictionary = st.get("game", {})
	var net: Dictionary = st.get("modnet", {})
	var events: Dictionary = st.get("events", {})
	lines.append("ENGINE")
	lines.append("godot %s | %s | %s" % [str(eng.get("version", "?")), str(eng.get("platform", "?")), "debug" if bool(eng.get("debug", false)) else "release"])
	lines.append("%d FPS | frame %d | uptime %.1fs | time_scale %.2f%s" % [int(eng.get("fps", 0)), int(eng.get("frames", 0)), float(eng.get("uptime", 0.0)), float(eng.get("time_scale", 1.0)), " | PAUSED" if bool(eng.get("paused", false)) else ""])
	lines.append("window %s" % str(eng.get("window", "?")))
	lines.append("")
	lines.append("LOADER (MODS)")
	lines.append("core API v%d | %d mod(s) loaded | %d active | %d feed line(s)" % [int(ld.get("api_version", 0)), int(ld.get("mods_total", 0)), ld.get("active", []).size(), int(ld.get("activity_lines", 0))])
	lines.append("keys: panel %s | console %s | panic %s" % [str(ld.get("panel_key", "?")), str(ld.get("console_key", "?")), str(ld.get("panic_key", "?"))])
	lines.append("input guard: console %s | %d action(s) suspended | %d hide_hud event(s) parked" % ["open" if bool(ld.get("console_open", false)) else "closed", int(ld.get("suspended_actions", 0)), int(ld.get("hide_hud_parked", 0))])
	var patches: Dictionary = ld.get("patches", {})
	if patches.is_empty():
		lines.append("patches: none")
	else:
		var pbits: PackedStringArray = PackedStringArray()
		for k in patches.keys():
			pbits.append("/root/%s <- %s" % [str(k), str(patches[k])])
		lines.append("patches: " + " | ".join(pbits))
	for row in ld.get("mods", []):
		var r: Dictionary = row
		var mark: String = "ON " if bool(r.get("active", false)) else "off"
		var suffix: String = ""
		if !str(r.get("reason", "")).is_empty():
			suffix = "  [" + str(r.get("reason", "")) + "]"
		lines.append("  [%s] %s v%s - %s%s" % [mark, str(r.get("id", "?")), str(r.get("version", "?")), str(r.get("name", "?")), suffix])
	var counts: Dictionary = ld.get("log_counts", {})
	if !counts.is_empty():
		var cbits: PackedStringArray = PackedStringArray()
		var ckeys: Array = counts.keys()
		ckeys.sort()
		for ck in ckeys:
			cbits.append("%s:%d" % [str(ck), int(counts[ck])])
		lines.append("feed: " + " ".join(cbits))
	lines.append("")
	lines.append("GAME")
	lines.append("session: %s | lobby %d | host %d%s" % ["OFFLINE" if bool(game.get("offline", true)) else "ONLINE", int(game.get("lobby_id", 0)), int(game.get("host_id", 0)), " (local is host)" if bool(game.get("is_host", false)) else ""])
	lines.append("world: %s | level: %s | phase: %s | local human: %s" % ["in match" if bool(game.get("world", false)) else "none", (str(game.get("level", "")) if !str(game.get("level", "")).is_empty() else "-"), str(game.get("phase", "-")), "yes" if bool(game.get("local_human", false)) else "no"])
	lines.append("HUD hidden: %s | F9 panel open: %s" % [str(bool(game.get("hud_hidden", false))), str(bool(game.get("menu_open", false)))])
	var players: Array = st.get("players", [])
	if !players.is_empty():
		lines.append("players (%d):" % players.size())
		for pl in players:
			lines.append("  " + _format_player_row(pl))
	lines.append("")
	lines.append("MODNET")
	if !bool(net.get("present", false)):
		lines.append("autoload not present")
	else:
		var synced_ids: Array = net.get("synced", [])
		lines.append("session: %s | %d synced | %d known peer(s)%s" % ["active" if bool(net.get("session", false)) else "idle", synced_ids.size(), net.get("peers", []).size(), " | LOOPBACK TEST" if bool(net.get("test_mode", false)) else ""])
		for pr in net.get("peers", []):
			var pd2: Dictionary = pr
			lines.append("  peer %d | %s | mods %s | caps %s" % [int(pd2.get("id", 0)), "synced" if bool(pd2.get("synced", false)) else "pending", str(pd2.get("mods", [])), str(pd2.get("caps", []))])
		var cmd_list: Array = net.get("commands", [])
		lines.append("commands: %s" % (str(cmd_list) if !cmd_list.is_empty() else "none"))
		var ch_list: Array = net.get("channels", [])
		lines.append("channels: %s" % (str(ch_list) if !ch_list.is_empty() else "none"))
		lines.append("snapshots: %d provider(s) | %d consumer key(s) | seen %d | rejected cmds %d" % [net.get("providers", []).size(), net.get("consumers", []).size(), int(net.get("seen", 0)), int(net.get("rejected_commands", 0))])
	lines.append("")
	lines.append("EVENTS")
	if events.is_empty():
		lines.append("(none yet)")
	else:
		var ekeys: Array = events.keys()
		ekeys.sort()
		var ebits: PackedStringArray = PackedStringArray()
		for ek in ekeys:
			ebits.append("%s x%d" % [str(ek), int(events[ek])])
		lines.append(" | ".join(ebits))
	loader._status_provider_lines(lines)
	return "\n".join(lines)

static func get_debug_status_text(loader: Node) -> String:
	return format_debug_status(loader, get_debug_status(loader))
