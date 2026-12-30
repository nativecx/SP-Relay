extends GPUParticles3D
## Built-in item effect preset driver (core API v6).
##
## Attached by mod_items.gd to the GPUParticles3D nodes it generates for the `effects`
## option. The preset stays idle until the parent item is actually in use:
##   swing_trail  - melee item is held/swung (held_direction / is_active) or flying fast
##   heal_puff    - medicine item is being held to heal (trying_to_heal)
##   idle_glow    - always emitting (soft ambient motes around the item)
##   muzzle_flash - weapon muzzle_light is visible (i.e. the weapon just fired)
##   throw_trail  - free-flying item moving faster than 2 m/s (not held by an arm)
## Custom particle scenes ("particle_scene": "fx.tscn") are mounted untouched and keep
## whatever emission setup they were authored with.

@export var mode: String = ""


func _ready() -> void:
	emitting = false


func _physics_process(_delta: float) -> void:
	var item: Node = get_parent()
	if item == null or !is_instance_valid(item):
		return
	var on: bool = false
	if mode == "swing_trail":
		var hd = item.get("held_direction")
		if hd is Vector2 and hd.length() > 0.05:
			on = true
		elif bool(item.get("is_active")):
			on = true
		elif item is RigidBody3D and (item as RigidBody3D).linear_velocity.length() > 3.5:
			on = true
	elif mode == "heal_puff":
		var th = item.get("trying_to_heal")
		if th is bool and th:
			on = true
	elif mode == "idle_glow":
		on = true
	elif mode == "muzzle_flash":
		var ml: Node = item.get_node_or_null("muzzle_point/muzzle_light")
		if ml is Node3D and (ml as Node3D).visible:
			on = true
	elif mode == "throw_trail":
		if item is RigidBody3D:
			var am = item.get("anchor_master")
			var held: bool = am is Arm
			if !held and (item as RigidBody3D).linear_velocity.length() > 2.0:
				on = true
	emitting = on
