extends Node
## ModLoader autoload â€” client-side mod loader + mod menu for Standard Procedures.
##
## Discovers mods in res://mods/*.gd and user://mods/*.gd (single file) plus
## folder mods user://mods/<name>/mod.gd and res://mods/<name>/mod.gd,
## builds the tabbed F9 overlay + main-menu MODS page, persists enable states,
## control values, per-mod settings and profiles to user://modloader.cfg,
## emits game events to mods, and exposes the ModBase core API.
##
## This script never calls Network.send or any RPC_.

const API_VERSION: int = 8
const Dependencies = preload("res://mods/core/dependencies.gd")
const Packages = preload("res://mods/core/packages.gd")
const FEATURES = ["dependency_ranges", "hook_diagnostics", "startup_recovery", "peer_contracts", "profiling", "versioned_data", "package_validation"]
var data_store := preload("res://mods/core/data_store.gd").new()
var _recovery := preload("res://mods/core/recovery.gd").new()
var _plan: Dictionary = {}
var _costs: Dictionary = {}
var _hook_timings: Dictionary = {}
var _rejected: Dictionary = {}
var _peer_diagnostics := preload("res://mods/core/peer_diagnostics.gd").new()
var _user_order := {}
const BUILTIN_DIR: String = "res://mods"
const USER_DIR: String = "user://mods"
const CONFIG_PATH: String = "user://modloader.cfg"
const MENU_SCRIPT: GDScript = preload("res://mods/mod_menu.gd")
const CONSOLE_SCRIPT: GDScript = preload("res://mods/mod_console.gd")
const ITEM_MENU_SCRIPT: GDScript = preload("res://mods/mod_item_menu.gd")
const MOD_UTIL: GDScript = preload("res://mods/mod_util.gd")
const MOD_ITEMS: GDScript = preload("res://mods/mod_items.gd")
const MOD_CHARACTERS: GDScript = preload("res://mods/mod_characters.gd")
const CHAR_FIT: GDScript = preload("res://mods/character/fit.gd")
const MOD_EMOTES: GDScript = preload("res://mods/mod_emotes.gd")
const RESERVED_FILES: Array[String] = ["mod_base.gd", "mod_loader.gd", "mod_menu.gd", "mod_tab.gd", "mod_util.gd", "mod_items.gd", "mod_item_fx.gd", "mod_item_weapon.gd", "mod_item_base.gd", "mod_item_menu.gd", "mod_characters.gd", "mod_char_menu.gd", "mod_emotes.gd", "mod_custom_tab.gd", "mod_net.gd", "mod_console.gd"]
const CONTROL_VALUE_TYPES: Array[String] = ["toggle", "slider", "choice", "text", "keybind", "color"]
const EVENTS: Array[String] = ["human_spawned", "human_removed", "level_loaded", "level_unloaded", "online_state_changed", "lobby_joined", "lobby_left", "host_changed", "team_changed", "local_killed", "local_damaged", "phase_changed", "round_started", "mod_menu_opened", "mod_menu_closed", "mods_reloaded", "profile_applied", "mod_enabled", "mod_disabled", "player_spawned", "player_removed", "player_banned", "player_became_spectator", "human_spawned_any", "human_killed", "human_removed_any", "human_arrested", "local_item_picked_up", "local_state_changed", "local_ragdoll_toggled", "local_held_item_changed", "settings_changed", "avatar_prefs_changed", "level_load_progress", "buy_menu_requested", "vip_phone_answered", "gamespace_entered", "gamespace_exited", "lobby_members_changed", "team_defeated", "all_hostages_killed", "mod_item_spawned", "mod_item_removed", "character_applied", "character_cleared", "emote_started", "emote_stopped", "mod_reloaded", "interaction_used"]
const BUILTIN_CONSOLE_COMMANDS: Array[String] = ["help", "status", "mods", "items", "chars", "emotes", "emote", "get", "set", "events", "net", "patches", "log", "clear", "echo", "publish", "panic", "profiles", "dump"]
## Public API contract (API 8): every method a mod may call. The self-test fails when one
## of these disappears. Add new public methods here when the API grows.
const PUBLIC_API: Dictionary = {
	"ModLoader": [
		"has_capability", "get_core_profile", "get_hook_diagnostics", "get_recovery_status", "validate_package", "get_dependency_plan",
		"get_peer_diagnostics", "get_hook_timings", "update_mod_settings", "set_local_expression",
		"add_main_menu_tab", "add_mod_timer", "add_pause_menu_entry", "apply_profile",
		"cancel_mod_timer", "cancel_mod_timers", "clear_activity_log", "clear_mod_logs",
		"close_console", "delete_profile", "emit_event", "find_control_def",
		"fire_button", "format_debug_status", "get_active_patches", "get_activity_counts",
		"get_activity_log", "get_api_version", "get_config_version", "get_console_commands",
		"get_console_key_name", "get_console_keycode", "get_debug_status", "get_debug_status_text",
		"get_event_counts", "get_event_names", "get_log_display", "get_mod",
		"get_mod_logs", "get_mod_reason", "get_mod_setting", "get_mod_status",
		"get_mod_tab_titles", "get_mod_timers", "get_mod_warnings", "get_panel_key_name",
		"close_item_menu", "item_menu_open", "item_spawn_available", "open_item_menu", "spawn_item_in_front", "toggle_item_menu",
		"get_panel_keycode", "get_panic_key_name", "get_panic_keycode", "get_profile_names",
		"get_public_api", "get_registered_items", "get_subscriber_count", "get_topics", "get_value",
		"is_console_open", "is_key_down", "is_menu_open", "is_item_menu_open", "is_mod_enabled", "is_typing",
		"push_mouse_override", "pop_mouse_override", "has_mouse_override", "clear_mouse_overrides",
		"log_activity", "open_console", "publish", "register_autoload_patch",
		"register_console_command", "register_control", "register_mod_item", "register_status_provider", "reload_mod",
		"reload_mods", "remove_main_menu_tab", "remove_mod_item", "remove_pause_menu_entry", "run_console_command",
		"sanitize_control_value", "save_profile", "set_control_disabled", "set_loader_setting",
		"set_mod_enabled", "set_mod_setting", "set_value", "set_value_silent",
		"apply_character", "clear_character", "export_mod_pack", "get_active_character_key",
		"get_registered_characters", "register_mod_character", "spawn_mod_item", "toggle_console",
		"trigger_panic", "unregister_console_command", "unregister_mod_character", "unregister_mod_item",
		"unregister_status_providers", "update_choice_options", "validate_mod_character",
		"validate_mod_item", "was_key_pressed", "was_key_released",
		"register_mod_emote", "unregister_mod_emote", "get_registered_emotes", "validate_mod_emote",
		"play_emote", "stop_emote", "get_active_emote_key",
		"register_hook", "unregister_hook", "clear_hooks", "run_hook", "get_hook_names",
		"get_hook_count", "add_engine_node", "get_engine_nodes"
	],
	"ModBase": [
		"has_capability", "read_data", "write_data", "delete_data", "list_data", "require_peer",
		"get_peer_diagnostics", "get_hook_timings", "update_settings", "get_settings", "set_expression", "add_meter", "add_actions", "add_interaction", "get_aim_target",
		"_on_config_migrate", "_on_control", "_on_disable", "_on_enable",
		"_on_event", "_on_input_filter", "_on_topic", "add_button",
		"add_choice", "add_color", "add_custom", "add_heading",
		"add_hotkey", "add_input_filter", "add_keybind", "add_label",
		"add_menu_tab", "add_pause_entry", "add_separator", "add_slider",
		"add_snapshot_consumer", "add_snapshot_provider", "add_text", "add_toggle",
		"after", "apply_local_outfit", "cancel_timer", "cancel_timers",
		"clear_events", "clear_hotkeys", "clear_input_filters", "clear_subscriptions",
		"close_console", "connect_event", "count_topic_subscribers", "disconnect_event",
		"apply_character", "clear_character", "every", "export_pack", "get_debug_status", "get_debug_status_text", "get_event_counts",
		"get_gamemode", "get_hotkey_code", "get_level", "get_local_human",
		"get_local_manager", "get_local_player", "get_mod_status", "get_registered_items", "get_setting",
		"get_registered_characters", "get_subscribed_topics", "is_character_active", "is_console_open", "is_host", "is_in_level", "is_item_menu_open", "is_menu_open",
		"push_mouse_override", "pop_mouse_override",
		"is_offline", "is_typing", "key_down", "key_matches",
		"key_pressed", "key_released", "log_activity", "log_error",
		"log_msg", "log_warn", "net", "net_map_event",
		"net_play_audio", "net_remove_object", "net_spawn_object", "net_stop_audio",
		"net_visual_event", "open_console", "open_item_menu", "close_item_menu", "publish", "register_console_command",
		"register_character", "register_character_manifest", "register_item", "register_item_manifest", "register_net_command", "register_status_provider", "remove_item",
		"restore_local_outfit", "run_console",
		"send_net_command", "set_setting", "spawn_item", "spawn_item_in_front", "subscribe", "toast",
		"toggle_console", "toggle_item_menu", "unregister_character", "unregister_console_command", "unregister_item", "unsubscribe", "validate_character", "validate_item",
		"register_emote", "unregister_emote", "get_registered_emotes", "validate_emote", "play_emote", "stop_emote", "is_emoting",
		"register_hook", "unregister_hook", "clear_hooks", "get_hook_count",
		"get_scene_root", "get_autoload", "get_game_node", "get_nodes_in_group",
		"instantiate_scene", "add_engine_node", "get_engine_nodes", "_on_tick", "_on_physics_tick"
	],
	"ModNet": [
		"get_network_usage", "reset_network_usage", "get_compatibility_report", "register_compatibility_requirements", "unregister_compatibility_requirements",
		"add_snapshot_consumer", "add_snapshot_provider", "begin_test", "end_test",
		"get_audio_event_node", "get_local_caps", "get_owner_peers", "get_peer_info", "get_peer_list",
		"get_registered_command_names", "get_rejected_command_count", "get_synced_object", "get_synced_object_ids",
		"get_synced_peers", "has_audio_event", "map_event", "peer_has_mod", "play_audio",
		"register_channel", "register_command", "remove_object", "remove_snapshot_consumer",
		"remove_snapshot_provider", "remove_synced_object", "request_snapshot", "send_command",
		"send_packet", "send_snapshot_to", "spawn_item", "spawn_object", "stop_audio",
		"unregister_channel", "unregister_command", "unregister_owner", "visual_event",
		"send_emote"
	]
}
const LATE_PRIORITY_BASE: int = 1000

class InputRelay extends Node:
	## Sits as the LAST child of the root: _input fires in reverse tree order, so
	## this relay sees every event before the game's main tree does.
	var loader_ref: Node = null

	func _input(event: InputEvent) -> void:
		if loader_ref == null:
			return
		loader_ref._track_key_event(event)
		if loader_ref._handle_console_key(event):
			get_viewport().set_input_as_handled()
			return
		if loader_ref._handle_item_menu_key(event):
			get_viewport().set_input_as_handled()
			return
		if loader_ref._dispatch_hotkeys(event):
			get_viewport().set_input_as_handled()
			return
		if loader_ref._handle_panic_key(event):
			get_viewport().set_input_as_handled()
			return
		if loader_ref._dispatch_input_filters(event):
			get_viewport().set_input_as_handled()

var mods: Array = []
var mod_controls: Dictionary = {}
var mod_states: Dictionary = {}
var mod_enabled: Dictionary = {}
var mod_settings: Dictionary = {}
var menu: CanvasLayer = null
var debug_console: CanvasLayer = null
var item_menu: CanvasLayer = null
var tab_page: Control = null
var main_menu_mods_button: Button = null
var host_modded_checkbutton: CheckButton = null
var loader_settings: Dictionary = {"quick_panel_key": KEY_F9, "auto_modded_tag": true, "panic_key": KEY_F12, "auto_disable_online_unsafe": true, "debug_console_key": KEY_F2}
var profiles: Dictionary = {}
var capturing_key: bool = false
var last_spawned_item_key: String = ""
var _spawned_mod_items: Dictionary = {}   # object id -> item key (spawned locally)

const LOG_LIMIT: int = 80
const CONFIG_VERSION: int = 1
const ACTIVITY_LIMIT: int = 800

var activity_log: Array = []
var _activity_seq: int = 0
var _event_counts: Dictionary = {}
var _hide_hud_removed: Array = []            # events stripped from the vanilla hide_hud action
var _suspended_action_events: Dictionary = {}  # action -> events stripped while the console is open
var _mouse_override_holders: Dictionary = {}  # overlay name -> true while it wants the cursor free
var _mouse_override_saved: int = -1           # 0/1 = Human.free_mouse_override before the first holder, -1 = none
var _mouse_override_human_id: int = 0         # instance id of the Human the saved value came from
const ACTIVITY_RATE_LIMIT: int = 600          # feed lines per second before bursts are collapsed
const PUBLISH_LOG_INTERVAL_MS: int = 1000
var _act_window_start: int = 0
var _act_window_count: int = 0
var _act_dropped: int = 0
var _publish_log: Dictionary = {}            # topic -> [last_ms, suppressed_since_last_line]
const CONFIG_BACKUP_PATH: String = "user://modloader.cfg.bak"
const CONFIG_TEMP_PATH: String = "user://modloader.cfg.tmp"
const MOD_TIMER_LIMIT: int = 64
const STATUS_PROVIDER_LIMIT: int = 1500
var _mod_timers: Dictionary = {}            # mod_id -> Array of timer dicts (API 5)
var _timer_seq: int = 0
var _console_commands: Dictionary = {}      # name -> {"cb": Callable, "help": String, "owner": String}
var _status_providers: Array = []           # {"title": String, "cb": Callable, "owner": String}
var _in_status_format: bool = false
var _keys_down: Dictionary = {}             # keycode -> true
var _keys_pressed: Dictionary = {}          # keycode -> process frame of the last press
var _keys_released: Dictionary = {}         # keycode -> process frame of the last release
var _local_human_node: Node = null          # local Human our signal hooks are attached to
var _gamemode_node: Node = null             # gamemode our signal hooks are attached to
var _held_item_cbs: Dictionary = {}         # manager name -> bound Callable
var _last_load_pct: int = -1

var mod_reasons: Dictionary = {}      # mod_id -> human-readable reason it can't run / is off
var mod_warnings: Dictionary = {}     # mod_id -> Array[String] validation / dev notes
var mod_logs: Dictionary = {}         # mod_id -> Array[String] ring buffer from log_msg()
var mod_versions: Dictionary = {}     # mod_id -> stored config_version of the mod's values

var _active: Dictionary = {}
var _auto_disabled: Dictionary = {}    # mod_id -> true when turned off because a dependency went off
var _mod_validation: Dictionary = {}   # mod_id -> permanent block reason (API / cycle / self)
var _input_relay: InputRelay = null
var _mod_tabs: Dictionary = {}        # title -> {"owner", "page", "button"}
var _pending_mod_tabs: Array = []     # registered before the main menu exists
var _pause_entries: Array = []        # {"owner", "label", "callback"}
var _pause_buttons: Array = []
var _pause_menu_bound: Node = null
var _config: ConfigFile = ConfigFile.new()
var _selftest: bool = false
var _poll_events: bool = true
var _last_local_human_id: int = 0
var _last_level_id: int = 0
var _last_offline: bool = false
var _last_lobby_id_ev: int = 0
var _last_host_id_ev: int = 0
var _last_phase: int = -1
var _last_local_team: int = -1
var _last_local_alive: bool = true
var _last_recent_hits: int = 0
var _last_online_session: bool = false
var _auto_disabled_online: Dictionary = {}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_install_autoload_patches()
	DirAccess.make_dir_recursive_absolute(USER_DIR)
	var startup := _recovery.begin_startup(OS.get_cmdline_user_args())
	if startup.safe_mode:
		push_warning("[ModLoader] User mods skipped. " + startup.reason)
	else:
		_seed_bundled_user_mods()
	if !startup.marker_error.is_empty(): push_warning(startup.marker_error)
	_load_config()
	_discover_mods()
	log_activity("CORE", "discovered %d mod(s)" % mods.size(), false)
	menu = MENU_SCRIPT.new()
	menu.name = "ModMenu"
	add_child(menu)
	menu.initialize(self)
	debug_console = CONSOLE_SCRIPT.new()
	debug_console.name = "ModConsole"
	debug_console.initialize(self)
	add_child(debug_console)
	item_menu = ITEM_MENU_SCRIPT.new()
	item_menu.name = "ModItemMenu"
	item_menu.initialize(self)
	add_child(item_menu)
	_sync_console_input_guard()
	_connect_game_signals()
	if SaveSystem != null and SaveSystem.has_signal("keybinds_updated"):
		SaveSystem.keybinds_updated.connect(func(): _sync_console_input_guard.call_deferred())
	_last_offline = Network.is_offline_lobby
	for mod in mods:
		var wanted: bool = bool(mod_enabled.get(mod.mod_id, mod.default_enabled))
		mod_enabled.erase(mod.mod_id)
		set_mod_enabled(mod.mod_id, wanted)
	_save_config()
	if !_recovery.finish_startup(): push_warning(_recovery.get_status().marker_error)
	_install_main_menu.call_deferred()
	_install_world_patches.call_deferred()
	_install_input_relay.call_deferred()
	log_activity("CORE", "ModLoader ready: %d mod(s), panel %s, console %s, panic %s" % [mods.size(), get_panel_key_name(), get_console_key_name(), get_panic_key_name()], false)
	print("[ModLoader] ready â€” %d mod(s), user mods: %s, menu key F9" % [mods.size(), ProjectSettings.globalize_path(USER_DIR)])

func _exit_tree() -> void:
	## Never leave the InputMap stripped if the loader leaves the tree with the console open.
	_restore_game_actions()

# ---------------------------------------------------------------- discovery

const BUNDLED_USER_MODS_DIR: String = "ModLoader/usermods"

func _seed_bundled_user_mods() -> int:
	## Support optional local packs in <game>/ModLoader/usermods without overwriting existing user files.
	var src_root: String = ProjectSettings.globalize_path("res://").path_join(BUNDLED_USER_MODS_DIR)
	if !DirAccess.dir_exists_absolute(src_root):
		return 0
	var dir: DirAccess = DirAccess.open(src_root)
	if dir == null:
		return 0
	var dst_root: String = ProjectSettings.globalize_path(USER_DIR)
	var seeded: int = 0
	for fname in dir.get_files():
		var dst_file: String = dst_root.path_join(fname)
		if !FileAccess.file_exists(dst_file):
			if DirAccess.copy_absolute(src_root.path_join(fname), dst_file) == OK:
				seeded += 1
				log_activity("CORE", "seeded bundled user mod file: %s" % fname, false)
	for dname in dir.get_directories():
		var dst_dir: String = dst_root.path_join(dname)
		if !DirAccess.dir_exists_absolute(dst_dir):
			if _copy_dir_recursive_absolute(src_root.path_join(dname), dst_dir):
				seeded += 1
				log_activity("CORE", "seeded bundled user mod pack: %s" % dname, false)
	if seeded > 0:
		print("[ModLoader] seeded %d bundled user mod(s) into %s" % [seeded, dst_root])
	return seeded

func _copy_dir_recursive_absolute(src_dir: String, dst_dir: String) -> bool:
	var err: int = DirAccess.make_dir_recursive_absolute(dst_dir)
	if err != OK and !DirAccess.dir_exists_absolute(dst_dir):
		return false
	var dir: DirAccess = DirAccess.open(src_dir)
	if dir == null:
		return false
	for fname in dir.get_files():
		if DirAccess.copy_absolute(src_dir.path_join(fname), dst_dir.path_join(fname)) != OK:
			return false
	for dname in dir.get_directories():
		if !_copy_dir_recursive_absolute(src_dir.path_join(dname), dst_dir.path_join(dname)):
			return false
	return true

func _remove_dir_recursive_absolute(dir_path: String) -> void:
	var dir: DirAccess = DirAccess.open(dir_path)
	if dir == null:
		return
	for fname in dir.get_files():
		DirAccess.remove_absolute(dir_path.path_join(fname))
	for dname in dir.get_directories():
		_remove_dir_recursive_absolute(dir_path.path_join(dname))
	DirAccess.remove_absolute(dir_path)

func _discover_mods() -> void:
	_rejected.clear()
	mods.clear()
	mod_reasons.clear()
	mod_warnings.clear()
	_mod_validation.clear()
	var collected: Array = []
	for dir_path: String in [BUILTIN_DIR, USER_DIR]:
		if dir_path == USER_DIR and _recovery.is_safe_mode(): continue
		var dir: DirAccess = DirAccess.open(dir_path)
		if dir == null: continue
		var is_user: bool = dir_path == USER_DIR
		var file_names: Array = []
		for file_name in dir.get_files():
			if !file_name.ends_with(".gd"): continue
			if dir_path == BUILTIN_DIR and RESERVED_FILES.has(file_name): continue
			file_names.append(file_name)
		file_names.sort()
		for file_name in file_names:
			if FileAccess.file_exists(dir_path.path_join(file_name.get_basename()).path_join("mod.gd")):
				_rejected[("user_" if is_user else "") + file_name.get_basename()] = "duplicate mod identifier"
				push_warning("[ModLoader] Duplicate mod " + file_name)
				continue
			var m = _load_mod(dir_path.path_join(file_name), file_name.get_basename(), is_user, dir_path)
			if m != null:
				collected.append(m)
		# folder mods: user://mods/<name>/mod.gd (assets live beside it)
		var folder_names: Array = []
		for sub in dir.get_directories():
			if FileAccess.file_exists(dir_path.path_join(sub).path_join("mod.gd")):
				folder_names.append(sub)
		folder_names.sort()
		for sub in folder_names:
			var folder_path: String = dir_path.path_join(sub)
			var fm = _load_mod(folder_path.path_join("mod.gd"), str(sub), is_user, folder_path)
			if fm != null:
				collected.append(fm)
	# validate, then topologically sort by dependencies (order = tie-break / process priority)
	mods = _sort_mods(collected)
	for i in mods.size():
		var m = mods[i]
		_apply_process_order(m)
		mod_reasons[m.mod_id] = str(_mod_validation.get(m.mod_id, ""))

