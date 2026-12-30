extends "res://tools/autoload/globals.gd"
## @autoload Globals
## ModLoader runtime patch for the vanilla Globals autoload.
## The game's own source files are NOT modified: ModLoader swaps the script on the live
## /root/Globals instance at boot (see ModLoader._install_autoload_patches) and copies the
## instance's state across. Overrides below then take effect for every caller.
##
## Suspicion / auto-ban isolation:
##  - Every Globals.add_suspicion() call site in vanilla (8 in multiplayer/network.gd,
##    12 in the spawner RPC guards) funnels through the override below, so the strike
##    accounting is isolated at one chokepoint:
##      * only a sender who is still in lobby_members, verified and not kicked can earn
##        a strike (packets from someone who just left / was kicked / never passed entry
##        are already dropped in patch_network.gd; this is the second gate);
##      * strikes for anyone no longer in lobby_members are pruned, so suspicion is
##        per-session (vanilla kept suspicious_members for the whole host process);
##      * the vanilla threshold (8) and RPC_autoban broadcast are kept, so a genuine
##        cheater spamming unauthorized spawner RPCs is still auto-banned.
##  - spawn_bullet: vanilla lets a non-host caller (the stungun, owned by a client)
##    propagate RPC_spawn with the client as the sender; bullet_spawner.RPC_spawn only
##    accepts the host and counted every stungun shot as suspicion on the host. Route
##    the networked bullet through the host's RPC_request_spawn_bullet and keep a
##    local-only bullet for the caller's return value.

const MOD_SUSPICION_LIMIT: int = 8
const MOD_BULLET_SCENE: PackedScene = preload("res://objects/bullets/bullet.tscn")

func add_suspicion(remote_id: int):
	if !Network.is_host:
		return
	if remote_id == Network.steam_id:
		return
	if !Network.lobby_members.has(remote_id):
		return
	if !Network.lobby_verified_members.has(remote_id):
		return
	if Network.lobby_kicked_members.has(remote_id):
		return

	# Per-session accounting: drop stale strikes for members who are no longer here.
	for id in suspicious_members.keys():
		if !Network.lobby_members.has(id):
			suspicious_members.erase(id)

	push_warning("%s has done a suspicious action." % remote_id)

	if suspicious_members.has(remote_id):
		suspicious_members[remote_id] += 1
	else:
		suspicious_members[remote_id] = 1
	if suspicious_members[remote_id] == MOD_SUSPICION_LIMIT:
		Network.send(0, Network, "RPC_autoban", [remote_id])

func spawn_bullet(type: Bullet.TYPE, position: Vector3, velocity: Vector3, damage_multiplier: float, owner_player: Player = null, owner_item: Item = null):
	if Network.is_host or Network.is_offline_lobby:
		return super.spawn_bullet(type, position, velocity, damage_multiplier, owner_player, owner_item)
	var owner_player_path: String = owner_player.get_path() if owner_player != null else ""
	var owner_item_path: String = owner_item.get_path() if owner_item != null else ""
	# Host-authoritative bullet for the rest of the lobby.
	Network.send(1, self, "RPC_request_spawn_bullet", [position, velocity.normalized(), owner_player_path, owner_item_path, false])
	# Local-only bullet so the caller (stungun wire setup) gets a valid node back.
	var unique_id: int = randi()
	var data: Dictionary = {
		"type": type,
		"position": position,
		"velocity": velocity,
		"damage_multiplier": damage_multiplier,
		"owner_item_path": owner_item_path,
		"owner_player_path": owner_player_path,
	}
	var spawner: Node = main.world.bullet_spawner
	var bullet: Bullet = MOD_BULLET_SCENE.instantiate()
	bullet.name = "bullet_" + str(unique_id)
	if spawner.check_for_duplicate(bullet.name):
		bullet.free()
		return null
	Network.set_authority(bullet, Network.get_host_member_id())
	spawner.add_child(bullet)
	bullet.trigger(type, position, velocity, damage_multiplier, owner_player, owner_item)
	spawner.add_spawned_object(bullet, unique_id, data)
	return bullet
