extends "res://multiplayer/object_spawner.gd"
## ModLoader runtime patch for the world's object_spawner (game source untouched).
## RPC_spawn already honors Globals.additional_client_permissions (freeplay sandbox lets
## clients spawn objects), but RPC_remove did not: a freeplay client deleting an object
## (manipulator DELETE tool -> Globals.remove_object) was flagged as suspicious by the
## host. Mirror the same permission rule so the vanilla sandbox path stops tripping the
## host's suspicion counter; non-freeplay clients still get flagged.

func RPC_remove(remote_id: int, node_path: String):
	if !Network.is_member_trusted(remote_id) and !Globals.additional_client_permissions:
		push_error("%s is trying to remove object %s (no permission)." % [remote_id, node_path])
		Globals.add_suspicion(remote_id)
		return

	var node = get_node_or_null(node_path)

	if !node:
		push_error("Trying to remove non-existant node at: ", node_path)
		return

	if node is not Effect and node is not Bullet:
		print("Removed ", node)

	for spawned_object: SpawnedObject in spawned_objects:
		if spawned_object.node == node:
			spawned_objects.erase(spawned_object)
			break
	node.queue_free()
