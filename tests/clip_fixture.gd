extends RefCounted
## A single skinned triangle with a rotating root. No external model is needed.
static func write_clip(path: String) -> bool:
	var nodes := [{"mesh": 0, "skin": 0}]
	var joints := []
	for bone in ["hips", "tummy", "midsection", "shoulders", "head", "upper_arm_l", "upper_arm_r"]:
		joints.append(nodes.size())
		nodes.append({"name": bone})
	nodes[1].children = joints.slice(1)
	var bytes := PackedFloat32Array([0, 0, 0, 1, 0, 0, 0, 1, 0]).to_byte_array()
	bytes.append_array(PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
	bytes.append_array(PackedFloat32Array([1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0]).to_byte_array())
	bytes.append_array(PackedFloat32Array([0, 1, 2]).to_byte_array())
	bytes.append_array(PackedFloat32Array([0, 0, 0, 1, 0, 0.6, 0, 0.8, 0, 0, 0, 1]).to_byte_array())
	var doc := {
		"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0, 1]}], "nodes": nodes,
		"skins": [{"joints": joints, "skeleton": 1}],
		"meshes": [{"primitives": [{"attributes": {"POSITION": 0, "JOINTS_0": 1, "WEIGHTS_0": 2}}]}],
		"animations": [{"name": "turn", "samplers": [{"input": 3, "output": 4}],
			"channels": [{"sampler": 0, "target": {"node": 1, "path": "rotation"}}]}],
		"buffers": [{"byteLength": bytes.size(), "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(bytes)}],
		"bufferViews": [{"buffer": 0, "byteLength": bytes.size()}],
		"accessors": [
			{"bufferView": 0, "type": "VEC3", "componentType": 5126, "count": 3, "min": [0,0,0], "max": [1,1,0]},
			{"bufferView": 0, "type": "VEC4", "componentType": 5121, "count": 3, "byteOffset": 36},
			{"bufferView": 0, "type": "VEC4", "componentType": 5126, "count": 3, "byteOffset": 48},
			{"bufferView": 0, "type": "SCALAR", "componentType": 5126, "count": 3, "byteOffset": 96, "min": [0], "max": [2]},
			{"bufferView": 0, "type": "VEC4", "componentType": 5126, "count": 3, "byteOffset": 108},
		],
	}
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify(doc))
	file.close()
	return true
