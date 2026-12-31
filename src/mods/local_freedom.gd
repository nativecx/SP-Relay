extends "res://mods/mod_base.gd"
## Local Freedom — client-side camera, overlay and offline quality-of-life toggles.
## Everything here is local to this process and never touches the network.
## Time scale changes your own simulation speed: keep it at 1.0 in online lobbies.

const ModUtil: GDScript = preload("res://mods/mod_util.gd")

class CrosshairOverlay extends Control:
	var gap: float = 4.0
	var length: float = 9.0

	func _draw() -> void:
		var center: Vector2 = size * 0.5
		var outline: Color = Color(0, 0, 0, 0.8)
		var white: Color = Color(1, 1, 1, 0.95)
		for dir in [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]:
			draw_line(center + dir * gap, center + dir * (gap + length), outline, 4.0)
		draw_circle(center, 2.4, outline)
		for dir in [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]:
			draw_line(center + dir * gap, center + dir * (gap + length), white, 1.6)
		draw_circle(center, 1.1, white)

class DamageMarker extends Control:
	var flash: float = 0.0

	func _process(delta: float) -> void:
		if flash > 0.0:
			flash = maxf(0.0, flash - delta * 3.5)
			queue_redraw()

	func _draw() -> void:
		if flash <= 0.0:
			return
		var center: Vector2 = size * 0.5
		var inner: float = 22.0
		var length: float = 14.0
		var c: Color = Color(1.0, 0.28, 0.22, flash)
		for dir in [Vector2(1, 1), Vector2(-1, 1), Vector2(1, -1), Vector2(-1, -1)]:
			var d: Vector2 = dir.normalized()
			draw_line(center + d * inner, center + d * (inner + length), c, 3.0)

var tp_distance: float = 3.2
var tp_height: float = 0.25
var tp_shoulder: float = 0.0
var tp_smooth: bool = true
var tp_keycode: int = KEY_F10
var _current_boom: float = 3.2
var _tp_active: bool = false
var face_cam: bool = false
var _face_cam: Camera3D = null
var _face_boom: float = 3.2
var _demo_body_hidden: bool = false
var _demo_body_human_id: int = 0

var _fov_override: bool = false
var _fov_value: float = 85.0
var _time_scale_value: float = 1.0

var _fps_layer: CanvasLayer = null
var _fps_label: Label = null
var _displayed_fps: int = -1

var _crosshair_layer: CanvasLayer = null
var _crosshair: CrosshairOverlay = null
var _crosshair_on: bool = false

var _marker_layer: CanvasLayer = null
var _marker: DamageMarker = null
var _marker_on: bool = false
var _marker_human: Human = null
var _last_recent_hits: int = 0


func _init() -> void:
	mod_name = "Local Freedom"
	mod_author = "VANTA"
	mod_version = "1.3.0"
	mod_description = "Third-person camera (F10 by default) with distance, height, shoulder offset, smooth boom, front 'face cam' view to see your character's face, and FOV override; client-side crosshair and damage marker; local time scale for offline/Freeplay only (forced 1.0 in online lobbies); hide HUD; FPS readout. Client-side only."
	default_enabled = true
	# camera override must win the frame regardless of node order
	late_process = true