func _script_from_source(source: String) -> GDScript:
	## Compiles script text into a standalone GDScript object (no resource path). Loading
	## the same path again after the file changed reloads the registered GDScript in
	## place, so a fallback must come from the captured source text, not from the old
	## script object.
	if source.strip_edges().is_empty():
		return null
	var gs: GDScript = GDScript.new()
	gs.source_code = source
	if gs.reload() != OK or !gs.can_instantiate():
		return null
	return gs

func _load_mod(path: String, base_id: String, is_user: bool, mod_dir: String, script_override: GDScript = null):
	## script_override instantiates a known-good script (hot-reload fallback) instead of
	## reading `path` again.
	var owner_id := ("user_" if is_user else "") + base_id
	if _rejected.has(owner_id) or !Dependencies.valid_id(owner_id) or (is_user and _recovery.is_safe_mode()): return null
	if path == mod_dir.path_join("mod.gd"):
		var check := Packages.folder(mod_dir)
		if !check.ok:
			_rejected[owner_id] = check.error
			push_warning("[ModLoader] %s / %s" % [owner_id, check.error])
			return null
	_recovery.update_stage("load", owner_id)
	var load_start := Time.get_ticks_usec()
	var script = script_override if script_override != null else ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	if script == null or !(script is GDScript) or !script.can_instantiate():
		log_activity("WARN", "could not load mod script: %s" % path, false)
		push_warning("[ModLoader] could not load mod script: %s" % path)
		return null
	var mod = script.new()
	if !(mod is Node) or !mod.has_method("add_toggle") or !mod.has_method("_on_enable") or !mod.has_method("_on_disable"):
		push_warning("[ModLoader] %s does not extend res://mods/mod_base.gd â€” skipped." % path)
		log_activity("WARN", "mod does not extend mod_base.gd: %s - skipped" % path, false)
		if mod is Node: mod.free()
		return null
	mod.mod_id = ("user_" if is_user else "") + base_id
	if mod.mod_name == "Unnamed mod":
		mod.mod_name = base_id.capitalize()
	if is_user and _user_order.has(mod.mod_id):
		mod.order = _user_order[mod.mod_id]
	mod.loader = self
	mod.mod_dir = mod_dir
	mod.source_path = path
	mod.name = "mod_" + mod.mod_id
	mod.process_mode = Node.PROCESS_MODE_DISABLED
	add_child(mod)
	mod_controls[mod.mod_id] = []
	mod_warnings[mod.mod_id] = []
	if !mod_logs.has(mod.mod_id):
		mod_logs[mod.mod_id] = []
	if !mod_states.has(mod.mod_id):
		mod_states[mod.mod_id] = {}
	# per-mod config migration (stored version < mod.config_version)
	var stored_ver: int = int(mod_versions.get(mod.mod_id, 0))
	var wanted_ver: int = int(mod.config_version)
	if stored_ver < wanted_ver:
		if mod.has_method("_on_config_migrate"):
			mod._on_config_migrate(stored_ver, wanted_ver)
		mod_versions[mod.mod_id] = wanted_ver
		_save_config()
	_sample(owner_id, "load", load_start)
	return mod

func _sort_mods(list: Array) -> Array:
	var records := []
	var index := {}
	for m in list:
		index[m.mod_id] = m
		records.append({"id": m.mod_id, "version": m.mod_version, "order": m.order, "requires_api": m.requires_api,
			"dependencies": m.dependencies, "dependency_versions": m.dependency_versions,
			"optional_dependencies": m.optional_dependencies, "conflicts": m.conflicts, "required_capabilities": m.required_capabilities})
	_plan = Dependencies.resolve(records, API_VERSION, [], FEATURES)
	_mod_validation = _plan.blocked.duplicate()
	var ordered := []
	for id in _plan.order:
		for warning in _plan.warnings[id]: _add_warning(id, warning)
		if index[id].requires_api < 2: _add_warning(id, "Deprecated API level below 2")
		ordered.append(index[id])
	if !_plan.errors.is_empty():
		push_warning(str(_plan.errors))
		for m in list:
			if !ordered.has(m):
				_mod_validation[m.mod_id] = str(_plan.errors[0])
				ordered.append(m)
	return ordered

func get_dependency_plan() -> Dictionary:
	var result := _plan.duplicate(true)
	result["rejected"] = _rejected.duplicate()
	return result

func has_capability(feature: String) -> bool:
	return FEATURES.has(feature)

func get_recovery_status() -> Dictionary:
	return _recovery.get_status()

func validate_package(path: String) -> Dictionary:
	return Packages.archive(path) if path.to_lower().ends_with(".zip") else Packages.folder(path)

func _required(mod) -> Dictionary:
	return _plan.get("dependencies", {}).get(mod.mod_id, {})

func _add_warning(mod_id: String, text: String) -> void:
	if !mod_warnings.has(mod_id):
		mod_warnings[mod_id] = []
	if !mod_warnings[mod_id].has(text):
		mod_warnings[mod_id].append(text)

func get_mod_reason(mod_id: String) -> String:
	## Why this mod is currently not running ("" when fine).
	return str(mod_reasons.get(mod_id, ""))

func get_mod_warnings(mod_id: String) -> Array:
	## Validation / developer notes for this mod.
	return mod_warnings.get(mod_id, []).duplicate()

# ---------------------------------------------------------------- per-mod log ring buffer

func _record_mod_log(mod_id: String, text: String) -> void:
	if !mod_logs.has(mod_id):
		mod_logs[mod_id] = []
	var lines: Array = mod_logs[mod_id]
	lines.append(str(text))
	while lines.size() > LOG_LIMIT:
		lines.remove_at(0)
	_update_log_widgets(mod_id)

func get_mod_logs(mod_id: String) -> Array:
	## Last LOG_LIMIT (80) lines written via ModBase.log_msg() / log_warn().
	return mod_logs.get(mod_id, []).duplicate()

func clear_mod_logs(mod_id: String) -> void:
	mod_logs[mod_id] = []
	_update_log_widgets(mod_id)

func get_log_display(mod_id: String, max_lines: int = 8) -> String:
	var lines: Array = mod_logs.get(mod_id, [])
	if lines.is_empty():
		return "(no log output yet â€” use log_msg())"
	var start: int = maxi(0, lines.size() - max_lines)
	var out: PackedStringArray = PackedStringArray()
	for i in range(start, lines.size()):
		out.append(str(lines[i]))
	if start > 0:
		return "â€¦ %d earlier line(s)\n%s" % [start, "\n".join(out)]
	return "\n".join(out)

func _update_log_widgets(mod_id: String) -> void:
	var text: String = get_log_display(mod_id)
	if menu != null:
		menu.update_mod_log(mod_id, text)
	if tab_page != null and is_instance_valid(tab_page):
		tab_page.update_mod_log(mod_id, text)

func get_mod(mod_id: String):
	for mod in mods:
		if mod.mod_id == mod_id: return mod
	return null

func is_mod_enabled(mod_id: String) -> bool:
	return _active.has(mod_id)

# ---------------------------------------------------------------- controls API

func register_control(mod_id: String, def: Dictionary) -> void:
	if !mod_controls.has(mod_id):
		mod_controls[mod_id] = []
	var type: String = def.get("type", "")
	if type in CONTROL_VALUE_TYPES:
		var key: String = str(def.get("key", ""))
		if key.is_empty():
			key = _slug(str(def.get("label", type)))
		def["key"] = key
		for existing: Dictionary in mod_controls.get(mod_id, []):
			if existing.get("type", "") in CONTROL_VALUE_TYPES and existing.get("key", "") == key:
				push_warning("[ModLoader] %s: duplicate control key '%s' â€” second control ignored." % [mod_id, key])
				_add_warning(mod_id, "duplicate control key: %s" % key)
				return
		if type == "choice":
			var opts = def.get("options", [])
			if !(opts is Array) or opts.is_empty():
				push_warning("[ModLoader] %s: choice '%s' has no options." % [mod_id, key])
				_add_warning(mod_id, "choice '%s' has no options" % key)
		if !mod_states.has(mod_id):
			mod_states[mod_id] = {}
		if !mod_states[mod_id].has(key):
			mod_states[mod_id][key] = def.get("default")
	mod_controls[mod_id].append(def)
	if menu != null and menu.is_open:
		menu.on_mods_changed()
	if tab_page != null and is_instance_valid(tab_page):
		tab_page.on_mods_changed()

func get_value(mod_id: String, key: String, fallback = null):
	if mod_states.has(mod_id) and mod_states[mod_id].has(key):
		return mod_states[mod_id][key]
	return fallback

func get_mod_setting(mod_id: String, key: String, fallback = null):
	## Persistent per-mod data (separate from control values).
	if mod_settings.has(mod_id) and mod_settings[mod_id].has(key):
		return mod_settings[mod_id][key]
	return fallback

func set_mod_setting(mod_id: String, key: String, value) -> void:
	if !mod_settings.has(mod_id):
		mod_settings[mod_id] = {}
	mod_settings[mod_id][key] = value
	_save_config()

func set_control_disabled(mod_id: String, key: String, disabled: bool) -> void:
	## Grey out / re-enable one of a mod's controls in both menus at runtime.
	for def: Dictionary in mod_controls.get(mod_id, []):
		if def.get("type", "") in CONTROL_VALUE_TYPES and def.get("key", "") == key:
			def["disabled"] = disabled
			break
	if menu != null:
		menu.set_control_disabled(mod_id, key, disabled)
	if tab_page != null and is_instance_valid(tab_page):
		tab_page.set_control_disabled(mod_id, key, disabled)

# ---------------------------------------------------------------- events

func emit_event(event_name: String, args: Array = []) -> Dictionary:
	## Delivers an event to every enabled mod that subscribed (or overrides _on_event).
	## API 8: the "event:<event_name>" hook runs first; a handler may edit ctx.args or set
	## ctx.cancelled = true to suppress delivery to regular subscribers. Returns the hook ctx.
	var ctx: Dictionary = {"name": "event:" + event_name, "args": args.duplicate(), "cancelled": false, "result": null, "mod_id": ""}
	if !_hooks.is_empty() and _hooks.has("event:" + event_name):
		ctx = _run_hook_ctx("event:" + event_name, ctx)
	_event_counts[event_name] = int(_event_counts.get(event_name, 0)) + 1
	if bool(ctx.get("cancelled", false)):
		log_activity("EVENT", "%s(%s) [cancelled by hook]" % [event_name, _format_event_args(args)], false)
		return ctx
	var ev_args: Array = ctx.get("args", args)
	log_activity("EVENT", "%s(%s)" % [event_name, _format_event_args(ev_args)], false)
	for mod in mods:
		if !_active.has(mod.mod_id):
			continue
		if mod.has_method("_dispatch_event"):
			var sample_start := Time.get_ticks_usec()
			mod._dispatch_event(event_name, ev_args)
			_sample(mod.mod_id, "event", sample_start)
	return ctx

func _format_event_args(args: Array) -> String:
	var bits: PackedStringArray = PackedStringArray()
	for a in args:
		if a == null:
			bits.append("null")
		elif a is Object:
			if is_instance_valid(a):
				if a is Node:
					bits.append(str(a.name))
				else:
					bits.append("<%s>" % str(a.get_class()))
			else:
				bits.append("<freed>")
		elif a is String:
			bits.append("\"%s\"" % a)
		else:
			bits.append(str(a))
	return ", ".join(bits)

# ---------------------------------------------------------------- hooks: frame order + input filters

func _apply_process_order(mod) -> void:
	## Deterministic frame ordering: normal mods by (order, hook_priority);
	## late_process mods run after all game nodes (priority >= LATE_PRIORITY_BASE).
	var prio: int = int(mod.order) * 10 + int(mod.hook_priority)
	if bool(mod.late_process):
		prio = LATE_PRIORITY_BASE + int(mod.hook_priority)
	mod.process_priority = prio
	mod.process_physics_priority = prio

func _install_input_relay() -> void:
	while Globals.main == null or !is_instance_valid(Globals.main):
		await get_tree().process_frame
	await get_tree().process_frame
	if _input_relay != null and is_instance_valid(_input_relay):
		return
	_input_relay = InputRelay.new()
	_input_relay.name = "ModInputRelay"
	_input_relay.loader_ref = self
	# appended after the main scene Ã¢â€ â€™ first in reverse-order _input dispatch
	get_tree().root.add_child(_input_relay)
	log_activity("CORE", "input relay installed", false)

# ---------------------------------------------------------------- panic key

func get_panic_keycode() -> int:
	return int(loader_settings.get("panic_key", KEY_F12))

func get_panic_key_name() -> String:
	return OS.get_keycode_string(get_panic_keycode())

func _handle_panic_key(event: InputEvent) -> bool:
	if capturing_key:
		return false
	if !(event is InputEventKey) or !event.pressed or event.echo:
		return false
	var pk: int = get_panic_keycode()
	if event.keycode != pk and event.physical_keycode != pk:
		return false
	trigger_panic()
	return true

func trigger_panic() -> int:
	## Emergency stop: disables every active mod (calls _on_disable, removes their UI,
	## saves states as off) and shows a toast. Re-enable mods from the MODS tab when ready.
	var disabled: Array = []
	for mod in mods.duplicate():
		if _active.has(mod.mod_id):
			disabled.append(mod.mod_id)
			set_mod_enabled(mod.mod_id, false)
	clear_mouse_overrides()
	if Overlay != null and Overlay.has_method("add_tip_to_queue"):
		Overlay.add_tip_to_queue("PANIC: all mods disabled (%d). Re-enable them from the MODS menu." % disabled.size())
	log_activity("CORE", "PANIC: disabled %d mod(s): %s" % [disabled.size(), str(disabled)], false)
	print("[ModLoader] PANIC â€” disabled %d mod(s): %s" % [disabled.size(), str(disabled)])
	return disabled.size()

# ---------------------------------------------------------------- config sanitising

func find_control_def(mod_id: String, key: String) -> Dictionary:
	for def: Dictionary in mod_controls.get(mod_id, []):
		if def.get("type", "") in CONTROL_VALUE_TYPES and def.get("key", "") == key:
			return def
	return {}

func sanitize_control_value(def: Dictionary, value):
	## Coerces a stored/raw value to the control's type and bounds.
	var type: String = def.get("type", "")
	var default = def.get("default")
	match type:
		"toggle":
			if value is bool:
				return value
			if value is int or value is float:
				return value != 0
			return bool(default) if default is bool else false
		"slider":
			var f: float = float(default) if (default is int or default is float) else 0.0
			if value is int or value is float:
				f = float(value)
			elif value is bool:
				f = 1.0 if value else 0.0
			elif value is String and value.is_valid_float():
				f = float(value)
			return clampf(f, float(def.get("min", 0.0)), float(def.get("max", 1.0)))
		"choice":
			var opts = def.get("options", [])
			var count: int = opts.size() if opts is Array else 0
			var idx: int = int(default) if (default is int or default is float) else 0
			if value is int or value is float:
				idx = int(value)
			elif value is String and value.is_valid_int():
				idx = int(value)
			if count <= 0:
				return 0
			return clampi(idx, 0, count - 1)
		"text":
			return str(value) if value != null else str(default)
		"keybind":
			if value is int or value is float:
				return int(value)
			if value is String and value.is_valid_int():
				return int(value)
			return int(default) if (default is int or default is float) else KEY_NONE
		"color":
			if value is Color:
				return value
			var fallback: Color = default if default is Color else Color.WHITE
			if value is String:
				return Color.from_string(value, fallback)
			return fallback
	return value

func _prune_states(mod_id: String) -> void:
	## Drops stored value keys that no longer match any registered control.
	if !mod_states.has(mod_id):
		return
	var valid: Dictionary = {}
	for def: Dictionary in mod_controls.get(mod_id, []):
		if def.get("type", "") in CONTROL_VALUE_TYPES:
			valid[str(def.get("key", ""))] = true
	for key in mod_states[mod_id].keys():
		if !valid.has(str(key)):
			mod_states[mod_id].erase(key)

func get_config_version(mod_id: String) -> int:
	return int(mod_versions.get(mod_id, 0))

func _migrate_config(old_version: int) -> void:
	## Top-level modloader.cfg migration hook (v0 Ã¢â€ â€™ v1: layout unchanged).
	if old_version < 1:
		pass

# ---------------------------------------------------------------- inter-mod bus

func publish(topic: String, payload = null, sender: String = "") -> int:
	## Delivers payload to every enabled mod subscribed to topic, in sorted mod
	## order. Returns how many subscribers were reached. Purely in-process.
	var reached: int = 0
	for mod in mods:
		if !_active.has(mod.mod_id):
			continue
		if mod.has_method("_dispatch_topic"):
			reached += mod._dispatch_topic(str(topic), payload, sender)
	var detail: String = ""
	if payload != null:
		detail = " payload=%s" % _compact_value(payload)
	var topic_key: String = str(topic)
	var now_ms: int = Time.get_ticks_msec()
	var rec: Array = _publish_log.get(topic_key, [-PUBLISH_LOG_INTERVAL_MS - 1, 0])
	if now_ms - int(rec[0]) >= PUBLISH_LOG_INTERVAL_MS:
		var extra: String = (" (+%d suppressed)" % int(rec[1])) if int(rec[1]) > 0 else ""
		log_activity("BUS", "%s -> %d subscriber(s)%s%s" % [topic_key, reached, detail, extra], false)
		if _publish_log.size() > 256 and !_publish_log.has(topic_key):
			_publish_log.clear()
		_publish_log[topic_key] = [now_ms, 0]
	else:
		rec[1] = int(rec[1]) + 1
		_publish_log[topic_key] = rec
	return reached

func get_subscriber_count(topic: String) -> int:
	var count: int = 0
	for mod in mods:
		if _active.has(mod.mod_id) and mod.has_method("count_topic_subscribers"):
			count += mod.count_topic_subscribers(str(topic))
	return count

func get_topics() -> Array:
	## Topics with at least one subscribed enabled mod.
	var topics: Array = []
	for mod in mods:
		if !_active.has(mod.mod_id):
			continue
		if mod.has_method("get_subscribed_topics"):
			for t in mod.get_subscribed_topics():
				var ts: String = str(t)
				if !topics.has(ts):
					topics.append(ts)
	topics.sort()
	return topics

func _dispatch_input_filters(event: InputEvent) -> bool:
	## Runs enabled mods' input filters (sorted mod order). Any filter returning
	## true consumes the event for the game. Returns true if consumed.
	var consumed: bool = false
	for mod in mods:
		if !_active.has(mod.mod_id):
			continue
		if mod.has_method("_dispatch_input_filter"):
			if mod._dispatch_input_filter(event):
				consumed = true
	return consumed

# ---------------------------------------------------------------- mod UI integration: main-menu tabs + pause entries

func add_main_menu_tab(title: String, builder: Callable, owner_id: String = "") -> void:
	## Injects a tab + main-menu button (same style as MODS). `builder` receives a
	## VBoxContainer every time the tab opens and fills it (or returns a Control).
	## Owned tabs are removed automatically when the owning mod is disabled.
	title = str(title).strip_edges()
	if title.is_empty():
		title = "MOD"
	if _mod_tabs.has(title):
		return
	var entry: Dictionary = {"owner": owner_id, "title": title, "builder": builder}
	if _main_menu_tab_container() == null:
		_pending_mod_tabs.append(entry)
	else:
		_create_mod_tab(entry)

func remove_main_menu_tab(title: String) -> void:
	## Removes a mod tab + its button (and forgets a pending registration).
	for i in range(_pending_mod_tabs.size() - 1, -1, -1):
		if str(_pending_mod_tabs[i].get("title", "")) == title:
			_pending_mod_tabs.remove_at(i)
	if !_mod_tabs.has(title):
		return
	var entry: Dictionary = _mod_tabs[title]
	_mod_tabs.erase(title)
	var page = entry.get("page")
	var button = entry.get("button")
	if button != null and is_instance_valid(button):
		if button.get_parent() != null:
			button.get_parent().remove_child(button)
		button.queue_free()
	if page != null and is_instance_valid(page):
		var tc: TabContainer = _main_menu_tab_container()
		var was_current: bool = tc != null and tc.current_tab == page.get_index()
		if was_current and Globals.main != null and is_instance_valid(Globals.main):
			# let the game's tab transition tween finish before the page disappears
			Globals.main.main_menu.switch_tab(0)
			_free_page_later.call_deferred(page)
		else:
			if page.get_parent() != null:
				page.get_parent().remove_child(page)
			page.queue_free()

func _free_page_later(page) -> void:
	await get_tree().create_timer(0.45).timeout
	if page != null and is_instance_valid(page):
		if page.get_parent() != null:
			page.get_parent().remove_child(page)
		page.queue_free()

func _main_menu_tab_container() -> TabContainer:
	if Globals.main == null or !is_instance_valid(Globals.main):
		return null
	var mm = Globals.main.main_menu
	if mm == null or !is_instance_valid(mm):
		return null
	return mm.get_node_or_null("MenuTabContainer") as TabContainer

