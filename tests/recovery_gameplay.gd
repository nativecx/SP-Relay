extends RefCounted
## Simulate sequential starts in the disposable gameplay profile.

const Recovery = preload("res://mods/core/recovery.gd")
const ROOT := "user://selftest_recovery"
const ID := "user_selftest_skip"
const PROOF := "user://selftest_constructor.txt"

static func run(loader: Node, report: Array) -> void:
	var original = loader._recovery
	var check := func(label, ok): report.append([label, ok, ""])
	loader._make_probe_mod("selftest_skip", "func _init():\n\tvar f = FileAccess.open('%s', FileAccess.WRITE)\n\tf.store_string('ran')\n\tf.close()\n" % PROOF)
	loader._make_probe_mod("selftest_sibling", "func _init():\n\tdefault_enabled = true\n")
	loader.mod_enabled[ID] = true
	loader.set_mod_setting(ID, "preserve", 123)
	loader.save_profile("before_skip")
	var interrupted := Recovery.new(ROOT)
	interrupted.begin_startup()
	interrupted.update_stage("load", ID)
	loader._recovery = Recovery.new(ROOT)
	var state: Dictionary = loader._recovery.begin_startup()
	loader.reload_mods()
	loader._recovery.finish_startup()
	check.call("interrupted load skips all user scripts in safe mode", state.safe_mode and state.suspect == ID and loader.get_mod("user_selftest_sibling") == null and !FileAccess.file_exists(PROOF))
	var page = loader.menu._diagnostics
	page.refresh_mods()
	if page._actions.get_child_count() == 1:
		page._actions.get_child(0).get_child(1).pressed.emit()
	check.call("Diagnostics saves skip after successful safe startup", loader.get_recovery_status().skipped_mods == [ID])
	loader._recovery = Recovery.new(ROOT)
	loader._recovery.begin_startup()
	loader.reload_mods()
	loader._recovery.finish_startup()
	loader.apply_profile("before_skip")
	check.call("skipped constructor never runs and sibling loads", !FileAccess.file_exists(PROOF) and loader.get_mod(ID) == null and loader.is_mod_enabled("user_selftest_sibling") and !loader.reload_mod(ID))
	page.refresh_mods()
	if page._actions.get_child_count() == 1:
		page._actions.get_child(0).get_child(1).pressed.emit()
	loader.reload_mods()
	check.call("restore waits across reload until restart", loader.get_recovery_status().skipped_mods.is_empty() and !FileAccess.file_exists(PROOF))
	loader._recovery = Recovery.new(ROOT)
	loader._recovery.begin_startup()
	loader.reload_mods()
	loader._recovery.finish_startup()
	check.call("restored constructor runs with settings intact", FileAccess.file_exists(PROOF) and loader.is_mod_enabled(ID) and loader.get_mod_setting(ID, "preserve", 0) == 123)
	loader._recovery = original
	loader.delete_profile("before_skip")
	loader._remove_probe_mod("selftest_skip")
	loader._remove_probe_mod("selftest_sibling")
	loader.reload_mods()
	await loader.get_tree().process_frame
