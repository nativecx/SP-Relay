extends SceneTree

func _bundle_ok() -> bool:
	var root := "res://mods"
	var loader := FileAccess.get_file_as_string(root.path_join("mod_loader.gd"))
	var reserved: Array = []
	for line in loader.split("\n"):
		if line.begins_with("const RESERVED_FILES:"):
			reserved = JSON.parse_string(line.get_slice(" = ", 1))
	if reserved.is_empty():
		return false
	var candidates := []
	for name in DirAccess.get_files_at(root):
		if name.ends_with(".gd") and !reserved.has(name):
			candidates.append(name)
	for folder in DirAccess.get_directories_at(root):
		if FileAccess.file_exists(root.path_join(folder).path_join("mod.gd")):
			candidates.append(folder)
	var script := FileAccess.get_file_as_string(root.path_join("local_freedom.gd"))
	return candidates == ["local_freedom.gd"] and script.contains('mod_version = "1.3.0"') and script.contains('mod_name = "Local Freedom"')

func _clip_ok() -> bool:
	var path := "user://turn.gltf"
	if !preload("res://tests/clip_fixture.gd").write_clip(path):
		return false
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	if doc.append_from_file(path, state) != OK:
		return false
	var scene := doc.generate_scene(state)
	if scene == null:
		return false
	var players := scene.find_children("*", "AnimationPlayer", true, false)
	var skeletons := scene.find_children("*", "Skeleton3D", true, false)
	var valid: bool = players.size() == 1 and players[0].has_animation("turn") and skeletons.size() == 1 and skeletons[0].get_bone_count() == 7
	scene.free()
	return valid

func _initialize() -> void:
	var results: Array = preload("res://tests/core_test.gd").run()
	results.append_array(preload("res://tests/loader_config_test.gd").run())
	results.append_array(preload("res://tests/zip_install_test.gd").run())
	results.append_array(preload("res://tests/shared_archives_test.gd").run())
	results.append_array(preload("res://tests/mod_transfer_test.gd").run())
	results.append_array(preload("res://tests/diagnostics_test.gd").run())
	results.append_array(preload("res://tests/console_commands_test.gd").run())
	results.append_array(preload("res://tests/release_checker_test.gd").run())
	results.append_array(preload("res://tests/performance_test.gd").run())
	results.append_array(preload("res://tests/compatibility_status_test.gd").run())
	results.append({"name": "Only Local Freedom 1.3.0 is bundled", "passed": _bundle_ok()})
	results.append({"name": "Generated emote rig and animation import", "passed": _clip_ok()})
	var failed: int = 0
	for result in results:
		print(("PASS " if result.passed else "FAIL ") + result.name)
		if !result.passed: failed += 1
	print("RESULT checks=%d failed=%d" % [results.size(), failed])
	quit(1 if failed > 0 else 0)
