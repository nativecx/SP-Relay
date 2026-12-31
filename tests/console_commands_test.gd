extends RefCounted

const Console = preload("res://mods/core/console_commands.gd")

class FakeLoader extends RefCounted:
	var mod_states := {}
	var published := []
	var mods := []

	func get_dependency_plan() -> Dictionary:
		return {"rejected": {"user_invalid": "Invalid mod ID"}, "kept_previous": {"user_fix": "Expected a ModBase script"}}

	func reload_mod(_id) -> bool: return false

	func run_hook(_name, args) -> Dictionary: return {"args": args}
	func log_activity(_category, _text, _visible) -> void: pass
	func get_mod(_id): return self
	func find_control_def(_id, key) -> Dictionary: return {"type": "toggle" if key == "on" else "text"}
	func _compact_value(value) -> String: return str(value)

	func set_value(id, key, value) -> void:
		mod_states[id] = {key: value}

	func publish(topic, payload) -> int:
		published = [topic, payload]
		return 1

static func run() -> Array:
	var checks := []
	var check := func(label, ok): checks.append({"name": label, "passed": ok})
	var loader := FakeLoader.new()
	var console := Console.new(loader)
	var issues := console.run("mods")
	check.call("mods reports failed discovery even without loaded mods", issues.contains("user_invalid skipped") and issues.contains("Invalid mod ID"))
	check.call("mods reload explains fallback", console.run("mods reload user_fix").contains("kept its previous version. Expected a ModBase script"))
	console.run("set user_console on true")
	check.call("set parses a typed key inside the mod ID", loader.mod_states.get("user_console") == {"on": true})
	console.run("  set   user_demo   set   reset  set again  ")
	check.call("set accepts a key matching the command and keeps spacing", loader.mod_states.get("user_demo") == {"set": "reset  set again"})
	console.run("SET demo demo demo")
	check.call("set accepts identical ID, key and value", loader.mod_states.get("demo") == {"demo": "demo"})
	console.run("  publish   pub    hello  pub  ")
	check.call("publish preserves payload spacing for topics within the command", loader.published == ["pub", "hello  pub"])
	console.run("publish publish")
	check.call("publish passes null for a missing payload", loader.published == ["publish", null])
	console.run("publish topic topic")
	check.call("publish keeps a payload matching the topic", loader.published == ["topic", "topic"])
	check.call("incomplete commands still show usage", console.run("set demo key").begins_with("usage:") and console.run("publish").begins_with("usage:"))
	return checks
