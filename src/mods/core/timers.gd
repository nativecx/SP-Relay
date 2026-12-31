extends RefCounted
## Timers belong to a mod. A nonempty key replaces that owner's previous timer.

const MOD_TIMER_LIMIT: int = 64

var _mod_timers: Dictionary = {}            # mod_id -> Array of timer dicts (API 5)
var _timer_seq: int = 0
var _loader

func _init(loader) -> void:
	_loader = loader

func has_owner(mod_id: String) -> bool:
	return _mod_timers.has(mod_id)

func count(mod_id: String) -> int:
	return _mod_timers[mod_id].size() if _mod_timers.has(mod_id) else 0

func add(mod_id: String, delay: float, callback: Callable, repeat: bool, key: String = "") -> int:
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

func cancel(mod_id: String, id: int) -> void:
	if !_mod_timers.has(mod_id):
		return
	var list: Array = _mod_timers[mod_id]
	for i in range(list.size() - 1, -1, -1):
		if int(list[i].get("id", 0)) == id:
			list.remove_at(i)
	if list.is_empty(): _mod_timers.erase(mod_id)

func cancel_all(mod_id: String, key: String = "") -> void:
	if !_mod_timers.has(mod_id):
		return
	if key.is_empty():
		_mod_timers.erase(mod_id)
		return
	var list: Array = _mod_timers[mod_id]
	for i in range(list.size() - 1, -1, -1):
		if str(list[i].get("key", "")) == key:
			list.remove_at(i)
	if list.is_empty(): _mod_timers.erase(mod_id)

func snapshot(mod_id: String) -> Array:
	return _mod_timers.get(mod_id, []).duplicate(true)

func tick(active: Dictionary) -> void:
	if _mod_timers.is_empty():
		return
	var now: int = Time.get_ticks_msec()
	for mod_id in _mod_timers.keys():
		if !active.has(mod_id):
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
				var sample_start: int = _loader._sample_start()
				cb.call()
				_loader._sample(mod_id, "timer", sample_start)
			# the callback may have replaced or cleared this mod's timer list
			if not is_same(_mod_timers.get(mod_id), list):
				break
			if repeating:
				i += 1
		if list.is_empty() and is_same(_mod_timers.get(mod_id), list):
			_mod_timers.erase(mod_id)
