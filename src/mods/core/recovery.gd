extends RefCounted
## Tracks only loader startup. A successful startup removes all marker copies.
## A later runtime crash is never inferred from this startup marker.

const DATA_STORE: GDScript = preload("res://mods/core/data_store.gd")
const Dependencies = preload("res://mods/core/dependencies.gd")
const SKIP_SLOT := "skipped_mods"
const DEFAULT_ROOT: String = "user://modloader_core"
const OWNER: String = "core"
const SLOT: String = "startup"

var _store: RefCounted
var _active: bool = false
var _status: Dictionary = {"safe_mode": false, "interrupted_startup": false, "active": false, "marker_written": false, "reason": "", "marker_error": ""}
var _marker: Dictionary = {}
var _step_path: String
var _suspect := ""
var _skipped: Array[String] = []
var _session_skips: Array[String] = []
var _skip_error := false

func _init(root: String = DEFAULT_ROOT) -> void:
	_store = DATA_STORE.new(root)
	_step_path = _store.get_document_path(OWNER, SLOT) + ".step"

func begin_startup(args: Array = []) -> Dictionary:
	if _active:
		return get_status()
	_suspect = ""
	var reset_requested: bool = args.has("--mod-recovery-reset")
	var reset_error: String = ""
	var previous: Dictionary = _store.read_data(OWNER, SLOT, 1)
	var previous_pid := _read_pid(previous.get("data", {}).get("pid"))
	var concurrent := previous_pid > 0 and previous_pid != OS.get_process_id() and OS.is_process_running(previous_pid)
	_skip_error = !_read_skips()
	if reset_requested and !concurrent:
		if reset():
			previous = {}
			previous_pid = 0
		else:
			reset_error = str(_status.marker_error)
		if _skip_error:
			_skip_error = !_store.delete_data(OWNER, SKIP_SLOT).ok
	_session_skips = _skipped.duplicate()
	var interrupted: bool = bool(previous.get("found", false))
	var prior_marker: Dictionary = previous.get("data", {})
	if !concurrent and prior_marker.has("session"):
		_read_step(prior_marker)
	var explicit_safe: bool = args.has("--mod-safe-mode")
	var reason: String = "Safe mode requested by command line" if explicit_safe else ""
	if interrupted:
		reason = "Previous loader startup was interrupted"
		if !bool(previous.get("ok", false)):
			reason = "Previous startup marker is unreadable"
	_status = {"safe_mode": explicit_safe or interrupted, "interrupted_startup": interrupted, "active": false, "marker_written": false, "reason": reason, "previous_stage": str(prior_marker.get("stage", "")), "previous_owner": str(prior_marker.get("owner", "")), "previous_pid": previous_pid, "reset_requested": reset_requested, "marker_error": reset_error, "pid": OS.get_process_id()}
	# Concurrent game launches must not overwrite another process's startup marker.
	if concurrent:
		_status.safe_mode = true
		_status.interrupted_startup = false
		_status.reason = "Another loader startup is running"
		return get_status()
	if _skip_error:
		_status.safe_mode = true
		_status.reason = "Cannot read the list of skipped mods"
	elif interrupted and previous.ok and !previous.recovered and previous_pid > 0:
		# A backup may describe an earlier step. Only trust a complete normal startup marker.
		var started = prior_marker.get("started_unix")
		var owner = prior_marker.get("owner")
		if (is_same(prior_marker.get("safe_mode"), false) and (started is int or started is float)
				and started > 0 and prior_marker.get("stage") in ["load", "enable"] and valid_user_id(owner)):
			_suspect = owner
	_marker = {"pid": OS.get_process_id(), "started_unix": Time.get_unix_time_from_system(), "stage": "startup", "owner": "", "safe_mode": bool(_status.safe_mode)}
	_marker["session"] = "%d-%d-%d" % [_marker.pid, int(_marker.started_unix * 1000000), Time.get_ticks_usec()]
	var written: Dictionary = _store.write_data(OWNER, SLOT, _marker)
	_active = bool(written.get("ok", false))
	_status.active = _active
	_status.marker_written = _active
	if !_active:
		_status.marker_error = str(written.get("error", "Cannot write startup marker"))
	return get_status()

