extends RefCounted
## ModCharacters - runtime registry + applier for whole-character GLB models (core API v6).
##
## A pack registers a skinned or static character model (.glb / .gltf). Applying it to a
## Human replaces the visual layers (cosmetic top/pants/accessory/head + base head mesh)
## v2 adds optional sockets and reversible collision on compatible modded rigs.
##
## Two placement modes:
##   rigid    - the model is mounted on an upright follower rig (mod_character_rig) that
##              tracks the vanilla visual skeleton upright (default attach_bone "hips"),
##              following walking/jumping/crouching/ragdoll; works with ANY model. With an
##              explicit bone_map its own skeleton bones are driven as well.
##   retarget - the model's own Skeleton3D is driven from the vanilla visual skeleton by
##              matching bone names (normalised: lowercase, dots/dashes/spaces -> "_") or an
##              explicit bone_map. Requires the core vanilla bones; rest pose may differ.
##   auto     - retarget when the core bones are present, otherwise rigid.
##
## The registry never touches Globals.object_list or vanilla scripts. ModNet sync sends
## the selected character key + content hash to synced peers that advertise the pack;
## packless peers see the normal vanilla character.

const Fit = preload("res://mods/character/fit.gd")
const V3 = preload("res://mods/character/v3.gd")
const RIG_V3 = preload("res://mods/character/rig_v3.gd")
const MODEL_EXTS: Array[String] = ["glb", "gltf"]
const MODES: Array[String] = ["auto", "rigid", "retarget"]
const NAME_MAX: int = 48
const DESC_MAX: int = 240
const CHAR_ID_MAX: int = 32
const VANILLA_BONES: Array[String] = ["hips", "tummy", "midsection", "shoulders", "head", "jaw", "eye_l", "eye_r", "upper_arm_l", "forearm_l", "hand_l", "upper_arm_r", "forearm_r", "hand_r", "thigh_l", "shin_l", "foot_l", "thigh_r", "shin_r", "foot_r", "back_attachment", "item_attachment"]
const RETARGET_CORE: Array[String] = ["hips", "head", "upper_arm_l", "forearm_l", "hand_l", "upper_arm_r", "forearm_r", "hand_r", "thigh_l", "shin_l", "foot_l", "thigh_r", "shin_r", "foot_r"]

static var _chars: Dictionary = {}       # key -> entry
static var _keys: Array = []
static var _applied: Dictionary = {}     # human instance id -> state
static var _local_key: String = ""
static var _local_owner: String = ""
static var _remote: Dictionary = {}      # peer_id -> {"key": String, "hash": String}


# ---------------------------------------------------------------- registry

static func char_key(owner: String, char_id: String) -> String:
	return "%s:%s" % [owner, char_id]

