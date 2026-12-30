extends RefCounted
## ModItems - runtime registry for mod-authored items (core API v6).
##
## A mod registers an item from a model file (.glb / .gltf). The registry imports the
## model at runtime (GLTFDocument), mounts it on the vanilla base item scene
## (res://objects/items/item.tscn), fits a box collider to the model bounds, applies the
## item's settings, optionally attaches a behaviour (vanilla melee / medicine template or
## a custom script extending Item), packs the tree into a PackedScene and keeps it in a
## mod-namespaced table (key "<mod_id>:<item_id>").
##
## Registered items are NEVER written into Globals.object_list. The vanilla spawner turns
## an unknown id into the fallback "box" on clients without the mod, so mod items spawn
## through ModNet's object channel instead (ModNet.spawn_item): clients that run the
## same pack see the item, clients without it get nothing.
##
## Teardown: ModLoader._unregister_modnet_owner() calls unregister_owner() when a mod is
## disabled, reloaded or re-enabled.

const BASE_ITEM_SCENE: String = "res://objects/items/item.tscn"
const ITEM_BASE_SCRIPT: String = "res://objects/items/item.gd"
const MELEE_SCRIPT: String = "res://objects/items/melee/melee.gd"
const MEDICINE_SCRIPT: String = "res://objects/items/medical/medicine.gd"
const WEAPON_BASE_SCENE: String = "res://objects/items/weapons/weapon.tscn"
const WEAPON_TEMPLATE_SCRIPT: String = "res://mods/mod_item_weapon.gd"
const DYNAMIC_AUDIO_SCRIPT: String = "res://tools/audio/dynamic_audio_player.gd"
const FX_SCRIPT: String = "res://mods/mod_item_fx.gd"
const MELEE_WOOSH_SOUND: String = "res://assets/audio/item/melee_woosh.ogg"
const MEDICINE_USE_SOUND: String = "res://assets/audio/item/medicine_inject.ogg"
const MEDICINE_LOOP_SOUND: String = "res://assets/audio/item/bandage_wrap.ogg"
const MODEL_EXTS: Array[String] = ["glb", "gltf"]
const ICON_EXTS: Array[String] = ["png", "webp", "jpg", "jpeg"]
const SOUND_EXTS: Array[String] = ["ogg", "wav", "mp3"]
const BEHAVIORS: Array[String] = ["melee", "medicine", "weapon"]
const EFFECTS: Array[String] = ["swing_trail", "heal_puff", "idle_glow", "muzzle_flash", "throw_trail"]
const DAMAGE_TYPES: Array[String] = ["bruise", "sharp", "burn", "burn_passive", "grenade", "gas", "trauma"]
const HEAL_TYPES: Array[String] = ["bandage", "medkit", "passive", "stimulant", "poison"]
const BULLET_TYPES: Array[String] = ["pistol", "intermediate_light", "intermediate_heavy", "intermediate_subsonic", "rifle", "pellet", "grenade", "rocket", "fragment", "stundart", "traumatic", "nail"]
const FX_OPT_KEYS: Array[String] = ["color", "amount", "lifetime", "size", "speed_min", "speed_max", "gravity", "spread", "radius", "scale_min", "scale_max", "direction", "one_shot", "local_coords"]
const ITEM_ID_MAX: int = 32
const NAME_MAX: int = 48
const DESC_MAX: int = 240
const ICON_TYPES: Array[String] = ["generic", "big_gun", "small_gun", "ammo", "utility", "medicine", "blunt_melee", "sharp_melee", "shield"]

static var _items: Dictionary = {}    # key -> entry
static var _keys: Array = []          # registration order


# ---------------------------------------------------------------- registry

static func item_key(owner: String, item_id: String) -> String:
	return "%s:%s" % [owner, item_id]

