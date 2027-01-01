extends "res://mods/mod_base.gd"
## Relay owns this descriptor. The imported Node lives at the path its mod expects
## for the whole game session, including across native mod reloads.
const Bridge = preload("res://mods/core/compat_bridge.gd")

var _info: Dictionary

func _init(info: Dictionary) -> void:
	_info = info
	var data: Dictionary = info.manifest
	mod_name = str(data.get("name", info.node_name))
	mod_version = str(data.get("version", "0.0.0"))
	mod_author = str(data.get("author", "unknown"))
	mod_description = str(data.get("description", ""))
	default_enabled = false
	if data.get("priority") is float or data.get("priority") is int:
		order = -clampi(int(data.priority), -1000, 1000)

func _start_compat() -> String:
	if loader._compat_errors.has(mod_id): return loader._compat_errors[mod_id]
	var root := get_tree().root
	var parent: Node = root
	var target: String = _info.node_name
	if _info.kind == "entry":
		parent = root.get_node_or_null("SPModLoader")
		if parent != null and !(parent is Bridge):
			return "Another SPModLoader is installed. Remove its autoload before using Relay."
		if parent == null:
			parent = Bridge.new()
			parent.name = "SPModLoader"
			root.add_child(parent)
	elif ProjectSettings.has_setting("autoload/" + target):
		return "Autoload already configured: " + target
	var reserved: Node = loader._compat_roots.get(mod_id)
	if parent.has_node(target) and (reserved == null or parent.get_node(target) != reserved):
		return "Another node already uses %s/%s." % [parent.get_path(), target]
	var script := reserved.get_script() as GDScript if reserved != null and reserved.get_script() != null else load_entry(source_path)
	if script == null:
		return "Expected a loadable Node script in " + _info.entry
	if reserved != null and !ClassDB.is_parent_class(reserved.get_class(), script.get_instance_base_type()):
		return "Imported autoloads must extend Node. This script extends " + script.get_instance_base_type()
	var instance: Node = reserved
	# Startup attaches autoload scripts before the root enters the tree. Reuse
	# that instance so constructors and lifecycle callbacks execute only once.
	if reserved != null and reserved.get_script() == null:
		reserved.set_script(script)
	if instance == null:
		instance = script.new() as Node
	if instance == null:
		return "Could not create " + target
	instance.name = target
	if _info.kind == "entry":
		if "mod_dir" in instance: instance.mod_dir = mod_dir
		if "mod_manifest" in instance: instance.mod_manifest = _info.manifest.duplicate(true)
		parent.attach(instance, self)
	elif reserved == null:
		parent.add_child(instance)
	if !is_instance_valid(instance) or instance.get_parent() != parent:
		if is_instance_valid(instance): instance.free()
		return "Could not start " + target
	if !instance.is_inside_tree():
		instance.tree_entered.connect(loader._recovery.update_stage.bind("enable", mod_id), CONNECT_ONE_SHOT)
		instance.ready.connect(loader._recovery.update_stage.bind("startup"), CONNECT_ONE_SHOT)
	return ""

static func load_entry(path: String) -> GDScript:
	var script := ResourceLoader.load(path) as GDScript
	if script == null or !script.can_instantiate() or !ClassDB.is_parent_class(script.get_instance_base_type(), "Node"):
		return null
	return script
