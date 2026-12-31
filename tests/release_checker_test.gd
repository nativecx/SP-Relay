extends RefCounted

const Checker = preload("res://mods/core/release_checker.gd")

static func run() -> Array:
	var checks := []
	var check := func(label, ok): checks.append({"name": label, "passed": ok})
	var node := Checker.new()
	var events := []
	node.changed.connect(func(): events.append(node.message))
	check.call("release checker starts idle", !node.checking and !node.update_available and node.message.is_empty())
	check.call("release check limits response, wait and redirects", node.max_redirects == 0 and node.timeout == 8.0 and node.body_size_limit == 262144)
	# Simulate the HTTPRequest signal without adding the node to a tree or making a request.
	var reply := func(text: String, code := 200, result := HTTPRequest.RESULT_SUCCESS):
		node.checking = true
		node.request_completed.emit(result, code, PackedStringArray(), text.to_utf8_buffer())
	var release := {"draft": false, "prerelease": false, "tag_name": "v1.0.10", "html_url": "https://example.invalid"}
	var newer := JSON.stringify(release)
	reply.call(newer)
	check.call("release notice uses only the stable version", node.update_available and !node.checking and events == ["SP Relay 1.0.10 is available."])
	for tag in [Checker.VERSION, "v1.0.0"]:
		release.tag_name = tag
		reply.call(JSON.stringify(release))
		check.call("no release upgrade for " + tag, !node.update_available and node.message.contains("up to date"))
	var invalid := ["{", "[]", "{}", newer + " ".repeat(node.body_size_limit)]
	for tag in ["v2.0", "v2.0.0-beta", "https://example.invalid", 123]:
		release.tag_name = tag
		invalid.append(JSON.stringify(release))
	release.tag_name = "v2.0.0"
	for field in ["draft", "prerelease"]:
		release[field] = true
		invalid.append(JSON.stringify(release))
		release[field] = false
	for i in invalid.size():
		reply.call(invalid[i])
		check.call("reject invalid or unstable release %d" % i, !node.update_available and node.message == Checker.FAILED)
	for status in [301, 403, 404, 429, 503]:
		reply.call(newer, status)
		check.call("reject release HTTP %d" % status, !node.update_available and node.message == Checker.FAILED)
	reply.call(newer, 200, HTTPRequest.RESULT_TIMEOUT)
	check.call("release timeout leaves checker idle", !node.checking and !node.update_available and node.message == Checker.FAILED)
	reply.call(newer)
	node.cancel_check()
	node.request_completed.emit(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), newer.to_utf8_buffer())
	check.call("cancel clears notice and ignores late completion", !node.checking and !node.update_available and node.message.is_empty())
	node.free()
	return checks