static func _valid_item_id(s: String) -> bool:
	if s.is_empty() or s.length() > ITEM_ID_MAX:
		return false
	for ch in s:
		var ok: bool = (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-"
		if !ok:
			return false
	return true

static func _fail(msg: String) -> Dictionary:
	return {"ok": false, "error": msg}

static func register(owner: String, item_id: String, opts: Dictionary, mod_dir: String) -> Dictionary:
	## Registers one item. Returns {"ok": bool, "error": String, "key": String, "hash": String}.
	if owner.is_empty() or owner.length() > 64:
		return _fail("invalid mod id")
	if !_valid_item_id(item_id):
		return _fail("item id must be 1-%d chars of A-Z a-z 0-9 _ -" % ITEM_ID_MAX)
	if !(opts is Dictionary):
		return _fail("options must be a Dictionary")
	var key: String = item_key(owner, item_id)
	if _items.has(key):
		return _fail("item '%s' is already registered (unregister it first)" % key)
	var model_rel: String = str(opts.get("model", ""))
	if model_rel.is_empty():
		return _fail("missing 'model' (a .glb / .gltf file beside the mod)")
	var ext: String = model_rel.get_extension().to_lower()
	if !MODEL_EXTS.has(ext):
		if ext == "obj" or ext == "fbx" or ext == "dae" or ext == "blend":
			return _fail("'.%s' cannot be imported at runtime - convert the model to .glb first" % ext)
		return _fail("model must be a .glb or .gltf file (got '.%s')" % ext)
	var full_model: String = _resolve_asset_path(model_rel, mod_dir)
	if full_model.is_empty():
		return _fail("model path must stay beside the mod (no '..' or drive paths): %s" % model_rel)
	if !FileAccess.file_exists(full_model):
		return _fail("model file not found: %s" % model_rel)
	var cfg: Dictionary = _sanitize_opts(opts)
	if cfg.has("error"):
		return _fail(str(cfg.error))
	# custom behaviour script (must extend Item)
	var script_rel: String = str(cfg.get("script", ""))
	var full_script: String = ""
	var script_obj: GDScript = null
	if !script_rel.is_empty():
		if script_rel.get_extension().to_lower() != "gd":
			return _fail("script must be a .gd file: %s" % script_rel)
		full_script = _resolve_asset_path(script_rel, mod_dir)
		if full_script.is_empty() or !FileAccess.file_exists(full_script):
			return _fail("script file not found: %s" % script_rel)
		var loaded = ResourceLoader.load(full_script, "", ResourceLoader.CACHE_MODE_IGNORE)
		if !(loaded is GDScript) or !_script_extends_item(loaded):
			return _fail("script %s must extend res://objects/items/item.gd (Item)" % script_rel)
		script_obj = loaded
	# optional custom particle scene (must contain at least one GPUParticles3D)
	var particle_scene_rel: String = str(cfg.get("particle_scene", ""))
	var full_particle_scene: String = ""
	if !particle_scene_rel.is_empty():
		full_particle_scene = _resolve_asset_path(particle_scene_rel, mod_dir)
		if full_particle_scene.is_empty() or !FileAccess.file_exists(full_particle_scene):
			return _fail("particle_scene file not found: %s" % particle_scene_rel)
		var fx_res = ResourceLoader.load(full_particle_scene, "", ResourceLoader.CACHE_MODE_IGNORE)
		if !(fx_res is PackedScene):
			return _fail("particle_scene is not a PackedScene: %s" % particle_scene_rel)
		var fx_test = (fx_res as PackedScene).instantiate()
		var fx_has: bool = fx_test != null and _has_particles(fx_test)
		if fx_test != null:
			fx_test.free()
		if !fx_has:
			return _fail("particle_scene must contain a GPUParticles3D: %s" % particle_scene_rel)
	# optional icon texture
	var icon_rel: String = str(cfg.get("icon", ""))
	var full_icon: String = ""
	var icon_tex: Texture2D = null
	if !icon_rel.is_empty():
		if !ICON_EXTS.has(icon_rel.get_extension().to_lower()):
			return _fail("icon must be a .png / .webp / .jpg file: %s" % icon_rel)
		full_icon = _resolve_asset_path(icon_rel, mod_dir)
		if full_icon.is_empty() or !FileAccess.file_exists(full_icon):
			return _fail("icon file not found: %s" % icon_rel)
		var img: Image = Image.new()
		var ierr: int = img.load(full_icon)
		if ierr != OK or img.is_empty():
			return _fail("icon could not be loaded (error %d): %s" % [ierr, icon_rel])
		icon_tex = ImageTexture.create_from_image(img)
	var built: Dictionary = _build_scene(item_id, cfg, full_model, mod_dir, script_obj)
	if !bool(built.get("ok", false)):
		return _fail(str(built.get("error", "scene build failed")))
	var model_md5: String = FileAccess.get_md5(full_model)
	if model_md5.is_empty():
		return _fail("could not hash model file")
	var hash_input: String = "%s|%s|%s" % [item_id, model_md5, JSON.stringify(cfg)]
	if !full_script.is_empty():
		hash_input += "|" + FileAccess.get_md5(full_script)
	if !full_icon.is_empty():
		hash_input += "|" + FileAccess.get_md5(full_icon)
	if !full_particle_scene.is_empty():
		hash_input += "|" + FileAccess.get_md5(full_particle_scene)
	var content_hash: String = hash_input.sha256_text().substr(0, 12)
	var entry: Dictionary = {
		"key": key,
		"owner": owner,
		"item_id": item_id,
		"name": str(cfg.name),
		"description": str(cfg.description),
		"hash": content_hash,
		"scene": built.scene,
		"aabb": built.aabb,
		"size": built.aabb.size,
		"model": model_rel,
		"behavior": str(cfg.get("behavior", "")),
		"script": script_rel,
		"icon": icon_tex,
		"effects": cfg.get("effects", []),
		"particle_scene": particle_scene_rel,
		"mod_dir": mod_dir,
		"model_path": full_model,
		"script_path": full_script,
		"icon_path": full_icon,
		"particle_scene_path": full_particle_scene,
	}
	_items[key] = entry
	_keys.append(key)
	return {"ok": true, "error": "", "key": key, "hash": content_hash, "aabb": built.aabb}

static func unregister(owner: String, item_id: String) -> bool:
	var key: String = item_key(owner, item_id)
	if !_items.has(key):
		return false
	_items.erase(key)
	_keys.erase(key)
	return true

static func unregister_owner(owner: String) -> int:
	var removed: int = 0
	for key in _keys.duplicate():
		var e = _items.get(key)
		if e is Dictionary and str(e.get("owner", "")) == owner:
			_items.erase(key)
			_keys.erase(key)
			removed += 1
	return removed

static func clear_all() -> void:
	_items.clear()
	_keys.clear()

static func has_key(key: String) -> bool:
	return _items.has(key)

static func get_entry(key: String) -> Dictionary:
	var e = _items.get(key)
	return e if e is Dictionary else {}

static func get_all() -> Array:
	var out: Array = []
	for key in _keys:
		if !_items.has(key):
			continue
		var e: Dictionary = _items[key]
		var fx_names: Array = []
		for fx in e.get("effects", []):
			if fx is Dictionary:
				fx_names.append(str(fx.get("name", "")))
		out.append({
			"key": str(key),
			"owner": str(e.get("owner", "")),
			"item_id": str(e.get("item_id", "")),
			"name": str(e.get("name", "")),
			"description": str(e.get("description", "")),
			"hash": str(e.get("hash", "")),
			"size": e.get("size", Vector3.ZERO),
			"behavior": str(e.get("behavior", "")),
			"effects": fx_names,
			"particle_scene": str(e.get("particle_scene", "")),
			"icon": e.get("icon"),
		})
	return out

static func count() -> int:
	return _items.size()

static func validate_key(key: String) -> Dictionary:
	## Checks a registered item's live scene and backing files. Returns
	## {"ok": bool, "problems": Array[String], "key": String, "hash": String}.
	var e = _items.get(key)
	if !(e is Dictionary):
		return {"ok": false, "problems": ["not registered"], "key": key, "hash": ""}
	var problems: Array = []
	if !(e.get("scene") is PackedScene):
		problems.append("scene missing")
	var mp: String = str(e.get("model_path", ""))
	if mp.is_empty() or !FileAccess.file_exists(mp):
		problems.append("model file missing: %s" % str(e.get("model", "")))
	var sp: String = str(e.get("script_path", ""))
	if !sp.is_empty() and !FileAccess.file_exists(sp):
		problems.append("script file missing: %s" % str(e.get("script", "")))
	var ip: String = str(e.get("icon_path", ""))
	if !ip.is_empty() and !FileAccess.file_exists(ip):
		problems.append("icon file missing")
	var fp: String = str(e.get("particle_scene_path", ""))
	if !fp.is_empty() and !FileAccess.file_exists(fp):
		problems.append("particle_scene missing: %s" % str(e.get("particle_scene", "")))
	var beh: String = str(e.get("behavior", ""))
	if !beh.is_empty() and !BEHAVIORS.has(beh):
		problems.append("unknown behavior: %s" % beh)
	if str(e.get("hash", "")).length() != 12:
		problems.append("bad content hash")
	return {"ok": problems.is_empty(), "problems": problems, "key": key, "hash": str(e.get("hash", ""))}


# ---------------------------------------------------------------- options

static func _num(d: Dictionary, k: String, def: float, lo: float, hi: float) -> float:
	var v = d.get(k, def)
	if v is int or v is float:
		var f: float = float(v)
		if is_finite(f):
			return clampf(f, lo, hi)
	return def

static func _vec3(value, fallback: Vector3) -> Vector3:
	if value is Vector3:
		return value if value.is_finite() else fallback
	if value is Array and value.size() == 3:
		var a = value[0]
		var b = value[1]
		var c = value[2]
		if (a is int or a is float) and (b is int or b is float) and (c is int or c is float):
			var v: Vector3 = Vector3(float(a), float(b), float(c))
			if v.is_finite():
				return v
	return fallback

static func _enum_index(raw, names: Array, what: String) -> Dictionary:
	if raw is String:
		var found: int = names.find(str(raw).to_lower())
		if found < 0:
			return {"error": "unknown %s '%s' (use one of %s)" % [what, str(raw), str(names)]}
		return {"value": found}
	if raw is int or raw is float:
		return {"value": clampi(int(raw), 0, names.size() - 1)}
	return {"value": 0}

static func _sanitize_opts(opts: Dictionary) -> Dictionary:
	var name_raw: String = str(opts.get("name", opts.get("inventory_name", ""))).strip_edges()
	var desc_raw: String = str(opts.get("description", "")).strip_edges()
	var icon_raw = opts.get("icon_type", 0)
	var icon_idx: int = 0
	if icon_raw is String:
		var found: int = ICON_TYPES.find(str(icon_raw))
		if found < 0:
			return {"error": "unknown icon_type '%s' (use one of %s)" % [str(icon_raw), str(ICON_TYPES)]}
		icon_idx = found
	elif icon_raw is int or icon_raw is float:
		icon_idx = clampi(int(icon_raw), 0, ICON_TYPES.size() - 1)
	var hand: String = str(opts.get("hand", opts.get("preferred_hand", "R"))).to_upper()
	if hand != "L" and hand != "R":
		return {"error": "hand must be 'L' or 'R'"}
	var behavior: String = str(opts.get("behavior", "")).to_lower()
	if !behavior.is_empty() and !BEHAVIORS.has(behavior):
		return {"error": "unknown behavior '%s' (use 'melee', 'medicine', 'weapon', or a 'script')" % behavior}
	var script_rel: String = str(opts.get("script", ""))
	if !behavior.is_empty() and !script_rel.is_empty():
		return {"error": "use either 'behavior' or 'script', not both"}
	var icon_rel: String = str(opts.get("icon", ""))
	if !icon_rel.is_empty() and icon_rel.contains(".."):
		return {"error": "icon path must stay beside the mod"}
	var eff_parsed: Dictionary = _parse_effects(opts.get("effects", null))
	if eff_parsed.has("error"):
		return {"error": str(eff_parsed.error)}
	var effects_list: Array = eff_parsed.get("value", [])
	var particle_scene_rel: String = str(opts.get("particle_scene", ""))
	if !particle_scene_rel.is_empty():
		var ps_ext: String = particle_scene_rel.get_extension().to_lower()
		if ps_ext != "tscn" and ps_ext != "scn":
			return {"error": "particle_scene must be a .tscn / .scn file: %s" % particle_scene_rel}
		if particle_scene_rel.contains(".."):
			return {"error": "particle_scene path must stay beside the mod"}
	var bo_raw = opts.get("behavior_opts", {})
	if !(bo_raw is Dictionary):
		bo_raw = {}
	var bo: Dictionary = {}
	if behavior == "melee":
		var dt: Dictionary = _enum_index(bo_raw.get("damage_type", "bruise"), DAMAGE_TYPES, "damage_type")
		if dt.has("error"):
			return {"error": str(dt.error)}
		bo = {
			"damage": _num(bo_raw, "damage", 1.0, 0.0, 50.0),
			"knockback": _num(bo_raw, "knockback", 4.0, 0.0, 50.0),
			"bounceback": _num(bo_raw, "bounceback", 2.0, 0.0, 50.0),
			"swing_duration": _num(bo_raw, "swing_duration", 0.5, 0.0, 5.0),
			"swing_rest_duration": _num(bo_raw, "swing_rest_duration", 0.5, 0.0, 5.0),
			"damage_speed_threshold": _num(bo_raw, "damage_speed_threshold", 4.0, 0.1, 100.0),
			"damage_type": int(dt.value),
			"damage_effect": str(bo_raw.get("damage_effect", "impact_body_intense")).left(48),
			"swing_rotation_offset": _vec3(bo_raw.get("swing_rotation_offset", null), Vector3.ZERO),
			"sound": str(bo_raw.get("sound", bo_raw.get("woosh_sound", ""))).left(120),
		}
	elif behavior == "medicine":
		var ht: Dictionary = _enum_index(bo_raw.get("heal_type", bo_raw.get("type", "bandage")), HEAL_TYPES, "heal_type")
		if ht.has("error"):
			return {"error": str(ht.error)}
		bo = {
			"use_time": _num(bo_raw, "use_time", 3.0, 0.1, 60.0),
			"heal_type": int(ht.value),
			"sound": str(bo_raw.get("sound", "")).left(120),
			"loop_sound": str(bo_raw.get("loop_sound", "")).left(120),
		}
	elif behavior == "weapon":
		var bt: Dictionary = _enum_index(bo_raw.get("bullet_type", "intermediate_light"), BULLET_TYPES, "bullet_type")
		if bt.has("error"):
			return {"error": str(bt.error)}
		bo = {
			"automatic": bool(bo_raw.get("automatic", true)),
			"bullet_type": int(bt.value),
			"bullet_velocity": _num(bo_raw, "bullet_velocity", 100.0, 5.0, 1000.0),
			"bullet_damage_multiplier": _num(bo_raw, "bullet_damage_multiplier", 1.0, 0.0, 100.0),
			"bullet_spread": _num(bo_raw, "bullet_spread", 0.2, 0.0, 45.0),
			"recoil": _num(bo_raw, "recoil", 15.0, 0.0, 200.0),
			"firing_speed": _num(bo_raw, "firing_speed", 0.1, 0.01, 5.0),
			"chambering_speed": _num(bo_raw, "chambering_speed", 0.4, 0.01, 5.0),
			"mag_insert_speed": _num(bo_raw, "mag_insert_speed", 0.4, 0.01, 5.0),
			"bullets_per_shot": clampi(int(_num(bo_raw, "bullets_per_shot", 1.0, 1.0, 32.0)), 1, 32),
			"magazine_size": clampi(int(_num(bo_raw, "magazine_size", 12.0, 1.0, 999.0)), 1, 999),
			"reload_time": _num(bo_raw, "reload_time", 1.6, 0.1, 10.0),
			"muzzle_flash_effect": str(bo_raw.get("muzzle_flash_effect", "muzzle_flash_suchka")).left(64),
			"bullet_casing_effect_override": str(bo_raw.get("bullet_casing_effect_override", "")).left(64),
			"muzzle_offset": _vec3(bo_raw.get("muzzle_offset", null), Vector3.ZERO) if (bo_raw.has("muzzle_offset") and bo_raw.get("muzzle_offset") != null) else null,
			"ejection_offset": _vec3(bo_raw.get("ejection_offset", null), Vector3.ZERO) if (bo_raw.has("ejection_offset") and bo_raw.get("ejection_offset") != null) else null,
			"magazine_offset": _vec3(bo_raw.get("magazine_offset", null), Vector3.ZERO) if (bo_raw.has("magazine_offset") and bo_raw.get("magazine_offset") != null) else null,
			"rack_offset": _vec3(bo_raw.get("rack_offset", null), Vector3.ZERO) if (bo_raw.has("rack_offset") and bo_raw.get("rack_offset") != null) else null,
		}
	var max_bullets_val: int = clampi(int(_num(opts, "max_bullets", 1.0, 0.0, 999.0)), 0, 999)
	if behavior == "weapon":
		max_bullets_val = int(bo.get("magazine_size", 12))
	var cfg: Dictionary = {
		"name": name_raw.left(NAME_MAX) if !name_raw.is_empty() else "",
		"description": desc_raw.left(DESC_MAX),
		"inventory_size": clampi(int(_num(opts, "inventory_size", 1.0, 1.0, 12.0)), 1, 12),
		"icon_type": icon_idx,
		"mass": _num(opts, "mass", 0.45, 0.01, 500.0),
		"carry_mass": _num(opts, "carry_mass", 1.5, 0.0, 500.0),
		"hand": hand,
		"can_stow": bool(opts.get("can_stow", true)),
		"max_bullets": max_bullets_val,
		"zoom_fov": _num(opts, "zoom_fov", 40.0, 10.0, 120.0),
		"throw_velocity_multiplier": _num(opts, "throw_velocity_multiplier", 1.0, 0.1, 10.0),
		"simulated_when_stowed": bool(opts.get("simulated_when_stowed", false)),
		"use_offhand": bool(opts.get("use_offhand", false)),
		"offset": _vec3(opts.get("offset", null), Vector3(0.02, 0.02, 0.121)),
		"holding_offset": _vec3(opts.get("holding_offset", null), Vector3.ZERO),
		"holding_rotation_offset": _vec3(opts.get("holding_rotation_offset", null), Vector3.ZERO),
		"holding_aim_offset": _vec3(opts.get("holding_aim_offset", null), Vector3.ZERO),
		"holding_aim_rotation_offset": _vec3(opts.get("holding_aim_rotation_offset", null), Vector3.ZERO),
		"scale": _num(opts, "scale", 1.0, 0.01, 100.0),
		"model_offset": _vec3(opts.get("model_offset", null), Vector3.ZERO),
		"model_rotation": _vec3(opts.get("model_rotation", null), Vector3.ZERO),
		"collision": bool(opts.get("collision", true)),
		"collision_scale": _num(opts, "collision_scale", 1.0, 0.1, 4.0),
		"behavior": behavior,
		"script": script_rel,
		"behavior_opts": bo,
		"icon": icon_rel,
		"effects": effects_list,
		"particle_scene": particle_scene_rel,
	}
	return cfg

static func _parse_effects(raw) -> Dictionary:
	## Accepts a preset name, ["swing_trail", ...], or {"swing_trail": true | false | {overrides}}.
	## Returns {"value": Array of {"name": String, "opts": Dictionary}} or {"error": String}.
	var out: Array = []
	if raw == null:
		return {"value": out}
	if raw is String:
		raw = [raw]
	if raw is Array:
		for e in raw:
			if !(e is String):
				return {"error": "effects entries must be preset names (use one of %s)" % str(EFFECTS)}
			var nm: String = str(e).to_lower()
			if !EFFECTS.has(nm):
				return {"error": "unknown effect '%s' (use one of %s)" % [str(e), str(EFFECTS)]}
			out.append({"name": nm, "opts": {}})
		return {"value": out}
	if raw is Dictionary:
		for k in raw.keys():
			var nm: String = str(k).to_lower()
			if !EFFECTS.has(nm):
				return {"error": "unknown effect '%s' (use one of %s)" % [str(k), str(EFFECTS)]}
			var v = raw[k]
			if v is bool:
				if v:
					out.append({"name": nm, "opts": {}})
			elif v is Dictionary:
				var parsed_opts: Dictionary = _sanitize_fx_opts(v)
				if parsed_opts.has("error"):
					return {"error": "effect '%s': %s" % [nm, str(parsed_opts.error)]}
				out.append({"name": nm, "opts": parsed_opts.value})
			elif v is int or v is float:
				if float(v) != 0.0:
					out.append({"name": nm, "opts": {}})
			else:
				return {"error": "effect '%s': value must be true/false or an options dictionary" % nm}
		return {"value": out}
	return {"error": "effects must be an array, a dictionary of preset -> bool/options, or a preset name"}

static func _fx_color(value) -> Dictionary:
	if value is Color:
		return {"value": value}
	if value is Array and (value.size() == 3 or value.size() == 4):
		var nums: Array = []
		for c in value:
			if !(c is int or c is float):
				return {"error": "color must be [r, g, b] or [r, g, b, a] in 0..1"}
			nums.append(clampf(float(c), 0.0, 1.0))
		return {"value": Color(nums[0], nums[1], nums[2], nums[3] if nums.size() == 4 else 1.0)}
	return {"error": "color must be [r, g, b] or [r, g, b, a] in 0..1"}

static func _fx_vec3(value) -> Dictionary:
	if value is Vector3 and value.is_finite():
		return {"value": value}
	if value is Array and value.size() == 3:
		var a = value[0]
		var b = value[1]
		var c = value[2]
		if (a is int or a is float) and (b is int or b is float) and (c is int or c is float):
			var v: Vector3 = Vector3(float(a), float(b), float(c))
			if v.is_finite():
				return {"value": v}
	return {"error": "expected [x, y, z] numbers"}

static func _sanitize_fx_opts(raw: Dictionary) -> Dictionary:
	## Validates per-preset overrides. Returns {"value": Dictionary} or {"error": String}.
	var out: Dictionary = {}
	for k in raw.keys():
		var key: String = str(k)
		if !FX_OPT_KEYS.has(key):
			return {"error": "unknown effect option '%s' (allowed: %s)" % [key, ", ".join(FX_OPT_KEYS)]}
		var v = raw[k]
		if key == "color":
			var cr: Dictionary = _fx_color(v)
			if cr.has("error"):
				return {"error": str(cr.error)}
			out[key] = cr.value
		elif key == "gravity" or key == "direction":
			var vr: Dictionary = _fx_vec3(v)
			if vr.has("error"):
				return {"error": "%s %s" % [key, str(vr.error)]}
			out[key] = vr.value
		elif key == "one_shot" or key == "local_coords":
			if !(v is bool):
				return {"error": "%s must be true or false" % key}
			out[key] = v
		elif key == "amount":
			if !(v is int or v is float) or !is_finite(float(v)):
				return {"error": "amount must be a number (1-256)"}
			out[key] = clampi(int(v), 1, 256)
		else:
			if !(v is int or v is float) or !is_finite(float(v)):
				return {"error": "%s must be a number" % key}
			var f: float = float(v)
			match key:
				"lifetime": f = clampf(f, 0.05, 10.0)
				"size": f = clampf(f, 0.01, 1.0)
				"speed_min", "speed_max": f = clampf(f, 0.0, 20.0)
				"spread": f = clampf(f, 0.0, 180.0)
				"radius": f = clampf(f, 0.0, 3.0)
				"scale_min", "scale_max": f = clampf(f, 0.05, 10.0)
			out[key] = f
	if out.has("speed_min") and out.has("speed_max") and float(out.speed_min) > float(out.speed_max):
		var tmp_s: float = float(out.speed_min)
		out.speed_min = out.speed_max
		out.speed_max = tmp_s
	if out.has("scale_min") and out.has("scale_max") and float(out.scale_min) > float(out.scale_max):
		var tmp_c: float = float(out.scale_min)
		out.scale_min = out.scale_max
		out.scale_max = tmp_c
	return {"value": out}

static func _resolve_asset_path(rel: String, mod_dir: String) -> String:
	if rel.is_empty() or rel.contains("\\") or rel.contains(".."):
		return ""
	if rel.begins_with("res://") or rel.begins_with("user://"):
		if rel.contains("::"):
			return ""
		return rel
	if rel.contains(":"):
		return ""
	if mod_dir.is_empty():
		return ""
	for seg in rel.split("/"):
		if seg.is_empty() or seg == ".":
			return ""
	return mod_dir.path_join(rel)

static func _script_extends_item(script) -> bool:
	var s = script
	var guard: int = 0
	while s != null and guard < 16:
		guard += 1
		if s is GDScript and str(s.resource_path) == ITEM_BASE_SCRIPT:
			return true
		if s is Script:
			s = s.get_base_script()
		else:
			return false
	return false


# ---------------------------------------------------------------- scene builder

static func _build_scene(item_id: String, cfg: Dictionary, model_path: String, mod_dir: String, script_obj: GDScript) -> Dictionary:
	var early_behavior: String = str(cfg.get("behavior", ""))
	var base_path: String = WEAPON_BASE_SCENE if early_behavior == "weapon" else BASE_ITEM_SCENE
	var base_scene = load(base_path)
	if base_scene == null or !(base_scene is PackedScene):
		return {"ok": false, "error": "base item scene missing: %s" % base_path}
	var item: Node = base_scene.instantiate()
	if item == null or !(item is RigidBody3D):
		if item != null:
			item.free()
		return {"ok": false, "error": "base item scene did not instantiate"}
	var doc: GLTFDocument = GLTFDocument.new()
	var state: GLTFState = GLTFState.new()
	var err: int = doc.append_from_file(model_path, state)
	if err != OK:
		item.free()
		return {"ok": false, "error": "model import failed (error %d): %s" % [err, model_path]}
	var model: Node = doc.generate_scene(state)
	if model == null or !(model is Node3D):
		if model != null:
			model.free()
		item.free()
		return {"ok": false, "error": "model produced no 3D scene: %s" % model_path}
	var model3d: Node3D = model
	model3d.name = "model"
	var sc: float = float(cfg.get("scale", 1.0))
	model3d.scale = Vector3.ONE * sc
	model3d.rotation_degrees = cfg.get("model_rotation", Vector3.ZERO)
	model3d.position = cfg.get("model_offset", Vector3.ZERO)
	item.add_child(model3d)
	var corners: Array = []
	_collect_mesh_corners(model3d, Transform3D.IDENTITY, corners)
	if corners.is_empty():
		item.free()
		return {"ok": false, "error": "model contains no meshes: %s" % model_path}
	var aabb: AABB = _aabb_from_corners(corners)
	if bool(cfg.get("collision", true)):
		var cscale: float = float(cfg.get("collision_scale", 1.0))
		var sz: Vector3 = aabb.size * cscale
		var box: BoxShape3D = BoxShape3D.new()
		box.size = Vector3(maxf(sz.x, 0.02), maxf(sz.y, 0.02), maxf(sz.z, 0.02))
		var col: CollisionShape3D = CollisionShape3D.new()
		col.name = "CollisionShape3D"
		col.shape = box
		col.position = aabb.get_center() * cscale
		item.add_child(col)
		col.owner = item
	var item_name: String = str(cfg.get("name", ""))
	if item_name.is_empty():
		item_name = item_id.capitalize()
		cfg["name"] = item_name
	# behaviour first: set_script() resets every exported property to the script's default,
	# so the base item props are applied after the behaviour script is in place.
	var behavior: String = str(cfg.get("behavior", ""))
	var bo: Dictionary = cfg.get("behavior_opts", {})
	if behavior == "melee":
		_apply_melee(item, bo, aabb, mod_dir)
	elif behavior == "medicine":
		_apply_medicine(item, bo, aabb, mod_dir)
	elif behavior == "weapon":
		_apply_weapon(item, bo, aabb)
	elif script_obj != null:
		item.set_script(script_obj)
	_apply_props(item, item_id, cfg)
	if behavior == "medicine" and int(cfg.get("icon_type", 0)) == 0:
		item.set("icon_type", 5)
	_apply_fx(item, cfg, aabb, mod_dir)
	_own_tree(item, item)
	var packed: PackedScene = PackedScene.new()
	var perr: int = packed.pack(item)
	item.free()
	if perr != OK:
		return {"ok": false, "error": "PackedScene.pack failed (error %d)" % perr}
	return {"ok": true, "error": "", "scene": packed, "aabb": aabb}

static func _apply_props(item: Node, item_id: String, cfg: Dictionary) -> void:
	item.name = item_id
	item.set("mass", float(cfg.get("mass", 0.45)))
	item.set("inventory_name", str(cfg.get("name", item_id)))
	item.set("description", str(cfg.get("description", "")))
	item.set("inventory_size", int(cfg.get("inventory_size", 1)))
	item.set("icon_type", int(cfg.get("icon_type", 0)))
	item.set("carry_mass", float(cfg.get("carry_mass", 1.5)))
	item.set("preferred_hand", str(cfg.get("hand", "R")))
	item.set("can_stow", bool(cfg.get("can_stow", true)))
	item.set("max_bullets", int(cfg.get("max_bullets", 1)))
	item.set("bullets_left", int(cfg.get("max_bullets", 1)))
	item.set("zoom_fov", float(cfg.get("zoom_fov", 40.0)))
	item.set("throw_velocity_multiplier", float(cfg.get("throw_velocity_multiplier", 1.0)))
	item.set("simulated_when_stowed", bool(cfg.get("simulated_when_stowed", false)))
	item.set("use_offhand", bool(cfg.get("use_offhand", false)))
	item.set("offset", cfg.get("offset", Vector3(0.02, 0.02, 0.121)))
	item.set("holding_offset", cfg.get("holding_offset", Vector3.ZERO))
	item.set("holding_rotation_offset", cfg.get("holding_rotation_offset", Vector3.ZERO))
	item.set("holding_aim_offset", cfg.get("holding_aim_offset", Vector3.ZERO))
	item.set("holding_aim_rotation_offset", cfg.get("holding_aim_rotation_offset", Vector3.ZERO))
	item.set("id", item_id)
	var ip: Node = item.get_node_or_null("interaction_point")
	if ip != null:
		ip.set("title", str(cfg.get("name", item_id)))
		var first: MeshInstance3D = _first_mesh(item.get_node_or_null("model"))
		if first != null:
			ip.set("display_mesh", first)

static func _apply_melee(item: Node, bo: Dictionary, aabb: AABB, mod_dir: String) -> void:
	## Vanilla Melee behaviour (res://objects/items/melee/melee.gd): the arm swings the
	## held item with the mouse, hurtcast (ShapeCast3D) detects bones and hits with the
	## vanilla damage / effects / impulses.
	var mscript = load(MELEE_SCRIPT)
	if mscript == null:
		return
	item.set_script(mscript)
	item.set("damage", float(bo.get("damage", 1.0)))
	item.set("knockback", float(bo.get("knockback", 4.0)))
	item.set("bounceback", float(bo.get("bounceback", 2.0)))
	item.set("swing_duration", float(bo.get("swing_duration", 0.5)))
	item.set("swing_rest_duration", float(bo.get("swing_rest_duration", 0.5)))
	item.set("damage_speed_threshold", float(bo.get("damage_speed_threshold", 4.0)))
	item.set("damage_type", int(bo.get("damage_type", 0)))
	item.set("damage_effect", str(bo.get("damage_effect", "impact_body_intense")))
	item.set("swing_rotation_offset", bo.get("swing_rotation_offset", Vector3.ZERO))
	var hurt: ShapeCast3D = ShapeCast3D.new()
	hurt.name = "hurtcast"
	hurt.enabled = false
	hurt.target_position = Vector3.ZERO
	hurt.collision_mask = 215
	var hs: BoxShape3D = BoxShape3D.new()
	hs.size = Vector3(maxf(aabb.size.x, 0.06) * 1.15, maxf(aabb.size.y, 0.06) * 1.15, maxf(aabb.size.z, 0.06) * 1.15)
	hurt.shape = hs
	hurt.position = aabb.get_center()
	item.add_child(hurt)
	hurt.owner = item
	var dyn = load(DYNAMIC_AUDIO_SCRIPT)
	var swing_sfx: AudioStreamPlayer3D = AudioStreamPlayer3D.new()
	swing_sfx.name = "swing_sfx"
	if dyn != null:
		swing_sfx.set_script(dyn)
	swing_sfx.stream = load("res://assets/audio/human/clothes_rustle01.ogg")
	item.add_child(swing_sfx)
	swing_sfx.owner = item
	var woosh: AudioStreamPlayer3D = AudioStreamPlayer3D.new()
	woosh.name = "woosh_sfx"
	if dyn != null:
		woosh.set_script(dyn)
	var woosh_stream: AudioStream = _load_sound(str(bo.get("sound", "")), mod_dir)
	if woosh_stream == null:
		woosh_stream = load(MELEE_WOOSH_SOUND)
	woosh.stream = woosh_stream
	woosh.volume_db = -18.0
	woosh.unit_size = 5.0
	woosh.max_distance = 8.0
	item.add_child(woosh)
	woosh.owner = item

static func _apply_medicine(item: Node, bo: Dictionary, aabb: AABB, mod_dir: String) -> void:
	## Vanilla Medicine behaviour (res://objects/items/medical/medicine.gd): hold primary
	## action to heal over `use_time`; each use consumes one bullet (max_bullets = uses).
	var med_script = load(MEDICINE_SCRIPT)
	if med_script == null:
		return
	item.set_script(med_script)
	item.set("use_time", float(bo.get("use_time", 3.0)))
	item.set("type", int(bo.get("heal_type", 0)))
	item.set("disable_on_empty", true)
	var timer: Timer = Timer.new()
	timer.name = "buffer_timer"
	timer.one_shot = true
	item.add_child(timer)
	timer.owner = item
	var dyn = load(DYNAMIC_AUDIO_SCRIPT)
	var use_sfx: AudioStreamPlayer3D = AudioStreamPlayer3D.new()
	use_sfx.name = "use_sfx"
	if dyn != null:
		use_sfx.set_script(dyn)
	var use_stream: AudioStream = _load_sound(str(bo.get("sound", "")), mod_dir)
	if use_stream == null:
		use_stream = load(MEDICINE_USE_SOUND)
	use_sfx.stream = use_stream
	use_sfx.volume_db = -12.0
	use_sfx.unit_size = 5.0
	item.add_child(use_sfx)
	use_sfx.owner = item
	var loop_sfx: AudioStreamPlayer3D = AudioStreamPlayer3D.new()
	loop_sfx.name = "looping_sfx"
	if dyn != null:
		loop_sfx.set_script(dyn)
	var loop_stream: AudioStream = _load_sound(str(bo.get("loop_sound", "")), mod_dir)
	if loop_stream == null:
		loop_stream = load(MEDICINE_LOOP_SOUND)
	loop_sfx.stream = loop_stream
	loop_sfx.volume_db = -12.0
	loop_sfx.unit_size = 5.0
	item.add_child(loop_sfx)
	loop_sfx.owner = item
	item.connect("hold_primary_action", Callable(item, "_on_hold_primary_action"))

static func _apply_weapon(item: Node, bo: Dictionary, aabb: AABB) -> void:
	## Vanilla Weapon firing (res://objects/items/weapons/weapon.gd) + the mod weapon
	## template (res://mods/mod_item_weapon.gd): LMB fires through RPC_request_spawn_bullet,
	## RMB reloads, built-in magazine = max_bullets (behavior_opts.magazine_size).
	## Marker offsets default from the model bounds (barrel along local +Y) and can be
	## overridden with muzzle_offset / ejection_offset / magazine_offset / rack_offset.
	var wscript = load(WEAPON_TEMPLATE_SCRIPT)
	if wscript == null:
		return
	item.set_script(wscript)
	item.set("automatic", bool(bo.get("automatic", true)))
	item.set("reload_time", float(bo.get("reload_time", 1.6)))
	item.set("bullet_type", int(bo.get("bullet_type", 1)))
	item.set("bullet_velocity", float(bo.get("bullet_velocity", 100.0)))
	item.set("bullet_damage_multiplier", float(bo.get("bullet_damage_multiplier", 1.0)))
	item.set("bullet_spread", float(bo.get("bullet_spread", 0.2)))
	item.set("recoil", float(bo.get("recoil", 15.0)))
	item.set("firing_speed", float(bo.get("firing_speed", 0.1)))
	item.set("chambering_speed", float(bo.get("chambering_speed", 0.4)))
	item.set("mag_insert_speed", float(bo.get("mag_insert_speed", 0.4)))
	item.set("bullets_per_shot", int(bo.get("bullets_per_shot", 1)))
	item.set("muzzle_flash_effect", str(bo.get("muzzle_flash_effect", "muzzle_flash_suchka")))
	item.set("bullet_casing_effect_override", str(bo.get("bullet_casing_effect_override", "")))
	var c: Vector3 = aabb.get_center()
	var mp: Node3D = item.get_node_or_null("muzzle_point") as Node3D
	if mp != null:
		var mo = bo.get("muzzle_offset", null)
		mp.position = mo if mo is Vector3 else Vector3(c.x, aabb.end.y * 0.95, c.z)
	var ep: Node3D = item.get_node_or_null("ejection_point") as Node3D
	if ep != null:
		var eo = bo.get("ejection_offset", null)
		ep.position = eo if eo is Vector3 else Vector3(aabb.end.x * 0.7, c.y, c.z)
	var mg: Node3D = item.get_node_or_null("magazine_point") as Node3D
	if mg != null:
		var mgo = bo.get("magazine_offset", null)
		mg.position = mgo if mgo is Vector3 else Vector3(c.x, aabb.position.y * 0.7, c.z)
	var rk: Node3D = item.get_node_or_null("rack_point") as Node3D
	if rk != null:
		var ro = bo.get("rack_offset", null)
		rk.position = ro if ro is Vector3 else Vector3(c.x, aabb.end.y * 0.6, c.z)

static func _load_sound(rel: String, mod_dir: String) -> AudioStream:
	if rel.is_empty():
		return null
	if !SOUND_EXTS.has(rel.get_extension().to_lower()):
		return null
	var full: String = _resolve_asset_path(rel, mod_dir)
	if full.is_empty() or !FileAccess.file_exists(full):
		return null
	var res = load(full)
	return res if res is AudioStream else null

static func _has_particles(node: Node) -> bool:
	if node == null:
		return false
	if node is GPUParticles3D:
		return true
	for c in node.get_children():
		if _has_particles(c):
			return true
	return false

static func _apply_fx(item: Node, cfg: Dictionary, aabb: AABB, mod_dir: String) -> void:
	## Mounts built-in particle presets ("effects") and/or a custom particle scene
	## ("particle_scene") under the item. Presets are generated in code (no asset);
	## custom scenes are instantiated as authored and owned by the item so they pack
	## into the item's PackedScene.
	var fx_script = load(FX_SCRIPT)
	var effects: Array = cfg.get("effects", [])
	for eff in effects:
		if !(eff is Dictionary):
			continue
		var nm: String = str(eff.get("name", ""))
		var eopts: Dictionary = eff.get("opts", {})
		var p: GPUParticles3D = _make_preset_fx(nm, aabb, eopts)
		if p == null:
			continue
		p.name = "fx_" + nm
		if nm == "muzzle_flash":
			var mp: Node3D = item.get_node_or_null("muzzle_point") as Node3D
			if mp != null:
				p.position = mp.position
		if fx_script != null:
			p.set_script(fx_script)
		p.set("mode", nm)
		item.add_child(p)
		p.owner = item
	var ps_rel: String = str(cfg.get("particle_scene", ""))
	if ps_rel.is_empty():
		return
	var full: String = _resolve_asset_path(ps_rel, mod_dir)
	if full.is_empty():
		return
	var res = ResourceLoader.load(full, "", ResourceLoader.CACHE_MODE_IGNORE)
	if !(res is PackedScene):
		return
	var inst: Node = (res as PackedScene).instantiate()
	if inst == null:
		return
	inst.name = "fx_custom"
	item.add_child(inst)
	inst.owner = item
	_own_tree(inst, item)

static func _fx_quad(size: float, color: Color) -> QuadMesh:
	var quad: QuadMesh = QuadMesh.new()
	quad.size = Vector2(size, size)
	var dmat: StandardMaterial3D = StandardMaterial3D.new()
	dmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	dmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	dmat.vertex_color_use_as_albedo = true
	dmat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	dmat.cull_mode = BaseMaterial3D.CULL_DISABLED
	dmat.albedo_color = Color(1, 1, 1, 1)
	quad.material = dmat
	return quad

static func _fx_ramp(color: Color) -> GradientTexture1D:
	var grad: Gradient = Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 1.0])
	grad.colors = PackedColorArray([color, Color(color.r, color.g, color.b, 0.0)])
	var ramp: GradientTexture1D = GradientTexture1D.new()
	ramp.gradient = grad
	return ramp

