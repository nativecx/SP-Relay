extends RefCounted
## API 8 callback registry. Registration order breaks ties within a priority.

const HOOK_LIMIT_PER_OWNER: int = 64
const HOOK_NAME_MAX: int = 64
var _hooks: Dictionary = {}          # hook name -> Array of {owner, cb, priority, seq}
var _hook_seq: int = 0
var _hook_timings: Dictionary = {}
var _loader

func _init(loader) -> void:
	_loader = loader

static func _hook_before(a: Dictionary, b: Dictionary) -> bool:
	if int(a.priority) != int(b.priority):
		return int(a.priority) > int(b.priority)
	return int(a.seq) < int(b.seq)

func _valid_hook_name(hook_name: String) -> bool:
	if hook_name.is_empty() or hook_name.length() > HOOK_NAME_MAX:
		return false
	for ch in hook_name:
		var ok: bool = (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-" or ch == ":" or ch == "." or ch == "/"
		if !ok:
			return false
	return true

func _live_hooks(hook_name: String) -> Array:
	# A scene change can free a callback target while the owning mod stays enabled.
	var list: Array = _hooks.get(hook_name, [])
	for i in range(list.size() - 1, -1, -1):
		var cb: Callable = list[i].cb
		if !cb.is_valid():
			list.remove_at(i)
	if list.is_empty():
		_hooks.erase(hook_name)
	return list

func _sample_hook(owner: String, hook: String, usec: int) -> void:
	var key := owner + " / " + hook
	if !_hook_timings.has(key):
		if _hook_timings.size() >= 512:
			return
		_hook_timings[key] = {"calls": 0, "total": 0, "peak": 0}
	var row: Dictionary = _hook_timings[key]
	row.calls += 1
	row.total += usec
	row.peak = maxi(row.peak, usec)

func timings() -> Dictionary:
	return _hook_timings.duplicate(true)

func counts_by_owner() -> Dictionary:
	var hook_counts := {}
	for hook_name in _hooks.keys():
		for h in _live_hooks(hook_name):
			hook_counts[h.owner] = hook_counts.get(h.owner, 0) + 1
	return hook_counts

func dispatch_frame(hook_name: String, delta: float) -> void:
	# Avoid allocating a context on idle and physics frames without handlers.
	if _hooks.has(hook_name):
		dispatch({"name": hook_name, "args": [delta], "cancelled": false, "result": null, "mod_id": ""})

func diagnostics(hook_name: String) -> Dictionary:
	var entries := []
	var owners := {}
	var priorities := {}
	var ties := []
	for h in _live_hooks(hook_name):
		entries.append({"owner": h.owner, "priority": h.priority, "sequence": h.seq, "overrides": h.get("overrides", 0), "cancellations": h.get("cancellations", 0)})
		owners[h.owner] = true
		if priorities.get(h.priority, h.owner) != h.owner and !ties.has(h.priority): ties.append(h.priority)
		priorities[h.priority] = h.owner
	return {"handlers": entries, "multiple_owners": owners.size() > 1, "shared_priorities": ties}

func register(owner: String, hook_name: String, callback: Callable, priority: int = 0) -> bool:
	if !_valid_hook_name(hook_name) or !callback.is_valid():
		return false
	if !_loader._mod_owner_active(owner):
		return false
	var list: Array = _live_hooks(hook_name)
	if !_hooks.has(hook_name):
		_hooks[hook_name] = list
	var owned: int = 0
	for h in list:
		if str(h.get("owner", "")) == owner:
			owned += 1
	if owned >= HOOK_LIMIT_PER_OWNER:
		_loader.log_activity("WARN", "hook '%s' refused for %s (limit %d)" % [hook_name, owner, HOOK_LIMIT_PER_OWNER], false)
		return false
	_hook_seq += 1
	list.append({"owner": owner, "cb": callback, "priority": priority, "seq": _hook_seq})
	list.sort_custom(_hook_before)
	return true

func unregister(owner: String, hook_name: String, callback: Callable) -> bool:
	var list: Array = _hooks.get(hook_name, [])
	for i in range(list.size() - 1, -1, -1):
		var h: Dictionary = list[i]
		if str(h.get("owner", "")) == owner and h.get("cb", Callable()) == callback:
			h["removed"] = true
			list.remove_at(i)
			if list.is_empty():
				_hooks.erase(hook_name)
			return true
	return false

func clear(owner: String = "") -> int:
	var removed: int = 0
	for hook_name in _hooks.keys():
		var list: Array = _hooks[hook_name]
		for i in range(list.size() - 1, -1, -1):
			if owner.is_empty() or str(list[i].get("owner", "")) == owner:
				list[i]["removed"] = true
				list.remove_at(i)
				removed += 1
		if list.is_empty():
			_hooks.erase(hook_name)
	return removed

func names() -> Array:
	var names: Array = []
	for hn in _hooks.keys():
		if !_live_hooks(hn).is_empty():
			names.append(hn)
	names.sort()
	return names

func count(hook_name: String = "") -> int:
	if !hook_name.is_empty():
		return _live_hooks(hook_name).size()
	var total: int = 0
	for hn in _hooks.keys():
		total += _live_hooks(hn).size()
	return total

func run(hook_name: String, args: Array = [], ctx: Dictionary = {}) -> Dictionary:
	var c: Dictionary = ctx.duplicate(true) if !ctx.is_empty() else {}
	c["name"] = hook_name
	c["mod_id"] = ""
	if !(c.get("args") is Array):
		c["args"] = args.duplicate()
	if !c.has("result"):
		c["result"] = null
	if !c.has("cancelled"):
		c["cancelled"] = false
	return dispatch(c)

func dispatch(ctx: Dictionary) -> Dictionary:
	var hook_name: String = ctx.name
	if !_hooks.has(hook_name) or bool(ctx.get("cancelled", false)):
		return ctx
	var list: Array = _hooks[hook_name]
	# Snapshot membership, but share each entry so unregister/clear take effect immediately.
	var prune: bool = false
	for h in list.duplicate():
		if h.get("removed", false) or !_loader._mod_owner_active(h.owner):
			continue
		var cb: Callable = h.get("cb", Callable())
		if !cb.is_valid():
			prune = true
			continue
		var previous_args: Array = ctx.args
		ctx["mod_id"] = str(h.get("owner", ""))
		var started: int = _loader._sample_start()
		var prior_result = ctx.get("result")
		var ret = cb.call(ctx)
		_sample_hook(h.owner, hook_name, _loader._sample(h.owner, "hook", started))
		if ret is Dictionary:
			var r: Dictionary = ret
			if r.get("args") is Array:
				ctx["args"] = r["args"]
			if r.has("result"):
				ctx["result"] = r["result"]
			if r.has("cancelled"):
				ctx["cancelled"] = bool(r["cancelled"])
		if !(ctx.get("args") is Array):
			ctx["args"] = previous_args
		ctx["name"] = hook_name
		if !is_same(prior_result, ctx.get("result")): h["overrides"] = h.get("overrides", 0) + 1
		if bool(ctx.get("cancelled", false)):
			h["cancellations"] = h.get("cancellations", 0) + 1
			break
	if prune:
		_live_hooks(hook_name)
	ctx["mod_id"] = ""
	return ctx
