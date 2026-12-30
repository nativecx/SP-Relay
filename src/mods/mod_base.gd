extends Node
## Base class for ModLoader mods (core API v8).
## Extend it with:  extends "res://mods/mod_base.gd"
##
## Rules of the bench:
##  - mods are CLIENT-SIDE ONLY. Never call Network.send / RPC_* on game nodes.
##  - describe controls inside _on_enable(); the loader clears and re-registers
##    them on every enable, and replays saved values right after _on_enable().
##  - _process / _physics_process only run while the mod is enabled.
##  - use get_setting / set_setting for your own persistent data, and
##    connect_event / _on_event to react to the game without polling.
##
## See res://mods/MODDING.md for the full developer reference.

var mod_id: String = ""
var mod_name: String = "Unnamed mod"
var mod_author: String = "unknown"
var mod_version: String = "1.0.0"
var mod_description: String = ""
var default_enabled: bool = true
## Core contract (checked by the loader at discovery):
##   requires_api  — minimum ModLoader API version this mod needs (core is 8).
##   dependencies  — mod ids that must load first and stay enabled (["local_freedom"]).
##   order         — load/process priority, lower runs earlier (default 0).
var requires_api: int = 2
var dependencies: Array[String] = []
var dependency_versions: Dictionary = {}
var optional_dependencies: Dictionary = {}
var conflicts: Dictionary = {}
var required_capabilities: Array[String] = []
var order: int = 0
## Hook priority & frame ordering:
##   late_process = true  -> this mod's _process/_physics_process run after every
##                           game node (camera / overlay mods no longer rely on frame luck)
##   hook_priority        -> orders mods among themselves (normal: order first, then
##                           hook_priority; late mods: hook_priority only)
var late_process: bool = false
var hook_priority: int = 0
## Extra capability strings advertised on the ModNet handshake (see NET_SYNC.md).
var net_capabilities: Array[String] = []
## Set to false for mods that must never run in an online lobby (time/physics/gameplay toys).
## The loader disables them automatically while in a non-offline lobby (reason shown in the tab),
## brings them back offline, and refuses manual enabling while online. Toggle: MODS -> "Block non-safe mods online".
var online_safe: bool = true
## Config schema version for this mod's stored control values. If the stored
## version is lower, the loader calls _on_config_migrate(from, to) before enable
## and stores the new version.
var config_version: int = 1
var loader: Node = null
## Folder this mod lives in ("user://mods/<name>" or "res://mods").
## For folder mods (user://mods/<name>/mod.gd) use it for your own assets:
## load(mod_dir.path_join("icon.png")).
var mod_dir: String = ""
## Script path this instance was loaded from (set by the loader; used by hot reload).
var source_path: String = ""

var _event_subs: Dictionary = {}
var _input_filters: Array[Callable] = []
var _topic_subs: Dictionary = {}
var _hotkeys: Array = []                  # {"key": String, "cb": Callable, "allow_typing": bool}

# ---------------------------------------------------------------- inter-mod bus

func publish(topic: String, payload = null) -> int:
	## Broadcast a message on the in-process inter-mod bus to every enabled mod
	## subscribed to `topic`. Returns how many subscribers were reached.
	## Convention: namespace topics, e.g. "mymod.ready" or "camera.mode_changed".
	return loader.publish(str(topic), payload, mod_id)

func subscribe(topic: String, callback: Callable) -> void:
	## callback(payload) runs whenever another mod (or core) publishes `topic`.
	## Subscriptions are cleared automatically on each enable / hot reload, and
	## are only delivered while this mod is enabled.
	var t: String = str(topic)
	if !_topic_subs.has(t):
		_topic_subs[t] = []
	if !_topic_subs[t].has(callback):
		_topic_subs[t].append(callback)

func unsubscribe(topic: String, callback: Callable) -> void:
	if _topic_subs.has(str(topic)):
		_topic_subs[str(topic)].erase(callback)
		if _topic_subs[str(topic)].is_empty():
			_topic_subs.erase(str(topic))

func clear_subscriptions() -> void:
	_topic_subs.clear()

func count_topic_subscribers(topic: String) -> int:
	if !_topic_subs.has(topic):
		return 0
	return _topic_subs[topic].size()

func get_subscribed_topics() -> Array:
	return _topic_subs.keys()

func _dispatch_topic(topic: String, payload, sender: String) -> int:
	var reached: int = 0
	if _topic_subs.has(topic):
		for callback in _topic_subs[topic].duplicate():
			if callback is Callable and callback.is_valid():
				callback.call(payload)
				reached += 1
	if _on_topic(topic, payload, sender):
		reached += 1
	return reached

func _on_topic(_topic: String, _payload, _sender: String) -> bool:
	## Optional catch-all override for bus messages: return true if handled
	## (counts as one reached subscriber).
	return false

const MOD_UTIL_SCRIPT: GDScript = preload("res://mods/mod_util.gd")

# ---------------------------------------------------------------- input filters

func add_input_filter(callback: Callable) -> void:
	## callback(event: InputEvent) -> bool. Runs BEFORE every game node sees the
	## event (core input relay sits last in the root and _input fires in reverse
	## tree order). Return true to consume the event for the game; all registered
	## filters still get to observe it. Filters only run while the mod is enabled
	## and are cleared automatically on enable/disable.
	if !_input_filters.has(callback):
		_input_filters.append(callback)