func _on_enable() -> void:
	add_slider("Time scale (OFFLINE ONLY — forced 1.0 online)", 0.1, 2.0, 0.05, 1.0, _on_time_scale, "time_scale")
	add_toggle("Hide HUD", false, _on_hide_hud, "hide_hud")
	add_toggle("FPS readout", false, _on_fps_readout, "fps_readout")
	add_slider("Third-person distance", 1.5, 6.0, 0.1, 3.2, _on_tp_distance, "tp_distance")
	add_slider("Third-person height", -0.5, 1.0, 0.05, 0.25, _on_tp_height, "tp_height")
	add_slider("Third-person shoulder", -1.0, 1.0, 0.05, 0.0, _on_tp_shoulder, "tp_shoulder")
	add_toggle("Smooth third-person boom", true, _on_tp_smooth, "tp_smooth")
	add_toggle("Third person", false, _on_third_person, "third_person")
	add_toggle("Face cam (front view)", false, _on_face_cam, "face_cam")
	add_keybind("Third-person key", KEY_F10, _on_tp_key, "tp_key")
	add_toggle("FOV override", false, _on_fov_override, "fov_override")
	add_slider("FOV", 40.0, 120.0, 1.0, 85.0, _on_fov_value, "fov_value")
	add_toggle("Crosshair", false, _on_crosshair, "crosshair")
	add_toggle("Damage marker", false, _on_damage_marker, "damage_marker")
	add_label("Third person only moves your own camera and un-hides your own body layers on your screen. Face cam puts a second camera in front of your character looking back at the face (uses the same distance / height / shoulder sliders) - mouse look and aiming stay normal, great for recording. Crosshair and damage marker are local overlays.")


func _time_scale_allowed() -> bool:
	# Practice and offline matches share this flag. Exit clears in_level before
	# the level node is freed, so checking for the node alone can undo the reset.
	return is_offline() and is_in_level() and Globals.main.lobby_menu.in_level

func _apply_time_scale() -> void:
	var target: float = _time_scale_value if _time_scale_allowed() else 1.0
	if !is_equal_approx(Engine.time_scale, target):
		Engine.time_scale = target

func _on_time_scale(value) -> void:
	_time_scale_value = clampf(float(value), 0.05, 3.0)
	_apply_time_scale()


func _on_hide_hud(value) -> void:
	if bool(value):
		if !Globals.hud_hidden:
			Globals.hide_hud()
			Globals.hud_hidden = true
	else:
		if Globals.hud_hidden:
			Globals.show_hud()
			Globals.hud_hidden = false


func _on_fps_readout(value) -> void:
	if bool(value):
		_ensure_fps_label()
		_fps_label.visible = true
	elif _fps_label != null and is_instance_valid(_fps_label):
		_fps_label.visible = false


func _ensure_fps_label() -> void:
	if _fps_label != null and is_instance_valid(_fps_label):
		return
	_fps_layer = CanvasLayer.new()
	_fps_layer.layer = 120
	add_child(_fps_layer)
	_fps_label = Label.new()
	_displayed_fps = -1
	_fps_label.position = Vector2(12, 10)
	_fps_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.9))
	_fps_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	_fps_label.add_theme_constant_override("outline_size", 6)
	_fps_layer.add_child(_fps_label)

# ---------------------------------------------------------------- crosshair / damage marker

func _on_crosshair(value) -> void:
	_crosshair_on = bool(value)
	if _crosshair_on:
		_ensure_crosshair()
		_crosshair.visible = true
	elif _crosshair != null and is_instance_valid(_crosshair):
		_crosshair.visible = false

func _ensure_crosshair() -> void:
	if _crosshair != null and is_instance_valid(_crosshair):
		return
	_crosshair_layer = CanvasLayer.new()
	_crosshair_layer.layer = 121
	add_child(_crosshair_layer)
	_crosshair = CrosshairOverlay.new()
	_crosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_crosshair.set_anchors_preset(Control.PRESET_FULL_RECT)
	_crosshair.resized.connect(_crosshair.queue_redraw)
	_crosshair_layer.add_child(_crosshair)

func _on_damage_marker(value) -> void:
	_marker_on = bool(value)
	if _marker_on:
		_ensure_marker()
		_marker.visible = true
	elif _marker != null and is_instance_valid(_marker):
		_marker.visible = false
	_marker_human = null
	_last_recent_hits = 0

func _ensure_marker() -> void:
	if _marker != null and is_instance_valid(_marker):
		return
	_marker_layer = CanvasLayer.new()
	_marker_layer.layer = 121
	add_child(_marker_layer)
	_marker = DamageMarker.new()
	_marker.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_marker.set_anchors_preset(Control.PRESET_FULL_RECT)
	_marker_layer.add_child(_marker)

