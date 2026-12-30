extends "res://multiplayer/level_spawner.gd"
## ModLoader runtime patch for the world's level_spawner (game source untouched).
## Globals.additional_client_permissions is set true by GamemodeFreeplay._ready and only
## reset on leave_lobby() / lobby menu. Switching from freeplay straight into another
## gamemode in the same lobby left client spawn permission on. Reset it right before the
## new level's gamemode is added; GamemodeFreeplay._ready turns it back on for freeplay.

func finish_spawn(authority_id: int, unique_id: int, data: Dictionary = {}):
	Globals.additional_client_permissions = false
	super.finish_spawn(authority_id, unique_id, data)
