extends RefCounted
## Short-lived monitor for the F9 Performance page. All times are real microseconds.
## Keep four completed half-second buckets regardless of frame rate.

const INTERVAL_US := 500000
const SLOW_US := 2000
const HISTORY := 4

var _until := 0
var _history: Array[Dictionary] = []
var _current: Dictionary = {}
var _nested: Array[int] = []
var _frame_us := 0

func begin() -> int:
	_nested.append(0)
	return Time.get_ticks_usec()

func finish(owner: String, elapsed: int) -> void:
	# Opening the page or reloading during a callback may change the monitor.
	if _nested.is_empty(): return
	var own := maxi(0, elapsed - _nested.pop_back())
	if !_nested.is_empty(): _nested[-1] += elapsed
	if _current.is_empty() or owner.is_empty(): return
	var rows: Dictionary = _current.mods
	if !rows.has(owner):
		rows[owner] = {"calls": 0, "slow": 0, "total_us": 0, "peak_us": 0, "frame_us": 0}
	var row: Dictionary = rows[owner]
	row.calls += 1
	if own >= SLOW_US: row.slow += 1
	row.frame_us += own
	_frame_us += own

func next_frame(now: int) -> void:
	if !_current.is_empty():
		_current.frames += 1
		_current.total_us += _frame_us
		_current.peak_us = maxi(_current.peak_us, _frame_us)
		_frame_us = 0
		for owner in _current.mods:
			var row: Dictionary = _current.mods[owner]
			row.peak_us = maxi(row.peak_us, row.frame_us)
			row.total_us += row.frame_us
			row.frame_us = 0
		if now < _until: return
		if now - _until >= INTERVAL_US:
			_history.clear()
		else:
			if _history.size() == HISTORY: _history.pop_front()
			_history.append(_current)
	_until = now + INTERVAL_US
	_current = {"frames": 0, "total_us": 0, "peak_us": 0, "mods": {}}

func snapshot() -> Dictionary:
	var result := {"frames": 0, "total_us": 0, "peak_us": 0, "mods": {}}
	for bucket in _history:
		result.frames += bucket.frames
		result.total_us += bucket.total_us
		result.peak_us = maxi(result.peak_us, bucket.peak_us)
		for owner in bucket.mods:
			var source: Dictionary = bucket.mods[owner]
			if !result.mods.has(owner):
				result.mods[owner] = source.duplicate()
				continue
			var row: Dictionary = result.mods[owner]
			row.total_us += source.total_us
			row.peak_us = maxi(row.peak_us, source.peak_us)
			row.calls += source.calls
			row.slow += source.slow
	return result
