extends "res://mods/mod_loader.gd"
## Real bootstrap checks run across processes sharing one temporary profile.
const StartupRecovery = preload("res://mods/core/recovery.gd")
const StartupStore = preload("res://mods/core/data_store.gd")
const START_AUTO_FOLDER := "compat_start_auto"
const START_ENTRY_FOLDER := "compat_start_entry"
const START_AUTO_ID := "user_" + START_AUTO_FOLDER
const START_ENTRY_ID := "user_" + START_ENTRY_FOLDER
const START_AUTO_NODE := "CompatStartupAuto"
const START_ENTRY_NODE := "CompatStartupEntry"
const START_AUTO_PROOF := "user://compat_start_auto.txt"
const START_ENTRY_PROOF := "user://compat_start_entry.txt"
const START_BLOCKER := "compat_start_blocker"
const START_BLOCKER_ID := "user_" + START_BLOCKER

var _compat_phase := ""
var _compat_failures := 0
var _compat_allowed := false

func _enter_tree() -> void:
	var profile := OS.get_environment("SP_RELAY_TEST_PROFILE")
	var args := OS.get_cmdline_user_args()
	_compat_allowed = (!profile.is_empty() and profile.get_file() == "compat-startup"
		and OS.get_user_data_dir().begins_with(profile + "/") and !args.is_empty()
		and args[0] in ["--mod-compat-prepare", "--mod-compat-safe", "--mod-compat-skipped",
			"--mod-compat-blocked", "--mod-compat-start", "--mod-compat-stop"]
		and ((args[0] == "--mod-compat-safe" and args.size() == 2 and args[1] == "--mod-safe-mode")
			or (args[0] != "--mod-compat-safe" and args.size() == 1)))
	if !_compat_allowed:
		push_error("COMPAT_FAIL Run startup tests through scripts/test.ps1 with an isolated profile.")
		get_tree().quit(1)
		return
	_compat_phase = args[0].trim_prefix("--mod-compat-")
	_selftest = true
	super._enter_tree()

func _ready() -> void:
	if !_compat_allowed: return
	super._ready()
	_exercise_startup.call_deferred()

func _compat_check(label: String, passed: bool) -> void:
	if !passed:
		_compat_failures += 1
		push_error("COMPAT_FAIL " + _compat_phase + " " + label)
	else:
		print("COMPAT_CHECK " + _compat_phase + " " + label)

func _write_start_fixture(path: String, text: String) -> bool:
	if DirAccess.make_dir_recursive_absolute(path.get_base_dir()) != OK: return false
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null: return false
	var success := file.store_string(text)
	file.close()
	return success

func _startup_probe(proof: String) -> String:
	return """extends Node
const PROOF := "%s"
var entered := false
var initialized := false
var entered_before_main := false
var setting_value := -1
var frames := 0
var mod_dir := ""
var mod_manifest := {}
var metadata_on_enter := {}
func _record(step: String) -> void:
	var previous := FileAccess.get_file_as_string(PROOF) if FileAccess.file_exists(PROOF) else ""
	var file := FileAccess.open(PROOF, FileAccess.WRITE)
	file.store_string(previous + step)
	file.close()
func _init() -> void:
	_record("I")
func _enter_tree() -> void:
	entered = true
	metadata_on_enter = {"dir": mod_dir, "manifest": mod_manifest.duplicate(true)}
	var main := get_tree().root.get_node_or_null("main")
	entered_before_main = main == null or !main.is_node_ready()
	var config := ConfigFile.new()
	if config.load(get_script().resource_path.get_base_dir().path_join("settings.cfg")) == OK:
		setting_value = int(config.get_value("probe", "value", -1))
	_record("E")
func _ready() -> void:
	initialized = true
	_record("R")
func _process(_delta: float) -> void:
	frames += 1
""" % proof

func _exercise_startup() -> void:
	for frame in 4: await get_tree().process_frame
	_compat_check("startup completed", !_starting and !get_recovery_status().active and get_tree().root.is_node_ready())
	match _compat_phase:
		"prepare": _prepare_startup()
		"safe": _check_safe_startup()
		"skipped": _check_skipped_startup()
		"blocked": _check_blocked_startup()
		"start": await _check_enabled_startup()
		"stop": _check_disabled_startup()
	if _compat_failures == 0: print("COMPAT_PASS " + _compat_phase)
	get_tree().quit(0 if _compat_failures == 0 else 1)

