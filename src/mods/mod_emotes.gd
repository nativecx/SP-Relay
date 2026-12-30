extends RefCounted
## ModEmotes - emote registry + clip playback for any Human (core API v6).
##
## A mod registers a dance / gesture clip from a .glb / .gltf that carries a Skeleton3D
## and an AnimationPlayer (Mixamo-style "mixamorig_*" bone names, or bones named like the
## vanilla rig). The clip is sampled once at register time into per-bone global rotation
## deltas for the 17 vanilla body bones (hips, tummy, midsection, shoulders, head, arms,
## legs) plus a centred root offset. Playback mounts a SkeletonModifier3D on the Human's
## vanilla visual skeleton (RE_skeleton): it parks the game's IK modifiers, keeps the
## skeleton upright, and writes the clip pose every skeleton update, so:
##   - vanilla characters (main characters / cosmetic layers) dance on their own rig,
##   - whole-character GLB models (MOD_CHARACTERS) follow through the existing
##     vanilla -> custom retarget on skeleton_updated,
##   - remote players running this mod see the emote via ModNet ("emote" channel).
## The local emote cancels on movement / action input, death, ragdoll or when the human
## is replaced; stopping restores the skeleton poses and re-enables the IK modifiers.

const SAMPLE_HZ: float = 30.0
const EMOTE_ID_MAX: int = 32
const MAX_FRAMES: int = 2400
const MAX_HORIZ_OFFSET: float = 0.55
const MAX_VERT_OFFSET: float = 0.45
const NAME_MAX: int = 48
const DESC_MAX: int = 240
const CLIP_MAX: int = 64
const MIN_MAPPED_BONES: int = 6

const BONE_ORDER: Array[String] = [
	"hips", "tummy", "midsection", "shoulders", "head",
	"upper_arm_l", "forearm_l", "hand_l",
	"upper_arm_r", "forearm_r", "hand_r",
	"thigh_l", "shin_l", "foot_l",
	"thigh_r", "shin_r", "foot_r",
]

## vanilla bone -> normalised Mixamo bone key (numeric suffixes stripped).
const MIXAMO_BONES: Dictionary = {
	"hips": "mixamorig_hips",
	"tummy": "mixamorig_spine",
	"midsection": "mixamorig_spine1",
	"shoulders": "mixamorig_spine2",
	"head": "mixamorig_head",
	"upper_arm_l": "mixamorig_leftarm",
	"forearm_l": "mixamorig_leftforearm",
	"hand_l": "mixamorig_lefthand",
	"upper_arm_r": "mixamorig_rightarm",
	"forearm_r": "mixamorig_rightforearm",
	"hand_r": "mixamorig_righthand",
	"thigh_l": "mixamorig_leftupleg",
	"shin_l": "mixamorig_leftleg",
	"foot_l": "mixamorig_leftfoot",
	"thigh_r": "mixamorig_rightupleg",
	"shin_r": "mixamorig_rightleg",
	"foot_r": "mixamorig_rightfoot",
}

const CANCEL_ACTIONS: Array[String] = [
	"forward", "back", "left", "right", "jump", "crouch",
	"primary_item_action", "secondary_item_action", "alt_primary_item_action",
	"bash", "grab", "drop_item",
]

static var _emotes: Dictionary = {}    # key -> entry
static var _keys: Array = []
static var _active: Dictionary = {}    # human instance id -> state
static var _remote: Dictionary = {}    # peer id -> {"key", "hash", "owner_mod"}
static var _local_key: String = ""
static var _local_owner: String = ""
static var _local_hash: String = ""


# ---------------------------------------------------------------- driver (SkeletonModifier3D)