func _create_mod_tab(entry: Dictionary) -> void:
	var tc: TabContainer = _main_menu_tab_container()
	if tc == null:
		_pending_mod_tabs.append(entry)
		return
	var title: String = str(entry.get("title", "MOD"))
	var base_title: String = title
	var n: int = 2
	while tc.has_node(title):
		title = "%s %d" % [base_title, n]
		n += 1
	var page = preload("res://mods/mod_custom_tab.gd").new()
	page.name = title
	page.set_meta("mod_owner", str(entry.get("owner", "")))
	page.setup(title, entry.get("builder", Callable()))
	tc.add_child(page)
	var button: Button = null
	var main_vbox: VBoxContainer = tc.get_node_or_null("Main/VBoxContainer")
	if main_vbox != null:
		var btn_scene: PackedScene = load("res://interface/custom_button.tscn")
		button = btn_scene.instantiate()
		button.name = "modtab_" + _slug(base_title) + "_" + str(_mod_tabs.size())
		button.text = str(entry.get("title", title)).to_upper()
		button.custom_minimum_size = Vector2(16, 32)
		button.z_as_relative = false
		button.set_meta("mod_owner", str(entry.get("owner", "")))
		main_vbox.add_child(button)
		var quit_button: Node = main_vbox.get_node_or_null("quit_button")
		if quit_button != null:
			main_vbox.move_child(button, quit_button.get_index())
		button.pressed.connect(func():
			if is_instance_valid(page) and _main_menu_tab_container() != null:
				Globals.main.main_menu.switch_tab(page.get_index()))
	_mod_tabs[str(entry.get("title", title))] = {"owner": str(entry.get("owner", "")), "page": page, "button": button}

func _flush_pending_mod_tabs() -> void:
	var pending: Array = _pending_mod_tabs.duplicate()
	_pending_mod_tabs.clear()
	for entry in pending:
		if _main_menu_tab_container() == null:
			_pending_mod_tabs.append(entry)
		elif !_mod_tabs.has(str(entry.get("title", ""))):
			_create_mod_tab(entry)

func add_pause_menu_entry(label: String, callback: Callable, owner_id: String = "") -> void:
	## Adds a button to the in-game pause menu (same style as RESUME/QUIT).
	## Owned entries are removed automatically when the owning mod is disabled.
	label = str(label).strip_edges()
	if label.is_empty():
		return
	for existing in _pause_entries:
		if str(existing.label) == label and str(existing.owner) == owner_id:
			return
	_pause_entries.append({"owner": owner_id, "label": label, "callback": callback})
	_sync_pause_menu()

func remove_pause_menu_entry(label: String) -> void:
	for i in range(_pause_entries.size() - 1, -1, -1):
		if str(_pause_entries[i].label) == label:
			_pause_entries.remove_at(i)
	_sync_pause_menu()

func _get_pause_vbox() -> VBoxContainer:
	if Globals.main == null or !is_instance_valid(Globals.main):
		return null
	if Globals.main.world == null:
		return null
	var player: Player = Globals.get_player_by_id(Network.steam_id)
	if player == null or !is_instance_valid(player):
		return null
	var pm = player.get_node_or_null("CanvasLayer/pause_menu")
	if pm == null or !is_instance_valid(pm):
		return null
	return pm.get_node_or_null("Panel/VBoxContainer") as VBoxContainer

func _sync_pause_menu() -> void:
	for b in _pause_buttons:
		if b != null and is_instance_valid(b):
			b.queue_free()
	_pause_buttons.clear()
	var pvbox: VBoxContainer = _get_pause_vbox()
	_pause_menu_bound = pvbox
	if pvbox == null:
		return
	var tip: Node = pvbox.get_node_or_null("tip_label")
	var btn_scene: PackedScene = load("res://interface/custom_button.tscn")
	if MOD_ITEMS.count() > 0:
		var spawn_btn: Button = btn_scene.instantiate()
		spawn_btn.name = "mod_item_spawn"
		spawn_btn.text = "SPAWN ITEM"
		spawn_btn.custom_minimum_size = Vector2(16, 32)
		spawn_btn.pressed.connect(_on_pause_spawn_item)
		pvbox.add_child(spawn_btn)
		if tip != null and is_instance_valid(tip):
			pvbox.move_child(spawn_btn, tip.get_index())
		_pause_buttons.append(spawn_btn)
	for entry in _pause_entries:
		var owner_id: String = str(entry.get("owner", ""))
		var callback: Callable = entry.get("callback", Callable())
		var button: Button = btn_scene.instantiate()
		button.name = "mod_pause_" + _slug(str(entry.label)) + "_" + str(_pause_buttons.size())
		button.text = str(entry.label).to_upper()
		button.custom_minimum_size = Vector2(16, 32)
		button.set_meta("mod_owner", owner_id)
		button.pressed.connect(func():
			if (owner_id.is_empty() or _active.has(owner_id)) and callback.is_valid():
				callback.call())
		pvbox.add_child(button)
		if tip != null and is_instance_valid(tip):
			pvbox.move_child(button, tip.get_index())
		_pause_buttons.append(button)

func _on_pause_spawn_item() -> void:
	## Pause-menu SPAWN ITEM: hides the pause menu and opens the Items overlay.
	open_item_menu()

# ---------------------------------------------------------------- autoload runtime patches

var active_patches: Dictionary = {}   # autoload_name -> script_path

func _install_autoload_patches() -> void:
	## Discovers res://mods/patches/*.gd whose header has a `## @autoload <Name>` line and
	## applies them via register_autoload_patch(). The game's own source files stay untouched.
	var dir_path: String = "res://mods/patches"
	var dir: DirAccess = DirAccess.open(dir_path)
	if dir == null:
		return
	var names: Array = []
	for f in dir.get_files():
		if str(f).ends_with(".gd"):
			names.append(str(f))
	names.sort()
	for fname in names:
		var path: String = dir_path.path_join(fname)
		var target_name: String = ""
		var fa: FileAccess = FileAccess.open(path, FileAccess.READ)
		if fa != null:
			for i in 8:
				if fa.eof_reached():
					break
				var line: String = fa.get_line()
				if line.begins_with("## @autoload "):
					target_name = line.trim_prefix("## @autoload ").strip_edges()
					break
			fa.close()
		if target_name.is_empty():
			continue
		register_autoload_patch(target_name, path)

func register_autoload_patch(autoload_name: String, script_path: String) -> bool:
	## Runtime script swap on /root/<autoload_name>. The patch script must extend the
	## autoload's current script (`extends "res://multiplayer/network.gd"` style); the
	## instance's script variables are snapshotted and restored across set_script, so the
	## live autoload keeps its state and existing signal connections. Idempotent for the
	## same script path; conflicting patches on one autoload are refused.
	if autoload_name.is_empty():
		return false
	if active_patches.has(autoload_name):
		return str(active_patches[autoload_name]) == script_path
	var target: Node = get_node_or_null("/root/" + autoload_name)
	if target == null:
		push_warning("[ModLoader] autoload patch: /root/%s not found." % autoload_name)
		return false
	if target.has_meta("modloader_patched"):
		push_warning("[ModLoader] autoload patch conflict on '%s' â€” already patched with a different script." % autoload_name)
		return false
	var patch_script: GDScript = load(script_path) as GDScript
	if patch_script == null or !patch_script.can_instantiate():
		push_warning("[ModLoader] autoload patch script could not be loaded: %s" % script_path)
		return false
	var current_script: Script = target.get_script()
	var base: Script = patch_script.get_base_script()
	if current_script != null and base != null and base.resource_path != current_script.resource_path:
		push_warning("[ModLoader] autoload patch %s does not extend the current /root/%s script â€” refused." % [script_path, autoload_name])
		return false
	var state: Dictionary = {}
	for prop in target.get_property_list():
		if int(prop.get("usage", 0)) & PROPERTY_USAGE_SCRIPT_VARIABLE:
			var pname: String = str(prop.get("name", ""))
			if !pname.is_empty():
				state[pname] = target.get(pname)
	target.set_script(patch_script)
	for pname in state.keys():
		target.set(pname, state[pname])
	target.set_meta("modloader_patched", true)
	active_patches[autoload_name] = script_path
	print("[ModLoader] autoload patch applied: /root/%s <- %s (game source untouched)" % [autoload_name, script_path])
	log_activity("PATCH", "applied /root/%s <- %s" % [autoload_name, script_path], false)
	return true

func get_active_patches() -> Dictionary:
	return active_patches.duplicate()

# world nodes (children of Globals.main.world) are not autoloads, so they are patched
# once Main exists, with the same state-preserving script swap as autoload patches
const WORLD_PATCHES: Dictionary = {
	"object_spawner": "res://mods/patches/patch_object_spawner.gd",
	"effect_spawner": "res://mods/patches/patch_effect_spawner.gd",
	"level_spawner": "res://mods/patches/patch_level_spawner.gd",
}
var active_world_patches: Dictionary = {}   # spawner name -> script_path

func _install_world_patches() -> void:
	while Globals.main == null or !is_instance_valid(Globals.main):
		await get_tree().process_frame
	while Globals.main.world == null or !is_instance_valid(Globals.main.world):
		await get_tree().process_frame
	var world: Node = Globals.main.world
	for spawner_name in WORLD_PATCHES.keys():
		var spawner: Node = world.get_node_or_null(String(spawner_name))
		if spawner == null:
			continue
		_swap_node_script(spawner, String(WORLD_PATCHES[spawner_name]), "world:" + String(spawner_name))

func _swap_node_script(target: Node, script_path: String, key: String) -> bool:
	if active_world_patches.has(key):
		return str(active_world_patches[key]) == script_path
	if target.has_meta("modloader_patched"):
		push_warning("[ModLoader] world patch conflict on '%s' - already patched with a different script." % key)
		return false
	var patch_script: GDScript = load(script_path) as GDScript
	if patch_script == null or !patch_script.can_instantiate():
		push_warning("[ModLoader] world patch script could not be loaded: %s" % script_path)
		return false
	var current_script: Script = target.get_script()
	var base: Script = patch_script.get_base_script()
	if current_script != null and base != null and base.resource_path != current_script.resource_path:
		push_warning("[ModLoader] world patch %s does not extend the current %s script - refused." % [script_path, key])
		return false
	var state: Dictionary = {}
	for prop in target.get_property_list():
		if int(prop.get("usage", 0)) & PROPERTY_USAGE_SCRIPT_VARIABLE:
			var pname: String = str(prop.get("name", ""))
			if !pname.is_empty():
				state[pname] = target.get(pname)
	target.set_script(patch_script)
	for pname in state.keys():
		target.set(pname, state[pname])
	target.set_meta("modloader_patched", true)
	active_world_patches[key] = script_path
	print("[ModLoader] world patch applied: %s <- %s (game source untouched)" % [key, script_path])
	log_activity("PATCH", "applied %s <- %s" % [key, script_path], false)
	return true

func get_world_patches() -> Dictionary:
	return active_world_patches.duplicate()

func _unregister_modnet_owner(owner_id: String) -> void:
	## Called whenever a mod is disabled, reloaded or re-enabled: drops every ModNet
	## command / snapshot provider / consumer, loader timer, console command and status
	## provider owned by that mod, so _on_enable() can re-register a clean set.
	var mn = get_node_or_null("/root/ModNet")
	if mn != null and mn.has_method("unregister_owner"):
		mn.unregister_owner(owner_id)
	var instance = get_mod(owner_id)
	if instance != null:
		instance.clear_events()
		instance.clear_subscriptions()
		instance.clear_input_filters()
		instance.clear_hotkeys()
	clear_hooks(owner_id)
	_cleanup_engine_nodes(owner_id)
	_mod_timers.erase(owner_id)
	for cname in _console_commands.keys():
		if str(_console_commands[cname].get("owner", "")) == owner_id:
			_console_commands.erase(cname)
	unregister_status_providers(owner_id)
	var items_before: int = MOD_ITEMS.count()
	MOD_ITEMS.unregister_owner(owner_id)
	if MOD_ITEMS.count() != items_before:
		_sync_pause_menu()
	MOD_CHARACTERS.unregister_owner(owner_id)
	MOD_EMOTES.unregister_owner(owner_id)

# ---------------------------------------------------------------- custom items (API 6)

func register_mod_item(owner: String, item_id: String, opts: Dictionary) -> bool:
	## Builds and registers a custom item owned by mod `owner` (base Item scene + runtime
	## imported .glb/.gltf model). Dropped automatically when the mod is disabled/reloaded.
	var mod = get_mod(owner)
	if mod == null:
		return false
	var res: Dictionary = MOD_ITEMS.register(owner, str(item_id), opts if opts is Dictionary else {}, str(mod.mod_dir))
	if !bool(res.get("ok", false)):
		var reason: String = str(res.get("error", "refused"))
		log_activity("WARN", "item '%s' refused: %s" % [str(item_id), reason], false)
		if !mod_warnings.has(owner):
			mod_warnings[owner] = []
		var note: String = "item '%s': %s" % [str(item_id), reason]
		if !mod_warnings[owner].has(note):
			mod_warnings[owner].append(note)
		return false
	log_activity("MOD", "item registered: %s (%s)" % [str(res.get("key", "")), str(res.get("hash", ""))], false)
	print("[ModLoader] item registered: %s (%s)" % [str(res.get("key", "")), str(res.get("hash", ""))])
	_sync_pause_menu()
	return true

func unregister_mod_item(owner: String, item_id: String) -> void:
	if MOD_ITEMS.unregister(owner, str(item_id)):
		_sync_pause_menu()

func get_registered_items() -> Array:
	## Registry summaries: key, owner, item_id, name, description, hash, size.
	return MOD_ITEMS.get_all()

func spawn_mod_item(item_key: String, pos: Vector3 = Vector3.ZERO, rot_y: float = 0.0, object_id: String = "") -> String:
	## Spawns a registered item through ModNet (returns the object id, "" on refusal).
	var mn = get_node_or_null("/root/ModNet")
	if mn == null or !mn.has_method("spawn_item"):
		return ""
	var oid: String = str(mn.spawn_item(str(item_key), pos, rot_y, str(object_id)))
	if !oid.is_empty():
		_spawned_mod_items[oid] = str(item_key)
		emit_event("mod_item_spawned", [item_key, oid])
		if last_spawned_item_key != str(item_key):
			last_spawned_item_key = str(item_key)
			_save_config()
	return oid

func remove_mod_item(object_id: String) -> void:
	var mn = get_node_or_null("/root/ModNet")
	if mn != null and mn.has_method("remove_object"):
		mn.remove_object(str(object_id))
	if _spawned_mod_items.erase(str(object_id)):
		emit_event("mod_item_removed", [object_id])

func validate_mod_item(item_key: String) -> Dictionary:
	## Checks a registered item's live scene + backing files. Returns
	## {"ok": bool, "problems": Array[String], "key": String, "hash": String}.
	return MOD_ITEMS.validate_key(str(item_key))

# ---------------------------------------------------------------- custom characters (API 6)

func register_mod_character(owner: String, char_id: String, opts: Dictionary) -> bool:
	## Registers a whole-character GLB/glTF model owned by mod `owner` (rigid or retarget).
	## Dropped automatically when the mod is disabled or reloaded.
	var mod = get_mod(owner)
	if mod == null:
		return false
	var res: Dictionary = MOD_CHARACTERS.register(owner, str(char_id), opts if opts is Dictionary else {}, str(mod.mod_dir))
	if !bool(res.get("ok", false)):
		var reason: String = str(res.get("error", "refused"))
		log_activity("WARN", "character '%s' refused: %s" % [str(char_id), reason], false)
		if !mod_warnings.has(owner):
			mod_warnings[owner] = []
		var note: String = "character '%s': %s" % [str(char_id), reason]
		if !mod_warnings[owner].has(note):
			mod_warnings[owner].append(note)
		return false
	log_activity("MOD", "character registered: %s (%s, %s)" % [str(res.get("key", "")), str(res.get("hash", "")), str(res.get("mode", ""))], false)
	print("[ModLoader] character registered: %s (%s, %s)" % [str(res.get("key", "")), str(res.get("hash", "")), str(res.get("mode", ""))])
	return true

func unregister_mod_character(owner: String, char_id: String) -> void:
	MOD_CHARACTERS.unregister(owner, str(char_id))

func get_registered_characters() -> Array:
	## Registry summaries: key, owner, char_id, name, description, hash, size, mode, attach_bone, model.
	return MOD_CHARACTERS.get_all()

func validate_mod_character(char_key: String) -> Dictionary:
	## Checks a registered character's model file + bone requirements.
	return MOD_CHARACTERS.validate_key(str(char_key))

func apply_character(char_key: String, sync: bool = true) -> bool:
	## Applies a registered whole-character model to the local player (pending if not in a
	## match yet). Syncs the selection to synced peers that advertise the pack.
	if !MOD_CHARACTERS.apply_local(str(char_key), sync):
		return false
	emit_event("character_applied", [char_key])
	log_activity("MOD", "character applied: %s" % str(char_key), false)
	return true

func clear_character(sync: bool = true) -> void:
	## Restores the local player's vanilla visual layers and clears the synced selection.
	var old_key := get_active_character_key()
	MOD_CHARACTERS.clear_local(sync)
	if !old_key.is_empty():
		emit_event("character_cleared", [old_key])
	log_activity("MOD", "character cleared", false)

func get_active_character_key() -> String:
	return MOD_CHARACTERS.get_local_key()

func _on_mod_character_ui(char_key: String) -> void:
	## UI button callback: toggles the character (apply if not active, clear if active).
	if MOD_CHARACTERS.get_local_key() == str(char_key):
		clear_character(true)
	else:
		apply_character(str(char_key), true)

# ---------------------------------------------------------------- custom emotes (API 6)

func register_mod_emote(owner: String, emote_id: String, opts: Dictionary) -> bool:
	## Registers an emote clip (rigged, animated .glb/.gltf) owned by mod `owner`. The clip
	## is sampled once into per-bone rotation deltas and can play on any Human (vanilla
	## characters and whole-character packs). Dropped when the mod is disabled/reloaded.
	var mod = get_mod(owner)
	if mod == null:
		return false
	var res: Dictionary = MOD_EMOTES.register(owner, str(emote_id), opts if opts is Dictionary else {}, str(mod.mod_dir))
	if !bool(res.get("ok", false)):
		var reason: String = str(res.get("error", "refused"))
		log_activity("WARN", "emote '%s' refused: %s" % [str(emote_id), reason], false)
		if !mod_warnings.has(owner):
			mod_warnings[owner] = []
		var note: String = "emote '%s': %s" % [str(emote_id), reason]
		if !mod_warnings[owner].has(note):
			mod_warnings[owner].append(note)
		return false
	log_activity("MOD", "emote registered: %s (%s, %.1fs)" % [str(res.get("key", "")), str(res.get("hash", "")), float(res.get("length", 0.0))], false)
	print("[ModLoader] emote registered: %s (%s, %.1fs)" % [str(res.get("key", "")), str(res.get("hash", "")), float(res.get("length", 0.0))])
	return true

func unregister_mod_emote(owner: String, emote_id: String) -> void:
	MOD_EMOTES.unregister(owner, str(emote_id))

func get_registered_emotes() -> Array:
	## Registry summaries: key, owner, emote_id, name, description, hash, length, clip, loop, speed, model.
	return MOD_EMOTES.get_all()

func validate_mod_emote(emote_key: String) -> Dictionary:
	## Checks a registered emote's model file + sampled clip data.
	return MOD_EMOTES.validate_key(str(emote_key))

func play_emote(emote_key: String, sync: bool = true) -> bool:
	## Plays a registered emote on the local player (synced to peers running the pack).
	if !MOD_EMOTES.play_local(str(emote_key), sync):
		return false
	emit_event("emote_started", [emote_key])
	log_activity("MOD", "emote started: %s" % str(emote_key), false)
	return true

func stop_emote(sync: bool = true) -> void:
	## Stops the local emote and restores the vanilla skeleton + IK.
	var old_key := get_active_emote_key()
	MOD_EMOTES.stop_local(sync)
	if !old_key.is_empty():
		emit_event("emote_stopped", [old_key])

func get_active_emote_key() -> String:
	return MOD_EMOTES.get_local_key()

func export_mod_pack(mod_id: String, dest_path: String = "") -> Dictionary:
	## Zips a mod's folder (mod.gd, items.json, models, scripts, icons, fx scenes) into
	## user://mod_exports/<mod_id>.zip (or dest_path under user://). Single-file mods
	## export just their .gd. Returns {"ok": bool, "path": String, "files": int, "error": String}.
	var m = get_mod(str(mod_id))
	if m == null:
		return {"ok": false, "path": "", "files": 0, "error": "unknown mod '%s'" % mod_id}
	var src_dir: String = str(m.mod_dir)
	var is_folder: bool = src_dir.path_join("mod.gd") == str(m.source_path)
	var out_rel: String = str(dest_path).strip_edges()
	if out_rel.is_empty():
		out_rel = "user://mod_exports/%s.zip" % str(mod_id)
	elif !out_rel.begins_with("user://") and !out_rel.begins_with("res://"):
		out_rel = "user://mod_exports/" + out_rel
	if !out_rel.to_lower().ends_with(".zip"):
		out_rel += ".zip"
	if !out_rel.begins_with("user://") or !Packages.safe(out_rel.trim_prefix("user://")) or (is_folder and out_rel.begins_with(src_dir + "/")):
		return {"ok": false, "path": "", "files": 0, "error": "destination must stay under user://"}
	DirAccess.make_dir_recursive_absolute(out_rel.get_base_dir())
	var zipper: ZIPPacker = ZIPPacker.new()
	var oerr: int = zipper.open(out_rel)
	if oerr != OK:
		return {"ok": false, "path": "", "files": 0, "error": "could not open zip (error %d)" % oerr}
	var count: int = 0
	if is_folder:
		count = _zip_add_dir(zipper, src_dir, "")
	else:
		var bytes: PackedByteArray = FileAccess.get_file_as_bytes(str(m.source_path))
		if !bytes.is_empty() or FileAccess.file_exists(str(m.source_path)):
			zipper.start_file(str(m.source_path).get_file())
			zipper.write_file(bytes)
			zipper.close_file()
			count = 1
	zipper.close()
	if count == 0:
		return {"ok": false, "path": out_rel, "files": 0, "error": "nothing to export"}
	return {"ok": true, "path": out_rel, "files": count, "error": ""}