func _update_damage_marker() -> void:
	var human = get_local_human()
	if human != _marker_human:
		_marker_human = human
		_last_recent_hits = human.recent_hits.size() if human != null and is_instance_valid(human) else 0
		return
	if human == null or !is_instance_valid(human):
		return
	var hits: int = human.recent_hits.size()
	if hits > _last_recent_hits:
		_marker.flash = 1.0
		_marker.queue_redraw()
	_last_recent_hits = hits

# ---------------------------------------------------------------- fps / fov / third person

func _on_tp_distance(value) -> void:
	tp_distance = float(value)

func _on_tp_height(value) -> void:
	tp_height = float(value)

func _on_tp_shoulder(value) -> void:
	tp_shoulder = float(value)

func _on_tp_smooth(value) -> void:
	tp_smooth = bool(value)

func _on_tp_key(value) -> void:
	tp_keycode = int(value)

func _on_third_person(value) -> void:
	var on: bool = bool(value)
	loader.set_value_silent(mod_id, "third_person", on)
	_set_third_person_active(on)

func _on_face_cam(value) -> void:
	face_cam = bool(value)
	if face_cam:
		_face_boom = tp_distance
		_ensure_face_cam()
	else:
		_release_face_cam()

func _ensure_face_cam() -> void:
	if _face_cam != null and is_instance_valid(_face_cam):
		return
	_face_cam = Camera3D.new()
	_face_cam.name = "mod_face_cam"
	add_child(_face_cam)
	# same render layers as the player camera (layers 2/3 = bone capsule placeholders
	# stay hidden); layer 4 (own visual layers) is enabled per frame in _apply_face_camera
	_face_cam.cull_mask = 1048569
	_face_cam.set_cull_mask_value(4, true)
	_face_cam.set_cull_mask_value(1, true)

func _update_demo_body_visibility() -> void:
	## Third person / face cam turn on render layer 4 so the local player's real visual
	## layers (cosmetics or a whole-character GLB) become visible; the raw demo_man_v2
	## FBX placeholder (the white mannequin) also lives on that layer and would overlap
	## the character, so hide it while either camera mode is active and restore it after.
	var want_hide: bool = _tp_active or face_cam
	if !want_hide and !_demo_body_hidden:
		return
	var human_l: Human = null
	if Globals != null and Globals.main != null and is_instance_valid(Globals.main) and Globals.main.world != null and Globals.get_level() != null:
		var p_l: Player = Globals.get_player_by_id(Network.steam_id)
		if p_l != null and is_instance_valid(p_l) and is_instance_valid(p_l.avatar) and p_l.avatar is Human:
			human_l = p_l.avatar
	if want_hide and human_l != null:
		var hid_now: int = human_l.get_instance_id()
		var demo: Node = human_l.get_node_or_null("demo_man_v2")
		if demo != null and demo is Node3D:
			if hid_now != _demo_body_human_id or !demo.has_meta("lf_demo_was_visible"):
				_demo_body_human_id = hid_now
				if !demo.has_meta("lf_demo_was_visible"):
					demo.set_meta("lf_demo_was_visible", (demo as Node3D).visible)
			if (demo as Node3D).visible:
				(demo as Node3D).visible = false
			_demo_body_hidden = true
		return
	if _demo_body_hidden:
		var restore_h: Human = human_l
		if restore_h == null and _demo_body_human_id != 0:
			restore_h = instance_from_id(_demo_body_human_id) as Human
		if restore_h != null and is_instance_valid(restore_h):
			var demo_r: Node = restore_h.get_node_or_null("demo_man_v2")
			if demo_r != null and demo_r is Node3D and demo_r.has_meta("lf_demo_was_visible"):
				(demo_r as Node3D).visible = bool(demo_r.get_meta("lf_demo_was_visible"))
				demo_r.remove_meta("lf_demo_was_visible")
		_demo_body_hidden = false
		_demo_body_human_id = 0