func clear_input_filters() -> void:
	_input_filters.clear()

func _dispatch_input_filter(event: InputEvent) -> bool:
	if _input_filters.is_empty():
		return false
	var consumed: bool = false
	for callback in _input_filters.duplicate():
		if callback is Callable and callback.is_valid():
			var result = callback.call(event)
			if result is bool and result:
				consumed = true
	if has_method("_on_input_filter"):
		if _on_input_filter(event):
			consumed = true
	return consumed

func _on_input_filter(_event: InputEvent) -> bool:
	## Optional override instead of add_input_filter(); return true to consume.
	return false

# ---------------------------------------------------------------- hotkeys + key edges (API 5)

func add_hotkey(label: String, default_keycode: int, callback: Callable, key: String = "", allow_while_typing: bool = false) -> void:
	## A rebindable keybind control (shown in MODS and the F9 panel) whose key press
	## calls callback() while this mod is enabled. Dispatched by the loader's input
	## relay before the game sees the key, so no _input() code is needed. Ignored while
	## a menu is capturing a key, while the debug console is open and - unless
	## allow_while_typing is true - while a text field has focus.
	var stable_key: String = key if !key.is_empty() else loader._slug(label)
	_hotkeys.append({"key": stable_key, "cb": callback, "allow_typing": allow_while_typing})
	loader.register_control(mod_id, {"type": "keybind", "key": stable_key, "label": label, "default": default_keycode, "callback": Callable()})

func get_hotkey_code(label_or_key: String) -> int:
	## Keycode currently bound to one of this mod's hotkeys (KEY_NONE if unknown).
	for hk in _hotkeys:
		var k: String = str(hk.get("key", ""))
		if k == label_or_key or k == loader._slug(label_or_key):
			return int(loader.get_value(mod_id, k, KEY_NONE))
	return KEY_NONE

func clear_hotkeys() -> void:
	_hotkeys.clear()

func _dispatch_hotkeys(_event: InputEvent, keycode: int, typing: bool) -> bool:
	var fired: bool = false
	for hk in _hotkeys:
		if typing and !bool(hk.get("allow_typing", false)):
			continue
		var bound: int = int(loader.get_value(mod_id, str(hk.get("key", "")), KEY_NONE))
		if bound > KEY_NONE and bound == keycode:
			var cb: Callable = hk.get("cb", Callable())
			if cb.is_valid():
				if hk.has("interaction"):
					if is_menu_open() or is_item_menu_open() or get_tree().paused:
						continue
					var info: Dictionary = hk.interaction
					var hit := get_aim_target(info.distance, info.mask)
					if hit.is_empty():
						continue
					cb.call(hit)
					loader.emit_event("interaction_used", [mod_id, info.label])
				else:
					cb.call()
				fired = true
	return fired

func key_down(keycode: int) -> bool:
	## True while the key is held (loader-tracked, independent of the game's InputMap).
	return loader.is_key_down(keycode)

func key_pressed(keycode: int) -> bool:
	## True during the process frame in which the key went down (non-echo edge).
	return loader.was_key_pressed(keycode)

func key_released(keycode: int) -> bool:
	## True during the process frame in which the key went up.
	return loader.was_key_released(keycode)

func is_typing() -> bool:
	## True while a LineEdit / TextEdit has keyboard focus (chat, console, text fields).
	return loader.is_typing()

# ---------------------------------------------------------------- shared library sugar

func apply_local_outfit(data: Dictionary) -> bool:
	## ModUtil.apply_outfit on the local Human's layer manager.
	return MOD_UTIL_SCRIPT.apply_outfit(get_local_manager(), data)

func restore_local_outfit() -> bool:
	## ModUtil.restore_saved_outfit on the local Human.
	return MOD_UTIL_SCRIPT.restore_saved_outfit(get_local_human())

# ---------------------------------------------------------------- controls

func add_label(text: String) -> void:
	loader.register_control(mod_id, {"type": "label", "text": text})

func add_heading(text: String) -> void:
	loader.register_control(mod_id, {"type": "heading", "text": text})

func add_separator() -> void:
	loader.register_control(mod_id, {"type": "separator"})

func add_button(label: String, callback: Callable) -> void:
	loader.register_control(mod_id, {"type": "button", "label": label, "callback": callback})

func add_toggle(label: String, default_value: bool, callback: Callable = Callable(), key: String = "") -> void:
	loader.register_control(mod_id, {"type": "toggle", "key": key, "label": label, "default": default_value, "callback": callback})

func add_slider(label: String, min_value: float, max_value: float, step: float, default_value: float, callback: Callable = Callable(), key: String = "") -> void:
	loader.register_control(mod_id, {"type": "slider", "key": key, "label": label, "min": min_value, "max": max_value, "step": step, "default": default_value, "callback": callback})

func add_choice(label: String, options: Array, default_index: int, callback: Callable = Callable(), key: String = "") -> void:
	loader.register_control(mod_id, {"type": "choice", "key": key, "label": label, "options": options.duplicate(), "default": default_index, "callback": callback})