class EmoteDriver extends SkeletonModifier3D:
	var state: Dictionary = {}

	func _global_basis_of(skel: Skeleton3D, idx: int, posed: Dictionary) -> Basis:
		if posed.has(idx):
			return posed[idx]
		var pidx: int = skel.get_bone_parent(idx)
		if pidx >= 0 and (posed.has(pidx) or _has_posed_ancestor(skel, pidx, posed)):
			var pg: Basis = _global_basis_of(skel, pidx, posed)
			var local_rest: Basis = skel.get_bone_rest(idx).basis.orthonormalized()
			return (pg * local_rest).orthonormalized()
		return skel.get_bone_global_rest(idx).basis.orthonormalized()

	func _has_posed_ancestor(skel: Skeleton3D, idx: int, posed: Dictionary) -> bool:
		var cur: int = idx
		var guard: int = 0
		while cur >= 0 and guard < 64:
			if posed.has(cur):
				return true
			cur = skel.get_bone_parent(cur)
			guard += 1
		return false

	func _process_modification() -> void:
		if state.is_empty():
			return
		var skel: Skeleton3D = get_skeleton()
		if skel == null:
			return
		var re = state.get("re")
		if re == null or !is_instance_valid(re) or re != skel:
			return
		var entry: Dictionary = state.get("entry", {})
		var frames: Array = entry.get("frames", [])
		var n: int = frames.size()
		if n <= 0:
			return
		var length: float = maxf(float(entry.get("length", 1.0)), 0.001)
		var loop: bool = bool(entry.get("loop", true))
		var t: float = float(state.get("time", 0.0)) * float(entry.get("speed", 1.0))
		if loop:
			t = fposmod(t, length)
		else:
			t = clampf(t, 0.0, length)
		var fpos: float = t / length * float(n)
		var i0: int = int(floor(fpos)) % n
		var i1: int = (i0 + 1) % n
		var frac: float = fpos - floor(fpos)
		if !loop and fpos >= float(n) - 0.0001:
			i0 = n - 1
			i1 = n - 1
			frac = 0.0
		# upright ground frame from the game's placement; if the game did not refresh the
		# skeleton transform this frame (headless / idle networker), reuse our last frame.
		var cur_xf: Transform3D = skel.global_transform
		var up_basis: Basis = Basis.IDENTITY
		var skel_basis: Basis = Basis.IDENTITY
		var ground: Vector3 = cur_xf.origin
		var prev = state.get("applied_xf", null)
		if prev != null and prev is Transform3D and cur_xf.is_equal_approx(prev):
			up_basis = state.get("up_basis", Basis.IDENTITY)
			skel_basis = state.get("skel_basis", Basis.IDENTITY)
			ground = state.get("ground", cur_xf.origin)
		else:
			# raw RE_skeleton frame: local +Z = up, local +Y = forward, local +X = -side
			var rb: Basis = cur_xf.basis.orthonormalized()
			var up_w: Vector3 = rb * Vector3(0.0, 0.0, 1.0)
			var fwd_w: Vector3 = rb * Vector3(0.0, 1.0, 0.0)
			var side_w: Vector3 = up_w.cross(fwd_w).normalized()
			up_basis = Basis(side_w, up_w, fwd_w).orthonormalized()
			skel_basis = Basis(-side_w, fwd_w, up_w).orthonormalized()
			ground = cur_xf.origin
			state["up_basis"] = up_basis
			state["skel_basis"] = skel_basis
			state["ground"] = ground
		var fr0: Array = frames[i0]
		var fr1: Array = frames[i1]
		var p0: Vector3 = fr0[1]
		var p1: Vector3 = fr1[1]
		var max_h: float = float(state.get("max_h", 0.55))
		var max_v: float = float(state.get("max_v", 0.45))
		var off_c: Vector3 = p0.lerp(p1, frac) * float(state.get("pos_scale", 1.0))
		off_c.x = clampf(off_c.x, -max_h, max_h)
		off_c.z = clampf(off_c.z, -max_h, max_h)
		off_c.y = clampf(off_c.y, -max_v, max_v)
		var new_xf: Transform3D = Transform3D(skel_basis, ground + up_basis * off_c)
		skel.global_transform = new_xf
		state["applied_xf"] = new_xf
		# bone rotations (rotation-only retarget from the sampled clip deltas)
		var c2l: Basis = state.get("c2l", Basis.IDENTITY)
		var c2l_t: Basis = c2l.transposed()
		var bone_indices: Array = state.get("bone_indices", [])
		var rest_globals: Array = state.get("rest_globals", [])
		var parents: Array = state.get("parents", [])
		var r0_arr: Array = fr0[0]
		var r1_arr: Array = fr1[0]
		var posed: Dictionary = {}
		for i in bone_indices.size():
			var bidx: int = int(bone_indices[i])
			if bidx < 0:
				continue
			var q0: Quaternion = r0_arr[i]
			var q1: Quaternion = r1_arr[i]
			var qd: Quaternion = q0.slerp(q1, frac)
			var d_loc: Basis = c2l * Basis(qd) * c2l_t
			var des: Basis = d_loc * (rest_globals[i] as Basis)
			var pidx: int = int(parents[i])
			var p_basis: Basis = Basis.IDENTITY
			if pidx >= 0:
				p_basis = _global_basis_of(skel, pidx, posed)
			var local_b: Basis = (p_basis.inverse() * des).orthonormalized()
			skel.set_bone_pose_rotation(bidx, local_b.get_rotation_quaternion())
			posed[bidx] = des


