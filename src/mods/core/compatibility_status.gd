extends RefCounted
## Advisory inventory comparison. A pack signature covers declared versions and
## registered assets. It cannot establish that script source is identical.

const Contract = preload("res://mods/core/network_contract.gd")
const LIMIT := 64

static func evaluate(peer: Dictionary, local: Dictionary, requirements: Dictionary = {}) -> Dictionary:
	var out := {"state": "waiting", "summary": "Waiting for a Relay handshake.", "complete": false,
		"rows": [], "local_extras": [], "requirements": [], "actionable": false, "fingerprint": ""}
	if !peer.get("synced", false):
		return out
	var metadata: Dictionary = peer.get("compatibility_metadata", {})
	var legacy: bool = bool(metadata.get("legacy", true))
	var remote: Array = peer.get("mods", [])
	var versions: Dictionary = metadata.get("versions", {})
	var installed: Dictionary = local.get("mods", {})
	var signatures: Dictionary = local.get("signatures", {})
	var caps: Array = peer.get("caps", [])
	var active := []
	for id in installed:
		if bool(installed[id].get("active", false)):
			active.append(str(id))
	active.sort()
	out.complete = !legacy and remote.size() < LIMIT and active.size() < LIMIT
	var ids := []
	for id in remote.slice(0, LIMIT):
		if id is String and Contract.valid_name(id) and !ids.has(id):
			ids.append(id)
	ids.sort()
	var signature_records := []
	var differences := 0
	var needs_review := false
	var unknown := 0
	for id: String in ids:
		var here: Dictionary = installed.get(id, {})
		var version := str(versions.get(id, ""))
		var local_version := str(here.get("version", ""))
		var kind := "missing"
		var tag := str(signatures.get(id, ""))
		var remote_tags := []
		var prefix := "pack8." + id.sha256_text().left(12) + "."
		for cap in caps.slice(0, LIMIT):
			if cap is String and cap.begins_with(prefix):
				remote_tags.append(cap)
		remote_tags.sort()
		signature_records.append([id, tag, remote_tags])
		if !here.is_empty():
			var enabled := bool(here.get("active", false))
			var requested := bool(here.get("requested", enabled))
			if enabled != requested:
				kind = "restart"
			elif !enabled:
				kind = "disabled"
			elif version in ["", "0.0.0"] or local_version in ["", "0.0.0"]:
				kind = "unknown"
			elif version != local_version:
				kind = "version"
			elif tag.is_empty() or remote_tags.is_empty():
				kind = "unknown"
			elif remote_tags.has(tag):
				kind = "match"
			else:
				kind = "content"
		out.rows.append({"id": id, "kind": kind, "version": version, "local_version": local_version})
		if kind == "unknown":
			unknown += 1
		elif kind != "match":
			differences += 1
			if kind != "restart": needs_review = true
	for id: String in active:
		if !ids.has(id):
			out.local_extras.append(id)
	var owners: Dictionary = requirements.get("owners", {})
	var owner_ids := owners.keys()
	owner_ids.sort()
	for owner in owner_ids:
		var report: Dictionary = owners[owner]
		if !bool(report.get("compatible", true)):
			var reasons: Array = report.get("reasons", []).duplicate()
			reasons.sort()
			out.requirements.append({"owner": str(owner), "reasons": reasons})
	out.actionable = needs_review or !out.requirements.is_empty()
	if legacy:
		out.state = "legacy"
		out.summary = "Version information is unavailable. Waiting for full Relay metadata, or this peer uses an older Relay."
	elif !out.complete:
		out.state = "incomplete"
		out.summary = "Inventory may be incomplete because a player reached the 64-mod limit."
	elif !out.requirements.is_empty():
		out.state = "requirements"
		out.summary = "A locally declared compatibility requirement is unmet by this peer."
	elif differences > 0 or !out.local_extras.is_empty():
		out.state = "differences"
		out.summary = "Mod differences found. Active mods can be client-only. Review them with your friend."
	elif unknown > 0:
		out.state = "unknown"
		out.summary = "Mod IDs match. Some versions or registered asset signatures are unavailable."
	else:
		out.state = "match"
		out.summary = "Declared versions and registered assets match. Script source is unverified."
	# Canonical arrays avoid notification changes caused by dictionary insertion order.
	out.fingerprint = JSON.stringify([out.state, out.complete, out.rows, out.local_extras,
		out.requirements, signature_records, int(metadata.get("api", 0)), int(local.get("api", 0))]).sha256_text()
	return out

static func prompt_key(lobby_id: int, peer_id: int, report: Dictionary) -> String:
	if lobby_id <= 0 or peer_id <= 0 or !report.get("complete", false) or !report.get("actionable", false):
		return ""
	var fingerprint := str(report.get("fingerprint", ""))
	if fingerprint.is_empty():
		return ""
	return "%d/%d/%s" % [lobby_id, peer_id, fingerprint]