func _release_face_cam() -> void:
	if _face_cam == null or !is_instance_valid(_face_cam):
		return
	if _face_cam.current:
		var player_r: Player = Globals.get_player_by_id(Network.steam_id)
		if player_r != null and is_instance_valid(player_r) and player_r.camera != null and is_instance_valid(player_r.camera):
			player_r.camera.make_current()
		else:
			_face_cam.current = false

func _apply_face_camera(delta: float, player: Player, human: Human) -> void:
	## Front view: a second local camera sits in front of the character (along the aim
	## direction) looking back at the face. player.camera stays untouched underneath, so
	## mouse look, aim direction and input keep working exactly as before.
	_ensure_face_cam()
	var pcam: Camera3D = player.camera
	if pcam == null or !is_instance_valid(pcam):
		return
	_face_cam.fov = pcam.fov
	_face_cam.near = pcam.near
	_face_cam.far = pcam.far
	_face_cam.keep_aspect = pcam.keep_aspect
	_face_cam.projection = pcam.projection
	_face_cam.size = pcam.size
	_face_cam.h_offset = pcam.h_offset
	_face_cam.v_offset = pcam.v_offset
	_face_cam.attributes = pcam.attributes
	_face_cam.environment = pcam.environment
	_face_cam.compositor = pcam.compositor
	_face_cam.doppler_tracking = pcam.doppler_tracking
	_face_cam.cull_mask = pcam.cull_mask
	_face_cam.set_cull_mask_value(4, true)
	_face_cam.set_cull_mask_value(1, true)
	if !_face_cam.current:
		_face_cam.make_current()
	if tp_smooth:
		_face_boom = lerpf(_face_boom, tp_distance, clampf(delta * 9.0, 0.0, 1.0))
	else:
		_face_boom = tp_distance
	var target: Vector3 = human.camera_target.global_position
	var view_basis: Basis = pcam.global_transform.basis.orthonormalized()
	var fwd: Vector3 = -view_basis.z
	var upv: Vector3 = view_basis.y
	var rightv: Vector3 = view_basis.x
	var desired: Vector3 = target + fwd * _face_boom + upv * tp_height + rightv * tp_shoulder
	var space_state: PhysicsDirectSpaceState3D = pcam.get_world_3d().direct_space_state
	if space_state != null:
		desired = _resolve_camera_collision(space_state, target, desired, human)
	var to_target: Vector3 = target - desired
	if to_target.length() < 0.01:
		to_target = -fwd
	var look_dir: Vector3 = to_target.normalized()
	var up_hint: Vector3 = Vector3.UP
	if absf(look_dir.dot(Vector3.UP)) > 0.98:
		up_hint = view_basis.y
	_face_cam.global_transform = Transform3D(Basis.looking_at(look_dir, up_hint), desired)

func _set_third_person_active(on: bool) -> void:
	_tp_active = on
	_current_boom = tp_distance
	var player: Player = Globals.get_player_by_id(Network.steam_id)
	if player == null or !is_instance_valid(player):
		return
	if player.camera == null:
		return
	if on:
		player.camera.set_cull_mask_value(4, true)
	else:
		player.camera.set_cull_mask_value(4, false)

func _on_fov_override(value) -> void:
	_fov_override = bool(value)

func _on_fov_value(value) -> void:
	_fov_value = float(value)

func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and !event.echo and event.keycode == tp_keycode:
		if loader != null and loader.capturing_key:
			return
		if Globals.get_level() == null:
			return
		var player: Player = Globals.get_player_by_id(Network.steam_id)
		if player == null or !(player.avatar is Human):
			return
		var current: bool = bool(loader.get_value(mod_id, "third_person", false))
		loader.set_value(mod_id, "third_person", !current)

