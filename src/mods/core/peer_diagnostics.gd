extends RefCounted

var _signatures := {}
var _signatures_until := 0


func signatures(loader) -> Dictionary:
	# Match declared versions and registered pack contents. Existing fit capabilities retain priority.
	var now := Time.get_ticks_msec()
	if now < _signatures_until:
		return _signatures
	_signatures_until = now + 1000
	_signatures = {}
	var content := {}
	for mod in loader.mods:
		if loader.is_mod_enabled(mod.mod_id):
			content[mod.mod_id] = ["version=" + str(mod.mod_version)]
	for entries in [loader.get_registered_items(), loader.get_registered_characters(), loader.get_registered_emotes()]:
		for entry in entries:
			if content.has(entry.owner):
				content[entry.owner].append(str(entry.key) + "=" + str(entry.hash))
	for id in content:
		content[id].sort()
		_signatures[id] = "pack8." + str(id).sha256_text().left(12) + "." + JSON.stringify(content[id]).sha256_text().left(16)
	return _signatures


static func compare(peer: Dictionary, local: Dictionary) -> Dictionary:
	var out := {"match": [], "different": [], "missing": [], "unknown": [], "extra": []}
	if !peer.get("synced", false):
		return out
	var mods: Array = peer.get("mods", [])
	var caps: Array = peer.get("caps", [])
	var prefixes := {}
	for cap in caps:
		if str(cap).begins_with("pack8."):
			prefixes[str(cap).left(19)] = true
	for id in local:
		var tag: String = local[id]
		if !mods.has(id):
			if mods.size() >= 64:
				out.unknown.append(id)
			else:
				out.missing.append(id)
		elif caps.has(tag):
			out.match.append(id)
		elif prefixes.has(tag.left(19)):
			out.different.append(id)
		else:
			out.unknown.append(id)
	for id in mods:
		if !local.has(id):
			out.extra.append(id)
	return out
