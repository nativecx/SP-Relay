# Character Core v3 pack rules. Kept dependency-free for the Studio importer.
extends RefCounted

const MAX_EXPRESSIONS := 64
const MAX_ACCESSORIES := 8
const TRUNK := {
	"hips": ["hips", "pelvis"], "tummy": ["spine", "spine01"],
	"midsection": ["chest", "spine1", "spine02"],
	"shoulders": ["upperchest", "spine2", "spine03"], "head": ["head"], "jaw": ["jaw"]
}
const SIDES := {
	"upper_arm": ["upperarm", "arm"], "forearm": ["forearm", "lowerarm"],
	"hand": ["hand", "wrist"], "thigh": ["thigh", "upleg", "upperleg"],
	"shin": ["shin", "leg", "lowerleg", "calf"], "foot": ["foot", "ankle"], "eye": ["eye"]
}


static func _number(v, lo: float, hi: float) -> bool:
	return (v is int or v is float) and is_finite(v) and v >= lo and v <= hi


static func _vector(v, limit: float) -> bool:
	return v is Array and v.size() == 3 and _number(v[0], -limit, limit) and _number(v[1], -limit, limit) and _number(v[2], -limit, limit)


static func _norm(v: String) -> String:
	return v.strip_edges().to_lower().replace(".", "_").replace(" ", "_").replace("-", "_")


static func parse(opts: Dictionary, cfg: Dictionary, vanilla: Array) -> String:
	var faces = opts.get("expressions", {})
	var attachments = opts.get("accessories", [])
	if !(opts.get("foot_ik", false) is bool):
		return "foot_ik must be true or false"
	if !(faces is Dictionary) or faces.size() > MAX_EXPRESSIONS:
		return "Expected up to 64 expression weights"
	if !(attachments is Array) or attachments.size() > MAX_ACCESSORIES:
		return "Expected up to eight accessories"
	cfg.foot_ik = opts.get("foot_ik", false)
	cfg.expressions = {}
	cfg.accessories = []
	for key in faces:
		if !(key is String) or key.strip_edges().is_empty() or key.length() > 128 or !_number(faces[key], 0, 1):
			return "Invalid blend shape name or weight (0 to 1)"
		cfg.expressions[key] = float(faces[key])
	var used := {}
	for spec in attachments:
		if !(spec is Dictionary) or !(spec.get("mesh") is String) or !(spec.get("bone") is String):
			return "Each accessory needs a mesh node name and reference bone"
		var bone := _norm(spec.bone)
		var mesh: String = spec.mesh
		if !vanilla.has(bone) or mesh.strip_edges().is_empty() or mesh.length() > 128 or used.has(mesh):
			return "Invalid accessory bone or duplicate mesh name: " + mesh
		var pos = spec.get("pos", [0,0,0])
		var rot = spec.get("rot", [0,0,0])
		var scale = spec.get("scale", 1.0)
		if !_vector(pos, 3.0) or !_vector(rot, 360.0) or !_number(scale, 0.01, 100.0):
			return "Invalid accessory transform: " + mesh
		used[mesh] = true
		cfg.accessories.append({"mesh":mesh, "bone":bone, "scale":float(scale), "pos":[float(pos[0]), float(pos[1]), float(pos[2])], "rot":[float(rot[0]), float(rot[1]), float(rot[2])]})
	return ""


static func _compact(raw: String) -> String:
	var key := _norm(raw.get_slice(":", raw.count(":"))).replace("_", "")
	for prefix in ["mixamorig", "jbip", "bip001", "bip01", "def"]:
		if key.begins_with(prefix):
			return key.trim_prefix(prefix)
	return key


# Keep exact bindings first. Skip an alias if it could refer to multiple joints.
static func map_bones(raw: Dictionary, bones: Array) -> Dictionary:
	var out := raw.duplicate()
	var slots := {}
	var used := {}
	for i in bones.size():
		var key := _compact(str(bones[i]))
		slots[key] = -1 if slots.has(key) else i
	for key in raw:
		var v = raw[key]
		var idx := bones.find(_norm(v)) if v is String else int(v)
		if idx < 0 and v == key:
			# Limb sockets without an explicit binding inherit their reference name.
			continue
		used[idx] = true
	var aliases := TRUNK.duplicate()
	for side in ["left", "right"]:
		var letter: String = side.left(1)
		for limb in SIDES:
			var names := []
			for part in SIDES[limb]:
				names.append_array([side + part, part + side, letter + part, part + letter])
			aliases[limb + "_" + letter] = names
	for name in aliases:
		if bones.has(name) or (raw.has(name) and raw[name] != name):
			continue
		for alias in aliases[name]:
			var idx: int = slots.get(alias, -1)
			if idx >= 0 and !used.has(idx):
				out[name] = idx
				used[idx] = true
				break
	return out


static func catalogue(root: Node, skel: Skeleton3D = null) -> Dictionary:
	var out := {"expressions": {}, "meshes": {}}
	var stack := []
	if is_instance_valid(root):
		stack.append(root)
	if is_instance_valid(skel) and (!is_instance_valid(root) or (root != skel and !root.is_ancestor_of(skel))):
		stack.append(skel)
	var names := {}
	while !stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		if !(node is MeshInstance3D) or !is_instance_valid(node.mesh):
			continue
		var mi := node as MeshInstance3D
		var mesh_name := str(mi.name)
		var skinned := false
		for i in mi.mesh.get_surface_count():
			if mi.mesh is ArrayMesh and mi.mesh.surface_get_format(i) & Mesh.ARRAY_FORMAT_BONES:
				skinned = true
				break
		if names.has(mesh_name):
			out.meshes.erase(mesh_name)
		elif !skinned:
			out.meshes[mesh_name] = mi
		names[mesh_name] = true
		for i in mi.get_blend_shape_count():
			var name := str(mi.mesh.get_blend_shape_name(i))
			if !out.expressions.has(name):
				out.expressions[name] = []
			out.expressions[name].append([mi, i])
	return out


static func validate_features(cfg: Dictionary, index: Dictionary) -> String:
	for name in cfg.get("expressions", {}):
		if !index.expressions.has(name):
			return "No matching blend shape: " + str(name)
	for item in cfg.get("accessories", []):
		if !index.meshes.has(item.mesh):
			return "Accessory must name a unique unskinned mesh: " + item.mesh
	return ""


static func set_expression(index: Dictionary, name: String, weight: float) -> bool:
	if !_number(weight, 0.0, 1.0):
		return false
	var changed := false
	for pair in index.get("expressions", {}).get(name, []):
		if is_instance_valid(pair[0]) and pair[1] < pair[0].get_blend_shape_count():
			pair[0].set_blend_shape_value(pair[1], weight)
			changed = true
	return changed


static func attachment_transform(spec: Dictionary, bone_position: Vector3) -> Transform3D:
	var p: Array = spec.get("pos", [0, 0, 0])
	var r: Array = spec.get("rot", [0, 0, 0])
	var basis := Basis.from_euler(Vector3(r[0], r[1], r[2]) * (PI / 180.0))
	return Transform3D(basis.scaled(Vector3.ONE * float(spec.get("scale", 1.0))), bone_position + Vector3(p[0], p[1], p[2]))