func _process(delta: float) -> void:
	if Network.lobby_id != 0 and !is_offline() and !is_equal_approx(_time_scale_value, 1.0):
		_time_scale_value = 1.0
		if loader != null:
			loader.set_value_silent(mod_id, "time_scale", 1.0)
	_apply_time_scale()
	if _fps_label != null and is_instance_valid(_fps_label) and _fps_label.visible:
		var fps := roundi(Engine.get_frames_per_second())
		if fps != _displayed_fps:
			_displayed_fps = fps
			_fps_label.text = "%d FPS" % fps
	if _marker_on:
		_update_damage_marker()
	if _fov_override:
		var player_fov: Player = Globals.get_player_by_id(Network.steam_id)
		if player_fov != null and is_instance_valid(player_fov) and is_instance_valid(player_fov.avatar) and player_fov.avatar is Human and player_fov.camera != null:
			player_fov.camera.fov = _fov_value
	if face_cam:
		var player_fc: Player = Globals.get_player_by_id(Network.steam_id)
		if player_fc != null and is_instance_valid(player_fc) and player_fc.camera != null and is_instance_valid(player_fc.camera) and Globals.get_level() != null and is_instance_valid(player_fc.avatar) and player_fc.avatar is Human:
			_apply_face_camera(delta, player_fc, player_fc.avatar)
		else:
			_release_face_cam()
	if _tp_active and !face_cam:
		_apply_third_person_camera(delta)
	_update_demo_body_visibility()

func _apply_third_person_camera(delta: float) -> void:
	var player: Player = Globals.get_player_by_id(Network.steam_id)
	if player == null or !is_instance_valid(player):
		return
	if player.camera == null or !is_instance_valid(player.camera):
		return
	if !is_instance_valid(player.avatar) or !(player.avatar is Human):
		return
	var human: Human = player.avatar
	var camera: Camera3D = player.camera
	# own head / mask layers live on render layer 4 and are culled in first person
	camera.set_cull_mask_value(4, true)
	if tp_smooth:
		_current_boom = lerpf(_current_boom, tp_distance, clampf(delta * 9.0, 0.0, 1.0))
	else:
		_current_boom = tp_distance
	var target_pos: Vector3 = human.camera_target.global_position
	var cam_basis: Basis = camera.global_transform.basis.orthonormalized()
	# camera looks along -basis.z, so "behind the view" is +basis.z
	var desired: Vector3 = target_pos + cam_basis.z * _current_boom + cam_basis.y * tp_height + cam_basis.x * tp_shoulder
	var space_state: PhysicsDirectSpaceState3D = camera.get_world_3d().direct_space_state
	if space_state != null:
		desired = _resolve_camera_collision(space_state, target_pos, desired, human)
	camera.global_position = desired

func _resolve_camera_collision(space_state: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3, human: Human) -> Vector3:
	return ModUtil.boom_raycast(space_state, from, to, human)


func _on_disable() -> void:
	Engine.time_scale = 1.0
	if Globals.hud_hidden:
		Globals.show_hud()
		Globals.hud_hidden = false
	if _fps_label != null and is_instance_valid(_fps_label):
		_fps_label.visible = false
	if _crosshair != null and is_instance_valid(_crosshair):
		_crosshair.visible = false
	_crosshair_on = false
	if _marker != null and is_instance_valid(_marker):
		_marker.visible = false
	_marker_on = false
	_marker_human = null
	_fov_override = false
	_tp_active = false
	face_cam = false
	_release_face_cam()
	_update_demo_body_visibility()
	if _face_cam != null and is_instance_valid(_face_cam):
		_face_cam.queue_free()
		_face_cam = null
	var player: Player = Globals.get_player_by_id(Network.steam_id)
	if player != null and is_instance_valid(player) and player.camera != null:
		player.camera.set_cull_mask_value(4, false)