func _prepare_startup() -> void:
	_compat_check("fresh profile", !DirAccess.dir_exists_absolute(USER_DIR.path_join(START_AUTO_FOLDER))
		and !DirAccess.dir_exists_absolute(USER_DIR.path_join(START_ENTRY_FOLDER))
		and !FileAccess.file_exists(START_AUTO_PROOF) and !FileAccess.file_exists(START_ENTRY_PROOF))
	var auto_dir := USER_DIR.path_join(START_AUTO_FOLDER)
	var entry_dir := USER_DIR.path_join(START_ENTRY_FOLDER)
	var manifest := {"id": START_ENTRY_NODE, "name": "Startup Entry", "version": "1.2.3", "entry": "main.gd"}
	var written := _write_start_fixture(auto_dir.path_join("autoload.txt"), '[autoload]\n%s="*res://mods/%s/main.gd"\n' % [START_AUTO_NODE, START_AUTO_FOLDER])
	written = _write_start_fixture(auto_dir.path_join("main.gd"), _startup_probe(START_AUTO_PROOF)) and written
	written = _write_start_fixture(auto_dir.path_join("settings.cfg"), "[probe]\nvalue=73\n") and written
	written = _write_start_fixture(entry_dir.path_join("mod.json"), JSON.stringify(manifest)) and written
	written = _write_start_fixture(entry_dir.path_join("main.gd"), _startup_probe(START_ENTRY_PROOF)) and written
	written = _write_start_fixture(entry_dir.path_join("settings.cfg"), "[probe]\nvalue=91\n") and written
	_compat_check("original fixtures written", written)
	if !written: return
	reload_mods()
	_compat_check("descriptors discovered", get_mod(START_AUTO_ID) != null and get_mod(START_ENTRY_ID) != null)
	set_mod_enabled(START_AUTO_ID, true)
	set_mod_enabled(START_ENTRY_ID, true)
	var saved := ConfigFile.new()
	_compat_check("enable persisted for the next process", saved.load(CONFIG_PATH) == OK
		and is_same(saved.get_value("enabled", START_AUTO_ID, false), true)
		and is_same(saved.get_value("enabled", START_ENTRY_ID, false), true))
	_compat_check("preparation does not execute scripts", !is_mod_enabled(START_AUTO_ID) and !is_mod_enabled(START_ENTRY_ID)
		and !FileAccess.file_exists(START_AUTO_PROOF) and !FileAccess.file_exists(START_ENTRY_PROOF))

func _check_safe_startup() -> void:
	_compat_check("manual safe mode skips enabled imports before construction", get_recovery_status().safe_mode
		and mod_enabled.get(START_AUTO_ID, false) and mod_enabled.get(START_ENTRY_ID, false)
		and get_mod(START_AUTO_ID) == null and get_mod(START_ENTRY_ID) == null
		and !FileAccess.file_exists(START_AUTO_PROOF) and !FileAccess.file_exists(START_ENTRY_PROOF))
	# Seed the persisted skip document read by the next process. Both choices stay enabled.
	var store := StartupStore.new(StartupRecovery.DEFAULT_ROOT)
	var written: Dictionary = store.write_data(StartupRecovery.OWNER, StartupRecovery.SKIP_SLOT,
		{"ids": [START_AUTO_ID, START_ENTRY_ID]})
	_compat_check("persisted skip fixture saved", written.ok)

func _check_skipped_startup() -> void:
	var status := get_recovery_status()
	_compat_check("persisted skip blocks enabled imports outside safe mode", !status.safe_mode
		and status.skipped_mods.has(START_AUTO_ID) and status.skipped_mods.has(START_ENTRY_ID)
		and mod_enabled.get(START_AUTO_ID, false) and mod_enabled.get(START_ENTRY_ID, false)
		and get_mod(START_AUTO_ID) == null and get_mod(START_ENTRY_ID) == null
		and !FileAccess.file_exists(START_AUTO_PROOF) and !FileAccess.file_exists(START_ENTRY_PROOF))
	_compat_check("skip choices restored for following process", set_recovery_skipped(START_AUTO_ID, false)
		and set_recovery_skipped(START_ENTRY_ID, false))
	var blocker := "extends \"res://mods/mod_base.gd\"\nfunc _init() -> void:\n\torder = -1000\n\tconflicts = {\"%s\": \"*\"}\n" % START_AUTO_ID
	_compat_check("native conflict fixture written", _write_start_fixture(USER_DIR.path_join(START_BLOCKER + ".gd"), blocker))
	# Preserve the entry proof for the normal enabled startup phase.
	mod_enabled[START_BLOCKER_ID] = true
	mod_enabled[START_ENTRY_ID] = false
	_save_config()

