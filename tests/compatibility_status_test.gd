extends RefCounted

const Status = preload("res://mods/core/compatibility_status.gd")

static func _tag(id: String, suffix := "1234567890abcdef") -> String:
	return "pack8." + id.sha256_text().left(12) + "." + suffix

static func _peer() -> Dictionary:
	return {"synced": true, "mods": ["user_a"], "caps": [_tag("user_a")],
		"compatibility_metadata": {"legacy": false, "api": 8, "versions": {"user_a": "1.0.0"}}}

static func _local() -> Dictionary:
	return {"mods": {"user_a": {"version": "1.0.0", "active": true, "requested": true, "imported": false}},
		"signatures": {"user_a": _tag("user_a")}, "api": 8}

static func run() -> Array:
	var checks := []
	var check := func(label, ok): checks.append({"name": "compatibility status: " + label, "passed": ok})
	var peer := _peer()
	var local := _local()
	var report := Status.evaluate(peer, local)
	check.call("matching declared versions and registered assets", report.state == "match" and report.complete and report.rows[0].kind == "match" and !report.actionable)
	check.call("matching summary preserves source limitation", report.summary.contains("Script source is unverified"))
	check.call("matching inventory never prompts", Status.prompt_key(10, 20, report).is_empty())
	local.mods.clear()
	report = Status.evaluate(peer, local)
	check.call("missing locally is advisory and actionable", report.rows[0].kind == "missing" and report.state == "differences" and report.actionable and report.requirements.is_empty())
	check.call("missing inventory yields stable lobby peer prompt", Status.prompt_key(10, 20, report) == Status.prompt_key(10, 20, Status.evaluate(peer, local)) and !Status.prompt_key(10, 20, report).is_empty())
	check.call("lobby and peer distinguish prompts", Status.prompt_key(10, 20, report) != Status.prompt_key(11, 20, report) and Status.prompt_key(10, 20, report) != Status.prompt_key(10, 21, report))
	check.call("invalid session suppresses prompt", Status.prompt_key(0, 20, report).is_empty() and Status.prompt_key(10, 0, report).is_empty())
	local = _local()
	local.mods.user_a.active = false
	local.mods.user_a.requested = false
	report = Status.evaluate(peer, local)
	check.call("installed disabled mod stays distinct from missing", report.rows[0].kind == "disabled")
	local.mods.user_a.requested = true
	check.call("queued enable needs restart", Status.evaluate(peer, local).rows[0].kind == "restart")
	check.call("restart-only differences do not repeat missing mod prompts", !Status.evaluate(peer, local).actionable
		and Status.prompt_key(1, 2, Status.evaluate(peer, local)).is_empty())
	local.mods.user_a.active = true
	local.mods.user_a.requested = false
	check.call("queued disable needs restart", Status.evaluate(peer, local).rows[0].kind == "restart")
	local = _local()
	local.mods.user_a.version = "1.1.0"
	report = Status.evaluate(peer, local)
	check.call("version differences preserve both declared versions", report.rows[0].kind == "version" and report.rows[0].version == "1.0.0" and report.rows[0].local_version == "1.1.0")
	local = _local()
	peer.caps = [_tag("user_a", "fedcba0987654321")]
	check.call("same version differing registered assets", Status.evaluate(peer, local).rows[0].kind == "content")
	peer.caps = []
	report = Status.evaluate(peer, local)
	check.call("absent signature stays unknown without prompt", report.state == "unknown" and report.rows[0].kind == "unknown" and Status.prompt_key(1, 2, report).is_empty())
	peer = _peer()
	local.signatures.clear()
	check.call("absent local signature stays unknown", Status.evaluate(peer, local).rows[0].kind == "unknown")
	local = _local()
	local.mods.user_a.imported = true
	local.mods.user_a.version = "0.0.0"
	check.call("imported unknown local version stays unknown", Status.evaluate(peer, local).rows[0].kind == "unknown")
	local = _local()
	peer.compatibility_metadata.versions.user_a = "0.0.0"
	check.call("unknown remote version stays unknown", Status.evaluate(peer, local).rows[0].kind == "unknown")
	peer.compatibility_metadata.versions.clear()
	check.call("absent remote version stays unknown", Status.evaluate(peer, local).rows[0].kind == "unknown")
	peer = _peer()
	peer.synced = false
	report = Status.evaluate(peer, local)
	check.call("pending handshake suppresses inventory and prompt", report.state == "waiting" and !report.complete and report.rows.is_empty() and Status.prompt_key(1, 2, report).is_empty())
	peer.synced = true
	peer.erase("compatibility_metadata")
	local.mods.clear()
	report = Status.evaluate(peer, local)
	check.call("older peer and first minimal handshake never prompt", report.state == "legacy" and !report.complete and Status.prompt_key(1, 2, report).is_empty())
	peer = _peer()
	for i in range(1, 64): peer.mods.append("user_%d" % i)
	report = Status.evaluate(peer, local)
	check.call("64 remote entries marks incomplete without prompt", report.state == "incomplete" and !report.complete and report.rows.size() == 64 and Status.prompt_key(1, 2, report).is_empty())
	peer = _peer()
	local = _local()
	for i in range(1, 64): local.mods["user_%d" % i] = {"active": true}
	report = Status.evaluate(peer, local)
	check.call("64 local active entries also marks incomplete", report.state == "incomplete" and !report.complete)
	local = _local()
	local.mods.user_extra = {"active": true}
	local.mods.user_disabled = {"active": false}
	report = Status.evaluate(peer, local)
	check.call("local extra mods informational without prompt", report.local_extras == ["user_extra"] and report.state == "differences" and !report.actionable and Status.prompt_key(1, 2, report).is_empty())
	var requirements := {"owners": {"owner_b": {"compatible": true, "reasons": []},
		"owner_a": {"compatible": false, "reasons": ["version required", "API required"]}}}
	local = _local()
	report = Status.evaluate(peer, local, requirements)
	check.call("explicit requirement failures are separate from advisory rows", report.state == "requirements" and report.rows[0].kind == "match" and report.requirements == [{"owner": "owner_a", "reasons": ["API required", "version required"]}] and report.actionable)
	var original: String = report.fingerprint
	requirements.owners.owner_a.reasons.reverse()
	check.call("reason order does not change fingerprint", Status.evaluate(peer, local, requirements).fingerprint == original)
	check.call("evaluation leaves caller reason order untouched", requirements.owners.owner_a.reasons == ["API required", "version required"])
	peer.mods.append("user_b")
	peer.compatibility_metadata.versions.user_b = "2.0"
	peer.caps.append(_tag("user_b"))
	local.mods.user_b = {"active": true, "requested": true, "version": "2.0"}
	local.signatures.user_b = _tag("user_b")
	original = Status.evaluate(peer, local, requirements).fingerprint
	peer.mods.reverse()
	peer.caps.reverse()
	peer.compatibility_metadata.versions = {"user_b": "2.0", "user_a": "1.0.0"}
	local.mods = {"user_b": local.mods.user_b, "user_a": local.mods.user_a}
	check.call("reordered inventories preserve fingerprint", Status.evaluate(peer, local, requirements).fingerprint == original)
	peer.mods.append("user_c")
	check.call("changed inventory changes fingerprint", Status.evaluate(peer, local, requirements).fingerprint != original)
	peer.mods = ["../escape", "[url]user_x", "user_a", "user_a"]
	report = Status.evaluate(peer, local)
	check.call("invalid and duplicate IDs never become rows", report.rows.size() == 1 and report.rows[0].id == "user_a")
	return checks
