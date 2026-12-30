# Visual-only operations on models owned by the character layer.
extends RefCounted

const V3 := preload("v3.gd")
const Fit := preload("fit.gd")
const EPS := 0.00001


static func _is_ancestor(skel: Skeleton3D, ancestor: int, child: int) -> bool:
	while child >= 0:
		child = skel.get_bone_parent(child)
		if child == ancestor:
			return true
	return false


# Keep any intervening twist bones. A split rig with independent limbs cannot
# rotate its shins through the thigh, so it cannot use a two-link solve.
static func legs(skel: Skeleton3D, mapped: Dictionary) -> Array:
	var result := []
	if !is_instance_valid(skel):
		return result
	for suffix in ["_l", "_r"]:
		var chain := []
		for part in ["thigh", "shin", "foot"]:
			var key: String = part + suffix
			var idx: int = mapped.get(key, -1)
			if !mapped.has(key):
				for i in skel.get_bone_count():
					if Fit.norm(skel.get_bone_name(i)) == key:
						idx = i
						break
			if idx < 0 or idx >= skel.get_bone_count():
				return []
			chain.append(idx)
		for j in 2:
			if !_is_ancestor(skel, chain[j], chain[j+1]):
				return []
			if skel.get_bone_global_rest(chain[j]).origin.distance_to(skel.get_bone_global_rest(chain[j + 1]).origin) < EPS:
				return []
		result.append(chain)
	return result


static func prepare_ik(state: Dictionary, re: Skeleton3D) -> void:
	if !state.entry.get("foot_ik", false) or !state.has("skel"):
		return
	var chains := legs(state.skel, state.entry.bone_map)
	state.legs = []
	for i in chains.size():
		var suffix := "_l" if i == 0 else "_r"
		var key := "foot" + suffix
		var target: Node3D = state.human.get_node_or_null("bones/" + Fit.node_name(key))
		if target == null:
			continue
		var pole: Node3D = state.human.get_node_or_null("bones/" + Fit.node_name("shin" + suffix))
		var spec: Dictionary = state.entry.sockets.get(key, {})
		state.legs.append({"chain": chains[i], "target":target, "pole":pole, "offset":Fit.vec(spec.get("pos", [0,0,0]))})
	# Preserve socket rotations but let IK handle reach without stretching.
	for limb in state.get("limbs", []):
		for leg in state.legs:
			if limb.idx == leg.chain[2]:
				limb.spec = limb.spec.duplicate()
				limb.spec.stretch = false


static func _basis(skel: Skeleton3D, i: int, desired: Basis) -> void:
	var parent := skel.get_bone_parent(i)
	if parent >= 0:
		desired = skel.get_bone_global_pose(parent).basis.inverse() * desired
	skel.set_bone_pose_rotation(i, desired.orthonormalized().get_rotation_quaternion())


static func _aim(skel: Skeleton3D, i: int, end: int, point: Vector3) -> void:
	var start := skel.get_bone_global_pose(i)
	var from := skel.get_bone_global_pose(end).origin - start.origin
	var to := point - start.origin
	if from.length_squared() < EPS * EPS or to.length_squared() < EPS * EPS:
		return
	_basis(skel, i, Basis(Quaternion(from.normalized(), to.normalized())) * start.basis)


static func solve(skel: Skeleton3D, chain: Array, target: Vector3, pole: Vector3) -> bool:
	var hip := skel.get_bone_global_pose(chain[0]).origin
	var knee := skel.get_bone_global_pose(chain[1]).origin
	var ankle := skel.get_bone_global_pose(chain[2])
	var a := hip.distance_to(knee)
	var b := knee.distance_to(ankle.origin)
	var axis := target - hip
	if !target.is_finite() or !pole.is_finite() or axis.length() < EPS or minf(a, b) < EPS:
		return false
	var reach := clampf(axis.length(), absf(a-b) + EPS, a+b-EPS)
	axis = axis.normalized()
	var bend := (pole - hip).slide(axis)
	if bend.length_squared() < EPS * EPS:
		bend = (knee - hip).slide(axis)
	if bend.length_squared() < EPS * EPS:
		bend = (Vector3.BACK if absf(axis.z) < 0.9 else Vector3.RIGHT).slide(axis)
	var along := (a*a - b*b + reach*reach) / (2.0 * reach)
	var across := sqrt(maxf(0, a*a - along*along))
	_aim(skel, chain[0], chain[1], hip + axis*along + bend.normalized()*across)
	_aim(skel, chain[1], chain[2], hip + axis*reach)
	_basis(skel, chain[2], ankle.basis)
	return true


static func update_ik(state: Dictionary, skel: Skeleton3D) -> void:
	for leg in state.get("legs", []):
		if !is_instance_valid(leg.target) or !leg.target.is_inside_tree():
			continue
		var ankle := skel.get_bone_global_pose(leg.chain[2])
		var goal: Vector3 = skel.to_local(leg.target.global_position) - ankle.basis * leg.offset
		var pole := skel.get_bone_global_pose(leg.chain[1]).origin
		if is_instance_valid(leg.pole) and leg.pole.is_inside_tree():
			pole = skel.to_local(leg.pole.global_position)
		solve(skel, leg.chain, goal, pole)


# Prepare detached copies before the importer releases non-skeleton nodes.
# Reuse the imported mesh resource and material slots. Never move vanilla nodes.
static func prepare_visuals(state: Dictionary, root: Node, re: Skeleton3D) -> bool:
	var index := V3.catalogue(root)
	if !V3.validate_features(state.entry, index).is_empty():
		return false
	var attachments := []
	for spec in state.entry.accessories:
		var idx := -1
		for i in re.get_bone_count():
			if Fit.norm(re.get_bone_name(i)) == spec.bone:
				idx = i
				break
		if idx == -1:
			return false
		var target: MeshInstance3D = index.meshes[spec.mesh]
		var rest := re.get_bone_global_rest(idx)
		var frame := Transform3D(Fit.FRAME, Vector3.ZERO) * rest
		var local := frame.affine_inverse() * V3.attachment_transform(spec, frame.origin)
		attachments.append({"bone":idx, "node":target, "local":local})
	for item in attachments:
		var source := item.node as MeshInstance3D
		var copy := MeshInstance3D.new()
		copy.mesh = source.mesh
		copy.name = "Accessory_" + str(source.name)
		copy.material_override = source.material_override
		for i in source.get_surface_override_material_count():
			copy.set_surface_override_material(i, source.get_surface_override_material(i))
		copy.set_meta("mod_character_mesh", true)
		source.hide()
		item.node = copy
	state.attachments = attachments
	return true


static func attach(state: Dictionary, re: Skeleton3D) -> void:
	for item in state.attachments:
		state.custom.add_child(item.node)
	state.features = V3.catalogue(state.custom)
	for name in state.entry.expressions:
		V3.set_expression(state.features, name, state.entry.expressions[name])
	update_attachments(state, re)


static func update_attachments(state: Dictionary, re: Skeleton3D) -> void:
	var poses: Array = state.get("v_final", [])
	for item in state.get("attachments", []):
		if !is_instance_valid(item.node) or !item.node.is_inside_tree():
			continue
		var i: int = item.bone
		var xf: Transform3D = poses[i] if i < poses.size() else re.get_bone_global_pose(i)
		item.node.global_transform = re.global_transform * xf * item.local