# ---------------------------------------------------------------- registry helpers

static func emote_key(owner: String, emote_id: String) -> String:
	return "%s:%s" % [owner, emote_id]

static func _valid_id(s: String) -> bool:
	if s.is_empty() or s.length() > EMOTE_ID_MAX:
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

static func _strip_numeric_suffix(norm: String) -> String:
	var s: String = norm
	while true:
		var us: int = s.rfind("_")
		if us <= 0:
			break
		var tail: String = s.substr(us + 1)
		if tail.is_valid_int():
			s = s.substr(0, us)
		else:
			break
	return s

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
	var clip_raw: String = str(opts.get("clip", "")).strip_edges()
	var loop_v: bool = bool(opts.get("loop", true))
	var speed_v = opts.get("speed", 1.0)
	var speed_f: float = 1.0
	if speed_v is int or speed_v is float:
		var sf: float = float(speed_v)
		if is_finite(sf):
			speed_f = clampf(sf, 0.25, 3.0)
	return {
		"name": name_raw.left(NAME_MAX) if !name_raw.is_empty() else "",
		"description": desc_raw.left(DESC_MAX),
		"clip": clip_raw.left(CLIP_MAX),
		"loop": loop_v,
		"speed": speed_f,
	}

static func _find_all(node: Node, cls_name: String, out: Array) -> void:
	if cls_name == "Skeleton3D" and node is Skeleton3D:
		out.append(node)
	elif cls_name == "AnimationPlayer" and node is AnimationPlayer:
		out.append(node)
	for c in node.get_children():
		_find_all(c, cls_name, out)

static func _relative_xform(node: Node3D, ancestor: Node) -> Transform3D:
	var xf: Transform3D = Transform3D.IDENTITY
	var n: Node = node
	while n != null and n != ancestor:
		if n is Node3D:
			xf = (n as Node3D).transform * xf
		n = n.get_parent()
	return xf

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

static func _find_bone(skel: Skeleton3D, norm_name: String) -> int:
	for i in skel.get_bone_count():
		if _norm_bone(skel.get_bone_name(i)) == norm_name:
			return i
	return -1

static func _canon_to_local() -> Basis:
	## canonical emote frame (X = character left, Y = up, Z = forward) -> RE_skeleton
	## local frame (left = -X, up = +Z, forward = +Y), both right-handed.
	return Basis(Vector3(-1.0, 0.0, 0.0), Vector3(0.0, 0.0, 1.0), Vector3(0.0, 1.0, 0.0))


# ---------------------------------------------------------------- sampling