func _zip_add_dir(zipper: ZIPPacker, dir_path: String, rel_prefix: String) -> int:
	var d: DirAccess = DirAccess.open(dir_path)
	if d == null:
		return 0
	var added: int = 0
	for fname in d.get_files():
		if d.is_link(fname): continue
		var full: String = dir_path.path_join(fname)
		var rel: String = (rel_prefix + "/" + fname) if !rel_prefix.is_empty() else fname
		var bytes: PackedByteArray = FileAccess.get_file_as_bytes(full)
		zipper.start_file(rel)
		zipper.write_file(bytes)
		zipper.close_file()
		added += 1
	for sub in d.get_directories():
		if d.is_link(sub): continue
		var sub_rel: String = (rel_prefix + "/" + sub) if !rel_prefix.is_empty() else sub
		added += _zip_add_dir(zipper, dir_path.path_join(sub), sub_rel)
	return added

func get_last_spawned_item_key() -> String:
	return last_spawned_item_key

func _prune_spawned_mod_items() -> void:
	## Drops ids whose node is gone (thrown / destroyed / level unloaded).
	var mn = get_node_or_null("/root/ModNet")
	for oid in _spawned_mod_items.keys():
		if mn == null or !mn.has_method("get_synced_object") or mn.get_synced_object(str(oid)) == null:
			_spawned_mod_items.erase(oid)

func get_spawned_mod_item_ids(item_key: String = "") -> Array:
	## Live spawned item ids for one item key ("" = all tracked mod items).
	_prune_spawned_mod_items()
	var out: Array = []
	for oid in _spawned_mod_items.keys():
		if item_key.is_empty() or str(_spawned_mod_items[oid]) == item_key:
			out.append(str(oid))
	return out

func remove_last_spawned_mod_item(item_key: String) -> bool:
	## Removes the newest live spawned instance of one item key. Returns true if removed.
	_prune_spawned_mod_items()
	var ids: Array = get_spawned_mod_item_ids(item_key)
	if ids.is_empty():
		return false
	remove_mod_item(str(ids[ids.size() - 1]))
	return true

func remove_all_spawned_mod_items() -> int:
	## Removes every live mod item spawned locally. Returns the removed count.
	_prune_spawned_mod_items()
	var ids: Array = get_spawned_mod_item_ids("")
	for oid in ids:
		remove_mod_item(str(oid))
	return ids.size()

func _clear_mod_ui(owner_id: String) -> void:
	## Removes every menu tab + pause entry owned by a mod.
	for i in range(_pending_mod_tabs.size() - 1, -1, -1):
		if str(_pending_mod_tabs[i].get("owner", "")) == owner_id:
			_pending_mod_tabs.remove_at(i)
	for title in _mod_tabs.keys():
		if str(_mod_tabs[title].get("owner", "")) == owner_id:
			remove_main_menu_tab(title)
	var changed: bool = false
	for i in range(_pause_entries.size() - 1, -1, -1):
		if str(_pause_entries[i].get("owner", "")) == owner_id:
			_pause_entries.remove_at(i)
			changed = true
	if changed:
		_sync_pause_menu()

func _clear_all_mod_ui() -> void:
	for title in _mod_tabs.keys():
		remove_main_menu_tab(title)
	_pending_mod_tabs.clear()
	_pause_entries.clear()
	_sync_pause_menu()

func get_mod_tab_titles() -> Array:
	return _mod_tabs.keys()

func _physics_process(delta: float) -> void:
	_tick_mods(delta, true)
	if !_hooks.is_empty() and _hooks.has("physics_frame"):
		_run_hook_ctx("physics_frame", {"name": "physics_frame", "args": [delta], "cancelled": false, "result": null, "mod_id": ""})

func _process(delta: float) -> void:
	# the input relay must stay the LAST child of the root to see every event first
	if _input_relay != null and is_instance_valid(_input_relay):
		var root_node: Node = get_tree().root
		if root_node.get_child_count() > 0 and root_node.get_child(root_node.get_child_count() - 1) != _input_relay:
			root_node.move_child(_input_relay, root_node.get_child_count() - 1)
	if !_pause_entries.is_empty():
		var pvbox: VBoxContainer = _get_pause_vbox()
		if pvbox != _pause_menu_bound:
			_sync_pause_menu()
	if is_console_open() or is_item_menu_open() or is_menu_open():
		_suppress_camera_motion()
	MOD_CHARACTERS.tick()
	MOD_EMOTES.tick(delta)
	_tick_timers()
	_tick_mods(delta, false)
	if !_hooks.is_empty() and _hooks.has("frame"):
		_run_hook_ctx("frame", {"name": "frame", "args": [delta], "cancelled": false, "result": null, "mod_id": ""})
	# ADMIN MENU of the current gamemode: inject the MOD ITEMS page once per level
	var admin_menu_now: Control = _admin_menu_node()
	if admin_menu_now != null and !admin_menu_now.has_meta("mod_items_installed"):
		ITEM_MENU_SCRIPT.install_admin_menu(self, admin_menu_now)
	if !_poll_events:
		return
	# --- lobby / host events ---
	var lobby_id: int = Network.lobby_id
	if lobby_id != _last_lobby_id_ev:
		var old_lobby: int = _last_lobby_id_ev
		_last_lobby_id_ev = lobby_id
		if old_lobby != 0:
			emit_event("lobby_left", [old_lobby])
		if lobby_id != 0:
			emit_event("lobby_joined", [lobby_id, Network.is_offline_lobby])
	var host_now: int = Network.get_host_member_id()
	if host_now != _last_host_id_ev:
		_last_host_id_ev = host_now
		emit_event("host_changed", [host_now])
	# --- online-safety guard: non online-safe mods are switched off in online lobbies ---
	var online_session: bool = _is_online_session()
	if online_session != _last_online_session:
		_last_online_session = online_session
		_enforce_online_safety(online_session)
	# --- local human / health / team events ---
	var main_ok: bool = Globals.main != null and is_instance_valid(Globals.main) and Globals.main.world != null
	var human = Globals.get_human_by_id(Network.steam_id) if main_ok else null
	var hid: int = human.get_instance_id() if human != null and is_instance_valid(human) else 0
	_attach_local_human_signals(human)
	if hid != _last_local_human_id:
		if _last_local_human_id != 0:
			emit_event("human_removed", [])
		_last_local_human_id = hid
		_last_local_team = -1
		_last_recent_hits = 0
		_last_local_alive = true
		if hid != 0:
			emit_event("human_spawned", [human])
	if human != null and is_instance_valid(human):
		if int(human.team) != _last_local_team:
			_last_local_team = int(human.team)
			emit_event("team_changed", [_last_local_team])
		var is_alive_now: bool = bool(human.alive)
		if _last_local_alive and !is_alive_now:
			emit_event("local_killed", [human])
		_last_local_alive = is_alive_now
		var hits_now: int = human.recent_hits.size()
		if hits_now > _last_recent_hits:
			emit_event("local_damaged", [human, hits_now - _last_recent_hits])
		_last_recent_hits = hits_now
	var level = Globals.get_level() if main_ok else null
	var lid: int = level.get_instance_id() if level != null and is_instance_valid(level) else 0
	if lid != _last_level_id:
		if _last_level_id != 0:
			emit_event("level_unloaded", [])
		_last_level_id = lid
		_last_phase = -1
		if lid != 0:
			emit_event("level_loaded", [level])
	# --- gamemode phase events ---
	var phase: int = -1
	_attach_gamemode_signals(Globals.gamemode if main_ok else null)
	var gm = Globals.gamemode if main_ok else null
	if gm != null and is_instance_valid(gm) and lid != 0:
		phase = int(gm.current_phase)
	if phase != _last_phase:
		var old_phase: int = _last_phase
		_last_phase = phase
		if phase >= 0:
			emit_event("phase_changed", [gm, phase, old_phase])
			if phase == GamemodeManager.PHASE.INGAME:
				emit_event("round_started", [gm])
	var offline: bool = Network.is_offline_lobby
	if offline != _last_offline:
		_last_offline = offline
		emit_event("online_state_changed", [offline])

func _is_online_session() -> bool:
	return Network.lobby_id != 0 and !Network.is_offline_lobby

func _enforce_online_safety(now_online: bool) -> void:
	## Auto-disables mods whose script sets online_safe = false while in an online lobby
	## (and brings them back when offline again). Controlled by loader setting
	## auto_disable_online_unsafe.
	if !bool(loader_settings.get("auto_disable_online_unsafe", true)):
		now_online = false
	if now_online:
		var changed: bool = false
		for mod in mods:
			var id: String = mod.mod_id
			var safe = mod.get("online_safe")
			if !(safe is bool) or safe == true:
				continue
			if _active.has(id):
				log_activity("CORE", "online guard: %s is not online_safe -> disabled" % id, false)
				_auto_disabled_online[id] = true
				set_mod_enabled(id, false)
				changed = true
			if !_active.has(id) and _auto_disabled_online.has(id):
				mod_reasons[id] = "not online-safe (disabled in online lobby)"
		if changed:
			_notify_mods_changed()
	else:
		var ids: Array = _auto_disabled_online.keys()
		_auto_disabled_online.clear()
		for id in ids:
			if get_mod(id) != null and !_active.has(id):
				log_activity("CORE", "online guard: lobby ended -> re-enabling %s" % str(id), false)
				set_mod_enabled(id, true)

func set_value_silent(mod_id: String, key: String, value) -> void:
	## Update stored value + widget without firing callbacks. For dynamic mods.
	if !mod_states.has(mod_id):
		mod_states[mod_id] = {}
	mod_states[mod_id][key] = value
	_sync_widgets_control(mod_id, key, value)

func set_value(mod_id: String, key: String, value) -> void:
	## Called by the menu when the user changes a control. Fires callback if enabled.
	## The value is coerced to the control's type/bounds before storing.
	var def: Dictionary = find_control_def(mod_id, key)
	if !def.is_empty():
		value = sanitize_control_value(def, value)
	if !mod_states.has(mod_id):
		mod_states[mod_id] = {}
	var had_prev: bool = mod_states[mod_id].has(key)
	var prev_val = mod_states[mod_id].get(key, null)
	mod_states[mod_id][key] = value
	if !had_prev or prev_val != value:
		log_activity("CTRL", "%s.%s = %s" % [mod_id, key, _compact_value(value)], false)
	_save_config()
	_sync_widgets_control(mod_id, key, value)
	var mod = get_mod(mod_id)
	if mod == null or !_active.has(mod_id):
		return
	_fire_control(mod, key, value)

func fire_button(mod_id: String, callback: Callable) -> void:
	var mod = get_mod(mod_id)
	if mod == null or !_active.has(mod_id) or !callback.is_valid():
		return
	callback.call()

func update_choice_options(mod_id: String, key: String, options: Array, selected_index: int = 0) -> void:
	## Lets a mod swap the option list of one of its choice controls at runtime.
	selected_index = clampi(selected_index, 0, maxi(0, options.size() - 1))
	for def: Dictionary in mod_controls.get(mod_id, []):
		if def.get("type", "") == "choice" and def.get("key", "") == key:
			def["options"] = options.duplicate()
			def["default"] = selected_index
			break
	if !mod_states.has(mod_id):
		mod_states[mod_id] = {}
	mod_states[mod_id][key] = selected_index
	_sync_widgets_choice(mod_id, key, options, selected_index)

func _sync_widgets_control(mod_id: String, key: String, value) -> void:
	if menu != null:
		menu.sync_control(mod_id, key, value)
	if tab_page != null and is_instance_valid(tab_page):
		tab_page.sync_control(mod_id, key, value)

func _sync_widgets_choice(mod_id: String, key: String, options: Array, selected_index: int) -> void:
	if menu != null:
		menu.sync_choice(mod_id, key, options, selected_index)
	if tab_page != null and is_instance_valid(tab_page):
		tab_page.sync_choice(mod_id, key, options, selected_index)

func _notify_mods_changed() -> void:
	if menu != null:
		menu.on_mods_changed()
	if tab_page != null and is_instance_valid(tab_page):
		tab_page.on_mods_changed()
	if item_menu != null and is_instance_valid(item_menu):
		item_menu.on_items_changed()
	_refresh_admin_menu()

func _fire_control(mod, key: String, value) -> void:
	for def: Dictionary in mod_controls.get(mod.mod_id, []):
		if def.get("type", "") in CONTROL_VALUE_TYPES and def.get("key", "") == key:
			var callback: Callable = def.get("callback", Callable())
			if callback.is_valid():
				callback.call(value)
			break
	mod._on_control(key, value)

func _replay_values(mod) -> void:
	for def: Dictionary in mod_controls.get(mod.mod_id, []):
		if def.get("type", "") in CONTROL_VALUE_TYPES:
			var key: String = def.get("key", "")
			var raw = mod_states.get(mod.mod_id, {}).get(key, def.get("default"))
			var value = sanitize_control_value(def, raw)
			if !mod_states.has(mod.mod_id):
				mod_states[mod.mod_id] = {}
			var prev = mod_states[mod.mod_id].get(key, null)
			var changed: bool = !mod_states[mod.mod_id].has(key) or typeof(prev) != typeof(value) or prev != value
			mod_states[mod.mod_id][key] = value
			if changed:
				_sync_widgets_control(mod.mod_id, key, value)
			_fire_control(mod, key, value)