func add_text(label: String, default_value: String, callback: Callable = Callable(), key: String = "", placeholder: String = "") -> void:
	loader.register_control(mod_id, {"type": "text", "key": key, "label": label, "default": default_value, "placeholder": placeholder, "callback": callback})

func add_keybind(label: String, default_keycode: int, callback: Callable = Callable(), key: String = "") -> void:
	loader.register_control(mod_id, {"type": "keybind", "key": key, "label": label, "default": default_keycode, "callback": callback})

func add_color(label: String, default_color: Color, callback: Callable = Callable(), key: String = "") -> void:
	loader.register_control(mod_id, {"type": "color", "key": key, "label": label, "default": default_color, "callback": callback})

func add_custom(builder: Callable) -> void:
	## Inserts any Control you build into this mod's tab (MODS page and F9 panel).
	## builder() -> Control runs again whenever a menu is rebuilt, so read the mod's
	## current state inside it. Not persisted: keep the state in value controls or settings.
	loader.register_control(mod_id, {"type": "custom", "builder": builder})

# ---------------------------------------------------------------- timers (API 5)

func after(delay: float, callback: Callable) -> int:
	## Runs callback() once after `delay` seconds, only while this mod is enabled.
	## Returns a timer id (0 = refused); dropped automatically on disable / reload.
	return loader.add_mod_timer(mod_id, delay, callback, false)

func every(interval: float, callback: Callable, key: String = "") -> int:
	## Runs callback() every `interval` seconds while enabled. A non-empty `key`
	## replaces the previous timer with that key, so it is safe to call on every enable.
	return loader.add_mod_timer(mod_id, interval, callback, true, key)

func cancel_timer(id: int) -> void:
	loader.cancel_mod_timer(mod_id, id)

func cancel_timers(key: String = "") -> void:
	## Cancels this mod's timers with that key, or all of them when key is empty.
	loader.cancel_mod_timers(mod_id, key)

# ---------------------------------------------------------------- own settings

func get_setting(key: String, fallback = null):
	## Persistent per-mod setting (separate from control values), saved in modloader.cfg.
	return loader.get_mod_setting(mod_id, key, fallback)

func set_setting(key: String, value) -> void:
	loader.set_mod_setting(mod_id, key, value)

# ---------------------------------------------------------------- events

func connect_event(event_name: String, callback: Callable) -> void:
	## Subscribe to a loader event, e.g. "human_spawned", "level_loaded",
	## "lobby_joined", "local_killed", "mod_enabled", "player_spawned",
	## "settings_changed". The full list: MODDING.md ("Events") and
	## ModLoader.get_event_names().
	if !_event_subs.has(event_name):
		_event_subs[event_name] = []
	if !_event_subs[event_name].has(callback):
		_event_subs[event_name].append(callback)

func disconnect_event(event_name: String, callback: Callable) -> void:
	if _event_subs.has(event_name):
		_event_subs[event_name].erase(callback)

func clear_events() -> void:
	_event_subs.clear()

func _dispatch_event(event_name: String, args: Array) -> void:
	if _event_subs.has(event_name):
		for callback in _event_subs[event_name]:
			if callback is Callable and callback.is_valid():
				callback.callv(args)
	_on_event(event_name, args)

func _on_event(_event_name: String, _args: Array) -> void:
	## Optional catch-all override. Called for every emitted event.
	pass

# ---------------------------------------------------------------- game helpers

# ---------------------------------------------------------------- game menu integration

func add_menu_tab(title: String, builder: Callable) -> void:
	## Adds a tab + button to the main menu in the game's style (same shell as
	## the MODS page). builder(content: VBoxContainer) runs every time the tab
	## opens: add Controls to `content` or return a Control to append.
	## Owned tabs are removed automatically when this mod is disabled / reloaded.
	loader.add_main_menu_tab(title, builder, mod_id)

func add_pause_entry(label: String, callback: Callable) -> void:
	## Adds a CustomButton (game style) to the in-game pause menu. Only fires
	## while this mod is enabled; removed automatically when disabled / reloaded.
	loader.add_pause_menu_entry(label, callback, mod_id)

# ---------------------------------------------------------------- ModNet sugar (see NET_SYNC.md)

func net() -> Node:
	## The ModNet autoload (core mod-sync). Also usable directly as `ModNet`.
	return ModNet

func net_play_audio(event_id: String, stream_path: String, opts: Dictionary = {}) -> bool:
	## Syncs a custom audio event to modded peers. opts: loop, volume_db, pitch_scale,
	## spatial (3D), position (Vector3). Paths must exist under res://assets/ or res://mods/.
	return ModNet.play_audio(event_id, stream_path, opts)

func net_stop_audio(event_id: String) -> void:
	ModNet.stop_audio(event_id)

func net_visual_event(kind: String, position: Vector3 = Vector3.ZERO, params: Dictionary = {}) -> bool:
	## Broadcast a visual/marker event (name must be [A-Za-z0-9_.:-]). Delivered as
	## ModNet.visual_event_received + loader bus topics "modnet.visual.<kind>".
	return ModNet.visual_event(kind, position, params)

func net_map_event(event_name: String, params: Dictionary = {}) -> bool:
	## Broadcast a custom map/logic event. Delivered as ModNet.map_event_received +
	## loader bus topics "modnet.map.<name>".
	return ModNet.map_event(event_name, params)

