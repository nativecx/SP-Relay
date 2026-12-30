extends "res://multiplayer/effect_spawner.gd"
## ModLoader runtime patch for the world's effect_spawner (game source untouched).
## Vanilla only lets the host or the local player spawn/remove effects, so a freeplay
## client using a sandbox tool (manipulator DELETE -> Globals.spawn_effect /
## Globals.remove_object) sent RPC_spawn / RPC_remove with itself as sender and the host
## counted every one as suspicion. Honor Globals.additional_client_permissions (the same
## flag object_spawner.RPC_spawn already uses for freeplay) in RPC_spawn and RPC_remove.
## Everything else in both handlers is identical to vanilla.

func RPC_spawn(remote_id: int, authority_id: int, unique_id: int, data: Dictionary = {}):
	if !Network.is_member_trusted(remote_id) and !Globals.additional_client_permissions:
		push_error("%s is trying to spawn effect %s (no permission)." % [remote_id, data.object_id])
		Globals.add_suspicion(remote_id)
		return

	if SaveSystem.settings_graphics == 2 and blacklisted_effects.has(data.effect_id):
		return

	var effect: Effect = null

	var found_saved_effect: bool = false
	var effects_indexes_to_clear = []
	for saved_effect_idx: int in saved_effects.size() - 1:
		var saved_effect: Effect = saved_effects[saved_effect_idx]
		if !is_instance_valid(saved_effect):
			effects_indexes_to_clear.append(saved_effect_idx)
		elif saved_effect.id == data.effect_id:
			effect = saved_effect
			effects_indexes_to_clear.append(saved_effect_idx)
			found_saved_effect = true
			break

	for idx in effects_indexes_to_clear:
		saved_effects.remove_at(idx)

	if !found_saved_effect:

		effect = Globals.get_effect(data.effect_id).instantiate()
	else:

		effect.process_mode = Node.PROCESS_MODE_INHERIT
		if effect.transform_projector:
			effect.transform_projector.queue_free()
		if effect is Debris:
			effect.settled = false
			effect.velocity = Vector3.ZERO

	effect.id = data.effect_id
	effect.name = "effect_" + data.effect_id + "_" + str(unique_id)
	if check_for_duplicate(effect.name): return
	Network.set_authority(effect, authority_id)

	if !found_saved_effect:
		add_child(effect)

	effect.trigger(data.position, data.normal, get_node_or_null(data.parent_path))
	effect.visible = true

	if effect is Debris:
		if debris_group_a.size() > debris_group_b.size():
			debris_group_b.append(effect)
		else:
			debris_group_a.append(effect)

	if effect.time_limit == 0.0:
		if !persistant_effects.has(data.effect_id):
			persistant_effects[data.effect_id] = []
		persistant_effects[data.effect_id].append(effect)

		if persistant_effects[data.effect_id].size() > MAX_EFFECT_COUNT_PER_TYPE:
			var object = persistant_effects[data.effect_id][0]
			if is_instance_valid(object):
				Globals.remove_effect(persistant_effects[data.effect_id][0])
			persistant_effects[data.effect_id].remove_at(0)



	add_spawned_object(effect, unique_id, data)
	effect_spawned.emit(effect)
	return effect

func RPC_remove(remote_id: int, node_path: String):
	if !Network.is_member_trusted(remote_id) and !Globals.additional_client_permissions:
		push_error("%s is trying to remove effect %s (no permission)." % [remote_id, node_path])
		Globals.add_suspicion(remote_id)
		return

	var node = get_node_or_null(node_path)

	if !node:

		return

	if node is not Effect and node is not Bullet:
		print("Removed ", node)

	if node is Debris:
		remove_debris_from_list(node)

	for spawned_object: SpawnedObject in spawned_objects:
		if spawned_object.node == node:
			spawned_objects.erase(spawned_object)
			break


	node.visible = false
	for child in Util.get_all_children(node):
		if node is AudioStreamPlayer3D:
			node.stop()
	node.process_mode = Node.PROCESS_MODE_DISABLED
	node.global_position = Vector3.ZERO
	saved_effects.append(node)