static func _sample_clip(anim: Animation, skel: Skeleton3D, rel: Transform3D) -> Dictionary:
	## Samples a humanoid clip into per-frame global rotation deltas for BONE_ORDER and a
	## centred root offset, both in a canonical frame (X left, Y up, Z forward).
	var key_to_idx: Dictionary = {}
	for i in skel.get_bone_count():
		var k: String = _strip_numeric_suffix(_norm_bone(skel.get_bone_name(i)))
		if !key_to_idx.has(k):
			key_to_idx[k] = i
	var mix_idx: Array = []
	var mapped_count: int = 0
	for bn in BONE_ORDER:
		var want: String = str(MIXAMO_BONES.get(bn, ""))
		var idx: int = -1
		if !want.is_empty() and key_to_idx.has(want):
			idx = int(key_to_idx[want])
		elif key_to_idx.has(bn):
			idx = int(key_to_idx[bn])
		mix_idx.append(idx)
		if idx >= 0:
			mapped_count += 1
	if mapped_count < MIN_MAPPED_BONES or int(mix_idx[0]) < 0:
		return {"ok": false, "error": "clip skeleton needs humanoid bones (Mixamo mixamorig_* or vanilla names); mapped %d/%d" % [mapped_count, BONE_ORDER.size()]}
	# track -> bone index
	var track_info: Array = []
	for ti in anim.get_track_count():
		var ttype: int = anim.track_get_type(ti)
		if ttype != Animation.TYPE_ROTATION_3D and ttype != Animation.TYPE_POSITION_3D:
			continue
		var path: NodePath = anim.track_get_path(ti)
		if path.get_subname_count() <= 0:
			continue
		var bname: String = str(path.get_subname(0))
		var bidx: int = skel.find_bone(bname)
		if bidx >= 0:
			track_info.append([ti, ttype, bidx])
	if track_info.is_empty():
		return {"ok": false, "error": "clip has no skeletal tracks"}
	# canonical frame from the rest pose (root space is Y-up per glTF)
	var up_dir: Vector3 = Vector3.UP
	var left_dir: Vector3 = Vector3.RIGHT
	var li: int = int(mix_idx[BONE_ORDER.find("upper_arm_l")])
	var ri: int = int(mix_idx[BONE_ORDER.find("upper_arm_r")])
	if li >= 0 and ri >= 0:
		var p_l: Vector3 = (rel * skel.get_bone_global_rest(li)).origin
		var p_r: Vector3 = (rel * skel.get_bone_global_rest(ri)).origin
		var lv: Vector3 = p_l - p_r
		lv = lv - up_dir * lv.dot(up_dir)
		if lv.length() > 0.001:
			left_dir = lv.normalized()
	var fwd_dir: Vector3 = left_dir.cross(up_dir).normalized()
	var up2: Vector3 = fwd_dir.cross(left_dir).normalized()
	var c_mix: Basis = Basis(left_dir, up2, fwd_dir).orthonormalized()
	var c_mix_t: Basis = c_mix.transposed()
	var hips_idx: int = int(mix_idx[0])
	var hips_rest_pos: Vector3 = (rel * skel.get_bone_global_rest(hips_idx)).origin
	var rest_basis: Array = []
	for i in BONE_ORDER.size():
		var mi: int = int(mix_idx[i])
		if mi >= 0:
			rest_basis.append((rel * skel.get_bone_global_rest(mi)).basis.orthonormalized())
		else:
			rest_basis.append(Basis.IDENTITY)
	var length: float = anim.length
	var steps: int = clampi(int(ceil(length * SAMPLE_HZ)), 2, MAX_FRAMES)
	var frames: Array = []
	var mean_xz: Vector2 = Vector2.ZERO
	for fi in steps:
		var time: float = float(fi) / float(steps) * length
		for tr in track_info:
			var ti2: int = int(tr[0])
			var tt2: int = int(tr[1])
			var bi2: int = int(tr[2])
			if tt2 == Animation.TYPE_ROTATION_3D:
				var q: Quaternion = anim.rotation_track_interpolate(ti2, time)
				skel.set_bone_pose_rotation(bi2, q)
			elif tt2 == Animation.TYPE_POSITION_3D:
				var p: Vector3 = anim.position_track_interpolate(ti2, time)
				skel.set_bone_pose_position(bi2, p)
		var rots: Array = []
		# Skeleton3D's cached global pose is not refreshed outside the tree, so compose
		# the local poses along the parent chain ourselves (bones are parent-first).
		var bone_globals: Array = []
		var bcount: int = skel.get_bone_count()
		for bi in bcount:
			var lp: Transform3D = skel.get_bone_pose(bi)
			var par: int = skel.get_bone_parent(bi)
			if par >= 0 and par < bone_globals.size():
				bone_globals.append((bone_globals[par] as Transform3D) * lp)
			else:
				bone_globals.append(lp)
		for i in BONE_ORDER.size():
			var mi2: int = int(mix_idx[i])
			if mi2 < 0:
				rots.append(Quaternion.IDENTITY)
				continue
			var g: Transform3D = rel * (bone_globals[mi2] as Transform3D)
			var d_root: Basis = g.basis.orthonormalized() * (rest_basis[i] as Basis).inverse()
			var d_c: Basis = c_mix_t * d_root * c_mix
			rots.append(d_c.get_rotation_quaternion().normalized())
		var hp: Vector3 = (rel * (bone_globals[hips_idx] as Transform3D)).origin - hips_rest_pos
		var hp_c: Vector3 = c_mix_t * hp
		mean_xz += Vector2(hp_c.x, hp_c.z)
		frames.append([rots, hp_c])
	mean_xz /= float(steps)
	for fi in steps:
		var fr: Array = frames[fi]
		var fp: Vector3 = fr[1]
		fp.x -= mean_xz.x
		fp.z -= mean_xz.y
		fr[1] = fp
	return {"ok": true, "error": "", "frames": frames, "steps": steps, "length": length, "hips_height": absf(hips_rest_pos.dot(up2)), "mapped": mapped_count}


