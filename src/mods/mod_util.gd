extends RefCounted
## ModUtil — shared client-side helpers for ModLoader mods (core library, API v2).
## Not a mod: everything is static, preload it in your mod:
##     const ModUtil = preload("res://mods/mod_util.gd")
##     ModUtil.apply_outfit(layer_manager, data)
## Purely local: nothing here calls Network.send or any RPC_.

const LOOKUP_HOSTAGE: int = 0
const LOOKUP_BANDIT: int = 1
const LOOKUP_POLICE: int = 2
const SLOT_NAMES: Array[String] = ["top", "pants", "accessory"]
const PATTERN_KEYS: Array[int] = [1, 2, 3, 4]
## GamemodeManager.TEAM values: SPECTATOR 0, BANDIT 1, POLICE 2.
const TEAM_BANDIT: int = 1
const TEAM_POLICE: int = 2

const PANEL_BG: Texture2D = preload("res://assets/theme/panel_bg.png")

# ================================================================ cosmetics

static func slot_lookup(lookup_idx: int, slot: String) -> Array:
	## Lookup list for a cosmetic slot. lookup_idx: 0 hostage / 1 bandit / 2 police.
	var idx: int = clampi(lookup_idx, 0, 2)
	match slot:
		"top": return CosmeticLayerManager.top_type_lookup[idx]
		"pants": return CosmeticLayerManager.pants_type_lookup[idx]
		"accessory": return CosmeticLayerManager.accessory_type_lookup[idx]
	return []

static func lookup_size(lookup_idx: int, slot: String) -> int:
	return slot_lookup(lookup_idx, slot).size()

static func slot_texts(lookup_idx: int, slot: String) -> Array:
	## Display names for a slot's options (for add_choice / update_choice_options).
	var out: Array = []
	for ref in slot_lookup(lookup_idx, slot):
		out.append(str(ref.name) if ref != null else "?")
	return out

static func pattern_count(ref: CosmeticReference, p: int) -> int:
	if ref == null:
		return 0
	var list = ref.get("pattern_list_%d" % p)
	if list is Array:
		return list.size()
	return 0

static func pattern_texts(lookup_idx: int, slot: String, cosmetic_index: int, p: int) -> Array:
	## Option labels for a pattern slot of a chosen cosmetic. ["Default"] if none.
	var refs: Array = slot_lookup(lookup_idx, slot)
	if refs.is_empty():
		return ["Default"]
	var ref: CosmeticReference = refs[clampi(cosmetic_index, 0, refs.size() - 1)]
	var count: int = pattern_count(ref, p)
	if count <= 0:
		return ["Default"]
	var out: Array = []
	for i in count:
		out.append("Variant %d" % (i + 1))
	return out

static func human_team_slot(human) -> int:
	## Pref slot for a Human: 0 = Zelenomash, 1 = SMOG, -1 = anything else (spectator/hostage/VIP).
	if human == null or !is_instance_valid(human):
		return -1
	if human.team == TEAM_BANDIT:
		return 0
	if human.team == TEAM_POLICE:
		return 1
	return -1

static func lookup_index_for_team_slot(team_slot: int) -> int:
	## Prefs slot 0/1 → CosmeticLayerManager lookup 1/2.
	return clampi(team_slot, 0, 1) + 1

static func read_outfit_prefs(team_slot: int, all_patterns: bool = true) -> Dictionary:
	## Snapshot of the saved outfit for a team slot as an outfit data dict
	## (keys: team, skin, eye, top/pants/accessory, <slot>_p1..p4).
	var t: int = clampi(team_slot, 0, 1)
	var d: Dictionary = {}
	d["team"] = lookup_index_for_team_slot(t)
	d["skin"] = float(SaveSystem.pref_skin_tones[t])
	d["eye"] = float(SaveSystem.pref_eye_colors[t])
	var max_p: int = 4 if all_patterns else 2
	for slot: String in SLOT_NAMES:
		d[slot] = int(SaveSystem.get("pref_%s_types" % slot)[t])
		for p in range(1, max_p + 1):
			d["%s_p%d" % [slot, p]] = int(SaveSystem.get("pref_%s_pattern%d_indices" % [slot, p])[t])
	return d