static func _valid_id(s: String) -> bool:
	if s.is_empty() or s.length() > CHAR_ID_MAX:
		return false
	for ch in s:
		var ok: bool = (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-"
		if !ok:
			return false
	return true

static func _fail(msg: String) -> Dictionary:
	return {"ok": false, "error": msg}

static func _norm_bone(s: String) -> String:
	return s.strip_edges().to_lower().replace(".", "_").replace("-", "_").replace(" ", "_")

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

static func _resolve_path(rel: String, mod_dir: String) -> String:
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

static func _sanitize_opts(opts: Dictionary) -> Dictionary:
	var name_raw: String = str(opts.get("name", "")).strip_edges()
	var desc_raw: String = str(opts.get("description", "")).strip_edges()
	var mode: String = str(opts.get("mode", "auto")).to_lower()
	if !MODES.has(mode):
		return {"error": "unknown mode '%s' (use 'auto', 'rigid' or 'retarget')" % mode}
	var attach_bone: String = _norm_bone(str(opts.get("attach_bone", "hips")))
	if !VANILLA_BONES.has(attach_bone):
		return {"error": "unknown attach_bone '%s' (vanilla bones: %s)" % [attach_bone, ", ".join(VANILLA_BONES)]}
	var rot_raw = opts.get("rotation", opts.get("model_rotation", null))
	var off_raw = opts.get("offset", opts.get("model_offset", null))
	var bm_raw = opts.get("bone_map", {})
	var bone_map: Dictionary = {}
	if bm_raw != null and !(bm_raw is Dictionary):
		return {"error": "bone_map must be a dictionary of vanilla bone -> custom bone name / '#index' / index"}
	if bm_raw is Dictionary:
		for k in bm_raw.keys():
			var vn: String = _norm_bone(str(k))
			if !VANILLA_BONES.has(vn):
				return {"error": "bone_map: unknown vanilla bone '%s' (vanilla bones: %s)" % [str(k), ", ".join(VANILLA_BONES)]}
			var cv = bm_raw[k]
			if cv is int or cv is float:
				bone_map[vn] = int(cv)
			elif cv is String:
				var cs: String = str(cv).strip_edges()
				if cs.begins_with("#") and cs.substr(1).is_valid_int():
					bone_map[vn] = int(cs.substr(1))
				else:
					bone_map[vn] = cs
			else:
				return {"error": "bone_map '%s': value must be a bone name, '#index' or an int index" % vn}
	var cfg: Dictionary = {
		"name": name_raw.left(NAME_MAX) if !name_raw.is_empty() else "",
		"description": desc_raw.left(DESC_MAX),
		"mode": mode,
		"attach_bone": attach_bone,
		"scale": _num(opts, "scale", 1.0, 0.01, 100.0),
		"fit_height": _num(opts, "fit_height", 0.0, 0.0, 20.0),
		"rotation": _vec3(rot_raw, Vector3.ZERO),
		"offset": _vec3(off_raw, Vector3.ZERO),
		"first_person_visible": bool(opts.get("first_person_visible", false)),
		"hide_vanilla": bool(opts.get("hide_vanilla", true)),
		"bone_map": bone_map,
	}
	# "version": 3 is accepted as a Character Core version marker. Fit remains
	# independently versioned at v1/v2 for socket and collision compatibility.
	var fit_opts: Dictionary = opts.duplicate()
	var declared_core: int = int(opts.get("core_version", opts.get("character_core_version", 1)))
	if int(opts.get("version", 1)) >= 3:
		# A bare Fit-v2 manifest cannot silently become Core v3. Require an explicit
		# v3 feature or core_version marker so malformed legacy declarations stay rejected.
		var has_v3_marker: bool = opts.has("core_version") or opts.has("character_core_version") or opts.has("foot_ik") or opts.has("expressions") or opts.has("accessories")
		if !has_v3_marker and (opts.has("sockets") or opts.has("collision")):
			return {"error": "Character Core v3 requires an explicit core_version or v3 feature set"}
		declared_core = maxi(declared_core, 3)
		if opts.has("sockets") or opts.has("collision"):
			fit_opts["version"] = 2
		else:
			fit_opts.erase("version")
	var error = Fit.parse(fit_opts, cfg)
	if !error.is_empty():
		return {"error":error}
	# Core v3 is opt-in. Omitting these fields for legacy packs preserves v1/v2 hashes.
	var v3_requested: bool = declared_core >= 3 or opts.has("foot_ik") or opts.has("expressions") or opts.has("accessories")
	if v3_requested:
		var v3_cfg: Dictionary = {}
		var v3_error: String = V3.parse(opts, v3_cfg, VANILLA_BONES)
		if !v3_error.is_empty():
			return {"error":v3_error}
		for k in v3_cfg.keys():
			cfg[k] = v3_cfg[k]
		cfg["core_version"] = 3
	return cfg

static func _skinned_surface_bounds(mesh: Mesh, surf: int, skel: Skeleton3D, skin: Skin) -> Array:
	## Rest-pose bounds of one skinned surface in skeleton-local space: every vertex
	## is skinned with the skeleton's rest pose and the skin's bind matrices.
	## Returns [ok, AABB]. Falls back to false when the surface carries no skin data.
	var arrays: Array = mesh.surface_get_arrays(surf)
	if arrays.is_empty() or arrays[Mesh.ARRAY_VERTEX] == null:
		return [false, AABB()]
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	if verts.is_empty():
		return [false, AABB()]
	if arrays[Mesh.ARRAY_BONES] == null or arrays[Mesh.ARRAY_WEIGHTS] == null:
		return [false, AABB()]
	var bones_v: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
	var weights_v: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
	var stride: int = bones_v.size() / verts.size()
	if stride <= 0 or weights_v.size() < verts.size() * stride:
		return [false, AABB()]
	var bind_count: int = skin.get_bind_count()
	if bind_count <= 0:
		return [false, AABB()]
	var mats: Array = []
	for bi in bind_count:
		var sb: int = skin.get_bind_bone(bi)
		if sb < 0:
			sb = bi
		if sb >= 0 and sb < skel.get_bone_count():
			mats.append(skel.get_bone_global_rest(sb) * skin.get_bind_pose(bi))
		else:
			mats.append(Transform3D.IDENTITY)
	var mn: Vector3 = Vector3(INF, INF, INF)
	var mx: Vector3 = Vector3(-INF, -INF, -INF)
	for vi in verts.size():
		var v: Vector3 = verts[vi]
		var acc: Vector3 = Vector3.ZERO
		var wsum: float = 0.0
		var base: int = vi * stride
		for k in stride:
			var b: int = bones_v[base + k]
			var w: float = weights_v[base + k]
			if w == 0.0 or b < 0 or b >= bind_count:
				continue
			acc += (mats[b] as Transform3D) * v * w
			wsum += w
		if wsum > 0.0:
			acc /= wsum
		else:
			acc = v
		mn.x = minf(mn.x, acc.x)
		mn.y = minf(mn.y, acc.y)
		mn.z = minf(mn.z, acc.z)
		mx.x = maxf(mx.x, acc.x)
		mx.y = maxf(mx.y, acc.y)
		mx.z = maxf(mx.z, acc.z)
	return [true, AABB(mn, mx - mn)]

static func _collect_rest_bounds(node: Node, parent_xf: Transform3D, root: Node, out: Array) -> void:
	## Walks the generated model scene and records AABBs of what actually renders, in
	## generated-root space: skinned surfaces are evaluated at the skeleton rest pose
	## (node transforms of skinned meshes are ignored, as in the renderer), other
	## meshes use their accumulated node transform.
	var xf: Transform3D = parent_xf
	if node is Node3D:
		xf = parent_xf * (node as Node3D).transform
	if node is MeshInstance3D:
		var mi: MeshInstance3D = node
		if mi.mesh != null:
			var skel: Skeleton3D = null
			if mi.skin != null and mi.skeleton != NodePath():
				var sn: Node = mi.get_node_or_null(mi.skeleton)
				if sn is Skeleton3D:
					skel = sn
			if skel != null:
				var skel_xf: Transform3D = _relative_xform(skel, root)
				var any_skinned: bool = false
				for s in mi.mesh.get_surface_count():
					var res: Array = _skinned_surface_bounds(mi.mesh, s, skel, mi.skin)
					if bool(res[0]):
						out.append(skel_xf * (res[1] as AABB))
						any_skinned = true
				if !any_skinned:
					out.append(xf * mi.get_aabb())
			else:
				out.append(xf * mi.get_aabb())
	for c in node.get_children():
		_collect_rest_bounds(c, xf, root, out)

static func _import_model(path: String) -> Dictionary:
	## Runtime GLB/glTF import: returns root node, rendered rest AABB (generated-root
	## space, Y-up after the file's own scene transform), normalised bone list.
	var doc: GLTFDocument = GLTFDocument.new()
	var st: GLTFState = GLTFState.new()
	var err: int = doc.append_from_file(path, st)
	if err != OK:
		return {"ok": false, "error": "model import failed (error %d): %s" % [err, path]}
	var root: Node = doc.generate_scene(st)
	if root == null:
		return {"ok": false, "error": "model produced no scene: %s" % path}
	var boxes: Array = []
	_collect_rest_bounds(root, Transform3D.IDENTITY, root, boxes)
	if boxes.is_empty():
		root.free()
		return {"ok": false, "error": "model contains no meshes: %s" % path}
	var bb: AABB = boxes[0]
	for i in range(1, boxes.size()):
		bb = bb.merge(boxes[i])
	var skel: Skeleton3D = _find_skeleton(root)
	var bones: Array = []
	var bone_names: Array = []
	if skel != null:
		for i in skel.get_bone_count():
			var bn: String = _norm_bone(skel.get_bone_name(i))
			bones.append(bn)
			bone_names.append(bn)
	return {"ok": true, "error": "", "root": root, "aabb": bb, "bones": bones, "bone_names": bone_names, "has_skeleton": skel != null}

static func register(owner: String, char_id: String, opts: Dictionary, mod_dir: String) -> Dictionary:
	if owner.is_empty() or owner.length() > 64:
		return _fail("invalid mod id")
	if !_valid_id(char_id):
		return _fail("character id must be 1-%d chars of A-Z a-z 0-9 _ -" % CHAR_ID_MAX)
	if !(opts is Dictionary):
		return _fail("options must be a Dictionary")
	var key: String = char_key(owner, char_id)
	if _chars.has(key):
		return _fail("character '%s' is already registered (unregister it first)" % key)
	var model_rel: String = str(opts.get("model", ""))
	if model_rel.is_empty():
		return _fail("missing 'model' (a .glb / .gltf file beside the mod)")
	var ext: String = model_rel.get_extension().to_lower()
	if !MODEL_EXTS.has(ext):
		if ext == "obj" or ext == "fbx" or ext == "dae" or ext == "blend":
			return _fail("'.%s' cannot be imported at runtime - convert the model to .glb first" % ext)
		return _fail("model must be a .glb or .gltf file (got '.%s')" % ext)
	var full_model: String = _resolve_path(model_rel, mod_dir)
	if full_model.is_empty():
		return _fail("model path must stay beside the mod (no '..' or drive paths): %s" % model_rel)
	if !FileAccess.file_exists(full_model):
		return _fail("model file not found: %s" % model_rel)
	var cfg: Dictionary = _sanitize_opts(opts)
	if cfg.has("error"):
		return _fail(str(cfg.error))
	var imported: Dictionary = _import_model(full_model)
	if !bool(imported.get("ok", false)):
		return _fail(str(imported.get("error", "import failed")))
	var bones: Array = imported.get("bones", [])
	var root: Node = imported.get("root")
	if root != null and is_instance_valid(root):
		root.free()
	var resolved_map: Dictionary = {}
	var raw_map: Dictionary = cfg.get("bone_map", {})
	if !raw_map.is_empty():
		if !bool(imported.get("has_skeleton", false)):
			return _fail("bone_map needs a skeleton in the model")
		var bone_names: Array = imported.get("bone_names", [])
		for vn in raw_map.keys():
			var cv = raw_map[vn]
			if cv is int:
				if int(cv) < 0 or int(cv) >= bone_names.size():
					return _fail("bone_map '%s': bone index %d out of range (0-%d)" % [str(vn), int(cv), bone_names.size() - 1])
				resolved_map[vn] = int(cv)
			else:
				var found_idx: int = bone_names.find(_norm_bone(str(cv)))
				if found_idx < 0:
					return _fail("bone_map '%s': custom bone '%s' not found in skeleton" % [str(vn), str(cv)])
				resolved_map[vn] = found_idx
	# Core v3 infers common Mixamo/BIP/DEF names. Explicit bindings win.
	if cfg.has("core_version") and bool(imported.get("has_skeleton", false)):
		var auto_map: Dictionary = V3.map_bones(resolved_map, imported.get("bone_names", []))
		for vn3 in auto_map.keys():
			if !resolved_map.has(vn3):
				resolved_map[vn3] = int(auto_map[vn3])
		cfg["bone_map"] = resolved_map
	var missing: Array = []
	for b in RETARGET_CORE:
		if !bones.has(b) and !resolved_map.has(b):
			missing.append(b)
	var mode: String = str(cfg.mode)
	var resolved: String = mode
	if mode == "auto":
		resolved = "retarget" if missing.is_empty() else "rigid"
	elif mode == "retarget" and !missing.is_empty():
		return _fail("retarget mode needs vanilla skeleton bones (missing: %s); use mode 'rigid' or 'auto'" % ", ".join(PackedStringArray(missing)))
	if str(cfg.name).is_empty():
		cfg["name"] = char_id.capitalize()
	var md5: String = FileAccess.get_md5(full_model)
	if md5.is_empty():
		return _fail("could not hash model file")
	var content_hash: String = ("%s|%s|%s" % [char_id, md5, JSON.stringify(cfg)]).sha256_text().substr(0, 12)
	var entry: Dictionary = {
		"key": key,
		"owner": owner,
		"char_id": char_id,
		"name": str(cfg.name),
		"description": str(cfg.description),
		"model": model_rel,
		"model_path": full_model,
		"hash": content_hash,
		"mode": resolved,
		"attach_bone": str(cfg.attach_bone),
		"scale": float(cfg.scale),
		"fit_height": float(cfg.fit_height),
		"rotation": cfg.rotation,
		"offset": cfg.offset,
		"first_person_visible": bool(cfg.first_person_visible),
		"hide_vanilla": bool(cfg.hide_vanilla),
		"aabb": imported.aabb,
		"size": imported.aabb.size,
		"bones": bones,
		"bone_map": resolved_map,
		"version": cfg.get("version",1),
		"sockets": cfg.get("sockets",{}),
		"collision": cfg.get("collision",{"mode":"vanilla","shapes":[]}),
		"mod_dir": mod_dir,
		"core_version": int(cfg.get("core_version", 1)),
		"foot_ik": bool(cfg.get("foot_ik", false)),
		"expressions": cfg.get("expressions", {}),
		"accessories": cfg.get("accessories", []),
	}
	entry["cap"] = "fit2." + (key + "|" + content_hash).sha256_text().left(24)
	_chars[key] = entry
	_keys.append(key)
	return {"ok": true, "error": "", "key": key, "hash": content_hash, "mode": resolved}

static func unregister(owner: String, char_id: String) -> bool:
	var key: String = char_key(owner, char_id)
	if !_chars.has(key):
		return false
	_clear_key_everywhere(key)
	_chars.erase(key)
	_keys.erase(key)
	return true

static func unregister_owner(owner: String) -> int:
	var removed: int = 0
	for key in _keys.duplicate():
		var e = _chars.get(key)
		if e is Dictionary and str(e.get("owner", "")) == owner:
			_clear_key_everywhere(str(key))
			_chars.erase(key)
			_keys.erase(key)
			removed += 1
	if _local_key.begins_with(owner + ":") or (_local_key == "" and _local_owner == owner):
		var old_owner: String = _local_owner
		_local_key = ""
		_local_owner = ""
		if !old_owner.is_empty():
			_send_sync({"action": "clear"}, old_owner)
	for pid in _remote.keys().duplicate():
		var r = _remote.get(pid)
		if r is Dictionary and str(r.get("key", "")).begins_with(owner + ":"):
			_remote.erase(pid)
			var rh = Globals.get_human_by_id(int(pid)) if Globals != null else null
			if rh != null and is_instance_valid(rh):
				clear_human(rh)
	return removed

static func clear_all() -> void:
	for hid in _applied.keys().duplicate():
		var st = _applied.get(hid)
		if st is Dictionary and st.get("human") != null and is_instance_valid(st.human):
			clear_human(st.human)
	_applied.clear()
	_chars.clear()
	_keys.clear()
	_local_key = ""
	_local_owner = ""
	_remote.clear()

static func get_entry(key: String) -> Dictionary:
	var e = _chars.get(str(key))
	return e if e is Dictionary else {}

static func has_key(key: String) -> bool:
	return _chars.has(str(key))

static func count() -> int:
	return _chars.size()

static func get_all() -> Array:
	var out: Array = []
	for key in _keys:
		if !_chars.has(key):
			continue
		var e: Dictionary = _chars[key]
		out.append({
			"key": str(key),
			"owner": str(e.get("owner", "")),
			"char_id": str(e.get("char_id", "")),
			"name": str(e.get("name", "")),
			"description": str(e.get("description", "")),
			"hash": str(e.get("hash", "")),
			"size": e.get("size", Vector3.ZERO),
			"mode": str(e.get("mode", "")),
			"attach_bone": str(e.get("attach_bone", "")),
			"model": str(e.get("model", "")),
			"version": e.version, "sockets": e.sockets.size(), "shapes": e.collision.shapes.size(),
		})
	return out

static func validate_key(key: String) -> Dictionary:
	var e = _chars.get(str(key))
	if !(e is Dictionary):
		return {"ok": false, "problems": ["not registered"], "key": str(key), "hash": ""}
	var problems: Array = []
	var mp: String = str(e.get("model_path", ""))
	if mp.is_empty() or !FileAccess.file_exists(mp):
		problems.append("model file missing: %s" % str(e.get("model", "")))
	if str(e.get("hash", "")).length() != 12:
		problems.append("bad content hash")
	var md: String = str(e.get("mode", ""))
	if !MODES.has(md) or md == "auto":
		problems.append("bad resolved mode: %s" % md)
	var imported: Dictionary = _import_model(mp) if !mp.is_empty() and FileAccess.file_exists(mp) else {"ok": false, "error": "model missing"}
	if !bool(imported.get("ok", false)):
		problems.append(str(imported.get("error", "model import failed")))
	else:
		var root: Node = imported.get("root")
		if root != null and is_instance_valid(root):
			root.free()
		var bones_chk: Array = imported.get("bones", [])
		if md == "retarget" and (e.get("bone_map", {}) as Dictionary).is_empty():
			for b in RETARGET_CORE:
				if !bones_chk.has(b):
					problems.append("retarget missing bone: %s" % b)
		var bm_chk: Dictionary = e.get("bone_map", {})
		if !bm_chk.is_empty():
			for vn in bm_chk.keys():
				var ci: int = int(bm_chk[vn])
				if ci < 0 or ci >= bones_chk.size():
					problems.append("bone_map '%s' index out of range" % str(vn))
	return {"ok": problems.is_empty(), "problems": problems, "key": str(key), "hash": str(e.get("hash", ""))}


# ---------------------------------------------------------------- apply / clear

static func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for c in node.get_children():
		var r: Skeleton3D = _find_skeleton(c)
		if r != null:
			return r
	return null

static func _rotated_aabb(aabb: AABB, rot_deg: Vector3) -> AABB:
	var basis: Basis = Basis.from_euler(Vector3(deg_to_rad(rot_deg.x), deg_to_rad(rot_deg.y), deg_to_rad(rot_deg.z)))
	var first: Vector3 = basis * aabb.get_endpoint(0)
	var bb: AABB = AABB(first, Vector3.ZERO)
	for i in range(1, 8):
		bb = bb.expand(basis * aabb.get_endpoint(i))
	return bb

static func _fit_scale(entry: Dictionary) -> float:
	## Placement scale: explicit `scale`, or fit_height divided by the model's rotated
	## AABB height (so fit_height is the real in-world height after model_rotation).
	var scale_f: float = float(entry.scale)
	var fh: float = float(entry.fit_height)
	if fh > 0.0:
		var ra: AABB = _rotated_aabb(entry.aabb, entry.rotation)
		if ra.size.y > 0.001:
			scale_f = fh / ra.size.y
	return scale_f

static func _relative_xform(node: Node3D, ancestor: Node) -> Transform3D:
	var xf: Transform3D = Transform3D.IDENTITY
	var n: Node = node
	while n != null and n != ancestor:
		if n is Node3D:
			xf = (n as Node3D).transform * xf
		n = n.get_parent()
	return xf

static func _tag_meshes(node: Node) -> void:
	if node is MeshInstance3D:
		node.set_meta("mod_character_mesh", true)
	for c in node.get_children():
		_tag_meshes(c)

static func _find_vanilla_bone(skel: Skeleton3D, norm_name: String) -> int:
	for i in skel.get_bone_count():
		if _norm_bone(skel.get_bone_name(i)) == norm_name:
			return i
	return -1

static func _visual_parts(human) -> Dictionary:
	if human == null or !is_instance_valid(human):
		return {}
	var mgr = human.get("visual_layer_manager")
	if mgr == null or !is_instance_valid(mgr):
		return {}
	var skm = mgr.get("skeleton_manager")
	if skm == null or !is_instance_valid(skm):
		return {}
	var re = skm.get("RE_skeleton")
	if re == null or !is_instance_valid(re) or !(re is Skeleton3D):
		return {}
	return {"manager": mgr, "skeleton_manager": skm, "re": re}

static func _build_skeleton_map(entry: Dictionary, skel: Skeleton3D, re: Skeleton3D) -> Array:
	## Returns [[custom_idx, vanilla_idx], ...] sorted parent-first by custom index.
	var map: Array = []
	var explicit: Dictionary = entry.get("bone_map", {})
	if !explicit.is_empty() and entry.get("version",1) == 1:
		for vn in explicit.keys():
			var vidx: int = _find_vanilla_bone(re, str(vn))
			var cidx: int = int(explicit[vn])
			if vidx >= 0 and cidx >= 0 and cidx < skel.get_bone_count():
				map.append([cidx, vidx])
	else:
		var custom_by_name: Dictionary = {}
		for i in skel.get_bone_count():
			custom_by_name[_norm_bone(skel.get_bone_name(i))] = i
		for i in re.get_bone_count():
			var vn2: String = _norm_bone(re.get_bone_name(i))
			if explicit.has(vn2):
				map.append([int(explicit[vn2]),i])
			elif custom_by_name.has(vn2) and !explicit.values().has(custom_by_name[vn2]):
				map.append([int(custom_by_name[vn2]), i])
	# sort by custom index (parents before children)
	var n: int = map.size()
	for i in range(n):
		for j in range(0, n - i - 1):
			if int(map[j][0]) > int(map[j + 1][0]):
				var tmp = map[j]
				map[j] = map[j + 1]
				map[j + 1] = tmp
	return map

static func _watch_vanilla_pose(state: Dictionary, re: Skeleton3D) -> void:
	## Godot 4.6+ SkeletonIK3D is a SkeletonModifier3D: its solved pose only exists
	## inside the deferred skeleton update and is not visible to get_bone_global_pose()
	## afterwards. Cache the final pose on skeleton_updated so the driver follows IK.
	if state.has("pose_cb"):
		return
	var cb: Callable = _on_vanilla_skeleton_updated.bind(state)
	re.skeleton_updated.connect(cb)
	state["pose_re"] = re
	state["pose_cb"] = cb
	_capture_vanilla_pose(state, re)

static func _capture_vanilla_pose(state: Dictionary, re: Skeleton3D) -> void:
	var n: int = re.get_bone_count()
	var arr: Array = []
	arr.resize(n)
	for i in n:
		arr[i] = re.get_bone_global_pose(i)
	state["v_final"] = arr

static func _on_vanilla_skeleton_updated(state: Dictionary) -> void:
	var parts: Dictionary = _visual_parts(state.get("human"))
	if parts.is_empty():
		return
	_capture_vanilla_pose(state, parts.re)
	var skel = state.get("skel")
	if skel != null and is_instance_valid(skel) and state.has("map"):
		_update_retarget(state)

static func _unwatch_vanilla_pose(state: Dictionary) -> void:
	var re = state.get("pose_re")
	var cb = state.get("pose_cb")
	state.erase("pose_re")
	state.erase("pose_cb")
	if re != null and is_instance_valid(re) and cb != null and cb is Callable:
		var sig: Signal = (re as Skeleton3D).skeleton_updated
		if sig.is_connected(cb):
			sig.disconnect(cb)

static func _setup_skeleton_driver(state: Dictionary, skel: Skeleton3D, re: Skeleton3D) -> void:
	var entry: Dictionary = state.get("entry", {})
	var map: Array = _build_skeleton_map(entry, skel, re)
	if map.is_empty():
		return
	var custom_rest: Array = []
	var vanilla_rest: Array = []
	for pair in map:
		var cidx: int = int(pair[0])
		var vidx: int = int(pair[1])
		custom_rest.append(skel.get_bone_global_rest(cidx))
		vanilla_rest.append(re.get_bone_global_rest(vidx))
	state["skel"] = skel
	state["map"] = map
	state["custom_rest"] = custom_rest
	state["vanilla_rest"] = vanilla_rest
	_watch_vanilla_pose(state, re)

static func _update_rigid(state: Dictionary) -> void:
	## Keeps the rigid model upright in world space while following the chosen bone:
	## the vanilla visual skeleton's local frame has +Z up and +Y forward, so its world
	## up/forward axes give an orthonormal upright rig frame (identity at rest, no
	## rest-pitch baked in) that follows yaw/lean/fall with the body; the rig origin
	## sits at RE_skeleton's ground point (hips for the default attach bone).
	var parts: Dictionary = _visual_parts(state.get("human"))
	if parts.is_empty():
		return
	var re: Skeleton3D = parts.re
	var rig: Node3D = state.get("rig")
	if rig == null or !is_instance_valid(rig):
		return
	var rb: Basis = re.global_transform.basis.orthonormalized()
	var up_w: Vector3 = rb * Vector3(0.0, 0.0, 1.0)
	var fwd_w: Vector3 = rb * Vector3(0.0, 1.0, 0.0)
	var side_w: Vector3 = up_w.cross(fwd_w).normalized()
	var up_basis: Basis = Basis(side_w, up_w, fwd_w).orthonormalized()
	var pos: Vector3 = re.global_transform.origin
	var attach: String = str(state.get("attach_bone", "hips"))
	if attach != "hips":
		var bidx: int = int(state.get("bone_idx", -1))
		if bidx < 0 or bidx >= re.get_bone_count():
			return
		var final_poses: Array = state.get("v_final", [])
		var bp: Transform3D = final_poses[bidx] if bidx < final_poses.size() else re.get_bone_global_pose(bidx)
		pos = re.global_transform * bp.origin
	rig.global_transform = Transform3D(up_basis, pos)

static func _apply_masks(state: Dictionary) -> void:
	var human = state.get("human")
	var entry: Dictionary = state.get("entry", {})
	var local_owner: bool = human != null and is_instance_valid(human) and int(human.id) == int(Network.steam_id)
	var fp_visible: bool = bool(entry.get("first_person_visible", false))
	var custom: Node = state.get("custom")
	if custom == null or !is_instance_valid(custom):
		return
	var stack: Array = [custom]
	while !stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MeshInstance3D:
			var mi: MeshInstance3D = n
			if local_owner and !fp_visible:
				mi.set_layer_mask_value(1, false)
				mi.set_layer_mask_value(4, true)
			else:
				mi.set_layer_mask_value(1, true)
				mi.set_layer_mask_value(4, false)
		for c in n.get_children():
			stack.append(c)

static func _hide_vanilla(state: Dictionary) -> void:
	var parts: Dictionary = _visual_parts(state.get("human"))
	if parts.is_empty():
		return
	var entry: Dictionary = state.get("entry", {})
	if !bool(entry.get("hide_vanilla", true)):
		return
	var hidden: Dictionary = state.get("hidden", {})
	var stack: Array = [parts.re]
	while !stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MeshInstance3D and !n.has_meta("mod_character_mesh"):
			var iid: int = n.get_instance_id()
			if !hidden.has(iid):
				hidden[iid] = {"node": n, "was": (n as MeshInstance3D).visible}
			if (n as MeshInstance3D).visible:
				(n as MeshInstance3D).visible = false
		for c in n.get_children():
			stack.append(c)
	state["hidden"] = hidden

static func _restore_hidden(state: Dictionary) -> void:
	var hidden: Dictionary = state.get("hidden", {})
	for iid in hidden.keys():
		var rec = hidden[iid]
		if rec is Dictionary and rec.get("node") != null and is_instance_valid(rec.node):
			(rec.node as MeshInstance3D).visible = bool(rec.get("was", true))
	hidden.clear()

static func apply_to_human(human, key: String, is_local: bool = false) -> bool:
	## Applies a registered character to a live Human (replacing any previous one on it).
	if human == null or !is_instance_valid(human):
		return false
	var entry: Dictionary = get_entry(str(key))
	if entry.is_empty():
		return false
	var parts: Dictionary = _visual_parts(human)
	if parts.is_empty():
		return false
	clear_human(human)
	var imported: Dictionary = _import_model(str(entry.model_path))
	if !bool(imported.get("ok", false)):
		return false
	var root: Node = imported.root
	var re: Skeleton3D = parts.re
	var state: Dictionary = {"human": human, "entry": entry, "key": str(key), "hidden": {}, "mode": str(entry.mode), "is_local": is_local}
	var v3_active: bool = int(entry.get("core_version", 1)) >= 3
	if v3_active and !RIG_V3.prepare_visuals(state, root, re):
		root.free()
		return false
	if str(entry.mode) == "retarget":
		var skel: Skeleton3D = _find_skeleton(root)
		if skel == null:
			root.free()
			return false
		var rel: Transform3D = _relative_xform(skel, root)
		skel.get_parent().remove_child(skel)
		root.free()
		var scale_f: float = _fit_scale(entry)
		var rot_deg: Vector3 = entry.rotation
		var placement: Transform3D = Transform3D(Basis.from_euler(Vector3(deg_to_rad(rot_deg.x), deg_to_rad(rot_deg.y), deg_to_rad(rot_deg.z))).scaled(Vector3.ONE * scale_f), entry.offset)
		var m_total: Transform3D = placement * rel
		skel.transform = m_total
		re.add_child(skel)
		_tag_meshes(skel)
		state["custom"] = skel
		if v3_active:
			RIG_V3.attach(state, re)
		state["m_total"] = m_total
		state["m_inv"] = m_total.affine_inverse()
		_setup_skeleton_driver(state, skel, re)
		_applied[human.get_instance_id()] = state
		_update_retarget(state)
	else:
		# rigid: upright follower rig (no inherited skeleton pitch), model placed at ground
		var bone_name: String = str(entry.attach_bone)
		var bone_idx: int = _find_vanilla_bone(re, bone_name)
		if bone_idx < 0:
			root.free()
			return false
		var rig: Node3D = Node3D.new()
		rig.name = "mod_character_rig"
		re.add_child(rig)
		var scale_f: float = _fit_scale(entry)
		var rot_deg: Vector3 = entry.rotation
		var rot_basis: Basis = Basis.from_euler(Vector3(deg_to_rad(rot_deg.x), deg_to_rad(rot_deg.y), deg_to_rad(rot_deg.z)))
		var basis: Basis = rot_basis * Basis.from_scale(Vector3.ONE * scale_f)
		# placed AABB in rig local space (after rotation + scale): feet at y=0, centered on x/z
		var ra: AABB = _rotated_aabb(entry.get("aabb", AABB()), entry.rotation)
		var off: Vector3 = entry.offset
		var pos: Vector3 = Vector3(off.x - scale_f * ra.get_center().x, off.y - scale_f * ra.position.y, off.z - scale_f * ra.get_center().z)
		root.transform = Transform3D(basis, pos)
		rig.add_child(root)
		_tag_meshes(root)
		state["custom"] = rig
		state["model"] = root
		state["rig"] = rig
		state["attach_bone"] = bone_name
		state["bone_idx"] = bone_idx
		_watch_vanilla_pose(state, re)
		if !(entry.get("bone_map", {}) as Dictionary).is_empty():
			var skel_r: Skeleton3D = _find_skeleton(root)
			if skel_r != null:
				var rel_custom: Transform3D = root.transform * _relative_xform(skel_r, root)
				state["rel_custom"] = rel_custom
				_setup_skeleton_driver(state, skel_r, re)
		_applied[human.get_instance_id()] = state
		_update_rigid(state)
		_update_retarget(state)
		if v3_active:
			RIG_V3.attach(state, re)
	if entry.version == 2:
		Fit.prepare(state,re)
		_update_fit(state,re)
		_update_retarget(state)
	if v3_active and state.has("skel"):
		RIG_V3.prepare_ik(state, re)
		RIG_V3.update_ik(state, state.skel)
	_apply_masks(state)
	_hide_vanilla(state)
	return true

static func clear_human(human) -> void:
	if human == null or !is_instance_valid(human):
		return
	var hid: int = human.get_instance_id()
	var state = _applied.get(hid)
	if !(state is Dictionary):
		return
	_applied.erase(hid)
	_unwatch_vanilla_pose(state)
	if state.has("markers"): Fit.restore(state)
	_restore_hidden(state)
	var custom: Node = state.get("custom")
	if custom != null and is_instance_valid(custom):
		custom.queue_free()

static func clear_key_everywhere(key: String) -> void:
	_clear_key_everywhere(key)

static func _clear_key_everywhere(key: String) -> void:
	for hid in _applied.keys().duplicate():
		var st = _applied.get(hid)
		if st is Dictionary and str(st.get("key", "")) == key and st.get("human") != null and is_instance_valid(st.human):
			clear_human(st.human)
	for pid in _remote.keys().duplicate():
		var r = _remote.get(pid)
		if r is Dictionary and str(r.get("key", "")) == key:
			_remote.erase(pid)

static func _update_retarget(state: Dictionary) -> void:
	var human = state.get("human")
	if human == null or !is_instance_valid(human):
		return
	var parts: Dictionary = _visual_parts(human)
	if parts.is_empty():
		return
	var re: Skeleton3D = parts.re
	var skel: Skeleton3D = state.get("skel")
	if skel == null or !is_instance_valid(skel):
		return
	var m_total: Transform3D = state.get("m_total", Transform3D.IDENTITY)
	var map: Array = state.get("map", [])
	if map.is_empty():
		return
	var rig_drv: Node3D = state.get("rig")
	if rig_drv != null and is_instance_valid(rig_drv) and state.has("rel_custom"):
		m_total = re.global_transform.affine_inverse() * rig_drv.global_transform * state.get("rel_custom", Transform3D.IDENTITY)
	var custom_rest: Array = state.get("custom_rest", [])
	var vanilla_rest: Array = state.get("vanilla_rest", [])
	var final_poses: Array = state.get("v_final", [])
	# Retarget by global rotation delta applied hierarchically as LOCAL bone rotations:
	# each mapped custom bone gets the vanilla bone's final global orientation delta
	# (rest -> posed, conjugation by the custom->vanilla-space transform) relative to
	# its own custom parent's posed basis. Rest translations stay untouched, so the
	# model keeps its own proportions and limbs pivot around its own joints.
	var m_rot: Basis = m_total.basis.orthonormalized()
	var m_rot_inv: Basis = m_rot.inverse()
	for i in map.size():
		var cidx: int = int(map[i][0])
		var vidx: int = int(map[i][1])
		var v_rest: Transform3D = vanilla_rest[i]
		var v_pose: Transform3D = final_poses[vidx] if vidx < final_poses.size() else re.get_bone_global_pose(vidx)
		var r_van: Basis = v_pose.basis.orthonormalized() * v_rest.basis.orthonormalized().inverse()
		var r_custom: Basis = (m_rot_inv * r_van * m_rot).orthonormalized()
		var b_des: Basis = (r_custom * (custom_rest[i] as Transform3D).basis.orthonormalized()).orthonormalized()
		var pidx: int = skel.get_bone_parent(cidx)
		var p_basis: Basis = Basis.IDENTITY
		if pidx >= 0:
			p_basis = skel.get_bone_global_pose(pidx).basis.orthonormalized()
		var b_local: Basis = (p_basis.inverse() * b_des).orthonormalized()
		skel.set_bone_pose_rotation(cidx, b_local.get_rotation_quaternion())
	if state.has("limbs"): Fit.pose(state, skel)
	if int(state.get("entry", {}).get("core_version", 1)) >= 3:
		RIG_V3.update_ik(state, skel)

static func fit_caps() -> Array:
	var caps = []
	for e in _chars.values():
		if str((e.get("collision", {}) as Dictionary).get("mode", "vanilla")) == "proxy":
			caps.append(e.get("cap", ""))
	return caps

static func _update_fit(st: Dictionary, re: Skeleton3D) -> void:
	var allow: bool = Network.is_offline_lobby
	if !allow and Network.lobby_id != 0 and st.entry.collision.mode == "proxy":
		var net = re.get_node_or_null("/root/ModNet")
		allow = net != null and net.has_method("can_use_character_fit") and net.can_use_character_fit(st.entry.cap, st.entry.owner)
	Fit.update(st, re, allow)

static func tick() -> void:
	## Called every frame by ModLoader: updates applied characters, late-spawned vanilla
	## layers, retarget poses, pending local/remote selections.
	for hid in _applied.keys().duplicate():
		var st = _applied.get(hid)
		if !(st is Dictionary) or st.get("human") == null or !is_instance_valid(st.human):
			_applied.erase(hid)
			continue
		_hide_vanilla(st)
		if str(st.get("mode", "")) == "rigid":
			_update_rigid(st)
		if st.has("skel") and st.has("map"):
			_update_retarget(st)
		if int(st.get("entry", {}).get("core_version", 1)) >= 3:
			var v3_parts: Dictionary = _visual_parts(st.human)
			if !v3_parts.is_empty() and st.has("attachments"):
				RIG_V3.update_attachments(st, v3_parts.re)
		if st.has("markers"):
			var parts = _visual_parts(st.human)
			if !parts.is_empty(): _update_fit(st,parts.re)
	# pending local selection (applies when the local human spawns / respawns)
	if !_local_key.is_empty():
		var lh = Globals.get_human_by_id(Network.steam_id) if Globals != null else null
		if lh != null and is_instance_valid(lh):
			var lid: int = lh.get_instance_id()
			var stl = _applied.get(lid)
			if !(stl is Dictionary) or str(stl.get("key", "")) != _local_key:
				apply_to_human(lh, _local_key, true)
	# remote selections
	for pid in _remote.keys():
		var r = _remote.get(pid)
		if !(r is Dictionary):
			continue
		var rh = Globals.get_human_by_id(int(pid)) if Globals != null else null
		if rh != null and is_instance_valid(rh):
			var rid: int = rh.get_instance_id()
			var str_ = _applied.get(rid)
			if !(str_ is Dictionary) or str(str_.get("key", "")) != str(r.get("key", "")):
				apply_to_human(rh, str(r.get("key", "")), false)


# ---------------------------------------------------------------- local selection + sync

static func apply_local(key: String, sync: bool = true) -> bool:
	var entry: Dictionary = get_entry(str(key))
	if entry.is_empty():
		return false
	var lh = Globals.get_human_by_id(Network.steam_id) if Globals != null else null
	if lh != null and is_instance_valid(lh):
		if !apply_to_human(lh, str(key), true):
			return false
	_local_key = str(key)
	_local_owner = str(entry.get("owner", ""))
	if sync:
		_send_sync({"action": "set", "key": str(key), "hash": str(entry.get("hash", ""))}, _local_owner)
	return true

static func clear_local(sync: bool = true) -> void:
	var lh = Globals.get_human_by_id(Network.steam_id) if Globals != null else null
	if lh != null and is_instance_valid(lh):
		clear_human(lh)
	var owner_mod: String = _local_owner
	var had: bool = !_local_key.is_empty()
	_local_key = ""
	_local_owner = ""
	if sync and had and !owner_mod.is_empty():
		_send_sync({"action": "clear"}, owner_mod)

static func get_local_key() -> String:
	return _local_key

static func set_local_expression(name: String, weight: float) -> bool:
	## Changes an expression on the local applied character only. It never sends
	## a network packet and returns false for legacy or missing local characters.
	if _local_key.is_empty() or !is_finite(weight) or weight < 0.0 or weight > 1.0:
		return false
	var entry: Dictionary = get_entry(_local_key)
	if entry.is_empty() or int(entry.get("core_version", 1)) < 3:
		return false
	var lh = Globals.get_human_by_id(Network.steam_id) if Globals != null else null
	if lh == null or !is_instance_valid(lh):
		return false
	var state = _applied.get(lh.get_instance_id())
	if !(state is Dictionary) or !state.has("features"):
		return false
	var changed: bool = V3.set_expression(state.features, name, weight)
	if changed:
		var expressions: Dictionary = entry.get("expressions", {})
		expressions[name] = weight
		entry["expressions"] = expressions
		_chars[_local_key] = entry
	return changed

static func get_local_payload() -> Dictionary:
	if _local_key.is_empty():
		return {}
	var entry: Dictionary = get_entry(_local_key)
	if entry.is_empty():
		return {}
	return {"action": "set", "key": _local_key, "hash": str(entry.get("hash", "")), "owner_mod": _local_owner}

static func _send_sync(payload: Dictionary, owner_mod: String) -> void:
	var mn = Engine.get_main_loop().root.get_node_or_null("ModNet") if Engine.get_main_loop() is SceneTree else null
	if mn != null and mn.has_method("send_character"):
		mn.send_character(payload, owner_mod)

static func handle_remote_payload(payload: Dictionary, origin: int) -> void:
	## Called by ModNet when a "character" packet arrives from a synced peer.
	if origin <= 0:
		return
	var action: String = str(payload.get("action", ""))
	if action == "clear":
		_remote.erase(origin)
		var hc = Globals.get_human_by_id(origin) if Globals != null else null
		if hc != null and is_instance_valid(hc):
			clear_human(hc)
		return
	if action != "set":
		return
	var key: String = str(payload.get("key", ""))
	var hash_v: String = str(payload.get("hash", ""))
	var entry: Dictionary = get_entry(key)
	if entry.is_empty():
		_warn_remote("char_missing_" + key, "character pack not installed here - skipped '%s' from peer %d" % [key, origin])
		if ModLoader != null:
			ModLoader.publish("modnet.character_skipped", {"character": key, "origin": origin, "reason": "not installed"})
		return
	if str(entry.get("hash", "")) != hash_v:
		_warn_remote("char_hash_" + key, "character pack version mismatch - skipped '%s' from peer %d" % [key, origin])
		if ModLoader != null:
			ModLoader.publish("modnet.character_skipped", {"character": key, "origin": origin, "reason": "version mismatch"})
		return
	_remote[origin] = {"key": key, "hash": hash_v}
	var h = Globals.get_human_by_id(origin) if Globals != null else null
	if h != null and is_instance_valid(h):
		apply_to_human(h, key, false)

static func _warn_remote(_k: String, msg: String) -> void:
	push_warning("[ModCharacters] " + msg)

static func on_peer_lost(peer_id: int) -> void:
	_remote.erase(peer_id)
	var h = Globals.get_human_by_id(peer_id) if Globals != null else null
	if h != null and is_instance_valid(h):
		clear_human(h)

static func get_remote_keys() -> Dictionary:
	return _remote.duplicate(true)

static func get_applied_count() -> int:
	return _applied.size()