func _check_blocked_startup() -> void:
	_compat_check("running imported autoload takes precedence over a conflicting native mod", is_mod_enabled(START_AUTO_ID)
		and !is_mod_enabled(START_BLOCKER_ID) and get_mod(START_BLOCKER_ID) != null
		and get_mod_reason(START_BLOCKER_ID).contains(START_AUTO_ID))
	var auto := get_tree().root.get_node_or_null(START_AUTO_NODE)
	_compat_check("imported autoload keeps its complete lifecycle while the entry stays disabled", auto != null
		and auto.entered and auto.initialized and auto.entered_before_main
		and FileAccess.get_file_as_string(START_AUTO_PROOF) == "IER"
		and !is_mod_enabled(START_ENTRY_ID) and !FileAccess.file_exists(START_ENTRY_PROOF))
	_compat_check("native conflict fixture removed", DirAccess.remove_absolute(USER_DIR.path_join(START_BLOCKER + ".gd")) == OK)
	# This probe writes only during startup, so reset its proof for the next process.
	_compat_check("autoload lifecycle proof reset for the next process", DirAccess.remove_absolute(START_AUTO_PROOF) == OK)
	set_mod_enabled(START_BLOCKER_ID, false)
	set_mod_enabled(START_AUTO_ID, true)
	set_mod_enabled(START_ENTRY_ID, true)

func _check_enabled_startup() -> void:
	var root := get_tree().root
	var auto := root.get_node_or_null(START_AUTO_NODE)
	var entry := root.get_node_or_null("SPModLoader/" + START_ENTRY_NODE)
	var auto_mod = get_mod(START_AUTO_ID)
	var entry_mod = get_mod(START_ENTRY_ID)
	_compat_check("foreign mods active at their declared paths", auto != null and entry != null
		and is_mod_enabled(START_AUTO_ID) and is_mod_enabled(START_ENTRY_ID) and auto_mod != null and entry_mod != null)
	if auto == null or entry == null or auto_mod == null or entry_mod == null: return
	_compat_check("autoload constructor and lifecycle execute once in order", FileAccess.get_file_as_string(START_AUTO_PROOF) == "IER")
	_compat_check("entry constructor and lifecycle execute once in order", FileAccess.get_file_as_string(START_ENTRY_PROOF) == "IER")
	_compat_check("enter_tree initializes both mods before Main is ready", auto.entered and entry.entered
		and auto.entered_before_main and entry.entered_before_main)
	_compat_check("ready and per-mod settings initialized", auto.initialized and entry.initialized
		and auto.setting_value == 73 and entry.setting_value == 91 and auto.frames > 0 and entry.frames > 0)
	_compat_check("entry metadata supplied before enter_tree", entry.metadata_on_enter.get("dir") == USER_DIR.path_join(START_ENTRY_FOLDER)
		and entry.metadata_on_enter.get("manifest", {}).get("id") == START_ENTRY_NODE)
	set_mod_enabled(START_AUTO_ID, false)
	set_mod_enabled(START_ENTRY_ID, false)
	reload_mods()
	await get_tree().process_frame
	_compat_check("queued disable survives native reload with nodes running", !mod_enabled[START_AUTO_ID] and !mod_enabled[START_ENTRY_ID]
		and is_mod_enabled(START_AUTO_ID) and is_mod_enabled(START_ENTRY_ID) and root.get_node_or_null(START_AUTO_NODE) == auto
		and root.get_node_or_null("SPModLoader/" + START_ENTRY_NODE) == entry
		and get_mod(START_AUTO_ID) == auto_mod and get_mod(START_ENTRY_ID) == entry_mod
		and FileAccess.get_file_as_string(START_AUTO_PROOF) == "IER" and FileAccess.get_file_as_string(START_ENTRY_PROOF) == "IER")
	var saved := ConfigFile.new()
	_compat_check("disable persisted for the next process", saved.load(CONFIG_PATH) == OK
		and is_same(saved.get_value("enabled", START_AUTO_ID, true), false)
		and is_same(saved.get_value("enabled", START_ENTRY_ID, true), false))

func _check_disabled_startup() -> void:
	var root := get_tree().root
	_compat_check("disabled descriptors stay available", get_mod(START_AUTO_ID) != null and get_mod(START_ENTRY_ID) != null)
	_compat_check("disabled imports have no active nodes", !is_mod_enabled(START_AUTO_ID) and !is_mod_enabled(START_ENTRY_ID)
		and root.get_node_or_null(START_AUTO_NODE) == null and root.get_node_or_null("SPModLoader/" + START_ENTRY_NODE) == null)
	_compat_check("disabled startup never repeats foreign constructors", FileAccess.get_file_as_string(START_AUTO_PROOF) == "IER"
		and FileAccess.get_file_as_string(START_ENTRY_PROOF) == "IER")
