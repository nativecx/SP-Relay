extends "res://mods/mod_loader.gd"
## Test-only ModLoader autoload in the disposable gameplay project.

func _ready() -> void:
	var profile := OS.get_environment("SP_RELAY_TEST_PROFILE")
	if profile.is_empty() or !OS.get_user_data_dir().begins_with(profile + "/") or !OS.get_cmdline_user_args().has("--mod-selftest"):
		push_error("Run gameplay tests with scripts/test.ps1 and an isolated profile.")
		get_tree().quit(1)
		return
	_selftest = true
	super._ready()
	_run_selftest.call_deferred()

class InputSpy extends Node:
	## Self-test helper: records which keycodes reached _input.
	var seen: Array = []

	func _input(event: InputEvent) -> void:
		if event is InputEventKey and event.pressed and !event.echo:
			seen.append(event.keycode)

func _selftest_custom_row() -> Control:
	var label: Label = Label.new()
	label.name = "ProbeCustomLabel"
	label.text = "probe custom"
	return label

# ---------------------------------------------------------------- self-test

func _fire_button_by_label(mod_id: String, label: String) -> void:
	for def: Dictionary in mod_controls.get(mod_id, []):
		if def.get("type", "") == "button" and str(def.get("label", "")) == label:
			fire_button(mod_id, def.get("callback", Callable()))
			return

func _remove_dir_recursive_absolute(dir_path: String) -> void:
	var dir: DirAccess = DirAccess.open(dir_path)
	if dir == null:
		return
	for fname in dir.get_files():
		DirAccess.remove_absolute(dir_path.path_join(fname))
	for dname in dir.get_directories():
		_remove_dir_recursive_absolute(dir_path.path_join(dname))
	DirAccess.remove_absolute(dir_path)

func _make_probe_mod(folder: String, body: String) -> void:
	var dir_path: String = USER_DIR.path_join(folder)
	DirAccess.make_dir_recursive_absolute(dir_path)
	var f: FileAccess = FileAccess.open(dir_path.path_join("mod.gd"), FileAccess.WRITE)
	if f != null:
		f.store_string("extends \"res://mods/mod_base.gd\"\n" + body)
		f.close()

func _remove_probe_mod(folder: String) -> void:
	var dir_path: String = USER_DIR.path_join(folder)
	var probe_dir: DirAccess = DirAccess.open(dir_path)
	if probe_dir != null:
		for fname in probe_dir.get_files():
			probe_dir.remove(fname)
	DirAccess.remove_absolute(dir_path.path_join("mod.gd"))
	DirAccess.remove_absolute(dir_path)

const SELFTEST_PROBES: Array[String] = ["selftest_peer", "selftest_off", "selftest_folder", "selftest_ui", "selftest_unsafe", "selftest_dep", "selftest_dep_child", "selftest_api", "selftest_missing", "selftest_cycle_a", "selftest_cycle_b", "selftest_cfg", "selftest_reload", "selftest_items", "selftest_chars", "selftest_hooks"]

func _selftest_hook_edges(hmod, report: Array) -> void:
	var calls: Array = []
	var later: Callable = func(_ctx: Dictionary): calls.append("later")
	var replace: Callable = func(ctx: Dictionary):
		calls.append(ctx.mod_id)
		hmod.unregister_hook("probe_replace", later)
		hmod.register_hook("probe_replace", later)
	hmod.register_hook("probe_replace", replace)
	hmod.register_hook("probe_replace", later)
	run_hook("probe_replace")
	hmod.unregister_hook("probe_replace", replace)
	run_hook("probe_replace")
	report.append(["API 8: equal-priority removal is immediate and replacement waits for next dispatch", calls == [hmod.mod_id, "later"], str(calls)])

	var malformed: Callable = func(ctx: Dictionary):
		ctx.args = null
		return {"args": 42, "result": "called"}
	hmod.register_hook("probe_context", malformed)
	var stopped: Dictionary = run_hook("probe_context", [], {"cancelled": true})
	var repaired: Dictionary = run_hook("probe_context", ["ok"], {"args": false, "name": "other"})
	var context_ok: bool = stopped.result == null and repaired.result == "called" and repaired.args == ["ok"] and repaired.name == "probe_context" and repaired.mod_id == ""
	report.append(["API 8: pre-cancelled contexts skip callbacks and malformed args preserve the last array", context_ok, str(repaired)])

	var rewrite: Callable = func(ctx: Dictionary):
		if ctx.args[0] == "probe_rewrite":
			return {"args": [" echo edited "]}
		return {"cancelled": ctx.args[0] == "probe_silent"}
	hmod.register_hook("console_input", rewrite, 10)
	var rewritten: String = run_console_command("probe_rewrite")
	var silent: String = run_console_command("probe_silent")
	hmod.unregister_hook("console_input", rewrite)
	report.append(["API 8: console honors line edits and cancellation without a reply", rewritten == "edited" and silent.is_empty(), "edited='%s' silent='%s'" % [rewritten, silent]])

	var temporary: Node = Node.new()
	var registered: bool = hmod.register_hook("probe_freed", Callable(temporary, "set_process"))
	temporary.free()
	var removed: bool = !get_hook_names().has("probe_freed") and get_hook_count("probe_freed") == 0
	report.append(["API 8: freed callback targets leave the hook registry", registered and removed, "registered=%s removed=%s" % [registered, removed]])

	var tracked: Node = hmod.node_added
	var attached_ok: bool = is_instance_valid(tracked) and hmod.add_engine_node(tracked) == null and hmod.get_engine_nodes().size() == 1
	var detached: Node = Node.new()
	var child: Node = Node.new()
	var refused: bool = hmod.add_engine_node(child, detached) == null and child.get_parent() == null
	child.free()
	detached.free()
	report.append(["API 8: engine nodes reject existing attachments and detached parents", attached_ok and refused, "attached=%s detached=%s" % [attached_ok, refused]])

	# End this probe disabled so the caller can verify deferred node cleanup.
	calls.clear()
	var disable_owner: Callable = func(ctx: Dictionary): set_mod_enabled(ctx.mod_id, false)
	hmod.register_hook("probe_disable", disable_owner, 1)
	hmod.register_hook("probe_disable", later)
	run_hook("probe_disable")
	report.append(["API 8: disabling an owner during dispatch skips its pending handlers", !_active.has(hmod.mod_id) and calls.is_empty(), str(calls)])

