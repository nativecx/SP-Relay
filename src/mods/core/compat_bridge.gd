extends Node
## Small SPModLoader surface for mod.json entry nodes. The original loader,
## its archive mounting and its override.cfg never run in Relay.
const NETWORK := "res://multiplayer/network.gd"
const RELAY_NETWORK := "res://mods/patches/patch_network.gd"

var _extensions := {}
var _owners := {}
var _owner: Node

func attach(instance: Node, owner_mod: Node) -> void:
	_owners[owner_mod.mod_dir + "/"] = owner_mod
	add_child(instance)

func get_mod(id: String) -> Node:
	return get_node_or_null(NodePath(id)) if !id.is_empty() and !id.contains("/") and !id.contains(".") else null

func _warn(message: String) -> void:
	if _owner != null:
		_owner.loader._add_warning(_owner.mod_id, message)
	push_warning("[SP-Relay] " + message)

func register_script_extension(path: String, extension: Script) -> void:
	_owner = null
	if extension != null:
		for prefix: String in _owners:
			if extension.resource_path.begins_with(prefix): _owner = _owners[prefix]
	if _owner == null or !(extension is GDScript) or !extension.can_instantiate():
		_warn("Invalid or late script extension for " + path)
		return
	var base := extension.get_base_script()
	if base == null or base != load(path) or _extensions.has(base):
		_warn("Missing or conflicting extension base: " + path)
		return
	if path == NETWORK:
		_extend_network(extension)
		return
	for node in get_tree().root.get_children():
		if node.get_script() == base:
			_warn("Cannot replace a live autoload script: " + path)
			return
	# Install on entry to the scene tree, before _ready builds the mod's UI.
	# Never replace an already running singleton or a different Relay patch.
	_extensions[base] = extension
	if !get_tree().node_added.is_connected(_on_node_added):
		get_tree().node_added.connect(_on_node_added)
	var pending: Array[Node] = [get_tree().root]
	while !pending.is_empty():
		var node: Node = pending.pop_back()
		if !node.is_node_ready(): _on_node_added(node)
		pending.append_array(node.get_children())

func _on_node_added(node: Node) -> void:
	var script: Script = node.get_script()
	if script != null and _extensions.has(script) and !node.has_meta("modloader_patched"):
		_replace_script(node, _extensions[script])

func _extend_network(extension: GDScript) -> void:
	# Relay already extends Network. Keep its send routing and lobby fixes in
	# the inheritance chain. Refuse any second replacement or unknown base.
	var current: Script = Network.get_script()
	var header := 'extends "' + NETWORK + '"'
	if current == null or current.resource_path != RELAY_NETWORK or !extension.source_code.begins_with(header):
		_warn("Cannot combine this Network extension with the active network script.")
		return
	var combined := GDScript.new()
	combined.source_code = 'extends "' + RELAY_NETWORK + '"' + extension.source_code.trim_prefix(header)
	if combined.reload() != OK or combined.get_base_script() != current:
		_warn("Network extension could not load. Relay networking is unchanged.")
		return
	_replace_script(Network, combined)

static func _replace_script(node: Node, extension: Script) -> void:
	var values := {}
	for prop in node.get_property_list():
		if prop.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
			values[prop.name] = node.get(prop.name)
	node.set_script(extension)
	for key in values:
		node.set(key, values[key])