func net_spawn_object(object_id: String, scene_path: String, pos: Vector3 = Vector3.ZERO, rot_y: float = 0.0) -> bool:
	## Spawns a local PackedScene by id on all synced peers (allowlisted res:// prefixes
	## objects/ mods/ levels/ assets/; path must exist locally). Remove with net_remove_object.
	return ModNet.spawn_object(object_id, scene_path, pos, rot_y)

func net_remove_object(object_id: String) -> void:
	ModNet.remove_object(object_id)

# ---------------------------------------------------------------- custom items (API 6)

func _full_item_key(item_key: String) -> String:
	var k: String = str(item_key)
	if k.contains(":"):
		return k
	return "%s:%s" % [mod_id, k]

func register_item(item_id: String, opts: Dictionary) -> bool:
	## Registers a custom item built from a model beside this mod (.glb / .gltf):
	##   register_item("cube", {"model": "cube.glb", "name": "Cube", "mass": 0.5})
	## The registry imports the model at runtime, mounts it on the vanilla base Item
	## (physics, pickup, hold, drop), fits a box collider from the model bounds and packs
	## the scene. Items live in a mod-namespaced table, NOT in Globals.object_list, and
	## spawn through ModNet (spawn_item). Dropped automatically on disable / reload.
	## Options: model (required), name, description, inventory_size, icon_type, mass,
	## carry_mass, hand ("L"/"R"), can_stow, max_bullets, zoom_fov, offset,
	## holding_offset, holding_rotation_offset, holding_aim_offset,
	## holding_aim_rotation_offset, throw_velocity_multiplier, use_offhand,
	## simulated_when_stowed, scale, model_offset, model_rotation (degrees), collision,
	## collision_scale, behavior ("melee" / "medicine" / "weapon"), behavior_opts,
	## script (custom .gd extending Item or res://mods/mod_item_base.gd), icon (.png),
	## effects (particle presets / overrides), particle_scene (.tscn).
	return bool(loader.register_mod_item(mod_id, str(item_id), opts))

func unregister_item(item_id: String) -> void:
	loader.unregister_mod_item(mod_id, str(item_id))

func register_item_manifest(file_name: String = "items.json") -> int:
	## Reads an item pack manifest from this mod's folder:
	##   {"items": [ {"id": "cube", "model": "cube.glb", "name": "Cube", ...}, ... ]}
	## and registers every entry. Returns how many items were registered.
	var path: String = mod_dir.path_join(str(file_name))
	if !FileAccess.file_exists(path):
		log_warn("item manifest not found: %s" % path)
		return 0
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	if !(parsed is Dictionary) or !(parsed.get("items") is Array):
		log_warn("item manifest must be JSON with an 'items' array: %s" % str(file_name))
		return 0
	var registered: int = 0
	for raw in parsed["items"]:
		if !(raw is Dictionary):
			continue
		var item_id: String = str(raw.get("id", ""))
		if item_id.is_empty():
			log_warn("item manifest entry without 'id' skipped")
			continue
		if register_item(item_id, raw):
			registered += 1
	return registered

func spawn_item(item_key: String, pos: Vector3, rot_y: float = 0.0, object_id: String = "") -> String:
	## Spawns one of this mod's items (short id like "cube", or full key) locally and on
	## synced peers running the same pack + item version. Clients without the pack spawn
	## nothing. Returns the object id (pass it to remove_item), or "" when refused.
	return str(loader.spawn_mod_item(_full_item_key(item_key), pos, rot_y, str(object_id)))

func remove_item(object_id: String) -> void:
	## Removes a spawned item (synced) by the object id returned from spawn_item().
	ModNet.remove_object(str(object_id))

func get_registered_items() -> Array:
	## Registry summaries of every registered custom item (key, owner, item_id, name,
	## description, hash, size, behavior, effects, particle_scene).
	return loader.get_registered_items()

func register_character(char_id: String, opts: Dictionary) -> bool:
	## Registers a whole-character model (.glb / .gltf) from this mod:
	##   register_character("block", {"model": "block.glb", "name": "Block",
	##       "mode": "rigid", "attach_bone": "hips", "fit_height": 1.8,
	##       "rotation": [0, 0, 0], "bone_map": {"hips": "#0", "head": "#5"}})
	## Modes: "rigid" (mount on a vanilla bone - works with any model), "retarget" (drive
	## the model's own Skeleton3D from the vanilla visual skeleton by matching bone names)
	## or "auto" (retarget when the core vanilla bones exist, otherwise rigid).
	## Other options: description, scale, fit_height, rotation/model_rotation (degrees,
	## most GLBs are Y-up / +Z forward and need [0, 0, 0]), offset/model_offset,
	## attach_bone ("hips" default), bone_map (vanilla bone -> custom bone name or
	## "#index"), first_person_visible (false), hide_vanilla (true). Dropped
	## automatically on disable / reload.
	return bool(loader.register_mod_character(mod_id, str(char_id), opts))

func unregister_character(char_id: String) -> void:
	loader.unregister_mod_character(mod_id, str(char_id))

