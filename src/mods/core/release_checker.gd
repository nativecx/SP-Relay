extends HTTPRequest
## Explicit, metadata-only check. The caller controls consent and scheduling.

signal changed

const Versions = preload("res://mods/core/dependencies.gd")
const VERSION := preload("res://mods/core/build_info.gd").RELAY
const ENDPOINT := "https://api.github.com/repos/nativecx/SP-Relay/releases/latest"
const FAILED := "Could not check for updates. Try again later."

var message: String = ""
var update_available: bool = false
var checking: bool = false

func _init() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	timeout = 8.0
	body_size_limit = 256 * 1024
	max_redirects = 0
	request_completed.connect(_on_completed)

func check() -> void:
	if checking:
		return
	if !is_inside_tree() or request(ENDPOINT, ["Accept: application/vnd.github+json", "User-Agent: SP-Relay"]) != OK:
		_finish(FAILED)
		return
	checking = true
	update_available = false
	message = "Checking for updates..."
	changed.emit()

func cancel_check() -> void:
	if checking:
		cancel_request()
	_finish("")

func _finish(text: String, available := false) -> void:
	checking = false
	message = text
	update_available = available
	changed.emit()

func _on_completed(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if !checking:
		return
	if result != RESULT_SUCCESS or code != 200 or body.size() > body_size_limit:
		_finish(FAILED)
		return
	var latest := _stable_version(body)
	if latest.is_empty():
		_finish(FAILED)
	elif Versions.version_satisfies(latest, ">" + VERSION):
		_finish("SP Relay %s is available." % latest, true)
	else:
		_finish("SP Relay %s is up to date." % VERSION)

static func _stable_version(body: PackedByteArray) -> String:
	var json := JSON.new()
	if json.parse(body.get_string_from_utf8()) != OK or !(json.data is Dictionary):
		return ""
	var release: Dictionary = json.data
	if !is_same(release.get("draft"), false) or !is_same(release.get("prerelease"), false):
		return ""
	var tag = release.get("tag_name")
	if !(tag is String):
		return ""
	var version := Versions.parse_version(tag)
	if version.is_empty() or version.precision != 3 or !version.pre.is_empty():
		return ""
	# Display only the parsed numbers. Ignore release text, links and assets.
	return "%d.%d.%d" % version.parts