# Keep the durable startup marker intact while updating a small, disposable hint.
# A torn or stale step still triggers safe mode, with no mod singled out.
func _read_step(marker: Dictionary) -> void:
	marker.stage = "startup"
	marker.owner = ""
	if !(marker.session is String) or marker.session.is_empty(): return
	var file := FileAccess.open(_step_path, FileAccess.READ)
	if file == null or file.get_length() > 512: return
	var parser := JSON.new()
	if parser.parse(file.get_as_text()) != OK or !(parser.data is Dictionary): return
	var step: Dictionary = parser.data
	if step.get("session") != marker.session: return
	if step.get("stage") in ["load", "enable"] and valid_user_id(step.get("owner")):
		marker.stage = step.stage
		marker.owner = step.owner

func update_stage(stage: String, owner: String = "") -> bool:
	if !_active: return false
	_marker.stage = stage.left(96)
	_marker.owner = owner.left(96)
	var file := FileAccess.open(_step_path, FileAccess.WRITE)
	if file != null:
		var ok := file.store_string(JSON.stringify({"session": _marker.session, "stage": _marker.stage, "owner": _marker.owner}))
		file.close()
		if ok: return true
	_clear_step()
	_status.marker_error = "Cannot update startup step"
	return false

func _clear_step() -> void:
	if FileAccess.file_exists(_step_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(_step_path))

func finish_startup() -> bool:
	if !_active:
		return !bool(_status.get("marker_written", false))
	_clear_step()
	var result: Dictionary = _store.delete_data(OWNER, SLOT)
	if !bool(result.get("ok", false)):
		_status.marker_error = str(result.get("error", "Cannot clear startup marker"))
		return false
	_active = false
	_status.active = false
	_status.marker_written = false
	_status.stage = "ready"
	return true

func reset() -> bool:
	_clear_step()
	var result: Dictionary = _store.delete_data(OWNER, SLOT)
	if !bool(result.get("ok", false)):
		_status.marker_error = str(result.get("error", "Cannot reset startup marker"))
		return false
	_active = false
	_marker.clear()
	_suspect = ""
	_status = {"safe_mode": false, "interrupted_startup": false, "active": false, "marker_written": false, "reason": "", "marker_error": ""}
	return true

func get_status() -> Dictionary:
	var result: Dictionary = _status.duplicate(true)
	result.suspect = _suspect
	result.skipped_mods = _skipped.duplicate()
	result.skip_error = _skip_error
	if _active:
		result.stage = str(_marker.get("stage", "startup"))
		result.owner = str(_marker.get("owner", ""))
	return result

static func valid_user_id(value) -> bool:
	return value is String and value.begins_with("user_") and value.length() > 5 and !value.contains("\n") and Dependencies.valid_id(value)

func _read_skips() -> bool:
	_skipped.clear()
	var saved: Dictionary = _store.read_data(OWNER, SKIP_SLOT, 1)
	if !saved.ok: return false
	if !saved.found: return true
	var ids = saved.data.get("ids")
	if !(ids is Array) or ids.size() > Dependencies.MAX_MODS: return false
	for id in ids:
		if !valid_user_id(id) or _skipped.has(id):
			_skipped.clear()
			return false
		_skipped.append(id)
	return true

func set_skipped(id: String, skipped: bool) -> bool:
	if _skip_error or !valid_user_id(id): return false
	var updated := _skipped.duplicate()
	if skipped:
		if id != _suspect or updated.has(id) or updated.size() >= Dependencies.MAX_MODS: return false
		updated.append(id)
		updated.sort()
	else:
		if !updated.has(id): return false
		updated.erase(id)
	var result: Dictionary = _store.write_data(OWNER, SKIP_SLOT, {"ids": updated})
	if !result.ok: return false
	_skipped = updated
	return true

func should_skip(id: String) -> bool:
	# Restoring a script takes effect at the next launch, even across hot reloads.
	return is_safe_mode() or _session_skips.has(id)

func is_safe_mode() -> bool:
	return bool(_status.get("safe_mode", false))

func _read_pid(value) -> int:
	if !(value is int or value is float):
		return 0
	var number: float = float(value)
	if !is_finite(number) or number != floor(number) or number <= 0 or number > 2147483647:
		return 0
	return int(number)