func _slug(text: String) -> String:
	var out: String = ""
	for ch in text.to_lower():
		if (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9"):
			out += ch
		elif out.length() > 0 and !out.ends_with("_"):
			out += "_"
	return out.trim_suffix("_") if !out.is_empty() else "control"

# ---------------------------------------------------------------- state

func _check_can_enable(mod) -> String:
	## "" if mod may run now, else a human-readable reason.
	var mod_id: String = mod.mod_id
	var permanent: String = str(_mod_validation.get(mod_id, ""))
	if !permanent.is_empty():
		return permanent
	if bool(loader_settings.get("auto_disable_online_unsafe", true)) and _is_online_session():
		var safe_flag = mod.get("online_safe")
		if safe_flag is bool and safe_flag == false:
			return "not online-safe (disabled in online lobby)"
	for pair in _plan.get("conflicts", []):
		if mod_id in [pair.id, pair["with"]]:
			var other: String = pair.id if mod_id != pair.id else pair["with"]
			if _active.has(other): return "conflicts with enabled mod " + other
	for dep in _required(mod):
		var dep_id: String = str(dep)
		if dep_id == mod_id:
			return "depends on itself"
		if get_mod(dep_id) == null:
			return "missing dependency: %s" % dep_id
		if !_active.has(dep_id):
			return "dependency disabled: %s" % dep_id
	return ""

func set_mod_enabled(mod_id: String, enabled: bool) -> void:
	var mod = get_mod(mod_id)
	if mod == null: return
	if enabled:
		if _active.has(mod_id): return
		var reason: String = _check_can_enable(mod)
		if !reason.is_empty():
			mod_reasons[mod_id] = reason
			mod_enabled[mod_id] = false
			log_activity("WARN", "can't enable '%s': %s" % [mod_id, reason], false)
			if reason.begins_with("dependency ") or reason.begins_with("missing dependency "):
				_auto_disabled[mod_id] = true
			push_warning("[ModLoader] can't enable '%s': %s" % [mod_id, reason])
			_save_config()
			_notify_mods_changed()
			return
		_active[mod_id] = true
		_auto_disabled.erase(mod_id)
		mod_reasons[mod_id] = ""
		mod_controls[mod_id] = []
		if mod.has_method("clear_input_filters"):
			mod.clear_input_filters()
		if mod.has_method("clear_subscriptions"):
			mod.clear_subscriptions()
		if mod.has_method("clear_hotkeys"):
			mod.clear_hotkeys()
		if mod.has_method("clear_hooks"):
			mod.clear_hooks()
		_unregister_modnet_owner(mod_id)
		_clear_mod_ui(mod_id)
		_apply_process_order(mod)
		mod.process_mode = Node.PROCESS_MODE_INHERIT
		_recovery.update_stage("enable", mod_id)
		var enable_start := Time.get_ticks_usec()
		mod._on_enable()
		_sample(mod_id, "enable", enable_start)
		if !_active.has(mod_id) or get_mod(mod_id) != mod: return
		_apply_process_order(mod)
		_prune_states(mod_id)
		_replay_values(mod)
		if !_active.has(mod_id) or get_mod(mod_id) != mod: return
		mod_enabled[mod_id] = true
		_save_config()
		_notify_mods_changed()
		_re_enable_dependents(mod_id)
		log_activity("MOD", "%s enabled" % mod_id, false)
		_emit_mod_state_event("mod_enabled", mod_id)
	else:
		var was_pending := _auto_disabled.erase(mod_id)
		if !_active.has(mod_id):
			mod_enabled[mod_id] = false
			if was_pending:
				mod_reasons[mod_id] = _mod_validation.get(mod_id, "")
				_save_config()
			return
		_active.erase(mod_id)
		if str(_mod_validation.get(mod_id, "")).is_empty():
			mod_reasons[mod_id] = ""
		mod._on_disable()
		_unregister_modnet_owner(mod_id)
		_clear_mod_ui(mod_id)
		mod.process_mode = Node.PROCESS_MODE_DISABLED
		mod_enabled[mod_id] = false
		_save_config()
		_notify_mods_changed()
		_disable_dependents(mod_id)
		log_activity("MOD", "%s disabled" % mod_id, false)
		_emit_mod_state_event("mod_disabled", mod_id)

func _disable_dependents(disabled_id: String) -> void:
	## Cascades a disable to every active mod that depends on disabled_id.
	for mod in mods:
		var id: String = mod.mod_id
		if !_active.has(id):
			continue
		if _required(mod).has(disabled_id):
			_suspend_dependent(mod, "dependency disabled: %s" % disabled_id)

func _suspend_dependent(mod, reason: String) -> void:
	var id: String = mod.mod_id
	_active.erase(id)
	mod_reasons[id] = _mod_validation.get(id, reason)
	_auto_disabled[id] = true
	mod._on_disable()
	_unregister_modnet_owner(id)
	_clear_mod_ui(id)
	mod.process_mode = Node.PROCESS_MODE_DISABLED
	mod_enabled[id] = false
	log_activity("MOD", "%s disabled (%s)" % [id, mod_reasons[id]], false)
	_save_config()
	_notify_mods_changed()
	_emit_mod_state_event("mod_disabled", id)
	_disable_dependents(id)

func _requested_states() -> Dictionary:
	# Suspended dependents retain their user's choice until explicitly switched off.
	var states := mod_enabled.duplicate()
	states.merge(_auto_disabled, true)
	return states

func _re_enable_dependents(enabled_id: String) -> void:
	## Brings back mods that went off automatically because enabled_id was off.
	for mod in mods:
		var id: String = mod.mod_id
		if _active.has(id) or !_auto_disabled.has(id):
			continue
		if _required(mod).has(enabled_id) and !_mod_validation.has(id):
			_auto_disabled.erase(id)
			set_mod_enabled(id, true)

# ---------------------------------------------------------------- loader settings

func get_panel_keycode() -> int:
	return int(loader_settings.get("quick_panel_key", KEY_F9))

func get_panel_key_name() -> String:
	return OS.get_keycode_string(get_panel_keycode())

func set_loader_setting(key: String, value) -> bool:
	## Stores a loader setting. Returns false (and changes nothing) when a hotkey
	## setting is not a real keycode or collides with another loader hotkey.
	if key.ends_with("_key") and !_loader_key_change_ok(key, value):
		return false
	loader_settings[key] = value
	_save_config()
	var shown: String = OS.get_keycode_string(int(value)) if key.ends_with("_key") else _compact_value(value)
	log_activity("CONFIG", "loader setting %s = %s" % [key, shown], false)
	if key == "auto_modded_tag":
		_apply_auto_modded_tag()
	if key == "auto_disable_online_unsafe":
		_enforce_online_safety(_is_online_session())
	if key == "debug_console_key":
		if debug_console != null and is_instance_valid(debug_console) and debug_console.has_method("refresh_settings"):
			debug_console.refresh_settings()
		_sync_hide_hud_binding()
	if menu != null:
		menu.refresh_loader_settings()
	if tab_page != null and is_instance_valid(tab_page):
		tab_page.refresh_loader_settings()
	return true

func _loader_key_change_ok(key: String, value) -> bool:
	var kc: int = int(value) if (value is int or value is float) else KEY_NONE
	if kc <= KEY_NONE:
		log_activity("WARN", "loader setting %s refused: %s is not a keycode" % [key, _compact_value(value)], false)
		return false
	for other in ["quick_panel_key", "panic_key", "debug_console_key"]:
		if other != key and int(loader_settings.get(other, KEY_NONE)) == kc:
			log_activity("WARN", "loader setting %s refused: %s is already the %s" % [key, OS.get_keycode_string(kc), other], false)
			return false
	return true

func _apply_auto_modded_tag() -> void:
	if host_modded_checkbutton == null or !is_instance_valid(host_modded_checkbutton):
		return
	if bool(loader_settings.get("auto_modded_tag", true)):
		host_modded_checkbutton.button_pressed = true

# ---------------------------------------------------------------- reload + profiles

func reload_mods() -> void:
	## Hot reload: tears every mod down and re-reads all scripts from disk.
	## Saved states, control values and loader settings are kept.
	capturing_key = false
	log_activity("CORE", "reloading all mods from disk...", false)
	_clear_all_mod_ui()
	var old_scripts: Dictionary = {}
	for mod in mods:
		var old_res = mod.get_script()
		old_scripts[mod.mod_id] = {"source": (old_res as GDScript).source_code if old_res is GDScript else "", "path": mod.source_path, "dir": mod.mod_dir}
	mod_logs.clear()
	_event_counts.clear()
	for mod in mods:
		var was_active: bool = _active.has(mod.mod_id)
		if was_active:
			_active.erase(mod.mod_id)
			if mod.has_method("_on_disable"):
				mod._on_disable()
		_unregister_modnet_owner(mod.mod_id)
		mod.process_mode = Node.PROCESS_MODE_DISABLED
		remove_child(mod)
		mod.queue_free()
	mods.clear()
	mod_controls.clear()
	_active.clear()
	mod_enabled.merge(_auto_disabled, true)
	_auto_disabled.clear()
	_discover_mods()
	# a mod whose new script failed to load keeps running its previous script instead of vanishing
	var kept_previous: Array = []
	for old_id in old_scripts.keys():
		if get_mod(str(old_id)) != null:
			continue
		var info: Dictionary = old_scripts[old_id]
		var old_path: String = str(info.get("path", ""))
		var old_script: GDScript = _script_from_source(str(info.get("source", "")))
		if old_path.is_empty() or old_script == null or !FileAccess.file_exists(old_path):
			continue
		var is_user_id: bool = str(old_id).begins_with("user_")
		var base_id: String = str(old_id).substr(5) if is_user_id else str(old_id)
		var fallback = _load_mod(old_path, base_id, is_user_id, str(info.get("dir", "")), old_script)
		if fallback != null:
			mods.append(fallback)
			kept_previous.append(str(old_id))
			_add_warning(str(old_id), "reload failed: kept the previous version")
			log_activity("WARN", "reload_mods: new script of '%s' failed to load - kept the previous version" % str(old_id), false)
	if !kept_previous.is_empty():
		mods = _sort_mods(mods)
		for m in mods:
			_apply_process_order(m)
			mod_reasons[m.mod_id] = str(_mod_validation.get(m.mod_id, ""))
	# reset event trackers so fresh instances receive the current state again
	_last_local_human_id = 0
	_last_level_id = 0
	_last_offline = Network.is_offline_lobby
	_last_lobby_id_ev = Network.lobby_id
	_last_host_id_ev = Network.get_host_member_id()
	_last_phase = -1
	_last_local_team = -1
	_last_local_alive = true
	_last_recent_hits = 0
	_last_online_session = Network.lobby_id != 0 and !Network.is_offline_lobby
	for mod in mods:
		var wanted: bool = bool(mod_enabled.get(mod.mod_id, mod.default_enabled))
		mod_enabled.erase(mod.mod_id)
		set_mod_enabled(mod.mod_id, wanted)
	_notify_mods_changed()
	emit_event("mods_reloaded", [])
	print("[ModLoader] mods reloaded from disk (%d)" % mods.size())
	log_activity("CORE", "mods reloaded (%d)" % mods.size(), false)

func reload_mod(mod_id: String) -> bool:
	## Single-mod hot reload: tears down only this mod, re-reads its script from
	## disk (CACHE_MODE_IGNORE), re-validates, re-sorts and re-enables it if it
	## was enabled. Every other mod keeps running untouched. Logs for this mod are cleared.
	var old = get_mod(mod_id)
	if old == null:
		log_activity("WARN", "reload_mod: unknown mod '%s'" % mod_id, false)
		return false
	var source_path: String = old.source_path
	if source_path.is_empty():
		return false
	var is_user: bool = mod_id.begins_with("user_")
	var base_id: String = mod_id.substr(5) if is_user else mod_id
	var mod_dir: String = old.mod_dir
	var wanted: bool = _auto_disabled.has(mod_id) or bool(mod_enabled.get(mod_id, old.default_enabled))
	var was_active: bool = _active.has(mod_id)
	var old_res = old.get_script()
	var old_source: String = (old_res as GDScript).source_code if old_res is GDScript else ""
	if was_active:
		_active.erase(mod_id)
		old._on_disable()
	_unregister_modnet_owner(mod_id)
	_clear_mod_ui(mod_id)
	_auto_disabled.erase(mod_id)
	old.process_mode = Node.PROCESS_MODE_DISABLED
	remove_child(old)
	old.queue_free()
	mods.erase(old)
	mod_controls.erase(mod_id)
	mod_warnings.erase(mod_id)
	mod_reasons.erase(mod_id)
	_mod_validation.erase(mod_id)
	mod_logs.erase(mod_id)
	mod_enabled.erase(mod_id)
	# reset event trackers so the fresh instance receives current state again
	_last_local_human_id = 0
	_last_level_id = 0
	_last_offline = Network.is_offline_lobby
	_last_lobby_id_ev = Network.lobby_id
	_last_host_id_ev = Network.get_host_member_id()
	_last_phase = -1
	_last_local_team = -1
	_last_local_alive = true
	_last_recent_hits = 0
	_last_online_session = Network.lobby_id != 0 and !Network.is_offline_lobby
	_rejected.erase(mod_id)
	var new_mod = _load_mod(source_path, base_id, is_user, mod_dir)
	var kept_previous: bool = false
	if new_mod == null and FileAccess.file_exists(source_path):
		# the new script failed to load: bring the previous version back instead of losing the mod
		new_mod = _load_mod(source_path, base_id, is_user, mod_dir, _script_from_source(old_source))
		if new_mod != null:
			kept_previous = true
			_add_warning(mod_id, "reload failed: kept the previous version")
	if new_mod == null:
		_disable_dependents(mod_id)
		mods = _sort_mods(mods)
		log_activity("WARN", "reload_mod failed for '%s' (%s)" % [mod_id, source_path], false)
		push_warning("[ModLoader] reload_mod failed for '%s' (%s)" % [mod_id, source_path])
		_notify_mods_changed()
		return false
	if kept_previous:
		log_activity("WARN", "reload_mod: new script of '%s' failed to load - kept the previous version" % mod_id, false)
	mods.append(new_mod)
	var previous_blocks := _mod_validation
	mods = _sort_mods(mods)
	for m in mods:
		_apply_process_order(m)
		var id: String = m.mod_id
		if _mod_validation.has(id):
			mod_reasons[id] = _mod_validation[id]
			if _active.has(id): _suspend_dependent(m, _mod_validation[id])
		elif previous_blocks.has(id):
			mod_reasons[id] = ""
	set_mod_enabled(mod_id, wanted)
	if !_active.has(mod_id): _disable_dependents(mod_id)
	_notify_mods_changed()
	emit_event("mods_reloaded", [])
	if !kept_previous:
		emit_event("mod_reloaded", [mod_id])
		print("[ModLoader] reloaded mod '%s'" % mod_id)
		log_activity("CORE", "reloaded mod '%s'" % mod_id, false)
	return !kept_previous

func get_profile_names() -> Array:
	var names: Array = profiles.keys()
	names.sort()
	return names

func save_profile(profile_name: String) -> String:
	profile_name = profile_name.strip_edges()
	if profile_name.is_empty():
		return ""
	profiles[profile_name] = {"enabled": _requested_states(), "values": mod_states.duplicate(true)}
	log_activity("CONFIG", "profile saved: %s" % profile_name, false)
	_save_config()
	_refresh_ui_profiles()
	return profile_name

func apply_profile(profile_name: String, partial: bool = false) -> bool:
	## partial = true: only mods present in the profile are touched (enabled and/or
	## values); their values are merged into current state. Other mods stay as they are.
	if !profiles.has(profile_name):
		return false
	var p: Dictionary = profiles[profile_name]
	var new_enabled: Dictionary = p.get("enabled", {})
	var new_values: Dictionary = p.get("values", {})
	for mod in mods:
		var id: String = mod.mod_id
		if partial and !new_enabled.has(id) and !new_values.has(id):
			continue
		var want: bool = bool(new_enabled.get(id, mod.default_enabled)) if !partial else (bool(new_enabled[id]) if new_enabled.has(id) else _active.has(id))
		if new_values.has(id) and new_values[id] is Dictionary:
			if partial and mod_states.get(id) is Dictionary:
				var merged: Dictionary = mod_states[id].duplicate(true)
				merged.merge(new_values[id].duplicate(true), true)
				mod_states[id] = merged
			else:
				mod_states[id] = new_values[id].duplicate(true)
		if want and !_active.has(id):
			mod_enabled.erase(id)
			set_mod_enabled(id, true)
		elif want and _active.has(id):
			_replay_values(mod)
		elif !want and (_active.has(id) or (_auto_disabled.has(id) and (!partial or new_enabled.has(id)))):
			set_mod_enabled(id, false)
		mod_enabled[id] = _active.has(id)
	_save_config()
	_notify_mods_changed()
	_refresh_ui_profiles()
	log_activity("CONFIG", "profile applied: %s%s" % [profile_name, " (partial)" if partial else ""], false)
	emit_event("profile_applied", [profile_name])
	return true

func delete_profile(profile_name: String) -> void:
	profiles.erase(profile_name)
	log_activity("CONFIG", "profile deleted: %s" % profile_name, false)
	_save_config()
	_refresh_ui_profiles()

func _refresh_ui_profiles() -> void:
	if tab_page != null and is_instance_valid(tab_page) and tab_page.has_method("on_profiles_changed"):
		tab_page.on_profiles_changed()

# ---------------------------------------------------------------- main menu integration

func _install_main_menu() -> void:
	while Globals.main == null or !is_instance_valid(Globals.main):
		await get_tree().process_frame
	var main_menu = Globals.main.main_menu
	if main_menu == null:
		return
	var tab_container: TabContainer = main_menu.get_node_or_null("MenuTabContainer")
	if tab_container == null or tab_container.has_node("Mods"):
		return
	var page_script: GDScript = preload("res://mods/mod_tab.gd")
	tab_page = page_script.new()
	tab_page.name = "Mods"
	tab_container.add_child(tab_page)
	tab_page.setup(self)
	var mods_tab_index: int = tab_page.get_index()
	var vbox: VBoxContainer = tab_container.get_node_or_null("Main/VBoxContainer")
	if vbox != null and !vbox.has_node("mods_button"):
		var button_scene: PackedScene = load("res://interface/custom_button.tscn")
		main_menu_mods_button = button_scene.instantiate()
		main_menu_mods_button.name = "mods_button"
		main_menu_mods_button.text = "MODS"
		main_menu_mods_button.custom_minimum_size = Vector2(16, 32)
		main_menu_mods_button.z_as_relative = false
		vbox.add_child(main_menu_mods_button)
		var quit_button: Node = vbox.get_node_or_null("quit_button")
		if quit_button != null:
			vbox.move_child(main_menu_mods_button, quit_button.get_index())
		main_menu_mods_button.pressed.connect(func(): main_menu.switch_tab(mods_tab_index))
	# auto-tick the game's own "Modded Lobby" checkbox on the Host tab while hosting
	var host_tab = tab_container.get_node_or_null("Host")
	if host_tab != null:
		host_modded_checkbutton = host_tab.get_node_or_null("Panel/VBoxContainer/modded_checkbutton") as CheckButton
		if host_modded_checkbutton != null:
			host_tab.visibility_changed.connect(func():
				if host_tab.visible:
					_apply_auto_modded_tag())
			_apply_auto_modded_tag()
	_flush_pending_mod_tabs()
	print("[ModLoader] MODS tab installed in the main menu (tab %d)" % mods_tab_index)
	log_activity("CORE", "MODS tab installed in main menu (tab %d)" % mods_tab_index, false)

# ---------------------------------------------------------------- item menu (pause menu / ADMIN MENU)

func is_item_menu_open() -> bool:
	return item_menu != null and is_instance_valid(item_menu) and bool(item_menu.is_open)

func open_item_menu() -> void:
	if item_menu != null and is_instance_valid(item_menu):
		if is_console_open():
			close_console()
		if menu != null and is_instance_valid(menu) and bool(menu.is_open):
			menu.close()
		_hide_pause_menu()
		item_menu.open()
		_sync_console_input_guard()

func _hide_pause_menu() -> void:
	## The pause menu stays hidden while the Items overlay is open (opening the overlay
	## from the pause menu used to leave it visible underneath, blocking movement).
	var player: Player = null
	if Globals.main != null and is_instance_valid(Globals.main) and Globals.main.world != null:
		player = Globals.get_player_by_id(Network.steam_id)
	if player != null and is_instance_valid(player) and player.pause_menu != null and is_instance_valid(player.pause_menu):
		player.pause_menu.visible = false

func _admin_menu_node() -> Control:
	if Globals.main == null or !is_instance_valid(Globals.main) or Globals.main.world == null:
		return null
	if Globals.gamemode == null or !is_instance_valid(Globals.gamemode):
		return null
	return Globals.gamemode.get_node_or_null("interface/admin_menu") as Control

func _refresh_admin_menu() -> void:
	var admin_menu: Control = _admin_menu_node()
	if admin_menu != null and admin_menu.has_meta("mod_items_installed"):
		ITEM_MENU_SCRIPT.refresh_admin_menu(self, admin_menu)

func _on_admin_spawn_mod_item(item_key: String) -> void:
	## ADMIN MENU -> MOD ITEMS page: spawns the item in front of the local player (ModNet synced).
	if !item_spawn_available():
		return
	if spawn_item_in_front(str(item_key)).is_empty():
		return
	_refresh_admin_menu()

func _on_admin_remove_mod_items(item_key: String = "") -> void:
	## ADMIN MENU -> MOD ITEMS page: removes the last spawned instance of one item
	## (or every spawned mod item when item_key is empty).
	if item_key.is_empty():
		remove_all_spawned_mod_items()
	else:
		remove_last_spawned_mod_item(item_key)
	_refresh_admin_menu()

func _spawn_item_from_mod_ui(item_key: String) -> void:
	## SPAWN button inside a mod's own tab (F9 panel): spawns in front of the player and
	## closes the panel in a match so the item is visible.
	if !item_spawn_available():
		return
	if spawn_item_in_front(str(item_key)).is_empty():
		return
	if menu != null and is_instance_valid(menu) and bool(menu.is_open):
		menu.close()

func close_item_menu() -> void:
	if item_menu != null and is_instance_valid(item_menu):
		item_menu.close()
		_sync_console_input_guard()

func toggle_item_menu() -> void:
	if is_item_menu_open():
		close_item_menu()
	else:
		open_item_menu()

func item_menu_open() -> bool:
	return is_item_menu_open()

func item_spawn_available() -> bool:
	return Globals.main != null and is_instance_valid(Globals.main) and Globals.main.world != null and Globals.get_level() != null

func _handle_item_menu_key(event: InputEvent) -> bool:
	## InputRelay: Esc closes the Items overlay when open (no opening hotkey - open it
	## from the pause menu SPAWN ITEM entry or the F9 panel; in a match the ADMIN MENU
	## has a MOD ITEMS page).
	if capturing_key or !(event is InputEventKey) or !event.pressed or event.echo:
		return false
	if event.keycode == KEY_ESCAPE and is_item_menu_open():
		close_item_menu()
		return true
	return false

func spawn_item_in_front(item_key: String, rot_y: float = -9999.0) -> String:
	## Spawns a registered item ~1.4 m in front of the local camera (chest height),
	## facing the camera's yaw unless rot_y is given. Returns the object id or "".
	if !item_spawn_available():
		return ""
	var cam: Camera3D = get_viewport().get_camera_3d()
	var pos: Vector3
	var yaw: float = rot_y
	if cam != null and is_instance_valid(cam):
		pos = cam.global_position - cam.global_transform.basis.z * 1.4 - cam.global_transform.basis.y * 0.35
		if yaw <= -9999.0:
			yaw = cam.global_rotation.y
	else:
		var human = Globals.get_human_by_id(Network.steam_id)
		if human == null or !is_instance_valid(human):
			return ""
		pos = human.global_position + Vector3(0.0, 1.1, 0.0) - human.global_transform.basis.z * 1.3
		if yaw <= -9999.0:
			yaw = human.global_rotation.y
	return spawn_mod_item(str(item_key), pos, yaw)

func _load_config() -> void:
	var err: int = _config.load(CONFIG_PATH)
	if err != OK:
		_config.clear()
		# corrupt / unreadable main file: fall back to the previous good copy.
		# A missing file is a fresh start (or an intentional reset) - defaults are used.
		if err != ERR_FILE_NOT_FOUND and _config.load(CONFIG_BACKUP_PATH) == OK:
			log_activity("WARN", "modloader.cfg unreadable (%s) - restored from modloader.cfg.bak" % error_string(err), false)
			push_warning("[ModLoader] modloader.cfg unreadable (%s) - restored from modloader.cfg.bak" % error_string(err))
		else:
			_config.clear()
		return
	var cfg_ver: int = int(_config.get_value("meta", "version", 0))
	if cfg_ver < CONFIG_VERSION:
		_migrate_config(cfg_ver)
	if _config.has_section("mod_versions"):
		for id in _config.get_section_keys("mod_versions"):
			mod_versions[id] = int(_config.get_value("mod_versions", id, 0))
	if _config.has_section("user_order"):
		for id in _config.get_section_keys("user_order"):
			var rank = _config.get_value("user_order", id)
			if id.begins_with("user_") and rank is int and rank >= -99 and rank <= 99:
				_user_order[id] = rank
	if _config.has_section("enabled"):
		for id in _config.get_section_keys("enabled"):
			mod_enabled[id] = bool(_config.get_value("enabled", id, true))
	if _config.has_section("values"):
		for id in _config.get_section_keys("values"):
			var stored = _config.get_value("values", id, {})
			if stored is Dictionary:
				mod_states[id] = stored
	if _config.has_section("loader"):
		for key in _config.get_section_keys("loader"):
			loader_settings[key] = _config.get_value("loader", key, loader_settings.get(key))
	_sanitize_loader_settings()
	if _config.has_section("profiles"):
		for pname in _config.get_section_keys("profiles"):
			var prof = _config.get_value("profiles", pname, {})
			if prof is Dictionary:
				profiles[pname] = prof
	if _config.has_section("mod_settings"):
		for id in _config.get_section_keys("mod_settings"):
			var stored = _config.get_value("mod_settings", id, {})
			if stored is Dictionary:
				mod_settings[id] = stored
	if _config.has_section("ui"):
		last_spawned_item_key = str(_config.get_value("ui", "last_spawned_item", ""))

func _save_config() -> void:
	_config.clear()
	_config.set_value("meta", "version", CONFIG_VERSION)
	for id in _user_order:
		_config.set_value("user_order", id, _user_order[id])
	for id in mod_versions:
		_config.set_value("mod_versions", id, mod_versions[id])
	var requested := _requested_states()
	for id in requested:
		_config.set_value("enabled", id, requested[id])
	for id in mod_states:
		_config.set_value("values", id, mod_states[id])
	for key in loader_settings:
		_config.set_value("loader", key, loader_settings[key])
	for pname in profiles:
		_config.set_value("profiles", pname, profiles[pname])
	for id in mod_settings:
		_config.set_value("mod_settings", id, mod_settings[id])
	_config.set_value("ui", "last_spawned_item", last_spawned_item_key)
	# atomic save: write a temp file, keep the previous good file as .bak, then swap
	var err: int = _config.save(CONFIG_TEMP_PATH)
	if err != OK:
		log_activity("WARN", "could not write modloader.cfg (%s)" % error_string(err), false)
		return
	var abs_cfg: String = ProjectSettings.globalize_path(CONFIG_PATH)
	var abs_tmp: String = ProjectSettings.globalize_path(CONFIG_TEMP_PATH)
	var abs_bak: String = ProjectSettings.globalize_path(CONFIG_BACKUP_PATH)
	if FileAccess.file_exists(abs_cfg):
		if DirAccess.copy_absolute(abs_cfg, abs_bak) != OK:
			log_activity("WARN", "could not refresh modloader.cfg.bak", false)
	if DirAccess.rename_absolute(abs_tmp, abs_cfg) != OK:
		if DirAccess.copy_absolute(abs_tmp, abs_cfg) == OK:
			DirAccess.remove_absolute(abs_tmp)
		else:
			log_activity("WARN", "could not replace modloader.cfg", false)

func _sanitize_loader_settings() -> void:
	## Repairs hand-edited or corrupt [loader] entries: booleans stay booleans (0/1 accepted)
	## and the three hotkeys stay real, distinct keycodes (KEY_NONE would match every key).
	var defaults: Dictionary = {"quick_panel_key": KEY_F9, "panic_key": KEY_F12, "debug_console_key": KEY_F2, "auto_modded_tag": true, "auto_disable_online_unsafe": true}
	for key in ["auto_modded_tag", "auto_disable_online_unsafe"]:
		var stored = loader_settings.get(key, true)
		if stored is int or stored is float:
			loader_settings[key] = stored != 0
		elif !(stored is bool):
			loader_settings[key] = defaults[key]
	var hotkeys: Array[String] = ["quick_panel_key", "panic_key", "debug_console_key"]
	for key in hotkeys:
		var stored_key = loader_settings.get(key, defaults[key])
		if !(stored_key is int or stored_key is float) or int(stored_key) <= KEY_NONE:
			loader_settings[key] = defaults[key]
	for i in hotkeys.size():
		var key: String = hotkeys[i]
		var clash: bool = false
		for j in i:
			if int(loader_settings.get(hotkeys[j], KEY_NONE)) == int(loader_settings.get(key, KEY_NONE)):
				clash = true
		if clash:
			loader_settings[key] = defaults[key]

# ---------------------------------------------------------------- debug console + activity log

func _activity_time() -> String:
	var t: Dictionary = Time.get_time_dict_from_system()
	return "%02d:%02d:%02d" % [int(t.get("hour", 0)), int(t.get("minute", 0)), int(t.get("second", 0))]

func log_activity(cat: String, text: String, echo: bool = true) -> void:
	## Appends one line to the central ring buffer (last ACTIVITY_LIMIT lines),
	## mirrors it to the debug console feed, and optionally prints to stdout.
	## More than ACTIVITY_RATE_LIMIT lines inside one second are collapsed into a single
	## WARN summary, so a spamming mod cannot evict everything else from the feed.
	if echo:
		print("[ML:%s] %s" % [cat, str(text)])
	var now: int = Time.get_ticks_msec()
	if now - _act_window_start >= 1000:
		if _act_dropped > 0:
			_push_activity("WARN", "feed rate limit: %d line(s) dropped in the last second" % _act_dropped)
		_act_window_start = now
		_act_window_count = 0
		_act_dropped = 0
	_act_window_count += 1
	if _act_window_count > ACTIVITY_RATE_LIMIT:
		_act_dropped += 1
		return
	_push_activity(cat, text)

func _push_activity(cat: String, text: String) -> void:
	_activity_seq += 1
	var entry: Dictionary = {"seq": _activity_seq, "time": _activity_time(), "cat": cat, "text": str(text)}
	activity_log.append(entry)
	while activity_log.size() > ACTIVITY_LIMIT:
		activity_log.remove_at(0)
	if debug_console != null and is_instance_valid(debug_console) and debug_console.has_method("on_activity"):
		debug_console.on_activity(entry)

func _feed_has(entries: Array, needle: String) -> bool:
	for entry in entries:
		if entry is Dictionary and str(entry.get("text", "")).contains(needle):
			return true
	return false

func get_activity_log(max_lines: int = 0, cat_prefix: String = "") -> Array:
	## Copy of the activity ring buffer; max_lines > 0 keeps only the newest N,
	## cat_prefix filters by category prefix (e.g. "NET", "EVENT").
	var out: Array = []
	for entry in activity_log:
		if !cat_prefix.is_empty() and !str(entry.get("cat", "")).begins_with(cat_prefix):
			continue
		out.append(entry)
	if max_lines > 0 and out.size() > max_lines:
		out = out.slice(out.size() - max_lines)
	return out

func clear_activity_log() -> void:
	activity_log.clear()
	if debug_console != null and is_instance_valid(debug_console) and debug_console.has_method("on_activity_cleared"):
		debug_console.on_activity_cleared()

func get_activity_counts() -> Dictionary:
	var counts: Dictionary = {}
	for entry in activity_log:
		var c: String = str(entry.get("cat", ""))
		counts[c] = int(counts.get(c, 0)) + 1
	return counts

func _compact_value(value) -> String:
	if value == null:
		return "null"
	if value is String:
		var s: String = value
		if s.length() > 80:
			s = s.left(77) + "..."
		return "\"%s\"" % s
	if value is Color:
		return "#" + value.to_html(false)
	var s2: String = str(value)
	if s2.length() > 80:
		s2 = s2.left(77) + "..."
	return s2

# ---------------------------------------------------------------- console key + overlay control

func get_console_keycode() -> int:
	## Falls back to F2 when the stored setting is not a usable keycode
	## (KEY_NONE would match every physical-only key event).
	var stored = loader_settings.get("debug_console_key", KEY_F2)
	var kc: int = int(stored) if (stored is int or stored is float) else KEY_F2
	return kc if kc > KEY_NONE else KEY_F2

func get_console_key_name() -> String:
	return OS.get_keycode_string(get_console_keycode())

func open_console() -> void:
	if debug_console != null and is_instance_valid(debug_console):
		if is_item_menu_open() and item_menu != null and is_instance_valid(item_menu):
			item_menu.close()
		debug_console.open()
		_sync_console_input_guard()

func close_console() -> void:
	if debug_console != null and is_instance_valid(debug_console):
		debug_console.close()
		_sync_console_input_guard()

func toggle_console() -> void:
	if debug_console != null and is_instance_valid(debug_console):
		if !bool(debug_console.is_open) and is_item_menu_open() and item_menu != null and is_instance_valid(item_menu):
			item_menu.close()
		debug_console.toggle()
		_sync_console_input_guard()

func _suppress_camera_motion() -> void:
	## The vanilla Player._input turns every mouse motion into camera rotation while
	## pause_menu is hidden. With the console or Items overlay open the mouse is free
	## for the UI, so the accumulated motion is zeroed before the next physics tick.
	var player: Player = null
	if Globals.main != null and is_instance_valid(Globals.main) and Globals.main.world != null:
		player = Globals.get_player_by_id(Network.steam_id)
	if player != null and is_instance_valid(player):
		player.input_mouse_motion = Vector2.ZERO
		# avatar is the Human normally, but a LevelCamera / SecurityCameraNavigator while
		# photo mode or a camera station is active - those have no input_mouse_motion.
		if player.avatar != null and is_instance_valid(player.avatar) and "input_mouse_motion" in player.avatar:
			player.avatar.input_mouse_motion = Vector2.ZERO

func _sync_console_input_guard() -> void:
	## While the console is open, gameplay actions must not see typed keys or UI clicks;
	## and the vanilla hide_hud action (F2) must stay unbound from the console key.
	if is_console_open() or is_item_menu_open():
		_suspend_game_actions()
	else:
		_restore_game_actions()
	_sync_hide_hud_binding()

func _suspend_game_actions() -> void:
	## Strips every key / mouse-button / joypad event from non-ui actions while the console
	## is open. Godot 4.8 updates Input action states before _input runs and
	## is_action_just_pressed() ignores action_release() for the current frame, so unbinding
	## is the only reliable way to stop the game polling actions for console keystrokes.
	## ui_* actions stay intact so the LineEdit and console buttons keep working.
	## Safe to call repeatedly: events the game re-added meanwhile (SaveSystem.update_inputmap)
	## are stripped again and merged into the pending-restore table.
	for action in InputMap.get_actions():
		var a: String = str(action)
		if a.begins_with("ui_"):
			continue
		var to_erase: Array = []
		var removed: Array = []
		for ev in InputMap.action_get_events(a):
			if ev is InputEventKey or ev is InputEventMouseButton or ev is InputEventJoypadButton or ev is InputEventJoypadMotion:
				to_erase.append(ev)
				removed.append(ev.duplicate())
		if removed.is_empty():
			continue
		Input.action_release(a)
		for ev in to_erase:
			InputMap.action_erase_event(a, ev)
		if _suspended_action_events.has(a):
			_suspended_action_events[a].append_array(removed)
		else:
			_suspended_action_events[a] = removed

func _restore_game_actions() -> void:
	if _suspended_action_events.is_empty():
		return
	for a in _suspended_action_events.keys():
		var action: String = str(a)
		if !InputMap.has_action(action):
			continue
		for ev in _suspended_action_events[a]:
			if !InputMap.action_has_event(action, ev):
				InputMap.action_add_event(action, ev)
	_suspended_action_events.clear()

func _sync_hide_hud_binding() -> void:
	## Globals._process() polls Input.is_action_just_pressed("hide_hud"), bound to F2 like
	## the console. In Godot 4.8 that check ignores Input.action_release() within the same
	## frame, so the conflicting key event is removed from the hide_hud action instead.
	## The removed events are kept and re-added if the console key is rebound away.
	if !InputMap.has_action("hide_hud"):
		return
	var ck: int = get_console_keycode()
	# hand back parked events that no longer collide with the console key
	for i in range(_hide_hud_removed.size() - 1, -1, -1):
		var parked: InputEventKey = _hide_hud_removed[i]
		if !_key_event_matches(parked, ck):
			if !InputMap.action_has_event("hide_hud", parked):
				InputMap.action_add_event("hide_hud", parked)
			_hide_hud_removed.remove_at(i)
	# park the colliding events (each exactly once)
	for ev in InputMap.action_get_events("hide_hud"):
		if ev is InputEventKey and _key_event_matches(ev, ck):
			InputMap.action_erase_event("hide_hud", ev)
			_hide_hud_removed.append(ev.duplicate())

func _key_event_matches(ev: InputEventKey, keycode: int) -> bool:
	if keycode <= KEY_NONE:
		return false
	return int(ev.keycode) == keycode or int(ev.physical_keycode) == keycode

func is_console_open() -> bool:
	return debug_console != null and is_instance_valid(debug_console) and bool(debug_console.is_open)

func is_menu_open() -> bool:
	return menu != null and is_instance_valid(menu) and bool(menu.get("is_open"))

# ---------------------------------------------------------------- shared mouse unlock gate

func _local_mouse_human() -> Human:
	if Globals == null or Globals.main == null or !is_instance_valid(Globals.main) or Globals.main.world == null:
		return null
	var player: Player = Globals.get_player_by_id(Network.steam_id)
	if player != null and is_instance_valid(player) and is_instance_valid(player.avatar) and player.avatar is Human:
		return player.avatar
	return null

func push_mouse_override(holder: String) -> bool:
	## Overlays (F9 panel, console, Items menu and mod panels) call this while they are open.
	## Human.free_mouse_override is one shared bool (the game's wallet / newspaper also set
	## it), so the loader reference-counts holders: the first holder records the Human's
	## pre-existing value, every holder forces the override on, and only the last release
	## restores the recorded value. A Human respawn while overlays are open re-records the
	## new Human's own value (a fresh spawn starts at false). Returns true when a local
	## Human is present.
	if holder.is_empty():
		return false
	_mouse_override_holders[holder] = true
	var human: Human = _local_mouse_human()
	if human == null:
		return false
	var hid: int = human.get_instance_id()
	if _mouse_override_saved < 0 or _mouse_override_human_id != hid:
		_mouse_override_saved = 1 if bool(human.free_mouse_override) else 0
		_mouse_override_human_id = hid
	human.free_mouse_override = true
	return true

func pop_mouse_override(holder: String) -> void:
	if !_mouse_override_holders.has(holder):
		return
	_mouse_override_holders.erase(holder)
	if !_mouse_override_holders.is_empty():
		return
	var human: Human = _local_mouse_human()
	if human != null and _mouse_override_human_id == human.get_instance_id() and _mouse_override_saved >= 0:
		human.free_mouse_override = _mouse_override_saved == 1
	_mouse_override_saved = -1
	_mouse_override_human_id = 0

func has_mouse_override(holder: String = "") -> bool:
	if holder.is_empty():
		return !_mouse_override_holders.is_empty()
	return _mouse_override_holders.has(holder)

func clear_mouse_overrides() -> void:
	## Safety net (panic): release every holder and restore the Human's saved value.
	for holder in _mouse_override_holders.keys():
		pop_mouse_override(str(holder))

func _handle_console_key(event: InputEvent) -> bool:
	## Called from InputRelay._input (before the game sees the event). The console
	## key toggles the overlay and swallows the vanilla hide_hud action bound to F2.
	if capturing_key:
		return false
	if !(event is InputEventKey) or !event.pressed or event.echo:
		return false
	var ck: int = get_console_keycode()
	if ck <= KEY_NONE:
		return false
	if event.keycode == ck or event.physical_keycode == ck:
		toggle_console()
		Input.action_release("hide_hud")
		return true
	if event.keycode == KEY_ESCAPE and is_console_open():
		close_console()
		return true
	if is_console_open() and (event.keycode == KEY_F2 or event.physical_keycode == KEY_F2):
		Input.action_release("hide_hud")
		return true
	return false

# ---------------------------------------------------------------- event counts + debug status

func get_event_counts() -> Dictionary:
	return _event_counts.duplicate()

func get_mod_status(mod_id: String) -> Dictionary:
	var mod = get_mod(mod_id)
	if mod == null:
		return {}
	return {
		"id": mod_id,
		"name": str(mod.mod_name),
		"version": str(mod.mod_version),
		"author": str(mod.mod_author),
		"active": _active.has(mod_id),
		"enabled": bool(mod_enabled.get(mod_id, false)),
		"reason": get_mod_reason(mod_id),
		"warnings": get_mod_warnings(mod_id),
		"controls": mod_controls.get(mod_id, []).size(),
		"settings": mod_settings.get(mod_id, {}).duplicate(true),
		"online_safe": mod.get("online_safe") == true,
		"source": str(mod.source_path),
	}

func get_debug_status() -> Dictionary:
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
		"paused": get_tree().paused,
		"uptime": float(Time.get_ticks_msec()) / 1000.0,
	}
	var active_ids: Array = _active.keys()
	active_ids.sort()
	var mod_rows: Array = []
	for mod in mods:
		var id: String = mod.mod_id
		mod_rows.append({
			"id": id, "name": str(mod.mod_name), "version": str(mod.mod_version),
			"active": _active.has(id), "reason": get_mod_reason(id),
			"online_safe": mod.get("online_safe") == true,
			"controls": mod_controls.get(id, []).size(),
		})
	st["loader"] = {
		"api_version": API_VERSION,
		"mods_total": mods.size(),
		"active": active_ids,
		"mods": mod_rows,
		"patches": active_patches.duplicate(),
		"panel_key": get_panel_key_name(),
		"console_key": get_console_key_name(),
		"panic_key": get_panic_key_name(),
		"activity_lines": activity_log.size(),
		"last_seq": _activity_seq,
		"log_counts": get_activity_counts(),
		"selftest": _selftest,
		"console_open": is_console_open(),
		"suspended_actions": _suspended_action_events.size(),
		"hide_hud_parked": _hide_hud_removed.size(),
	}
	var world_ok: bool = Globals.main != null and is_instance_valid(Globals.main) and Globals.main.world != null
	var level = Globals.get_level() if world_ok else null
	var gm = Globals.gamemode
	var phase_txt: String = "-"
	if gm != null and is_instance_valid(gm):
		phase_txt = str(gm.current_phase)
	var local_h = Globals.get_human_by_id(Network.steam_id) if world_ok else null
	st["game"] = {
		"offline": Network.is_offline_lobby,
		"lobby_id": Network.lobby_id,
		"steam_id": Network.steam_id,
		"is_host": Network.is_host,
		"host_id": Network.get_host_member_id(),
		"members": Network.lobby_members.size(),
		"world": world_ok,
		"in_level": level != null,
		"level": (str(level.name) if level != null else ""),
		"phase": phase_txt,
		"local_human": local_h != null,
		"hud_hidden": Globals.hud_hidden,
		"menu_open": menu != null and is_instance_valid(menu) and bool(menu.is_open),
		"console_open": is_console_open(),
	}
	var mn = get_node_or_null("/root/ModNet")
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
	st["events"] = _event_counts.duplicate()
	st["players"] = _collect_player_rows()
	return st