static func _make_preset_fx(preset: String, aabb: AABB, opts: Dictionary = {}) -> GPUParticles3D:
	## Built-in presets, generated from code: no particle asset needed. Per-preset
	## overrides arrive already sanitized (color, amount, lifetime, size, speed_min/max,
	## gravity, spread, radius, scale_min/max, direction, one_shot, local_coords).
	var c: Dictionary = {}
	if preset == "swing_trail":
		c = {"amount": 28, "lifetime": 0.28, "size": 0.06, "color": Color(1.0, 0.82, 0.45, 0.85), "direction": Vector3(0, 0, 1), "spread": 70.0, "speed_min": 0.1, "speed_max": 0.5, "gravity": Vector3(0, -0.4, 0), "damping_min": 1.5, "damping_max": 2.5, "scale_min": 0.5, "scale_max": 1.1, "one_shot": false, "local_coords": false}
	elif preset == "heal_puff":
		c = {"amount": 20, "lifetime": 0.7, "size": 0.08, "color": Color(0.55, 0.95, 0.65, 0.8), "direction": Vector3(0, 1, 0), "spread": 35.0, "speed_min": 0.25, "speed_max": 0.7, "gravity": Vector3(0, 0.8, 0), "damping_min": 0.4, "damping_max": 0.9, "scale_min": 0.5, "scale_max": 1.1, "one_shot": false, "local_coords": false}
	elif preset == "idle_glow":
		c = {"amount": 10, "lifetime": 1.2, "size": 0.045, "color": Color(1.0, 0.92, 0.72, 0.55), "direction": Vector3(0, 1, 0), "spread": 180.0, "speed_min": 0.05, "speed_max": 0.2, "gravity": Vector3(0, 0.25, 0), "damping_min": 0.1, "damping_max": 0.3, "scale_min": 0.4, "scale_max": 0.9, "one_shot": false, "local_coords": false}
	elif preset == "muzzle_flash":
		c = {"amount": 14, "lifetime": 0.16, "size": 0.07, "color": Color(1.0, 0.85, 0.5, 0.95), "direction": Vector3(0, 1, 0), "spread": 25.0, "speed_min": 1.5, "speed_max": 3.0, "gravity": Vector3(0, 0, 0), "damping_min": 2.0, "damping_max": 3.5, "scale_min": 0.6, "scale_max": 1.3, "one_shot": false, "local_coords": false}
	elif preset == "throw_trail":
		c = {"amount": 16, "lifetime": 0.45, "size": 0.055, "color": Color(0.9, 0.95, 1.0, 0.7), "direction": Vector3(0, 0.3, 0), "spread": 180.0, "speed_min": 0.0, "speed_max": 0.15, "gravity": Vector3(0, 0.15, 0), "damping_min": 0.3, "damping_max": 0.6, "scale_min": 0.4, "scale_max": 0.9, "one_shot": false, "local_coords": false}
	else:
		return null
	for k in opts.keys():
		c[k] = opts[k]
	var p: GPUParticles3D = GPUParticles3D.new()
	p.emitting = false
	p.one_shot = bool(c.get("one_shot", false))
	p.local_coords = bool(c.get("local_coords", false))
	p.randomness = 0.4
	p.position = aabb.get_center()
	p.visibility_aabb = AABB(Vector3(-2, -2, -2), Vector3(4, 4, 4))
	p.amount = clampi(int(c.get("amount", 16)), 1, 256)
	p.lifetime = float(c.get("lifetime", 0.5))
	var color: Color = c.get("color", Color(1, 1, 1, 0.8))
	p.draw_pass_1 = _fx_quad(float(c.get("size", 0.06)), color)
	var mat: ParticleProcessMaterial = ParticleProcessMaterial.new()
	mat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	var span: float = maxf(aabb.size.x, maxf(aabb.size.y, aabb.size.z))
	mat.emission_sphere_radius = float(c.get("radius", clampf(span * 0.35, 0.04, 0.3)))
	mat.angle_min = 0.0
	mat.angle_max = 360.0
	var dir: Vector3 = c.get("direction", Vector3(0, 0, 1))
	mat.direction = dir.normalized() if dir.length() > 0.001 else Vector3(0, 0, 1)
	mat.spread = float(c.get("spread", 45.0))
	mat.initial_velocity_min = float(c.get("speed_min", 0.2))
	mat.initial_velocity_max = float(c.get("speed_max", 0.8))
	mat.gravity = c.get("gravity", Vector3(0, 0, 0))
	mat.damping_min = float(c.get("damping_min", 0.5))
	mat.damping_max = float(c.get("damping_max", 1.0))
	mat.scale_min = float(c.get("scale_min", 0.5))
	mat.scale_max = float(c.get("scale_max", 1.1))
	mat.color_ramp = _fx_ramp(color)
	p.process_material = mat
	return p