# ---------------------------------------------------------------- register / unregister

static func register(owner: String, emote_id: String, opts: Dictionary, mod_dir: String) -> Dictionary:
	if owner.is_empty() or owner.length() > 64:
		return _fail("invalid mod id")
	if !_valid_id(emote_id):
		return _fail("emote id must be 1-%d chars of A-Z a-z 0-9 _ -" % EMOTE_ID_MAX)
	if !(opts is Dictionary):
		return _fail("options must be a Dictionary")
	var key: String = emote_key(owner, emote_id)
	if _emotes.has(key):
		return _fail("emote '%s' is already registered (unregister it first)" % key)
	var model_rel: String = str(opts.get("model", ""))
	if model_rel.is_empty():
		return _fail("missing 'model' (a .glb / .gltf with a rigged, animated skeleton)")
	var ext: String = model_rel.get_extension().to_lower()
	if ext != "glb" and ext != "gltf":
		return _fail("model must be a .glb or .gltf file (got '.%s')" % ext)
	var full_model: String = _resolve_path(model_rel, mod_dir)
	if full_model.is_empty():
		return _fail("model path must stay beside the mod (no '..' or drive paths): %s" % model_rel)
	if !FileAccess.file_exists(full_model):
		return _fail("model file not found: %s" % model_rel)
	var cfg: Dictionary = _sanitize_opts(opts)
	var doc: GLTFDocument = GLTFDocument.new()
	var st: GLTFState = GLTFState.new()
	var err: int = doc.append_from_file(full_model, st)
	if err != OK:
		return _fail("model import failed (error %d): %s" % [err, model_rel])
	var root: Node = doc.generate_scene(st)
	if root == null:
		return _fail("model produced no scene: %s" % model_rel)
	var skels: Array = []
	_find_all(root, "Skeleton3D", skels)
	var aps: Array = []
	_find_all(root, "AnimationPlayer", aps)
	if skels.is_empty():
		root.free()
		return _fail("emote model has no Skeleton3D: %s" % model_rel)
	if aps.is_empty():
		root.free()
		return _fail("emote model has no AnimationPlayer: %s" % model_rel)
	var skel: Skeleton3D = skels[0]
	var ap: AnimationPlayer = aps[0]
	var anim_list: PackedStringArray = ap.get_animation_list()
	if anim_list.is_empty():
		root.free()
		return _fail("emote model has no animations: %s" % model_rel)
	var clip_name: String = str(cfg.clip)
	if clip_name.is_empty():
		clip_name = str(anim_list[0])
	elif !ap.has_animation(clip_name):
		root.free()
		return _fail("animation clip '%s' not found (available: %s)" % [clip_name, ", ".join(anim_list)])
	var anim: Animation = ap.get_animation(clip_name)
	if anim == null or anim.length <= 0.01:
		root.free()
		return _fail("animation clip '%s' is empty" % clip_name)
	var rel: Transform3D = _relative_xform(skel, root)
	var sampled: Dictionary = _sample_clip(anim, skel, rel)
	root.free()
	if !bool(sampled.get("ok", false)):
		return _fail(str(sampled.get("error", "clip sampling failed")))
	var md5: String = FileAccess.get_md5(full_model)
	if md5.is_empty():
		return _fail("could not hash model file")
	var content_hash: String = ("%s|%s|%s" % [emote_id, md5, JSON.stringify(cfg)]).sha256_text().substr(0, 12)
	var entry: Dictionary = {
		"key": key,
		"owner": owner,
		"emote_id": emote_id,
		"name": str(cfg.name) if !str(cfg.name).is_empty() else emote_id.capitalize(),
		"description": str(cfg.description),
		"model": model_rel,
		"model_path": full_model,
		"hash": content_hash,
		"clip": clip_name,
		"length": float(sampled.length),
		"loop": bool(cfg.loop),
		"speed": float(cfg.speed),
		"frames": sampled.frames,
		"frame_count": int(sampled.steps),
		"hips_height": float(sampled.hips_height),
		"mapped_bones": int(sampled.mapped),
		"mod_dir": mod_dir,
	}
	_emotes[key] = entry
	_keys.append(key)
	return {"ok": true, "error": "", "key": key, "hash": content_hash, "length": float(entry.length), "frames": int(entry.frame_count)}


