# GDScript 4.8, character/fit.gd - Character Core v2, Standard Procedures.
extends RefCounted

# Metres in the standing frame: X left, Y up, Z forward. No spawn-pose sampling.
const FRAME = Basis(Vector3.LEFT, Vector3.BACK, Vector3.UP)
const BONES = ["hips", "tummy", "midsection", "shoulders", "head", "upper_arm_l", "forearm_l", "hand_l", "upper_arm_r", "forearm_r", "hand_r", "thigh_l", "shin_l", "foot_l", "thigh_r", "shin_r", "foot_r"]
const SOCKETS = ["hand_l", "hand_r", "foot_l", "foot_r", "stow_l", "stow_r", "back", "eyes"]

static func vec(a) -> Vector3:
	return Vector3(a[0], a[1], a[2])

static func number(x, lo: float, hi: float) -> bool:
	return (x is float or x is int) and is_finite(x) and x >= lo and x <= hi

static func triple(v, lo: float, hi: float) -> bool:
	return v is Array and v.size() == 3 and number(v[0],lo,hi) and number(v[1],lo,hi) and number(v[2],lo,hi)

static func norm(s) -> String:
	return str(s).strip_edges().to_lower().replace(".","_").replace("-","_").replace(" ","_")

static func node_name(n: String) -> String:
	if n.ends_with("_l") or n.ends_with("_r"):
		return n.left(-1) + n.right(1).to_upper()
	return n

static func parse(opts: Dictionary, cfg: Dictionary) -> String:
	var version = opts.get("version", 2 if opts.has("sockets") or opts.has("collision") else 1)
	if version == 1 and !opts.has("sockets") and !opts.has("collision"):
		return ""
	if version != 2:
		return "Character sockets and collision require version 2"
	var sockets = opts.get("sockets", {})
	var collision = opts.get("collision", {})
	if !(sockets is Dictionary and collision is Dictionary):
		return "Expected sockets and collision dictionaries"
	cfg.version = 2
	cfg.sockets = {}
	for raw in sockets:
		var name = norm(raw)
		var s = sockets[raw]
		if !SOCKETS.has(name) or cfg.sockets.has(name) or !(s is Dictionary):
			return "Invalid or duplicate socket: " + name
		var limb = name.begins_with("hand_") or name.begins_with("foot_")
		var pos = s.get("pos", [0,0,0] if limb else null)
		if !triple(pos,-3,3) or !triple(s.get("rot",[0,0,0]),-360,360):
			return "Invalid socket transform: " + name
		var spec = {"pos":pos}
		if s.has("rot"):
			spec.rot = s.rot
		if limb:
			var ref = s.get("bone", cfg.bone_map.get(name, name))
			if ref is String and ref.begins_with("#") and ref.substr(1).is_valid_int():
				ref = ref.substr(1).to_int()
			if ref is float and number(ref,0,65535) and ref == floor(ref):
				ref = int(ref)
			if !(ref is String or ref is int) or !(s.get("stretch",true) is bool):
				return "Invalid limb binding: " + name
			cfg.bone_map[name] = ref
			spec.stretch = s.get("stretch",true)
		cfg.sockets[name] = spec
	var shapes = collision.get("shapes", [])
	var mode = collision.get("mode", "vanilla")
	if !["vanilla","proxy"].has(mode) or !(shapes is Array) or shapes.size() > 32 or (mode == "proxy" and shapes.is_empty()):
		return "Expected vanilla or proxy collision with up to 32 shapes"
	cfg.collision = {"mode":mode,"shapes":[]}
	for a in shapes:
		if !(a is Dictionary):
			return "Invalid collision bone or transform"
		var bone_n = norm(a.get("bone",""))
		if !BONES.has(bone_n) or !triple(a.get("pos"),-3,3) or !triple(a.get("rot",[0,0,0]),-360,360):
			return "Invalid collision bone or transform"
		var shape = {"type":a.get("type"),"pos":a.pos,"rot":a.get("rot",[0,0,0]),"bone":bone_n}
		match shape.type:
			"box":
				if !triple(a.get("size"),0.01,3): return "Invalid box size"
				shape.size = a.size
			"capsule", "sphere":
				if !number(a.get("radius"),0.01,1.5): return "Invalid radius"
				shape.radius = a.radius
				if shape.type == "capsule":
					if !number(a.get("height"),2*a.radius,3): return "Invalid capsule height"
					shape.height = a.height
			_: return "Unknown collision shape"
		cfg.collision.shapes.append(shape)
	return ""

static func rotation(spec: Dictionary) -> Basis:
	return Basis.from_euler(vec(spec.get("rot", [0,0,0])) * (PI/180.0))

static func rest(re: Skeleton3D, name: String) -> Transform3D:
	return Transform3D(FRAME,Vector3.ZERO) * re.get_bone_global_rest(re.find_bone(name))

static func prepare(st: Dictionary, re: Skeleton3D) -> void:
	st.markers = {}
	st.proxies = []
	st.limbs = []
	var sockets: Dictionary = st.entry.sockets
	for pair in st.get("map",[]):
		var key = norm(re.get_bone_name(pair[1]))
		if !sockets.has(key) or !sockets[key].has("stretch"): continue
		var index: int = pair[0]
		var sk: Skeleton3D = st.skel
		var parent = sk.get_bone_parent(index)
		if parent < 0: continue
		var node = st.human.get_node_or_null("bones/" + node_name(key))
		if node == null: continue
		var point = node.get_node_or_null("hold_point") if key.begins_with("hand") else node
		if point == null: continue
		st.limbs.append({"idx":index,"parent":parent,"point":point,"spec":sockets[key],"rest":sk.get_bone_rest(parent).origin})
	if st.is_local and sockets.has("eyes"):
		var eye = EyeView.new()
		eye.human = st.human
		eye.process_physics_priority = 1000
		eye.offset = rest(re,"head").affine_inverse() * vec(sockets.eyes.pos) - Vector3(0,0.07,0.067)
		st.human.add_child(eye)
		st.eye = eye

