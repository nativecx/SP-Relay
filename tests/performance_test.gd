extends RefCounted
## Feed measured durations and frame boundaries directly. No sleeps or wall-clock assertions.

const Monitor = preload("res://mods/core/performance.gd")
const INTERVAL := Monitor.INTERVAL_US

static func _sample(monitor: Monitor, owner: String, elapsed: int) -> void:
	monitor.begin()
	monitor.finish(owner, elapsed)

static func run() -> Array:
	var checks := []
	var check := func(label, ok): checks.append({"name": "performance: " + label, "passed": ok})
	var monitor := Monitor.new()
	_sample(monitor, "before_first_frame", 5000)
	monitor.next_frame(0)
	monitor.finish("unmatched", 5000)
	_sample(monitor, "", 5000)
	_sample(monitor, "a", 1999)
	_sample(monitor, "a", 2000)
	_sample(monitor, "b", 1)
	monitor.next_frame(INTERVAL - 1)
	check.call("only completed half-second buckets appear", INTERVAL == 500000 and monitor.snapshot().frames == 0)
	_sample(monitor, "b", 3500)
	monitor.next_frame(INTERVAL)
	var result := monitor.snapshot()
	check.call("unmatched, unowned and pre-frame samples are ignored", result.mods.size() == 2 and result.total_us == 7500)
	check.call("frame peak sums callbacks within a single frame", result.frames == 2 and result.peak_us == 4000
		and result.mods.a.peak_us == 3999 and result.mods.b.peak_us == 3500)
	check.call("slow calls start at 2 ms per callback", result.mods.a.calls == 2 and result.mods.a.slow == 1)
	result.mods.a.calls = 99
	_sample(monitor, "a", 2500)
	monitor.next_frame(2 * INTERVAL)
	result = monitor.snapshot()
	check.call("snapshot edits cannot alter history", result.mods.a.calls == 3)
	check.call("buckets combine frame counts, times, calls and slow counts", result.frames == 3 and result.total_us == 10000
		and result.peak_us == 4000 and result.mods.a.total_us == 6499 and result.mods.a.slow == 2)
	for i in [3, 4]: monitor.next_frame(i * INTERVAL)
	check.call("idle frames count toward the four-bucket window", monitor.snapshot().frames == 5)
	monitor.next_frame(5 * INTERVAL)
	result = monitor.snapshot()
	check.call("oldest bucket expires with its inactive owners and peaks", result.frames == 4 and result.peak_us == 2500
		and result.total_us == 2500 and result.mods.a.calls == 1 and !result.mods.has("b"))
	_sample(monitor, "stalled", 5000)
	monitor.next_frame(7 * INTERVAL)
	result = monitor.snapshot()
	check.call("long pauses discard stale and partial history", result.frames == 0 and result.mods.is_empty() and result.total_us == 0)

	# Parent takes 6 ms, including a 3 ms child with a 1 ms grandchild and a 1.5 ms sibling.
	monitor.begin()
	monitor.begin()
	_sample(monitor, "leaf", 1000)
	monitor.finish("child", 3000)
	_sample(monitor, "sibling", 1500)
	monitor.finish("parent", 6000)
	monitor.next_frame(8 * INTERVAL)
	result = monitor.snapshot()
	check.call("nested callbacks count only exclusive time after a pause", result.frames == 1 and result.total_us == 6000
		and result.mods.parent.total_us == 1500 and result.mods.parent.slow == 0
		and result.mods.child.total_us == 2000 and result.mods.child.slow == 1 and result.mods.leaf.total_us == 1000)
	monitor.begin()
	_sample(monitor, "recursive", 1200)
	monitor.finish("recursive", 2200)
	monitor.next_frame(9 * INTERVAL)
	var recursive: Dictionary = monitor.snapshot().mods.recursive
	check.call("recursive calls to the same mod share one frame total", recursive.calls == 2 and recursive.slow == 0
		and recursive.total_us == 2200 and recursive.peak_us == 2200)
	monitor.begin()
	_sample(monitor, "inner", 501)
	monitor.finish("outer", 500)
	monitor.next_frame(10 * INTERVAL)
	result = monitor.snapshot()
	check.call("inconsistent nested durations clamp exclusive time to zero", result.mods.outer.total_us == 0
		and result.mods.inner.total_us == 501 and result.total_us == 8701)
	return checks
