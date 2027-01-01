extends RefCounted
## Original probes run only through the disposable gameplay harness.
const Recovery = preload("res://mods/core/recovery.gd")
const AUTO_FOLDER := "selftest_compat_auto"
const ENTRY_FOLDER := "selftest_compat_entry"
const TYPED_FOLDER := "selftest_compat_node2d"
const AUTO_ID := "user_" + AUTO_FOLDER
const ENTRY_ID := "user_" + ENTRY_FOLDER
const TYPED_ID := "user_" + TYPED_FOLDER
const AUTO_NODE := "SelftestCompatAuto"
const ENTRY_NODE := "SelftestCompatEntry"
const TYPED_NODE := "SelftestCompatNode2D"
const AUTO_PROOF := "user://selftest_compat_auto.txt"
const ENTRY_PROOF := "user://selftest_compat_entry.txt"
const TYPED_PROOF := "user://selftest_compat_node2d.txt"
const RECOVERY_ROOT := "user://selftest_compat_recovery"
const PROFILE := "selftest_compat_restore"

static func _write(path: String, text: String) -> bool:
	if DirAccess.make_dir_recursive_absolute(path.get_base_dir()) != OK: return false
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null: return false
	var result := file.store_string(text)
	file.close()
	return result

static func _probe(proof: String) -> String:
	return """extends Node
var ticks := 0
var mod_dir := ""
var mod_manifest := {}
func _init() -> void:
	var path := "%s"
	var previous := FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else ""
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(previous + "constructed")
	file.close()
func _ready() -> void:
	set_meta("ready", true)
func _process(_delta: float) -> void:
	ticks += 1
""" % proof

