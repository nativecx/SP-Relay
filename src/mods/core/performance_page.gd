extends ScrollContainer
## F9 view of the loader's most recent callback sample.

const Relay = preload("res://mods/core/relay_theme.gd")

var _loader: Node
var _body := VBoxContainer.new()
var _timer := Timer.new()
var _summary := Relay.label("", 18)
var _empty := Relay.label("", 16, Relay.DIM)
var _rows: Array[Dictionary] = []

func initialize(loader: Node) -> void:
	_loader = loader
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.add_theme_constant_override("separation", 10)
	add_child(_body)
	_body.add_child(Relay.heading("Callback time"))
	var note := Relay.label("Includes ticks, events, hooks and timers measured by Relay. Excludes rendering and direct Godot callbacks. Slow calls take at least 2 ms.", 16, Relay.DIM)
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body.add_child(note)
	_summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body.add_child(_summary)
	_body.add_child(_empty)
	_timer.wait_time = 0.5
	_timer.ignore_time_scale = true
	_timer.process_mode = Node.PROCESS_MODE_ALWAYS
	_timer.timeout.connect(refresh)
	_timer.tree_entered.connect(_sync_visibility)
	visibility_changed.connect(_sync_visibility)
	add_child(_timer)

func _sync_visibility() -> void:
	var active := _timer.is_inside_tree() and is_visible_in_tree()
	if is_instance_valid(_loader): _loader._set_performance_monitor(active)
	if !active:
		_timer.stop()
		return
	_timer.start()
	refresh()

func _add_row() -> void:
	var group := VBoxContainer.new()
	group.add_theme_constant_override("separation", 4)
	_body.add_child(group)
	group.add_child(HSeparator.new())
	var title := Relay.label("", 18)
	title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title.mouse_filter = Control.MOUSE_FILTER_PASS
	group.add_child(title)
	var timing := Relay.label("", 16)
	var resources := Relay.label("", 15, Relay.DIM)
	for label in [timing, resources]:
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		group.add_child(label)
	_rows.append({"group": group, "title": title, "timing": timing, "resources": resources})

func refresh() -> void:
	if !is_visible_in_tree() or !is_instance_valid(_loader):
		return
	var snapshot: Dictionary = _loader._performance_snapshot()
	var frames: int = snapshot.frames
	var mods: Array = snapshot.mods.duplicate() if frames > 0 else []
	_summary.visible = frames > 0
	_empty.visible = mods.is_empty()
	if frames <= 0:
		_empty.text = "Collecting samples..."
	elif mods.is_empty():
		_empty.text = "No mods to measure."
	# Every row covers the same frames. Reuse slots as mods change rank.
	mods.sort_custom(func(a, b): return a.total_us > b.total_us if a.total_us != b.total_us else a.id < b.id)
	while _rows.size() < mods.size():
		_add_row()
	var slow := 0
	for i in _rows.size():
		var row := _rows[i]
		row.group.visible = i < mods.size()
		if i >= mods.size(): continue
		var mod: Dictionary = mods[i]
		slow += int(mod.slow)
		row.title.text = mod.name if !mod.name.is_empty() else mod.id
		row.title.tooltip_text = mod.id
		row.timing.text = "%.3f ms/frame   ·   %.3f ms peak   ·   %d slow" % [mod.total_us / (frames * 1000.0), mod.peak_us / 1000.0, mod.slow]
		row.timing.modulate = Relay.ERROR if mod.slow > 0 else Color.WHITE
		row.resources.text = "Calls %d     Timers %d     Hooks %d     Nodes %d" % [mod.calls, mod.timers, mod.hooks, mod.nodes]
	if frames > 0:
		_summary.text = "%.3f ms/frame   ·   %.3f ms peak   ·   %d slow\n%d recent frames" % [snapshot.total_us / (frames * 1000.0), snapshot.peak_us / 1000.0, slow, frames]
