extends RefCounted
## Isolated regression checks. run() returns [{name, passed}] for the game selftest.

const STORE: GDScript = preload("res://mods/core/data_store.gd")
const RECOVERY: GDScript = preload("res://mods/core/recovery.gd")

static func run() -> Array:
	var checks: Array = []
	var root: String = "user://core_data_test_%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]
	var store: RefCounted = STORE.new(root.path_join("data"))
	var fresh: Dictionary = store.read_data("alpha", "settings", 3)
	_check(checks, "fresh data uses requested schema", fresh.ok and !fresh.found and fresh.version == 3 and fresh.data.is_empty())
	_check(checks, "reject namespace traversal", !store.write_data("../alpha", "settings", {}).ok and !store.write_data("alpha", "../settings", {}).ok)
	_check(checks, "reject absolute namespace", !store.write_data("c:/alpha", "settings", {}).ok)
	_check(checks, "reject windows device names", !store.write_data("con", "settings", {}).ok and !store.write_data("alpha", "lpt1", {}).ok)
	_check(checks, "reject case-ambiguous namespace", !store.write_data("Alpha", "settings", {}).ok)
	_check(checks, "reject invalid schema", !store.write_data("alpha", "settings", {}, 0).ok and !store.read_data("alpha", "settings", -1).ok)
	_check(checks, "write plain json document", store.write_data("alpha", "settings", {"count": 7, "nested": {"flag": true, "items": [null, "text", 1.25]}}).ok)
	var roundtrip: Dictionary = store.read_data("alpha", "settings", 1)
	_check(checks, "roundtrip json values", roundtrip.ok and roundtrip.found and roundtrip.data.count == 7 and roundtrip.data.nested.items == [null, "text", 1.25])
	_check(checks, "isolate owner data", !store.read_data("beta", "settings").found)
	_check(checks, "reject nonfinite data", !store.write_data("alpha", "nan", {"number": NAN}).ok and !store.write_data("alpha", "infinity", {"number": INF}).ok)
	_check(checks, "reject engine objects", !store.write_data("alpha", "vector", {"position": Vector3.ONE}).ok)
	_check(checks, "reject nonstring keys", !store.write_data("alpha", "keys", {3: "value"}).ok)
	_check(checks, "reject imprecise integers", !store.write_data("alpha", "integer", {"value": 9007199254740992}).ok)
	_check(checks, "reject oversized documents", !store.write_data("alpha", "large", {"text": "x".repeat(STORE.MAX_BYTES + 1)}).ok)
	var deep: Dictionary = {}
	var cursor: Dictionary = deep
	for index in range(STORE.MAX_DEPTH + 2):
		cursor["child"] = {}
		cursor = cursor.child
	_check(checks, "reject deep nesting", !store.write_data("alpha", "deep", deep).ok)
	_check(checks, "write second revision", store.write_data("alpha", "settings", {"count": 9}, 1).ok)
	var path: String = store.get_document_path("alpha", "settings")
	_check(checks, "retain previous good backup", FileAccess.file_exists(path + ".bak") and !FileAccess.file_exists(path + ".tmp"))
	_write_text(path, "{broken")
	var recovered: Dictionary = store.read_data("alpha", "settings", 1)
	_check(checks, "recover corrupt current from backup", recovered.ok and recovered.recovered and recovered.data.count == 7)
	_check(checks, "repair recovered current document", store.read_data("alpha", "settings", 1).ok and !store.read_data("alpha", "settings", 1).recovered)
	store.write_data("alpha", "pending", {"value": "completed"})
	var pending_path: String = store.get_document_path("alpha", "pending")
	DirAccess.rename_absolute(ProjectSettings.globalize_path(pending_path), ProjectSettings.globalize_path(pending_path + ".tmp"))
	var pending: Dictionary = store.read_data("alpha", "pending")
	_check(checks, "recover interrupted final rename", pending.ok and pending.recovered and pending.data.value == "completed")
	store.write_data("alpha", "migrate", {"count": 2}, 1)
	var migration_path: String = store.get_document_path("alpha", "migrate")
	var initial_text: String = FileAccess.get_file_as_string(migration_path)
	var missing: Dictionary = store.read_data("alpha", "migrate", 3, {2: func(data: Dictionary): data["title"] = "new"; return data})
	_check(checks, "missing migration preserves disk", !missing.ok and FileAccess.get_file_as_string(migration_path) == initial_text)
	var invalid: Dictionary = store.read_data("alpha", "migrate", 2, {2: func(_data: Dictionary): return "invalid"})
	_check(checks, "invalid migration preserves disk", !invalid.ok and FileAccess.get_file_as_string(migration_path) == initial_text)
	var migrations: Dictionary = {2: func(data: Dictionary): data["title"] = "new"; return data, 3: func(data: Dictionary): data["count"] += 10; return data}
	var migrated: Dictionary = store.read_data("alpha", "migrate", 3, migrations)
	_check(checks, "apply ordered schema migrations", migrated.ok and migrated.migrated and migrated.version == 3 and migrated.data.count == 12 and migrated.data.title == "new")
	var reloaded: Dictionary = store.read_data("alpha", "migrate", 3)
	_check(checks, "persist migrated schema", reloaded.ok and !reloaded.migrated and reloaded.version == 3)
	_check(checks, "reject schema downgrade", !store.read_data("alpha", "migrate", 2).ok)
	var wrong_path: String = store.get_document_path("beta", "settings")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(wrong_path.get_base_dir()))
	_write_text(wrong_path, FileAccess.get_file_as_string(path))
	_check(checks, "reject copied foreign namespace", !store.read_data("beta", "settings").ok)
	_check(checks, "list owner documents in order", store.list_data("alpha") == ["migrate", "pending", "settings"])
	_check(checks, "delete document and recovery copies", store.delete_data("alpha", "settings").ok and !store.read_data("alpha", "settings").found)
	var marker_root: String = root.path_join("recovery")
	var recovery: RefCounted = RECOVERY.new(marker_root)
	var started: Dictionary = recovery.begin_startup()
	_check(checks, "fresh startup is normal", !started.safe_mode and started.active and started.marker_written)
	_check(checks, "startup stage is recorded", recovery.update_stage("enable", "user_alpha") and recovery.get_status().stage == "enable")
	var second: RefCounted = RECOVERY.new(marker_root)
	var interrupted: Dictionary = second.begin_startup()
	_check(checks, "interrupted startup enables recovery", interrupted.safe_mode and interrupted.interrupted_startup and interrupted.previous_owner == "user_alpha" and interrupted.previous_stage == "enable")
	_check(checks, "successful startup removes marker copies", second.finish_startup() and !second.get_status().active and !second.get_status().marker_written)
	var third: RefCounted = RECOVERY.new(marker_root)
	var normal: Dictionary = third.begin_startup()
	_check(checks, "completed startup never implies runtime crash", !normal.safe_mode and !normal.interrupted_startup)
	third.finish_startup()
	var requested: RefCounted = RECOVERY.new(marker_root)
	_check(checks, "explicit safe mode", requested.begin_startup(["--mod-safe-mode"]).safe_mode)
	requested.finish_startup()
	var unrequested: RefCounted = RECOVERY.new(marker_root)
	_check(checks, "safe mode does not persist after success", !unrequested.begin_startup().safe_mode)
	unrequested.finish_startup()
	var corrupt_store: RefCounted = STORE.new(marker_root)
	var corrupt_path: String = corrupt_store.get_document_path(RECOVERY.OWNER, RECOVERY.SLOT)
	_write_text(corrupt_path, "{bad")
	var corrupt_recovery: RefCounted = RECOVERY.new(marker_root)
	_check(checks, "unreadable startup marker enables recovery", corrupt_recovery.begin_startup().safe_mode)
	corrupt_recovery.finish_startup()
	corrupt_store.write_data(RECOVERY.OWNER, RECOVERY.SLOT, {"pid": [1, 2], "stage": "bad marker"})
	var malformed: RefCounted = RECOVERY.new(marker_root)
	var malformed_state: Dictionary = malformed.begin_startup()
	_check(checks, "malformed process id cannot break recovery", malformed_state.safe_mode and malformed_state.previous_pid == 0)
	malformed.finish_startup()
	corrupt_store.write_data(RECOVERY.OWNER, RECOVERY.SLOT, {"pid": 1.5})
	var fractional: RefCounted = RECOVERY.new(marker_root)
	_check(checks, "fractional process id is ignored", fractional.begin_startup().previous_pid == 0)
	fractional.finish_startup()
	var abandoned: RefCounted = RECOVERY.new(marker_root)
	abandoned.begin_startup()
	var reset: RefCounted = RECOVERY.new(marker_root)
	var reset_state: Dictionary = reset.begin_startup(["--mod-recovery-reset"])
	_check(checks, "explicit reset clears interrupted state", !reset_state.safe_mode and !reset_state.interrupted_startup and reset_state.reset_requested)
	reset.finish_startup()
	var final_state: RefCounted = RECOVERY.new(marker_root)
	_check(checks, "finish is idempotent", final_state.finish_startup() and final_state.finish_startup())
	_remove_test_tree(root, root)
	_check(checks, "remove isolated test data", !DirAccess.dir_exists_absolute(root))
	return checks

static func _check(checks: Array, name: String, passed: bool) -> void:
	checks.append({"name": "core data " + name, "passed": passed})

static func _write_text(path: String, content: String) -> void:
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_string(content)
		file.close()

static func _remove_test_tree(path: String, root: String) -> void:
	if !root.begins_with("user://core_data_test_") or (path != root and !path.begins_with(root + "/")):
		return
	var directory: DirAccess = DirAccess.open(path)
	if directory == null:
		return
	for entry in directory.get_files():
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path.path_join(entry)))
	for entry in directory.get_directories():
		_remove_test_tree(path.path_join(entry), root)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