func _collect_player_rows() -> Array:
	var rows: Array = []
	if Globals.main == null or !is_instance_valid(Globals.main) or Globals.main.world == null:
		return rows
	for p in Globals.get_all_players():
		if p == null or !is_instance_valid(p):
			continue
		var pid_v: int = int(p.id)
		var row: Dictionary = {"id": pid_v, "name": str(p.name)}
		if Network.lobby_members.has(pid_v):
			row["display"] = str(Globals.get_displayname_by_id(pid_v))
		if p.avatar != null and is_instance_valid(p.avatar):
			row["avatar"] = str(p.avatar.name)
			var h = Globals.get_human_by_id(pid_v)
			if h != null and is_instance_valid(h):
				row["human"] = true
				row["team"] = int(h.team)
		var dev: String = "none"
		if p.comms_center != null and is_instance_valid(p.comms_center) and p.comms_center.current_comms_device != null:
			dev = str(p.comms_center.current_comms_device.name)
		row["comms"] = dev
		rows.append(row)
	return rows

func _format_player_row(pd: Dictionary) -> String:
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

func format_debug_status(st: Dictionary) -> String:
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
	_status_provider_lines(lines)
	return "\n".join(lines)

func get_debug_status_text() -> String:
	return format_debug_status(get_debug_status())

# ---------------------------------------------------------------- console command runner

func run_console_command(line: String) -> String:
	## Runs one debug-console command. Returns the response text (also logged
	## under CONSOLE). Safe to call from mods/tools.
	var raw: String = line.strip_edges()
	if raw.is_empty():
		return ""
	if !_hooks.is_empty() and _hooks.has("console_input"):
		var cctx: Dictionary = _run_hook_ctx("console_input", {"name": "console_input", "args": [raw], "cancelled": false, "result": null, "mod_id": ""})
		if bool(cctx.get("cancelled", false)):
			var hooked_out: String = str(cctx.result) if cctx.get("result") != null else ""
			if !hooked_out.is_empty():
				log_activity("CONSOLE", "> " + raw, true)
				log_activity("CONSOLE", hooked_out, false)
			return hooked_out
		var edited: Array = cctx.args
		if edited.is_empty() or !(edited[0] is String):
			return ""
		raw = str(edited[0]).strip_edges()
		if raw.is_empty():
			return ""
	var parts: PackedStringArray = raw.split(" ", false)
	var cmd: String = str(parts[0]).to_lower()
	var rest: Array = []
	for i in range(1, parts.size()):
		rest.append(str(parts[i]))
	if cmd != "clear":
		log_activity("CONSOLE", "> " + raw, true)
	var out: String = _exec_console_command(cmd, rest, raw)
	if !out.is_empty():
		log_activity("CONSOLE", out, false)
	return out

func _exec_console_command(cmd: String, rest: Array, raw: String) -> String:
	var modnet = get_node_or_null("/root/ModNet")
	match cmd:
		"help":
			return _console_help_text()
		"status":
			return get_debug_status_text()
		"mods":
			if rest.is_empty():
				return _cmd_mods_list()
			var sub: String = str(rest[0]).to_lower()
			if sub == "on" or sub == "off":
				if rest.size() < 2:
					return "usage: mods on|off <id>"
				return _cmd_mods_toggle(str(rest[1]), sub == "on")
			if sub == "reload":
				if rest.size() < 2 or str(rest[1]).to_lower() == "all":
					reload_mods()
					return "reloaded all mods (%d)" % mods.size()
				var rid: String = str(rest[1])
				if reload_mod(rid):
					return "reloaded mod '%s'" % rid
				return "reload failed for '%s' (unknown mod or no source path)" % rid
			return "usage: mods | mods on|off <id> | mods reload [id|all]"
		"items":
			return _cmd_items(rest, modnet)
		"chars":
			return _cmd_chars(rest)
		"emotes":
			return _cmd_emotes(rest)
		"emote":
			return _cmd_emote(rest)
		"get":
			if rest.is_empty():
				return "usage: get <mod_id> [key]"
			return _cmd_get(str(rest[0]), str(rest[1]) if rest.size() >= 2 else "")
		"set":
			if rest.size() < 3:
				return "usage: set <mod_id> <key> <value>"
			var mod_s: String = str(rest[0])
			var key_s: String = str(rest[1])
			var kpos: int = raw.find(key_s)
			var value_part: String = raw.substr(kpos + key_s.length()).strip_edges() if kpos >= 0 else str(rest[2])
			return _cmd_set(mod_s, key_s, value_part)
		"events":
			if !rest.is_empty() and str(rest[0]).to_lower() == "clear":
				_event_counts.clear()
				return "event counters cleared"
			return "event counters:\n" + _format_event_counts()
		"net":
			return _cmd_net(modnet)
		"patches":
			if active_patches.is_empty():
				return "no autoload patches active"
			var pbits: PackedStringArray = PackedStringArray()
			for k in active_patches.keys():
				pbits.append("/root/%s <- %s" % [str(k), str(active_patches[k])])
			return "\n".join(pbits)
		"log":
			var count: int = 30
			if !rest.is_empty() and str(rest[0]).is_valid_int():
				count = clampi(int(str(rest[0])), 1, ACTIVITY_LIMIT)
			var entries: Array = get_activity_log(count)
			if entries.is_empty():
				return "(activity log is empty)"
			var lout: PackedStringArray = PackedStringArray()
			for e in entries:
				lout.append("%s %-8s %s" % [str(e.get("time", "")), str(e.get("cat", "")), str(e.get("text", ""))])
			return "\n".join(lout)
		"clear":
			clear_activity_log()
			return ""
		"echo":
			var msg: String = raw.substr(4).strip_edges()
			return msg if !msg.is_empty() else "(echo: nothing to echo)"
		"publish":
			if rest.is_empty():
				return "usage: publish <topic> [payload]"
			var topic: String = str(rest[0])
			var tpos: int = raw.find(topic)
			var payload: String = raw.substr(tpos + topic.length()).strip_edges() if tpos >= 0 else ""
			var reached: int = publish(topic, null if payload.is_empty() else payload)
			return "published '%s' -> %d subscriber(s)" % [topic, reached]
		"panic":
			var n: int = trigger_panic()
			return "PANIC: disabled %d mod(s)" % n
		"profiles":
			var names: Array = get_profile_names()
			if names.is_empty():
				return "no profiles saved"
			return "profiles: " + ", ".join(PackedStringArray(names))
		"dump":
			var fname: String = "user://modloader_console_dump.txt"
			if !rest.is_empty():
				fname = "user://modloader_console_dump_%s.txt" % _slug(str(rest[0]))
			var ok: bool = _write_console_dump(fname)
			return ("dumped to %s" % ProjectSettings.globalize_path(fname)) if ok else ("dump failed (could not write %s)" % fname)
	# mod-defined commands (ModBase.register_console_command)
	if _console_commands.has(cmd):
		var cdef: Dictionary = _console_commands[cmd]
		if !_mod_owner_active(str(cdef.get("owner", ""))):
			return "'%s' is unavailable (owning mod '%s' is disabled)" % [cmd, str(cdef.get("owner", ""))]
		var cargs: PackedStringArray = PackedStringArray()
		for a in rest:
			cargs.append(str(a))
		var result = cdef.get("cb", Callable()).call(cargs)
		return str(result) if result != null else ""
	return "unknown command '%s' - type help" % cmd