func _run_selftest() -> void:
	var report: Array = []
	for row in preload("res://tests/core_test.gd").run():
		report.append([row.name, row.passed, "core"])
	# clean up leftovers from an interrupted previous self-test run, then reload mods
	var stale_cleaned: bool = false
	for stale in SELFTEST_PROBES:
		if DirAccess.dir_exists_absolute(USER_DIR.path_join(stale)):
			_remove_probe_mod(stale)
			stale_cleaned = true
	if stale_cleaned:
		reload_mods()
		await get_tree().process_frame
	var lf_id := "local_freedom"
	var peer_mod_id := "user_selftest_peer"
	var bundled = get_mod(lf_id)
	report.append(["Local Freedom 1.3.0 discovered", bundled != null and str(bundled.mod_version) == "1.3.0", "mods=%d" % mods.size()])
	# Exercise interactions with another mod without distributing additional mods.
	_make_probe_mod("selftest_peer", "func _init() -> void:\n\tmod_name = \"Test Peer\"\n\tdefault_enabled = true\n\nfunc _on_enable() -> void:\n\tadd_slider(\"Level\", 0.0, 1.0, 0.01, 0.5, Callable(), \"level\")\n")
	_make_probe_mod("selftest_off", "func _init() -> void:\n\tmod_name = \"Disabled Probe\"\n\tdefault_enabled = false\n")
	reload_mods()
	await get_tree().process_frame
	for ensure_id in [lf_id, peer_mod_id]:
		if get_mod(ensure_id) != null and !_active.has(ensure_id):
			set_mod_enabled(ensure_id, true)
	set_mod_enabled("user_selftest_off", false)

	menu.open()
	await get_tree().process_frame
	await get_tree().process_frame
	var tab_count: int = menu.tabs.get_tab_count()
	report.append(["F9 overlay shows a tab per mod", tab_count == mods.size(), "tabs=%d" % tab_count])
	await preload("res://tests/diagnostics_gameplay.gd").run(self, report)
	await preload("res://tests/compatibility_ui_gameplay.gd").run(self, report)
	await preload("res://tests/missing_mods_gameplay.gd").run(self, report)
	await preload("res://tests/mod_downloads_gameplay.gd").run(self, report)
	await preload("res://tests/mod_transfer_gameplay.gd").run(self, report)
	await preload("res://tests/performance_gameplay.gd").panel(self, peer_mod_id, report)

	# runtime Network patch: script swapped on the live autoload, state preserved, game source untouched
	var net_script = Network.get_script()
	var guard_ok: bool = Network.has_meta("modloader_patched") and net_script != null and str(net_script.resource_path).ends_with("patches/patch_network.gd") and Network.steam_id != 0 and Network.steam_displayname != "Unknown" and Network.ping_time == 0.0
	report.append(["Network runtime patch active (state preserved)", guard_ok, "script=%s steam_id=%s name=%s" % [str(net_script.resource_path) if net_script != null else "none", str(Network.steam_id), str(Network.steam_displayname)]])
	var net_src: String = net_script.source_code if net_script != null else ""
	var net_code: String = ""
	for net_line in net_src.split("\n"):
		if !net_line.strip_edges().begins_with("#"):
			net_code += net_line + "\n"
	var native_receivers: bool = Network.has_method("read_messages") and Network.has_method("read_direct_display") and !net_code.contains("func read_messages") and !net_code.contains("func read_direct_display")
	report.append(["Network inherits game packet routing and member cleanup", native_receivers and net_code.contains("super._on_lobby_chat_update("), "native_receivers=%s" % str(native_receivers)])
	var net_session_hygiene: bool = net_code.contains("func leave_lobby") and net_code.contains("lobby_kicked_members.clear()") and net_code.contains("Globals.suspicious_members.clear()") and net_code.contains("Globals.suspicious_members.erase(change_id)")
	report.append(["Network patch clears per-lobby kicks + suspicion on leave", net_session_hygiene, "leave_lobby=%s kicked_clear=%s suspicion_clear=%s erase_on_leave=%s" % [str(net_code.contains("func leave_lobby")), str(net_code.contains("lobby_kicked_members.clear()")), str(net_code.contains("Globals.suspicious_members.clear()")), str(net_code.contains("Globals.suspicious_members.erase(change_id)"))]])
	var patches_now: Dictionary = get_active_patches() if has_method("get_active_patches") else {}
	var patch_mgr_ok: bool = str(patches_now.get("Network", "")) == "res://mods/patches/patch_network.gd" and str(patches_now.get("Globals", "")) == "res://mods/patches/patch_globals.gd" and register_autoload_patch("NoSuchAutoloadX", "res://mods/patches/patch_network.gd") == false and register_autoload_patch("Network", "res://mods/patches/patch_network.gd") == true
	report.append(["autoload patch manager active (Network + Globals)", patch_mgr_ok, "patches=%s" % str(patches_now.keys())])
	# runtime Globals patch: suspicion accounting chokepoint + client bullet routing
	var glob_script = Globals.get_script()
	var glob_ok: bool = Globals.has_meta("modloader_patched") and glob_script != null and str(glob_script.resource_path).ends_with("patches/patch_globals.gd") and Globals.suspicious_members is Dictionary
	report.append(["Globals runtime patch active (state preserved)", glob_ok, "script=%s" % (str(glob_script.resource_path) if glob_script != null else "none")])
	var glob_code: String = ""
	if glob_script != null:
		for glob_line in str(glob_script.source_code).split("\n"):
			if !glob_line.strip_edges().begins_with("#"):
				glob_code += glob_line + "\n"
	var glob_gate_ok: bool = glob_code.contains("func add_suspicion") and glob_code.contains("Network.lobby_members.has(remote_id)") and glob_code.contains("Network.lobby_verified_members.has(remote_id)") and glob_code.contains("Network.lobby_kicked_members.has(remote_id)") and glob_code.contains("suspicious_members.erase(id)") and glob_code.contains("MOD_SUSPICION_LIMIT") and glob_code.contains("RPC_autoban")
	report.append(["Globals patch gates strikes to verified in-lobby members, prunes leavers, keeps threshold + autoban", glob_gate_ok, "gate=%s prune=%s threshold=%s autoban=%s" % [str(glob_code.contains("Network.lobby_verified_members.has(remote_id)")), str(glob_code.contains("suspicious_members.erase(id)")), str(glob_code.contains("MOD_SUSPICION_LIMIT")), str(glob_code.contains("RPC_autoban"))]])
	var glob_bullet_ok: bool = glob_code.contains("func spawn_bullet") and glob_code.contains("RPC_request_spawn_bullet") and glob_code.contains("Network.is_host or Network.is_offline_lobby")
	report.append(["Globals patch routes non-host spawn_bullet through host RPC (stungun no longer trips suspicion)", glob_bullet_ok, "host_route=%s" % str(glob_code.contains("RPC_request_spawn_bullet"))])
	# world spawner patches (installed deferred once Globals.main.world exists)
	var waited_world: int = 0
	while active_world_patches.size() < WORLD_PATCHES.size() and waited_world < 120:
		await get_tree().process_frame
		waited_world += 1
	var world_patches_ok: bool = Globals.main != null and is_instance_valid(Globals.main) and Globals.main.world != null
	var world_detail: Array = []
	for spawner_name in WORLD_PATCHES.keys():
		var sp_node: Node = Globals.main.world.get_node_or_null(String(spawner_name)) if world_patches_ok else null
		var sp_script = sp_node.get_script() if sp_node != null else null
		var sp_path: String = str(sp_script.resource_path) if sp_script != null else ""
		var sp_ok: bool = sp_node != null and sp_node.has_meta("modloader_patched") and sp_path == String(WORLD_PATCHES[spawner_name])
		world_patches_ok = world_patches_ok and sp_ok
		world_detail.append("%s=%s" % [String(spawner_name), sp_path.get_file() if !sp_path.is_empty() else "none"])
	report.append(["world spawner patches active (object/effect/level spawner, state preserved)", world_patches_ok, " ".join(world_detail)])
	var obj_src: String = str(Globals.main.world.get_node("object_spawner").get_script().source_code) if world_patches_ok else ""
	var eff_src: String = str(Globals.main.world.get_node("effect_spawner").get_script().source_code) if world_patches_ok else ""
	var lvl_src: String = str(Globals.main.world.get_node("level_spawner").get_script().source_code) if world_patches_ok else ""
	var world_perm_ok: bool = world_patches_ok and obj_src.contains("additional_client_permissions") and eff_src.contains("additional_client_permissions") and lvl_src.contains("Globals.additional_client_permissions = false")
	report.append(["world spawner patches honor freeplay client permission + reset it on level spawn", world_perm_ok, "object=%s effect=%s level_reset=%s" % [str(obj_src.contains("additional_client_permissions")), str(eff_src.contains("additional_client_permissions")), str(lvl_src.contains("Globals.additional_client_permissions = false"))]])
	# Test optional user mod seeding in isolated directories.
	var seed_src: String = ProjectSettings.globalize_path("user://mods/selftest_seed_src")
	var seed_dst: String = ProjectSettings.globalize_path("user://mods/selftest_seed_dst")
	if DirAccess.dir_exists_absolute(seed_src): _remove_dir_recursive_absolute(seed_src)
	if DirAccess.dir_exists_absolute(seed_dst): _remove_dir_recursive_absolute(seed_dst)
	var seed_write_ok: bool = DirAccess.make_dir_recursive_absolute(seed_src.path_join("pack_a/sub")) == OK
	if seed_write_ok:
		var sf: FileAccess = FileAccess.open(seed_src.path_join("pack_a/mod.gd"), FileAccess.WRITE)
		if sf != null:
			sf.store_string("extends Node\n")
			sf.close()
		var sf2: FileAccess = FileAccess.open(seed_src.path_join("pack_a/sub/data.txt"), FileAccess.WRITE)
		if sf2 != null:
			sf2.store_string("nested")
			sf2.close()
	var seed_copy_ok: bool = seed_write_ok and _copy_dir_recursive_absolute(seed_src.path_join("pack_a"), seed_dst.path_join("pack_a")) and FileAccess.file_exists(seed_dst.path_join("pack_a/mod.gd")) and FileAccess.file_exists(seed_dst.path_join("pack_a/sub/data.txt"))
	report.append(["bundled user mod seeding helper copies nested pack folders", seed_copy_ok, "src=%s dst=%s" % [str(seed_write_ok), str(seed_copy_ok)]])
	if DirAccess.dir_exists_absolute(seed_src): _remove_dir_recursive_absolute(seed_src)
	if DirAccess.dir_exists_absolute(seed_dst): _remove_dir_recursive_absolute(seed_dst)
	var bundled_dir_here: bool = DirAccess.dir_exists_absolute(ProjectSettings.globalize_path("res://").path_join(BUNDLED_USER_MODS_DIR))
	var seed_noop_ok: bool = BUNDLED_USER_MODS_DIR == "ModLoader/usermods" and (!bundled_dir_here or _seed_bundled_user_mods() >= 0)
	report.append(["bundled user mod seeding is a no-op in the dev tree (no res://ModLoader/usermods)", seed_noop_ok, "dir_present=%s" % str(bundled_dir_here)])

	# main-menu integration (installed deferred once Globals.main exists)
	var waited_menu: int = 0
	while main_menu_mods_button == null and waited_menu < 60:
		await get_tree().create_timer(0.25).timeout
		waited_menu += 1
	var mm = Globals.main.main_menu if (Globals.main != null and is_instance_valid(Globals.main)) else null
	var tc: TabContainer = mm.get_node_or_null("MenuTabContainer") if mm != null else null
	var tab_installed: bool = main_menu_mods_button != null and tc != null and tc.has_node("Mods") and tc.get_node("Mods") == tab_page
	report.append(["MODS button + tab installed in main menu", tab_installed, "waited=%.1fs tab=%d" % [waited_menu * 0.25, tab_page.get_index() if tab_page != null else -1]])
	var tab_opens: bool = false
	var mods_tabs: TabContainer = null
	if tab_installed:
		mm.switch_tab(tab_page.get_index())
		await get_tree().create_timer(0.8).timeout
		mods_tabs = tab_page.get("mods_tabs")
		tab_opens = tc.current_tab == tab_page.get_index() and mods_tabs != null and mods_tabs.get_tab_count() == mods.size()
		mm.switch_tab(0)
		await get_tree().create_timer(0.5).timeout
	report.append(["MODS tab opens with a tab per mod", tab_opens, "mod_tabs=%d" % (mods_tabs.get_tab_count() if mods_tabs != null else -1)])
	var auto_tag_ok: bool = host_modded_checkbutton != null and host_modded_checkbutton.button_pressed
	set_loader_setting("auto_modded_tag", false)
	set_loader_setting("auto_modded_tag", true)
	report.append(["auto MODDED lobby tag ticked on Host tab", auto_tag_ok and host_modded_checkbutton != null and host_modded_checkbutton.button_pressed, "checkbox=%s" % str(host_modded_checkbutton != null)])

	var peer_mod_controls: int = mod_controls.get(peer_mod_id, []).size()
	report.append(["Test peer slider registered", peer_mod_controls == 1, "count=%d" % peer_mod_controls])
	report.append(["Local Freedom controls registered", mod_controls.get(lf_id, []).size() >= 12, "count=%d" % mod_controls.get(lf_id, []).size()])
	if lf_id != "":
		set_value(lf_id, "tp_key", KEY_F8)
		var keybind_ok: bool = get_mod(lf_id).tp_keycode == KEY_F8
		set_value(lf_id, "tp_key", KEY_F10)
		report.append(["keybind control stores key", keybind_ok, "tp_keycode set to F8"])
		set_value(lf_id, "time_scale", 0.5)
		var menu_ts_ok: bool = is_equal_approx(Engine.time_scale, 1.0) and is_equal_approx(float(get_value(lf_id, "time_scale")), 0.5)
		report.append(["main menu keeps normal speed and saves offline preference", menu_ts_ok, "time_scale=%.2f" % Engine.time_scale])
		set_value(lf_id, "time_scale", 1.5)
		Network.lobby_id = 123456789
		Network.is_offline_lobby = false
		var lf_mod_ts = get_mod(lf_id)
		lf_mod_ts._on_time_scale(1.5)
		lf_mod_ts._process(0.016)
		var online_ts_ok: bool = is_equal_approx(Engine.time_scale, 1.0) and is_equal_approx(float(get_value(lf_id, "time_scale", 0.0)), 1.0)
		Network.lobby_id = 0
		Network.is_offline_lobby = false
		report.append(["time scale forced to 1.0 in online lobbies", online_ts_ok, "engine=%.2f value=%.2f" % [Engine.time_scale, float(get_value(lf_id, "time_scale", 0.0))]])
		set_value(lf_id, "time_scale", 1.0)
		set_value(lf_id, "hide_hud", true)
		var hud_hidden_ok: bool = Globals.hud_hidden
		set_value(lf_id, "hide_hud", false)
		report.append(["hide HUD toggle", hud_hidden_ok and !Globals.hud_hidden, "on=%s off=%s" % [str(hud_hidden_ok), str(Globals.hud_hidden)]])

	if lf_id != "":
		# rebind quick panel key and toggle the overlay with it
		var old_panel_key: int = get_panel_keycode()
		set_loader_setting("quick_panel_key", KEY_F8)
		menu.close()
		await get_tree().process_frame
		var ev: InputEventKey = InputEventKey.new()
		ev.keycode = KEY_F8
		ev.physical_keycode = KEY_F8
		ev.pressed = true
		Input.parse_input_event(ev)
		await get_tree().process_frame
		await get_tree().process_frame
		var opened_by_key: bool = menu.is_open
		var ev_up: InputEventKey = InputEventKey.new()
		ev_up.keycode = KEY_F8
		ev_up.physical_keycode = KEY_F8
		ev_up.pressed = false
		Input.parse_input_event(ev_up)
		set_loader_setting("quick_panel_key", old_panel_key)
		menu.close()
		report.append(["quick panel key rebind works", opened_by_key, "F8 opened=%s" % str(opened_by_key)])
		menu.open()
		await get_tree().process_frame

	# debug console: F2 must open the console without toggling the vanilla hide-HUD action
	var hud_before_f2: bool = Globals.hud_hidden
	var probe_action: String = "show_buy_menu" if InputMap.has_action("show_buy_menu") else ""
	var buy_events_before: int = InputMap.action_get_events(probe_action).size() if !probe_action.is_empty() else 0
	report.append(["console exists, hidden, bound to F2", debug_console != null and is_instance_valid(debug_console) and !debug_console.visible and get_console_keycode() == KEY_F2 and get_console_key_name() == "F2", "visible=%s key=%s" % [str(debug_console.visible), get_console_key_name()]])
	var hide_hud_unbound: bool = InputMap.action_get_events("hide_hud").is_empty() and !_hide_hud_removed.is_empty()
	report.append(["vanilla hide_hud F2 binding parked while console owns F2", hide_hud_unbound, "hide_hud events=%d parked=%d" % [InputMap.action_get_events("hide_hud").size(), _hide_hud_removed.size()]])
	var ev_f2: InputEventKey = InputEventKey.new()
	ev_f2.keycode = KEY_F2
	ev_f2.physical_keycode = KEY_F2
	ev_f2.pressed = true
	Input.parse_input_event(ev_f2)
	await get_tree().process_frame
	await get_tree().process_frame
	var f2_opened: bool = is_console_open()
	var f2_hud_ok: bool = Globals.hud_hidden == hud_before_f2
	var f2_suspended: bool = !_suspended_action_events.is_empty() and (probe_action.is_empty() or InputMap.action_get_events(probe_action).is_empty())
	var f2_console_lines: int = get_activity_log(0, "CONSOLE").size()
	var ev_f2_up: InputEventKey = InputEventKey.new()
	ev_f2_up.keycode = KEY_F2
	ev_f2_up.physical_keycode = KEY_F2
	ev_f2_up.pressed = false
	Input.parse_input_event(ev_f2_up)
	report.append(["F2 opens the console without hiding the HUD", f2_opened and f2_hud_ok and f2_suspended and f2_console_lines >= 1, "opened=%s hud_hidden=%s (was %s) suspended=%d console_lines=%d" % [str(f2_opened), str(Globals.hud_hidden), str(hud_before_f2), _suspended_action_events.size(), f2_console_lines]])
	var ev_f2b: InputEventKey = InputEventKey.new()
	ev_f2b.keycode = KEY_F2
	ev_f2b.physical_keycode = KEY_F2
	ev_f2b.pressed = true
	Input.parse_input_event(ev_f2b)
	await get_tree().process_frame
	await get_tree().process_frame
	var f2_closed: bool = !is_console_open()
	var f2_restored: bool = _suspended_action_events.is_empty() and (probe_action.is_empty() or InputMap.action_get_events(probe_action).size() == buy_events_before)
	var ev_f2b_up: InputEventKey = InputEventKey.new()
	ev_f2b_up.keycode = KEY_F2
	ev_f2b_up.physical_keycode = KEY_F2
	ev_f2b_up.pressed = false
	Input.parse_input_event(ev_f2b_up)
	report.append(["F2 again closes the console and restores gameplay bindings", f2_closed and f2_restored and Globals.hud_hidden == hud_before_f2, "closed=%s restored=%s hud_hidden=%s" % [str(f2_closed), str(f2_restored), str(Globals.hud_hidden)]])
	open_console()
	await get_tree().process_frame
	var ev_esc: InputEventKey = InputEventKey.new()
	ev_esc.keycode = KEY_ESCAPE
	ev_esc.physical_keycode = KEY_ESCAPE
	ev_esc.pressed = true
	Input.parse_input_event(ev_esc)
	await get_tree().process_frame
	await get_tree().process_frame
	var esc_closed: bool = !is_console_open() and _suspended_action_events.is_empty()
	var ev_esc_up: InputEventKey = InputEventKey.new()
	ev_esc_up.keycode = KEY_ESCAPE
	ev_esc_up.physical_keycode = KEY_ESCAPE
	ev_esc_up.pressed = false
	Input.parse_input_event(ev_esc_up)
	report.append(["Esc closes the console", esc_closed, "closed=%s suspended=%d" % [str(esc_closed), _suspended_action_events.size()]])
	set_loader_setting("debug_console_key", KEY_F8)
	var hide_hud_events_at_f8: int = InputMap.action_get_events("hide_hud").size()
	var f2_handed_back: bool = hide_hud_events_at_f8 > 0
	set_loader_setting("debug_console_key", KEY_F2)
	var f2_taken_back: bool = InputMap.action_get_events("hide_hud").is_empty()
	report.append(["rebinding the console key hands F2 back to the vanilla HUD toggle", f2_handed_back and f2_taken_back, "console=F8: hide_hud events=%d, console=F2: %d" % [hide_hud_events_at_f8, InputMap.action_get_events("hide_hud").size()]])
	var console_key_before: int = get_console_keycode()
	var refuse_dup: bool = !set_loader_setting("debug_console_key", get_panel_keycode())
	var refuse_none: bool = !set_loader_setting("debug_console_key", 0)
	var refuse_junk: bool = !set_loader_setting("debug_console_key", "not-a-key")
	var refuse_panel: bool = !set_loader_setting("quick_panel_key", console_key_before)
	report.append(["hotkey settings refuse junk + duplicate keys", refuse_dup and refuse_none and refuse_junk and refuse_panel and get_console_keycode() == console_key_before and get_panel_keycode() != console_key_before, "dup=%s none=%s junk=%s panel=%s key=%s" % [str(refuse_dup), str(refuse_none), str(refuse_junk), str(refuse_panel), get_console_key_name()]])
	var cmd_help: String = run_console_command("help")
	var cmd_mods: String = run_console_command("mods")
	report.append(["console commands: help + mods", cmd_help.contains("mods") and cmd_mods.contains(lf_id), "help=%d chars mods=%d chars" % [cmd_help.length(), cmd_mods.length()]])
	var old_ts = get_value(lf_id, "time_scale", 1.0)
	var cmd_set: String = run_console_command("set %s time_scale 1.33" % lf_id)
	var ts_ok: bool = cmd_set.contains("time_scale = 1.33") and is_equal_approx(float(get_value(lf_id, "time_scale", 0.0)), 1.33)
	var cmd_get: String = run_console_command("get %s time_scale" % lf_id)
	set_value(lf_id, "time_scale", old_ts)
	report.append(["console commands: set + get", ts_ok and cmd_get.contains("time_scale = 1.33") and cmd_get.contains("slider"), "set='%s' get='%s'" % [cmd_set, cmd_get]])
	var cmd_net: String = run_console_command("net")
	var cmd_patches: String = run_console_command("patches")
	var cmd_echo: String = run_console_command("echo hello world")
	var cmd_pub: String = run_console_command("publish selftest.topic")
	var cmd_unknown: String = run_console_command("definitely_not_a_command")
	report.append(["console commands: net + patches + echo + publish + unknown", cmd_net.contains("synced peers") and cmd_patches.contains("patch_network.gd") and cmd_echo == "hello world" and cmd_pub.contains("0 subscriber") and cmd_unknown.contains("unknown command"), "net=%d patches=%d echo='%s' pub='%s' unknown='%s'" % [cmd_net.length(), cmd_patches.length(), cmd_echo, cmd_pub, cmd_unknown]])
	var cmd_events: String = run_console_command("events")
	var cmd_log: String = run_console_command("log 5")
	var cmd_profiles: String = run_console_command("profiles")
	report.append(["console commands: events + log + profiles", cmd_events.contains("mod_menu_opened") and cmd_log.length() > 0 and (cmd_profiles.contains("profiles:") or cmd_profiles.contains("no profiles")), "events=%d log=%d profiles='%s'" % [cmd_events.length(), cmd_log.length(), cmd_profiles]])
	var toggle_id: String = peer_mod_id
	var was_on: bool = is_mod_enabled(toggle_id)
	var cmd_off: String = run_console_command("mods off %s" % toggle_id)
	var off_ok: bool = !is_mod_enabled(toggle_id) and cmd_off.contains("disabled")
	var cmd_on: String = run_console_command("mods on %s" % toggle_id)
	var on_ok: bool = is_mod_enabled(toggle_id) and cmd_on.contains("enabled")
	var cmd_reload: String = run_console_command("mods reload %s" % toggle_id)
	report.append(["console commands: mods off/on/reload", (!was_on or off_ok) and on_ok and cmd_reload.contains("reloaded mod"), "off='%s' on='%s' reload='%s'" % [cmd_off, cmd_on, cmd_reload]])
	var dump_path: String = "user://modloader_console_dump.txt"
	var cmd_dump: String = run_console_command("dump")
	var dump_ok: bool = cmd_dump.contains("dumped to") and FileAccess.file_exists(dump_path)
	if dump_ok:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(dump_path))
	report.append(["console command: dump writes status + feed to user://", dump_ok, cmd_dump])
	var st_now: Dictionary = get_debug_status()
	var st_text: String = get_debug_status_text()
	var st_mod: Dictionary = get_mod_status(lf_id)
	report.append(["debug status snapshot + text", st_now.has("engine") and st_now.has("loader") and st_now.has("game") and st_now.has("modnet") and st_now.has("events") and st_text.contains("MODS") and st_text.contains("MODNET") and st_text.contains("GAME") and bool(st_mod.get("active", false)), "sections=%d text=%d chars active=%s" % [st_now.size(), st_text.length(), str(st_mod.get("active"))]])
	var lf_mod_log = get_mod(lf_id)
	var mod_log_ok: bool = false
	if lf_mod_log != null and lf_mod_log.has_method("log_error"):
		lf_mod_log.log_msg("probe line")
		lf_mod_log.log_warn("probe warning")
		lf_mod_log.log_error("probe error")
		mod_log_ok = _feed_has(get_activity_log(0, "MOD"), "probe line") and _feed_has(get_activity_log(0, "WARN"), "probe warning") and _feed_has(get_activity_log(0, "ERR"), "probe error")
	report.append(["mod log_msg / log_warn / log_error reach the console feed", mod_log_ok, "MOD=%d WARN=%d ERR=%d" % [get_activity_log(0, "MOD").size(), get_activity_log(0, "WARN").size(), get_activity_log(0, "ERR").size()]])
	var ev_counts_now: Dictionary = get_event_counts()
	report.append(["events are counted and logged to the feed", _feed_has(get_activity_log(0, "EVENT"), "mod_menu_opened") and int(ev_counts_now.get("mod_menu_opened", 0)) >= 1, str(ev_counts_now)])
	var test_lines_before: int = get_activity_log(0, "TEST").size()
	# up to 3 bursts: a 1 s window boundary inside a burst would otherwise leave nothing dropped
	for burst_round in 3:
		for i in 700:
			log_activity("TEST", "burst %d" % i, false)
		if _act_dropped > 0:
			break
	var dropped_count: int = _act_dropped
	var burst_ok: bool = dropped_count > 0 and get_activity_log(0, "TEST").size() - test_lines_before <= 2 * ACTIVITY_RATE_LIMIT
	await get_tree().create_timer(1.05).timeout
	log_activity("TEST", "burst over", false)
	var rate_lines: Array = get_activity_log(0, "WARN")
	report.append(["feed rate limit collapses bursts", burst_ok and _feed_has(rate_lines, "feed rate limit"), "kept=%d dropped=%d" % [get_activity_log(0, "TEST").size() - test_lines_before - 1, dropped_count]])
	var clear_ret: String = run_console_command("clear")
	report.append(["console command: clear empties the feed", clear_ret.is_empty() and activity_log.is_empty(), "lines=%d" % activity_log.size()])

	# ---- API 5: timers, hotkeys, key edges, mod console commands, status providers, mod state events
	var timer_hits: Array = []
	var once_id: int = add_mod_timer(lf_id, 0.05, func(): timer_hits.append("once"), false)
	var tick_id: int = add_mod_timer(lf_id, 0.05, func(): timer_hits.append("tick"), true, "selftest_tick")
	var refused_id: int = add_mod_timer(lf_id, 0.0, func(): timer_hits.append("never"), false)
	await get_tree().create_timer(0.3).timeout
	var once_ok: bool = timer_hits.count("once") == 1 and once_id > 0 and refused_id == 0
	var tick_seen: int = timer_hits.count("tick")
	cancel_mod_timer(lf_id, tick_id)
	await get_tree().create_timer(0.2).timeout
	var cancel_ok: bool = timer_hits.count("tick") == tick_seen
	var hot_mod = get_mod(lf_id)
	var timer_peer = get_mod(peer_mod_id)
	var timer_calls: Array = []
	var cleared_ok: bool = false
	if timer_peer != null:
		timer_peer.every(0.03, func(): timer_calls.append(1), "probe_tick")
		await get_tree().create_timer(0.2).timeout
		set_mod_enabled(peer_mod_id, false)
		var at_disable: int = timer_calls.size()
		await get_tree().create_timer(0.2).timeout
		cleared_ok = at_disable > 0 and timer_calls.size() == at_disable and get_mod_timers(peer_mod_id).is_empty()
		set_mod_enabled(peer_mod_id, true)
	report.append(["timers: after / every fire while enabled, cancel works, cleared on disable", once_ok and tick_seen >= 2 and cancel_ok and cleared_ok, "once=%s tick=%d cancel=%s cleared_on_disable=%s" % [str(once_ok), tick_seen, str(cancel_ok), str(cleared_ok)]])
	var hot_hits: Array = []
	hot_mod.add_hotkey("Probe hotkey", KEY_F11, func(): hot_hits.append(1), "__probe_hotkey")
	var ev_f11: InputEventKey = InputEventKey.new()
	ev_f11.keycode = KEY_F11
	ev_f11.physical_keycode = KEY_F11
	ev_f11.pressed = true
	Input.parse_input_event(ev_f11)
	var f11_edge_now: bool = was_key_pressed(KEY_F11)
	await get_tree().process_frame
	var f11_edge_later: bool = was_key_pressed(KEY_F11)
	await get_tree().process_frame
	await get_tree().process_frame
	var f11_edge_gone: bool = !was_key_pressed(KEY_F11)
	var f11_held: bool = is_key_down(KEY_F11)
	var ev_f11_up: InputEventKey = InputEventKey.new()
	ev_f11_up.keycode = KEY_F11
	ev_f11_up.physical_keycode = KEY_F11
	ev_f11_up.pressed = false
	Input.parse_input_event(ev_f11_up)
	await get_tree().process_frame
	var f11_up_ok: bool = !is_key_down(KEY_F11) and was_key_released(KEY_F11)
	report.append(["add_hotkey fires from the input relay + key edge tracking", hot_hits.size() == 1 and (f11_edge_now or f11_edge_later) and f11_edge_gone and f11_held and f11_up_ok, "hits=%d edge=%s/%s edge_gone=%s held=%s released=%s" % [hot_hits.size(), str(f11_edge_now), str(f11_edge_later), str(f11_edge_gone), str(f11_held), str(f11_up_ok)]])
	var cmd_reg_ok: bool = hot_mod.register_console_command("probe.ping", func(args: PackedStringArray): return "pong " + " ".join(args), "probe command")
	var cmd_builtin_refused: bool = !hot_mod.register_console_command("help", func(args: PackedStringArray): return "x")
	var cmd_other_refused: bool = timer_peer != null and !timer_peer.register_console_command("probe.ping", func(args: PackedStringArray): return "x")
	var cmd_run: String = run_console_command("probe.ping a b")
	var cmd_listed: bool = run_console_command("help").contains("probe.ping")
	set_mod_enabled(lf_id, false)
	var cmd_dropped: String = run_console_command("probe.ping")
	set_mod_enabled(lf_id, true)
	var ghost_reg: bool = register_console_command("probe.ghost", func(args: PackedStringArray): return "boo", "ghost test", "ghost_owner")
	var cmd_ghost: String = run_console_command("probe.ghost")
	unregister_console_command("probe.ghost")
	var cmd_ghost_gone: String = run_console_command("probe.ghost")
	report.append(["mod console commands: register, help, run, owner gate", cmd_reg_ok and cmd_builtin_refused and cmd_other_refused and cmd_run == "pong a b" and cmd_listed and cmd_dropped.contains("unknown command") and ghost_reg and cmd_ghost.contains("unavailable") and cmd_ghost_gone.contains("unknown command"), "reg=%s builtin_refused=%s other_refused=%s run='%s' listed=%s dropped_on_disable='%s' ghost='%s' ghost_gone='%s'" % [str(cmd_reg_ok), str(cmd_builtin_refused), str(cmd_other_refused), cmd_run, str(cmd_listed), cmd_dropped, cmd_ghost, cmd_ghost_gone]])
	var status_ok: bool = hot_mod.register_status_provider("Probe status", func(): return "probe line A\nprobe line B") and get_debug_status_text().contains("PROBE STATUS") and get_debug_status_text().contains("probe line B")
	set_mod_enabled(lf_id, false)
	var status_gone: bool = !get_debug_status_text().contains("PROBE STATUS")
	set_mod_enabled(lf_id, true)
	report.append(["mod status providers feed the console status pane", status_ok and status_gone, "shown=%s gone_on_disable=%s" % [str(status_ok), str(status_gone)]])
	var state_seen: Array = []
	var own_seen: Array = []
	hot_mod.connect_event("mod_enabled", func(id): state_seen.append("enabled:%s" % str(id)))
	hot_mod.connect_event("mod_disabled", func(id): state_seen.append("disabled:%s" % str(id)))
	if timer_peer != null:
		timer_peer.connect_event("mod_enabled", func(id): own_seen.append(str(id)))
		timer_peer.connect_event("mod_disabled", func(id): own_seen.append(str(id)))
	set_mod_enabled(peer_mod_id, false)
	set_mod_enabled(peer_mod_id, true)
	var state_ok: bool = state_seen.has("disabled:user_selftest_peer") and state_seen.has("enabled:user_selftest_peer") and own_seen.is_empty() and int(get_event_counts().get("mod_enabled", 0)) >= 1 and int(get_event_counts().get("mod_disabled", 0)) >= 1
	report.append(["mod_enabled / mod_disabled events reach other mods only", state_ok, "seen=%s own=%s" % [str(state_seen), str(own_seen)]])
	hot_mod.add_custom(_selftest_custom_row)
	menu.open()
	await get_tree().process_frame
	var custom_node: Node = menu.tabs.find_child("ProbeCustomLabel", true, false)
	report.append(["add_custom inserts a mod-built Control into the menus", custom_node != null and custom_node is Label and str(custom_node.text) == "probe custom", "found=%s" % str(custom_node != null)])
	var original_key: int = loader_settings.debug_console_key
	loader_settings.check_updates = true
	save_profile("selftest_cfgprobe")
	loader_settings.check_updates = false
	_save_config()
	var backup_text := FileAccess.get_file_as_string(CONFIG_BACKUP_PATH)
	var bad_cfg := FileAccess.open(CONFIG_PATH, FileAccess.WRITE)
	if bad_cfg != null:
		bad_cfg.store_string("[broken\n")
		bad_cfg.close()
	profiles.erase("selftest_cfgprobe")
	loader_settings.debug_console_key = KEY_F7
	_load_config()
	report.append(["backup restores saved profiles and keybinds with update checks off", profiles.has("selftest_cfgprobe") and loader_settings.debug_console_key == original_key and !loader_settings.check_updates, ""])
	_save_config()
	profiles.erase("selftest_cfgprobe")
	_load_config()
	report.append(["repair preserves the good backup and persists restored settings", !backup_text.is_empty() and backup_text == FileAccess.get_file_as_string(CONFIG_BACKUP_PATH) and profiles.has("selftest_cfgprobe") and !loader_settings.check_updates, ""])
	delete_profile("selftest_cfgprobe")
	var missing_api: Array = []
	var api_surface: Dictionary = get_public_api()
	var api_total: int = 0
	for cls in api_surface.keys():
		for mname in api_surface[cls]:
			api_total += 1
			var target: Object = self if cls == "ModLoader" else (ModNet if cls == "ModNet" else hot_mod)
			if target == null or !target.has_method(str(mname)):
				missing_api.append("%s.%s" % [cls, mname])
	report.append(["public API contract intact (%d methods)" % api_total, missing_api.is_empty(), str(missing_api)])

	# core API probes: per-mod settings, color control, control disabling
	set_mod_setting("selftest_probe", "answer", 42)
	report.append(["per-mod setting persists", get_mod_setting("selftest_probe", "answer", 0) == 42, "answer=%s" % str(get_mod_setting("selftest_probe", "answer", 0))])
	if peer_mod_id != "":
		register_control(peer_mod_id, {"type": "color", "label": "Probe colour", "default": Color(1.0, 0.0, 0.0), "key": "__probe_color"})
		var col_default_ok: bool = get_value(peer_mod_id, "__probe_color", null) == Color(1.0, 0.0, 0.0)
		set_value(peer_mod_id, "__probe_color", Color(0.0, 1.0, 0.0))
		var col_set_ok: bool = get_value(peer_mod_id, "__probe_color", null) == Color(0.0, 1.0, 0.0)
		var probe_defs: Array = mod_controls.get(peer_mod_id, [])
		for i in range(probe_defs.size() - 1, -1, -1):
			if probe_defs[i].get("key", "") == "__probe_color":
				probe_defs.remove_at(i)
		if mod_states.has(peer_mod_id):
			mod_states[peer_mod_id].erase("__probe_color")
		report.append(["color control registers and stores Color", col_default_ok and col_set_ok, "default=%s set=%s" % [str(col_default_ok), str(col_set_ok)]])
		set_control_disabled(peer_mod_id, "level", true)
		var dis_flag: bool = false
		for def: Dictionary in mod_controls.get(peer_mod_id, []):
			if def.get("key", "") == "level":
				dis_flag = bool(def.get("disabled", false))
		set_control_disabled(peer_mod_id, "level", false)
		report.append(["set_control_disabled toggles flag", dis_flag, ""])

	# ModUtil shared library
	var util_top_ok: bool = MOD_UTIL.slot_texts(2, "top").size() == CosmeticLayerManager.top_type_lookup[2].size()
	var util_pat_ok: bool = MOD_UTIL.pattern_texts(1, "top", 0, 1).size() >= 1
	var util_snap: Dictionary = MOD_UTIL.read_outfit_prefs(1, true)
	var util_roundtrip: bool = util_snap.has("accessory_p4") and int(util_snap.get("team", 0)) == 2
	MOD_UTIL.write_outfit_to_prefs(1, util_snap)
	var util_rand: Dictionary = MOD_UTIL.random_outfit(1, null)
	var bandit_pants: int = CosmeticLayerManager.pants_type_lookup[1].size()
	var util_rand_ok: bool = util_rand.has("pants") and int(util_rand.get("pants", -1)) >= 0 and int(util_rand.get("pants", 99)) < bandit_pants and float(util_rand.get("skin", -1.0)) >= 0.0 and float(util_rand.get("skin", 2.0)) <= 1.0
	report.append(["ModUtil cosmetics helpers", util_top_ok and util_pat_ok and util_roundtrip and util_rand_ok, "tops=%s pattern=%s snap=%s rand=%s" % [str(util_top_ok), str(util_pat_ok), str(util_roundtrip), str(util_rand_ok)]])
	var util_ui: StyleBoxTexture = MOD_UTIL.make_panel_style()
	report.append(["ModUtil UI helpers", util_ui is StyleBoxTexture and MOD_UTIL.make_title_settings() is LabelSettings, "style=%s title=%s" % [str(util_ui != null), str(MOD_UTIL.make_title_settings() != null)]])

	# folder mod discovery + mod_dir
	var probe_folder: String = USER_DIR.path_join("selftest_folder")
	DirAccess.make_dir_recursive_absolute(probe_folder)
	var pf: FileAccess = FileAccess.open(probe_folder.path_join("mod.gd"), FileAccess.WRITE)
	var folder_ok: bool = false
	if pf != null:
		pf.store_string("extends \"res://mods/mod_base.gd\"\n\nfunc _init() -> void:\n\tmod_name = \"Folder Probe\"\n\tdefault_enabled = false\n\nfunc _on_enable() -> void:\n\tadd_label(\"folder ok\")\n")
		pf.close()
		reload_mods()
		await get_tree().process_frame
		var fmod = get_mod("user_selftest_folder")
		folder_ok = fmod != null and fmod.mod_dir == probe_folder
		DirAccess.remove_absolute(probe_folder.path_join("mod.gd"))
		DirAccess.remove_absolute(probe_folder)
		reload_mods()
		await get_tree().process_frame
	report.append(["folder mod discovered with mod_dir", folder_ok, "user_selftest_folder"])

	# dependencies, load order, API guard, validation warnings
	_make_probe_mod("selftest_dep", "func _init() -> void:\n\tmod_name = \"Probe Dep\"\n\tdefault_enabled = true\n\nfunc _on_enable() -> void:\n\tpass\n")
	_make_probe_mod("selftest_dep_child", "func _init() -> void:\n\tmod_name = \"Probe Child\"\n\tdependencies = [\"user_selftest_dep\"]\n\tdependency_versions = {\"user_selftest_dep\": \"^1\"}\n\torder = 10\n\tlate_process = true\n\thook_priority = 7\n\tdefault_enabled = true\n\nfunc _on_enable() -> void:\n\tpass\n")
	_make_probe_mod("selftest_api", "func _init() -> void:\n\tmod_name = \"Probe API\"\n\trequires_api = 99\n\tdefault_enabled = true\n\nfunc _on_enable() -> void:\n\tpass\n")
	_make_probe_mod("selftest_missing", "func _init() -> void:\n\tmod_name = \"Probe Missing\"\n\tdependencies = [\"user_nowhere\"]\n\tdefault_enabled = true\n\nfunc _on_enable() -> void:\n\tpass\n")
	_make_probe_mod("selftest_cycle_a", "func _init() -> void:\n\tmod_name = \"Probe Cycle A\"\n\tdependencies = [\"user_selftest_cycle_b\"]\n\tdefault_enabled = true\n\nfunc _on_enable() -> void:\n\tpass\n")
	_make_probe_mod("selftest_cycle_b", "func _init() -> void:\n\tmod_name = \"Probe Cycle B\"\n\tdependencies = [\"user_selftest_cycle_a\"]\n\tdefault_enabled = true\n\nfunc _on_enable() -> void:\n\tpass\n")
	_make_probe_mod("selftest_cfg", "func _init() -> void:\n\tmod_name = \"Probe Cfg\"\n\tconfig_version = 2\n\tdefault_enabled = false\n\nfunc _on_config_migrate(from_version: int, to_version: int) -> void:\n\tset_setting(\"migrated\", \"%d->%d\" % [from_version, to_version])\n")
	var hooks_probe_src: String = "var frames := 0\nvar ticks := 0\nvar ptick := 0\nvar physics_ticks := 0\nvar events: Array = []\nvar order_log: Array = []\nvar node_added: Node = null\n\nfunc _init() -> void:\n\tmod_name = \"Probe Hooks\"\n\tdefault_enabled = true\n\trequires_api = 7\n\nfunc _on_enable() -> void:\n\tregister_hook(\"event:profile_applied\", _on_profile_hook, 10)\n\tregister_hook(\"event:avatar_prefs_changed\", _cancel_event, 5)\n\tregister_hook(\"console_input\", _on_console, 0)\n\tregister_hook(\"frame\", _on_frame, 0)\n\tregister_hook(\"physics_frame\", _on_pframe, 0)\n\tregister_hook(\"probe_order\", _order_a.bind(\"low\"), 1)\n\tregister_hook(\"probe_order\", _order_b.bind(\"high\"), 5)\n\tconnect_event(\"profile_applied\", _on_profile_event)\n\tconnect_event(\"avatar_prefs_changed\", _on_avatar_event)\n\tnode_added = add_engine_node(Node.new(), null, \"ProbeEngineNode\")\n\nfunc _on_profile_hook(ctx: Dictionary) -> void:\n\tevents.append(\"hook:\" + str(ctx.args[0]))\n\tvar a: Array = ctx.args\n\ta[0] = \"hooked\"\n\nfunc _cancel_event(ctx: Dictionary) -> void:\n\tctx.cancelled = true\n\nfunc _on_console(ctx: Dictionary) -> void:\n\tvar line: String = str(ctx.args[0])\n\tif line.begins_with(\"probehook\"):\n\t\tctx.result = \"hooked:\" + line.substr(9).strip_edges()\n\t\tctx.cancelled = true\n\nfunc _on_frame(_ctx: Dictionary) -> void:\n\tframes += 1\n\nfunc _on_pframe(_ctx: Dictionary) -> void:\n\tptick += 1\n\nfunc _order_a(_ctx: Dictionary, tag: String) -> void:\n\torder_log.append(tag)\n\nfunc _order_b(_ctx: Dictionary, tag: String) -> void:\n\torder_log.append(tag)\n\nfunc _on_profile_event(value: String) -> void:\n\tevents.append(\"event:\" + str(value))\n\nfunc _on_avatar_event() -> void:\n\tevents.append(\"avatar\")\n\nfunc _on_tick(_d: float) -> void:\n\tticks += 1\n\nfunc _on_physics_tick(_d: float) -> void:\n\tphysics_ticks += 1\n"
	_make_probe_mod("selftest_hooks", hooks_probe_src)
	reload_mods()
	await get_tree().process_frame
	var dep_idx: int = -1
	var child_idx: int = -1
	for i in mods.size():
		if mods[i].mod_id == "user_selftest_dep":
			dep_idx = i
		elif mods[i].mod_id == "user_selftest_dep_child":
			child_idx = i
	var order_ok: bool = dep_idx >= 0 and child_idx >= 0 and dep_idx < child_idx
	var child_on_ok: bool = _active.has("user_selftest_dep") and _active.has("user_selftest_dep_child")
	report.append(["dependency loads first and enables", order_ok and child_on_ok, "dep=%d child=%d child_active=%s" % [dep_idx, child_idx, str(_active.has("user_selftest_dep_child"))]])
	var child_prio: int = get_mod("user_selftest_dep_child").process_priority
	var dep_prio: int = get_mod("user_selftest_dep").process_priority
	var prio_ok: bool = child_prio == LATE_PRIORITY_BASE + 7 and dep_prio == 0 and get_mod("user_selftest_dep_child").process_physics_priority == LATE_PRIORITY_BASE + 7
	report.append(["late_process + hook_priority applied", prio_ok, "child=%d dep=%d" % [child_prio, dep_prio]])
	set_mod_enabled("user_selftest_dep", false)
	var cascade_reason: String = get_mod_reason("user_selftest_dep_child")
	var cascade_ok: bool = !_active.has("user_selftest_dep_child") and cascade_reason.begins_with("dependency disabled:")
	set_mod_enabled("user_selftest_dep", true)
	var cascade_back_ok: bool = _active.has("user_selftest_dep_child") and get_mod_reason("user_selftest_dep_child").is_empty()
	report.append(["disabling dependency cascades, enabling restores", cascade_ok and cascade_back_ok, "reason='%s' back=%s" % [cascade_reason, str(cascade_back_ok)]])
	preload("res://tests/core_runtime_test.gd").late_join("user_selftest_dep_child", report)
	preload("res://tests/core_runtime_test.gd").reload_dependency(self, report)
	var api_reason: String = get_mod_reason("user_selftest_api")
	var missing_reason: String = get_mod_reason("user_selftest_missing")
	var cycle_reason: String = get_mod_reason("user_selftest_cycle_a")
	report.append(["requires_api guard blocks old core", !_active.has("user_selftest_api") and api_reason.contains("ModLoader API"), api_reason])
	report.append(["missing dependency blocked with reason", !_active.has("user_selftest_missing") and missing_reason.contains("missing dependency"), missing_reason])
	report.append(["dependency cycle blocked with reason", !_active.has("user_selftest_cycle_a") and !_active.has("user_selftest_cycle_b") and cycle_reason.contains("cycle"), cycle_reason])
	var cfg_migrated_ok: bool = get_mod_setting("user_selftest_cfg", "migrated", "") == "0->2" and get_config_version("user_selftest_cfg") == 2
	report.append(["mod config migration hook runs", cfg_migrated_ok, "migrated=%s version=%d" % [str(get_mod_setting("user_selftest_cfg", "migrated", "")), get_config_version("user_selftest_cfg")]])

	# API 8: hook bus, event hooks, console intercept, ticks, engine access helpers, ownership cleanup
	report.append(["core reports API 8", get_api_version() == 8 and API_VERSION == 8, "api=%d" % get_api_version()])
	var hmod = get_mod("user_selftest_hooks")
	var hooks_on_ok: bool = hmod != null and _active.has("user_selftest_hooks") and get_hook_count() >= 6 and get_hook_count("probe_order") == 2 and get_hook_names().has("console_input")
	report.append(["API 8: probe mod (requires_api = 7) enables and registers hooks", hooks_on_ok, "mod=%s hooks=%d names=%s" % [str(hmod != null), get_hook_count(), str(get_hook_names())]])
	if hmod != null:
		emit_event("profile_applied", ["probe"])
		var h7_ev_log: Array = (hmod.events as Array).duplicate()
		var h7_hook_event_ok: bool = h7_ev_log.size() == 2 and str(h7_ev_log[0]) == "hook:probe" and str(h7_ev_log[1]) == "event:hooked"
		report.append(["API 8: event:<name> hook edits ctx.args before subscribers", h7_hook_event_ok, str(h7_ev_log)])
		emit_event("avatar_prefs_changed", [])
		var h7_cancel_ok: bool = !(hmod.events as Array).has("avatar")
		report.append(["API 8: event:<name> hook cancelled=true suppresses event delivery", h7_cancel_ok, str(hmod.events)])
		var h7_ord_ctx: Dictionary = run_hook("probe_order", [])
		var h7_order_ok: bool = (hmod.order_log as Array) == ["high", "low"] and str(h7_ord_ctx.get("name", "")) == "probe_order" and str(h7_ord_ctx.get("mod_id", "x")) == ""
		report.append(["API 8: run_hook runs handlers by priority then registration order", h7_order_ok, str(hmod.order_log)])
		var h7_con_out: String = run_console_command("probehook abc 123")
		var h7_con_normal: String = run_console_command("echo still-here")
		var h7_console_ok: bool = h7_con_out == "hooked:abc 123" and h7_con_normal.find("still-here") >= 0
		report.append(["API 8: console_input hook intercepts matching lines, normal commands untouched", h7_console_ok, "out='%s' normal='%s'" % [h7_con_out, h7_con_normal]])
		var h7_frames_before: int = int(hmod.frames)
		var h7_ticks_before: int = int(hmod.ticks)
		var h7_ptick_before: int = int(hmod.ptick)
		var h7_physics_before: int = int(hmod.physics_ticks)
		await get_tree().process_frame
		await get_tree().process_frame
		await get_tree().physics_frame
		await get_tree().physics_frame
		var h7_tick_ok: bool = int(hmod.frames) > h7_frames_before and int(hmod.ticks) > h7_ticks_before and int(hmod.ptick) > h7_ptick_before and int(hmod.physics_ticks) > h7_physics_before
		report.append(["API 8: frame / physics_frame hooks and _on_tick / _on_physics_tick advance", h7_tick_ok, "frames=%d->%d ticks=%d->%d phys=%d->%d physics_ticks=%d->%d" % [h7_frames_before, int(hmod.frames), h7_ticks_before, int(hmod.ticks), h7_ptick_before, int(hmod.ptick), h7_physics_before, int(hmod.physics_ticks)]])
		var h7_node_ref = hmod.node_added
		var h7_engine_ok: bool = h7_node_ref != null and is_instance_valid(h7_node_ref) and h7_node_ref.get_parent() != null and str(h7_node_ref.name) == "ProbeEngineNode" and (hmod.get_engine_nodes() as Array).size() == 1
		var h7_inst_node: Node = hmod.instantiate_scene("res://objects/items/item.tscn")
		var h7_inst_ok: bool = h7_inst_node != null and hmod.instantiate_scene("res://nope/missing.tscn") == null
		if h7_inst_node != null:
			h7_inst_node.free()
		var h7_helpers_ok: bool = hmod.get_tree() != null and hmod.get_scene_root() == get_tree().root and hmod.get_autoload("ModLoader") == self and hmod.get_game_node("/root/ModLoader") == self and hmod.get_autoload("NoSuchAutoloadZ") == null and hmod.get_nodes_in_group("__no_such_group__") is Array
		report.append(["API 8: engine access helpers (tree, autoload, game node, groups, instantiate_scene)", h7_helpers_ok and h7_inst_ok, "helpers=%s instantiate=%s" % [str(h7_helpers_ok), str(h7_inst_ok)]])
		report.append(["API 8: add_engine_node attaches a mod-owned node to the live tree", h7_engine_ok, "node=%s" % str(h7_node_ref.name if h7_node_ref != null and is_instance_valid(h7_node_ref) else "none")])
		var h7_frame_count: int = hmod.get_hook_count("frame")
		var h7_unreg_ok: bool = !hmod.unregister_hook("frame", Callable(hmod, "_on_pframe")) and hmod.unregister_hook("frame", Callable(hmod, "_on_frame")) and hmod.get_hook_count("frame") == h7_frame_count - 1 and hmod.register_hook("frame", Callable(hmod, "_on_frame"), 0) and hmod.get_hook_count("frame") == h7_frame_count
		report.append(["API 8: unregister_hook removes one handler and re-register restores it", h7_unreg_ok, "frame_hooks=%d" % hmod.get_hook_count("frame")])
		_selftest_hook_edges(hmod, report)
		await get_tree().process_frame
		await get_tree().process_frame
		var h7_remaining: int = _hooks.counts_by_owner().get("user_selftest_hooks", 0)
		var h7_cleaned_ok: bool = !_active.has("user_selftest_hooks") and h7_remaining == 0 and (h7_node_ref == null or !is_instance_valid(h7_node_ref)) and get_engine_nodes("user_selftest_hooks").is_empty()
		var h7_after_console: String = run_console_command("probehook x")
		var h7_after_ok: bool = h7_after_console.find("probehook") >= 0 and h7_after_console.find("hooked:") < 0
		report.append(["API 8: disabling a mod drops its hooks + frees its engine nodes", h7_cleaned_ok and h7_after_ok, "hooks=%d node_freed=%s console='%s'" % [h7_remaining, str(h7_node_ref == null or !is_instance_valid(h7_node_ref)), h7_after_console.left(40)]])
	for probe_name in ["selftest_dep", "selftest_dep_child", "selftest_api", "selftest_missing", "selftest_cycle_a", "selftest_cycle_b", "selftest_cfg", "selftest_hooks"]:
		_remove_probe_mod(probe_name)
	reload_mods()
	await get_tree().process_frame
	# validation warning: duplicate control key ignored + recorded
	register_control(peer_mod_id, {"type": "toggle", "key": "level", "label": "Dup", "default": false})
	var dup_warn_ok: bool = false
	for w in get_mod_warnings(peer_mod_id):
		if str(w).contains("duplicate control key"):
			dup_warn_ok = true
	report.append(["duplicate control key warned + ignored", dup_warn_ok, "warnings=%s" % str(get_mod_warnings(peer_mod_id))])
	reload_mods()
	await get_tree().process_frame

	# mod UI integration: add_menu_tab + add_pause_entry owned by a probe mod
	_make_probe_mod("selftest_ui", "func _init() -> void:\n\tmod_name = \"Probe UI\"\n\tdefault_enabled = true\n\nfunc _on_enable() -> void:\n\tadd_menu_tab(\"Probe Tab\", _build_tab)\n\tadd_pause_entry(\"PROBE ACTION\", _on_probe_action)\n\nfunc _build_tab(content) -> void:\n\tvar label = Label.new()\n\tlabel.name = \"probe_label\"\n\tlabel.text = \"hello from probe\"\n\tcontent.add_child(label)\n\nfunc _on_probe_action() -> void:\n\tpass\n")
	reload_mods()
	await get_tree().process_frame
	var ui_entry: Dictionary = _mod_tabs.get("Probe Tab", {})
	var probe_page = ui_entry.get("page")
	var probe_btn = ui_entry.get("button")
	var ui_injected: bool = probe_page != null and is_instance_valid(probe_page) and probe_btn != null and is_instance_valid(probe_btn)
	report.append(["mod adds main-menu tab + button", ui_injected, "title=Probe Tab"])
	var ui_opens: bool = false
	if ui_injected:
		Globals.main.main_menu.switch_tab(probe_page.get_index())
		await get_tree().create_timer(0.8).timeout
		ui_opens = probe_page.content != null and probe_page.content.get_node_or_null("probe_label") != null
		Globals.main.main_menu.switch_tab(0)
		await get_tree().create_timer(0.6).timeout
	report.append(["mod tab builder fills content when opened", ui_opens, ""])

	# online-safety guard: mods with online_safe=false are disabled in online lobbies and restored offline
	_make_probe_mod("selftest_unsafe", "func _init() -> void:\n\tmod_name = \"Probe Unsafe\"\n\tonline_safe = false\n\tdefault_enabled = true\n\nfunc _on_enable() -> void:\n\tpass\n")
	reload_mods()
	await get_tree().process_frame
	var unsafe_started: bool = _active.has("user_selftest_unsafe")
	Network.lobby_id = 999999999
	Network.is_offline_lobby = false
	_enforce_online_safety(true)
	var unsafe_blocked: bool = !_active.has("user_selftest_unsafe") and get_mod_reason("user_selftest_unsafe").contains("online-safe")
	set_mod_enabled("user_selftest_unsafe", true)
	var unsafe_refused: bool = !_active.has("user_selftest_unsafe") and get_mod_reason("user_selftest_unsafe").contains("online-safe")
	Network.lobby_id = 0
	Network.is_offline_lobby = false
	_enforce_online_safety(false)
	var unsafe_restored: bool = _active.has("user_selftest_unsafe") and get_mod_reason("user_selftest_unsafe").is_empty()
	report.append(["online-safety guard blocks non-safe mods in online lobbies", unsafe_started and unsafe_blocked and unsafe_refused and unsafe_restored, "started=%s blocked=%s refused=%s restored=%s" % [str(unsafe_started), str(unsafe_blocked), str(unsafe_refused), str(unsafe_restored)]])
	_remove_probe_mod("selftest_unsafe")

	# profiles + hot reload (before entering the world)
	var lf_fov_before: float = float(get_value(lf_id, "fov_value", 85.0))
	save_profile("selftest")
	set_value(lf_id, "fov_value", 101.0)
	var prof_apply_ok: bool = apply_profile("selftest") and is_equal_approx(float(get_value(lf_id, "fov_value", 0.0)), lf_fov_before)
	report.append(["profile saves and restores values", prof_apply_ok, "fov_value 101.0 -> %.1f" % float(get_value(lf_id, "fov_value", 0.0))])
	delete_profile("selftest")
	report.append(["profile deleted", !get_profile_names().has("selftest"), "profiles=%s" % str(get_profile_names())])
	# partial profile apply: only listed mods change, values merge into current state
	profiles["selftest_partial"] = {"enabled": {lf_id: true}, "values": {lf_id: {"fov_value": 77.0}}}
	set_value(peer_mod_id, "level", 0.44)
	var partial_ok: bool = apply_profile("selftest_partial", true) and is_equal_approx(float(get_value(lf_id, "fov_value", 0.0)), 77.0) and is_equal_approx(float(get_value(peer_mod_id, "level", 0.0)), 0.44) and _active.has(lf_id) and float(get_value(lf_id, "time_scale", 0.0)) > 0.0
	delete_profile("selftest_partial")
	set_value(lf_id, "fov_value", 85.0)
	report.append(["partial profile only touches its mods", partial_ok, "lf_fov=%s peer_level=%s" % [str(get_value(lf_id, "fov_value", 0.0)), str(get_value(peer_mod_id, "level", 0.0))]])
	reload_mods()
	await get_tree().process_frame
	await get_tree().process_frame
	var reload_ok: bool = _active.has(peer_mod_id) and _active.has(lf_id) and mod_controls.get(peer_mod_id, []).size() == peer_mod_controls and mod_controls.get(lf_id, []).size() >= 12
	report.append(["hot reload re-reads mods from disk", reload_ok, "mods=%d" % mods.size()])

	if peer_mod_id != "":
		set_mod_enabled(peer_mod_id, false)
		var disabled_ok: bool = !_active.has(peer_mod_id) and get_mod(peer_mod_id).process_mode == Node.PROCESS_MODE_DISABLED
		set_mod_enabled(peer_mod_id, true)
		await get_tree().process_frame
		report.append(["disable / enable cycle", disabled_ok and _active.has(peer_mod_id) and mod_controls.get(peer_mod_id, []).size() == peer_mod_controls, "controls=%d" % mod_controls.get(peer_mod_id, []).size()])

	# config robustness: type coercion + unknown-key pruning on enable/replay
	if lf_id != "":
		set_mod_enabled(lf_id, false)
		if !mod_states.has(lf_id):
			mod_states[lf_id] = {}
		mod_states[lf_id]["time_scale"] = "0.5"
		mod_states[lf_id]["fov_value"] = 9999.0
		mod_states[lf_id]["tp_smooth"] = 0
		mod_states[lf_id]["stale_unknown_key"] = 123
		set_mod_enabled(lf_id, true)
		await get_tree().process_frame
		var coerce_ok: bool = typeof(get_value(lf_id, "time_scale", null)) == TYPE_FLOAT and is_equal_approx(float(get_value(lf_id, "time_scale", 0.0)), 0.5) and is_equal_approx(float(get_value(lf_id, "fov_value", 0.0)), 120.0) and typeof(get_value(lf_id, "tp_smooth", null)) == TYPE_BOOL and get_value(lf_id, "tp_smooth", true) == false and !mod_states.get(lf_id, {}).has("stale_unknown_key")
		report.append(["control values coerced + unknown keys pruned", coerce_ok, "time_scale=%s fov_value=%s tp_smooth=%s stale_kept=%s" % [str(get_value(lf_id, "time_scale", null)), str(get_value(lf_id, "fov_value", null)), str(get_value(lf_id, "tp_smooth", null)), str(mod_states.get(lf_id, {}).has("stale_unknown_key"))]])
		set_value(lf_id, "time_scale", 1.0)
		set_value(lf_id, "fov_value", 85.0)
		set_value(lf_id, "tp_smooth", true)

	# diagnostics: per-mod log ring buffer + single-mod hot reload
	var log_peer = get_mod(peer_mod_id)
	if log_peer != null:
		log_peer.log_msg("selftest log line")
	var logs: Array = get_mod_logs(peer_mod_id)
	var log_ok: bool = logs.size() >= 1 and str(logs[-1]).contains("selftest log line")
	report.append(["per-mod log buffer captures log_msg", log_ok, "lines=%d" % logs.size()])
	var peer_old_id: int = log_peer.get_instance_id() if log_peer != null else 0
	var lf_old_id: int = get_mod(lf_id).get_instance_id()
	var reload_one_ok: bool = reload_mod(peer_mod_id)
	await get_tree().process_frame
	var peer_after = get_mod(peer_mod_id)
	var single_ok: bool = reload_one_ok and peer_after != null and peer_after.get_instance_id() != peer_old_id and _active.has(peer_mod_id) and get_mod(lf_id).get_instance_id() == lf_old_id and get_mod_logs(peer_mod_id).is_empty() and mod_controls.get(peer_mod_id, []).size() == peer_mod_controls
	report.append(["reload_mod reloads one mod, others untouched", single_ok, "new=%s active=%s logs=%d controls=%d other_same=%s" % [str(peer_after != null and peer_after.get_instance_id() != peer_old_id), str(_active.has(peer_mod_id)), get_mod_logs(peer_mod_id).size(), mod_controls.get(peer_mod_id, []).size(), str(get_mod(lf_id).get_instance_id() == lf_old_id)]])
	report.append(["reload_mod unknown id returns false", reload_mod("does_not_exist_xyz") == false, ""])

	# hot reload safety: a new script that fails to load never removes a working mod
	var rl_probe_folder: String = "selftest_reload"
	var probe_id: String = "user_selftest_reload"
	var probe_valid: String = "func _init() -> void:\n\tmod_name = \"Probe Reload\"\n\tdefault_enabled = true\n\nfunc _on_enable() -> void:\n\tpass\n"
	_make_probe_mod(rl_probe_folder, probe_valid)
	reload_mods()
	await get_tree().process_frame
	var probe_active0: bool = is_mod_enabled(probe_id)
	var broken_file: FileAccess = FileAccess.open(ProjectSettings.globalize_path(USER_DIR.path_join(rl_probe_folder).path_join("mod.gd")), FileAccess.WRITE)
	if broken_file != null:
		broken_file.store_string("extends Node\n")
		broken_file.close()
	var single_kept: bool = !reload_mod(probe_id) and is_mod_enabled(probe_id) and get_mod(probe_id) != null
	var previous_plan := get_dependency_plan()
	report.append(["reload explains a failed replacement", str(previous_plan.kept_previous.get(probe_id, "")).begins_with("Expected a ModBase script") and !previous_plan.rejected.has(probe_id), ""])
	reload_mods()
	await get_tree().process_frame
	var all_kept: bool = is_mod_enabled(probe_id) and get_mod(probe_id) != null and get_mod_warnings(probe_id).has("reload failed: kept the previous version")
	report.append(["reload all keeps the fallback reason", get_dependency_plan().kept_previous.has(probe_id) and run_console_command("mods").contains(probe_id + " kept its previous version"), ""])
	_make_probe_mod(rl_probe_folder, probe_valid)
	var fixed_ok: bool = reload_mod(probe_id) and is_mod_enabled(probe_id)
	report.append(["fixed script clears the fallback reason", !get_dependency_plan().kept_previous.has(probe_id), ""])
	var manifest := USER_DIR.path_join(rl_probe_folder).path_join("items.json")
	var invalid := FileAccess.open(manifest, FileAccess.WRITE)
	invalid.store_string("{}")
	invalid.close()
	var duplicate := USER_DIR.path_join("selftest_duplicate.gd")
	_make_probe_mod("selftest_duplicate", probe_valid)
	var extra := FileAccess.open(duplicate, FileAccess.WRITE)
	extra.store_string("extends Node")
	extra.close()
	_make_probe_mod("selftest bad", probe_valid)
	_make_probe_mod("selftest_wrong", "")
	var wrong := FileAccess.open(USER_DIR.path_join("selftest_wrong/mod.gd"), FileAccess.WRITE)
	wrong.store_string("extends Node")
	wrong.close()
	reload_mods()
	var failures: Dictionary = get_dependency_plan().rejected
	report.append(["invalid pack cannot reuse saved script", get_mod(probe_id) == null and str(failures.get(probe_id, "")).begins_with("invalid items.json"), ""])
	report.append(["duplicate file and folder are skipped", get_mod("user_selftest_duplicate") == null and get_mod_reason("user_selftest_duplicate").begins_with("duplicate mod identifier"), ""])
	report.append(["invalid ID and base class have separate reasons", get_mod_reason("user_selftest bad").begins_with("Invalid mod ID") and get_mod_reason("user_selftest_wrong").begins_with("Expected a ModBase script"), ""])
	DirAccess.remove_absolute(duplicate)
	for folder in ["selftest_duplicate", "selftest bad", "selftest_wrong"]: _remove_probe_mod(folder)
	preload("res://tests/v3_selftest.gd").run(self, report)
	_remove_probe_mod(rl_probe_folder)
	reload_mods()
	await get_tree().process_frame
	var probe_removed: bool = get_mod(probe_id) == null
	report.append(["hot reload keeps the previous version when a new script is broken", probe_active0 and single_kept and all_kept and fixed_ok and probe_removed, "active=%s single_kept=%s all_kept=%s fixed=%s removed=%s" % [str(probe_active0), str(single_kept), str(all_kept), str(fixed_ok), str(probe_removed)]])
	await preload("res://tests/compat_gameplay.gd").run(self, report)
	await preload("res://tests/recovery_gameplay.gd").run(self, report)
	await preload("res://tests/performance_gameplay.gd").reload_stress(self, report)

	# custom item registry: runtime .glb import, item pack manifest, validation
	var item_probe_dir: String = USER_DIR.path_join("selftest_items")
	DirAccess.make_dir_recursive_absolute(item_probe_dir)
	var probe_glb_ok: bool = false
	var cube_root: Node3D = Node3D.new()
	cube_root.name = "probe_cube"
	var cube_mi: MeshInstance3D = MeshInstance3D.new()
	cube_mi.name = "mesh"
	var cube_mesh: BoxMesh = BoxMesh.new()
	cube_mesh.size = Vector3(0.2, 0.12, 0.16)
	cube_mi.mesh = cube_mesh
	cube_root.add_child(cube_mi)
	cube_mi.owner = cube_root
	var cube_doc: GLTFDocument = GLTFDocument.new()
	var cube_state: GLTFState = GLTFState.new()
	if cube_doc.append_from_scene(cube_root, cube_state) == OK:
		var cube_bytes: PackedByteArray = cube_doc.generate_buffer(cube_state)
		var cube_file: FileAccess = FileAccess.open(item_probe_dir.path_join("cube.glb"), FileAccess.WRITE)
		if cube_file != null and cube_bytes.size() > 0:
			cube_file.store_buffer(cube_bytes)
			cube_file.close()
			probe_glb_ok = true
	cube_root.free()
	var probe_manifest: Dictionary = {"items": [{"id": "cube", "name": "Probe Cube", "description": "selftest item", "model": "cube.glb", "mass": 0.6, "carry_mass": 0.6, "inventory_size": 1, "icon_type": "utility", "hand": "R", "scale": 1.0}]}
	var probe_manifest_file: FileAccess = FileAccess.open(item_probe_dir.path_join("items.json"), FileAccess.WRITE)
	if probe_manifest_file != null:
		probe_manifest_file.store_string(JSON.stringify(probe_manifest))
		probe_manifest_file.close()
	var probe_mod_src: String = "extends \"res://mods/mod_base.gd\"\n\nfunc _init() -> void:\n\tmod_name = \"Probe Items\"\n\tdefault_enabled = true\n\trequires_api = 6\n\nfunc _on_enable() -> void:\n\tregister_item_manifest()\n\tregister_item(\"probe_melee\", {\"model\": \"cube.glb\", \"name\": \"Probe Melee\", \"behavior\": \"melee\", \"behavior_opts\": {\"damage\": 2.5, \"damage_type\": \"sharp\"}})\n\tregister_item(\"probe_med\", {\"model\": \"cube.glb\", \"name\": \"Probe Med\", \"behavior\": \"medicine\", \"behavior_opts\": {\"use_time\": 1.5, \"heal_type\": \"medkit\"}, \"max_bullets\": 3, \"icon\": \"icon.png\", \"effects\": {\"heal_puff\": {\"amount\": 12}}})\n\tregister_item(\"probe_script\", {\"model\": \"cube.glb\", \"name\": \"Probe Script\", \"script\": \"custom_item.gd\"})\n\tregister_item(\"probe_fx\", {\"model\": \"cube.glb\", \"name\": \"Probe FX\", \"behavior\": \"melee\", \"effects\": {\"swing_trail\": {\"amount\": 30, \"color\": [1.0, 0.5, 0.2]}, \"idle_glow\": true, \"throw_trail\": true}, \"particle_scene\": \"fx.tscn\"})\n\tregister_item(\"probe_gun\", {\"model\": \"cube.glb\", \"name\": \"Probe Gun\", \"behavior\": \"weapon\", \"behavior_opts\": {\"automatic\": false, \"bullet_type\": \"pistol\", \"bullet_velocity\": 90.0, \"firing_speed\": 0.25, \"magazine_size\": 8, \"reload_time\": 1.2}, \"effects\": {\"muzzle_flash\": {\"amount\": 20}}})\n\tregister_item(\"probe_helper\", {\"model\": \"cube.glb\", \"name\": \"Probe Helper\", \"script\": \"helper_item.gd\"})\n"
	var probe_custom_f: FileAccess = FileAccess.open(item_probe_dir.path_join("custom_item.gd"), FileAccess.WRITE)
	if probe_custom_f != null:
		probe_custom_f.store_string("extends Item\n\nvar custom_flag: bool = true\n\nfunc _ready() -> void:\n\tsuper()\n")
		probe_custom_f.close()
	var probe_bad_f: FileAccess = FileAccess.open(item_probe_dir.path_join("bad_item.gd"), FileAccess.WRITE)
	if probe_bad_f != null:
		probe_bad_f.store_string("extends Node\n")
		probe_bad_f.close()
	var probe_fx_f: FileAccess = FileAccess.open(item_probe_dir.path_join("fx.tscn"), FileAccess.WRITE)
	if probe_fx_f != null:
		probe_fx_f.store_string("[gd_scene format=3]\n\n[node name=\"fx\" type=\"GPUParticles3D\"]\namount = 4\nlifetime = 0.5\n")
		probe_fx_f.close()
	var probe_bad_fx_f: FileAccess = FileAccess.open(item_probe_dir.path_join("bad_fx.tscn"), FileAccess.WRITE)
	if probe_bad_fx_f != null:
		probe_bad_fx_f.store_string("[gd_scene format=3]\n\n[node name=\"bad_fx\" type=\"Node3D\"]\n")
		probe_bad_fx_f.close()
	var probe_helper_f: FileAccess = FileAccess.open(item_probe_dir.path_join("helper_item.gd"), FileAccess.WRITE)
	if probe_helper_f != null:
		probe_helper_f.store_string("extends \"res://mods/mod_item_base.gd\"\n\nfunc helper_ping() -> String:\n\treturn \"pong\"\n\nfunc helper_cd_test() -> bool:\n\tvar a: bool = mod_item_try_cooldown(\"t\", 60.0)\n\tvar b: bool = mod_item_try_cooldown(\"t\", 60.0)\n\tmod_item_start_cooldown(\"t\", 0.0)\n\treturn a and !b and mod_item_cooldown_ready(\"t\")\n")
		probe_helper_f.close()
	var probe_icon_img: Image = Image.create(8, 8, false, Image.FORMAT_RGBA8)
	probe_icon_img.fill(Color(0.85, 0.6, 0.2, 1.0))
	probe_icon_img.save_png(item_probe_dir.path_join("icon.png"))
	# whole-character probe mod: rigid cube GLB + retarget rig GLB (round-tripped vanilla rig)
	var chars_probe_dir: String = USER_DIR.path_join("selftest_chars")
	DirAccess.make_dir_recursive_absolute(chars_probe_dir)
	var probe_cube_bytes: PackedByteArray = FileAccess.get_file_as_bytes(item_probe_dir.path_join("cube.glb"))
	var chars_model_f: FileAccess = FileAccess.open(chars_probe_dir.path_join("model.glb"), FileAccess.WRITE)
	if chars_model_f != null:
		chars_model_f.store_buffer(probe_cube_bytes)
		chars_model_f.close()
	var probe_rig_glb_ok: bool = false
	var rig_src_ps = load("res://assets/models/human/demo_man_v2.fbx")
	if rig_src_ps != null and rig_src_ps is PackedScene:
		var rig_src_node: Node = (rig_src_ps as PackedScene).instantiate()
		if rig_src_node != null:
			var rig_doc: GLTFDocument = GLTFDocument.new()
			var rig_state: GLTFState = GLTFState.new()
			var rig_append_err: int = rig_doc.append_from_scene(rig_src_node, rig_state)
			var rig_out_path: String = ProjectSettings.globalize_path(chars_probe_dir.path_join("rig.glb"))
			var rig_write_err: int = rig_doc.write_to_filesystem(rig_state, rig_out_path) if rig_append_err == OK else FAILED
			probe_rig_glb_ok = rig_append_err == OK and rig_write_err == OK and FileAccess.file_exists(chars_probe_dir.path_join("rig.glb"))
			rig_src_node.free()
	var chars_manifest: String = JSON.stringify({"characters": [
		{"id": "cube", "name": "Probe Rigid", "model": "model.glb", "mode": "rigid", "attach_bone": "hips", "fit_height": 1.8, "rotation": [90, 180, 0]},
		{"id": "rig", "name": "Probe Rig", "model": "rig.glb", "mode": "retarget", "fit_height": 1.8},
		{"id": "auto_rig", "name": "Probe Auto", "model": "rig.glb", "mode": "auto"},
		{"id": "auto_cube", "name": "Probe Auto Rigid", "model": "model.glb", "mode": "auto"},
		{"id": "mapped", "name": "Probe Mapped", "model": "rig.glb", "mode": "rigid", "fit_height": 1.8, "bone_map": {"hips": "hips", "head": "head", "upper_arm.L": "upper_arm_L"}},
		{"id": "v2rig", "name": "Probe V2 Rig", "model": "rig.glb", "mode": "retarget", "fit_height": 1.8, "version": 2,
			"sockets": {
				"hand_l": {"bone": "hand_l", "pos": [0.02, 0.01, 0.03]},
				"hand_r": {"bone": "hand_r", "pos": [-0.02, 0.01, 0.03]},
				"stow_l": {"pos": [0.31, 1.08, -0.42]},
				"stow_r": {"pos": [-0.31, 1.08, -0.42]},
				"back": {"pos": [0.0, 1.36, -0.47]},
				"eyes": {"pos": [0.0, 1.62, 0.12]}
			},
			"collision": {"mode": "proxy", "shapes": [
				{"type": "box", "bone": "hips", "pos": [0.0, 1.02, 0.0], "size": [0.42, 0.26, 0.30]},
				{"type": "capsule", "bone": "head", "pos": [0.0, 1.66, 0.0], "radius": 0.12, "height": 0.30},
				{"type": "box", "bone": "head", "pos": [0.0, 1.74, 0.06], "size": [0.20, 0.10, 0.20]},
				{"type": "sphere", "bone": "hand_l", "pos": [0.34, 0.98, 0.10], "radius": 0.08}
			]}
		}
	]})
	var chars_manifest_f: FileAccess = FileAccess.open(chars_probe_dir.path_join("characters.json"), FileAccess.WRITE)
	if chars_manifest_f != null:
		chars_manifest_f.store_string(chars_manifest)
		chars_manifest_f.close()
	var chars_mod_src: String = "extends \"res://mods/mod_base.gd\"\n\nfunc _init() -> void:\n\tmod_name = \"Probe Characters\"\n\tdefault_enabled = true\n\trequires_api = 6\n\nfunc _on_enable() -> void:\n\tregister_character_manifest()\n"
	var chars_mod_f: FileAccess = FileAccess.open(chars_probe_dir.path_join("mod.gd"), FileAccess.WRITE)
	if chars_mod_f != null:
		chars_mod_f.store_string(chars_mod_src)
		chars_mod_f.close()
	var probe_mod_file: FileAccess = FileAccess.open(item_probe_dir.path_join("mod.gd"), FileAccess.WRITE)
	if probe_mod_file != null:
		probe_mod_file.store_string(probe_mod_src)
		probe_mod_file.close()
	reload_mods()
	await get_tree().process_frame
	var probe_item_key: String = "user_selftest_items:cube"
	var reg_keys: Array = []
	for it in get_registered_items():
		reg_keys.append(str(it.get("key", "")))
	var item_probe_mod_ok: bool = get_mod("user_selftest_items") != null and is_mod_enabled("user_selftest_items")
	var item_bad_ok: bool = register_mod_item("user_selftest_items", "cube", {"model": "cube.glb"}) == false and register_mod_item("user_selftest_items", "bad_obj", {"model": "cube.obj"}) == false and register_mod_item("user_selftest_items", "no_model", {}) == false and register_mod_item("user_selftest_items", "missing_file", {"model": "nope.glb"}) == false and register_mod_item("no_such_mod_xyz", "thing", {"model": "cube.glb"}) == false
	var item_warn_ok: bool = false
	for w in get_mod_warnings("user_selftest_items"):
		if str(w).contains("item 'bad_obj'") and str(w).contains(".glb"):
			item_warn_ok = true
	var item_reg_ok: bool = probe_glb_ok and item_probe_mod_ok and reg_keys.has(probe_item_key) and item_bad_ok and item_warn_ok and !Globals.object_list.has(probe_item_key)
	# behaviour layer: vanilla melee / medicine templates, custom Item script, icon, refusals
	var melee_entry: Dictionary = MOD_ITEMS.get_entry("user_selftest_items:probe_melee")
	var med_entry: Dictionary = MOD_ITEMS.get_entry("user_selftest_items:probe_med")
	var scr_entry: Dictionary = MOD_ITEMS.get_entry("user_selftest_items:probe_script")
	var bad_script_ok: bool = register_mod_item("user_selftest_items", "bad_script", {"model": "cube.glb", "script": "bad_item.gd"}) == false and register_mod_item("user_selftest_items", "both_beh", {"model": "cube.glb", "script": "custom_item.gd", "behavior": "melee"}) == false and register_mod_item("user_selftest_items", "bad_beh", {"model": "cube.glb", "behavior": "laser"}) == false and register_mod_item("user_selftest_items", "bad_dtype", {"model": "cube.glb", "behavior": "melee", "behavior_opts": {"damage_type": "plasma"}}) == false
	var melee_node: Node = melee_entry.scene.instantiate() if !melee_entry.is_empty() else null
	var med_node: Node = med_entry.scene.instantiate() if !med_entry.is_empty() else null
	var scr_node: Node = scr_entry.scene.instantiate() if !scr_entry.is_empty() else null
	MOD_ITEMS.post_instantiate(med_node)
	var melee_tpl_ok: bool = melee_node != null and melee_node is Melee and melee_node.has_node("hurtcast") and melee_node.has_node("swing_sfx") and melee_node.has_node("woosh_sfx") and is_equal_approx(float(melee_node.damage), 2.5) and int(melee_node.damage_type) == 1 and (melee_node.get_node("hurtcast") as ShapeCast3D).collision_mask == 215
	var med_tpl_ok: bool = med_node != null and med_node is Medicine and med_node.has_node("buffer_timer") and med_node.has_node("use_sfx") and med_node.has_node("looping_sfx") and is_equal_approx(float(med_node.use_time), 1.5) and int(med_node.type) == 1 and int(med_node.max_bullets) == 3 and bool(med_node.disable_on_empty) and med_node.is_connected("hold_primary_action", Callable(med_node, "_on_hold_primary_action")) and med_entry.get("icon") is Texture2D and int(med_node.icon_type) == 5
	var scr_tpl_ok: bool = scr_node != null and scr_node is Item and scr_node.get_script() != null and str((scr_node.get_script() as GDScript).resource_path) == item_probe_dir.path_join("custom_item.gd") and bool(scr_node.get("custom_flag"))
	report.append(["item behaviours: melee + medicine templates, custom Item script, icon, refusals", melee_tpl_ok and med_tpl_ok and scr_tpl_ok and bad_script_ok, "melee=%s medicine=%s script=%s refusals=%s" % [str(melee_tpl_ok), str(med_tpl_ok), str(scr_tpl_ok), str(bad_script_ok)]])
	if melee_node != null:
		melee_node.free()
	if med_node != null:
		med_node.free()
	if scr_node != null:
		scr_node.free()
	# FX layer: built-in presets (swing_trail / heal_puff) + custom particle_scene + refusals
	var fx_entry: Dictionary = MOD_ITEMS.get_entry("user_selftest_items:probe_fx")
	var fx_node: Node = fx_entry.scene.instantiate() if !fx_entry.is_empty() else null
	var fx_preset: GPUParticles3D = fx_node.get_node_or_null("fx_swing_trail") as GPUParticles3D if fx_node != null else null
	var fx_custom: Node = fx_node.get_node_or_null("fx_custom") if fx_node != null else null
	var fx_preset_ok: bool = fx_preset != null and fx_preset.process_material is ParticleProcessMaterial and fx_preset.draw_pass_1 != null and !fx_preset.emitting and str(fx_preset.get("mode")) == "swing_trail" and fx_preset.get_script() != null and int(fx_preset.amount) == 30
	if fx_preset != null and fx_preset.process_material is ParticleProcessMaterial:
		var fx_ramp = (fx_preset.process_material as ParticleProcessMaterial).color_ramp
		if fx_ramp is GradientTexture1D and fx_ramp.gradient != null and fx_ramp.gradient.colors.size() > 0:
			var fx_col: Color = fx_ramp.gradient.colors[0]
			fx_preset_ok = fx_preset_ok and absf(fx_col.r - 1.0) < 0.01 and absf(fx_col.g - 0.5) < 0.01 and absf(fx_col.b - 0.2) < 0.01
		else:
			fx_preset_ok = false
	else:
		fx_preset_ok = false
	var fx_drive_ok: bool = false
	if fx_preset != null and fx_node != null:
		fx_node.set("held_direction", Vector2(0.5, 0.0))
		fx_preset._physics_process(0.016)
		var fx_on: bool = fx_preset.emitting
		fx_node.set("held_direction", Vector2.ZERO)
		fx_preset._physics_process(0.016)
		fx_drive_ok = fx_on and !fx_preset.emitting
	var fx_custom_ok: bool = fx_custom != null and fx_custom is GPUParticles3D and int((fx_custom as GPUParticles3D).amount) == 4
	var fx_idle: GPUParticles3D = fx_node.get_node_or_null("fx_idle_glow") as GPUParticles3D if fx_node != null else null
	var fx_throw: GPUParticles3D = fx_node.get_node_or_null("fx_throw_trail") as GPUParticles3D if fx_node != null else null
	var fx_extra_ok: bool = fx_idle != null and fx_throw != null
	if fx_idle != null:
		fx_idle._physics_process(0.016)
		fx_extra_ok = fx_extra_ok and fx_idle.emitting
	if fx_throw != null and fx_node != null:
		fx_node.set("linear_velocity", Vector3(5.0, 0.0, 0.0))
		fx_throw._physics_process(0.016)
		var throw_on: bool = fx_throw.emitting
		fx_node.set("linear_velocity", Vector3.ZERO)
		fx_throw._physics_process(0.016)
		fx_extra_ok = fx_extra_ok and throw_on and !fx_throw.emitting
	var med_fx_node: Node = med_entry.scene.instantiate() if !med_entry.is_empty() else null
	var med_fx: GPUParticles3D = med_fx_node.get_node_or_null("fx_heal_puff") as GPUParticles3D if med_fx_node != null else null
	var med_fx_ok: bool = med_fx != null and med_fx.process_material is ParticleProcessMaterial and str(med_fx.get("mode")) == "heal_puff" and int(med_fx.amount) == 12
	if med_fx != null and med_fx_node != null:
		med_fx_node.set("trying_to_heal", true)
		med_fx._physics_process(0.016)
		med_fx_ok = med_fx_ok and med_fx.emitting
		med_fx_node.set("trying_to_heal", false)
		med_fx._physics_process(0.016)
		med_fx_ok = med_fx_ok and !med_fx.emitting
	if med_fx_node != null:
		med_fx_node.free()
	var fx_refuse_ok: bool = register_mod_item("user_selftest_items", "bad_fx_name", {"model": "cube.glb", "effects": ["laser_trail"]}) == false and register_mod_item("user_selftest_items", "bad_fx_ext", {"model": "cube.glb", "particle_scene": "fx.txt"}) == false and register_mod_item("user_selftest_items", "bad_fx_missing", {"model": "cube.glb", "particle_scene": "nope.tscn"}) == false and register_mod_item("user_selftest_items", "bad_fx_scene", {"model": "cube.glb", "particle_scene": "bad_fx.tscn"}) == false and register_mod_item("user_selftest_items", "bad_fx_type", {"model": "cube.glb", "effects": 42}) == false and register_mod_item("user_selftest_items", "bad_fx_opt", {"model": "cube.glb", "effects": {"swing_trail": {"nope": 1}}}) == false and register_mod_item("user_selftest_items", "bad_fx_col", {"model": "cube.glb", "effects": {"swing_trail": {"color": "red"}}}) == false
	report.append(["item effects: 5 presets drive on use, per-effect overrides, custom particle_scene, refusals", fx_preset_ok and fx_drive_ok and fx_custom_ok and fx_extra_ok and med_fx_ok and fx_refuse_ok, "preset=%s drive=%s custom=%s extra=%s heal=%s refusals=%s" % [str(fx_preset_ok), str(fx_drive_ok), str(fx_custom_ok), str(fx_extra_ok), str(med_fx_ok), str(fx_refuse_ok)]])

	# weapon template: vanilla Weapon scene + mod_item_weapon.gd, markers, stats, muzzle_flash FX
	var gun_entry: Dictionary = MOD_ITEMS.get_entry("user_selftest_items:probe_gun")
	var gun_node: Node = gun_entry.scene.instantiate() if !gun_entry.is_empty() else null
	var gun_script_ok: bool = gun_node != null and gun_node.get_script() != null and str((gun_node.get_script() as GDScript).resource_path) == "res://mods/mod_item_weapon.gd"
	var gun_ok: bool = gun_node != null and gun_node is Weapon and gun_script_ok and gun_node.has_method("RPC_reload_sequence") and gun_node.has_method("RPC_primary_action_sequence") and gun_node.has_node("muzzle_point/shooter") and gun_node.has_node("muzzle_point/muzzle_light") and gun_node.has_node("ejection_point") and gun_node.has_node("magazine_point") and gun_node.has_node("rack_point") and !bool(gun_node.get("automatic")) and int(gun_node.get("bullet_type")) == 0 and is_equal_approx(float(gun_node.get("bullet_velocity")), 90.0) and is_equal_approx(float(gun_node.get("firing_speed")), 0.25) and is_equal_approx(float(gun_node.get("reload_time")), 1.2) and int(gun_node.get("max_bullets")) == 8 and int(gun_node.get("bullets_left")) == 8 and (gun_node.get_node("muzzle_point") as Node3D).position.y > 0.05 and gun_node.has_node("fx_muzzle_flash") and (gun_node.get_node("fx_muzzle_flash") as GPUParticles3D).amount == 20
	var gun_refuse_ok: bool = register_mod_item("user_selftest_items", "bad_gun_type", {"model": "cube.glb", "behavior": "weapon", "behavior_opts": {"bullet_type": "plasma"}}) == false
	report.append(["item weapon template: Weapon scene, firing/reload script, markers, magazine, muzzle_flash FX, refusals", gun_ok and gun_refuse_ok, "weapon=%s script=%s refuse=%s" % [str(gun_ok), str(gun_script_ok), str(gun_refuse_ok)]])
	if gun_node != null:
		gun_node.free()

	# ModItem helper base for custom scripts
	var helper_entry: Dictionary = MOD_ITEMS.get_entry("user_selftest_items:probe_helper")
	var helper_node: Node = helper_entry.scene.instantiate() if !helper_entry.is_empty() else null
	if helper_node is Node3D:
		(helper_node as Node3D).rotation = Vector3(0.0, PI / 2.0, 0.0)
	var helper_ok: bool = helper_node != null and helper_node is Item and helper_node.has_method("helper_ping") and helper_node.has_method("mod_item_send") and helper_node.has_method("mod_item_try_cooldown") and helper_node.has_method("mod_item_throw") and helper_node.has_method("mod_item_net_effect") and str(helper_node.call("helper_ping")) == "pong" and bool(helper_node.call("helper_cd_test")) and helper_node.call("mod_item_owner_human") == null and helper_node.call("mod_item_owner_player") == null and !bool(helper_node.call("mod_item_is_held")) and Vector3.LEFT.is_equal_approx(helper_node.call("mod_item_held_forward"))
	report.append(["item custom script base (mod_item_base.gd): helpers + cooldown + owner lookup", helper_ok, "ok=%s" % str(helper_ok)])
	if helper_node != null:
		helper_node.free()

	# validation + pack export (zip) + console commands
	var val_one: Dictionary = validate_mod_item("user_selftest_items:probe_fx")
	var val_base: Dictionary = validate_mod_item(probe_item_key)
	var val_bad: Dictionary = validate_mod_item("nope:none")
	var val_ok: bool = bool(val_one.get("ok", false)) and bool(val_base.get("ok", false)) and !bool(val_bad.get("ok", true)) and !val_bad.get("problems", []).is_empty()
	var val_cmd: String = run_console_command("items validate " + probe_item_key)
	var val_cmd_ok: bool = val_cmd.contains("OK") and val_cmd.contains(probe_item_key)
	var exp_res: Dictionary = export_mod_pack("user_selftest_items", "selftest_items_export.zip")
	var exp_path: String = str(exp_res.get("path", ""))
	var exp_ok: bool = bool(exp_res.get("ok", false)) and int(exp_res.get("files", 0)) >= 4 and !exp_path.is_empty() and FileAccess.file_exists(exp_path)
	var zip_read_ok: bool = false
	if exp_ok:
		var zr: ZIPReader = ZIPReader.new()
		if zr.open(exp_path) == OK:
			zip_read_ok = zr.file_exists("mod.gd") and zr.file_exists("cube.glb") and zr.file_exists("helper_item.gd")
			zr.close()
	var exp_cmd: String = run_console_command("items export user_selftest_items selftest_items_cmd.zip")
	var exp_cmd_path: String = "user://mod_exports/selftest_items_cmd.zip"
	var exp_cmd_ok: bool = exp_cmd.contains("exported") and FileAccess.file_exists(exp_cmd_path)
	report.append(["item validation + pack export: validate_mod_item, items validate, items export zip", val_ok and val_cmd_ok and exp_ok and zip_read_ok and exp_cmd_ok, "validate=%s cmd=%s export=%s zip=%s export_cmd=%s" % [str(val_ok), str(val_cmd_ok), str(exp_ok), str(zip_read_ok), str(exp_cmd_ok)]])
	if !exp_path.is_empty() and FileAccess.file_exists(exp_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(exp_path))
	if FileAccess.file_exists(exp_cmd_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(exp_cmd_path))
	# characters: runtime GLB import, rigid + retarget registration, auto mode, refusals
	var char_keys: Array = []
	for ch in get_registered_characters():
		char_keys.append(str(ch.get("key", "")))
	var char_cube_entry: Dictionary = MOD_CHARACTERS.get_entry("user_selftest_chars:cube")
	var char_rig_entry: Dictionary = MOD_CHARACTERS.get_entry("user_selftest_chars:rig")
	var char_auto_rig_entry: Dictionary = MOD_CHARACTERS.get_entry("user_selftest_chars:auto_rig")
	var char_auto_cube_entry: Dictionary = MOD_CHARACTERS.get_entry("user_selftest_chars:auto_cube")
	var char_mapped_entry: Dictionary = MOD_CHARACTERS.get_entry("user_selftest_chars:mapped")
	var char_probe_mod_ok: bool = get_mod("user_selftest_chars") != null and is_mod_enabled("user_selftest_chars")
	var char_modes_ok: bool = str(char_cube_entry.get("mode", "")) == "rigid" and str(char_rig_entry.get("mode", "")) == "retarget" and str(char_auto_rig_entry.get("mode", "")) == "retarget" and str(char_auto_cube_entry.get("mode", "")) == "rigid" and str(char_mapped_entry.get("mode", "")) == "rigid" and (char_mapped_entry.get("bone_map", {}) as Dictionary).size() == 3 and probe_rig_glb_ok
	var char_val_ok: bool = bool(validate_mod_character("user_selftest_chars:cube").get("ok", false)) and bool(validate_mod_character("user_selftest_chars:rig").get("ok", false)) and !bool(validate_mod_character("nope:none").get("ok", true))
	var char_refuse_ok: bool = register_mod_character("user_selftest_chars", "bad_obj", {"model": "x.obj"}) == false and register_mod_character("user_selftest_chars", "bad_mode", {"model": "model.glb", "mode": "fly"}) == false and register_mod_character("user_selftest_chars", "bad_bone", {"model": "model.glb", "mode": "rigid", "attach_bone": "tail"}) == false and register_mod_character("user_selftest_chars", "no_model", {}) == false and register_mod_character("user_selftest_chars", "missing_file", {"model": "nope.glb"}) == false and register_mod_character("user_selftest_chars", "need_bones", {"model": "model.glb", "mode": "retarget"}) == false and register_mod_character("user_selftest_chars", "cube", {"model": "model.glb"}) == false and register_mod_character("no_such_mod_xyz", "thing", {"model": "model.glb"}) == false and register_mod_character("user_selftest_chars", "bad_map_bone", {"model": "rig.glb", "mode": "rigid", "bone_map": {"tail": "#0"}}) == false and register_mod_character("user_selftest_chars", "bad_map_idx", {"model": "rig.glb", "mode": "rigid", "bone_map": {"hips": "#999"}}) == false and register_mod_character("user_selftest_chars", "bad_map_name", {"model": "rig.glb", "mode": "rigid", "bone_map": {"hips": "nope_bone"}}) == false and register_mod_character("user_selftest_chars", "map_no_skel", {"model": "model.glb", "mode": "rigid", "bone_map": {"hips": "#0"}}) == false
	var chars_cmd_list: String = run_console_command("chars")
	var chars_cmd_val: String = run_console_command("chars validate user_selftest_chars:cube")
	var char_cmd_ok: bool = chars_cmd_list.contains("user_selftest_chars:cube") and chars_cmd_list.contains("mode=rigid") and chars_cmd_val.contains("OK")
	report.append(["characters: runtime GLB import, rigid/retarget/auto modes, validate, console, refusals", char_probe_mod_ok and char_keys.has("user_selftest_chars:cube") and char_keys.has("user_selftest_chars:rig") and char_modes_ok and char_val_ok and char_refuse_ok and char_cmd_ok, "mod=%s keys=%d modes=%s validate=%s refuse=%s cmd=%s" % [str(char_probe_mod_ok), char_keys.size(), str(char_modes_ok), str(char_val_ok), str(char_refuse_ok), str(char_cmd_ok)]])
	var char_cube_aabb: AABB = char_cube_entry.get("aabb", AABB())
	var char_rig_aabb: AABB = char_rig_entry.get("aabb", AABB())
	var char_geom_ok: bool = (char_cube_aabb.position + Vector3(0.1, 0.06, 0.08)).length() < 0.005 and (char_cube_aabb.size - Vector3(0.2, 0.12, 0.16)).length() < 0.005 and char_rig_aabb.size.y > 1.85 and char_rig_aabb.size.y < 1.98 and char_rig_aabb.size.x > 1.45 and char_rig_aabb.size.x < 1.56 and char_rig_aabb.size.z > 0.35 and char_rig_aabb.size.z < 0.46 and absf(char_rig_aabb.position.y) < 0.05
	report.append(["characters: rendered-rest AABB is Y-up rendered space (cube + skinned rig bounds)", char_geom_ok, "cube=%s rig=%s" % [str(char_cube_aabb), str(char_rig_aabb)]])
	# Character Core v2: sockets + collision proxies register, validate, hash, advertise caps, refuse bad specs
	var char_v2_entry: Dictionary = MOD_CHARACTERS.get_entry("user_selftest_chars:v2rig")
	var char_v2_sockets: Dictionary = char_v2_entry.get("sockets", {})
	var char_v2_collision: Dictionary = char_v2_entry.get("collision", {})
	var char_v2_cap: String = str(char_v2_entry.get("cap", ""))
	var char_v2_ok: bool = int(char_v2_entry.get("version", 0)) == 2 and str(char_v2_entry.get("mode", "")) == "retarget" and char_v2_sockets.size() == 6 and char_v2_sockets.has("hand_l") and char_v2_sockets.has("hand_r") and char_v2_sockets.has("stow_l") and char_v2_sockets.has("stow_r") and char_v2_sockets.has("back") and char_v2_sockets.has("eyes") and str(char_v2_collision.get("mode", "")) == "proxy" and (char_v2_collision.get("shapes", []) as Array).size() == 4 and str(char_v2_entry.get("hash", "")).length() == 12 and char_v2_cap.begins_with("fit2.") and (char_v2_entry.get("bone_map", {}) as Dictionary).has("hand_l") and (char_v2_entry.get("bone_map", {}) as Dictionary).has("hand_r") and bool(validate_mod_character("user_selftest_chars:v2rig").get("ok", false))
	var char_v1_defaults_ok: bool = int(char_cube_entry.get("version", 0)) == 1 and (char_cube_entry.get("sockets", {}) as Dictionary).is_empty() and str((char_cube_entry.get("collision", {}) as Dictionary).get("mode", "")) == "vanilla"
	var v2_a: Dictionary = {"model": "model.glb", "mode": "rigid", "version": 2, "sockets": {"back": {"pos": [0.0, 1.3, -0.4]}}, "collision": {"mode": "proxy", "shapes": [{"type": "box", "bone": "hips", "pos": [0.0, 1.0, 0.0], "size": [0.4, 0.3, 0.3]}]}}
	var v2_b: Dictionary = v2_a.duplicate(true)
	v2_b["sockets"]["back"]["pos"] = [0.0, 1.35, -0.4]
	var v2_reg_a: bool = register_mod_character("user_selftest_chars", "v2hash_a", v2_a)
	var v2_reg_b: bool = register_mod_character("user_selftest_chars", "v2hash_b", v2_b)
	var v2_hash_a: String = str(MOD_CHARACTERS.get_entry("user_selftest_chars:v2hash_a").get("hash", ""))
	var v2_hash_b: String = str(MOD_CHARACTERS.get_entry("user_selftest_chars:v2hash_b").get("hash", ""))
	var v2_caps: Array = MOD_CHARACTERS.fit_caps()
	var v2_cap_reg_ok: bool = v2_reg_a and v2_reg_b and v2_hash_a.length() == 12 and v2_hash_b.length() == 12 and v2_hash_a != v2_hash_b and v2_caps.has(char_v2_cap) and str(MOD_CHARACTERS.get_entry("user_selftest_chars:v2hash_a").get("cap", "")) != str(MOD_CHARACTERS.get_entry("user_selftest_chars:v2hash_b").get("cap", "")) and !v2_caps.has(str(char_cube_entry.get("cap", "")))
	unregister_mod_character("user_selftest_chars", "v2hash_a")
	unregister_mod_character("user_selftest_chars", "v2hash_b")
	var v2_hash_ok: bool = v2_cap_reg_ok and MOD_CHARACTERS.get_entry("user_selftest_chars:v2hash_a").is_empty() and MOD_CHARACTERS.get_entry("user_selftest_chars:v2hash_b").is_empty()
	var v2_many: Array = []
	for _mi in 33:
		v2_many.append({"type": "sphere", "bone": "hips", "pos": [0.0, 1.0, 0.0], "radius": 0.05})
	var v2_refuse_ok: bool = register_mod_character("user_selftest_chars", "v2_bad_ver", {"model": "model.glb", "version": 3, "sockets": {"back": {"pos": [0.0, 1.0, 0.0]}}}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_type", {"model": "model.glb", "version": 2, "sockets": []}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_sock", {"model": "model.glb", "version": 2, "sockets": {"tail": {"pos": [0.0, 1.0, 0.0]}}}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_dup", {"model": "model.glb", "version": 2, "sockets": {"hand_L": {"bone": "hips"}, "hand.l": {"bone": "hips"}}}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_pos", {"model": "model.glb", "version": 2, "sockets": {"back": {"pos": [0.0, 99.0, 0.0]}}}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_rot", {"model": "model.glb", "version": 2, "sockets": {"back": {"pos": [0.0, 1.0, 0.0], "rot": [0.0, 0.0]}}}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_bind", {"model": "model.glb", "version": 2, "sockets": {"hand_l": {"bone": true}}}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_mode", {"model": "model.glb", "version": 2, "collision": {"mode": "mesh", "shapes": []}}) == false \
		and register_mod_character("user_selftest_chars", "v2_empty_proxy", {"model": "model.glb", "version": 2, "collision": {"mode": "proxy", "shapes": []}}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_shapes", {"model": "model.glb", "version": 2, "collision": {"mode": "proxy", "shapes": {}}}) == false \
		and register_mod_character("user_selftest_chars", "v2_many", {"model": "model.glb", "version": 2, "collision": {"mode": "proxy", "shapes": v2_many}}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_bone", {"model": "model.glb", "version": 2, "collision": {"mode": "proxy", "shapes": [{"type": "box", "bone": "tail", "pos": [0.0, 1.0, 0.0], "size": [0.2, 0.2, 0.2]}]}}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_shape", {"model": "model.glb", "version": 2, "collision": {"mode": "proxy", "shapes": [{"type": "cone", "bone": "hips", "pos": [0.0, 1.0, 0.0]}]}}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_box", {"model": "model.glb", "version": 2, "collision": {"mode": "proxy", "shapes": [{"type": "box", "bone": "hips", "pos": [0.0, 1.0, 0.0], "size": [0.0, 0.2, 0.2]}]}}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_sphere", {"model": "model.glb", "version": 2, "collision": {"mode": "proxy", "shapes": [{"type": "sphere", "bone": "hips", "pos": [0.0, 1.0, 0.0], "radius": 0.0}]}}) == false \
		and register_mod_character("user_selftest_chars", "v2_bad_cap", {"model": "model.glb", "version": 2, "collision": {"mode": "proxy", "shapes": [{"type": "capsule", "bone": "hips", "pos": [0.0, 1.0, 0.0], "radius": 0.15, "height": 0.2}]}}) == false \
		and register_mod_character("user_selftest_chars", "v2_v1_sock", {"model": "model.glb", "version": 1, "sockets": {"back": {"pos": [0.0, 1.0, 0.0]}}}) == false
	report.append(["characters v2: sockets + collision proxies register/validate/hash/caps/refusals", char_v2_ok and char_v1_defaults_ok and v2_hash_ok and v2_refuse_ok, "v2=%s v1_defaults=%s sockets=%d shapes=%d cap=%s hash=%s refuse=%s" % [str(char_v2_ok), str(char_v1_defaults_ok), char_v2_sockets.size(), (char_v2_collision.get("shapes", []) as Array).size(), char_v2_cap, str(char_v2_entry.get("hash", "")), str(v2_refuse_ok)]])

	# Generate a moving skeleton only in the self-test profile.
	var clip_key := peer_mod_id + ":turn"
	var clip_ready := preload("res://tests/clip_fixture.gd").write_clip(USER_DIR.path_join("selftest_peer/turn.gltf"))
	var clip_ok := clip_ready and register_mod_emote(peer_mod_id, "turn", {"model": "turn.gltf"})
	var clip_meta: Dictionary = MOD_EMOTES.get_entry(clip_key)
	var clip_valid := run_console_command("emotes").contains(clip_key) and run_console_command("emotes validate " + clip_key).contains("OK")
	var refused_clips := !register_mod_emote(peer_mod_id, "missing", {"model": "nope.glb"}) and !register_mod_emote(peer_mod_id, "escape", {"model": "../x.glb"})
	report.append(["emote registration, validation and invalid paths", clip_ok and clip_valid and refused_clips and str(clip_meta.get("hash", "")).length() == 12 and int(clip_meta.get("mapped_bones", 0)) == 7, clip_key])
	if fx_node != null:
		fx_node.free()
	report.append(["item pack: runtime .glb import + manifest registration", item_reg_ok, "glb=%s mod=%s registered=%s refused=%s warn=%s vanilla_clean=%s" % [str(probe_glb_ok), str(item_probe_mod_ok), str(reg_keys.has(probe_item_key)), str(item_bad_ok), str(item_warn_ok), str(!Globals.object_list.has(probe_item_key))]])
	var item_oid: String = spawn_mod_item(probe_item_key, Vector3(1.0, 2.0, 3.0), 0.4, "probe_item_a")
	var item_node = ModNet.get_synced_object("probe_item_a")
	var item_spawn_ok: bool = item_oid == "probe_item_a" and item_node != null and item_node is Item and item_node.has_node("model") and item_node.has_node("CollisionShape3D") and str(item_node.inventory_name) == "Probe Cube" and is_equal_approx(float(item_node.mass), 0.6) and str(item_node.get_meta("mod_item", "")) == "user_selftest_items" and int(Network.get_authority(item_node)) == int(Network.steam_id) and (item_node as Node3D).position.is_equal_approx(Vector3(1.0, 2.0, 3.0)) and str(item_node.name) == "moditem_probe_item_a"
	report.append(["item spawn builds a real Item scene (model, collider, authority)", item_spawn_ok, "oid=%s node=%s" % [item_oid, (str(item_node.name) + "/" + str(item_node.get_meta("mod_item", ""))) if item_node != null else "none"]])
	remove_mod_item("probe_item_a")
	await get_tree().process_frame
	var item_remove_ok: bool = ModNet.get_synced_object("probe_item_a") == null and !ModNet.get_synced_object_ids().has("probe_item_a") and spawn_mod_item("nobody:ghost", Vector3.ZERO) == ""
	report.append(["item remove clears the synced node; unknown items refused", item_remove_ok, "ids=%s" % str(ModNet.get_synced_object_ids())])
	var cmd_items_list: String = run_console_command("items")
	var cmd_items_spawn: String = run_console_command("items spawn %s 4.0 5.0 6.0" % probe_item_key)
	var cmd_item_id: String = ""
	var as_pos: int = cmd_items_spawn.find(" as '")
	if as_pos >= 0:
		var rest_id: String = cmd_items_spawn.substr(as_pos + 5)
		var q_pos: int = rest_id.find("'")
		if q_pos > 0:
			cmd_item_id = rest_id.substr(0, q_pos)
	var cmd_spawned_node = ModNet.get_synced_object(cmd_item_id) if !cmd_item_id.is_empty() else null
	var cmd_remove_txt: String = run_console_command("items remove " + cmd_item_id) if !cmd_item_id.is_empty() else ""
	var cmd_items_ok: bool = cmd_items_list.contains(probe_item_key) and cmd_spawned_node != null and cmd_spawned_node is Item and cmd_spawned_node.position.is_equal_approx(Vector3(4.0, 5.0, 6.0)) and cmd_remove_txt.contains("removed") and ModNet.get_synced_object(cmd_item_id) == null
	report.append(["console commands: items list / spawn / remove", cmd_items_ok, "listed=%s spawn='%s' remove='%s'" % [str(cmd_items_list.contains(probe_item_key)), cmd_items_spawn, cmd_remove_txt]])
	# Items menu (game style): items live inside each pack's own mod tab (no separate tab)
	if menu != null:
		menu.rebuild()
	if tab_page != null and is_instance_valid(tab_page) and tab_page.mods_tabs != null:
		tab_page.rebuild()
	await get_tree().process_frame
	var items_tc: TabContainer = _main_menu_tab_container()
	var f9_items_found: bool = false
	if menu != null and menu.tabs != null:
		for p in menu.tabs.get_children():
			if p.has_meta("mod_id") and str(p.get_meta("mod_id")) == "user_selftest_items":
				f9_items_found = p.find_child("mod_items_section", true, false) != null
	var mods_page_items_found: bool = false
	if tab_page != null and tab_page.mods_tabs != null:
		for p in tab_page.mods_tabs.get_children():
			if p.has_meta("mod_id") and str(p.get_meta("mod_id")) == "user_selftest_items":
				mods_page_items_found = p.find_child("mod_items_section", true, false) != null
	var no_items_tab: bool = items_tc != null and !items_tc.has_node("Items") and !items_tc.get_node("Main/VBoxContainer").has_node("items_button")
	var items_in_mods_ok: bool = no_items_tab and f9_items_found and mods_page_items_found and !item_menu.visible and !is_item_menu_open()
	report.append(["items shown inside each pack's own mod tab (MODS page + F9), no separate tab", items_in_mods_ok, "no_tab=%s f9=%s mods_page=%s" % [str(no_items_tab), str(f9_items_found), str(mods_page_items_found)]])
	var guard_probe_action: String = "show_buy_menu" if InputMap.has_action("show_buy_menu") else ""
	var guard_before: int = InputMap.action_get_events(guard_probe_action).size() if guard_probe_action != "" else -1
	open_item_menu()
	await get_tree().process_frame
	var menu_rows: int = item_menu._list.get_child_count() if item_menu._list != null else -1
	var menu_opened_ok: bool = is_item_menu_open() and item_menu.visible and menu_rows >= 1 and (guard_probe_action == "" or InputMap.action_get_events(guard_probe_action).is_empty())
	close_item_menu()
	await get_tree().process_frame
	var guard_restored: bool = guard_probe_action == "" or InputMap.action_get_events(guard_probe_action).size() == guard_before
	var menu_closed_ok: bool = !is_item_menu_open() and !item_menu.visible and guard_restored
	report.append(["Items overlay: opens with item rows, guards input, closes and restores", menu_opened_ok and menu_closed_ok, "open=%s close=%s guard=%s rows=%d" % [str(menu_opened_ok), str(menu_closed_ok), str(guard_restored), menu_rows]])
	open_item_menu()
	await get_tree().process_frame
	var esc_open_ok: bool = is_item_menu_open() and item_menu.visible
	var ev_im_esc: InputEventKey = InputEventKey.new()
	ev_im_esc.keycode = KEY_ESCAPE
	ev_im_esc.physical_keycode = KEY_ESCAPE
	ev_im_esc.pressed = true
	Input.parse_input_event(ev_im_esc)
	await get_tree().process_frame
	await get_tree().process_frame
	var esc_closed_ok: bool = !is_item_menu_open() and !item_menu.visible and guard_restored
	var ev_im_esc_up: InputEventKey = InputEventKey.new()
	ev_im_esc_up.keycode = KEY_ESCAPE
	ev_im_esc_up.physical_keycode = KEY_ESCAPE
	ev_im_esc_up.pressed = false
	Input.parse_input_event(ev_im_esc_up)
	await get_tree().process_frame
	report.append(["Esc closes the Items overlay from the input relay", esc_open_ok and esc_closed_ok, "opened=%s closed=%s" % [str(esc_open_ok), str(esc_closed_ok)]])


	# events: subscribe on the live mod instance, then enter the world
	var event_probe: Array = [0]
	var ev_counts: Dictionary = {"human_spawned": 0, "lobby_joined": 0, "host_changed": 0, "team_changed": 0, "phase_changed": 0, "round_started": 0}
	var event_peer = get_mod(peer_mod_id) if peer_mod_id != "" else null
	if event_peer != null:
		event_peer.connect_event("human_spawned", func(_human): event_probe[0] += 1; ev_counts["human_spawned"] += 1)
		event_peer.connect_event("lobby_joined", func(_lid, _off): ev_counts["lobby_joined"] += 1)
		event_peer.connect_event("host_changed", func(_hid): ev_counts["host_changed"] += 1)
		event_peer.connect_event("team_changed", func(_tid): ev_counts["team_changed"] += 1)
		event_peer.connect_event("phase_changed", func(_gm, _ph, _old): ev_counts["phase_changed"] += 1)
		event_peer.connect_event("round_started", func(_gm): ev_counts["round_started"] += 1)

	# input filters: run before the game tree and can consume events
	var relay_ready: bool = _input_relay != null and is_instance_valid(_input_relay)
	var filter_hits: Array = [0]
	if event_peer != null:
		event_peer.add_input_filter(func(event):
			if event is InputEventKey and event.pressed and event.keycode == KEY_F7:
				filter_hits[0] += 1
				return true
			return false)
	var spy: InputSpy = InputSpy.new()
	Globals.main.add_child(spy)
	await get_tree().process_frame
	var ev_f7: InputEventKey = InputEventKey.new()
	ev_f7.keycode = KEY_F7
	ev_f7.physical_keycode = KEY_F7
	ev_f7.pressed = true
	Input.parse_input_event(ev_f7)
	await get_tree().process_frame
	await get_tree().process_frame
	var ev_f7_up: InputEventKey = InputEventKey.new()
	ev_f7_up.keycode = KEY_F7
	ev_f7_up.physical_keycode = KEY_F7
	ev_f7_up.pressed = false
	Input.parse_input_event(ev_f7_up)
	var ev_f6: InputEventKey = InputEventKey.new()
	ev_f6.keycode = KEY_F6
	ev_f6.physical_keycode = KEY_F6
	ev_f6.pressed = true
	Input.parse_input_event(ev_f6)
	await get_tree().process_frame
	await get_tree().process_frame
	var ev_f6_up: InputEventKey = InputEventKey.new()
	ev_f6_up.keycode = KEY_F6
	ev_f6_up.physical_keycode = KEY_F6
	ev_f6_up.pressed = false
	Input.parse_input_event(ev_f6_up)
	var filter_ok: bool = relay_ready and filter_hits[0] >= 1 and !spy.seen.has(KEY_F7) and spy.seen.has(KEY_F6)
	report.append(["input filter runs first and consumes", filter_ok, "relay=%s hits=%d spy_saw_f7=%s spy_saw_f6=%s" % [str(relay_ready), filter_hits[0], str(spy.seen.has(KEY_F7)), str(spy.seen.has(KEY_F6))]])
	if event_peer != null:
		event_peer.clear_input_filters()
	spy.queue_free()

	# inter-mod bus: publish/subscribe between enabled mods
	var bus_payload: Array = [null]
	var bus_hits: Array = [0]
	if event_peer != null:
		event_peer.subscribe("selftest.ping", func(payload):
			bus_payload[0] = payload
			bus_hits[0] += 1)
	var disabled_peer = get_mod("user_selftest_off")
	var disabled_bus_hits: Array = [0]
	if disabled_peer != null:
		disabled_peer.subscribe("selftest.ping", func(_payload): disabled_bus_hits[0] += 1)
	var reached_from_mod: int = get_mod(lf_id).publish("selftest.ping", {"value": 7})
	var bus_ok: bool = disabled_peer != null and reached_from_mod == 1 and bus_hits[0] == 1 and bus_payload[0] is Dictionary and int(bus_payload[0].get("value", 0)) == 7 and disabled_bus_hits[0] == 0 and get_subscriber_count("selftest.ping") == 1 and get_topics().has("selftest.ping")
	report.append(["inter-mod bus delivers payload to enabled subscribers", bus_ok, "reached=%d hits=%d payload=%s disabled_hits=%d" % [reached_from_mod, bus_hits[0], str(bus_payload[0]), disabled_bus_hits[0]]])
	if event_peer != null:
		event_peer.unsubscribe("selftest.ping", event_peer._topic_subs["selftest.ping"][0])
	var reached_after: int = publish("selftest.ping", "again")
	var bus_clear_ok: bool = reached_after == 0 and !get_topics().has("selftest.ping")
	if event_peer != null:
		event_peer.clear_subscriptions()
	report.append(["bus unsubscribe / clear stops delivery", bus_clear_ok, "reached_after=%d topics=%s" % [reached_after, str(get_topics())]])
	# ModNet: two-node loopback prototype (host A = autoload ModNet, client B = fresh instance)
	var mod_net_script: GDScript = preload("res://mods/mod_net.gd")
	var net_a = ModNet
	var net_b = mod_net_script.new()
	net_b.name = "ModNetTestClient"
	add_child(net_b)
	net_a.begin_test(1001, true, [1001, 1002], 1001)
	net_b.begin_test(1002, false, [1001, 1002], 1001)
	net_a.test_net_route = func(target_id, bytes):
		if target_id == 1002:
			net_b.test_net_inbox.append({"identity": 1001, "payload": bytes})
	net_b.test_net_route = func(target_id, bytes):
		if target_id == 1001:
			net_a.test_net_inbox.append({"identity": 1002, "payload": bytes})
	var net_wait: int = 0
	# Minimal probes can establish sync one frame before pack metadata arrives.
	while net_wait < 240 and (!net_a.peer_has_mod(1002, "user_selftest_chars") or !net_b.peer_has_mod(1001, "user_selftest_chars")):
		await get_tree().process_frame
		net_wait += 1
	var hs_ok: bool = net_a.get_synced_peers() == [1002] and net_b.get_synced_peers() == [1001]
	report.append(["ModNet handshake syncs two modded clients", hs_ok, "A_sees=%s B_sees=%s frames=%d" % [str(net_a.get_synced_peers()), str(net_b.get_synced_peers()), net_wait]])
	var compatibility_wait := 0
	while compatibility_wait < 240 and bool(net_a.get_peer_info(1002).get("compatibility_metadata", {}).get("legacy", true)):
		await get_tree().process_frame
		compatibility_wait += 1
	var actual_peer: Dictionary = net_a.get_peer_info(1002)
	actual_peer["id"] = 1002
	var actual_status: Dictionary = menu._network.report_for_peer(actual_peer)
	report.append(["compatibility status consumes validated loopback metadata", actual_status.complete
		and actual_status.state in ["match", "unknown"] and !actual_status.actionable, str(actual_status.state)])
	var altered_peer := actual_peer.duplicate(true)
	altered_peer.mods.append("user_loopback_missing")
	altered_peer.compatibility_metadata.versions["user_loopback_missing"] = "1.0.0"
	net_a._send_hello(1002, "hi", altered_peer.mods, altered_peer.caps)
	for i in 8: await get_tree().process_frame
	var received_peer: Dictionary = net_b.get_peer_info(1001)
	received_peer["id"] = 1001
	var received_status: Dictionary = menu._network.report_for_peer(received_peer)
	var received_missing := false
	for row in received_status.rows:
		if row.id == "user_loopback_missing": received_missing = row.kind == "missing"
	report.append(["changed validated peer inventory reaches Missing Mods", received_status.complete
		and received_status.actionable and received_missing, str(received_status.state)])
	net_a._send_hello(1002, "hi", net_a._advertised_mods(), net_a._local_caps())
	for i in 8: await get_tree().process_frame
	var restored_peer: Dictionary = net_b.get_peer_info(1001)
	var restored_status: Dictionary = menu._network.report_for_peer(restored_peer)
	report.append(["restored validated peer inventory clears missing state", restored_status.complete
		and !restored_status.actionable, str(restored_status.state)])
	# Character Core v2 fit caps ride the ModNet hello and gate proxy collision by full peer agreement
	var fit_cap: String = str(char_v2_entry.get("cap", ""))
	var fit_owner: String = "user_selftest_chars"
	var same_fit_peers: Dictionary = {1002: {"synced": true, "mods": [fit_owner], "negotiated": ["core.sync.v1", fit_cap]}}
	var fit_agree_ok: bool = net_a._fit_agreement(fit_cap, fit_owner, [1001, 1002], [1001, 1002], 1001, 1001, same_fit_peers) \
		and !net_a._fit_agreement(fit_cap, fit_owner, [1001, 1002], [1001, 1002], 1001, 1001, {1002: {"synced": true, "mods": [], "negotiated": [fit_cap]}}) \
		and !net_a._fit_agreement(fit_cap, fit_owner, [1001, 1002], [1001, 1002], 1001, 1001, {1002: {"synced": true, "mods": [fit_owner], "negotiated": ["core.sync.v1"]}}) \
		and !net_a._fit_agreement(fit_cap, fit_owner, [1001, 1002], [1001, 1002], 1001, 1001, {1002: {"synced": false, "mods": [fit_owner], "negotiated": [fit_cap]}}) \
		and !net_a._fit_agreement(fit_cap, fit_owner, [1001, 1002, 1003], [1001, 1002], 1001, 1001, same_fit_peers) \
		and !net_a._fit_agreement(fit_cap, fit_owner, [1002], [1001, 1002], 1001, 1001, same_fit_peers) \
		and !net_a._fit_agreement(fit_cap, fit_owner, [1001, 1002], [1001, 1002], 1001, 0, same_fit_peers)
	var fit_neg_a: Array = (net_a._peers.get(1002, {}) as Dictionary).get("negotiated", [])
	var fit_neg_b: Array = (net_b._peers.get(1001, {}) as Dictionary).get("negotiated", [])
	var fit_hello_ok: bool = net_a._local_caps().has(fit_cap) and fit_neg_a.has(fit_cap) and fit_neg_b.has(fit_cap) and net_a._had_session and bool((net_a._peers.get(1002, {}) as Dictionary).get("synced", false))
	report.append(["ModNet hello advertises character fit caps; proxy collision requires full peer agreement", fit_agree_ok and fit_hello_ok, "cap=%s hello=%s agree=%s A_neg=%d B_neg=%d" % [fit_cap, str(fit_hello_ok), str(fit_agree_ok), fit_neg_a.size(), fit_neg_b.size()]])

	# custom audio: 3D loop play syncs, stop syncs
	var audio_path: String = "res://assets/audio/interface/button_click_in.ogg"
	var audio_play_ok: bool = net_a.play_audio("selftest_evt", audio_path, {"loop": true, "volume_db": -6.0, "spatial": true, "position": Vector3(1.0, 2.0, 3.0)})
	for i in 6:
		await get_tree().process_frame
	var b_evt_node = net_b.get_audio_event_node("selftest_evt")
	var audio_sync_ok: bool = audio_play_ok and net_b.has_audio_event("selftest_evt") and b_evt_node is AudioStreamPlayer3D and b_evt_node.global_position.is_equal_approx(Vector3(1.0, 2.0, 3.0))
	net_a.stop_audio("selftest_evt")
	for i in 6:
		await get_tree().process_frame
	var audio_stop_ok: bool = not net_b.has_audio_event("selftest_evt") and not net_a.has_audio_event("selftest_evt")
	report.append(["ModNet audio play/3D/loop/stop sync", audio_sync_ok and audio_stop_ok, "played=%s stopped=%s" % [str(audio_sync_ok), str(audio_stop_ok)]])

	# visual + map events reach the peer
	var vis_seen: Array = []
	var map_seen: Array = []
	net_b.visual_event_received.connect(func(kind, pos, params): vis_seen.append([kind, pos, params]))
	net_b.map_event_received.connect(func(event_name, params): map_seen.append([event_name, params]))
	net_a.visual_event("ping", Vector3(4.0, 5.0, 6.0), {"n": 1})
	net_a.map_event("gate_open", {"id": 7})
	for i in 6:
		await get_tree().process_frame
	var events_ok: bool = vis_seen.size() == 1 and str(vis_seen[0][0]) == "ping" and Vector3(vis_seen[0][1]).is_equal_approx(Vector3(4.0, 5.0, 6.0)) and int(vis_seen[0][2].get("n", 0)) == 1 and map_seen.size() == 1 and str(map_seen[0][0]) == "gate_open" and int(map_seen[0][1].get("id", 0)) == 7
	report.append(["ModNet visual + map events delivered", events_ok, "visual=%d map=%d" % [vis_seen.size(), map_seen.size()]])

	# synced objects + path allowlist (audio + scene)
	var obj_scene: String = "res://objects/items/misc/box.tscn"
	var spawn_ok: bool = net_a.spawn_object("selftest_box", obj_scene, Vector3(1.0, 2.0, 3.0), 0.5)
	var bad_scene_refused: bool = not net_a.spawn_object("bad1", "res://main/main.tscn", Vector3.ZERO)
	var bad_audio_refused: bool = not net_a.play_audio("bad_audio", "res://project.godot", {})
	for i in 6:
		await get_tree().process_frame
	var b_obj = net_b.get_synced_object("selftest_box")
	var obj_ok: bool = spawn_ok and bad_scene_refused and bad_audio_refused and b_obj != null and b_obj is Node3D and b_obj.position.is_equal_approx(Vector3(1.0, 2.0, 3.0))
	net_a.remove_object("selftest_box")
	for i in 6:
		await get_tree().process_frame
	var obj_removed_ok: bool = net_b.get_synced_object("selftest_box") == null and net_a.get_synced_object("selftest_box") == null
	report.append(["ModNet object spawn/remove + allowlists", obj_ok and obj_removed_ok, "spawned=%s removed=%s refused=%s" % [str(obj_ok), str(obj_removed_ok), str(bad_scene_refused and bad_audio_refused)]])

	# mod items over ModNet: pack peers spawn, packless / mismatched clients skip, late join resends
	var net_item_ok: bool = net_a.spawn_item(probe_item_key, Vector3(2.0, 0.5, 1.0), 0.25, "probe_cube_a") == "probe_cube_a"
	var skipped_log: Array = []
	net_b.item_skipped.connect(func(key, origin, reason): skipped_log.append([key, origin, reason]))
	for i in 6:
		await get_tree().process_frame
	var b_item = net_b.get_synced_object("probe_cube_a")
	var b_item_ok: bool = b_item != null and b_item is Item and b_item.has_node("model") and str(b_item.get_meta("mod_item", "")) == "user_selftest_items" and int(Network.get_authority(b_item)) == 1001 and b_item.position.is_equal_approx(Vector3(2.0, 0.5, 1.0)) and absf(b_item.rotation.y - 0.25) < 0.001
	report.append(["ModNet item spawn syncs to pack peers as a real Item", net_item_ok and b_item_ok, "b_node=%s authority=%s" % [(str(b_item.name) + " parent=" + str(b_item.get_parent().name)) if b_item != null else "none", str(Network.get_authority(b_item)) if b_item != null else "-"]])
	net_b.test_net_inbox.append({"identity": 1001, "payload": mod_net_script.encode_message({"p": "SPM1", "v": 1, "t": "pkt", "mid": 92001, "origin": 1001, "chan": "object", "payload": {"action": "create", "id": "ghost_cube", "mi": "nobody:ghost", "mh": "000000000000", "pos": Vector3.ZERO, "rot_y": 0.0}})})
	net_b.test_net_inbox.append({"identity": 1001, "payload": mod_net_script.encode_message({"p": "SPM1", "v": 1, "t": "pkt", "mid": 92002, "origin": 1001, "chan": "object", "payload": {"action": "create", "id": "old_cube", "mi": probe_item_key, "mh": "000000000000", "pos": Vector3.ZERO, "rot_y": 0.0}})})
	for i in 6:
		await get_tree().process_frame
	var ghost_skipped: bool = net_b.get_synced_object("ghost_cube") == null and net_b.get_synced_object("old_cube") == null and skipped_log.size() == 2 and str(skipped_log[0][2]) == "not installed" and str(skipped_log[1][2]) == "version mismatch"
	report.append(["ModNet skips items with no pack / version mismatch", ghost_skipped, "skips=%s" % str(skipped_log)])
	var peers_ok: bool = net_a.get_owner_peers("user_selftest_items").has(1002) and !net_a.get_owner_peers("some_other_mod").has(1002) and net_b.peer_has_mod(1001, "user_selftest_items") and !net_b.peer_has_mod(1001, "some_other_mod")
	report.append(["ModNet pack peers derived from advertised mods", peers_ok, "owner_peers=%s" % str(net_a.get_owner_peers("user_selftest_items"))])
	net_b._remove_synced_object_local("probe_cube_a")
	var resend_before: int = net_b.get_synced_object_ids().size()
	net_a._resend_items_to(1002)
	for i in 6:
		await get_tree().process_frame
	var resend_ok: bool = net_b.get_synced_object("probe_cube_a") != null and net_b.get_synced_object_ids().size() == resend_before + 1
	report.append(["ModNet re-sends owned items to a late-joining peer", resend_ok, "ids=%s" % str(net_b.get_synced_object_ids())])
	net_a.remove_object("probe_cube_a")
	for i in 6:
		await get_tree().process_frame
	var item_sync_removed: bool = net_a.get_synced_object("probe_cube_a") == null and net_b.get_synced_object("probe_cube_a") == null
	report.append(["ModNet item removal syncs both ways", item_sync_removed, "a=%s b=%s" % [str(net_a.get_synced_object("probe_cube_a")), str(net_b.get_synced_object("probe_cube_a"))]])

	# host allowlisted commands: valid one arrives, non-host / unknown / unregistered are rejected
	var cmd_seen: Array = []
	net_a.register_command("selftest_set", func(_args, _sender): pass, "")
	net_b.register_command("selftest_set", func(args, sender): cmd_seen.append([args, sender]), "")
	var host_send_ok: bool = net_a.send_command("selftest_set", {"value": 5, "label": "ok"})
	for i in 6:
		await get_tree().process_frame
	var client_cmd_ok: bool = cmd_seen.size() == 1 and int(cmd_seen[0][0].get("value", 0)) == 5 and int(cmd_seen[0][1]) == 1001
	var nonhost_send_refused: bool = not net_b.send_command("selftest_set", {"value": 6})
	var host_unknown_refused: bool = not net_a.send_command("not_registered", {})
	report.append(["ModNet host command reaches client", host_send_ok and client_cmd_ok and nonhost_send_refused and host_unknown_refused, "hits=%d host_send=%s nonhost_refused=%s unknown_refused=%s" % [cmd_seen.size(), str(host_send_ok), str(nonhost_send_refused), str(host_unknown_refused)]])
	# forged cmd from non-host peer to host + command the client has not registered
	var forged_hits: Array = [0]
	net_a.register_command("selftest_forged", func(_args, _sender): forged_hits[0] += 1, "")
	var forged_reject_before: int = net_a.get_rejected_command_count()
	net_a.test_net_inbox.append({"identity": 1002, "payload": mod_net_script.encode_message({"p": "SPM1", "v": 1, "t": "cmd", "mid": 90001, "cmd": "selftest_forged", "args": {}})})
	net_a.register_command("selftest_host_only", func(_args, _sender): pass, "")
	var client_reject_before: int = net_b.get_rejected_command_count()
	net_a.send_command("selftest_host_only", {})
	for i in 6:
		await get_tree().process_frame
	var forged_rejected_ok: bool = forged_hits[0] == 0 and net_a.get_rejected_command_count() > forged_reject_before and net_b.get_rejected_command_count() > client_reject_before
	report.append(["ModNet rejects forged + unregistered commands", forged_rejected_ok, "forged_hits=%d host_rejected=%d client_rejected=%d" % [forged_hits[0], net_a.get_rejected_command_count(), net_b.get_rejected_command_count()]])

	# late-join snapshot: host provider -> client consumer
	net_a.add_snapshot_provider("selftest_state", func(): return {"score": 42, "names": ["a", "b"]}, "")
	var snap_seen: Array = []
	net_b.add_snapshot_consumer("selftest_state", func(value): snap_seen.append(value), "")
	for i in 3:
		await get_tree().process_frame
	var snap_before: int = snap_seen.size()
	var snap_req_ok: bool = net_b.request_snapshot()
	for i in 10:
		await get_tree().process_frame
	var snap_ok: bool = snap_req_ok and snap_seen.size() > snap_before and snap_seen[-1] is Dictionary and int(snap_seen[-1].get("score", 0)) == 42 and snap_seen[-1].get("names", []) == ["a", "b"]
	report.append(["ModNet late-join snapshot reaches consumer", snap_ok, "received=%d value=%s" % [snap_seen.size(), str(snap_seen[-1]) if snap_seen.size() > 0 else "none"]])

	# security hardening regression checks
	var trav_audio: bool = not net_a.play_audio("trav", "res://assets/../project.godot", {})
	var trav_audio2: bool = not net_a.play_audio("trav2", "res://assets/audio/../audio/interface/button_click_in.ogg", {})
	var trav_scene: bool = not net_a.spawn_object("trav3", "res://objects/../main/main.tscn", Vector3.ZERO)
	var level_scene: bool = not net_a.spawn_object("trav4", "res://levels/maps/training_level/firm_training.tscn", Vector3.ZERO)
	var bad_chan: int = net_a.send_packet("bad:chan", {})
	var bad_id: bool = not net_a.play_audio("bad.id", audio_path, {})
	var traversal_ok: bool = trav_audio and trav_audio2 and trav_scene and level_scene and bad_chan == 0 and bad_id
	report.append(["ModNet path traversal / extensions / names refused", traversal_ok, "audio=%s scene=%s level=%s chan=%d id=%s" % [str(trav_audio and trav_audio2), str(trav_scene), str(level_scene), bad_chan, str(bad_id)]])

	var vis_before_bad: int = vis_seen.size()
	net_b.test_net_inbox.append({"identity": 1001, "payload": mod_net_script.encode_message({"p": "SPM1", "v": 1, "t": "pkt", "mid": 91001, "origin": 1001, "chan": "visual", "payload": {"kind": "nanping", "position": Vector3(NAN, 0.0, 0.0), "params": {}}})})
	net_b.test_net_inbox.append({"identity": 1001, "payload": mod_net_script.encode_message({"p": "SPM1", "v": 1, "t": "pkt", "mid": "x".repeat(1000), "origin": 1001, "chan": "visual", "payload": {"kind": "huge_mid", "position": Vector3.ZERO, "params": {}}})})
	net_b.test_net_inbox.append({"identity": 1001, "payload": mod_net_script.encode_message({"p": "SPM1", "v": 1, "t": "pkt", "mid": 91003, "origin": 1002, "chan": "visual", "payload": {"kind": "spoofed_origin", "position": Vector3.ZERO, "params": {}}})})
	for i in 6:
		await get_tree().process_frame
	var nan_direct: bool = not net_b._is_safe_value(NAN, 0) and not net_b._is_safe_value(Vector3(INF, 0.0, 0.0), 0) and not net_b._is_safe_value(Color(NAN, 0.0, 0.0, 1.0), 0)
	var harden_ok: bool = vis_before_bad == vis_seen.size() and nan_direct and net_b._seen_order.size() < 64
	report.append(["ModNet rejects NaN / malformed mid / spoofed origin", harden_ok, "visual_added=%d nan_rejected=%s dedupe=%d" % [vis_seen.size() - vis_before_bad, str(nan_direct), net_b._seen_order.size()]])

	await get_tree().create_timer(0.3).timeout
	var bad_snap_hits: Array = [0]
	net_a.add_snapshot_provider("nan_state", func(): return {"bad": Vector3(NAN, 0.0, 0.0)}, "")
	net_b.add_snapshot_consumer("nan_state", func(_v): bad_snap_hits[0] += 1, "")
	var snap_before_bad: int = snap_seen.size()
	var bad_req_ok: bool = net_b.request_snapshot()
	await get_tree().create_timer(0.3).timeout
	var unsafe_provider_ok: bool = bad_req_ok and snap_seen.size() > snap_before_bad and bad_snap_hits[0] == 0
	report.append(["ModNet skips unsafe snapshot provider value", unsafe_provider_ok, "bad_hits=%d valid_added=%d" % [bad_snap_hits[0], snap_seen.size() - snap_before_bad]])
	net_a.remove_snapshot_provider("nan_state")
	net_b.remove_snapshot_consumer("nan_state")

	await get_tree().create_timer(0.3).timeout
	var snap_before_flood: int = snap_seen.size()
	net_b.request_snapshot()
	net_b.request_snapshot()
	net_b.request_snapshot()
	for i in 12:
		await get_tree().process_frame
	var flood_added: int = snap_seen.size() - snap_before_flood
	report.append(["ModNet snap_request flood rate-limited", flood_added == 1, "added=%d from 3 same-frame requests" % flood_added])

	# cleanup loopback transport
	net_a.unregister_command("selftest_set")
	net_a.unregister_command("selftest_forged")
	net_a.unregister_command("selftest_host_only")
	net_a.remove_snapshot_provider("selftest_state")
	net_b.remove_snapshot_consumer("selftest_state")
	net_a.end_test()
	net_b.queue_free()
	await get_tree().process_frame
	var owner_fail_closed: bool = not net_a._owner_active("") and not net_a._owner_active("does_not_exist_mod")
	report.append(["ModNet owner checks fail closed outside tests", owner_fail_closed, "empty_owner_active=%s" % str(net_a._owner_active(""))])

	# custom item teardown: disabling the pack drops its items and spawned nodes; enabling restores
	var teardown_oid: String = spawn_mod_item(probe_item_key, Vector3.ZERO, 0.0, "probe_item_td")
	await get_tree().process_frame
	set_mod_enabled("user_selftest_items", false)
	await get_tree().process_frame
	var keys_after_off: Array = []
	for it in get_registered_items():
		keys_after_off.append(str(it.get("key", "")))
	var teardown_ok: bool = teardown_oid == "probe_item_td" and !keys_after_off.has(probe_item_key) and ModNet.get_synced_object("probe_item_td") == null and spawn_mod_item(probe_item_key, Vector3.ZERO) == ""
	set_mod_enabled("user_selftest_items", true)
	await get_tree().process_frame
	var keys_after_on: Array = []
	for it in get_registered_items():
		keys_after_on.append(str(it.get("key", "")))
	report.append(["disabling the pack drops its items + spawned nodes, re-enabling restores", teardown_ok and keys_after_on.has(probe_item_key), "off=%s on=%s" % [str(teardown_ok), str(keys_after_on.has(probe_item_key))]])

	# ModNet 3-client loopback: 3-way handshake, direct + host-relayed custom channels, unreliable send, snapshot to third client
	var net_b2 = mod_net_script.new()
	net_b2.name = "ModNetTestClientB"
	add_child(net_b2)
	var net_c2 = mod_net_script.new()
	net_c2.name = "ModNetTestClientC"
	add_child(net_c2)
	var net_nodes: Dictionary = {1001: net_a, 1002: net_b2, 1003: net_c2}
	for nid in [1001, 1002, 1003]:
		var node_inst = net_nodes[nid]
		node_inst.begin_test(int(nid), int(nid) == 1001, [1001, 1002, 1003], 1001)
		var route_cb: Callable = func(target_id: int, bytes: PackedByteArray, src_id: int):
			var dst = net_nodes.get(target_id)
			if dst != null:
				dst.test_net_inbox.append({"identity": src_id, "payload": bytes})
		node_inst.test_net_route = route_cb.bind(int(nid))
	var tri_wait: int = 0
	while tri_wait < 240:
		if net_a.get_synced_peers() == [1002, 1003] and net_b2.get_synced_peers() == [1001, 1003] and net_c2.get_synced_peers() == [1001, 1002]:
			break
		await get_tree().process_frame
		tri_wait += 1
	var tri_sync_ok: bool = net_a.get_synced_peers() == [1002, 1003] and net_b2.get_synced_peers() == [1001, 1003] and net_c2.get_synced_peers() == [1001, 1002]
	report.append(["ModNet 3-client handshake", tri_sync_ok, "A=%s B=%s C=%s frames=%d" % [str(net_a.get_synced_peers()), str(net_b2.get_synced_peers()), str(net_c2.get_synced_peers()), tri_wait]])
	var chan_seen: Array = []
	var relay_chan_seen: Array = []
	net_c2.register_channel("selftest_bcast", func(payload, origin): chan_seen.append([payload, origin]), "")
	net_c2.register_channel("selftest_relay", func(payload, origin): relay_chan_seen.append([payload, origin]), "")
	var bcast_count: int = net_b2.send_packet("selftest_bcast", {"x": 1})
	var relay_count: int = net_b2.send_packet("selftest_relay", {"y": 2}, true)
	var unrel_ret: int = net_b2.send_packet("selftest_bcast", {"x": 3}, false, false)
	for i in 10:
		await get_tree().process_frame
	var tri_chan_ok: bool = bcast_count == 2 and relay_count == 1 and unrel_ret == 2 and chan_seen.size() == 2 and int(chan_seen[0][0].get("x", 0)) == 1 and int(chan_seen[0][1]) == 1002 and int(chan_seen[1][0].get("x", 0)) == 3 and relay_chan_seen.size() == 1 and int(relay_chan_seen[0][0].get("y", 0)) == 2 and int(relay_chan_seen[0][1]) == 1002
	report.append(["ModNet 3-client custom channel (direct/relay/unreliable)", tri_chan_ok, "bcast=%d unrel=%d relay=%d hits=%d relay_hits=%d" % [bcast_count, unrel_ret, relay_count, chan_seen.size(), relay_chan_seen.size()]])
	var peer_list: Array = net_a.get_peer_list()
	report.append(["ModNet peer diagnostics list", peer_list.size() == 2 and bool(peer_list[0].get("synced", false)) and int(peer_list[0].get("id", 0)) == 1002 and int(peer_list[1].get("id", 0)) == 1003, "peers=%s" % str(peer_list.map(func(x): return x.get("id")))])
	# auto snap_request fires on sync and consumes the per-peer cooldown - wait it out first
	await get_tree().create_timer(0.3).timeout
	net_a.add_snapshot_provider("selftest_tri", func(): return {"n": 3}, "")
	var snap_c: Array = []
	net_c2.add_snapshot_consumer("selftest_tri", func(v): snap_c.append(v), "")
	await get_tree().process_frame
	var tri_req_ok: bool = net_c2.request_snapshot()
	for i in 12:
		await get_tree().process_frame
	var tri_snap_ok: bool = tri_req_ok and snap_c.size() >= 1 and int(snap_c[-1].get("n", 0)) == 3
	report.append(["ModNet snapshot to third client", tri_snap_ok, "request=%s received=%d" % [str(tri_req_ok), snap_c.size()]])
	var net_feed: Array = get_activity_log(0, "NET")
	var net_warn_feed: Array = get_activity_log(0, "NET-WARN")
	report.append(["ModNet activity reaches the console feed", _feed_has(net_feed, "synced") and _feed_has(net_feed, "command") and _feed_has(net_feed, "snapshot") and net_warn_feed.size() > 0, "NET=%d NET-WARN=%d" % [net_feed.size(), net_warn_feed.size()]])
	net_a.remove_snapshot_provider("selftest_tri")
	net_a.end_test()
	net_b2.queue_free()
	net_c2.queue_free()
	await get_tree().process_frame

	# world smoke test: boot an offline practice session with mods active
	if Globals.main != null:
		if Globals.get_level() == null:
			Globals.main._on_practice_button_pressed()
		var waited_level: int = 0
		while Globals.gamemode == null and waited_level < 240:
			await get_tree().create_timer(0.25).timeout
			waited_level += 1
		var gm = Globals.gamemode
		var waited: int = 0
		if gm != null:
			# let the queued startup RPCs drain, then join Zelenomash and start a round
			await get_tree().create_timer(1.5).timeout
			if lf_id != "":
				set_value(lf_id, "time_scale", 0.5)
				var practice_ts_ok := is_equal_approx(Engine.time_scale, 0.5)
				# Simulate the exit frame while the level still exists, without unloading it.
				var lobby = Globals.main.lobby_menu
				var was_in_level: bool = lobby.in_level
				lobby.in_level = false
				get_mod(lf_id)._process(0.016)
				var lobby_ts_ok := is_equal_approx(Engine.time_scale, 1.0)
				lobby.in_level = was_in_level
				get_mod(lf_id)._process(0.016)
				var resumed_ts_ok := is_equal_approx(Engine.time_scale, 0.5) and is_equal_approx(float(get_value(lf_id, "time_scale")), 0.5)
				set_value(lf_id, "time_scale", 1.0)
				report.append(["offline speed suspends in the lobby and resumes in practice", practice_ts_ok and lobby_ts_ok and resumed_ts_ok, "practice=%s lobby=%s resumed=%s" % [practice_ts_ok, lobby_ts_ok, resumed_ts_ok]])
			gm.RPC_request_join_team(Network.steam_id, GamemodeManager.TEAM.BANDIT)
			await get_tree().process_frame
			gm.RPC_start_phase(Network.steam_id, GamemodeManager.PHASE.PREGAME, 2.0)
			var retry_tick: int = 0
			while Globals.get_human_by_id(Network.steam_id) == null and waited < 240:
				await get_tree().create_timer(0.25).timeout
				waited += 1
				retry_tick += 1
				if Globals.get_human_by_id(Network.steam_id) == null and retry_tick >= 60:
					retry_tick = 0
					if gm.current_phase == GamemodeManager.PHASE.WAITINGROOM or gm.current_phase == GamemodeManager.PHASE.PREGAME:
						# phase may have been reset by a late startup RPC â€” kick it again
						gm.RPC_request_join_team(Network.steam_id, GamemodeManager.TEAM.BANDIT)
						gm.RPC_start_phase(Network.steam_id, GamemodeManager.PHASE.PREGAME, 2.0)
					elif gm.current_phase == GamemodeManager.PHASE.INGAME:
						gm.respawn_all_players()
		else:
			while Globals.get_human_by_id(Network.steam_id) == null and waited < 240:
				await get_tree().create_timer(0.25).timeout
				waited += 1
		var human = Globals.get_human_by_id(Network.steam_id)
		report.append(["practice world spawns local human", human != null, "level_wait=%.1fs human_wait=%.1fs" % [waited_level * 0.25, waited * 0.25]])
		await get_tree().process_frame
		await get_tree().process_frame
		report.append(["human_spawned event delivered", event_probe[0] >= 1, "count=%d" % event_probe[0]])
		var richer_ok: bool = int(ev_counts["lobby_joined"]) >= 1 and int(ev_counts["host_changed"]) >= 1 and int(ev_counts["team_changed"]) >= 1 and int(ev_counts["phase_changed"]) >= 1 and int(ev_counts["round_started"]) >= 1
		report.append(["richer core events fired (lobby/host/team/phase/round)", richer_ok, str(ev_counts)])
		var sig_counts: Dictionary = get_event_counts()
		Signalbuffer.update_settings.emit()
		await get_tree().process_frame
		var bridge_ok: bool = int(sig_counts.get("player_spawned", 0)) >= 1 and int(sig_counts.get("human_spawned_any", 0)) >= 1 and int(get_event_counts().get("settings_changed", 0)) > int(sig_counts.get("settings_changed", 0))
		report.append(["game signals bridged to loader events", bridge_ok, "player_spawned=%d human_spawned_any=%d human_killed=%d lobby_members_changed=%d settings_changed=%d" % [int(sig_counts.get("player_spawned", 0)), int(sig_counts.get("human_spawned_any", 0)), int(sig_counts.get("human_killed", 0)), int(sig_counts.get("lobby_members_changed", 0)), int(get_event_counts().get("settings_changed", 0))]])
		if human != null:
			# F9 panel in a live match must free the cursor (game force-captures otherwise)
			if !bool(menu.is_open):
				menu.open()
			await get_tree().process_frame
			await get_tree().process_frame
			var override_while_open: bool = human.free_mouse_override and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE
			menu.close()
			await get_tree().create_timer(0.2).timeout
			var override_closed: bool = !human.free_mouse_override
			menu.open()
			await get_tree().create_timer(0.2).timeout
			var override_reopen: bool = human.free_mouse_override and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE
			menu.close()
			report.append(["mod menu in-match unlocks the mouse", override_while_open and override_closed and override_reopen, "open=%s closed=%s reopen=%s" % [str(override_while_open), str(override_closed), str(override_reopen)]])
			# F9 panel is opaque and hides the in-match HUD while open, restores it on close
			var mm_vis_before: Array = []
			for mm_node in get_tree().get_nodes_in_group("hidehud"):
				if mm_node != null and is_instance_valid(mm_node) and mm_node.visible:
					mm_vis_before.append(mm_node.get_instance_id())
			var mm_hui: Node = human.get_node_or_null("human_user_interface")
			menu.open()
			await get_tree().create_timer(0.25).timeout
			var mm_hui_hidden: bool = mm_hui != null and is_instance_valid(mm_hui) and !mm_hui.visible
			var mm_all_hidden: bool = true
			for mm_node2 in get_tree().get_nodes_in_group("hidehud"):
				if mm_node2 != null and is_instance_valid(mm_node2) and mm_vis_before.has(mm_node2.get_instance_id()) and mm_node2.visible:
					mm_all_hidden = false
			var mm_style = menu.root_panel.get_theme_stylebox("panel") if menu.root_panel != null else null
			var mm_opaque: bool = mm_style is StyleBoxFlat and (mm_style as StyleBoxFlat).bg_color.a >= 0.99
			menu.close()
			await get_tree().create_timer(0.25).timeout
			var mm_restored: bool = true
			for mm_id in mm_vis_before:
				var mm_n = instance_from_id(int(mm_id))
				if mm_n != null and is_instance_valid(mm_n) and !mm_n.visible:
					mm_restored = false
			var mm_hui_back: bool = mm_hui != null and is_instance_valid(mm_hui) and mm_hui.visible
			var mm_ok: bool = mm_vis_before.size() > 0 and mm_all_hidden and mm_opaque and mm_restored
			report.append(["F9 panel is opaque and hides the in-match HUD while open, restores on close", mm_ok, "hud=%d hidden=%s opaque=%s restored=%s" % [mm_vis_before.size(), str(mm_all_hidden), str(mm_opaque), str(mm_restored)]])
			report.append(["F9 panel hides the human HUD canvas (key hints, vitals, inventory, held item) while open, restores on close", mm_hui_hidden and mm_hui_back, "hidden=%s restored=%s" % [str(mm_hui_hidden), str(mm_hui_back)]])
			# hiding the HUD yourself while the panel is open must survive closing the panel
			menu.open()
			await get_tree().create_timer(0.2).timeout
			set_value(lf_id, "hide_hud", true)
			await get_tree().create_timer(0.15).timeout
			menu.close()
			await get_tree().create_timer(0.2).timeout
			var mm_stays_hidden: bool = true
			for mm_id2 in mm_vis_before:
				var mm_n2 = instance_from_id(int(mm_id2))
				if mm_n2 != null and is_instance_valid(mm_n2) and mm_n2.visible:
					mm_stays_hidden = false
			set_value(lf_id, "hide_hud", false)
			await get_tree().create_timer(0.15).timeout
			var mm_back_visible: bool = true
			for mm_id3 in mm_vis_before:
				var mm_n3 = instance_from_id(int(mm_id3))
				if mm_n3 != null and is_instance_valid(mm_n3) and !mm_n3.visible:
					mm_back_visible = false
			report.append(["F9 panel close keeps a player-hidden HUD hidden; unhide brings it back", mm_stays_hidden and mm_back_visible and !Globals.hud_hidden, "stays_hidden=%s back=%s" % [str(mm_stays_hidden), str(mm_back_visible)]])

			# third person camera
			var player: Player = Globals.get_player_by_id(Network.steam_id)
			set_value(lf_id, "third_person", true)
			await get_tree().create_timer(0.6).timeout
			var eye_pos: Vector3 = human.camera_target.global_position
			var cam_pos: Vector3 = player.camera.global_position
			var tp_dist: float = cam_pos.distance_to(eye_pos)
			var layer4: bool = (player.camera.cull_mask & 8) != 0
			report.append(["third person puts camera behind human", tp_dist > 1.0 and layer4, "dist=%.2f own_layers_visible=%s" % [tp_dist, str(layer4)]])
			set_value(lf_id, "third_person", false)
			await get_tree().create_timer(0.5).timeout
			var back_dist: float = player.camera.global_position.distance_to(human.camera_target.global_position)
			var layer4_off: bool = (player.camera.cull_mask & 8) == 0
			report.append(["third person off restores first person", back_dist < 0.4 and layer4_off, "dist=%.2f own_layers_hidden=%s" % [back_dist, str(layer4_off)]])

			# face cam: second camera in front looking back at the human; hides the demo body
			var lf_mod_fc = get_mod(lf_id)
			var fc_demo_node: Node3D = human.get_node_or_null("demo_man_v2") as Node3D
			var fc_demo_was: bool = fc_demo_node.visible if fc_demo_node != null else true
			set_value(lf_id, "third_person", true)
			set_value(lf_id, "face_cam", true)
			await get_tree().create_timer(0.7).timeout
			var fc_cam: Camera3D = lf_mod_fc.get("_face_cam") if lf_mod_fc != null else null
			var fc_target: Vector3 = human.camera_target.global_position
			var fc_pos: Vector3 = fc_cam.global_position if fc_cam != null and is_instance_valid(fc_cam) else Vector3.ZERO
			var fc_fwd: Vector3 = -player.camera.global_transform.basis.z
			var fc_front_dist: float = (fc_pos - fc_target).dot(fc_fwd)
			var fc_look_dot: float = 0.0
			if fc_cam != null and is_instance_valid(fc_cam) and fc_pos.distance_to(fc_target) > 0.01:
				fc_look_dot = (-fc_cam.global_transform.basis.z).dot((fc_target - fc_pos).normalized())
			var fc_demo_hidden: bool = fc_demo_node != null and !fc_demo_node.visible
			var fc_capsule_culled: bool = fc_cam != null and is_instance_valid(fc_cam) and (fc_cam.cull_mask & 2) == 0
			var fc_on_ok: bool = fc_cam != null and is_instance_valid(fc_cam) and fc_cam.current and !player.camera.current and fc_front_dist > 1.0 and fc_look_dot > 0.95 and (fc_cam.cull_mask & 8) != 0 and fc_capsule_culled and fc_demo_hidden
			report.append(["face cam: front camera looks back at the human, capsule layer culled, demo body hidden", fc_on_ok, "current=%s dist=%.2f look=%.2f culled2=%s demo_hidden=%s" % [str(fc_cam != null and is_instance_valid(fc_cam) and fc_cam.current), fc_front_dist, fc_look_dot, str(fc_capsule_culled), str(fc_demo_hidden)]])
			set_value(lf_id, "face_cam", false)
			await get_tree().create_timer(0.4).timeout
			var fc_off_ok: bool = player.camera.current and (fc_cam == null or !is_instance_valid(fc_cam) or !fc_cam.current)
			report.append(["face cam off restores the player camera", fc_off_ok, "player_current=%s" % str(player.camera.current)])
			set_value(lf_id, "third_person", false)
			await get_tree().create_timer(0.5).timeout
			var fc_demo_restored: bool = fc_demo_node == null or fc_demo_node.visible == fc_demo_was
			report.append(["third person off restores the demo body visibility", fc_demo_restored, "demo_visible=%s was=%s" % [str(fc_demo_node.visible if fc_demo_node != null else true), str(fc_demo_was)]])

			# extra camera/overlay features
			set_value(lf_id, "fov_value", 100.0)
			set_value(lf_id, "fov_override", true)
			await get_tree().create_timer(0.3).timeout
			var fov_ok: bool = absf(player.camera.fov - 100.0) < 1.6
			var fov_now: float = player.camera.fov
			set_value(lf_id, "fov_override", false)
			report.append(["FOV override applies", fov_ok, "fov=%.1f" % fov_now])

			set_value(lf_id, "crosshair", true)
			set_value(lf_id, "damage_marker", true)
			await get_tree().process_frame
			var lf_mod = get_mod(lf_id)
			var cross = lf_mod._crosshair if lf_mod != null else null
			var marker = lf_mod._marker if lf_mod != null else null
			var overlays_ok: bool = cross != null and is_instance_valid(cross) and cross.visible and marker != null and is_instance_valid(marker) and marker.visible
			set_value(lf_id, "crosshair", false)
			set_value(lf_id, "damage_marker", false)
			report.append(["crosshair + damage marker overlays", overlays_ok, "cross=%s marker=%s" % [str(cross != null), str(marker != null)]])

			set_value(lf_id, "tp_smooth", false)
			set_value(lf_id, "tp_shoulder", 0.8)
			set_value(lf_id, "third_person", true)
			await get_tree().create_timer(0.4).timeout
			var cam_basis: Basis = player.camera.global_transform.basis.orthonormalized()
			var lateral: float = (player.camera.global_position - human.camera_target.global_position).dot(cam_basis.x)
			var shoulder_ok: bool = absf(lateral - 0.8) < 0.3
			set_value(lf_id, "third_person", false)
			set_value(lf_id, "tp_shoulder", 0.0)
			set_value(lf_id, "tp_smooth", true)
			await get_tree().create_timer(0.4).timeout
			report.append(["third-person shoulder offset", shoulder_ok, "lateral=%.2f" % lateral])

			# Items menu in a match: pause entry, pause hidden while open, SPAWN closes with the item in front, REMOVE LAST, can move after closing
			await get_tree().process_frame
			var pvbox_menu: VBoxContainer = _get_pause_vbox()
			var pause_spawn_btn: Button = pvbox_menu.get_node_or_null("mod_item_spawn") as Button if pvbox_menu != null else null
			if player != null and player.pause_menu != null:
				player.pause_menu.visible = true
			open_item_menu()
			if player != null:
				player.input_mouse_motion = Vector2(40.0, 25.0)
			await get_tree().process_frame
			var menu_in_match_ok: bool = is_item_menu_open() and bool(item_spawn_available()) and player != null and player.pause_menu != null and !player.pause_menu.visible and player.input_mouse_motion == Vector2.ZERO
			var menu_spawn_oid: String = str(item_menu.spawn_from_menu(probe_item_key))
			await get_tree().process_frame
			var menu_node = ModNet.get_synced_object(menu_spawn_oid) if !menu_spawn_oid.is_empty() else null
			var menu_spawn_ok: bool = item_menu != null and pause_spawn_btn != null and str(pause_spawn_btn.text) == "SPAWN ITEM" and menu_in_match_ok and !menu_spawn_oid.is_empty() and menu_node != null and menu_node is Item and menu_node.get_parent() == Globals.get_level() and !is_item_menu_open() and !item_menu.visible and last_spawned_item_key == probe_item_key
			report.append(["Items menu in match: pause entry, pause menu hidden, SPAWN closes with the item in front", menu_spawn_ok, "oid=%s node=%s pause_visible=%s closed=%s" % [menu_spawn_oid, str(menu_node != null), str(player.pause_menu.visible) if player != null else "?", str(!is_item_menu_open())]])
			item_menu.remove_last_spawned()
			await get_tree().process_frame
			report.append(["Items menu REMOVE LAST removes the last spawned item", ModNet.get_synced_object(menu_spawn_oid) == null, "oid=%s" % menu_spawn_oid])
			# ADMIN MENU (in-match): MOD ITEMS page injected, switches grids, filters, spawns through ModNet
			await get_tree().process_frame
			var admin_menu: Control = _admin_menu_node()
			var admin_tab_mod: Button = admin_menu.get_node_or_null("main/VBoxContainer/mod_items_tabs/items_tab_mod") as Button if admin_menu != null else null
			var admin_tab_vanilla: Button = admin_menu.get_node_or_null("main/VBoxContainer/mod_items_tabs/items_tab_vanilla") as Button if admin_menu != null else null
			var admin_mod_box: HFlowContainer = admin_menu.get_node_or_null("main/ScrollContainer/mod_items_box") as HFlowContainer if admin_menu != null else null
			var admin_vanilla_box: Control = admin_menu.get_node_or_null("main/ScrollContainer/spawnable_item_box") as Control if admin_menu != null else null
			var admin_installed: bool = admin_menu != null and admin_menu.has_meta("mod_items_installed") and admin_tab_mod != null and admin_tab_vanilla != null and admin_mod_box != null and admin_vanilla_box != null
			var admin_switch_ok: bool = false
			var admin_filter_ok: bool = false
			var admin_spawn_ok: bool = false
			if admin_installed:
				admin_switch_ok = admin_vanilla_box.visible and !admin_mod_box.visible and str(admin_tab_mod.text) == "MOD ITEMS" and str(admin_tab_vanilla.text) == "ITEMS"
				admin_tab_mod.pressed.emit()
				await get_tree().process_frame
				admin_switch_ok = admin_switch_ok and admin_mod_box.visible and !admin_vanilla_box.visible
				var admin_item_tile: Control = null
				var admin_item_btn: Button = null
				var admin_item_remove: Button = null
				for c in admin_mod_box.get_children():
					if c is Control and str(c.get_meta("item_key", "")) == probe_item_key:
						admin_item_tile = c
						admin_item_btn = c.get_node_or_null("spawn") as Button
						admin_item_remove = c.get_node_or_null("remove") as Button
				var admin_filter: LineEdit = admin_menu.get_node_or_null("main/filter") as LineEdit
				if admin_item_tile != null and admin_item_btn != null and admin_item_remove != null and admin_filter != null:
					admin_filter.text = "zz_no_such_item"
					admin_filter.text_changed.emit(admin_filter.text)
					var hidden_ok: bool = !admin_item_tile.visible
					admin_filter.text = ""
					admin_filter.text_changed.emit("")
					admin_filter_ok = hidden_ok and admin_item_tile.visible
					var before_ids: Dictionary = {}
					for sid in ModNet.get_synced_object_ids():
						before_ids[str(sid)] = true
					admin_item_btn.pressed.emit()
					await get_tree().process_frame
					await get_tree().process_frame
					var admin_spawned_sid: String = ""
					for sid in ModNet.get_synced_object_ids():
						if !before_ids.has(str(sid)):
							var s_obj = ModNet.get_synced_object(str(sid))
							if s_obj != null and s_obj is Item and str(s_obj.get_meta("mod_item", "")) == "user_selftest_items":
								admin_spawn_ok = s_obj.get_parent() == Globals.get_level()
								admin_spawned_sid = str(sid)
					if !admin_spawned_sid.is_empty():
						var fresh_remove: Button = null
						for c in admin_mod_box.get_children():
							if c is Control and !c.is_queued_for_deletion() and str(c.get_meta("item_key", "")) == probe_item_key:
								fresh_remove = c.get_node_or_null("remove") as Button
						var remove_ready_ok: bool = fresh_remove != null and !fresh_remove.disabled
						if fresh_remove != null:
							fresh_remove.pressed.emit()
							await get_tree().process_frame
							await get_tree().process_frame
						var removed_ok: bool = remove_ready_ok and ModNet.get_synced_object(admin_spawned_sid) == null and get_spawned_mod_item_ids("").is_empty()
						admin_spawn_ok = admin_spawn_ok and removed_ok
						remove_mod_item(admin_spawned_sid)
				admin_tab_vanilla.pressed.emit()
				await get_tree().process_frame
				admin_switch_ok = admin_switch_ok and admin_vanilla_box.visible and !admin_mod_box.visible
			report.append(["ADMIN MENU: MOD ITEMS page injected (grid switch + filter + spawn)", admin_installed and admin_switch_ok and admin_filter_ok and admin_spawn_ok, "installed=%s switch=%s filter=%s spawn=%s" % [str(admin_installed), str(admin_switch_ok), str(admin_filter_ok), str(admin_spawn_ok)]])

			# after closing: pause stays hidden, actions are restored and W actually moves the player again
			for i in 3:
				await get_tree().physics_frame
			var fwd_key: int = KEY_NONE
			if InputMap.has_action("forward"):
				for ev in InputMap.action_get_events("forward"):
					if ev is InputEventKey:
						fwd_key = int(ev.keycode) if int(ev.keycode) != KEY_NONE else int(ev.physical_keycode)
						break
			var moved_ok: bool = fwd_key != KEY_NONE and player != null and !player.pause_menu.visible and !human.free_mouse_override
			if fwd_key != KEY_NONE:
				var ev_fwd: InputEventKey = InputEventKey.new()
				ev_fwd.keycode = fwd_key
				ev_fwd.physical_keycode = fwd_key
				ev_fwd.pressed = true
				Input.parse_input_event(ev_fwd)
				for i in 5:
					await get_tree().physics_frame
				moved_ok = moved_ok and player.input_dir.z < -0.5
				var ev_fwd_up: InputEventKey = InputEventKey.new()
				ev_fwd_up.keycode = fwd_key
				ev_fwd_up.physical_keycode = fwd_key
				ev_fwd_up.pressed = false
				Input.parse_input_event(ev_fwd_up)
				for i in 3:
					await get_tree().physics_frame
			report.append(["closing the Items menu leaves the pause menu hidden and the player able to move", moved_ok, "pause_visible=%s free_mouse=%s input_dir=%s key=%s" % [str(player.pause_menu.visible) if player != null else "?", str(human.free_mouse_override), str(player.input_dir) if player != null else "?", OS.get_keycode_string(fwd_key)]])

			# custom item in a live level: parented under the level, vanilla pickup attach/detach chain works
			var world_item_oid: String = spawn_mod_item(probe_item_key, human.global_position + Vector3(0.5, 1.0, 0.5), 0.0, "probe_item_world")
			await get_tree().process_frame
			var world_item = ModNet.get_synced_object("probe_item_world")
			var world_parent_ok: bool = world_item != null and world_item.get_parent() == Globals.get_level()
			var held_ok: bool = false
			var dropped_ok: bool = false
			if world_item != null and human.armR_manager != null:
				Network.send(0, world_item, "RPC_attach", [human.armR_manager.hand.get_path(), human.armR_manager.get_path(), true])
				for i in 4:
					await get_tree().process_frame
				held_ok = bool(world_item.is_attached) and human.armR_manager.attached_item == world_item
				Network.send(0, world_item, "RPC_detach", [0.0, Vector3.ZERO, false, true])
				for i in 4:
					await get_tree().process_frame
				dropped_ok = !bool(world_item.is_attached) and human.armR_manager.attached_item != world_item
			report.append(["custom item spawns in the level and survives vanilla attach/detach", world_parent_ok and held_ok and dropped_ok, "oid=%s parent=%s held=%s dropped=%s" % [world_item_oid, str(world_item.get_parent().name) if world_item != null and world_item.get_parent() != null else "none", str(held_ok), str(dropped_ok)]])
			if world_item != null:
				remove_mod_item("probe_item_world")
				await get_tree().process_frame

			# whole-character GLB: remote payload, rigid apply, retarget apply, clear
			var char_vlm = human.visual_layer_manager
			var char_re: Skeleton3D = char_vlm.skeleton_manager.RE_skeleton
			var char_cube_hash: String = str(MOD_CHARACTERS.get_entry("user_selftest_chars:cube").get("hash", ""))
			MOD_CHARACTERS.handle_remote_payload({"action": "set", "key": "user_selftest_chars:cube", "hash": "000000000000"}, 424242)
			var char_bad_hash_ok: bool = !MOD_CHARACTERS.get_remote_keys().has(424242)
			MOD_CHARACTERS.handle_remote_payload({"action": "set", "key": "user_selftest_chars:cube", "hash": char_cube_hash}, Network.steam_id)
			await get_tree().process_frame
			await get_tree().process_frame
			var char_remote_state = MOD_CHARACTERS._applied.get(human.get_instance_id())
			var char_remote_mesh: MeshInstance3D = null
			if char_remote_state is Dictionary and char_remote_state.get("model") != null:
				var cstack: Array = [char_remote_state.model]
				while !cstack.is_empty():
					var cn: Node = cstack.pop_back()
					if cn is MeshInstance3D and char_remote_mesh == null:
						char_remote_mesh = cn
					for cc in cn.get_children():
						cstack.append(cc)
			var char_remote_ok: bool = char_bad_hash_ok and MOD_CHARACTERS.get_remote_keys().has(Network.steam_id) and char_remote_state is Dictionary and str(char_remote_state.get("mode", "")) == "rigid" and char_remote_mesh != null
			MOD_CHARACTERS.handle_remote_payload({"action": "clear"}, Network.steam_id)
			await get_tree().process_frame
			var char_remote_clear_ok: bool = !MOD_CHARACTERS.get_remote_keys().has(Network.steam_id) and MOD_CHARACTERS.get_applied_count() == 0
			report.append(["character remote payload: apply to origin human, version-mismatch skip, clear", char_remote_ok and char_remote_clear_ok, "remote=%s cleared=%s" % [str(char_remote_ok), str(char_remote_clear_ok)]])

			var char_apply_ok: bool = apply_character("user_selftest_chars:cube", false)
			await get_tree().process_frame
			await get_tree().process_frame
			var char_state = MOD_CHARACTERS._applied.get(human.get_instance_id())
			var char_rig: Node3D = char_re.get_node_or_null("mod_character_rig") as Node3D
			var char_model: Node = char_rig.get_child(0) if char_rig != null and char_rig.get_child_count() > 0 else null
			var char_visible_vanilla: int = 0
			var char_custom_meshes: int = 0
			var char_local_mask_ok: bool = false
			var char_stack: Array = [char_re]
			while !char_stack.is_empty():
				var cnode: Node = char_stack.pop_back()
				if cnode is MeshInstance3D:
					if cnode.has_meta("mod_character_mesh"):
						char_custom_meshes += 1
						if !char_local_mask_ok and !(cnode as MeshInstance3D).get_layer_mask_value(1) and (cnode as MeshInstance3D).get_layer_mask_value(4):
							char_local_mask_ok = true
					elif (cnode as MeshInstance3D).visible:
						char_visible_vanilla += 1
				for cc2 in cnode.get_children():
					char_stack.append(cc2)
			var char_placed_ok: bool = false
			if char_model != null and char_model is Node3D and char_state is Dictionary:
				var char_entry: Dictionary = char_state.get("entry", {})
				var char_placed_bb: AABB = (char_model as Node3D).transform * (char_entry.get("aabb", AABB()) as AABB)
				char_placed_ok = absf(char_placed_bb.size.y - 1.8) < 0.05 and absf(char_placed_bb.position.y) < 0.01
			var char_upright_ok: bool = char_rig != null and char_rig.global_transform.basis.y.dot(Vector3.UP) > 0.9 and char_rig.global_position.distance_to(char_re.global_transform.origin) < 0.15
			var char_rigid_ok: bool = char_apply_ok and char_state is Dictionary and str(char_state.get("mode", "")) == "rigid" and char_rig != null and char_model != null and char_custom_meshes > 0 and char_visible_vanilla == 0 and char_local_mask_ok and char_placed_ok and char_upright_ok and get_active_character_key() == "user_selftest_chars:cube"
			report.append(["character apply (rigid): hides vanilla meshes, upright rig on hips, fits height, layer mask, active key", char_rigid_ok, "applied=%s rig=%s model=%s vanilla_visible=%d custom=%d mask=%s placed=%s upright=%s" % [str(char_apply_ok), str(char_rig != null), str(char_model != null), char_visible_vanilla, char_custom_meshes, str(char_local_mask_ok), str(char_placed_ok), str(char_upright_ok)]])
			var char_ret_apply_ok: bool = apply_character("user_selftest_chars:rig", false)
			await get_tree().process_frame
			var char_ret_state = MOD_CHARACTERS._applied.get(human.get_instance_id())
			var char_ret_ok: bool = false
			var char_ret_drive_ok: bool = false
			if char_ret_apply_ok and char_ret_state is Dictionary and str(char_ret_state.get("mode", "")) == "retarget":
				var char_ret_skel: Skeleton3D = char_ret_state.get("skel")
				var char_ret_map: Array = char_ret_state.get("map", [])
				var char_ret_cb = char_ret_state.get("pose_cb")
				char_ret_ok = char_ret_skel != null and char_ret_skel.get_parent() == char_re and char_ret_skel.get_bone_count() >= 20 and char_ret_map.size() >= 12 and char_ret_cb is Callable and char_re.skeleton_updated.is_connected(char_ret_cb)
				if char_ret_ok:
					var char_cidx: int = int(char_ret_map[0][0])
					var char_vidx: int = int(char_ret_map[0][1])
					var char_saved_q: Quaternion = char_re.get_bone_pose_rotation(char_vidx)
					var char_pose_before: Transform3D = char_ret_skel.get_bone_global_pose(char_cidx)
					char_re.set_bone_pose_rotation(char_vidx, char_saved_q * Quaternion.from_euler(Vector3(0.25, 0.1, 0.0)))
					MOD_CHARACTERS._capture_vanilla_pose(char_ret_state, char_re)
					MOD_CHARACTERS.tick()
					var char_pose_after: Transform3D = char_ret_skel.get_bone_global_pose(char_cidx)
					char_re.set_bone_pose_rotation(char_vidx, char_saved_q)
					MOD_CHARACTERS._capture_vanilla_pose(char_ret_state, char_re)
					MOD_CHARACTERS.tick()
					char_ret_drive_ok = !char_pose_before.is_equal_approx(char_pose_after)
			report.append(["character apply (retarget): drives model skeleton from vanilla visual skeleton", char_ret_apply_ok and char_ret_ok and char_ret_drive_ok, "applied=%s mapped=%s drive=%s" % [str(char_ret_apply_ok), str(char_ret_ok), str(char_ret_drive_ok)]])
			var char_map_apply_ok: bool = apply_character("user_selftest_chars:mapped", false)
			await get_tree().process_frame
			var char_map_state = MOD_CHARACTERS._applied.get(human.get_instance_id())
			var char_map_ok: bool = char_map_apply_ok and char_map_state is Dictionary and str(char_map_state.get("mode", "")) == "rigid" and char_map_state.get("rig") != null and char_map_state.get("skel") != null and (char_map_state.get("map", []) as Array).size() == 3
			var char_map_drive_ok: bool = false
			if char_map_ok:
				var char_map_skel: Skeleton3D = char_map_state.skel
				var char_map_arr: Array = char_map_state.map
				var char_map_cidx: int = int(char_map_arr[0][0])
				var char_map_vidx: int = int(char_map_arr[0][1])
				var char_map_saved: Quaternion = char_re.get_bone_pose_rotation(char_map_vidx)
				var char_map_before: Transform3D = char_map_skel.get_bone_global_pose(char_map_cidx)
				char_re.set_bone_pose_rotation(char_map_vidx, char_map_saved * Quaternion.from_euler(Vector3(0.2, 0.0, 0.0)))
				MOD_CHARACTERS._capture_vanilla_pose(char_map_state, char_re)
				MOD_CHARACTERS.tick()
				var char_map_after: Transform3D = char_map_skel.get_bone_global_pose(char_map_cidx)
				char_re.set_bone_pose_rotation(char_map_vidx, char_map_saved)
				MOD_CHARACTERS._capture_vanilla_pose(char_map_state, char_re)
				MOD_CHARACTERS.tick()
				char_map_drive_ok = !char_map_before.is_equal_approx(char_map_after)
			report.append(["character rigid + explicit bone_map drives mapped skeleton bones", char_map_ok and char_map_drive_ok, "applied=%s ok=%s drive=%s" % [str(char_map_apply_ok), str(char_map_ok), str(char_map_drive_ok)]])
			clear_character(false)
			await get_tree().process_frame
			var char_restored_visible: int = 0
			var char_restore_stack: Array = [char_re]
			while !char_restore_stack.is_empty():
				var rnode: Node = char_restore_stack.pop_back()
				if rnode is MeshInstance3D and !rnode.has_meta("mod_character_mesh") and (rnode as MeshInstance3D).visible:
					char_restored_visible += 1
				for rc in rnode.get_children():
					char_restore_stack.append(rc)
			var char_clear_ok: bool = MOD_CHARACTERS.get_applied_count() == 0 and get_active_character_key().is_empty() and char_re.get_node_or_null("mod_character_rig") == null and char_restored_visible > 0
			report.append(["character clear restores vanilla layers + removes custom nodes", char_clear_ok, "applied=%d active='%s' restored_visible=%d" % [MOD_CHARACTERS.get_applied_count(), get_active_character_key(), char_restored_visible]])
			# Character Core v2 live: socket markers, proxy collision swap, limb grip fit, local eye view
			var v2_pre_stow_l: Transform3D = human.stow_point_L.transform
			var v2_pre_stow_r: Transform3D = human.stow_point_R.transform
			var v2_holster: Node3D = char_vlm.find_holster_point("primary_weapon")
			var v2_pre_holster: Transform3D = v2_holster.transform if v2_holster != null else Transform3D.IDENTITY
			var v2_swap_bones: Array = ["hips", "head", "hand_L"]
			var v2_orig_disabled: Dictionary = {}
			for v2_bn in v2_swap_bones:
				var v2_bone: Node = human.get_node_or_null("bones/" + v2_bn)
				if v2_bone != null:
					for v2_c in v2_bone.get_children():
						if v2_c is CollisionShape3D and !v2_c.has_meta("mod_character_proxy"):
							v2_orig_disabled[v2_c.get_instance_id()] = v2_c.disabled
			var v2_apply_ok: bool = apply_character("user_selftest_chars:v2rig", false)
			await get_tree().physics_frame
			await get_tree().physics_frame
			await get_tree().physics_frame
			await get_tree().process_frame
			MOD_CHARACTERS.tick()
			var v2_state = MOD_CHARACTERS._applied.get(human.get_instance_id())
			var v2_skel: Skeleton3D = v2_state.get("skel") if v2_state is Dictionary else null
			var v2_frame: Transform3D = human.hips.global_transform * CHAR_FIT.rest(char_re, "hips").affine_inverse()
			var v2_sock: Dictionary = (v2_state.get("entry", {}) as Dictionary).get("sockets", {}) if v2_state is Dictionary else {}
			var v2_mark_ok: bool = v2_state is Dictionary and v2_sock.size() == 6 \
				and human.stow_point_L.global_position.distance_to(v2_frame * CHAR_FIT.vec(v2_sock.stow_l.pos)) < 0.005 \
				and human.stow_point_R.global_position.distance_to(v2_frame * CHAR_FIT.vec(v2_sock.stow_r.pos)) < 0.005 \
				and v2_holster != null and is_instance_valid(v2_holster) and v2_holster.global_position.distance_to(v2_frame * CHAR_FIT.vec(v2_sock.back.pos)) < 0.005
			var v2_proxy_ok: bool = v2_state is Dictionary and (v2_state.get("proxies", []) as Array).size() == 4 and (v2_state.get("swapped", {}) as Dictionary).size() == 3
			var v2_proxy_seen: int = 0
			var v2_proxy_types: Array = []
			var v2_vanilla_disabled_ok: bool = true
			for v2_bn2 in v2_swap_bones:
				var v2_bone2: Node = human.get_node_or_null("bones/" + v2_bn2)
				var v2_direct_shapes: int = 0
				for v2_c2 in v2_bone2.get_children():
					if v2_c2 is CollisionShape3D:
						if v2_c2.has_meta("mod_character_proxy"):
							v2_proxy_seen += 1
							if (v2_c2 as CollisionShape3D).disabled:
								v2_proxy_ok = false
							var v2_sh: Shape3D = (v2_c2 as CollisionShape3D).shape
							v2_proxy_types.append("box" if v2_sh is BoxShape3D else ("capsule" if v2_sh is CapsuleShape3D else ("sphere" if v2_sh is SphereShape3D else "?")))
						else:
							v2_direct_shapes += 1
							if !bool((v2_c2 as CollisionShape3D).disabled):
								v2_vanilla_disabled_ok = false
				if v2_direct_shapes < 1:
					v2_vanilla_disabled_ok = false
			v2_proxy_types.sort()
			v2_proxy_ok = v2_proxy_ok and v2_proxy_seen == 4 and v2_proxy_types == ["box", "box", "capsule", "sphere"] and v2_vanilla_disabled_ok
			var v2_foot_untouched: bool = true
			var v2_foot: Node = human.get_node_or_null("bones/foot_L")
			if v2_foot != null:
				for v2_fc in v2_foot.get_children():
					if v2_fc is CollisionShape3D and (v2_fc.has_meta("mod_character_proxy") or bool((v2_fc as CollisionShape3D).disabled)):
						v2_foot_untouched = false
			v2_proxy_ok = v2_proxy_ok and v2_foot_untouched
			var v2_limb_ok: bool = v2_state is Dictionary and v2_skel != null and (v2_state.get("limbs", []) as Array).size() == 2
			if v2_limb_ok:
				for v2_l in v2_state.limbs:
					var v2_li: int = int(v2_l.idx)
					var v2_lp: Node3D = v2_l.point
					var v2_ls: Dictionary = v2_l.spec
					if !is_instance_valid(v2_lp) or v2_li < 0 or v2_li >= v2_skel.get_bone_count():
						v2_limb_ok = false
						continue
					var v2_wrist: Transform3D = v2_skel.global_transform * v2_skel.get_bone_global_pose(v2_li)
					if (v2_wrist * CHAR_FIT.vec(v2_ls.pos)).distance_to(v2_lp.global_position) > 0.01:
						v2_limb_ok = false
			var v2_eye: Node = v2_state.get("eye") if v2_state is Dictionary else null
			var v2_eye_offset_expected: Vector3 = CHAR_FIT.rest(char_re, "head").affine_inverse() * CHAR_FIT.vec(v2_sock.get("eyes", {}).get("pos", [0, 0, 0])) - Vector3(0.0, 0.07, 0.067)
			var v2_eye_ok: bool = v2_sock.has("eyes") and v2_eye != null and is_instance_valid(v2_eye) and v2_eye.get_parent() == human and v2_eye.get("offset") is Vector3 and (v2_eye.get("offset") as Vector3).distance_to(v2_eye_offset_expected) < 0.001
			var v2_eye_target_ok: bool = false
			if v2_eye_ok and human.authority and human.alive and human.input_movement_state != 2:
				var v2_eye_target: Vector3 = human.eyespoint.global_position + human.screen_shake_offset + human.head.global_basis * (v2_eye.get("offset") as Vector3)
				v2_eye_target_ok = human.camera_target.global_position.distance_to(v2_eye_target) < 0.005
				v2_eye_ok = v2_eye_target_ok
			elif v2_eye_ok:
				v2_eye_ok = false
			report.append(["character v2 live: stow/back socket markers, proxy collision swap, limb grip fit, local eye view", v2_apply_ok and v2_mark_ok and v2_proxy_ok and v2_limb_ok and v2_eye_ok, "apply=%s mark=%s proxy=%s(seen=%d foot=%s) limb=%s eye=%s" % [str(v2_apply_ok), str(v2_mark_ok), str(v2_proxy_ok), v2_proxy_seen, str(v2_foot_untouched), str(v2_limb_ok), str(v2_eye_ok)]])
			# fallback: Fit.update(false) removes proxies and restores vanilla shapes; re-allow rebuilds and old nodes free
			CHAR_FIT.update(v2_state, char_re, false)
			var v2_restore_ok: bool = v2_state is Dictionary and (v2_state.get("proxies", []) as Array).is_empty() and (v2_state.get("swapped", {}) as Dictionary).is_empty()
			var v2_restored_disabled_ok: bool = true
			for v2_id in v2_orig_disabled.keys():
				var v2_orig_node = instance_from_id(int(v2_id))
				if v2_orig_node == null or !is_instance_valid(v2_orig_node) or bool((v2_orig_node as CollisionShape3D).disabled) != bool(v2_orig_disabled[v2_id]):
					v2_restored_disabled_ok = false
			CHAR_FIT.update(v2_state, char_re, true)
			var v2_reproxy_ok: bool = v2_state is Dictionary and (v2_state.get("proxies", []) as Array).size() == 4 and (v2_state.get("swapped", {}) as Dictionary).size() == 3
			await get_tree().process_frame
			var v2_reproxy_count: int = 0
			var v2_vanilla_disabled_again: bool = true
			for v2_bn3 in v2_swap_bones:
				var v2_bone3: Node = human.get_node_or_null("bones/" + v2_bn3)
				for v2_c3 in v2_bone3.get_children():
					if v2_c3 is CollisionShape3D:
						if v2_c3.has_meta("mod_character_proxy"):
							v2_reproxy_count += 1
						elif !bool((v2_c3 as CollisionShape3D).disabled):
							v2_vanilla_disabled_again = false
			var v2_reproxy_ok2: bool = v2_reproxy_ok and v2_reproxy_count == 4 and v2_vanilla_disabled_again
			report.append(["character v2 proxy collision falls back to vanilla shapes when disallowed and rebuilds on re-allow", v2_restore_ok and v2_restored_disabled_ok and v2_reproxy_ok2, "restore=%s vanilla_disabled=%s reproxy=%s count=%d vanilla_again=%s" % [str(v2_restore_ok), str(v2_restored_disabled_ok), str(v2_reproxy_ok), v2_reproxy_count, str(v2_vanilla_disabled_again)]])
			clear_character(false)
			await get_tree().process_frame
			await get_tree().process_frame
			var v2_clear_ok: bool = MOD_CHARACTERS.get_applied_count() == 0 and get_active_character_key().is_empty() and v2_state is Dictionary and !is_instance_valid(v2_state.get("eye")) and !is_instance_valid(v2_skel)
			var v2_clear_shapes_ok: bool = true
			var v2_clear_leftovers: int = 0
			for v2_bn5 in v2_swap_bones:
				var v2_bone5: Node = human.get_node_or_null("bones/" + v2_bn5)
				for v2_c5 in v2_bone5.get_children():
					if v2_c5 is CollisionShape3D and v2_c5.has_meta("mod_character_proxy"):
						v2_clear_leftovers += 1
			for v2_id2 in v2_orig_disabled.keys():
				var v2_orig_node2 = instance_from_id(int(v2_id2))
				if v2_orig_node2 == null or !is_instance_valid(v2_orig_node2) or bool((v2_orig_node2 as CollisionShape3D).disabled) != bool(v2_orig_disabled[v2_id2]):
					v2_clear_shapes_ok = false
			var v2_clear_marks_ok: bool = human.stow_point_L.transform.is_equal_approx(v2_pre_stow_l) and human.stow_point_R.transform.is_equal_approx(v2_pre_stow_r) and (v2_holster == null or !is_instance_valid(v2_holster) or v2_holster.transform.is_equal_approx(v2_pre_holster))
			report.append(["character v2 clear restores socket markers, vanilla collision and removes eye/proxies/custom rig", v2_clear_ok and v2_clear_shapes_ok and v2_clear_leftovers == 0 and v2_clear_marks_ok, "state=%s shapes=%s markers=%s leftovers=%d" % [str(v2_clear_ok), str(v2_clear_shapes_ok), str(v2_clear_marks_ok), v2_clear_leftovers]])

			# emotes: live playback on the vanilla skeleton, IK parked/restored, remote payload, custom follow
			var em_re: Skeleton3D = char_re
			var em_play_ok: bool = play_emote(clip_key, false)
			await get_tree().create_timer(0.45).timeout
			var em_state = MOD_EMOTES._active.get(human.get_instance_id())
			var em_iks: Array = []
			for em_ch in em_re.get_children():
				if em_ch is SkeletonIK3D:
					em_iks.append(em_ch)
			var em_ik_parked: bool = em_iks.size() >= 4
			for em_ik in em_iks:
				if (em_ik as SkeletonIK3D).is_running():
					em_ik_parked = false
			var em_drv_ok: bool = em_re.get_node_or_null("mod_emote_driver") != null
			var em_active_ok: bool = em_play_ok and em_state is Dictionary and bool(em_state.get("is_local", false)) and float(em_state.get("time", 0.0)) > 0.2 and get_active_emote_key() == clip_key and em_ik_parked and em_drv_ok
			report.append(["emote plays on the vanilla human: driver mounted, clip time advances, IK parked", em_active_ok, "play=%s state=%s iks=%d time=%.2f" % [str(em_play_ok), str(em_state is Dictionary), em_iks.size(), (float(em_state.get("time", 0.0)) if em_state is Dictionary else -1.0)]])
			stop_emote(false)
			await get_tree().create_timer(0.25).timeout
			var em_ik_back: bool = true
			for em_ik2 in em_iks:
				if !(em_ik2 as SkeletonIK3D).is_running():
					em_ik_back = false
			var em_stop_ok: bool = get_active_emote_key().is_empty() and MOD_EMOTES._active.get(human.get_instance_id()) == null and em_re.get_node_or_null("mod_emote_driver") == null and em_ik_back
			report.append(["emote stop restores IK and removes the skeleton driver", em_stop_ok, "active='%s' ik_back=%s" % [get_active_emote_key(), str(em_ik_back)]])
			var em_hash: String = str(MOD_EMOTES.get_entry(clip_key).get("hash", ""))
			MOD_EMOTES.handle_remote_payload({"action": "play", "key": clip_key, "hash": "000000000000"}, 424242)
			var em_bad_hash_ok: bool = !MOD_EMOTES.get_remote_keys().has(424242)
			MOD_EMOTES.handle_remote_payload({"action": "play", "key": clip_key, "hash": em_hash}, Network.steam_id)
			await get_tree().create_timer(0.35).timeout
			var em_remote_ok: bool = em_bad_hash_ok and MOD_EMOTES.get_remote_keys().has(Network.steam_id) and MOD_EMOTES._active.get(human.get_instance_id()) is Dictionary
			var em_char_ok: bool = apply_character("user_selftest_chars:rig", false)
			await get_tree().create_timer(0.45).timeout
			var em_ret_state = MOD_CHARACTERS._applied.get(human.get_instance_id())
			var em_follow_ok: bool = false
			if em_char_ok and em_ret_state is Dictionary and em_ret_state.get("skel") != null:
				var em_cskel: Skeleton3D = em_ret_state.skel
				var em_cmap: Array = em_ret_state.get("map", [])
				if em_cmap.size() > 0:
					var em_ci: int = int(em_cmap[0][0])
					var em_cpose: Transform3D = em_cskel.get_bone_global_pose(em_ci)
					var em_crest: Transform3D = em_cskel.get_bone_global_rest(em_ci)
					em_follow_ok = !em_cpose.basis.orthonormalized().is_equal_approx(em_crest.basis.orthonormalized())
			MOD_EMOTES.handle_remote_payload({"action": "stop"}, Network.steam_id)
			await get_tree().create_timer(0.2).timeout
			var em_remote_clear_ok: bool = !MOD_EMOTES.get_remote_keys().has(Network.steam_id) and MOD_EMOTES._active.get(human.get_instance_id()) == null
			MOD_EMOTES.handle_remote_payload({"action": "play", "key": clip_key, "hash": em_hash}, 424243)
			var em_pending_ok: bool = MOD_EMOTES.get_remote_keys().has(424243)
			MOD_EMOTES.on_peer_lost(424243)
			em_pending_ok = em_pending_ok and !MOD_EMOTES.get_remote_keys().has(424243)
			em_remote_clear_ok = em_remote_clear_ok and em_pending_ok
			clear_character(false)
			await get_tree().process_frame
			report.append(["emote remote payload (hash check, stop) + whole-character model follows the dance", em_remote_ok and em_remote_clear_ok and em_follow_ok, "remote=%s clear=%s char_follow=%s" % [str(em_remote_ok), str(em_remote_clear_ok), str(em_follow_ok)]])
			var emd_play: bool = play_emote(clip_key, false)
			await get_tree().create_timer(0.2).timeout
			set_mod_enabled(peer_mod_id, false)
			await get_tree().create_timer(0.25).timeout
			var emd_clean: bool = !MOD_EMOTES.has_key(clip_key) and get_active_emote_key().is_empty() and em_re.get_node_or_null("mod_emote_driver") == null
			set_mod_enabled(peer_mod_id, true)
			report.append(["disable owner stops playback and drops its clip", emd_play and emd_clean, clip_key])
			menu.open()
			await get_tree().process_frame
			var stacked := push_mouse_override("test_overlay")
			pop_mouse_override("test_overlay")
			var held: bool = has_mouse_override() and human.free_mouse_override
			menu.close()
			await get_tree().create_timer(0.2).timeout
			report.append(["stacked mouse overrides release when both overlays close", stacked and held and !human.free_mouse_override and !has_mouse_override(), ""])
			var aks_item = Globals.spawn_and_equip_object("aks", Network.steam_id, human.get_path(), -1)
			await get_tree().create_timer(0.5).timeout
			var util_meshes: int = MOD_UTIL.find_meshes(aks_item).size()
			var util_rids: int = MOD_UTIL.bone_rids(human).size()
			report.append(["ModUtil mesh + bone helpers", util_meshes > 0 and util_rids > 0, "meshes=%d bone_rids=%d" % [util_meshes, util_rids]])

			# pause menu entry injected by the probe UI mod; disabling it removes tab + entry
			await get_tree().create_timer(0.2).timeout
			var probe_pause_ok: bool = false
			var pvbox: VBoxContainer = _get_pause_vbox()
			if pvbox != null:
				for child in pvbox.get_children():
					if child is Button and child.has_meta("mod_owner") and str(child.get_meta("mod_owner")) == "user_selftest_ui":
						probe_pause_ok = true
			report.append(["mod adds pause menu entry", probe_pause_ok, "pvbox=%s" % str(pvbox != null)])
			set_mod_enabled("user_selftest_ui", false)
			await get_tree().create_timer(0.3).timeout
			var tab_gone: bool = !_mod_tabs.has("Probe Tab")
			var pending_gone: bool = true
			for e in _pending_mod_tabs:
				if str(e.get("title", "")) == "Probe Tab":
					pending_gone = false
			var pause_gone: bool = true
			var pvbox2: VBoxContainer = _get_pause_vbox()
			if pvbox2 != null:
				for child in pvbox2.get_children():
					if child is Button and child.has_meta("mod_owner") and str(child.get_meta("mod_owner")) == "user_selftest_ui":
						pause_gone = false
			report.append(["disabling mod removes its tab and pause entry", tab_gone and pending_gone and pause_gone, "tab_gone=%s pause_gone=%s" % [str(tab_gone), str(pause_gone)]])
			_remove_probe_mod("selftest_ui")

	# panic key: disables every active mod on key press (relay sees it before the game)
	set_mod_enabled(lf_id, true)
	await get_tree().process_frame
	var active_before: int = _active.size()
	var ev_panic: InputEventKey = InputEventKey.new()
	ev_panic.keycode = get_panic_keycode()
	ev_panic.physical_keycode = get_panic_keycode()
	ev_panic.pressed = true
	Input.parse_input_event(ev_panic)
	await get_tree().process_frame
	await get_tree().process_frame
	var ev_panic_up: InputEventKey = InputEventKey.new()
	ev_panic_up.keycode = get_panic_keycode()
	ev_panic_up.physical_keycode = get_panic_keycode()
	ev_panic_up.pressed = false
	Input.parse_input_event(ev_panic_up)
	var panic_ok: bool = active_before >= 1 and _active.size() == 0 and !is_mod_enabled(lf_id) and !is_mod_enabled(peer_mod_id)
	report.append(["panic key disables all active mods", panic_ok, "active_before=%d active_after=%d key=%s" % [active_before, _active.size(), get_panic_key_name()]])

	# always leave probe mods cleaned up, even if a test failed
	for cleanup_name in SELFTEST_PROBES:
		if DirAccess.dir_exists_absolute(USER_DIR.path_join(cleanup_name)):
			_remove_probe_mod(cleanup_name)
	menu.close()
	var ok: bool = true
	for entry in report:
		var passed: bool = entry[1]
		if !passed: ok = false
		print("[SELFTEST] %s  %s  %s" % ["PASS" if passed else "FAIL", entry[0], entry[2]])
	print("[SELFTEST] RESULT: %s" % ("ALL PASS" if ok else "FAILURES"))
	# Let the game unload practice and finish deferred frees before engine shutdown.
	if Network.is_offline_lobby and Network.lobby_id != 0:
		Network.leave_lobby()
	await get_tree().create_timer(1.0, true, false, true).timeout
	get_tree().quit(0 if ok else 1)
