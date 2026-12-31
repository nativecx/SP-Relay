extends RefCounted
## Character Core v3 focused tests. The loader owns lifecycle and appends results.

const V3 = preload("res://mods/character/v3.gd")

static func _check(report: Array, name: String, passed: bool, details: String = "") -> void:
	report.append([name, passed, details])

static func run(_loader, report: Array) -> void:
	var cfg: Dictionary = {}
	var err: String = V3.parse({
		"foot_ik": true,
		"expressions": {"Smile": 0.75},
		"accessories": [{"mesh":"Helmet","bone":"head","scale":1.0,"pos":[0,0,0],"rot":[0,0,0]}],
	}, cfg, ["head", "foot_l", "foot_r"])
	_check(report, "character v3 parse", err.is_empty() and bool(cfg.get("foot_ik", false)) and cfg.get("expressions", {}).has("Smile") and cfg.get("accessories", []).size() == 1, err)

	var bad: Dictionary = {}
	var bad_err: String = V3.parse({"expressions": {"x": 2.0}}, bad, ["head"])
	_check(report, "character v3 rejects invalid expression", !bad_err.is_empty(), bad_err)

	var mapped: Dictionary = V3.map_bones({}, ["mixamorig:Hips", "mixamorig:LeftArm", "mixamorig:LeftForeArm", "mixamorig:LeftHand", "mixamorig:Head"])
	_check(report, "character v3 alias mapping", mapped.has("hips") and mapped.has("upper_arm_l") and mapped.has("forearm_l") and mapped.has("hand_l") and mapped.has("head"), str(mapped))

	var xf: Transform3D = V3.attachment_transform({"scale":2.0,"pos":[1,2,3],"rot":[0,0,0]}, Vector3(4,5,6))
	_check(report, "character v3 accessory transform", xf.origin == Vector3(5,7,9) and is_equal_approx(xf.basis.x.length(), 2.0), str(xf))

	var index: Dictionary = {"expressions": {"Smile": []}, "meshes": {}}
	_check(report, "character v3 feature validation", V3.validate_features({"expressions":{"Smile":0.5},"accessories":[]}, index).is_empty(), "")
	_check(report, "character v3 feature limit", !V3.validate_features({"expressions":{"Missing":0.5},"accessories":[]}, index).is_empty(), "")