func _console_help_text() -> String:
	var help_text: String = "commands:\n  help                        this list\n  status                      full debugger status (same as right pane)\n  mods                        list mods (on/off, reason, control count)\n  mods on|off <id>            enable / disable a mod\n  mods reload [id|all]        hot-reload one mod or all from disk\n  items                       list registered custom items (item packs)\n  items spawn <key> [x y z]   spawn a custom item (default: in front of you)\n  items remove <object_id>    remove a spawned item (synced)\n  items validate [key]        check registered item scene + backing files\n  items export <mod_id>       zip a mod pack to user://mod_exports/<mod_id>.zip\n  chars                       list registered custom characters (whole GLB models)\n  chars apply <key>           apply a custom character to your player (synced)\n  chars clear                 restore your vanilla character\n  chars validate [key]        check registered character models + bones\n  get <mod_id> [key]          show stored control values\n  set <mod_id> <key> <value>  set a control value (typed + clamped)\n  events [clear]              event counters / reset them\n  net                         ModNet state summary\n  patches                     active autoload patches\n  log [n]                     last n activity lines (default 30)\n  clear                       clear the activity feed\n  echo <text>                 print text back\n  publish <topic> [payload]   publish on the inter-mod bus\n  panic                       disable every active mod (same as panic key)\n  profiles                    list saved profiles\n  dump [name]                 write status + activity log to user://modloader_console_dump.txt"
	var names: Array = _console_commands.keys()
	if !names.is_empty():
		names.sort()
		help_text += "\nmod commands:"
		for n in names:
			var d: Dictionary = _console_commands[n]
			help_text += "\n  %-27s %s%s" % [str(n), str(d.get("help", "")), "" if _mod_owner_active(str(d.get("owner", ""))) else "  (owner disabled)"]
	return help_text

func _cmd_items(rest: Array, modnet) -> String:
	if rest.is_empty():
		var all_items: Array = get_registered_items()
		if all_items.is_empty():
			return "(no custom items registered)"
		var rows: PackedStringArray = PackedStringArray()
		for it in all_items:
			var sz = it.get("size", Vector3.ZERO)
			rows.append("%s  '%s'  owner=%s  hash=%s  size=%.2fx%.2fx%.2f" % [str(it.get("key", "")), str(it.get("name", "")), str(it.get("owner", "")), str(it.get("hash", "")), float(sz.x), float(sz.y), float(sz.z)])
		return "registered items (%d):\n%s" % [all_items.size(), "\n".join(rows)]
	var sub: String = str(rest[0]).to_lower()
	if sub == "spawn":
		if rest.size() < 2:
			return "usage: items spawn <mod_id:item_id> [x y z]"
		var key: String = str(rest[1])
		var pos: Vector3 = _console_spawn_point()
		if rest.size() >= 5 and str(rest[2]).is_valid_float() and str(rest[3]).is_valid_float() and str(rest[4]).is_valid_float():
			pos = Vector3(float(str(rest[2])), float(str(rest[3])), float(str(rest[4])))
		var oid: String = spawn_mod_item(key, pos, _camera_yaw())
		if oid.is_empty():
			return "could not spawn '%s' (unknown item or refused)" % key
		return "spawned '%s' as '%s' at %s" % [key, oid, str(pos)]
	if sub == "remove":
		if rest.size() < 2:
			return "usage: items remove <object_id>"
		var rid: String = str(rest[1])
		var existed: bool = modnet != null and modnet.has_method("get_synced_object") and modnet.get_synced_object(rid) != null
		remove_mod_item(rid)
		return ("removed '%s'" % rid) if existed else ("no spawned object '%s'" % rid)
	if sub == "validate":
		var keys: Array = []
		if rest.size() >= 2:
			keys.append(str(rest[1]))
		else:
			for it in get_registered_items():
				keys.append(str(it.get("key", "")))
		if keys.is_empty():
			return "(no custom items registered)"
		var lines: PackedStringArray = PackedStringArray()
		var bad: int = 0
		for k in keys:
			var v: Dictionary = validate_mod_item(str(k))
			if bool(v.get("ok", false)):
				lines.append("OK   %s  hash=%s" % [str(k), str(v.get("hash", ""))])
			else:
				bad += 1
				lines.append("FAIL %s  %s" % [str(k), ", ".join(PackedStringArray(v.get("problems", [])))])
		return "validated %d item(s), %d failed:\n%s" % [keys.size(), bad, "\n".join(lines)]
	if sub == "export":
		if rest.size() < 2:
			return "usage: items export <mod_id> [dest.zip]"
		var res: Dictionary = export_mod_pack(str(rest[1]), str(rest[2]) if rest.size() >= 3 else "")
		if !bool(res.get("ok", false)):
			return "export failed: %s" % str(res.get("error", "unknown error"))
		return "exported %d file(s) to %s (%s)" % [int(res.get("files", 0)), str(res.get("path", "")), ProjectSettings.globalize_path(str(res.get("path", "")))]
	return "usage: items | items spawn <key> [x y z] | items remove <object_id> | items validate [key] | items export <mod_id> [dest.zip]"

func _cmd_chars(rest: Array) -> String:
	if rest.is_empty():
		var all_chars: Array = get_registered_characters()
		if all_chars.is_empty():
			return "(no custom characters registered)"
		var active_key: String = get_active_character_key()
		var rows: PackedStringArray = PackedStringArray()
		for ch in all_chars:
			var sz = ch.get("size", Vector3.ZERO)
			rows.append("%s%s  '%s'  owner=%s  mode=%s  bone=%s  hash=%s  size=%.2fx%.2fx%.2f" % ["* " if str(ch.get("key", "")) == active_key else "  ", str(ch.get("key", "")), str(ch.get("name", "")), str(ch.get("owner", "")), str(ch.get("mode", "")), str(ch.get("attach_bone", "")), str(ch.get("hash", "")), float(sz.x), float(sz.y), float(sz.z)])
		return "registered characters (%d, * = active):\n%s" % [all_chars.size(), "\n".join(rows)]
	var sub: String = str(rest[0]).to_lower()
	if sub == "validate":
		var keys: Array = []
		if rest.size() >= 2:
			keys.append(str(rest[1]))
		else:
			for ch in get_registered_characters():
				keys.append(str(ch.get("key", "")))
		if keys.is_empty():
			return "(no custom characters registered)"
		var lines: PackedStringArray = PackedStringArray()
		var bad: int = 0
		for k in keys:
			var v: Dictionary = validate_mod_character(str(k))
			if bool(v.get("ok", false)):
				lines.append("OK   %s  hash=%s" % [str(k), str(v.get("hash", ""))])
			else:
				bad += 1
				lines.append("FAIL %s  %s" % [str(k), ", ".join(PackedStringArray(v.get("problems", [])))])
		return "validated %d character(s), %d failed:\n%s" % [keys.size(), bad, "\n".join(lines)]
	if sub == "apply":
		if rest.size() < 2:
			return "usage: chars apply <mod_id:char_id>"
		var key: String = str(rest[1])
		if apply_character(key, true):
			return "applied character '%s'" % key
		return "could not apply '%s' (unknown character or refused)" % key
	if sub == "clear":
		clear_character(true)
		return "character cleared"
	return "usage: chars | chars apply <key> | chars clear | chars validate [key]"

func _cmd_emotes(rest: Array) -> String:
	if rest.is_empty():
		var all_e: Array = get_registered_emotes()
		if all_e.is_empty():
			return "(no emotes registered)"
		var active_e: String = get_active_emote_key()
		var rows_e: PackedStringArray = PackedStringArray()
		for em in all_e:
			rows_e.append("%s%s  '%s'  owner=%s  clip=%s  len=%.1fs  hash=%s" % ["* " if str(em.get("key", "")) == active_e else "  ", str(em.get("key", "")), str(em.get("name", "")), str(em.get("owner", "")), str(em.get("clip", "")), float(em.get("length", 0.0)), str(em.get("hash", ""))])
		return "registered emotes (%d, * = active):\n%s" % [all_e.size(), "\n".join(rows_e)]
	var sub_e: String = str(rest[0]).to_lower()
	if sub_e == "validate":
		var ekeys: Array = []
		if rest.size() >= 2:
			ekeys.append(str(rest[1]))
		else:
			for em in get_registered_emotes():
				ekeys.append(str(em.get("key", "")))
		if ekeys.is_empty():
			return "(no emotes registered)"
		var elines: PackedStringArray = PackedStringArray()
		var ebad: int = 0
		for k in ekeys:
			var ev: Dictionary = validate_mod_emote(str(k))
			if bool(ev.get("ok", false)):
				elines.append("OK   %s  hash=%s" % [str(k), str(ev.get("hash", ""))])
			else:
				ebad += 1
				elines.append("FAIL %s  %s" % [str(k), ", ".join(PackedStringArray(ev.get("problems", [])))])
		return "validated %d emote(s), %d failed:\n%s" % [ekeys.size(), ebad, "\n".join(elines)]
	if sub_e == "play":
		if rest.size() < 2:
			return "usage: emotes play <key>"
		var epkey: String = _resolve_emote_key(str(rest[1]))
		if play_emote(epkey, true):
			return "playing emote '%s'" % epkey
		return "could not play '%s' (unknown emote or no live character)" % str(rest[1])
	if sub_e == "stop":
		stop_emote(true)
		return "emote stopped"
	return "usage: emotes | emotes play <key> | emotes stop | emotes validate [key]"

func _resolve_emote_key(raw_key: String) -> String:
	## Exact registry key, or a short emote id / name matching one registered emote.
	if MOD_EMOTES.has_key(raw_key):
		return raw_key
	var low: String = raw_key.to_lower()
	for em in get_registered_emotes():
		if str(em.get("emote_id", "")).to_lower() == low or str(em.get("name", "")).to_lower() == low:
			return str(em.get("key", ""))
	return raw_key

func _cmd_emote(rest: Array) -> String:
	if rest.is_empty():
		return _cmd_emotes([])
	var first: String = str(rest[0]).to_lower()
	if first == "stop":
		stop_emote(true)
		return "emote stopped"
	if first == "play" and rest.size() >= 2:
		return _cmd_emotes(["play", str(rest[1])])
	var ekey: String = _resolve_emote_key(str(rest[0]))
	if play_emote(ekey, true):
		return "playing emote '%s'" % ekey
	return "could not play '%s' (unknown emote or no live character)" % str(rest[0])

func _camera_yaw() -> float:
	var cam: Camera3D = get_viewport().get_camera_3d() if is_inside_tree() else null
	return cam.global_rotation.y if cam != null and is_instance_valid(cam) else 0.0

func _console_spawn_point() -> Vector3:
	var in_world: bool = Globals.main != null and is_instance_valid(Globals.main) and Globals.main.world != null
	if in_world:
		var human = Globals.get_human_by_id(Network.steam_id)
		if human != null and is_instance_valid(human):
			return human.global_position + Vector3(0.0, 1.1, 0.0) - human.global_transform.basis.z * 1.3
		var player = Globals.get_player_by_id(Network.steam_id)
		if player != null and player.camera != null and is_instance_valid(player.camera):
			return player.camera.global_position - player.camera.global_transform.basis.z * 1.4
	return Vector3.ZERO

func _cmd_mods_list() -> String:
	if mods.is_empty():
		return "(no mods loaded)"
	var lines: PackedStringArray = PackedStringArray()
	for mod in mods:
		var id: String = mod.mod_id
		var state: String = "ON " if _active.has(id) else "off"
		var reason: String = get_mod_reason(id)
		var ctrl_n: int = mod_controls.get(id, []).size()
		var line: String = "[%s] %s v%s (%s) controls=%d" % [state, id, str(mod.mod_version), str(mod.mod_name), ctrl_n]
		if !reason.is_empty():
			line += "  reason: " + reason
		lines.append(line)
	return "\n".join(lines)

func _cmd_mods_toggle(id: String, want: bool) -> String:
	if get_mod(id) == null:
		return "unknown mod '%s'" % id
	if want and _active.has(id):
		return "'%s' is already enabled" % id
	if !want and !_active.has(id):
		return "'%s' is already disabled" % id
	set_mod_enabled(id, want)
	if want and !_active.has(id):
		return "could not enable '%s': %s" % [id, get_mod_reason(id)]
	return "'%s' %s" % [id, "enabled" if _active.has(id) else "disabled"]

func _cmd_get(mod_id: String, key: String) -> String:
	var mod = get_mod(mod_id)
	if mod == null:
		return "unknown mod '%s'" % mod_id
	var state: Dictionary = mod_states.get(mod_id, {})
	if !key.is_empty():
		var def: Dictionary = find_control_def(mod_id, key)
		if def.is_empty():
			return "no control '%s' on '%s'" % [key, mod_id]
		var val = state.get(key, def.get("default"))
		return "%s.%s = %s (type=%s default=%s)" % [mod_id, key, _compact_value(val), str(def.get("type", "?")), _compact_value(def.get("default"))]
	var lines: PackedStringArray = PackedStringArray()
	lines.append("%s v%s (%s) active=%s" % [mod_id, str(mod.mod_version), str(mod.mod_name), str(_active.has(mod_id))])
	for def2 in mod_controls.get(mod_id, []):
		var d: Dictionary = def2
		var k: String = str(d.get("key", ""))
		var t: String = str(d.get("type", ""))
		if t == "button":
			lines.append("  [button] %s" % str(d.get("label", k)))
		elif t in CONTROL_VALUE_TYPES:
			lines.append("  %s = %s (default %s, type %s)" % [k, _compact_value(state.get(k, d.get("default"))), _compact_value(d.get("default")), t])
	var settings: Dictionary = mod_settings.get(mod_id, {})
	for sk in settings.keys():
		lines.append("  setting %s = %s" % [str(sk), _compact_value(settings[sk])])
	return "\n".join(lines)

func _cmd_set(mod_id: String, key: String, raw_value: String) -> String:
	var mod = get_mod(mod_id)
	if mod == null:
		return "unknown mod '%s'" % mod_id
	var def: Dictionary = find_control_def(mod_id, key)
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
	elif type == "text":
		value = raw
	set_value(mod_id, key, value)
	var stored = mod_states.get(mod_id, {}).get(key, value)
	return "%s.%s = %s" % [mod_id, key, _compact_value(stored)]

func _format_event_counts() -> String:
	if _event_counts.is_empty():
		return "(no events emitted yet)"
	var keys: Array = _event_counts.keys()
	keys.sort()
	var bits: PackedStringArray = PackedStringArray()
	for k in keys:
		bits.append("%s x%d" % [str(k), int(_event_counts[k])])
	return "\n".join(bits)

func _cmd_net(modnet) -> String:
	if modnet == null:
		return "ModNet autoload not present"
	var lines: PackedStringArray = PackedStringArray()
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
		var cbits: PackedStringArray = PackedStringArray()
		for ck in ckeys:
			cbits.append(str(ck))
		lines.append("commands: " + ", ".join(cbits))
	var chans = modnet.get("_channels")
	if chans is Dictionary and !chans.is_empty():
		var kbits: PackedStringArray = PackedStringArray()
		for ck in chans.keys():
			kbits.append(str(ck))
		lines.append("channels: " + ", ".join(kbits))
	var prov = modnet.get("_snapshot_providers")
	var cons = modnet.get("_snapshot_consumers")
	var seen = modnet.get("_seen_order")
	var rejected = modnet.get("_rejected_commands")
	lines.append("snapshots: %d provider(s), %d consumer key(s)" % [prov.size() if prov is Dictionary else 0, cons.size() if cons is Dictionary else 0])
	lines.append("seen messages: %d | rejected commands: %d" % [seen.size() if seen is Array else 0, int(rejected) if rejected != null else 0])
	return "\n".join(lines)

func _write_console_dump(path: String) -> bool:
	var f: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_line("ModLoader console dump - %s" % Time.get_datetime_string_from_system())
	f.store_line("")
	f.store_line(get_debug_status_text())
	f.store_line("")
	f.store_line("RECENT ACTIVITY (%d line(s))" % activity_log.size())
	for entry in activity_log:
		f.store_line("%s %-8s %s" % [str(entry.get("time", "")), str(entry.get("cat", "")), str(entry.get("text", ""))])
	f.close()
	return true

# ---------------------------------------------------------------- API 8: hooks, ticks, engine access

const HOOK_LIMIT_PER_OWNER: int = 64
const HOOK_NAME_MAX: int = 64
var _hooks: Dictionary = {}          # hook name -> Array of {owner, cb, priority, seq}
var _hook_seq: int = 0
var _engine_nodes: Dictionary = {}   # owner_id -> Array of Node added via add_engine_node

static func _hook_before(a: Dictionary, b: Dictionary) -> bool:
	if int(a.priority) != int(b.priority):
		return int(a.priority) > int(b.priority)
	return int(a.seq) < int(b.seq)

