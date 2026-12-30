extends Item
## ModItem base helper (core API v6) for custom item scripts.
##
## Use it from an item pack script:
##   extends "res://mods/mod_item_base.gd"
##
## It extends the vanilla Item, so every Item signal / property / RPC still works. The
## helpers cover the pieces custom scripts otherwise hand-roll:
##   mod_item_send(method, args)   synced RPC to the local node + pack peers (Network.send
##                                 on this mod-item node is routed by the Network patch)
##   mod_item_owner_human/player   the Human / Player holding this item (null when loose)
##   mod_item_is_held/authority    state shortcuts
##   mod_item_held_forward()       world-space aim direction of the holder
##   mod_item_try_cooldown(key, s) / start_cooldown / cooldown_ready
##   mod_item_throw(charge, extra) hurls the held item through the vanilla RPC_detach path
##   mod_item_local_effect(...)    local-only vanilla effect
##   mod_item_net_effect(...)      host-spawned vanilla effect, causal node = this item

var _mod_item_cooldowns: Dictionary = {}   # key -> Time.get_ticks_msec() deadline


func mod_item_is_authority() -> bool:
	return Network.is_authority(self)


func mod_item_send(method: String, args: Array = []) -> void:
	## Sends an RPC to this item on the local client + every synced peer running this pack.
	if Network.is_authority(self):
		Network.send(0, self, method, args)


func mod_item_owner_human() -> Human:
	if anchor_master is Arm and is_instance_valid(anchor_master.human):
		return anchor_master.human
	return null


func mod_item_owner_player() -> Player:
	var h: Human = mod_item_owner_human()
	if h != null and is_instance_valid(h.player):
		return h.player
	return null


func mod_item_is_held() -> bool:
	return anchor_master is Arm


func mod_item_held_forward() -> Vector3:
	## World-space forward when attached to the scene, local forward while being instantiated.
	var h: Human = mod_item_owner_human()
	var source: Node3D = h if h != null else self
	return -source.global_transform.basis.z if source.is_inside_tree() else -source.transform.basis.z


func mod_item_start_cooldown(key: String, seconds: float) -> void:
	_mod_item_cooldowns[key] = Time.get_ticks_msec() + int(maxf(seconds, 0.0) * 1000.0)


func mod_item_cooldown_ready(key: String) -> bool:
	return Time.get_ticks_msec() >= int(_mod_item_cooldowns.get(key, 0))


func mod_item_try_cooldown(key: String, seconds: float) -> bool:
	## Returns true (and starts the cooldown) when `key` is ready, false while cooling down.
	if !mod_item_cooldown_ready(key):
		return false
	mod_item_start_cooldown(key, seconds)
	return true


func mod_item_throw(charge: float = 1.0, extra_velocity: Vector3 = Vector3.ZERO) -> bool:
	## Hurls the held item forward via the vanilla RPC_detach throw path (synced to pack
	## peers + local). Returns false when the item is not held or not locally authoritative.
	if !Network.is_authority(self) or !mod_item_is_held():
		return false
	var vel: Vector3 = mod_item_held_forward() * 7.5 + Vector3.UP * 2.2 + extra_velocity
	Network.send(0, self, "RPC_detach", [maxf(charge, 0.0), vel])
	return true


func mod_item_local_effect(effect_id: String, pos: Vector3, normal: Vector3 = Vector3.FORWARD) -> void:
	if effect_id.is_empty():
		return
	if Globals.main != null and is_instance_valid(Globals.main) and Globals.main.world != null:
		Globals.spawn_local_effect(effect_id, pos, normal)


func mod_item_net_effect(effect_id: String, pos: Vector3, normal: Vector3 = Vector3.FORWARD) -> void:
	## Asks the host to spawn a vanilla effect at pos with this item as the causal node.
	if effect_id.is_empty():
		return
	Network.send(1, Globals, "RPC_request_spawn_effect", [effect_id, pos, normal, NodePath(""), self.get_path()])