static func unregister(owner: String, emote_id: String) -> bool:
	var key: String = emote_key(owner, emote_id)
	if !_emotes.has(key):
		return false
	_clear_key_everywhere(key)
	_emotes.erase(key)
	_keys.erase(key)
	return true

static func unregister_owner(owner: String) -> int:
	var removed: int = 0
	# send the stop packet while the local owner is still known (disable/reload mid-emote)
	if _local_key.begins_with(owner + ":"):
		var lh = Globals.get_human_by_id(Network.steam_id) if Globals != null else null
		if lh != null and is_instance_valid(lh):
			stop_on_human(lh)
		_clear_local(true)
	for key in _keys.duplicate():
		var e = _emotes.get(key)
		if e is Dictionary and str(e.get("owner", "")) == owner:
			_clear_key_everywhere(str(key))
			_emotes.erase(key)
			_keys.erase(key)
			removed += 1
	for pid in _remote.keys().duplicate():
		var r = _remote.get(pid)
		if r is Dictionary and str(r.get("owner_mod", "")) == owner:
			_remote.erase(pid)
			var rh = Globals.get_human_by_id(int(pid)) if Globals != null else null
			if rh != null and is_instance_valid(rh):
				stop_on_human(rh)
	return removed

static func clear_all() -> void:
	for hid in _active.keys().duplicate():
		var st = _active.get(hid)
		if st is Dictionary:
			_stop_state(hid, st)
	_active.clear()
	_emotes.clear()
	_keys.clear()
	_remote.clear()
	_local_key = ""
	_local_owner = ""
	_local_hash = ""

static func get_entry(key: String) -> Dictionary:
	var e = _emotes.get(str(key))
	return e if e is Dictionary else {}

static func has_key(key: String) -> bool:
	return _emotes.has(str(key))

static func count() -> int:
	return _emotes.size()

static func get_all() -> Array:
	var out: Array = []
	for key in _keys:
		if !_emotes.has(key):
			continue
		var e: Dictionary = _emotes[key]
		out.append({
			"key": str(key),
			"owner": str(e.get("owner", "")),
			"emote_id": str(e.get("emote_id", "")),
			"name": str(e.get("name", "")),
			"description": str(e.get("description", "")),
			"hash": str(e.get("hash", "")),
			"length": float(e.get("length", 0.0)),
			"clip": str(e.get("clip", "")),
			"loop": bool(e.get("loop", true)),
			"speed": float(e.get("speed", 1.0)),
			"model": str(e.get("model", "")),
			"mapped_bones": int(e.get("mapped_bones", 0)),
		})
	return out

static func validate_key(key: String) -> Dictionary:
	var e = _emotes.get(str(key))
	if !(e is Dictionary):
		return {"ok": false, "problems": ["not registered"], "key": str(key), "hash": ""}
	var problems: Array = []
	var mp: String = str(e.get("model_path", ""))
	if mp.is_empty() or !FileAccess.file_exists(mp):
		problems.append("model file missing: %s" % str(e.get("model", "")))
	if str(e.get("hash", "")).length() != 12:
		problems.append("bad content hash")
	if int(e.get("frame_count", 0)) < 2:
		problems.append("no sampled frames")
	if float(e.get("length", 0.0)) <= 0.01:
		problems.append("bad clip length")
	if int(e.get("mapped_bones", 0)) < MIN_MAPPED_BONES:
		problems.append("too few mapped bones")
	return {"ok": problems.is_empty(), "problems": problems, "key": str(key), "hash": str(e.get("hash", ""))}


# ---------------------------------------------------------------- playback