static func post_instantiate(node: Node) -> void:
	## Called by ModNet right after a mod item scene is instantiated: re-applies the
	## behaviour signal hookups PackedScene may not keep (vanilla Medicine listens to
	## its own hold_primary_action signal).
	if node == null or !is_instance_valid(node):
		return
	if node.has_method("_on_hold_primary_action") and node.has_signal("hold_primary_action"):
		var cb: Callable = Callable(node, "_on_hold_primary_action")
		if !node.is_connected("hold_primary_action", cb):
			node.connect("hold_primary_action", cb)

static func _first_mesh(node: Node) -> MeshInstance3D:
	if node == null:
		return null
	if node is MeshInstance3D and (node as MeshInstance3D).mesh is ArrayMesh:
		return node
	for c in node.get_children():
		var found: MeshInstance3D = _first_mesh(c)
		if found != null:
			return found
	return null

static func _collect_mesh_corners(node: Node3D, parent_xform: Transform3D, corners: Array) -> void:
	var xf: Transform3D = parent_xform * node.transform
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		var local: AABB = (node as MeshInstance3D).get_aabb()
		for i in 8:
			corners.append(xf * local.get_endpoint(i))
	for c in node.get_children():
		if c is Node3D:
			_collect_mesh_corners(c, xf, corners)

static func _aabb_from_corners(corners: Array) -> AABB:
	var first: Vector3 = corners[0]
	var bb: AABB = AABB(first, Vector3.ZERO)
	for i in range(1, corners.size()):
		bb = bb.expand(corners[i])
	return bb

static func _own_tree(node: Node, root: Node) -> void:
	for c in node.get_children():
		c.owner = root
		_own_tree(c, root)
