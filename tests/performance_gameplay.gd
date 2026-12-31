extends RefCounted

const FOLDER := "selftest_reload_stress"
const ID := "user_" + FOLDER
const CYCLES := 6
const PROBE := """
func _on_tick(_delta: float) -> void:
	pass

func _on_enable() -> void:
	every(60.0, _tick_probe)
	register_hook("reload_stress", _hook_probe)
	add_engine_node(Node.new(), loader)

func _tick_probe() -> void:
	pass

func _hook_probe(ctx: Dictionary) -> void:
	ctx.result = get_instance_id()
"""

static func _active_once(loader: Node) -> bool:
	var timers: Array = loader.get_mod_timers(ID)
	var mod: Node = loader.get_mod(ID)
	return (loader.is_mod_enabled(ID) and is_instance_valid(mod)
		and loader._tick_list.count(mod) == 1 and !loader._physics_list.has(mod)
		and timers.size() == 1 and timers[0].cb.get_object() == mod
		and loader.get_hook_count("reload_stress") == 1
		and loader.run_hook("reload_stress").result == mod.get_instance_id()
		and loader.get_engine_nodes(ID).size() == 1)

static func reload_stress(loader: Node, report: Array) -> void:
	loader._make_probe_mod(FOLDER, PROBE)
	loader.reload_mods()
	var retired := []
	var completed := 0
	# Check the registries before queued frees can hide duplicate registrations.
	for cycle in CYCLES:
		loader.set_mod_enabled(ID, true)
		if !_active_once(loader): break
		retired.append(loader.get_mod(ID))
		retired.append_array(loader.get_engine_nodes(ID))
		if !loader.reload_mod(ID) or !_active_once(loader): break
		retired.append_array(loader.get_engine_nodes(ID))
		loader.set_mod_enabled(ID, false)
		if (loader.is_mod_enabled(ID) or !loader.get_mod_timers(ID).is_empty()
			or loader.get_hook_count("reload_stress") != 0 or !loader.get_engine_nodes(ID).is_empty()): break
		completed = cycle + 1
	await loader.get_tree().process_frame
	await loader.get_tree().process_frame
	var leaked := retired.filter(func(node): return is_instance_valid(node)).size()
	loader._remove_probe_mod(FOLDER)
	loader.reload_mods()
	report.append(["repeated reload and disable clean up timers, hooks and engine nodes",
		completed == CYCLES and leaked == 0 and loader.get_mod(ID) == null, "cycles=%d leaked=%d" % [completed, leaked]])

static func _wait_through_frame(loader: Node, deadline_ms: int) -> void:
	# The loader uses monotonic deadlines. A SceneTreeTimer created mid-frame
	# can include time from before the edit, especially during game startup.
	while Time.get_ticks_msec() < deadline_ms:
		await loader.get_tree().process_frame
	# process_frame is emitted just before the loader runs _process.
	await loader.get_tree().process_frame

static func panel(loader: Node, id: String, report: Array) -> void:
	var menu = loader.menu
	var page = menu._performance
	var check := func(label, ok, details := ""): report.append([label, ok, details])
	var native: Theme = load("res://assets/theme/primary_theme.tres")
	var slider: HSlider = menu._widgets[id].level.node
	check.call("F9 uses SP's native panel, buttons and settings theme", menu.root_panel.theme == native
		and menu._pages.get_theme_stylebox("panel") is StyleBoxTexture
		and slider.get_theme_icon("grabber") == native.get_icon("grabber", "HSlider")
		and menu._diagnostics._folder.scene_file_path == "res://interface/custom_button.tscn")
	check.call("inherited empty ticks are skipped", !loader._tick_list.has(loader.get_mod(id)) and !loader._physics_list.has(loader.get_mod(id)))
	var start_value := slider.value
	var before := FileAccess.get_file_as_string(loader.CONFIG_PATH)
	slider.value = 0.0
	var deadline: int = loader._config_due_ms
	var delay := deadline - Time.get_ticks_msec()
	for i in range(1, 20): slider.value = i * 0.01
	check.call("slider updates immediately without writing every step", delay > 0 and delay <= 250 and loader._config_due_ms == deadline
		and is_equal_approx(loader.get_value(id, "level"), 0.19) and before == FileAccess.get_file_as_string(loader.CONFIG_PATH))
	await _wait_through_frame(loader, mini(deadline, Time.get_ticks_msec() + 250))
	var config := ConfigFile.new()
	check.call("batched slider writes persist the last value", loader._config_due_ms == 0 and config.load(loader.CONFIG_PATH) == OK
		and is_equal_approx(config.get_value("values", id).level, 0.19))
	loader.set_value(id, "level", slider.value)
	check.call("unchanged slider value schedules no write", loader._config_due_ms == 0)
	var selected: int = menu.tabs.current_tab
	check.call("performance collection defaults to off", loader._monitor == null and page._timer.is_stopped())
	menu._pages.current_tab = page.get_index()
	await loader.get_tree().process_frame
	await loader.get_tree().process_frame
	check.call("F9 Performance starts sampling within panel width", page.is_visible_in_tree() and loader._monitor != null
		and !page._timer.is_stopped() and menu.root_panel.size.x <= menu.PANEL_WIDTH + 1, str(menu.root_panel.size))
	var timer: int = loader.add_mod_timer(id, 60.0, func(): pass, false)
	loader.cancel_mod_timer(id, timer)
	check.call("last timer cancellation clears the registry", !loader._timers.has_owner(id))
	loader.add_mod_timer(id, 60.0, func(): pass, false, "key")
	loader.cancel_mod_timers(id, "key")
	check.call("last keyed cancellation clears the registry", !loader._timers.has_owner(id))
	loader.add_mod_timer(id, 0.01, func(): loader.emit_event("test_measurement"), false)
	await _wait_through_frame(loader, Time.get_ticks_msec() + 750)
	var snapshot: Dictionary = loader._performance_snapshot()
	var measured := false
	for row in snapshot.mods:
		if row.id == id: measured = row.calls >= 2 and row.timers == 0
	check.call("performance measures nested timer and event calls", measured and snapshot.frames > 0 and !loader._timers.has_owner(id), str(snapshot))
	loader.add_mod_timer(id, 0.01, func():
		loader.cancel_mod_timers(id)
		loader.add_mod_timer(id, 60.0, func(): pass, false, "replacement"), false)
	await _wait_through_frame(loader, Time.get_ticks_msec() + 20)
	var remaining: Array = loader.get_mod_timers(id)
	check.call("timer cleanup preserves a callback's replacement list", remaining.size() == 1 and remaining[0].key == "replacement")
	loader.cancel_mod_timers(id)
	menu._pages.current_tab = 0
	check.call("returning to Mods stops collection and preserves selection", loader._monitor == null and page._timer.is_stopped() and menu.tabs.current_tab == selected)
	loader.set_value(id, "level", start_value)
	menu._pages.current_tab = page.get_index()
	menu.close()
	check.call("closing F9 stops collection and saves pending edits", loader._monitor == null and page._timer.is_stopped()
		and loader._config_due_ms == 0 and config.load(loader.CONFIG_PATH) == OK and is_equal_approx(config.get_value("values", id).level, start_value))
	menu.open()