static func _start_emote(human, key: String, is_local: bool) -> bool:
	var entry: Dictionary = get_entry(str(key))
	if entry.is_empty():
		return false
	if human == null or !is_instance_valid(human):
		return false
	stop_on_human(human)
	var parts: Dictionary = _visual_parts(human)
	if parts.is_empty():
		return false
	var re: Skeleton3D = parts.re
	var bone_indices: Array = []
	var rest_globals: Array = []
	var parents: Array = []
	var hips_idx: int = -1
	for i in BONE_ORDER.size():
		var bn: String = BONE_ORDER[i]
		var bidx: int = _find_bone(re, bn)
		bone_indices.append(bidx)
		if bidx >= 0:
			rest_globals.append(re.get_bone_global_rest(bidx).basis.orthonormalized())
			parents.append(re.get_bone_parent(bidx))
		else:
			rest_globals.append(Basis.IDENTITY)
			parents.append(-1)
		if bn == "hips":
			hips_idx = bidx
	if hips_idx < 0:
		return false
	var vanilla_hips_h: float = absf(re.get_bone_global_rest(hips_idx).origin.z)
	var emote_hips_h: float = maxf(float(entry.get("hips_height", 0.96)), 0.05)
	var pos_scale: float = clampf(vanilla_hips_h / emote_hips_h, 0.2, 5.0)
	# park the vanilla IK modifiers while the emote drives the skeleton
	var ik_saved: Array = []
	var stack: Array = [re]
	while !stack.is_empty():
		var n: Node = stack.pop_back()
		if n is SkeletonIK3D:
			var ik: SkeletonIK3D = n
			var was_running: bool = ik.is_running()
			if was_running or bool(ik.get("active")):
				ik.stop()
			ik_saved.append({"node": ik, "was": was_running})
		for c in n.get_children():
			stack.append(c)
	var state: Dictionary = {
		"human": human,
		"entry": entry,
		"re": re,
		"key": str(key),
		"time": 0.0,
		"is_local": is_local,
		"ik_saved": ik_saved,
		"bone_indices": bone_indices,
		"rest_globals": rest_globals,
		"parents": parents,
		"pos_scale": pos_scale,
		"c2l": _canon_to_local(),
		"max_h": MAX_HORIZ_OFFSET,
		"max_v": MAX_VERT_OFFSET,
	}
	var drv: EmoteDriver = EmoteDriver.new()
	drv.name = "mod_emote_driver"
	drv.state = state
	re.add_child(drv)
	state["driver"] = drv
	_active[human.get_instance_id()] = state
	return true

static func _stop_state(hid: int, st: Dictionary) -> void:
	_active.erase(hid)
	var drv = st.get("driver")
	if drv != null and is_instance_valid(drv):
		drv.state = {}
		var par: Node = drv.get_parent()
		if par != null:
			par.remove_child(drv)
		drv.queue_free()
	var re = st.get("re")
	if re != null and is_instance_valid(re):
		for bidx in st.get("bone_indices", []):
			if int(bidx) >= 0:
				(re as Skeleton3D).reset_bone_pose(int(bidx))
	var saved: Array = st.get("ik_saved", [])
	for rec in saved:
		if rec is Dictionary:
			var ik = rec.get("node")
			if ik != null and is_instance_valid(ik) and bool(rec.get("was", false)):
				ik.start()

static func stop_on_human(human) -> void:
	if human == null or !is_instance_valid(human):
		return
	var hid: int = human.get_instance_id()
	var st = _active.get(hid)
	if st is Dictionary:
		_stop_state(hid, st)

static func _clear_key_everywhere(key: String) -> void:
	for hid in _active.keys().duplicate():
		var st = _active.get(hid)
		if st is Dictionary and str(st.get("key", "")) == key:
			_stop_state(int(hid), st)
	for pid in _remote.keys().duplicate():
		var r = _remote.get(pid)
		if r is Dictionary and str(r.get("key", "")) == key:
			_remote.erase(pid)
	if _local_key == key:
		_clear_local(false)

static func _wants_cancel() -> bool:
	if Globals == null or Globals.main == null or !is_instance_valid(Globals.main) or Globals.main.world == null:
		return false
	if Globals.get_level() == null:
		return false
	for a in CANCEL_ACTIONS:
		if InputMap.has_action(a) and Input.is_action_pressed(a):
			return true
	return false

static func tick(delta: float) -> void:
	for hid in _active.keys().duplicate():
		var st = _active.get(hid)
		if !(st is Dictionary):
			_active.erase(hid)
			continue
		var human = st.get("human")
		if human == null or !is_instance_valid(human):
			_stop_state(int(hid), st)
			continue
		var is_local_emote: bool = bool(st.get("is_local", false)) and str(st.get("key", "")) == _local_key
		var parts: Dictionary = _visual_parts(human)
		if parts.is_empty() or parts.re != st.get("re"):
			_drop_remote_for_human(human)
			_stop_state(int(hid), st)
			if is_local_emote:
				_clear_local(true)
			continue
		if !bool(human.get("alive")) or bool(human.get("is_ragdoll")):
			_drop_remote_for_human(human)
			_stop_state(int(hid), st)
			if is_local_emote:
				_clear_local(true)
			continue
		if bool(st.get("is_local", false)) and _wants_cancel():
			_stop_state(int(hid), st)
			if is_local_emote:
				_clear_local(true)
			continue
		st["time"] = float(st.get("time", 0.0)) + delta
	# pending / active remote selections
	for pid in _remote.keys():
		var r = _remote.get(pid)
		if !(r is Dictionary):
			continue
		var rh = Globals.get_human_by_id(int(pid)) if Globals != null else null
		if rh != null and is_instance_valid(rh):
			var hid_r: int = rh.get_instance_id()
			var st_r = _active.get(hid_r)
			if !(st_r is Dictionary) or str(st_r.get("key", "")) != str(r.get("key", "")):
				_start_emote(rh, str(r.get("key", "")), false)

