extends "res://mods/mod_loader.gd"
## Test-only autoload. Each process measures one fresh profile before frame processing.

const PROBE := """extends "res://mods/mod_base.gd"
var idle_calls := 0
var physics_calls := 0

func _on_tick(_delta: float) -> void:
	idle_calls += 1

func _on_physics_tick(_delta: float) -> void:
	physics_calls += 1
"""
const BATCH_SIZE := 1000
const BATCHES := 9
const EXPECTED_CALLS := (BATCHES + 1) * BATCH_SIZE

func _fail(reason: String) -> void:
	push_error("[BENCHMARK] FAIL " + reason)
	get_tree().quit(1)

func _ready() -> void:
	var profile := OS.get_environment("SP_RELAY_TEST_PROFILE")
	var args := OS.get_cmdline_user_args()
	if (profile.is_empty() or !profile.get_file().begins_with("benchmark-")
		or !OS.get_user_data_dir().begins_with(profile + "/") or DirAccess.dir_exists_absolute(USER_DIR)
		or args.size() != 2 or args[0] != "--mod-benchmark" or args[1] not in ["0", "10", "50", "100"]):
		_fail("Run scripts/test.ps1 -Benchmark with a fresh disposable profile.")
		return
	var count := args[1].to_int()
	for i in count:
		var path := USER_DIR.path_join("benchmark_%03d" % i)
		if DirAccess.make_dir_recursive_absolute(path) != OK:
			_fail("Cannot create " + path)
			return
		var file := FileAccess.open(path.path_join("mod.gd"), FileAccess.WRITE)
		if file == null or !file.store_string(PROBE):
			_fail("Cannot write " + path)
			return
		file.close()

	_selftest = true
	var memory := OS.get_static_memory_usage()
	var started := Time.get_ticks_usec()
	super._ready()
	var ready_us := Time.get_ticks_usec() - started
	var static_delta := OS.get_static_memory_usage() - memory

	# Local Freedom is always present and has no loader tick overrides.
	if (mods.size() != count + 1 or _active.size() != count + 1 or !_active.has("local_freedom")
		or _tick_list.size() != count or _physics_list.size() != count or _monitor != null):
		_fail("Unexpected workload for %d user mods" % count)
		return
	var saved := ConfigFile.new()
	if saved.load(CONFIG_PATH) != OK or saved.get_section_keys("enabled").size() != count + 1 or saved.get_section_keys("mod_versions").size() != count + 1:
		_fail("Incomplete startup settings for %d user mods" % count)
		return
	var idle_us := _measure_ticks(false)
	if !_check_calls(count, 0): return
	var physics_us := _measure_ticks(true)
	if !_check_calls(count, EXPECTED_CALLS): return
	print("BENCHMARK_SAMPLE ", JSON.stringify({
		"mods": count, "ready_us": ready_us, "static_delta_bytes": static_delta,
		"idle_us": idle_us, "physics_us": physics_us, "callbacks_per_kind": count * EXPECTED_CALLS,
	}))
	get_tree().quit()

func _measure_ticks(physics: bool) -> float:
	var samples: Array[int] = []
	for batch in BATCHES + 1:
		var started := Time.get_ticks_usec()
		for i in BATCH_SIZE:
			_tick_mods(1.0 / 60.0, physics)
		var elapsed := Time.get_ticks_usec() - started
		if batch > 0: samples.append(elapsed) # Discard warmup.
	samples.sort()
	return float(samples[BATCHES >> 1]) / BATCH_SIZE

func _check_calls(count: int, physics: int) -> bool:
	for i in count:
		var id := "user_benchmark_%03d" % i
		var mod = get_mod(id)
		if mod == null or !_active.has(id) or mod.idle_calls != EXPECTED_CALLS or mod.physics_calls != physics:
			_fail("Unexpected callback count for " + id)
			return false
	return true
