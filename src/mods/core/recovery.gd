extends RefCounted
## Tracks only loader startup. A successful startup removes all marker copies.
## A later runtime crash is never inferred from this startup marker.

const DATA_STORE: GDScript = preload("res://mods/core/data_store.gd")
const DEFAULT_ROOT: String = "user://modloader_core"
const OWNER: String = "core"
const SLOT: String = "startup"

var _store: RefCounted
var _active: bool = false
var _status: Dictionary = {"safe_mode": false, "interrupted_startup": false, "active": false, "marker_written": false, "reason": "", "marker_error": ""}
var _marker: Dictionary = {}

func _init(root: String = DEFAULT_ROOT) -> void:
	_store = DATA_STORE.new(root)

func begin_startup(args: Array = []) -> Dictionary:
	if _active:
		return get_status()
	var reset_requested: bool = args.has("--mod-recovery-reset")
	var reset_error: String = ""
	if reset_requested and !reset():
		reset_error = str(_status.get("marker_error", "Recovery reset failed"))
	var previous: Dictionary = _store.read_data(OWNER, SLOT)
	var interrupted: bool = bool(previous.get("found", false))
	var prior_marker: Dictionary = previous.get("data", {})
	var explicit_safe: bool = args.has("--mod-safe-mode")
	var reason: String = "Safe mode requested by command line" if explicit_safe else ""
	if interrupted:
		reason = "Previous loader startup was interrupted"
		if !bool(previous.get("ok", false)):
			reason = "Previous startup marker is unreadable"
	var previous_pid: int = _read_pid(prior_marker.get("pid", 0))
	_status = {"safe_mode": explicit_safe or interrupted, "interrupted_startup": interrupted, "active": false, "marker_written": false, "reason": reason, "previous_stage": str(prior_marker.get("stage", "")), "previous_owner": str(prior_marker.get("owner", "")), "previous_pid": previous_pid, "reset_requested": reset_requested, "marker_error": reset_error, "pid": OS.get_process_id()}
	# Concurrent game launches must not overwrite another process's startup marker.
	if previous_pid > 0 and previous_pid != OS.get_process_id() and OS.is_process_running(previous_pid):
		_status.safe_mode = true
		_status.interrupted_startup = false
		_status.reason = "Another loader startup is running"
		return get_status()
	_marker = {"pid": OS.get_process_id(), "started_unix": Time.get_unix_time_from_system(), "stage": "startup", "owner": "", "safe_mode": bool(_status.safe_mode)}
	var written: Dictionary = _store.write_data(OWNER, SLOT, _marker)
	_active = bool(written.get("ok", false))
	_status.active = _active
	_status.marker_written = _active
	if !_active:
		_status.marker_error = str(written.get("error", "Cannot write startup marker"))
	return get_status()

func update_stage(stage: String, owner: String = "") -> bool:
	if !_active:
		return false
	_marker.stage = stage.left(96)
	_marker.owner = owner.left(96)
	var result: Dictionary = _store.write_data(OWNER, SLOT, _marker)
	if !bool(result.get("ok", false)):
		_status.marker_error = str(result.get("error", "Cannot update startup marker"))
		return false
	return true

func finish_startup() -> bool:
	if !_active:
		return !bool(_status.get("marker_written", false))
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
	var result: Dictionary = _store.delete_data(OWNER, SLOT)
	if !bool(result.get("ok", false)):
		_status.marker_error = str(result.get("error", "Cannot reset startup marker"))
		return false
	_active = false
	_marker.clear()
	_status = {"safe_mode": false, "interrupted_startup": false, "active": false, "marker_written": false, "reason": "", "marker_error": ""}
	return true

func get_status() -> Dictionary:
	var result: Dictionary = _status.duplicate(true)
	if _active:
		result.stage = str(_marker.get("stage", "startup"))
		result.owner = str(_marker.get("owner", ""))
	return result

func is_safe_mode() -> bool:
	return bool(_status.get("safe_mode", false))

func _read_pid(value) -> int:
	if !(value is int or value is float):
		return 0
	var number: float = float(value)
	if !is_finite(number) or number != floor(number) or number <= 0 or number > 2147483647:
		return 0
	return int(number)
