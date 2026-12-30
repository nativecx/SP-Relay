extends Weapon
## Mod item weapon template (core API v6).
##
## Mounted by mod_items.gd on the vanilla weapon scene (res://objects/items/weapons/
## weapon.tscn) for "behavior": "weapon". Keeps vanilla Weapon firing (bullet spawn via
## RPC_request_spawn_bullet, muzzle flash, casing, spread, recoil, bullets_per_shot),
## but replaces the slide AnimationTree choreography with a simple tween timer so a
## custom GLB works without an authored slide animation. The magazine is built into the
## item (`max_bullets` = behavior_opts.magazine_size): LMB fires, RMB reloads.
##
## RPCs on this node are routed by the Network patch to the local client + synced peers
## that run the same item pack; vanilla clients never receive them.
## Action RPCs mirror the 1.0.8 vanilla weapon guard and only accept the item's
## authority (Network.get_authority(self)), so a synced peer cannot fire/reload another
## client's weapon.

@export var automatic: bool = true
@export var reload_time: float = 1.6

var is_reloading: bool = false


func _enter_tree() -> void:
	do_primary_action.connect(_on_do_primary_action)
	hold_primary_action.connect(_on_hold_primary_action)
	do_secondary_action.connect(_on_do_secondary_action)


func chamber_round(magazine: Item, speed: float = chambering_speed) -> void:
	## Delays re-arming by `speed` (firing_speed / chambering_speed), then cycles a round.
	var tween: Tween = create_tween()
	tween.tween_interval(maxf(speed, 0.01))
	tween.tween_callback(cycle_round.bind(magazine))


func _on_do_primary_action(main_arm: Arm, _off_arm: Arm) -> void:
	if is_reloading or main_arm.human.input_holding_secondary_item_action:
		return
	if bullets_left == 0 or !can_chamber_round:
		Network.send(0, self, "RPC_primary_action_sequence", [false, true])
		return
	if !automatic:
		Network.send(0, self, "RPC_primary_action_sequence", [bullets_left == max_bullets, false])


func _on_hold_primary_action(main_arm: Arm, _off_arm: Arm) -> void:
	if is_reloading or main_arm.human.input_holding_secondary_item_action:
		return
	if bullets_left == 0 or !can_chamber_round:
		return
	if automatic:
		Network.send(0, self, "RPC_primary_action_sequence", [bullets_left == max_bullets, false])


func RPC_primary_action_sequence(remote_id: int, spawn_casing: bool, is_empty: bool) -> void:
	if Network.get_authority(self) != remote_id:
		return
	if is_empty:
		weapon_empty.play_dynamic()
		return
	if spawn_casing:
		var debris_effect: String = Globals.get_bullet_casing(bullet_type)
		if !bullet_casing_effect_override.is_empty():
			debris_effect = bullet_casing_effect_override
		if !debris_effect.is_empty():
			Globals.spawn_local_effect(debris_effect, ejection_point.global_position, ejection_point.global_transform.basis.z)
	shoot_round()
	can_chamber_round = false
	var magazine: Item = find_attachment("magazine")
	chamber_round(magazine, firing_speed)


func _on_do_secondary_action(_main_arm: Arm, _off_arm: Arm) -> void:
	if is_reloading or !can_chamber_round or bullets_left >= max_bullets:
		return
	Network.send(0, self, "RPC_reload_sequence", [])


func RPC_reload_sequence(remote_id: int) -> void:
	if Network.get_authority(self) != remote_id:
		return
	if is_reloading or bullets_left >= max_bullets:
		return
	is_reloading = true
	can_chamber_round = false
	weapon_mag_out.play_dynamic()
	var tween: Tween = create_tween()
	tween.tween_interval(maxf(reload_time * 0.45, 0.05))
	tween.tween_callback(weapon_mag_in.play_dynamic)
	tween.tween_interval(maxf(reload_time * 0.55, 0.05))
	tween.tween_callback(_finish_reload)


func _finish_reload() -> void:
	bullets_left = max_bullets
	is_reloading = false
	can_chamber_round = true