static func write_outfit_to_prefs(team_slot: int, data: Dictionary) -> void:
	## Writes the keys present in data into SaveSystem.pref_* for a team slot.
	## Keys not present in data are left untouched (e.g. pattern 3/4).
	var t: int = clampi(team_slot, 0, 1)
	if data.has("skin"):
		SaveSystem.pref_skin_tones[t] = clampf(float(data["skin"]), 0.0, 1.0)
	if data.has("eye"):
		SaveSystem.pref_eye_colors[t] = clampf(float(data["eye"]), 0.0, 1.0)
	for slot: String in SLOT_NAMES:
		if data.has(slot):
			SaveSystem.get("pref_%s_types" % slot)[t] = int(data[slot])
		for p in PATTERN_KEYS:
			var key: String = "%s_p%d" % [slot, p]
			if data.has(key):
				SaveSystem.get("pref_%s_pattern%d_indices" % [slot, p])[t] = int(data[key])

static func random_outfit(lookup_idx: int, rng: RandomNumberGenerator = null) -> Dictionary:
	## Random outfit data for a lookup (patterns 1 and 2 only; 3/4 stay as-is).
	if rng == null:
		rng = RandomNumberGenerator.new()
		rng.randomize()
	var d: Dictionary = {}
	d["team"] = clampi(lookup_idx, 0, 2)
	d["skin"] = snappedf(rng.randf(), 0.01)
	d["eye"] = snappedf(rng.randf(), 0.01)
	for slot: String in SLOT_NAMES:
		var refs: Array = slot_lookup(lookup_idx, slot)
		var picked: int = rng.randi_range(0, maxi(0, refs.size() - 1))
		d[slot] = picked
		for p in [1, 2]:
			var count: int = pattern_count(refs[picked], p) if !refs.is_empty() else 0
			d["%s_p%d" % [slot, p]] = rng.randi_range(0, maxi(0, count - 1))
	return d

static func apply_outfit(manager: CosmeticLayerManager, data: Dictionary) -> bool:
	## Re-skins a live CosmeticLayerManager from outfit data (same calls the
	## Customize screen uses). Local visuals only. Returns false if not ready.
	if manager == null or !is_instance_valid(manager) or !manager.is_node_ready():
		return false
	var lookup_idx: int = clampi(int(data.get("team", manager.team)), 0, 2)
	manager.team = lookup_idx
	manager.skin_color = manager.skin_color_gradient.sample(clampf(float(data.get("skin", 0.5)), 0.0, 1.0))
	manager.eye_color = manager.eye_color_gradient.sample(clampf(float(data.get("eye", 0.5)), 0.0, 1.0))
	for slot: String in SLOT_NAMES:
		var refs: Array = slot_lookup(lookup_idx, slot)
		var type_val: int = clampi(int(data.get(slot, 0)), 0, maxi(0, refs.size() - 1))
		manager.set(slot + "_type", type_val)
		for p in PATTERN_KEYS:
			var pat_val: int = 0
			if !refs.is_empty():
				var count: int = pattern_count(refs[type_val], p)
				pat_val = clampi(int(data.get("%s_p%d" % [slot, p], 0)), 0, maxi(0, count - 1))
			manager.set("%s_pattern%d_index" % [slot, p], pat_val)
	var top_layer: CosmeticLayer = manager.spawn_top_layer()
	if !manager.pants_locked:
		manager.spawn_pants_layer(top_layer.hide_buckle)
	manager.spawn_accessory_layer()
	refresh_head_layers(manager)
	return true

static func refresh_head_layers(manager: CosmeticLayerManager) -> void:
	if manager == null or !is_instance_valid(manager):
		return
	for layer in manager.get_layers_of_type(CosmeticReference.TYPES.HEAD):
		layer.skin_color = manager.skin_color
		layer.eye_color = manager.eye_color
		layer.update_materials()

static func restore_saved_outfit(human, team_slot: int = -1) -> bool:
	## Restores the local Human's visuals from SaveSystem.pref_* (undoes local re-skins).
	if human == null or !is_instance_valid(human):
		return false
	var manager: CosmeticLayerManager = human.visual_layer_manager
	if manager == null or !is_instance_valid(manager) or !manager.is_node_ready():
		return false
	if team_slot < 0:
		team_slot = human_team_slot(human)
	if team_slot < 0:
		manager.team = human.team
		return false
	return apply_outfit(manager, read_outfit_prefs(team_slot, true))

# ================================================================ meshes / materials

static func find_meshes(root: Node) -> Array:
	## All MeshInstance3D nodes under root that have a mesh.
	var result: Array = []
	if root == null or !is_instance_valid(root):
		return result
	var stack: Array = [root]
	while !stack.is_empty():
		var node = stack.pop_back()
		for child in node.get_children():
			stack.append(child)
		if node is MeshInstance3D and node.mesh != null:
			result.append(node)
	return result

