extends RefCounted
## Pure dependency planning shared by discovery, reload, package inspection and tests.
## Existing Array[String] dependencies remain valid. Version constraints use SemVer.

const MAX_MODS: int = 256
const MAX_REQUIREMENTS: int = 128
const MAX_RANGE_LENGTH: int = 256

static func valid_id(value: String) -> bool:
	return !value.is_empty() and value.length() <= 64 and _matches(r"^[A-Za-z0-9_][A-Za-z0-9_.-]*$", value)

static func parse_version(value: String) -> Dictionary:
	var source: String = value.strip_edges()
	if source.length() > 128 or source.is_empty():
		return {}
	if source.begins_with("v"):
		source = source.substr(1)
	if !_matches(r"^[0-9]+(\.[0-9]+){0,2}(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$", source):
		return {}
	var build: PackedStringArray = source.split("+", true, 1)
	if build.size() > 1 and !_identifiers_valid(build[1], false):
		return {}
	var pre: PackedStringArray = build[0].split("-", true, 1)
	if pre.size() > 1 and !_identifiers_valid(pre[1], true):
		return {}
	var numeric: PackedStringArray = pre[0].split(".")
	var parts: Array = [0, 0, 0]
	for i in numeric.size():
		if (numeric[i].length() > 1 and numeric[i].begins_with("0")) or numeric[i].length() > 9:
			return {}
		parts[i] = numeric[i].to_int()
	return {"parts": parts, "pre": Array(pre[1].split(".")) if pre.size() > 1 else [], "precision": numeric.size()}

static func validate_range(constraint: String) -> bool:
	return !_range_arms(constraint).is_empty()

static func version_satisfies(version: String, constraint: String = "*") -> bool:
	var parsed: Dictionary = parse_version(version)
	if parsed.is_empty():
		return false
	for arm in _range_arms(constraint):
		var allowed_pre: bool = parsed.pre.is_empty()
		var matched: bool = true
		for comparison in arm:
			var boundary: Dictionary = comparison.version
			if !boundary.pre.is_empty() and boundary.parts == parsed.parts:
				allowed_pre = true
			var diff: int = _compare(parsed, boundary)
			match str(comparison.op):
				"=": matched = matched and diff == 0
				">": matched = matched and diff > 0
				">=": matched = matched and diff >= 0
				"<": matched = matched and diff < 0
				"<=": matched = matched and diff <= 0
		if matched and allowed_pre:
			return true
	return false

static func requirement(spec) -> Dictionary:
	var id: String = ""
	var constraint: String = "*"
	if spec is String:
		var source: String = spec.strip_edges()
		var split_at: int = source.find("@")
		if split_at == -1:
			split_at = source.find(" ")
		if split_at >= 0:
			id = source.substr(0, split_at)
			constraint = source.substr(split_at + 1).strip_edges()
		else:
			id = source
	elif spec is Dictionary and spec.get("id") is String:
		id = spec.id
		var supplied = spec.get("version", spec.get("range", "*"))
		if !(supplied is String):
			return {"ok": false, "error": "dependency version must be text"}
		constraint = supplied
	else:
		return {"ok": false, "error": "dependency must be an id or requirement object"}
	if !valid_id(id):
		return {"ok": false, "error": "invalid dependency id"}
	if !validate_range(constraint):
		return {"ok": false, "error": "invalid dependency range for %s" % id}
	return {"ok": true, "id": id, "version": constraint}