# Adjust only the view target after vanilla updates it. Preserve aim and sight zoom.
class EyeView extends Node:
	var human
	var offset: Vector3
	func _physics_process(_delta: float) -> void:
		if !human.authority or !human.alive or human.input_movement_state == 2: return
		human.camera_target.global_position = human.eyespoint.global_position + human.screen_shake_offset + human.head.global_basis * offset

static func pose(st: Dictionary, sk: Skeleton3D) -> void:
	for limb in st.limbs:
		if !is_instance_valid(limb.point): continue
		var i: int = limb.idx
		var p: int = limb.parent
		var spec: Dictionary = limb.spec
		if spec.has("rot"):
			sk.set_bone_pose_rotation(i,sk.get_bone_pose_rotation(i)*rotation(spec).get_rotation_quaternion())
		if !spec.stretch: continue
		# Use the physical grip in world space, even while the visual IK is interpolating.
		# Distribute the reach difference over both segments without accumulating drift.
		var wrist: Transform3D = sk.global_transform * sk.get_bone_global_pose(i)
		var target: Vector3 = sk.to_local(limb.point.global_position - wrist.basis * vec(spec.pos))
		if !target.is_finite(): continue
		var gp = sk.get_bone_parent(p)
		if gp >= 0:
			var basis = sk.get_bone_global_pose(gp).basis
			var baseline: Vector3 = sk.get_bone_global_pose(gp) * limb.rest + sk.get_bone_global_pose(p).basis * sk.get_bone_rest(i).origin
			sk.set_bone_pose_position(p,limb.rest + basis.inverse() * ((target-baseline)*0.5))
		sk.set_bone_pose_position(i,sk.get_bone_global_pose(p).affine_inverse()*target)

static func marker(st: Dictionary, node: Node3D, spec: Dictionary, frame: Transform3D) -> void:
	if !is_instance_valid(node) or !node.is_inside_tree(): return
	if !st.markers.has(node.get_instance_id()):
		st.markers[node.get_instance_id()] = [node,node.transform]
	node.global_position = frame * vec(spec.pos)
	if spec.has("rot"): node.global_basis = frame.basis * rotation(spec)

static func _build_proxies(st: Dictionary, re: Skeleton3D) -> void:
	var h = st.human
	if !st.has("swapped"):
		st["swapped"] = {}
	var swapped: Dictionary = st.swapped
	for spec in st.entry.collision.shapes:
		var bone = h.get_node_or_null("bones/" + node_name(spec.bone))
		if !is_instance_valid(bone) or re.find_bone(bone.bone_name) < 0:
			continue
		var bid: int = bone.get_instance_id()
		if !swapped.has(bid):
			# Replace the bone's vanilla collision: remember and disable direct shapes.
			var recs: Array = []
			for c in bone.get_children():
				if c is CollisionShape3D and !c.has_meta("mod_character_proxy"):
					recs.append([c, (c as CollisionShape3D).disabled])
					(c as CollisionShape3D).disabled = true
			swapped[bid] = recs
		var node = CollisionShape3D.new()
		node.set_meta("mod_character_proxy", true)
		match spec.type:
			"box":
				var box = BoxShape3D.new()
				box.size = vec(spec.size)
				node.shape = box
			"capsule":
				var cap = CapsuleShape3D.new()
				cap.radius = spec.radius
				cap.height = spec.height
				node.shape = cap
			"sphere":
				var ball = SphereShape3D.new()
				ball.radius = spec.radius
				node.shape = ball
		node.transform = rest(re,bone.bone_name).affine_inverse() * Transform3D(rotation(spec),vec(spec.pos))
		bone.add_child(node)
		st.proxies.append(node)

static func update(st: Dictionary, re: Skeleton3D, allow: bool) -> void:
	var h = st.human
	var sockets: Dictionary = st.entry.sockets
	var frame = h.hips.global_transform * rest(re,"hips").affine_inverse()
	if sockets.has("stow_l"): marker(st,h.stow_point_L,sockets.stow_l,frame)
	if sockets.has("stow_r"): marker(st,h.stow_point_R,sockets.stow_r,frame)
	if sockets.has("back"):
		for id in ["primary_weapon","rpg","shield"]:
			marker(st,h.visual_layer_manager.find_holster_point(id),sockets.back,frame)
	if !allow or st.entry.collision.mode != "proxy":
		remove_shapes(st)
	elif st.proxies.is_empty():
		_build_proxies(st,re)
	elif !is_instance_valid(st.proxies[0]):
		remove_shapes(st)
		_build_proxies(st,re)

static func remove_shapes(st: Dictionary) -> void:
	var swapped: Dictionary = st.get("swapped", {})
	var proxies: Array = st.get("proxies", [])
	if proxies.is_empty() and swapped.is_empty():
		return
	for node in proxies:
		if is_instance_valid(node):
			node.disabled = true
			node.queue_free()
	st["proxies"] = []
	for bid in swapped.keys():
		for rec in swapped[bid]:
			if is_instance_valid(rec[0]):
				(rec[0] as CollisionShape3D).disabled = bool(rec[1])
	swapped.clear()

static func restore(st: Dictionary) -> void:
	remove_shapes(st)
	if is_instance_valid(st.get("eye")):
		st.eye.set_physics_process(false)
		st.eye.queue_free()
	for record in st.markers.values():
		if is_instance_valid(record[0]): record[0].transform = record[1]