func register_character_manifest(file_name: String = "characters.json") -> int:
	## Reads a character manifest from this mod's folder:
	##   {"characters": [ {"id": "block", "model": "block.glb", ...}, ... ]}
	## and registers every entry. Returns how many characters were registered.
	var path: String = mod_dir.path_join(str(file_name))
	if !FileAccess.file_exists(path):
		log_warn("character manifest not found: %s" % path)
		return 0
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	if !(parsed is Dictionary) or !(parsed.get("characters") is Array):
		log_warn("character manifest must be JSON with a 'characters' array: %s" % str(file_name))
		return 0
	var registered: int = 0
	for raw in parsed["characters"]:
		if !(raw is Dictionary):
			continue
		var char_id: String = str(raw.get("id", ""))
		if char_id.is_empty():
			log_warn("character manifest entry without 'id' skipped")
			continue
		if register_character(char_id, raw):
			registered += 1
	return registered

func get_registered_characters() -> Array:
	## Registry summaries of every registered custom character.
	return loader.get_registered_characters()

func apply_character(char_key: String, sync: bool = true) -> bool:
	## Applies one of this mod's characters to the local player (short id or full key).
	## Syncs the selection to synced peers that advertise this pack. Returns false when
	## the character is unknown / refused.
	var k: String = str(char_key)
	if !k.contains(":"):
		k = "%s:%s" % [mod_id, k]
	return bool(loader.apply_character(k, sync))

func clear_character(sync: bool = true) -> void:
	## Restores the local player's vanilla visual layers (and tells pack peers to clear).
	loader.clear_character(sync)

func is_character_active(char_key: String = "") -> bool:
	## True when the local player currently uses this mod's character (or any character
	## from this mod when char_key is empty).
	var active: String = str(loader.get_active_character_key())
	if active.is_empty():
		return false
	if str(char_key).is_empty():
		return active.begins_with(mod_id + ":")
	var k: String = str(char_key)
	if !k.contains(":"):
		k = "%s:%s" % [mod_id, k]
	return active == k

func validate_character(char_key: String) -> Dictionary:
	## Checks one of this mod's characters (model file + retarget bone requirements).
	var k: String = str(char_key)
	if !k.contains(":"):
		k = "%s:%s" % [mod_id, k]
	return loader.validate_mod_character(k)

func validate_item(item_key: String) -> Dictionary:
	## Checks one of this mod's items (scene + backing files). Short id ("cube") or full key.
	## Returns {"ok": bool, "problems": Array[String], "key": String, "hash": String}.
	return loader.validate_mod_item(_full_item_key(item_key))

# ---------------------------------------------------------------- emotes (API 6)

func register_emote(emote_id: String, opts: Dictionary) -> bool:
	## Registers an emote clip from this mod: a rigged, animated .glb / .gltf (Mixamo
	## "mixamorig_*" skeleton or bones named like the vanilla rig) beside the mod.
	##   register_emote("wave", {"model": "moves/wave.glb", "name": "Wave",
	##       "description": "...", "clip": "", "loop": true, "speed": 1.0})
	## The clip is sampled once into per-bone rotation deltas; play it with play_emote()
	## and it drives ANY Human - vanilla characters (cosmetic layers) and whole-character
	## GLB models (MOD_CHARACTERS) alike. Synced to synced peers that run this mod.
	## Dropped automatically on disable / reload.
	return bool(loader.register_mod_emote(mod_id, str(emote_id), opts))

func unregister_emote(emote_id: String) -> void:
	loader.unregister_mod_emote(mod_id, str(emote_id))

func get_registered_emotes() -> Array:
	## Registry summaries of every registered emote (key, owner, emote_id, name, hash, length, clip).
	return loader.get_registered_emotes()

func validate_emote(emote_key: String) -> Dictionary:
	## Checks one of this mod's emotes (short id or full key). Returns {"ok", "problems", "key", "hash"}.
	var k: String = str(emote_key)
	if !k.contains(":"):
		k = "%s:%s" % [mod_id, k]
	return loader.validate_mod_emote(k)

func play_emote(emote_key: String, sync: bool = true) -> bool:
	## Plays one of this mod's emotes on the local player (short id or full key).
	## Cancels on movement / action input, death or ragdoll. Returns false when unknown
	## or no live local character exists.
	var k: String = str(emote_key)
	if !k.contains(":"):
		k = "%s:%s" % [mod_id, k]
	return bool(loader.play_emote(k, sync))

func stop_emote(sync: bool = true) -> void:
	## Stops the local emote and restores the vanilla skeleton poses + IK.
	loader.stop_emote(sync)

func is_emoting(emote_key: String = "") -> bool:
	## True when the local player is playing an emote (from this mod when emote_key is
	## empty, or the given emote when provided).
	var active: String = str(loader.get_active_emote_key())
	if active.is_empty():
		return false
	if str(emote_key).is_empty():
		return active.begins_with(mod_id + ":")
	var k: String = str(emote_key)
	if !k.contains(":"):
		k = "%s:%s" % [mod_id, k]
	return active == k

func export_pack(dest_path: String = "") -> Dictionary:
	## Zips this mod's folder (mod.gd, items.json, models, scripts, icons, fx scenes) to
	## user://mod_exports/<mod_id>.zip (or dest_path under user://) for sharing.
	## Returns {"ok": bool, "path": String, "files": int, "error": String}.
	return loader.export_mod_pack(mod_id, str(dest_path))