static func requirements(record: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	var errors: Array = []
	var supplied = record.get("dependencies", [])
	if supplied is Dictionary:
		for id in supplied:
			_add_requirement(out, errors, {"id": id, "version": supplied[id]})
	elif supplied is Array:
		if supplied.size() > MAX_REQUIREMENTS:
			errors.append("too many dependencies")
		else:
			for spec in supplied:
				_add_requirement(out, errors, spec)
	else:
		errors.append("dependencies must be an array or dictionary")
	var versions = record.get("dependency_versions", {})
	if !(versions is Dictionary) or versions.size() > MAX_REQUIREMENTS:
		errors.append("dependency_versions must be a bounded dictionary")
	else:
		for id in versions:
			var parsed: Dictionary = requirement({"id": id, "version": versions[id]})
			if !parsed.ok:
				errors.append(parsed.error)
			elif out.has(id) and str(out[id]) != "*" and str(out[id]) != str(parsed.version):
				errors.append("duplicate version constraints for %s" % id)
			else:
				out[id] = parsed.version
	if out.size() > MAX_REQUIREMENTS:
		errors.append("too many dependencies")
	return {"ok": errors.is_empty(), "required": out, "errors": errors}

static func resolve(records: Array, api_version: int = 8, active_ids: Array = [], capabilities: Array = []) -> Dictionary:
	var by_id: Dictionary = {}
	var blocked: Dictionary = {}
	var warnings: Dictionary = {}
	var dependencies: Dictionary = {}
	var errors: Array = []
	var conflicts: Array = []
	if records.size() > MAX_MODS:
		return {"ok": false, "order": [], "blocked": {}, "warnings": {}, "dependencies": {}, "conflicts": [], "errors": ["too many mods"]}
	for record in records:
		if !(record is Dictionary) or !(record.get("id") is String) or !valid_id(str(record.get("id", ""))):
			errors.append("invalid mod record or identifier")
			continue
		var id: String = record.id
		if by_id.has(id):
			blocked[id] = "duplicate mod identifier %s" % id
			continue
		by_id[id] = record.duplicate(true)
		warnings[id] = []
	for id in by_id:
		var record: Dictionary = by_id[id]
		var declared_version = record.get("version", "1.0.0")
		if !(declared_version is String) or parse_version(str(declared_version)).is_empty():
			blocked[id] = "invalid mod version"
		var minimum = record.get("requires_api", 2)
		if !(minimum is int) or minimum < 0:
			blocked[id] = "invalid required API version"
		elif minimum > api_version:
			blocked[id] = "needs ModLoader API %d (this core is %d)" % [minimum, api_version]
		for feature in record.get("required_capabilities", []):
			if !capabilities.has(feature): blocked[id] = "missing capability " + str(feature)
		var req: Dictionary = requirements(record)
		dependencies[id] = req.required
		if !req.ok:
			blocked[id] = str(req.errors[0])
		for dep_id in req.required:
			if dep_id == id:
				blocked[id] = "depends on itself"
			elif !by_id.has(dep_id):
				blocked[id] = "missing dependency %s" % dep_id
			elif !version_satisfies(str(by_id[dep_id].get("version", "1.0.0")), req.required[dep_id]):
				blocked[id] = "dependency %s needs %s (installed %s)" % [dep_id, req.required[dep_id], str(by_id[dep_id].get("version", "1.0.0"))]
		var optional = record.get("optional_dependencies", {})
		if !(optional is Dictionary) or optional.size() > MAX_REQUIREMENTS:
			blocked[id] = "optional_dependencies must be a bounded dictionary"
		else:
			for dep_id in optional:
				var parsed: Dictionary = requirement({"id": dep_id, "version": optional[dep_id]})
				if !parsed.ok:
					blocked[id] = parsed.error
				elif by_id.has(dep_id) and !version_satisfies(str(by_id[dep_id].get("version", "1.0.0")), parsed.version):
					warnings[id].append("optional dependency %s does not satisfy %s" % [dep_id, parsed.version])
		var incompatible = record.get("conflicts", {})
		if incompatible is Array:
			var mapped: Dictionary = {}
			for spec in incompatible:
				var parsed: Dictionary = requirement(spec)
				if parsed.ok:
					mapped[parsed.id] = parsed.version
				else:
					blocked[id] = parsed.error
			incompatible = mapped
		if !(incompatible is Dictionary) or incompatible.size() > MAX_REQUIREMENTS:
			blocked[id] = "conflicts must be a bounded dictionary or array"
		else:
			for peer in incompatible:
				var parsed: Dictionary = requirement({"id": peer, "version": incompatible[peer]})
				if !parsed.ok:
					blocked[id] = parsed.error
				elif peer == id:
					blocked[id] = "conflicts with itself"
				elif by_id.has(peer) and version_satisfies(str(by_id[peer].get("version", "1.0.0")), parsed.version):
					conflicts.append({"id": id, "with": peer, "version": parsed.version})
					warnings[id].append("conflicts with %s %s" % [peer, parsed.version])
					if active_ids.has(id) and active_ids.has(peer):
						blocked[id] = "conflicts with enabled mod %s" % peer
						blocked[peer] = "conflicts with enabled mod %s" % id
	for id in by_id:
		for dep_id in dependencies.get(id, {}):
			if dep_id != id and _reaches(dep_id, id, dependencies, {}):
				blocked[id] = "dependency cycle detected"
				break
	for _pass in by_id.size():
		var changed: bool = false
		for id in by_id:
			if blocked.has(id):
				continue
			for dep_id in dependencies.get(id, {}):
				if blocked.has(dep_id):
					blocked[id] = "dependency unavailable %s (%s)" % [dep_id, blocked[dep_id]]
					changed = true
					break
		if !changed:
			break
	var remaining: Array = by_id.keys()
	var ordered: Array = []
	while !remaining.is_empty():
		var ready: Array = []
		for id in remaining:
			var pending: bool = false
			for dep_id in dependencies.get(id, {}):
				if remaining.has(dep_id):
					pending = true
					break
			if !pending:
				ready.append(id)
		if ready.is_empty():
			remaining.sort_custom(func(a, b): return _comes_first(a, b, by_id))
			ordered.append_array(remaining)
			break
		ready.sort_custom(func(a, b): return _comes_first(a, b, by_id))
		ordered.append(ready[0])
		remaining.erase(ready[0])
	return {"ok": blocked.is_empty() and errors.is_empty(), "order": ordered, "blocked": blocked, "warnings": warnings, "dependencies": dependencies, "conflicts": conflicts, "errors": errors}

static func _comes_first(a: String, b: String, records: Dictionary) -> bool:
	var left = records[a].get("order", 0)
	var right = records[b].get("order", 0)
	var left_order: int = int(left) if left is int else 0
	var right_order: int = int(right) if right is int else 0
	return a < b if left_order == right_order else left_order < right_order

static func _reaches(start: String, target: String, edges: Dictionary, seen: Dictionary) -> bool:
	if start == target:
		return true
	if seen.has(start):
		return false
	seen[start] = true
	for dep in edges.get(start, {}):
		if _reaches(dep, target, edges, seen):
			return true
	return false

static func _add_requirement(out: Dictionary, errors: Array, spec) -> void:
	var parsed: Dictionary = requirement(spec)
	if !parsed.ok:
		errors.append(parsed.error)
	elif out.has(parsed.id):
		errors.append("duplicate dependency %s" % parsed.id)
	else:
		out[parsed.id] = parsed.version

static func _matches(pattern: String, value: String) -> bool:
	var expression: RegEx = RegEx.new()
	return expression.compile(pattern) == OK and expression.search(value) != null

static func _identifiers_valid(value: String, numeric_rule: bool) -> bool:
	for part in value.split(".", true):
		if part.is_empty() or !_matches(r"^[0-9A-Za-z-]+$", part):
			return false
		if numeric_rule and _matches(r"^[0-9]+$", part) and part.length() > 1 and part.begins_with("0"):
			return false
	return true

static func _compare(a: Dictionary, b: Dictionary) -> int:
	for i in 3:
		if a.parts[i] != b.parts[i]:
			return -1 if a.parts[i] < b.parts[i] else 1
	var left: Array = a.pre
	var right: Array = b.pre
	if left.is_empty() or right.is_empty():
		return 0 if left.is_empty() and right.is_empty() else (1 if left.is_empty() else -1)
	for i in mini(left.size(), right.size()):
		if left[i] == right[i]:
			continue
		var l: String = str(left[i])
		var r: String = str(right[i])
		var ln: bool = _matches(r"^[0-9]+$", l)
		var rn: bool = _matches(r"^[0-9]+$", r)
		if ln and rn:
			return (-1 if l.length() < r.length() else 1) if l.length() != r.length() else (-1 if l < r else 1)
		if ln != rn:
			return -1 if ln else 1
		return -1 if l < r else 1
	return 0 if left.size() == right.size() else (-1 if left.size() < right.size() else 1)

static func _boundary(parts: Array) -> Dictionary:
	return {"parts": parts, "pre": [], "precision": 3}

static func _partial_upper(version: Dictionary) -> Dictionary:
	var parts: Array = version.parts.duplicate()
	var at: int = maxi(0, int(version.precision) - 1)
	parts[at] += 1
	for i in range(at + 1, 3):
		parts[i] = 0
	return _boundary(parts)

static func _range_arms(constraint: String) -> Array:
	if constraint.length() > MAX_RANGE_LENGTH:
		return []
	var source: String = constraint.strip_edges()
	if source.is_empty():
		return [[]]
	var arms: Array = []
	for arm_text in source.split("||", true):
		var arm: String = arm_text.strip_edges()
		if arm.is_empty():
			return []
		var comparisons: Array = []
		var hyphen: PackedStringArray = arm.split(" - ", true)
		if hyphen.size() == 2:
			var low: Dictionary = parse_version(hyphen[0])
			var high: Dictionary = parse_version(hyphen[1])
			if low.is_empty() or high.is_empty():
				return []
			comparisons.append({"op": ">=", "version": low})
			comparisons.append({"op": "<=" if high.precision == 3 else "<", "version": high if high.precision == 3 else _partial_upper(high)})
		else:
			var expression: RegEx = RegEx.new()
			expression.compile(r"(>=|<=|>|<|=|~|\^)\s+")
			arm = expression.sub(arm.replace(",", " "), "$1", true).replace("\t", " ").replace("\n", " ")
			var tokens: PackedStringArray = arm.split(" ", false)
			if tokens.is_empty() or tokens.size() > 32:
				return []
			for token in tokens:
				var parsed: Dictionary = _parse_token(token)
				if !parsed.ok:
					return []
				comparisons.append_array(parsed.comparisons)
			if comparisons.is_empty() and tokens.size() != 1:
				return []
		arms.append(comparisons)
	return arms

static func _parse_token(token: String) -> Dictionary:
	var op: String = ""
	for prefix in [">=", "<=", ">", "<", "=", "^", "~"]:
		if token.begins_with(prefix):
			op = prefix
			token = token.substr(prefix.length())
			break
	if token in ["*", "x", "X"]:
		return {"ok": op in ["", "="], "comparisons": []}
	var wildcard: bool = token.ends_with(".*") or token.to_lower().ends_with(".x")
	if wildcard:
		if !op in ["", "="] or !_matches(r"^[0-9]+(\.[0-9]+)?\.[xX*](\.[xX*])?$", token):
			return {"ok": false}
		var pieces: PackedStringArray = token.split(".")
		token = ""
		for piece in pieces:
			if piece in ["x", "X", "*"]:
				break
			token += ("." if !token.is_empty() else "") + piece
	var version: Dictionary = parse_version(token)
	if version.is_empty():
		return {"ok": false}
	var comparisons: Array = []
	if op in ["", "="]:
		if version.precision == 3:
			comparisons.append({"op": "=", "version": version})
		else:
			comparisons.append({"op": ">=", "version": version})
			comparisons.append({"op": "<", "version": _partial_upper(version)})
	elif op in ["~", "^"]:
		comparisons.append({"op": ">=", "version": version})
		var upper: Array = version.parts.duplicate()
		var at: int = 0
		if op == "~":
			at = 0 if version.precision == 1 else 1
		else:
			while at < int(version.precision) - 1 and upper[at] == 0:
				at += 1
		upper[at] += 1
		for i in range(at + 1, 3):
			upper[i] = 0
		comparisons.append({"op": "<", "version": _boundary(upper)})
	else:
		if version.precision < 3 and op in [">", "<="]:
			comparisons.append({"op": ">=" if op == ">" else "<", "version": _partial_upper(version)})
		else:
			comparisons.append({"op": op, "version": version})
	return {"ok": true, "comparisons": comparisons}