static func run(loader: Node, report: Array) -> void:
	var check := func(label, ok): report.append(["imported mods: " + label, ok, ""])
	var root := loader.get_tree().root
	var original_recovery = loader._recovery
	var original_bridge := root.get_node_or_null("SPModLoader")
	loader.save_profile(PROFILE)
	var auto_dir: String = loader.USER_DIR.path_join(AUTO_FOLDER)
	var entry_dir: String = loader.USER_DIR.path_join(ENTRY_FOLDER)
	var typed_dir: String = loader.USER_DIR.path_join(TYPED_FOLDER)
	var manifest := {"id": ENTRY_NODE, "name": "Synthetic Entry", "version": "1.2.3", "entry": "main.gd"}
	var created := _write(auto_dir.path_join("autoload.txt"), '[autoload]\n%s="*res://mods/%s/main.gd"\n' % [AUTO_NODE, AUTO_FOLDER])
	created = _write(auto_dir.path_join("main.gd"), _probe(AUTO_PROOF)) and created
	created = _write(entry_dir.path_join("mod.json"), JSON.stringify(manifest)) and created
	created = _write(entry_dir.path_join("main.gd"), _probe(ENTRY_PROOF)) and created
	created = _write(typed_dir.path_join("autoload.txt"), '[autoload]\n%s="*res://mods/%s/main.gd"\n' % [TYPED_NODE, TYPED_FOLDER]) and created
	created = _write(typed_dir.path_join("main.gd"), _probe(TYPED_PROOF).replace("extends Node\n", "extends Node2D\n")) and created
	check.call("create original fixtures", created)
	if !created: return
	loader.mod_enabled.erase(AUTO_ID)
	loader.mod_enabled.erase(ENTRY_ID)
	loader.mod_enabled.erase(TYPED_ID)
	loader.reload_mods()
	await loader.get_tree().process_frame
	var auto = loader.get_mod(AUTO_ID)
	var entry = loader.get_mod(ENTRY_ID)
	check.call("discovery reads metadata without running constructors", auto != null and entry != null and auto.mod_name == AUTO_NODE
		and entry.mod_name == "Synthetic Entry" and entry.mod_version == "1.2.3" and !FileAccess.file_exists(AUTO_PROOF) and !FileAccess.file_exists(ENTRY_PROOF))
	var queued: String = loader.run_console_command("mods on " + AUTO_ID)
	loader.set_mod_enabled(ENTRY_ID, true)
	var saved := ConfigFile.new()
	check.call("enable queues a durable choice without starting scripts", queued.contains("next launch: on")
		and saved.load(loader.CONFIG_PATH) == OK and is_same(saved.get_value("enabled", AUTO_ID), true)
		and !loader.is_mod_enabled(AUTO_ID) and !loader.is_mod_enabled(ENTRY_ID)
		and !FileAccess.file_exists(AUTO_PROOF) and !FileAccess.file_exists(ENTRY_PROOF))

	# Simulate an interrupted foreign startup and a subsequent persisted skip.
	var interrupted := Recovery.new(RECOVERY_ROOT)
	interrupted.begin_startup()
	interrupted.update_stage("enable", AUTO_ID)
	loader._recovery = Recovery.new(RECOVERY_ROOT)
	var safe: Dictionary = loader._recovery.begin_startup()
	loader.reload_mods()
	loader._recovery.finish_startup()
	check.call("interrupted startup skips foreign scripts before construction", safe.safe_mode and safe.suspect == AUTO_ID
		and loader.get_mod(AUTO_ID) == null and loader.get_mod(ENTRY_ID) == null
		and !FileAccess.file_exists(AUTO_PROOF) and !FileAccess.file_exists(ENTRY_PROOF))
	var skipped: bool = loader._recovery.set_skipped(AUTO_ID, true)
	loader._recovery = Recovery.new(RECOVERY_ROOT)
	loader._recovery.begin_startup()
	loader.reload_mods()
	loader._recovery.finish_startup()
	check.call("persisted skip omits the foreign descriptor on a normal startup", skipped and !loader._recovery.is_safe_mode()
		and loader.get_mod(AUTO_ID) == null and loader.get_mod(ENTRY_ID) != null and !FileAccess.file_exists(AUTO_PROOF))
	loader._recovery = original_recovery
	loader.reload_mods()
	auto = loader.get_mod(AUTO_ID)
	entry = loader.get_mod(ENTRY_ID)
	var conflict := Node.new()
	conflict.name = AUTO_NODE
	root.add_child(conflict)
	loader._starting = true
	loader.set_mod_enabled(AUTO_ID, true)
	loader._starting = false
	check.call("root name conflict fails before constructor execution", !loader.is_mod_enabled(AUTO_ID)
		and !FileAccess.file_exists(AUTO_PROOF) and !loader.get_mod_reason(AUTO_ID).is_empty())
	conflict.free()

	# A reserved plain Node cannot host a script requiring Node2D. Reject it
	# without assigning the script or executing its constructor.
	var typed_reserved := Node.new()
	typed_reserved.name = TYPED_NODE
	root.add_child(typed_reserved)
	loader._compat_roots[TYPED_ID] = typed_reserved
	loader._starting = true
	loader.set_mod_enabled(TYPED_ID, true)
	loader._starting = false
	check.call("incompatible reserved autoload fails before constructor execution", loader.get_mod(TYPED_ID) != null
		and !loader.is_mod_enabled(TYPED_ID) and !loader.mod_enabled.get(TYPED_ID, true)
		and loader.get_mod_reason(TYPED_ID).contains("extends Node2D")
		and typed_reserved.get_script() == null and !FileAccess.file_exists(TYPED_PROOF))
	loader._compat_roots.erase(TYPED_ID)
	typed_reserved.free()

	# Simulate the next launch after the root has finished entering the tree.
	loader._starting = true
	loader.set_mod_enabled(AUTO_ID, true)
	loader.set_mod_enabled(ENTRY_ID, true)
	loader._starting = false
	loader._save_config()
	await loader.get_tree().process_frame
	var auto_node := root.get_node_or_null(AUTO_NODE)
	var entry_node := root.get_node_or_null("SPModLoader/" + ENTRY_NODE)
	check.call("startup creates the declared autoload and entry node paths", loader.is_mod_enabled(AUTO_ID) and loader.is_mod_enabled(ENTRY_ID)
		and auto_node != null and entry_node != null and FileAccess.get_file_as_string(AUTO_PROOF) == "constructed"
		and FileAccess.get_file_as_string(ENTRY_PROOF) == "constructed")
	check.call("entry receives its original metadata and local directory", entry_node != null
		and entry_node.mod_dir == entry_dir and entry_node.mod_manifest == manifest and entry_node.get_meta("ready", false))
	var ticks: int = auto_node.ticks if auto_node != null else 0
	loader.set_mod_enabled(AUTO_ID, false)
	loader.set_mod_enabled(ENTRY_ID, false)
	await loader.get_tree().process_frame
	check.call("disable queues restart while the existing node keeps processing", !loader.mod_enabled[AUTO_ID] and !loader.mod_enabled[ENTRY_ID]
		and loader.is_mod_enabled(AUTO_ID) and loader.is_mod_enabled(ENTRY_ID) and is_instance_valid(auto_node) and auto_node.ticks > ticks)
	loader._add_warning(ENTRY_ID, "Synthetic compatibility warning")
	loader.reload_mods()
	await loader.get_tree().process_frame
	check.call("native reload preserves active foreign descriptors and nodes", loader.get_mod(AUTO_ID) == auto and loader.get_mod(ENTRY_ID) == entry
		and root.get_node_or_null(AUTO_NODE) == auto_node and root.get_node_or_null("SPModLoader/" + ENTRY_NODE) == entry_node
		and !loader.mod_enabled[AUTO_ID] and !loader.mod_enabled[ENTRY_ID]
		and loader.get_mod_warnings(ENTRY_ID).has("Synthetic compatibility warning")
		and FileAccess.get_file_as_string(AUTO_PROOF) == "constructed" and FileAccess.get_file_as_string(ENTRY_PROOF) == "constructed")
	check.call("single reload requires restart without replacing a running node", !loader.reload_mod(AUTO_ID)
		and loader.run_console_command("mods reload " + ENTRY_ID).contains("Restart") and root.get_node_or_null(AUTO_NODE) == auto_node)
	loader.profiles["selftest_compat_on"] = {"enabled": {AUTO_ID: true, ENTRY_ID: true}, "values": {}}
	check.call("profile changes the next launch choice while retaining live nodes", loader.apply_profile("selftest_compat_on", true)
		and loader.mod_enabled[AUTO_ID] and loader.mod_enabled[ENTRY_ID] and root.get_node_or_null(AUTO_NODE) == auto_node)
	loader.trigger_panic()
	check.call("panic queues imported shutdown and leaves its current state honest", !loader.mod_enabled[AUTO_ID] and !loader.mod_enabled[ENTRY_ID]
		and loader.is_mod_enabled(AUTO_ID) and loader.is_mod_enabled(ENTRY_ID) and loader.run_console_command("mods").contains("next launch: off"))

	# Synthetic scripts have no game hooks and can be removed explicitly here.
	for node in [auto_node, entry_node]:
		if is_instance_valid(node): node.free()
	var bridge := root.get_node_or_null("SPModLoader")
	if original_bridge == null and bridge != null and bridge.get_child_count() == 0: bridge.free()
	loader._active.erase(AUTO_ID)
	loader._active.erase(ENTRY_ID)
	loader._remove_dir_recursive_absolute(auto_dir)
	loader._remove_dir_recursive_absolute(entry_dir)
	loader._remove_dir_recursive_absolute(typed_dir)
	loader._remove_dir_recursive_absolute(RECOVERY_ROOT)
	for proof in [AUTO_PROOF, ENTRY_PROOF, TYPED_PROOF]:
		if FileAccess.file_exists(proof): DirAccess.remove_absolute(proof)
	loader.reload_mods()
	loader.apply_profile(PROFILE)
	loader.delete_profile(PROFILE)
	loader.delete_profile("selftest_compat_on")
	await loader.get_tree().process_frame