static func override_materials(meshes: Array, style: Dictionary) -> Array:
	## Applies a solid finish (color, metallic, roughness) to every surface of
	## the given MeshInstance3D list. Returns records for restore_materials().
	var applied: Array = []
	var color: Color = style.get("color", Color.WHITE)
	var metallic: float = float(style.get("metallic", 0.5))
	var roughness: float = float(style.get("roughness", 0.5))
	for node in meshes:
		if node == null or !is_instance_valid(node) or !(node is MeshInstance3D) or node.mesh == null:
			continue
		for surface in node.mesh.get_surface_count():
			var base: Material = node.get_active_material(surface)
			var mat: StandardMaterial3D = null
			if base is StandardMaterial3D:
				mat = base.duplicate() as StandardMaterial3D
			else:
				mat = StandardMaterial3D.new()
			mat.albedo_color = color
			mat.albedo_texture = null
			mat.metallic = metallic
			mat.roughness = roughness
			mat.vertex_color_use_as_albedo = false
			mat.resource_local_to_scene = true
			node.set_surface_override_material(surface, mat)
			applied.append({"node": node, "surface": surface})
	return applied

static func restore_materials(records: Array) -> void:
	## Clears the surface overrides created by override_materials().
	for rec in records:
		if rec is Dictionary:
			var node = rec.get("node")
			if node != null and is_instance_valid(node) and node is MeshInstance3D and node.mesh != null:
				node.set_surface_override_material(int(rec.get("surface", 0)), null)

static func skin_node(root: Node, style: Dictionary) -> Array:
	## find_meshes + override_materials in one call.
	return override_materials(find_meshes(root), style)

# ================================================================ camera

static func bone_rids(human) -> Array[RID]:
	## Physics RIDs of a Human's bones (for exclusion lists).
	var rids: Array[RID] = []
	if human == null or !is_instance_valid(human):
		return rids
	for bone in human.bones.get_children():
		if bone is CollisionObject3D:
			rids.append(bone.get_rid())
	return rids

static func boom_raycast(space_state: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3, human, collision_mask: int = 0xFFFFF) -> Vector3:
	## Third-person style boom collision: casts from → to, ignores the human's
	## own bones and areas, returns the shortened end position (or `to`).
	if space_state == null:
		return to
	var query: PhysicsRayQueryParameters3D = PhysicsRayQueryParameters3D.create(from, to, collision_mask, bone_rids(human))
	query.collide_with_areas = false
	var hit: Dictionary = space_state.intersect_ray(query)
	if hit.is_empty():
		return to
	var hit_pos: Vector3 = hit.position
	var full: float = maxf(from.distance_to(to), 0.001)
	var frac: float = clampf(from.distance_to(hit_pos) / full, 0.15, 1.0)
	return from.lerp(to, frac)

# ================================================================ UI helpers

static func make_panel_style() -> StyleBoxTexture:
	## The game's full-page panel background as a StyleBoxTexture (panel_bg.png).
	var style: StyleBoxTexture = StyleBoxTexture.new()
	style.texture = PANEL_BG
	style.texture_margin_left = 6.0
	style.texture_margin_top = 6.0
	style.texture_margin_right = 6.0
	style.texture_margin_bottom = 6.0
	style.expand_margin_left = 2.0
	style.expand_margin_top = 2.0
	style.expand_margin_right = 2.0
	style.expand_margin_bottom = 2.0
	style.axis_stretch_horizontal = 1
	style.axis_stretch_vertical = 1
	style.region_rect = Rect2(0, 0, 32, 32)
	return style

static func make_title_settings() -> LabelSettings:
	## LabelSettings matching the game's page titles (24 px, 8 px black outline).
	var settings: LabelSettings = LabelSettings.new()
	settings.font_size = 24
	settings.outline_size = 8
	settings.outline_color = Color(0, 0, 0, 1)
	return settings

static func make_fullscreen_overlay(control: Control, layer: int = 121, parent: Node = null) -> CanvasLayer:
	## Wraps a Control (e.g. a custom _draw() overlay) in a click-through
	## CanvasLayer that fills the screen. Adds it to parent if given.
	if control != null and is_instance_valid(control):
		control.mouse_filter = Control.MOUSE_FILTER_IGNORE
		control.set_anchors_preset(Control.PRESET_FULL_RECT)
	var canvas: CanvasLayer = CanvasLayer.new()
	canvas.layer = layer
	if control != null and is_instance_valid(control):
		canvas.add_child(control)
	if parent != null:
		parent.add_child(canvas)
	return canvas