func spawn_item_in_front(item_key: String, rot_y: float = -9999.0) -> String:
	## Spawns one of this mod's items ~1.4 m in front of the local camera (chest height),
	## facing the camera's yaw unless rot_y is given. Returns the object id, or "" when
	## refused / not in a match.
	return str(loader.spawn_item_in_front(_full_item_key(item_key), rot_y))

func open_item_menu() -> void:
	## Opens the core Items menu (game style): every registered item with a SPAWN button.
	loader.open_item_menu()

func close_item_menu() -> void:
	loader.close_item_menu()

func toggle_item_menu() -> void:
	loader.toggle_item_menu()

func is_item_menu_open() -> bool:
	return bool(loader.is_item_menu_open())

func is_menu_open() -> bool:
	## True while the F9 quick panel is open.
	return bool(loader.is_menu_open()) if loader.has_method("is_menu_open") else false

func push_mouse_override(holder: String = "") -> void:
	## Free the mouse cursor while your overlay is open (reference-counted by the loader
	## across the F9 panel, console, Items menu and other mods). Pair with
	## pop_mouse_override() on close; holder defaults to your mod_id.
	var h: String = holder if !holder.is_empty() else mod_id
	if loader != null and loader.has_method("push_mouse_override"):
		loader.push_mouse_override(h)

func pop_mouse_override(holder: String = "") -> void:
	var h: String = holder if !holder.is_empty() else mod_id
	if loader != null and loader.has_method("pop_mouse_override"):
		loader.pop_mouse_override(h)

func register_net_command(cmd: String, handler: Callable) -> void:
	## Registers a host->clients control command name + local handler(args: Dictionary, sender: int).
	## Only the modded host may send it; disabled owners are rejected.
	ModNet.register_command(cmd, handler, mod_id)

func send_net_command(cmd: String, args: Dictionary = {}) -> bool:
	## Host only: runs the registered command locally and sends it to every synced client.
	return ModNet.send_command(cmd, args)

func add_snapshot_provider(key: String, provider: Callable) -> void:
	## Host side: provider() returns a safe value included in late-join snapshots.
	ModNet.add_snapshot_provider(key, provider, mod_id)

func add_snapshot_consumer(key: String, consumer: Callable) -> void:
	## Client side: consumer(value) runs for each key in a received snapshot.
	ModNet.add_snapshot_consumer(key, consumer, mod_id)

func get_local_player():
	## Local Player node (always exists in a level), or null.
	if Globals.main == null or !is_instance_valid(Globals.main):
		return null
	if Globals.main.world == null:
		return null
	return Globals.get_player_by_id(Network.steam_id)

func get_local_human():
	## The local player's Human while inside a level, or null (also safe at boot).
	if Globals.main == null or !is_instance_valid(Globals.main):
		return null
	if Globals.main.world == null:
		return null
	return Globals.get_human_by_id(Network.steam_id)

func get_local_manager():
	## CosmeticLayerManager of the local Human, or null.
	var human = get_local_human()
	if human == null or !is_instance_valid(human):
		return null
	return human.visual_layer_manager

func get_level():
	if Globals.main == null or !is_instance_valid(Globals.main):
		return null
	if Globals.main.world == null:
		return null
	return Globals.get_level()

func get_gamemode():
	if Globals.main == null or !is_instance_valid(Globals.main):
		return null
	return Globals.gamemode

func is_in_level() -> bool:
	return get_level() != null

func is_offline() -> bool:
	return Network.is_offline_lobby

func is_host() -> bool:
	return Network.is_host

func key_matches(event: InputEvent, keycode: int) -> bool:
	## True for a pressed (non-echo) key event of the given keycode.
	return event is InputEventKey and event.pressed and !event.echo and (event.keycode == keycode or event.physical_keycode == keycode)

func log_msg(text: String) -> void:
	## Prints to stdout AND stores the line in this mod's log ring buffer (bottom of
	## the mod's tab, ModLoader.get_mod_logs) AND the debug console feed (category MOD).
	loader._record_mod_log(mod_id, text)
	if loader.has_method("log_activity"):
		loader.log_activity("MOD", "[%s] %s" % [mod_id, text], false)
	print("[%s] %s" % [mod_name, text])

func log_warn(text: String) -> void:
	## Same as log_msg but prefixed WARN in the buffer, routed to push_warning and
	## logged in the console feed as WARN.
	loader._record_mod_log(mod_id, "WARN: " + text)
	if loader.has_method("log_activity"):
		loader.log_activity("WARN", "[%s] %s" % [mod_id, text], false)
	push_warning("[%s] %s" % [mod_name, text])

func log_error(text: String) -> void:
	## Same as log_warn but routed to push_error and logged in the console feed as ERR.
	loader._record_mod_log(mod_id, "ERR: " + text)
	if loader.has_method("log_activity"):
		loader.log_activity("ERR", "[%s] %s" % [mod_id, text], false)
	push_error("[%s] %s" % [mod_name, text])

# ---------------------------------------------------------------- debug console + status (API 4)