func _valid_hook_name(hook_name: String) -> bool:
	if hook_name.is_empty() or hook_name.length() > HOOK_NAME_MAX:
		return false
	for ch in hook_name:
		var ok: bool = (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-" or ch == ":" or ch == "." or ch == "/"
		if !ok:
			return false
	return true

func _live_hooks(hook_name: String) -> Array:
	# A scene change can free a callback target while the owning mod stays enabled.
	var list: Array = _hooks.get(hook_name, [])
	for i in range(list.size() - 1, -1, -1):
		var cb: Callable = list[i].cb
		if !cb.is_valid():
			list.remove_at(i)
	if list.is_empty():
		_hooks.erase(hook_name)
	return list

func _sample(owner: String, kind: String, started: int) -> void:
	var elapsed := Time.get_ticks_usec() - started
	if !_costs.has(owner): _costs[owner] = {}
	var bucket: Dictionary = _costs[owner].get(kind, {"calls": 0, "total_us": 0, "max_us": 0})
	bucket.calls += 1
	bucket.total_us += elapsed
	bucket.max_us = maxi(bucket.max_us, elapsed)
	_costs[owner][kind] = bucket

func _sample_hook(owner: String, hook: String, usec: int) -> void:
	var key := owner + " / " + hook
	if !_hook_timings.has(key):
		if _hook_timings.size() >= 512:
			return
		_hook_timings[key] = {"calls": 0, "total": 0, "peak": 0}
	var row: Dictionary = _hook_timings[key]
	row.calls += 1
	row.total += usec
	row.peak = maxi(row.peak, usec)

func get_core_profile(owner: String = "") -> Dictionary:
	var costs: Dictionary = _costs if owner.is_empty() else _costs.get(owner, {})
	var mn := get_node_or_null("/root/ModNet")
	return {"callbacks": costs.duplicate(true), "network": mn.get_network_usage(owner) if mn != null else {}}

func get_hook_diagnostics(hook_name: String) -> Dictionary:
	var entries := []
	var owners := {}
	var priorities := {}
	var ties := []
	for h in _live_hooks(hook_name):
		entries.append({"owner": h.owner, "priority": h.priority, "sequence": h.seq, "overrides": h.get("overrides", 0), "cancellations": h.get("cancellations", 0)})
		owners[h.owner] = true
		if priorities.get(h.priority, h.owner) != h.owner and !ties.has(h.priority): ties.append(h.priority)
		priorities[h.priority] = h.owner
	return {"handlers": entries, "multiple_owners": owners.size() > 1, "shared_priorities": ties}

func register_hook(owner: String, hook_name: String, callback: Callable, priority: int = 0) -> bool:
	## API 8 hook bus. Registers callback(ctx: Dictionary) for hook_name. ctx carries
	## name, args (Array, mutable), result, cancelled (bool) and mod_id. Higher priority runs
	## first; equal priority runs in registration order. Setting ctx.cancelled = true stops
	## the remaining handlers (and, for "event:<name>" hooks, suppresses the event).
	## Hooks owned by a mod are dropped automatically when it is disabled or reloaded.
	if !_valid_hook_name(hook_name) or !callback.is_valid():
		return false
	if !_mod_owner_active(owner):
		return false
	var list: Array = _live_hooks(hook_name)
	if !_hooks.has(hook_name):
		_hooks[hook_name] = list
	var owned: int = 0
	for h in list:
		if str(h.get("owner", "")) == owner:
			owned += 1
	if owned >= HOOK_LIMIT_PER_OWNER:
		log_activity("WARN", "hook '%s' refused for %s (limit %d)" % [hook_name, owner, HOOK_LIMIT_PER_OWNER], false)
		return false
	_hook_seq += 1
	list.append({"owner": owner, "cb": callback, "priority": priority, "seq": _hook_seq})
	list.sort_custom(_hook_before)
	return true

func unregister_hook(owner: String, hook_name: String, callback: Callable) -> bool:
	var list: Array = _hooks.get(hook_name, [])
	for i in range(list.size() - 1, -1, -1):
		var h: Dictionary = list[i]
		if str(h.get("owner", "")) == owner and h.get("cb", Callable()) == callback:
			h["removed"] = true
			list.remove_at(i)
			if list.is_empty():
				_hooks.erase(hook_name)
			return true
	return false

func clear_hooks(owner: String = "") -> int:
	## Drops every hook owned by `owner` (all hooks when empty). Returns the count removed.
	var removed: int = 0
	for hook_name in _hooks.keys():
		var list: Array = _hooks[hook_name]
		for i in range(list.size() - 1, -1, -1):
			if owner.is_empty() or str(list[i].get("owner", "")) == owner:
				list[i]["removed"] = true
				list.remove_at(i)
				removed += 1
		if list.is_empty():
			_hooks.erase(hook_name)
	return removed

func get_hook_names() -> Array:
	var names: Array = []
	for hn in _hooks.keys():
		if !_live_hooks(hn).is_empty():
			names.append(hn)
	names.sort()
	return names

func get_hook_count(hook_name: String = "") -> int:
	if !hook_name.is_empty():
		return _live_hooks(hook_name).size()
	var total: int = 0
	for hn in _hooks.keys():
		total += _live_hooks(hn).size()
	return total

func run_hook(hook_name: String, args: Array = [], ctx: Dictionary = {}) -> Dictionary:
	## Fires hook_name with a fresh context and returns it: {name, args, result, cancelled, mod_id}.
	var c: Dictionary = ctx.duplicate(true) if !ctx.is_empty() else {}
	c["name"] = hook_name
	c["mod_id"] = ""
	if !(c.get("args") is Array):
		c["args"] = args.duplicate()
	if !c.has("result"):
		c["result"] = null
	if !c.has("cancelled"):
		c["cancelled"] = false
	return _run_hook_ctx(hook_name, c)

func _run_hook_ctx(hook_name: String, ctx: Dictionary) -> Dictionary:
	var list: Array = _hooks.get(hook_name, [])
	if list.is_empty() or bool(ctx.get("cancelled", false)):
		return ctx
	# Snapshot membership, but share each entry so unregister/clear take effect immediately.
	var prune: bool = false
	for h in list.duplicate():
		if h.get("removed", false) or !_mod_owner_active(h.owner):
			continue
		var cb: Callable = h.get("cb", Callable())
		if !cb.is_valid():
			prune = true
			continue
		var previous_args: Array = ctx.args
		ctx["mod_id"] = str(h.get("owner", ""))
		var started := Time.get_ticks_usec()
		var prior_result = ctx.get("result")
		var ret = cb.call(ctx)
		_sample(h.owner, "hook", started)
		_sample_hook(h.owner, hook_name, Time.get_ticks_usec() - started)
		if ret is Dictionary:
			var r: Dictionary = ret
			if r.get("args") is Array:
				ctx["args"] = r["args"]
			if r.has("result"):
				ctx["result"] = r["result"]
			if r.has("cancelled"):
				ctx["cancelled"] = bool(r["cancelled"])
		if !(ctx.get("args") is Array):
			ctx["args"] = previous_args
		ctx["name"] = hook_name
		if !is_same(prior_result, ctx.get("result")): h["overrides"] = h.get("overrides", 0) + 1
		if bool(ctx.get("cancelled", false)):
			h["cancellations"] = h.get("cancellations", 0) + 1
			break
	if prune:
		_live_hooks(hook_name)
	ctx["mod_id"] = ""
	return ctx

func _tick_mods(delta: float, physics: bool) -> void:
	if mods.is_empty():
		return
	# A callback may reload a mod, which replaces its instance and reorders mods.
	for mod in mods.duplicate():
		if !is_instance_valid(mod) or mod.is_queued_for_deletion() or !_active.has(mod.mod_id):
			continue
		if physics:
			if mod.has_method("_on_physics_tick"):
				var sample_start := Time.get_ticks_usec()
				mod._on_physics_tick(delta)
				_sample(mod.mod_id, "physics", sample_start)
		elif mod.has_method("_on_tick"):
			var sample_start := Time.get_ticks_usec()
			mod._on_tick(delta)
			_sample(mod.mod_id, "tick", sample_start)

func add_engine_node(owner: String, node: Node, parent: Node = null, node_name: String = "") -> Node:
	## API 8: adds a node you created to the live scene tree. parent defaults to the current
	## scene (or the ModLoader autoload when no scene is active). Nodes owned by a mod are
	## freed automatically when it is disabled or reloaded. Returns the node (null if refused).
	if !is_instance_valid(node) or !_active.has(owner) or node.is_queued_for_deletion():
		return null
	# Never take ownership of a live game node. Disable/reload would free it.
	if node.get_parent() != null or node.is_inside_tree():
		return null
	if parent == null:
		var t: SceneTree = get_tree()
		var scene: Node = t.current_scene if t != null else null
		parent = scene if scene != null and is_instance_valid(scene) else self
	if !is_instance_valid(parent) or !parent.is_inside_tree() or parent.is_queued_for_deletion():
		return null
	for tracked in _engine_nodes.values():
		if tracked.has(node):
			return null
	if !node_name.is_empty():
		node.name = node_name
	parent.add_child(node)
	if !is_instance_valid(node) or node.get_parent() != parent or node.is_queued_for_deletion():
		return null
	if !_active.has(owner): # _ready may have disabled the mod.
		node.queue_free()
		return null
	var list: Array = get_engine_nodes(owner)
	list.append(node)
	_engine_nodes[owner] = list
	return node

func get_engine_nodes(owner: String) -> Array:
	var out: Array = []
	for n in _engine_nodes.get(owner, []):
		if n != null and is_instance_valid(n):
			out.append(n)
	return out

func _cleanup_engine_nodes(owner: String) -> void:
	var list: Array = _engine_nodes.get(owner, [])
	_engine_nodes.erase(owner)
	for n in list:
		if n != null and is_instance_valid(n):
			var node: Node = n
			if node.get_parent() != null:
				node.get_parent().remove_child(node)
			node.queue_free()

# ---------------------------------------------------------------- API 5: timers, keys, mod extensions

func get_peer_diagnostics() -> Array:
	var net = get_node_or_null("/root/ModNet")
	var rows := []
	if net != null:
		var signatures: Dictionary = _peer_diagnostics.signatures(self)
		for peer in net.get_peer_list():
			var row := _peer_diagnostics.compare(peer, signatures)
			row.id = str(peer.id)
			row.synced = peer.get("synced", false)
			row.name = str(Globals.get_displayname_by_id(peer.id)) if Network.lobby_members.has(peer.id) else row.id
			rows.append(row)
	return rows

func get_hook_timings() -> Dictionary:
	return _hook_timings.duplicate(true)

func update_mod_settings(owner: String, changes: Dictionary) -> bool:
	if get_mod(owner) == null or changes.is_empty() or changes.size() > 128:
		return false
	for key in changes:
		if !(key is String) or key.strip_edges().is_empty() or key.length() > 128:
			return false
	var next: Dictionary = mod_settings.get(owner, {}).duplicate(true)
	next.merge(changes.duplicate(true), true)
	mod_settings[owner] = next
	_save_config()
	return true

func set_local_expression(shape: String, weight: float) -> bool:
	return MOD_CHARACTERS.set_local_expression(shape, weight)

func get_api_version() -> int:
	return API_VERSION

func get_public_api() -> Dictionary:
	## Method names every ModLoader build of this API level must keep. The self-test
	## fails if one disappears, so the public surface cannot break by accident.
	return PUBLIC_API.duplicate(true)

func get_event_names() -> Array:
	return EVENTS.duplicate()

func add_mod_timer(mod_id: String, delay: float, callback: Callable, repeat: bool, key: String = "") -> int:
	## Loader-managed timer: callback() runs after `delay` seconds (or every `delay`
	## seconds when repeat) while the mod is enabled. Timers are dropped when the mod
	## is disabled or reloaded; a non-empty `key` replaces the previous timer with that
	## key, so re-registering on enable is safe. Returns the timer id (0 = refused).
	if !callback.is_valid() or delay <= 0.0 or !is_finite(delay):
		return 0
	var list: Array = _mod_timers.get(mod_id, [])
	if !_mod_timers.has(mod_id):
		_mod_timers[mod_id] = list
	if !key.is_empty():
		for i in range(list.size() - 1, -1, -1):
			if str(list[i].get("key", "")) == key:
				list.remove_at(i)
	if list.size() >= MOD_TIMER_LIMIT:
		return 0
	_timer_seq += 1
	var step: float = maxf(delay, 0.01)
	list.append({"id": _timer_seq, "delay": step, "due": Time.get_ticks_msec() + int(step * 1000.0), "repeat": repeat, "cb": callback, "key": key})
	return _timer_seq

func cancel_mod_timer(mod_id: String, id: int) -> void:
	if !_mod_timers.has(mod_id):
		return
	var list: Array = _mod_timers[mod_id]
	for i in range(list.size() - 1, -1, -1):
		if int(list[i].get("id", 0)) == id:
			list.remove_at(i)

func cancel_mod_timers(mod_id: String, key: String = "") -> void:
	if !_mod_timers.has(mod_id):
		return
	if key.is_empty():
		_mod_timers.erase(mod_id)
		return
	var list: Array = _mod_timers[mod_id]
	for i in range(list.size() - 1, -1, -1):
		if str(list[i].get("key", "")) == key:
			list.remove_at(i)

func get_mod_timers(mod_id: String) -> Array:
	return _mod_timers.get(mod_id, []).duplicate(true)

func _tick_timers() -> void:
	if _mod_timers.is_empty():
		return
	var now: int = Time.get_ticks_msec()
	for mod_id in _mod_timers.keys():
		if !_active.has(mod_id):
			continue
		var list: Array = _mod_timers.get(mod_id, [])
		var i: int = 0
		while i < list.size():
			var t: Dictionary = list[i]
			if now < int(t.get("due", 0)):
				i += 1
				continue
			var cb: Callable = t.get("cb", Callable())
			var repeating: bool = bool(t.get("repeat", false))
			if repeating:
				t["due"] = now + int(float(t.get("delay", 1.0)) * 1000.0)
			else:
				list.remove_at(i)
			if cb.is_valid():
				var sample_start := Time.get_ticks_usec()
				cb.call()
				_sample(mod_id, "timer", sample_start)
			# the callback may have replaced or cleared this mod's timer list
			if not is_same(_mod_timers.get(mod_id), list):
				break
			if repeating:
				i += 1

func _keycode_of(event: InputEventKey) -> int:
	return int(event.keycode) if int(event.keycode) != KEY_NONE else int(event.physical_keycode)

func _track_key_event(event: InputEvent) -> void:
	## Fed from the input relay, which sees every key event before the game.
	if !(event is InputEventKey) or event.echo:
		return
	var kc: int = _keycode_of(event)
	if kc <= KEY_NONE:
		return
	if event.pressed:
		_keys_down[kc] = true
		_keys_pressed[kc] = Engine.get_process_frames()
	else:
		_keys_down.erase(kc)
		_keys_released[kc] = Engine.get_process_frames()

func is_key_down(keycode: int) -> bool:
	## True while the key is held (tracked by the loader, independent of InputMap actions).
	return _keys_down.has(int(keycode))

func was_key_pressed(keycode: int) -> bool:
	## True during the process frame in which the key went down (edge, non-echo).
	return int(_keys_pressed.get(int(keycode), -1)) == Engine.get_process_frames()

func was_key_released(keycode: int) -> bool:
	## True during the process frame in which the key went up (edge).
	return int(_keys_released.get(int(keycode), -1)) == Engine.get_process_frames()

func is_typing() -> bool:
	## True while a LineEdit / TextEdit has keyboard focus (chat, console, text fields).
	var vp: Viewport = get_viewport()
	if vp == null:
		return false
	var focus: Control = vp.gui_get_focus_owner()
	return focus is LineEdit or focus is TextEdit

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		# Godot clears its own key state on focus loss without sending release events
		_keys_down.clear()

func _dispatch_hotkeys(event: InputEvent) -> bool:
	## Keybind controls registered with ModBase.add_hotkey() are dispatched here, from
	## the input relay, so mods need no _input() boilerplate. Returns true if any fired.
	if !(event is InputEventKey) or !event.pressed or event.echo:
		return false
	if capturing_key or is_console_open():
		return false
	var kc: int = _keycode_of(event)
	var typing: bool = is_typing()
	var fired: bool = false
	for mod in mods:
		if !_active.has(mod.mod_id):
			continue
		if mod.has_method("_dispatch_hotkeys") and mod._dispatch_hotkeys(event, kc, typing):
			fired = true
	return fired

func _emit_mod_state_event(event_name: String, mod_id: String) -> void:
	## mod_enabled / mod_disabled reach every OTHER active mod (never the mod itself).
	_event_counts[event_name] = int(_event_counts.get(event_name, 0)) + 1
	log_activity("EVENT", "%s(%s)" % [event_name, mod_id], false)
	for mod in mods:
		if mod.mod_id == mod_id or !_active.has(mod.mod_id):
			continue
		if mod.has_method("_dispatch_event"):
			var sample_start := Time.get_ticks_usec()
			mod._dispatch_event(event_name, [mod_id])
			_sample(mod.mod_id, "event", sample_start)

func _mod_owner_active(owner: String) -> bool:
	return owner.is_empty() or _active.has(owner)

func _is_console_command_name(s: String) -> bool:
	if s.is_empty() or s.length() > 32:
		return false
	for ch in s:
		var ok: bool = (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") or ch == "_" or ch == "." or ch == ":" or ch == "-"
		if !ok:
			return false
	return true

func register_console_command(name: String, callback: Callable, help_text: String = "", owner: String = "") -> bool:
	## Lets a mod add its own debug-console command: callback(args: PackedStringArray)
	## -> String. Listed by `help`, refused for built-in names and for names owned by
	## another mod; dropped with the owning mod (disable / reload).
	var cmd: String = str(name).to_lower().strip_edges()
	if !_is_console_command_name(cmd) or BUILTIN_CONSOLE_COMMANDS.has(cmd) or !callback.is_valid():
		log_activity("WARN", "console command refused: '%s'" % str(name), false)
		return false
	if _console_commands.has(cmd) and str(_console_commands[cmd].get("owner", "")) != owner:
		log_activity("WARN", "console command '%s' refused: owned by '%s'" % [cmd, str(_console_commands[cmd].get("owner", ""))], false)
		return false
	_console_commands[cmd] = {"cb": callback, "help": str(help_text), "owner": owner}
	log_activity("CONSOLE", "command registered: %s (owner '%s')" % [cmd, owner], false)
	return true

func unregister_console_command(name: String, owner: String = "__any__") -> void:
	var cmd: String = str(name).to_lower().strip_edges()
	if !_console_commands.has(cmd):
		return
	if owner != "__any__" and str(_console_commands[cmd].get("owner", "")) != owner:
		return
	_console_commands.erase(cmd)

func get_console_commands() -> Array:
	var out: Array = []
	var names: Array = _console_commands.keys()
	names.sort()
	for n in names:
		var d: Dictionary = _console_commands[n]
		out.append({"name": str(n), "help": str(d.get("help", "")), "owner": str(d.get("owner", "")), "active": _mod_owner_active(str(d.get("owner", "")))})
	return out

func register_status_provider(title: String, callback: Callable, owner: String = "") -> bool:
	## Adds a section to the console status pane: callback() -> String (may be several
	## lines), refreshed with the pane. Dropped with the owning mod.
	if !callback.is_valid():
		return false
	var t: String = str(title).strip_edges().left(40)
	if t.is_empty():
		t = "STATUS"
	for p in _status_providers:
		if str(p.get("owner", "")) == owner and str(p.get("title", "")) == t:
			p["cb"] = callback
			return true
	_status_providers.append({"title": t, "cb": callback, "owner": owner})
	return true

func unregister_status_providers(owner: String) -> void:
	for i in range(_status_providers.size() - 1, -1, -1):
		if str(_status_providers[i].get("owner", "")) == owner:
			_status_providers.remove_at(i)

func _status_provider_lines(lines: PackedStringArray) -> void:
	if _status_providers.is_empty() or _in_status_format:
		return
	_in_status_format = true
	for p in _status_providers:
		if !_mod_owner_active(str(p.get("owner", ""))):
			continue
		var cb: Callable = p.get("cb", Callable())
		if !cb.is_valid():
			continue
		var body: String = str(cb.call()).replace("\r", "").strip_edges()
		if body.length() > STATUS_PROVIDER_LIMIT:
			body = body.left(STATUS_PROVIDER_LIMIT) + "\n... (truncated)"
		lines.append("")
		lines.append(str(p.get("title", "STATUS")).to_upper())
		for line in body.split("\n"):
			lines.append(line)
	_in_status_format = false

func _connect_signal(node: Node, signal_name: String, callback: Callable) -> void:
	if node == null or !is_instance_valid(node) or !node.has_signal(signal_name):
		return
	if !node.is_connected(signal_name, callback):
		node.connect(signal_name, callback)

func _connect_game_signals() -> void:
	## Read-only bridge from the game's own autoload signals to loader events. Listening
	## only: nothing here calls Network.send / RPC_* or writes game state.
	_connect_signal(Signalbuffer, "player_spawned", func(player): emit_event("player_spawned", [player]))
	_connect_signal(Signalbuffer, "player_removed", func(id): emit_event("player_removed", [id]))
	_connect_signal(Signalbuffer, "player_banned", func(id): emit_event("player_banned", [id]))
	_connect_signal(Signalbuffer, "player_became_spectator", func(id): emit_event("player_became_spectator", [id]))
	_connect_signal(Signalbuffer, "human_spawned", func(human): emit_event("human_spawned_any", [human]))
	_connect_signal(Signalbuffer, "human_killed", func(human): emit_event("human_killed", [human]))
	_connect_signal(Signalbuffer, "human_removed", func(id): emit_event("human_removed_any", [id]))
	_connect_signal(Signalbuffer, "human_arrested", func(human): emit_event("human_arrested", [human]))
	_connect_signal(Signalbuffer, "update_settings", func(): emit_event("settings_changed", []))
	_connect_signal(Signalbuffer, "update_avatar_preferences", func(): emit_event("avatar_prefs_changed", []))
	_connect_signal(Signalbuffer, "update_level_load_progress", func(value): _on_level_load_progress(value))
	_connect_signal(Signalbuffer, "show_buy_menu", func(): emit_event("buy_menu_requested", []))
	_connect_signal(Signalbuffer, "vip_phone_answered", func(phone): emit_event("vip_phone_answered", [phone]))
	_connect_signal(Network, "entered_gamespace", func(): emit_event("gamespace_entered", []))
	_connect_signal(Network, "exited_gamespace", func(): emit_event("gamespace_exited", []))
	_connect_signal(Network, "lobby_members_updated", func(members): emit_event("lobby_members_changed", [members]))

func _on_level_load_progress(value: float) -> void:
	# quantised to 10 % steps so a level load cannot flood the feed
	var pct: int = clampi(int(float(value) * 10.0), 0, 10)
	if pct != _last_load_pct:
		_last_load_pct = pct
		emit_event("level_load_progress", [float(value)])

func _attach_gamemode_signals(gm) -> void:
	if _gamemode_node != null and not is_instance_valid(_gamemode_node):
		_gamemode_node = null
	if gm == _gamemode_node:
		return
	if _gamemode_node != null and is_instance_valid(_gamemode_node):
		if _gamemode_node.is_connected("team_defeated", _on_gamemode_team_defeated):
			_gamemode_node.disconnect("team_defeated", _on_gamemode_team_defeated)
		if _gamemode_node.is_connected("all_hostages_killed", _on_gamemode_all_hostages_killed):
			_gamemode_node.disconnect("all_hostages_killed", _on_gamemode_all_hostages_killed)
	_gamemode_node = gm if (gm is Node and is_instance_valid(gm)) else null
	if _gamemode_node == null:
		return
	_connect_signal(_gamemode_node, "team_defeated", _on_gamemode_team_defeated)
	_connect_signal(_gamemode_node, "all_hostages_killed", _on_gamemode_all_hostages_killed)

func _on_gamemode_team_defeated(team: int) -> void:
	emit_event("team_defeated", [team])

func _on_gamemode_all_hostages_killed() -> void:
	emit_event("all_hostages_killed", [])

const HUMAN_SIGNALS: Dictionary = {"item_picked_up": "_on_local_item_picked_up", "state_changed": "_on_local_state_changed", "ragdoll_toggled": "_on_local_ragdoll_toggled"}

func _attach_local_human_signals(human) -> void:
	if _local_human_node != null and not is_instance_valid(_local_human_node):
		_local_human_node = null
	var node: Node = human if (human is Node and is_instance_valid(human)) else null
	if node == _local_human_node:
		return
	_detach_local_human_signals()
	_local_human_node = node
	if _local_human_node == null:
		return
	for sig in HUMAN_SIGNALS.keys():
		_connect_signal(_local_human_node, str(sig), Callable(self, str(HUMAN_SIGNALS[sig])))
	for entry in [{"manager": "armR_manager", "side": 0}, {"manager": "armL_manager", "side": 1}]:
		var mname: String = str(entry["manager"])
		var manager = _local_human_node.get(mname)
		if manager is Node and is_instance_valid(manager) and manager.has_signal("attached_item_updated"):
			var cb: Callable = _on_local_held_item_changed.bind(int(entry["side"]))
			_held_item_cbs[mname] = cb
			_connect_signal(manager, "attached_item_updated", cb)

func _detach_local_human_signals() -> void:
	if _local_human_node == null:
		return
	if is_instance_valid(_local_human_node):
		for sig in HUMAN_SIGNALS.keys():
			var cb: Callable = Callable(self, str(HUMAN_SIGNALS[sig]))
			if _local_human_node.is_connected(sig, cb):
				_local_human_node.disconnect(sig, cb)
		for mname in _held_item_cbs.keys():
			var manager = _local_human_node.get(mname)
			var held_cb: Callable = _held_item_cbs[mname]
			if manager is Node and is_instance_valid(manager) and manager.is_connected("attached_item_updated", held_cb):
				manager.disconnect("attached_item_updated", held_cb)
	_held_item_cbs.clear()
	_local_human_node = null

func _on_local_item_picked_up(item) -> void:
	emit_event("local_item_picked_up", [item])

func _on_local_state_changed(state: int) -> void:
	emit_event("local_state_changed", [state])

func _on_local_ragdoll_toggled(value: bool) -> void:
	emit_event("local_ragdoll_toggled", [value])

func _on_local_held_item_changed(item, old_item, side: int) -> void:
	emit_event("local_held_item_changed", [side, item, old_item])