static func _drop_remote_for_human(human) -> void:
	## A remote emote that auto-stops (death, ragdoll, respawn, skeleton rebuild) must not
	## be re-applied to the peer's next human; drop the pending remote selection too.
	if human == null or !is_instance_valid(human):
		return
	var pid: int = int(human.get("id"))
	if pid > 0 and _remote.has(pid):
		_remote.erase(pid)

static func apply_to_human(human, key: String, is_local: bool = false) -> bool:
	## Starts a registered emote on any Human (used by remote sync + tests).
	return _start_emote(human, str(key), is_local)

static func play_local(key: String, sync: bool = true) -> bool:
	var entry: Dictionary = get_entry(str(key))
	if entry.is_empty():
		return false
	var lh = Globals.get_human_by_id(Network.steam_id) if Globals != null else null
	if lh == null or !is_instance_valid(lh):
		return false
	if !_start_emote(lh, str(key), true):
		return false
	_local_key = str(key)
	_local_owner = str(entry.get("owner", ""))
	_local_hash = str(entry.get("hash", ""))
	if sync:
		_send_sync({"action": "play", "key": _local_key, "hash": _local_hash}, _local_owner)
	return true

static func _clear_local(sync: bool) -> void:
	var owner_mod: String = _local_owner
	var had: bool = !_local_key.is_empty()
	_local_key = ""
	_local_owner = ""
	_local_hash = ""
	if sync and had and !owner_mod.is_empty():
		_send_sync({"action": "stop"}, owner_mod)

static func stop_local(sync: bool = true) -> void:
	var lh = Globals.get_human_by_id(Network.steam_id) if Globals != null else null
	if lh != null and is_instance_valid(lh):
		stop_on_human(lh)
	_clear_local(sync)

static func get_local_key() -> String:
	return _local_key

static func get_local_payload() -> Dictionary:
	if _local_key.is_empty():
		return {}
	return {"action": "play", "key": _local_key, "hash": _local_hash, "owner_mod": _local_owner}

static func _net_node():
	var tree = Engine.get_main_loop()
	if tree is SceneTree:
		return (tree as SceneTree).root.get_node_or_null("ModNet")
	return null

static func _send_sync(payload: Dictionary, owner_mod: String) -> void:
	var mn = _net_node()
	if mn != null and mn.has_method("send_emote"):
		mn.send_emote(payload, owner_mod)

static func handle_remote_payload(payload: Dictionary, origin: int) -> void:
	## Called by ModNet when an "emote" packet arrives from a synced peer.
	if origin <= 0:
		return
	var action: String = str(payload.get("action", ""))
	if action == "stop":
		_remote.erase(origin)
		var hc = Globals.get_human_by_id(origin) if Globals != null else null
		if hc != null and is_instance_valid(hc):
			stop_on_human(hc)
		return
	if action != "play":
		return
	var key: String = str(payload.get("key", ""))
	var hash_v: String = str(payload.get("hash", ""))
	var entry: Dictionary = get_entry(key)
	if entry.is_empty() or str(entry.get("hash", "")) != hash_v:
		return
	_remote[origin] = {"key": key, "hash": hash_v, "owner_mod": str(entry.get("owner", ""))}
	var h = Globals.get_human_by_id(origin) if Globals != null else null
	if h != null and is_instance_valid(h):
		_start_emote(h, key, false)

static func on_peer_lost(peer_id: int) -> void:
	_remote.erase(peer_id)
	var h = Globals.get_human_by_id(peer_id) if Globals != null else null
	if h != null and is_instance_valid(h):
		stop_on_human(h)

static func get_remote_keys() -> Dictionary:
	return _remote.duplicate(true)

static func get_active_count() -> int:
	return _active.size()