func log_activity(cat: String, text: String, echo: bool = false) -> void:
	## Writes a line to the debug console feed under your own category (e.g. "AI",
	## "NET"). echo=true also prints it to stdout. Bursts are rate limited by the loader.
	if loader.has_method("log_activity"):
		loader.log_activity(cat, "[%s] %s" % [mod_id, text], echo)

func open_console() -> void:
	if loader.has_method("open_console"):
		loader.open_console()

func close_console() -> void:
	if loader.has_method("close_console"):
		loader.close_console()

func toggle_console() -> void:
	if loader.has_method("toggle_console"):
		loader.toggle_console()

func is_console_open() -> bool:
	return bool(loader.is_console_open()) if loader.has_method("is_console_open") else false

func run_console(command: String) -> String:
	## Runs one debug-console command (see `help`) and returns its response text.
	return str(loader.run_console_command(command)) if loader.has_method("run_console_command") else ""

func get_debug_status() -> Dictionary:
	## Snapshot of engine / loader / game / modnet / events / players (the console's status pane).
	return loader.get_debug_status() if loader.has_method("get_debug_status") else {}

func get_debug_status_text() -> String:
	return str(loader.get_debug_status_text()) if loader.has_method("get_debug_status_text") else ""

func get_mod_status(id: String = "") -> Dictionary:
	## Status of one mod (yours when id is empty): active, enabled, reason, controls...
	return loader.get_mod_status(id if !id.is_empty() else mod_id) if loader.has_method("get_mod_status") else {}

func get_event_counts() -> Dictionary:
	## core event name -> how often it was emitted since the last mods reload.
	return loader.get_event_counts() if loader.has_method("get_event_counts") else {}

func toast(text: String) -> void:
	## In-game tip popup in the game's own Overlay style.
	if Overlay != null and Overlay.has_method("add_tip_to_queue"):
		Overlay.add_tip_to_queue(text)

# ---------------------------------------------------------------- console + status (API 5)

func register_console_command(name: String, callback: Callable, help_text: String = "") -> bool:
	## Adds a command to the F2 debug console: callback(args: PackedStringArray) -> String.
	## Listed by `help`; refused for built-in names; dropped when this mod is disabled
	## or reloaded, so register it in _on_enable().
	return loader.register_console_command(name, callback, help_text, mod_id)

func unregister_console_command(name: String) -> void:
	loader.unregister_console_command(name, mod_id)

func register_status_provider(title: String, callback: Callable) -> bool:
	## Adds a section to the console's status pane: callback() -> String (several
	## lines allowed), refreshed with the pane. Keep it cheap; dropped on disable / reload.
	return loader.register_status_provider(title, callback, mod_id)

# ---------------------------------------------------------------- workshop hooks + engine access (API 8)

func register_hook(hook_name: String, callback: Callable, priority: int = 0) -> bool:
	## Subscribes to a loader hook: callback(ctx: Dictionary). ctx = {name, args, result,
	## cancelled, mod_id}; mutate ctx.args / ctx.result, set ctx.cancelled = true to stop
	## the remaining handlers. Built-in hooks: "frame" [delta], "physics_frame" [delta],
	## "console_input" [line] (edit ctx.args[0], or cancel with an optional ctx.result) and
	## "event:<event_name>" (runs before the event reaches subscribers; cancelled suppresses
	## it). Higher priority runs first. Dropped automatically on disable / reload.
	return loader.register_hook(mod_id, hook_name, callback, priority) if loader != null and loader.has_method("register_hook") else false

func unregister_hook(hook_name: String, callback: Callable) -> bool:
	return bool(loader.unregister_hook(mod_id, hook_name, callback)) if loader != null and loader.has_method("unregister_hook") else false

func clear_hooks() -> void:
	if loader != null and loader.has_method("clear_hooks"):
		loader.clear_hooks(mod_id)

func get_hook_count(hook_name: String = "") -> int:
	return int(loader.get_hook_count(hook_name)) if loader != null and loader.has_method("get_hook_count") else 0

func get_scene_root() -> Node:
	## The live game's /root Window. Use get_game_node("/root/...") for autoloads and paths.
	## (Mods are Nodes, so get_tree() is inherited from Node.)
	var t: SceneTree = get_tree() if is_inside_tree() else null
	return t.root if t != null else null

func get_autoload(autoload_name: String) -> Node:
	## Any game autoload by name: get_autoload("Network"), get_autoload("Globals"), ...
	var root: Node = get_scene_root()
	if root == null or autoload_name.is_empty():
		return null
	return root.get_node_or_null("/root/" + autoload_name)

func get_game_node(path: String) -> Node:
	## Any node in the live game tree by absolute path, e.g. "/root/Globals/main/world".
	var root: Node = get_scene_root()
	if root == null or path.is_empty():
		return null
	return root.get_node_or_null(path)

func get_nodes_in_group(group: String) -> Array:
	var t: SceneTree = get_tree() if is_inside_tree() else null
	return t.get_nodes_in_group(group) if t != null else []

func instantiate_scene(path: String) -> Node:
	## Loads a PackedScene (vanilla or your own) and returns a fresh instance, or null.
	if !ResourceLoader.exists(path):
		log_warn("instantiate_scene: scene not found: " + path)
		return null
	var ps: PackedScene = load(path) as PackedScene
	if ps == null:
		log_warn("instantiate_scene: not a PackedScene: " + path)
		return null
	return ps.instantiate()

func add_engine_node(node: Node, parent: Node = null, node_name: String = "") -> Node:
	## Adds an unparented node you created to the live tree (default parent is the current scene).
	## Freed automatically when the mod is disabled or reloaded. Returns the node or null.
	return loader.add_engine_node(mod_id, node, parent, node_name) if loader != null and loader.has_method("add_engine_node") else null

func get_engine_nodes() -> Array:
	return loader.get_engine_nodes(mod_id) if loader != null and loader.has_method("get_engine_nodes") else []

# ---------------------------------------------------------------- lifecycle

func _on_tick(_delta: float) -> void:
	## Optional (API 8): called every idle frame while the mod is enabled.
	pass

func _on_physics_tick(_delta: float) -> void:
	## Optional (API 8): called every physics frame while the mod is enabled.
	pass

func _on_config_migrate(_from_version: int, _to_version: int) -> void:
	## Optional: called once when this mod's stored config version is older than
	## `config_version`. Adjust stored control values here via loader.set_value_silent
	## (or delete stale keys) before the loader replays them.
	pass

func _on_enable() -> void:
	pass

func _on_disable() -> void:
	pass

func _on_control(_key: String, _value) -> void:
	pass


# API 8. Local presentation and interaction helpers.
func get_settings() -> Dictionary:
	return loader.mod_settings.get(mod_id, {}).duplicate(true)

func update_settings(changes: Dictionary) -> bool:
	return loader.update_mod_settings(mod_id, changes)

func get_peer_diagnostics() -> Array:
	return loader.get_peer_diagnostics()

func get_hook_timings() -> Dictionary:
	var out := {}
	var entries: Dictionary = loader.get_hook_timings()
	for key in entries:
		if key.begins_with(mod_id + " / "):
			out[key.trim_prefix(mod_id + " / ")] = entries[key]
	return out

func set_expression(shape: String, weight: float) -> bool:
	return loader.set_local_expression(shape, weight)

func add_meter(label: String, read_value: Callable, maximum: float = 100.0) -> void:
	if !read_value.is_valid() or !is_finite(maximum) or maximum <= 0.0:
		return
	add_custom(func():
		var row := HBoxContainer.new()
		var title := Label.new()
		title.text = label
		row.add_child(title)
		var meter := ProgressBar.new()
		meter.max_value = maximum
		meter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(meter)
		var timer := Timer.new()
		timer.wait_time = 0.2
		timer.autostart = true
		timer.timeout.connect(func():
			if !meter.is_visible_in_tree() or !read_value.is_valid():
				return
			var n = read_value.call()
			if (n is float or n is int) and is_finite(n):
				meter.value = n)
		row.add_child(timer)
		return row)

func add_actions(actions: Dictionary) -> void:
	var buttons := actions.duplicate()
	add_custom(func():
		var row := HFlowContainer.new()
		for title in buttons:
			var cb = buttons[title]
			if cb is Callable and cb.is_valid():
				var button := Button.new()
				button.text = str(title)
				button.pressed.connect(cb)
				row.add_child(button)
		return row)

func get_aim_target(distance: float = 3.0, mask: int = 0xffffffff) -> Dictionary:
	var human = get_local_human()
	if !is_instance_valid(human) or !is_finite(distance) or distance <= 0.0:
		return {}
	var camera := get_viewport().get_camera_3d()
	if camera == null or !camera.is_inside_tree():
		return {}
	var origin := camera.global_position
	var end := origin - camera.global_basis.z * minf(distance, 100.0)
	var query := PhysicsRayQueryParameters3D.create(origin, end, mask)
	var exclude: Array[RID] = []
	if human is CollisionObject3D:
		exclude.append(human.get_rid())
	for child in human.find_children("*", "CollisionObject3D", true, false):
		exclude.append(child.get_rid())
	query.exclude = exclude
	return camera.get_world_3d().direct_space_state.intersect_ray(query)

func add_interaction(label: String, keycode: int, callback: Callable, distance: float = 3.0, mask: int = 0xffffffff) -> void:
	if !callback.is_valid() or !is_finite(distance) or distance <= 0.0:
		return
	add_hotkey(label, keycode, callback)
	_hotkeys.back()["interaction"] = {"distance": distance, "mask": mask, "label": label}

func has_capability(feature: String) -> bool:
	return loader != null and loader.has_method("has_capability") and loader.has_capability(feature)

func read_data(slot: String, version: int = 0, migrations: Dictionary = {}) -> Dictionary:
	return loader.data_store.read_data(_data_owner(), slot, version, migrations)

func write_data(slot: String, data: Dictionary, version: int = 1) -> Dictionary:
	return loader.data_store.write_data(_data_owner(), slot, data, version)

func delete_data(slot: String) -> Dictionary:
	return loader.data_store.delete_data(_data_owner(), slot)

func list_data() -> Array[String]:
	return loader.data_store.list_data(_data_owner())

func _data_owner() -> String:
	return "mod_" + mod_id.sha256_text()

func require_peer(requirements: Dictionary) -> Dictionary:
	return ModNet.register_compatibility_requirements(mod_id, requirements)
