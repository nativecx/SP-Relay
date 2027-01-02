extends Node
## ModNet — mod-sync core for Standard Procedures (autoload /root/ModNet).
##
## Protocol "SPM1" v1 over SteamNetworkingMessages channel 7 (the base game only
## touches channels 0..3, so vanilla clients never read or react to these packets).
## Security-hardened per the 2026-12 security review (F-01..F-20):
##  - only lobby-verified AND lobby-member ids are ever processed or addressed (max 32)
##  - identity/membership/rate checks run BEFORE Variant decoding; per-peer inbound budgets
##  - canonical res:// path validation (no .., \, ::, control chars; prefix + extension allowlists)
##  - objects are host- or owner-gated, per-peer capped and rate limited; levels/ prefix dropped
##  - strict envelope types, finite-only numeric values, node-visit budget on nested data
##  - strict `mid` (positive int) + O(1) FIFO dedupe with namespaced keys, after auth/validation
##  - cooldown on sync transitions/bye abuse, snap_request + relay + command rate limits
##  - fail-closed owner checks, ownership locks and unregister_owner() cleanup
##  - gameplay resources remain local, explicitly consented ZIP bytes stay quarantined
##  - every refusal / warning is mirrored to the ModLoader debug console (NET / NET-WARN)

signal peer_synced(peer_id: int, info: Dictionary)
signal peer_lost(peer_id: int)
signal command_received(cmd: String, args: Dictionary, sender: int)
signal command_rejected(cmd: String, sender: int, reason: String)
signal snapshot_received(data: Dictionary)
signal visual_event_received(kind: String, position: Vector3, params: Dictionary)
signal map_event_received(event_name: String, params: Dictionary)
signal audio_event(event_id: String, action: String)
signal item_skipped(item_key: String, origin: int, reason: String)

const PROTO_MAGIC: String = "SPM1"
const PROTO_VERSION: int = 1
const MOD_CHANNEL: int = 7
const ModItems: GDScript = preload("res://mods/mod_items.gd")
const ModCharacters: GDScript = preload("res://mods/mod_characters.gd")
const ModEmotes: GDScript = preload("res://mods/mod_emotes.gd")
const NetworkContract: GDScript = preload("res://mods/core/network_contract.gd")
const MAX_PACKET_BYTES: int = 65536
const HI_RETRY_INTERVAL: float = 2.0
const HI_FAST_ATTEMPTS: int = 3
const HI_MAX_TOTAL_ATTEMPTS: int = 8
const HI_VANILLA_BACKOFF: float = 20.0
const ACK_RATE_LIMIT: float = 1.5
const SYNC_TRANSITION_COOLDOWN: float = 2.0
const SNAP_RATE_LIMIT: float = 5.0
const MAX_SEEN_MIDS: int = 512
const MAX_AUDIO_EVENTS: int = 32
const MAX_SYNC_OBJECTS: int = 128
const MAX_OBJECTS_PER_PEER: int = 32
const MAX_SAFE_DEPTH: int = 6
const MAX_SAFE_ITEMS: int = 128
const MAX_SAFE_VISITS: int = 1024
const MAX_STRING_LEN: int = 4096
const MAX_SNAPSHOT_BYTES: int = 65536
const MAX_MEMBERS: int = 32
const MAX_HELLO_ENTRIES: int = 64
const MAX_INBOUND_MSGS_PER_SEC: int = 256
const MAX_INBOUND_BYTES_PER_SEC: int = 262144
const MAX_RELAY_BYTES_PER_SEC: int = 65536
const MAX_CMD_PER_SEC: int = 40
const MAX_OBJECT_CREATES_PER_SEC: int = 8
const MAX_REJECT_EMITS_PER_SEC: int = 5
const MAX_AUDIO_VOLUME_DB_REMOTE: float = 6.0
const MAX_AUDIO_VOLUME_DB_LOCAL: float = 6.0

## Path allowlists (all end with "/"; checked after canonicalisation).
const SAFE_AUDIO_PREFIXES: Array[String] = ["res://assets/", "res://mods/"]
const SAFE_AUDIO_EXTS: Array[String] = ["ogg", "wav", "mp3"]
const SAFE_SCENE_EXTS: Array[String] = ["tscn", "scn"]
var spawn_scene_prefixes: Array[String] = ["res://objects/items/misc/", "res://mods/", "res://assets/"]
const CORE_CAPS: Array[String] = ["core.sync.v1", "core.audio", "core.visual", "core.objects", "core.snapshot", "core.commands"]

var _peers: Dictionary = {}            # peer_id -> state dict
var _seq: int = 0
var _seen_set: Dictionary = {}         # dedupe key -> true
var _seen_order: Array = []            # FIFO of dedupe keys (O(1) eviction)
var _time: float = 0.0
var _cap_signature: int = 0
var _had_session: bool = false
var _last_lobby_id: int = 0
var _last_host_id: int = 0
var _rejected_commands: int = 0
var _compatibility_requirements: Dictionary = {}
var _network_usage: Dictionary = {}
var _mod_file_handler: Callable = Callable()
const MOD_FILES_CAP := "core.modfiles.v1"

var _commands: Dictionary = {}          # cmd -> {"handler": Callable, "owner": String}
var _channels: Dictionary = {}          # custom pkt chan -> {"handler": Callable(args payload, origin), "owner": String}
var _snapshot_providers: Dictionary = {}  # key -> {"provider": Callable, "owner": String}
var _snapshot_consumers: Dictionary = {}  # key -> Array[{"consumer": Callable, "owner": String}]
var _audio_events: Dictionary = {}      # event_id -> {"node": Node, "spatial": bool, "owner": int}
var _synced_objects: Dictionary = {}    # object_id -> {"node": Node3D, "owner": int}

# rate limiting / cooldown tables (cleared on session reset)
var _inbound_msgs: Dictionary = {}
var _inbound_bytes: Dictionary = {}
var _relay_window: Dictionary = {}
var _cmd_window: Dictionary = {}
var _object_window: Dictionary = {}
var _peer_cooldowns: Dictionary = {}    # peer_id -> {"sync": float, "snap_req": float}
var _reject_emit_last: float = -100.0
var _reject_suppressed: int = 0

var _object_root: Node3D = null
var _audio_root: Node = null

# test / loopback transport (two ModNet instances wired in-process)
var _test_mode: bool = false
var test_net_self_id: int = 0
var test_net_host: bool = false
var test_net_host_id: int = 0
var test_net_verified: Array = []
var test_net_inbox: Array = []
var test_net_route: Callable = Callable()

var _log_last: Dictionary = {}   # throttle key -> last Time.get_ticks_msec()


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_object_root = Node3D.new()
	_object_root.name = "SyncedObjects"
	add_child(_object_root)
	_audio_root = Node.new()
	_audio_root.name = "SyncedAudio"
	add_child(_audio_root)


# ================================================================ activity feed

func _note(cat: String, text: String) -> void:
	## Mirrors a ModNet activity line into the ModLoader debug console feed (no stdout print).
	if ModLoader != null and ModLoader.has_method("log_activity"):
		ModLoader.log_activity(cat, "[ModNet] " + text, false)

func _warn(text: String) -> void:
	## push_warning + a NET-WARN line in the debug console.
	push_warning("[ModNet] " + text)
	_note("NET-WARN", text)

func _log_throttled(key: String, text: String, interval_ms: int = 1000) -> bool:
	## At most one NET line per key per interval (packet / stream traffic).
	var now: int = Time.get_ticks_msec()
	if _log_last.has(key) and now - int(_log_last[key]) < interval_ms:
		return false
	_log_last[key] = now
	_note("NET", text)
	return true

func _warn_throttled(key: String, text: String, interval_ms: int = 5000) -> void:
	## At most one NET-WARN line per key per interval (repeated skip notices).
	var now: int = Time.get_ticks_msec()
	if _log_last.has(key) and now - int(_log_last[key]) < interval_ms:
		return
	_log_last[key] = now
	_note("NET-WARN", text)


# ================================================================ test transport

func _test_allowed() -> bool:
	return OS.is_debug_build() or OS.get_cmdline_user_args().has("--mod-selftest")

func begin_test(self_id: int, is_host: bool, verified: Array, host_id: int = 0) -> bool:
	## Loopback transport for tests/tools. Refused outside debug builds / selftest runs.
	if !_test_allowed():
		_warn("begin_test refused outside debug/selftest")
		return false
	if _had_session:
		_warn("begin_test refused while a real session is active")
		return false
	_cleanup_session()
	_test_mode = true
	test_net_self_id = self_id
	test_net_host = is_host
	test_net_host_id = host_id if host_id != 0 else (self_id if is_host else 0)
	test_net_verified = verified.duplicate()
	test_net_inbox.clear()
	_peers.clear()
	_seen_set.clear()
	_seen_order.clear()
	_peer_cooldowns.clear()
	_inbound_msgs.clear()
	_inbound_bytes.clear()
	_relay_window.clear()
	_cmd_window.clear()
	_object_window.clear()
	_cap_signature = 0
	_had_session = false
	_last_lobby_id = 0
	_last_host_id = 0
	_log_last.clear()
	_note("TEST", "loopback test mode on: self=%d host=%s verified=%s" % [self_id, str(is_host), str(verified)])
	return true

func end_test() -> void:
	_cleanup_session()
	_test_mode = false
	test_net_self_id = 0
	test_net_host = false
	test_net_host_id = 0
	test_net_verified.clear()
	test_net_inbox.clear()
	test_net_route = Callable()
	_peers.clear()
	_seen_set.clear()
	_seen_order.clear()
	_peer_cooldowns.clear()
	_inbound_msgs.clear()
	_inbound_bytes.clear()
	_relay_window.clear()
	_cmd_window.clear()
	_object_window.clear()
	_cap_signature = 0
	_had_session = false
	_last_lobby_id = 0
	_last_host_id = 0
	_log_last.clear()
	_note("TEST", "loopback test mode off")


# ================================================================ transport + envelope

static func encode_message(msg: Dictionary) -> PackedByteArray:
	return var_to_bytes(msg)

func _send_raw(peer_id: int, bytes: PackedByteArray, reliable: bool = true) -> void:
	if _test_mode:
		if test_net_route.is_valid():
			test_net_route.call(peer_id, bytes)
		return
	if peer_id <= 0 or !_members().has(peer_id):
		return
	var send_type: int = Steam.NETWORKING_SEND_RELIABLE if reliable else Steam.NETWORKING_SEND_UNRELIABLE_NO_DELAY
	Steam.sendMessageToUser(peer_id, bytes, send_type | Steam.NETWORKING_SEND_AUTORESTART_BROKEN_SESSION, MOD_CHANNEL)

func _count_network(owner: String, direction: String, byte_count: int) -> void:
	var key: String = owner if !owner.is_empty() else "core"
	if !_network_usage.has(key):
		if _network_usage.size() >= 256:
			key = "other"
		if !_network_usage.has(key):
			_network_usage[key] = {"sent_messages": 0, "sent_bytes": 0, "received_messages": 0, "received_bytes": 0}
	var row: Dictionary = _network_usage[key]
	row[direction + "_messages"] = int(row.get(direction + "_messages", 0)) + 1
	row[direction + "_bytes"] = int(row.get(direction + "_bytes", 0)) + maxi(0, byte_count)

func get_network_usage(owner: String = "") -> Dictionary:
	return _network_usage.get(owner, {}).duplicate(true) if !owner.is_empty() else _network_usage.duplicate(true)

func reset_network_usage(owner: String = "") -> void:
	if owner.is_empty():
		_network_usage.clear()
	else:
		_network_usage.erase(owner)

func _packet_owner(msg: Dictionary) -> String:
	var kind: String = str(msg.get("t", ""))
	if kind == "cmd":
		return str(_commands.get(str(msg.get("cmd", "")), {}).get("owner", ""))
	if kind != "pkt":
		return ""
	var channel: String = str(msg.get("chan", ""))
	if _channels.has(channel):
		return str(_channels[channel].get("owner", ""))
	var body = msg.get("payload", {})
	if !(body is Dictionary):
		return ""
	var key: String = str(body.get("key", body.get("mi", "")))
	if key.contains(":"):
		return key.get_slice(":", 0)
	return ""

func _poll_raw() -> Array:
	if _test_mode:
		var out: Array = test_net_inbox.duplicate()
		test_net_inbox.clear()
		return out
	return Steam.receiveMessagesOnChannel(MOD_CHANNEL, 64)

func _next_mid() -> int:
	_seq += 1
	return _seq

func _send_env(peer_id: int, msg: Dictionary, reliable: bool = true) -> bool:
	if peer_id <= 0 or peer_id == _self_id() or !_members().has(peer_id):
		return false
	if str(msg.get("t", "")) in ["pkt", "cmd", "snap", "snap_request"]:
		if !bool(_peers.get(peer_id, {}).get("synced", false)) or !_peer_contract_allows(peer_id, _packet_owner(msg)):
			return false
	msg["p"] = PROTO_MAGIC
	msg["v"] = PROTO_VERSION
	var bytes: PackedByteArray = encode_message(msg)
	if bytes.size() > MAX_PACKET_BYTES:
		_warn("packet too large (%d bytes) — dropped." % bytes.size())
		return false
	_send_raw(peer_id, bytes, reliable)
	_count_network(_packet_owner(msg), "sent", bytes.size())
	return true

func _broadcast_env(peers: Array, msg: Dictionary, keep_mid: bool = false, reliable: bool = true) -> int:
	## Sends the envelope to several peers (fresh mid unless keep_mid and mid already set).
	var sent: int = 0
	for pid in peers:
		var m: Dictionary = msg.duplicate(true)
		if !(keep_mid and m.has("mid") and m.get("mid") is int):
			m["mid"] = _next_mid()
		if _send_env(int(pid), m, reliable):
			sent += 1
	return sent

func _is_duplicate(kind: String, identity: int, origin: int, chan: String, mid: int) -> bool:
	## O(1) FIFO dedupe. Call only AFTER auth + validation.
	var key: String = "%s|%d|%d|%s|%d" % [kind, identity, origin, chan, mid]
	if _seen_set.has(key):
		return true
	_seen_set[key] = true
	_seen_order.append(key)
	while _seen_order.size() > MAX_SEEN_MIDS:
		var old = _seen_order.pop_front()
		_seen_set.erase(old)
	return false

func _allow_window(table: Dictionary, key, cost: float, limit: float, window: float = 1.0) -> bool:
	## Sliding 1 s style budget: table[key] = [window_start, used].
	var now: float = _time
	var entry: Array = table.get(key, [now, 0.0])
	if now - float(entry[0]) >= window:
		entry = [now, 0.0]
	if float(entry[1]) + cost > limit:
		table[key] = entry
		return false
	entry[1] = float(entry[1]) + cost
	table[key] = entry
	return true


# ================================================================ session state

func _self_id() -> int:
	return test_net_self_id if _test_mode else Network.steam_id

func _raw_host_id() -> int:
	if _test_mode:
		if test_net_host_id != 0:
			return test_net_host_id
		return test_net_self_id if test_net_host else 0
	return Network.get_host_member_id()

func _host_id() -> int:
	return _raw_host_id()

func _is_local_host() -> bool:
	var h: int = _host_id()
	return h != 0 and h == _self_id()

func _members() -> Array:
	## Verified members intersected with the real Steam lobby roster (F-03).
	if _test_mode:
		var tout: Array = []
		var tseen: Dictionary = {}
		for m in test_net_verified:
			if !(m is int) or int(m) <= 0 or tseen.has(int(m)):
				continue
			tseen[int(m)] = true
			tout.append(int(m))
			if tout.size() >= MAX_MEMBERS:
				break
		return tout
	var out: Array = []
	var seen: Dictionary = {}
	for m in Network.lobby_verified_members:
		if !(m is int) or int(m) <= 0 or seen.has(int(m)):
			continue
		if !Network.lobby_members.has(m):
			continue
		seen[int(m)] = true
		out.append(int(m))
		if out.size() >= MAX_MEMBERS:
			break
	return out

func _lobby_active() -> bool:
	if _test_mode:
		return _members().size() >= 2
	return Network.lobby_id != 0 and !Network.is_offline_lobby and _members().size() >= 2

func _retry_interval() -> float:
	return 0.05 if _test_mode else HI_RETRY_INTERVAL

func _vanilla_backoff() -> float:
	return 0.3 if _test_mode else HI_VANILLA_BACKOFF

func _ack_limit() -> float:
	return 0.02 if _test_mode else ACK_RATE_LIMIT

func _sync_cooldown() -> float:
	return 0.03 if _test_mode else SYNC_TRANSITION_COOLDOWN

func _snap_rate_limit() -> float:
	return 0.2 if _test_mode else SNAP_RATE_LIMIT

func _advertised_mods() -> Array:
	var out: Array = []
	if ModLoader != null:
		for mod in ModLoader.mods:
			if ModLoader.is_mod_enabled(mod.mod_id):
				out.append(str(mod.mod_id).left(96))
	out.sort()
	if out.size() > MAX_HELLO_ENTRIES:
		out.resize(MAX_HELLO_ENTRIES)
	return out

func can_use_character_fit(cap: String, owner: String) -> bool:
	if !_had_session or _last_lobby_id != Network.lobby_id or _last_host_id != Network.lobby_host_id or !_lobby_active(): return false
	if Steam.getLobbyData(Network.lobby_id, "key") != "SP_modded": return false
	return _fit_agreement(cap,owner,Network.lobby_members,Network.lobby_verified_members,Network.steam_id,Network.lobby_host_id,_peers)

func _fit_agreement(cap: String, owner: String, roster: Array, verified: Array, me: int, host: int, peers: Dictionary) -> bool:
	if host <= 0 or !roster.has(host) or !roster.has(me) or roster.size() != verified.size(): return false
	for pid in roster:
		if !verified.has(pid): return false
		if pid == me: continue
		var info: Dictionary = peers.get(pid,{})
		if !info.get("synced",false) or !info.get("mods",[]).has(owner) or !info.get("negotiated",[]).has(cap): return false
	return true

func _local_caps() -> Array:
	var caps: Array = CORE_CAPS.duplicate()
	if _mod_file_handler.is_valid(): caps.append(MOD_FILES_CAP)
	caps.append_array(ModCharacters.fit_caps())
	if ModLoader != null:
		for mod in ModLoader.mods:
			if !ModLoader.is_mod_enabled(mod.mod_id):
				continue
			var mcap = mod.get("net_capabilities")
			if mcap is Array:
				for c in mcap:
					var cs: String = str(c).left(64)
					if !cs.is_empty() and !caps.has(cs):
						caps.append(cs)
	# Use only unused hello slots. Keep the existing owner and fit negotiation intact.
	if ModLoader != null and caps.size() < MAX_HELLO_ENTRIES:
		for tag in ModLoader._peer_diagnostics.signatures(ModLoader).values():
			if caps.size() >= MAX_HELLO_ENTRIES:
				break
			if !caps.has(tag):
				caps.append(tag)
	caps.sort()
	if caps.size() > MAX_HELLO_ENTRIES:
		caps.resize(MAX_HELLO_ENTRIES)
	return caps

func _signature(caps: Array, mods: Array) -> int:
	return hash([caps, mods, _local_contract_metadata(mods)])

func get_synced_peers() -> Array:
	var out: Array = []
	for pid in _peers.keys():
		if bool(_peers[pid].get("synced", false)):
			out.append(int(pid))
	out.sort()
	return out

func peer_has_mod(peer_id: int, mod_id: String) -> bool:
	## True when a synced peer advertised `mod_id` as an enabled mod in its hello.
	var peer = _peers.get(int(peer_id))
	if !(peer is Dictionary) or !bool(peer.get("synced", false)):
		return false
	var mods = peer.get("mods", [])
	return mods is Array and mods.has(str(mod_id)) and _peer_contract_allows(peer_id, mod_id)

func get_owner_peers(owner: String) -> Array:
	## Synced peers (self excluded) that run the mod `owner`. Mod item RPCs are routed
	## only to these peers, so vanilla / packless clients never receive them.
	var out: Array = []
	if owner.is_empty():
		return out
	for pid in _peers.keys():
		var peer = _peers[pid]
		if !(peer is Dictionary) or !bool(peer.get("synced", false)):
			continue
		if int(pid) == _self_id():
			continue
		var mods = peer.get("mods", [])
		if mods is Array and mods.has(owner) and _peer_contract_allows(int(pid), owner):
			out.append(int(pid))
	out.sort()
	return out

func get_peer_info(peer_id: int) -> Dictionary:
	return _peers.get(peer_id, {}).duplicate(true)

func get_peer_list() -> Array:
	## Diagnostics: every known peer (synced and pending) with caps/mods/negotiated.
	var out: Array = []
	for pid in _peers.keys():
		var info: Dictionary = _peers[pid].duplicate(true)
		info["id"] = int(pid)
		out.append(info)
	out.sort_custom(func(a, b): return int(a.get("id", 0)) < int(b.get("id", 0)))
	return out

func get_local_caps() -> Array:
	return _local_caps()

func register_compatibility_requirements(owner: String, requirements: Dictionary) -> Dictionary:
	if !NetworkContract.valid_name(owner) or (!_test_mode and !_owner_active(owner)):
		return {"ok": false, "error": "enabled owner id required"}
	if !_compatibility_requirements.has(owner) and _compatibility_requirements.size() >= MAX_HELLO_ENTRIES:
		return {"ok": false, "error": "compatibility owner limit"}
	var result: Dictionary = NetworkContract.normalize(requirements)
	if result.get("ok", false):
		_compatibility_requirements[owner] = result["requirements"].duplicate(true)
	return result

func unregister_compatibility_requirements(owner: String) -> void:
	_compatibility_requirements.erase(owner)

func _local_contract_metadata(mods: Array) -> Dictionary:
	var versions: Dictionary = {}
	var api: int = 0
	if ModLoader != null:
		api = int(ModLoader.get_api_version())
		for mod in ModLoader.mods:
			if mods.has(str(mod.mod_id)):
				versions[str(mod.mod_id)] = str(mod.mod_version).left(96)
	return {"api": api, "versions": versions}

func _contract_version_satisfies(version: String, version_range: String) -> bool:
	return preload("res://mods/core/dependencies.gd").version_satisfies(version, version_range)

func get_compatibility_report(peer_id: int, owner: String = "") -> Dictionary:
	var peer: Dictionary = _peers.get(peer_id, {})
	var synced: bool = bool(peer.get("synced", false))
	var metadata: Dictionary = peer.get("compatibility_metadata", {"legacy": true, "api": 0, "versions": {}})
	var rows: Dictionary = {}
	var compatible: bool = synced
	var owners: Array = [owner] if !owner.is_empty() else _compatibility_requirements.keys()
	owners.sort()
	for mod_id in owners:
		var report: Dictionary = NetworkContract.evaluate(_compatibility_requirements.get(mod_id, {}), peer.get("mods", []), peer.get("caps", []), metadata, _contract_version_satisfies)
		if !synced:
			report["compatible"] = false
			report["reasons"].push_front("peer has no active ModNet handshake")
		compatible = compatible and bool(report["compatible"])
		rows[mod_id] = report
	return {"peer_id": peer_id, "synced": synced, "compatible": compatible, "legacy": metadata.get("legacy", true), "api": metadata.get("api", 0), "versions": metadata.get("versions", {}).duplicate(true), "owners": rows}

func _peer_contract_allows(peer_id: int, owner: String = "") -> bool:
	if !_compatibility_requirements.has(owner):
		return true
	return bool(get_compatibility_report(peer_id, owner).get("compatible", false))


# ================================================================ main loop

func _process(delta: float) -> void:
	_time += delta
	var active: bool = _lobby_active()
	if !active:
		if _had_session or !_peers.is_empty():
			_reset_session(true)
		return
	# direct lobby / host change: tear the old session down cleanly (F-17)
	var lobby_id: int = 0 if _test_mode else Network.lobby_id
	var host_id: int = _host_id()
	if _had_session and (lobby_id != _last_lobby_id or host_id != _last_host_id):
		_reset_session(true)
	_last_lobby_id = lobby_id
	_last_host_id = host_id
	if !_had_session:
		_log_last.clear()
		_note("NET", "session start: lobby %d, host %d, %d member(s), local is %s" % [lobby_id, host_id, _members().size(), "host" if _is_local_host() else "client"])
	_had_session = true
	# poll channel 7 — identity/membership/rate checks BEFORE Variant decoding (F-04)
	var messages: Array = _poll_raw()
	for message in messages:
		if !(message is Dictionary) or message.is_empty():
			continue
		var raw_id = message.get("identity", 0)
		if !(raw_id is int) or int(raw_id) <= 0 or int(raw_id) == _self_id():
			continue
		var identity: int = int(raw_id)
		if !_members().has(identity):
			continue
		var payload = message.get("payload", null)
		if !(payload is PackedByteArray) or payload.size() > MAX_PACKET_BYTES:
			continue
		if !_allow_window(_inbound_msgs, identity, 1.0, MAX_INBOUND_MSGS_PER_SEC):
			continue
		if !_allow_window(_inbound_bytes, identity, float(payload.size() + 64), MAX_INBOUND_BYTES_PER_SEC):
			continue
		var msg = bytes_to_var(payload)
		if !(msg is Dictionary):
			continue
		_handle_message(identity, msg)
	# prune peers that left
	var members: Array = _members()
	for pid in _peers.keys():
		if !members.has(pid):
			_drop_peer(int(pid))
	# handshake for un-synced peers (bounded attempts) + capability renegotiation
	var mods: Array = _advertised_mods()
	var caps: Array = _local_caps()
	var sig: int = _signature(caps, mods)
	var caps_changed: bool = sig != _cap_signature
	if caps_changed:
		if _cap_signature != 0:
			_note("NET", "mod set / caps changed (%d caps, %d mods) -> re-announcing" % [caps.size(), mods.size()])
		_cap_signature = sig
	for member in members:
		var pid: int = int(member)
		if pid == _self_id():
			continue
		var peer: Dictionary = _ensure_peer(pid)
		if !bool(peer.synced):
			if int(peer.hi_attempts) >= HI_MAX_TOTAL_ATTEMPTS:
				continue
			var interval: float = _retry_interval() if int(peer.hi_attempts) < HI_FAST_ATTEMPTS else _vanilla_backoff()
			if _time - float(peer.last_hi) >= interval:
				peer.last_hi = _time
				peer.hi_attempts = int(peer.hi_attempts) + 1
				var probe_caps: Array = ["core.sync.v1"] if int(peer.hi_attempts) <= HI_FAST_ATTEMPTS else caps
				var probe_mods: Array = [] if int(peer.hi_attempts) <= HI_FAST_ATTEMPTS else mods
				_send_hello(pid, "hi", probe_mods, probe_caps)
		elif caps_changed:
			_send_hello(pid, "hi", mods, caps)

func _send_hello(peer_id: int, kind: String, mods: Array, caps: Array) -> void:
	_log_throttled("hi_%d_%s" % [peer_id, kind], "handshake %s -> peer %d" % [kind, peer_id], 2000)
	var envelope: Dictionary = {"t": kind, "mid": _next_mid(), "mods": mods, "caps": caps}
	# Keep the first probes minimal. Metadata is sent only after the peer proves
	# support for ModNet, using the existing separate Steam message channel.
	if bool(_peers.get(peer_id, {}).get("synced", false)):
		envelope["compatibility"] = _local_contract_metadata(mods)
	_send_env(peer_id, envelope)

func _ensure_peer(peer_id: int) -> Dictionary:
	if !_peers.has(peer_id):
		_peers[peer_id] = {
			"synced": false,
			"caps": [],
			"mods": [],
			"negotiated": [],
			"first_seen": _time,
			"last_hi": -100.0,
			"last_ack": -100.0,
			"last_sync_change": -1000.0,
			"hi_attempts": 0,
			"protocol": "",
		}
	return _peers[peer_id]

func _cooldowns_for(peer_id: int) -> Dictionary:
	if !_peer_cooldowns.has(peer_id):
		_peer_cooldowns[peer_id] = {"sync": -1000.0, "snap_req": -1000.0}
	return _peer_cooldowns[peer_id]

func _drop_peer(peer_id: int) -> void:
	ModCharacters.on_peer_lost(peer_id)
	ModEmotes.on_peer_lost(peer_id)
	## Only called when a peer leaves _members() — bye keeps the peer state (F-05).
	if _peers.has(peer_id):
		var was_synced: bool = bool(_peers[peer_id].get("synced", false))
		_peers.erase(peer_id)
		_note("NET", "peer %d left (%s)" % [peer_id, "was synced" if was_synced else "not synced"])
		_peer_cooldowns.erase(peer_id)
		_inbound_msgs.erase(peer_id)
		_inbound_bytes.erase(peer_id)
		if was_synced:
			peer_lost.emit(peer_id)
			if ModLoader != null:
				ModLoader.publish("modnet.peer_lost", {"peer_id": peer_id})

func _reset_session(emit_lost: bool) -> void:
	if _had_session or !_peers.is_empty():
		_note("NET", "session reset (%d peer(s))" % _peers.size())
		_log_last.clear()
	if emit_lost:
		for pid in _peers.keys():
			if bool(_peers[pid].get("synced", false)):
				ModCharacters.on_peer_lost(int(pid))
				ModEmotes.on_peer_lost(int(pid))
				peer_lost.emit(int(pid))
				if ModLoader != null:
					ModLoader.publish("modnet.peer_lost", {"peer_id": int(pid)})
	_cleanup_session()
	_peers.clear()
	_seen_set.clear()
	_seen_order.clear()
	_peer_cooldowns.clear()
	_inbound_msgs.clear()
	_inbound_bytes.clear()
	_relay_window.clear()
	_cmd_window.clear()
	_object_window.clear()
	_had_session = false

func _cleanup_session() -> void:
	for id in _audio_events.keys():
		var entry: Dictionary = _audio_events[id]
		var node = entry.get("node")
		if node != null and is_instance_valid(node):
			if node.get_parent() != null:
				node.get_parent().remove_child(node)
			node.queue_free()
	_audio_events.clear()
	for id in _synced_objects.keys():
		var entry2 = _synced_objects[id]
		var obj = entry2.get("node") if entry2 is Dictionary else entry2
		if obj != null and is_instance_valid(obj):
			if obj.get_parent() != null:
				obj.get_parent().remove_child(obj)
			obj.queue_free()
	_synced_objects.clear()


# ================================================================ message handling

func _valid_envelope(msg: Dictionary) -> bool:
	if !(msg.get("p") is String) or str(msg.get("p")) != PROTO_MAGIC:
		return false
	if !(msg.get("v") is int) or int(msg.get("v")) != PROTO_VERSION:
		return false
	if !(msg.get("t") is String):
		return false
	return str(msg.get("t")) in ["hi", "ack", "pkt", "cmd", "snap_request", "snap", "bye"]

func _handle_message(identity: int, msg: Dictionary) -> void:
	if !_valid_envelope(msg):
		return
	if !_members().has(identity):
		return
	var mtype: String = str(msg.get("t"))
	var peer: Dictionary = _ensure_peer(identity)
	match mtype:
		"hi":
			_apply_hello(identity, peer, msg, "hi")
			if _time - float(peer.last_ack) >= _ack_limit():
				peer.last_ack = _time
				_send_hello(identity, "ack", _advertised_mods(), _local_caps())
		"ack":
			_apply_hello(identity, peer, msg, "ack")
		"bye":
			if bool(peer.synced):
				_note("NET", "peer %d signed off (bye)" % identity)
				peer.synced = false
				peer.last_sync_change = _time
				ModCharacters.on_peer_lost(identity)
				ModEmotes.on_peer_lost(identity)
				peer_lost.emit(identity)
				if ModLoader != null:
					ModLoader.publish("modnet.peer_lost", {"peer_id": identity})
		"pkt":
			_handle_pkt(identity, msg)
		"cmd":
			_handle_command(identity, msg)
		"snap_request":
			if !_is_local_host() or !bool(peer.synced):
				return
			var mid = msg.get("mid", 0)
			if !(mid is int) or int(mid) <= 0:
				return
			if _is_duplicate("snapreq", identity, identity, "", int(mid)):
				return
			var cd: Dictionary = _cooldowns_for(identity)
			if _time - float(cd.snap_req) < _snap_rate_limit():
				return
			cd.snap_req = _time
			send_snapshot_to(identity)
		"snap":
			_handle_snapshot(identity, msg)

func _apply_hello(identity: int, peer: Dictionary, msg: Dictionary, kind: String) -> void:
	var their_mods = msg.get("mods", [])
	var their_caps = msg.get("caps", [])
	if !(their_mods is Array) or !(their_caps is Array):
		return
	var caps: Array = []
	var cap_set: Dictionary = {}
	for c in their_caps:
		if caps.size() >= MAX_HELLO_ENTRIES:
			break
		if !(c is String) or str(c).length() > 64 or !_is_safe_name(str(c)):
			continue
		var cs: String = str(c)
		if cap_set.has(cs):
			continue
		cap_set[cs] = true
		caps.append(cs)
	var mods: Array = []
	for m in their_mods:
		if mods.size() >= MAX_HELLO_ENTRIES:
			break
		if !(m is String) or str(m).length() > 96 or !_is_safe_name(str(m)):
			continue
		mods.append(str(m))
	var contract_metadata: Dictionary = NetworkContract.metadata(msg.get("compatibility"), mods)
	if !contract_metadata.get("ok", false):
		_warn_throttled("contract_%d" % identity, "peer %d sent malformed compatibility metadata" % identity)
		return
	var previous_mods: Array = peer.get("mods", [])
	var changed: bool = previous_mods != mods or peer.get("caps",[]) != caps or peer.get("compatibility_metadata", {}) != contract_metadata
	# A minimal probe can establish sync before the peer advertises its packs and versions.
	var previously_blocked := {}
	if changed and peer.synced:
		for owner in _compatibility_requirements:
			if !_peer_contract_allows(identity, owner):
				previously_blocked[owner] = true
	peer["caps"] = caps
	peer["mods"] = mods
	peer["compatibility_metadata"] = contract_metadata
	peer["protocol"] = "%s/%d" % [PROTO_MAGIC, PROTO_VERSION]
	var local_caps: Array = _local_caps()
	var negotiated: Array = []
	for c in local_caps:
		if cap_set.has(str(c)):
			negotiated.append(c)
	var now_synced: bool = negotiated.has("core.sync.v1")
	var was_synced: bool = bool(peer.synced)
	peer["negotiated"] = negotiated
	# sync transitions are cooldown-gated (bye/hi churn protection, F-05)
	if now_synced != was_synced:
		if _time - float(peer.last_sync_change) < _sync_cooldown():
			now_synced = was_synced
		else:
			peer.last_sync_change = _time
	peer["synced"] = now_synced
	if now_synced and !was_synced:
		if kind == "ack":
			# Complete the optional metadata exchange with peers that replied to a probe.
			_send_hello(identity, "hi", _advertised_mods(), _local_caps())
		_note("NET", "peer %d synced (caps %s, mods %d)" % [identity, str(negotiated), mods.size()])
		peer_synced.emit(identity, {"peer_id": identity, "caps": negotiated, "mods": mods, "protocol": peer.protocol})
		if ModLoader != null:
			ModLoader.publish("modnet.peer_synced", {"peer_id": identity, "caps": negotiated, "mods": mods})
		_on_peer_became_synced(identity)
	elif now_synced and changed:
		var unlocked := {}
		for owner in previously_blocked:
			if _peer_contract_allows(identity, owner):
				unlocked[owner] = true
		var new_packs := {}
		for owner in mods:
			if unlocked.has(owner) or !previous_mods.has(owner):
				new_packs[owner] = true
		if !new_packs.is_empty():
			_resend_items_to(identity, new_packs)
			_resend_emote_to(identity, new_packs)
		_resend_character_to(identity)
		if !unlocked.is_empty():
			if _is_local_host():
				_send_snapshot_to(identity, unlocked)
			elif identity == _host_id() and !_snapshot_consumers.is_empty():
				request_snapshot()
	elif was_synced and !now_synced:
		_note("NET", "peer %d sync lost" % identity)
		peer_lost.emit(identity)
		if ModLoader != null:
			ModLoader.publish("modnet.peer_lost", {"peer_id": identity})

func _on_peer_became_synced(peer_id: int) -> void:
	_resend_items_to(peer_id)
	_resend_character_to(peer_id)
	_resend_emote_to(peer_id)
	if _is_local_host():
		send_snapshot_to(peer_id)
	elif peer_id == _host_id():
		request_snapshot()

func _resend_character_to(peer_id: int) -> void:
	## Late-join catch-up: re-send the local player's selected custom character if the
	## peer runs the pack that owns it.
	var payload: Dictionary = ModCharacters.get_local_payload()
	if payload.is_empty():
		return
	var owner_mod: String = str(payload.get("owner_mod", ""))
	if owner_mod.is_empty() or !peer_has_mod(peer_id, owner_mod):
		return
	var out: Dictionary = {"action": "set", "key": str(payload.get("key", "")), "hash": str(payload.get("hash", ""))}
	var env: Dictionary = {"t": "pkt", "mid": _next_mid(), "origin": _self_id(), "chan": "character", "payload": out, "relay": false}
	if _send_env(peer_id, env, true):
		_note("NET", "re-sent character '%s' to late peer %d" % [str(out.key), peer_id])

func _resend_emote_to(peer_id: int, only_packs: Dictionary = {}) -> void:
	## Late-join catch-up: re-send the local player's current emote to a peer that runs
	## the pack that owns it.
	var payload: Dictionary = ModEmotes.get_local_payload()
	if payload.is_empty():
		return
	var owner_mod: String = str(payload.get("owner_mod", ""))
	if !only_packs.is_empty() and !only_packs.has(owner_mod):
		return
	if owner_mod.is_empty() or !peer_has_mod(peer_id, owner_mod):
		return
	var out: Dictionary = {"action": "play", "key": str(payload.get("key", "")), "hash": str(payload.get("hash", ""))}
	var env: Dictionary = {"t": "pkt", "mid": _next_mid(), "origin": _self_id(), "chan": "emote", "payload": out, "relay": false}
	if _send_env(peer_id, env, true):
		_note("NET", "re-sent emote '%s' to late peer %d" % [str(out.key), peer_id])

func _resend_items_to(peer_id: int, only_packs: Dictionary = {}) -> void:
	## Late-join catch-up: re-send every mod item this client owns to a peer that just
	## synced, skipping items whose pack that peer does not run.
	var sent: int = 0
	for oid in _synced_objects.keys():
		var entry = _synced_objects[oid]
		if !(entry is Dictionary):
			continue
		var item_key: String = str(entry.get("item_key", ""))
		if item_key.is_empty() or int(entry.get("owner", 0)) != _self_id():
			continue
		var owner_mod := str(entry.get("owner_mod", ""))
		if !only_packs.is_empty() and !only_packs.has(owner_mod):
			continue
		if !peer_has_mod(peer_id, owner_mod):
			continue
		var node = entry.get("node")
		if node == null or !is_instance_valid(node) or !(node is Node3D):
			continue
		var payload: Dictionary = {
			"action": "create",
			"id": str(oid),
			"mi": item_key,
			"mh": str(entry.get("item_hash", "")),
			"pos": (node as Node3D).position,
			"rot_y": (node as Node3D).rotation.y,
		}
		var env: Dictionary = {"t": "pkt", "mid": _next_mid(), "origin": _self_id(), "chan": "object", "payload": payload, "relay": false}
		if _send_env(peer_id, env, true):
			sent += 1
	if sent > 0:
		_note("NET", "re-sent %d item(s) to late peer %d" % [sent, peer_id])

func _sync_sender_ok(identity: int, origin: int) -> bool:
	## Direct packet: sender == origin and synced. Relayed: sender is the synced host,
	## origin is a synced peer (or the host itself). F-07: the sender must always be synced.
	if origin <= 0 or identity <= 0:
		return false
	if !bool(_peers.get(identity, {}).get("synced", false)):
		return false
	if identity == origin:
		return true
	if identity == _host_id():
		return bool(_peers.get(origin, {}).get("synced", false)) or origin == _host_id()
	return false


# ================================================================ generic packets

func mod_file_context() -> Dictionary:
	return {"active": _lobby_active(), "lobby": 1 if _test_mode else int(Network.lobby_id),
		"host": _host_id(), "self": _self_id()}

func bind_mod_file_handler(handler: Callable) -> bool:
	# The built-in archive controller uses a reserved channel independent of mod owners.
	if handler.is_valid() and _mod_file_handler.is_valid() and _mod_file_handler != handler:
		return false
	_mod_file_handler = handler
	return true

func send_mod_files(peer_id: int, payload: Dictionary) -> bool:
	if !_mod_file_handler.is_valid() or !peer_supports_mod_files(peer_id) or !_is_safe_value(payload, 0):
		return false
	return _send_env(peer_id, {"t": "pkt", "mid": _next_mid(), "origin": _self_id(),
		"chan": "relay_files", "payload": payload, "relay": false}, true)

func peer_supports_mod_files(peer_id: int) -> bool:
	return (_members().has(peer_id) and bool(_peers.get(peer_id, {}).get("synced", false))
		and _peers.get(peer_id, {}).get("negotiated", []).has(MOD_FILES_CAP))

func send_packet(chan: String, payload: Dictionary, via_host: bool = false, reliable: bool = true) -> int:
	## Broadcasts a mod packet to every synced peer (or, with via_host=true, sends to
	## the modded host which validates + relays it to the other synced peers).
	## reliable=false sends over SteamNetworkingMessages unreliable-no-delay (for streams
	## like positional audio follow / moving markers; may drop/reorder, dedupe still applies).
	if !(chan is String) or chan.length() == 0 or chan.length() > 48 or !_is_safe_name(chan) or chan.contains(":"):
		_warn("send_packet refused: invalid channel.")
		return 0
	if !(payload is Dictionary) or !_is_safe_value(payload, 0):
		_warn("send_packet refused: unsafe payload for channel '%s'." % chan)
		return 0
	var env: Dictionary = {
		"t": "pkt",
		"mid": _next_mid(),
		"origin": _self_id(),
		"chan": str(chan),
		"payload": payload,
		"relay": via_host,
	}
	if !reliable:
		env["qos"] = "u"
	if via_host:
		var host: int = _host_id()
		if host == 0 or host == _self_id():
			return 0
		if _send_env(host, env, reliable):
			_log_throttled("tx_%d" % host, "pkt tx [%s] -> host %d (relay)" % [chan, host])
			return 1
		return 0
	var targets: Array = get_synced_peers()
	targets.erase(_self_id())
	if targets.is_empty():
		return 0
	var sent := 0
	for pid in targets:
		if _send_env(int(pid), env.duplicate(true), reliable):
			sent += 1
			_log_throttled("tx_%d" % int(pid), "pkt tx [%s] -> peer %d" % [chan, int(pid)])
	return sent

func _handle_pkt(identity: int, msg: Dictionary) -> void:
	# strict envelope fields first (F-06, F-16)
	var mid = msg.get("mid", 0)
	if !(mid is int) or int(mid) <= 0:
		return
	var origin_raw = msg.get("origin", identity)
	if !(origin_raw is int) or int(origin_raw) <= 0:
		return
	var origin: int = int(origin_raw)
	var chan_raw = msg.get("chan", "")
	if !(chan_raw is String):
		return
	var chan: String = str(chan_raw)
	if chan.length() == 0 or chan.length() > 48 or !_is_safe_name(chan) or chan.contains(":"):
		return
	var payload = msg.get("payload", {})
	if !(payload is Dictionary) or !_is_safe_value(payload, 0):
		return
	if !_sync_sender_ok(identity, origin):
		return
	if !_peer_contract_allows(origin, _packet_owner(msg)):
		return
	# dedupe only after auth + validation (F-06)
	if _is_duplicate("pkt", identity, origin, chan, int(mid)):
		return
	_count_network(_packet_owner(msg), "received", encode_message(msg).size())
	_log_throttled("rx_%d" % origin, "pkt rx [%s] from peer %d%s" % [chan, origin, " (relayed by host)" if identity != origin else ""])
	# host relay: a client sent via_host=true, forward once to the other synced peers
	if chan != "relay_files" and bool(msg.get("relay", false)) and _is_local_host() and origin != _self_id() and identity == origin:
		if _allow_window(_relay_window, origin, float(encode_message(payload).size() + 64), MAX_RELAY_BYTES_PER_SEC):
			var targets: Array = get_synced_peers()
			targets.erase(origin)
			targets.erase(_self_id())
			if !targets.is_empty():
				var fwd: Dictionary = {
					"t": "pkt",
					"mid": int(mid),
					"origin": origin,
					"chan": chan,
					"payload": payload,
					"relay": false,
				}
				var fwd_reliable: bool = str(msg.get("qos", "r")) != "u"
				if !fwd_reliable:
					fwd["qos"] = "u"
				_broadcast_env(targets, fwd, true, fwd_reliable)
	# local dispatch
	match chan:
		"relay_files":
			# Archive transfers are targeted and direct. Relayed identities cannot supply code.
			if identity == origin and !bool(msg.get("relay", false)) and peer_supports_mod_files(origin) and _mod_file_handler.is_valid():
				_mod_file_handler.call(payload.duplicate(true), origin)
		"audio":
			_handle_audio_payload(payload, origin)
		"visual":
			_handle_visual_payload(payload, origin)
		"map":
			_handle_map_payload(payload, origin)
		"object":
			_handle_object_payload(payload, origin)
		"character":
			_handle_character_payload(payload, origin)
		"emote":
			_handle_emote_payload(payload, origin)
		_:
			if _channels.has(chan):
				var cdef: Dictionary = _channels[chan]
				if _owner_active(str(cdef.get("owner", ""))):
					var ch_handler: Callable = cdef.get("handler", Callable())
					if ch_handler.is_valid():
						ch_handler.call(payload.duplicate(true), origin)
			if ModLoader != null:
				ModLoader.publish("modnet.packet", {"chan": chan, "payload": payload.duplicate(true), "origin": origin})


# ================================================================ path validation (F-01)

func _safe_res_path(path: String, prefixes: Array, exts: Array) -> String:
	## Canonical res:// path or "" — rejects traversal, backslashes, "::", control chars;
	## then checks prefix allowlist, extension allowlist and existence.
	if !(path is String) or path.is_empty() or path.length() > 256:
		return ""
	if !path.begins_with("res://"):
		return ""
	if path.contains("\\") or path.contains("::"):
		return ""
	if path.substr(6).contains("//") or path.substr(6).contains(":"):
		return ""
	for b in path.to_utf8_buffer():
		if b < 32:
			return ""
	var rest: String = path.trim_prefix("res://")
	for seg in rest.split("/"):
		if seg.is_empty() or seg == "." or seg == "..":
			return ""
	var norm: String = "res://" + rest.simplify_path()
	if !norm.begins_with("res://") or norm.contains(".."):
		return ""
	var ok: bool = false
	for prefix in prefixes:
		if norm.begins_with(prefix):
			ok = true
			break
	if !ok:
		return ""
	if !(norm.get_extension().to_lower() in exts):
		return ""
	if !ResourceLoader.exists(norm):
		return ""
	return norm

func _resolve_audio(path: String) -> AudioStream:
	var norm: String = _safe_res_path(path, SAFE_AUDIO_PREFIXES, SAFE_AUDIO_EXTS)
	if norm.is_empty():
		return null
	var res = load(norm)
	if res is AudioStream:
		return res
	return null

func _resolve_scene(path: String) -> PackedScene:
	var norm: String = _safe_res_path(path, spawn_scene_prefixes, SAFE_SCENE_EXTS)
	if norm.is_empty():
		return null
	var res = load(norm)
	if res is PackedScene:
		return res
	return null


# ================================================================ audio sync

func _as_finite_float(value, fallback: float) -> float:
	if value is int or value is float:
		var f: float = float(value)
		if is_finite(f):
			return f
	return fallback

func play_audio(event_id: String, stream_path: String, opts: Dictionary = {}) -> bool:
	## Plays an AudioStream from an allowlisted local path and syncs play to synced peers.
	## opts: loop(bool), volume_db(float), pitch_scale(float), spatial(bool), position(Vector3).
	if !(opts is Dictionary):
		opts = {}
	var id: String = str(event_id)
	if !_is_plain_name(id) or id.length() > 64:
		_warn("play_audio refused: invalid event id.")
		return false
	var path: String = str(stream_path) if stream_path is String else ""
	if _resolve_audio(path) == null:
		_warn("audio path refused: %s" % path)
		return false
	var pos = opts.get("position", Vector3.ZERO)
	if !(pos is Vector3) or !pos.is_finite():
		pos = Vector3.ZERO
	var payload: Dictionary = {
		"action": "play",
		"id": id,
		"path": path,
		"loop": bool(opts.get("loop", false)),
		"volume_db": clampf(_as_finite_float(opts.get("volume_db", 0.0), 0.0), -80.0, MAX_AUDIO_VOLUME_DB_LOCAL),
		"pitch": clampf(_as_finite_float(opts.get("pitch_scale", 1.0), 1.0), 0.25, 4.0),
		"spatial": bool(opts.get("spatial", false)),
		"pos": pos,
		"ts": _time,
	}
	if !_handle_audio_payload(payload, _self_id()):
		return false
	_note("NET", "audio play '%s' (%s%s)" % [id, path, ", spatial" if bool(payload.get("spatial", false)) else ""])
	send_packet("audio", payload)
	return true

func stop_audio(event_id: String) -> void:
	## Stops an audio event locally and on synced peers.
	var id: String = str(event_id)
	if !_is_plain_name(id) or id.length() > 64:
		return
	var payload: Dictionary = {"action": "stop", "id": id}
	_handle_audio_payload(payload, _self_id())
	_note("NET", "audio stop '%s'" % id)
	send_packet("audio", payload)

func has_audio_event(event_id: String) -> bool:
	if !_audio_events.has(event_id):
		return false
	var node = _audio_events[event_id].get("node")
	if node == null or !is_instance_valid(node):
		_audio_events.erase(event_id)
		return false
	return true

func get_audio_event_node(event_id: String):
	if !has_audio_event(event_id):
		return null
	return _audio_events[event_id].get("node")

func _prune_audio_events() -> void:
	for id in _audio_events.keys():
		var node = _audio_events[id].get("node")
		if node == null or !is_instance_valid(node):
			_audio_events.erase(id)

func _handle_audio_payload(payload: Dictionary, origin: int = 0) -> bool:
	var action = payload.get("action", "")
	if !(action is String):
		return false
	var id_raw = payload.get("id", "")
	if !(id_raw is String):
		return false
	var id: String = str(id_raw)
	if !_is_plain_name(id) or id.length() > 64:
		return false
	if action == "stop":
		_stop_audio_event(id, true)
		return true
	if action != "play":
		return false
	var path_raw = payload.get("path", "")
	if !(path_raw is String):
		return false
	var res: AudioStream = _resolve_audio(str(path_raw))
	if res == null:
		return false
	var loop_raw = payload.get("loop", false)
	var loop: bool = loop_raw if loop_raw is bool else false
	var volume_db: float = clampf(_as_finite_float(payload.get("volume_db", 0.0), 0.0), -80.0, MAX_AUDIO_VOLUME_DB_REMOTE)
	var pitch: float = clampf(_as_finite_float(payload.get("pitch", 1.0), 1.0), 0.25, 4.0)
	var spatial: bool = bool(payload.get("spatial", false)) if payload.get("spatial", false) is bool else false
	var pos = payload.get("pos", Vector3.ZERO)
	if !(pos is Vector3) or !pos.is_finite():
		pos = Vector3.ZERO
	# prepare stream (duplicate only when the loop flag must be changed)
	var stream: AudioStream = res
	var native_loop: bool = false
	if loop:
		var dup: AudioStream = res.duplicate() as AudioStream
		if dup != null:
			stream = dup
		if stream is AudioStreamWAV:
			stream.loop_mode = AudioStreamWAV.LOOP_FORWARD
			native_loop = true
		elif stream is AudioStreamOggVorbis or stream is AudioStreamMP3:
			stream.set("loop", true)
			native_loop = true
		else:
			stream.set("loop", true)
			native_loop = stream.get("loop") == true
	_prune_audio_events()
	_stop_audio_event(id, false)
	if _audio_events.size() >= MAX_AUDIO_EVENTS:
		var oldest = _audio_events.keys()[0]
		_stop_audio_event(str(oldest), true)
	var player: Node = null
	if spatial:
		var p3: AudioStreamPlayer3D = AudioStreamPlayer3D.new()
		p3.stream = stream
		p3.volume_db = volume_db
		p3.pitch_scale = pitch
		p3.max_distance = 120.0
		player = p3
		player.name = "modaudio_" + _safe_node_name(id)
		_audio_events[id] = {"node": player, "spatial": true, "owner": origin}
		_world_parent().add_child(player)
		if player.is_inside_tree():
			player.global_position = pos
		else:
			player.position = pos
	else:
		var p2: AudioStreamPlayer = AudioStreamPlayer.new()
		p2.stream = stream
		p2.volume_db = volume_db
		p2.pitch_scale = pitch
		player = p2
		player.name = "modaudio_" + _safe_node_name(id)
		_audio_events[id] = {"node": player, "spatial": false, "owner": origin}
		_audio_root.add_child(player)
	if loop and !native_loop and stream.get_length() > 0.05:
		player.connect("finished", Callable(player, "play"))
	player.call("play")
	audio_event.emit(id, "play")
	return true

func _stop_audio_event(id: String, emit_signal_now: bool) -> void:
	if !_audio_events.has(id):
		return
	var node = _audio_events[id].get("node")
	_audio_events.erase(id)
	if node != null and is_instance_valid(node):
		if node is AudioStreamPlayer or node is AudioStreamPlayer3D:
			node.stop()
		if node.get_parent() != null:
			node.get_parent().remove_child(node)
		node.queue_free()
	if emit_signal_now:
		audio_event.emit(id, "stop")


# ================================================================ visual / map events

func _handle_visual_payload(payload: Dictionary, origin: int) -> void:
	var kind_raw = payload.get("kind", "")
	if !(kind_raw is String):
		return
	var kind: String = str(kind_raw)
	if kind.is_empty() or kind.length() > 64 or !_is_safe_name(kind):
		return
	var pos = payload.get("position", Vector3.ZERO)
	if !(pos is Vector3) or !pos.is_finite():
		return
	var params = payload.get("params", {})
	if !(params is Dictionary):
		params = {}
	params = params.duplicate(true)
	visual_event_received.emit(kind, pos, params)
	if ModLoader != null:
		ModLoader.publish("modnet.visual." + kind, {"kind": kind, "position": pos, "params": params.duplicate(true), "origin": origin})
		ModLoader.publish("modnet.visual_event", {"kind": kind, "position": pos, "params": params.duplicate(true), "origin": origin})

func visual_event(kind: String, position: Vector3 = Vector3.ZERO, params: Dictionary = {}) -> bool:
	## Broadcast a local visual/map marker event to synced peers (no resource loading).
	if !(kind is String) or kind.is_empty() or kind.length() > 64 or !_is_safe_name(kind):
		return false
	if !(position is Vector3) or !position.is_finite():
		return false
	if !(params is Dictionary) or !_is_safe_value(params, 0):
		return false
	var payload: Dictionary = {"kind": kind, "position": position, "params": params, "ts": _time}
	_handle_visual_payload(payload, _self_id())
	_log_throttled("vis_%s" % kind, "visual event '%s' broadcast" % kind)
	send_packet("visual", payload)
	return true

func _handle_map_payload(payload: Dictionary, origin: int) -> void:
	var name_raw = payload.get("name", "")
	if !(name_raw is String):
		return
	var event_name: String = str(name_raw)
	if event_name.is_empty() or event_name.length() > 64 or !_is_safe_name(event_name):
		return
	var params = payload.get("params", {})
	if !(params is Dictionary):
		params = {}
	params = params.duplicate(true)
	map_event_received.emit(event_name, params)
	if ModLoader != null:
		ModLoader.publish("modnet.map." + event_name, {"name": event_name, "params": params.duplicate(true), "origin": origin})
		ModLoader.publish("modnet.map_event", {"name": event_name, "params": params.duplicate(true), "origin": origin})

func map_event(event_name: String, params: Dictionary = {}) -> bool:
	## Broadcast a custom map/logic event; mods handle it via signals or the loader bus.
	if !(event_name is String) or event_name.is_empty() or event_name.length() > 64 or !_is_safe_name(event_name):
		return false
	if !(params is Dictionary) or !_is_safe_value(params, 0):
		return false
	var payload: Dictionary = {"name": event_name, "params": params, "ts": _time}
	_handle_map_payload(payload, _self_id())
	_note("NET", "map event '%s' broadcast" % event_name)
	send_packet("map", payload)
	return true


# ================================================================ synced objects (host/owner gated, local PackedScenes only)

func _world_parent() -> Node:
	if Globals.main != null and is_instance_valid(Globals.main) and Globals.main.world != null:
		var lvl = Globals.get_level()
		if lvl != null and is_instance_valid(lvl):
			return lvl
	return _object_root

func _prune_synced_objects() -> void:
	for id in _synced_objects.keys():
		var entry = _synced_objects[id]
		var node = entry.get("node") if entry is Dictionary else entry
		if node == null or !is_instance_valid(node):
			_synced_objects.erase(id)

func _object_owned_by(origin: int, count_only: bool = false) -> int:
	var count: int = 0
	for id in _synced_objects.keys():
		var entry = _synced_objects[id]
		if entry is Dictionary and int(entry.get("owner", 0)) == origin:
			if count_only:
				count += 1
			else:
				return int(entry.get("owner", 0))
	return count

func _handle_character_payload(payload: Dictionary, origin: int) -> void:
	## Custom character selection from a synced peer (only sent to peers that advertise
	## the owning pack; receivers verify the registry key + content hash).
	if !(payload is Dictionary):
		return
	if origin <= 0 or !bool(_peers.get(origin, {}).get("synced", false)):
		return
	ModCharacters.handle_remote_payload(payload, origin)

func send_character(payload: Dictionary, owner_mod: String) -> int:
	## Sends a character selection payload ({"action":"set","key","hash"} or
	## {"action":"clear"}) to every synced peer that advertises `owner_mod`.
	if owner_mod.is_empty() or !(payload is Dictionary) or !_is_safe_value(payload, 0):
		return 0
	var sent: int = 0
	for pid in get_synced_peers():
		var target: int = int(pid)
		if target == _self_id() or !peer_has_mod(target, owner_mod):
			continue
		var env: Dictionary = {"t": "pkt", "mid": _next_mid(), "origin": _self_id(), "chan": "character", "payload": payload.duplicate(true), "relay": false}
		if _send_env(target, env, true):
			sent += 1
	return sent

func _handle_emote_payload(payload: Dictionary, origin: int) -> void:
	## Emote play/stop from a synced peer (sent only to peers that advertise the owning
	## pack; receivers verify the registry key + content hash).
	if !(payload is Dictionary):
		return
	if origin <= 0 or !bool(_peers.get(origin, {}).get("synced", false)):
		return
	ModEmotes.handle_remote_payload(payload, origin)

func send_emote(payload: Dictionary, owner_mod: String) -> int:
	## Sends an emote payload ({"action":"play","key","hash"} or {"action":"stop"}) to
	## every synced peer that advertises `owner_mod`.
	if owner_mod.is_empty() or !(payload is Dictionary) or !_is_safe_value(payload, 0):
		return 0
	var sent: int = 0
	for pid in get_synced_peers():
		var target: int = int(pid)
		if target == _self_id() or !peer_has_mod(target, owner_mod):
			continue
		var env: Dictionary = {"t": "pkt", "mid": _next_mid(), "origin": _self_id(), "chan": "emote", "payload": payload.duplicate(true), "relay": false}
		if _send_env(target, env, true):
			sent += 1
	return sent

func _handle_object_payload(payload: Dictionary, origin: int) -> bool:
	var action_raw = payload.get("action", "")
	var id_raw = payload.get("id", "")
	if !(action_raw is String) or !(id_raw is String):
		return false
	var action: String = str(action_raw)
	var id: String = str(id_raw)
	if !_is_plain_name(id) or id.length() > 64:
		return false
	_prune_synced_objects()
	var is_host_origin: bool = origin == _host_id()
	var existing_owner: int = -1
	if _synced_objects.has(id):
		var entry = _synced_objects[id]
		if entry is Dictionary:
			existing_owner = int(entry.get("owner", -1))
		else:
			existing_owner = origin
	if action == "remove":
		if !_synced_objects.has(id):
			return false
		if !is_host_origin and existing_owner != origin:
			return false
		_remove_synced_object_local(id)
		return true
	if action != "create":
		return false
	var mod_item_key: String = ""
	var mod_item_hash: String = ""
	var mod_item_owner: String = ""
	var packed: PackedScene = null
	if payload.has("mi"):
		# mod item from the runtime registry (ModItems): resolved locally, never by path
		var mi_raw = payload.get("mi", "")
		var mh_raw = payload.get("mh", "")
		if !(mi_raw is String) or !(mh_raw is String):
			return false
		mod_item_key = str(mi_raw)
		mod_item_hash = str(mh_raw)
		if mod_item_key.is_empty() or mod_item_key.length() > 128:
			return false
		var item_entry: Dictionary = ModItems.get_entry(mod_item_key)
		if item_entry.is_empty():
			_warn_throttled("mi_missing_" + mod_item_key, "item pack not installed here - skipped '%s' from peer %d" % [mod_item_key, origin])
			item_skipped.emit(mod_item_key, origin, "not installed")
			if ModLoader != null:
				ModLoader.publish("modnet.item_skipped", {"item": mod_item_key, "origin": origin, "reason": "not installed"})
			return false
		if str(item_entry.get("hash", "")) != mod_item_hash:
			_warn_throttled("mi_hash_" + mod_item_key, "item pack version mismatch - skipped '%s' from peer %d" % [mod_item_key, origin])
			item_skipped.emit(mod_item_key, origin, "version mismatch")
			if ModLoader != null:
				ModLoader.publish("modnet.item_skipped", {"item": mod_item_key, "origin": origin, "reason": "version mismatch"})
			return false
		packed = item_entry.get("scene")
		mod_item_owner = str(item_entry.get("owner", ""))
	else:
		var scene_raw = payload.get("scene", "")
		if !(scene_raw is String):
			return false
		packed = _resolve_scene(str(scene_raw))
		if packed == null:
			_warn("scene path refused: %s" % str(scene_raw))
			return false
	if _synced_objects.has(id) and !is_host_origin and existing_owner != origin:
		return false
	if _synced_objects.has(id):
		_remove_synced_object_local(id)
	if !_allow_window(_object_window, origin, 1.0, MAX_OBJECT_CREATES_PER_SEC):
		return false
	if _object_owned_by(origin, true) >= MAX_OBJECTS_PER_PEER:
		return false
	if _synced_objects.size() >= MAX_SYNC_OBJECTS:
		return false
	var pos = payload.get("pos", Vector3.ZERO)
	if !(pos is Vector3) or !pos.is_finite():
		pos = Vector3.ZERO
	var rot_y: float = _as_finite_float(payload.get("rot_y", 0.0), 0.0)
	var instance: Node = packed.instantiate()
	if !(instance is Node3D):
		if instance != null and is_instance_valid(instance):
			instance.free()
		return false
	var node: Node3D = instance
	node.position = pos
	node.rotation.y = rot_y
	if mod_item_key.is_empty():
		node.name = "modobj_" + _safe_node_name(id)
		_synced_objects[id] = {"node": node, "owner": origin}
	else:
		node.name = "moditem_" + _safe_node_name(id)
		ModItems.post_instantiate(node)
		# tag BEFORE add_child: _ready() (PhysicsObject) reads authority, and the
		# Network patch routes RPCs on mod_item-tagged nodes to pack peers only.
		_tag_mod_item(node, mod_item_owner)
		if Network != null:
			Network.set_authority(node, origin)
		_synced_objects[id] = {"node": node, "owner": origin, "item_key": mod_item_key, "item_hash": mod_item_hash, "owner_mod": mod_item_owner}
	_world_parent().add_child(node)
	if !is_instance_valid(node):
		_synced_objects.erase(id)
		return false
	if !mod_item_key.is_empty():
		_note("NET", "item '%s' created as '%s' (owner %d)" % [mod_item_key, id, origin])
	return true

func _tag_mod_item(node: Node, owner_mod: String) -> void:
	## Marks a spawned mod item (and all of its children) as owned by `owner_mod`.
	node.set_meta("mod_item", owner_mod)
	for child in Util.get_all_children(node):
		child.set_meta("mod_item", owner_mod)

func spawn_object(object_id: String, scene_path: String, pos: Vector3 = Vector3.ZERO, rot_y: float = 0.0) -> bool:
	## Spawns a local PackedScene (allowlisted prefix + extension, must exist) by id and
	## syncs it to synced peers. Objects in gameplay namespaces are host/owner gated.
	if !(object_id is String) or !_is_plain_name(object_id) or object_id.length() > 64:
		return false
	if !(scene_path is String) or _resolve_scene(scene_path) == null:
		_warn("spawn_object refused: %s" % str(scene_path))
		return false
	if !(pos is Vector3) or !pos.is_finite():
		pos = Vector3.ZERO
	if !is_finite(rot_y):
		return false
	var payload: Dictionary = {"action": "create", "id": object_id, "scene": scene_path, "pos": pos, "rot_y": rot_y}
	if !_handle_object_payload(payload, _self_id()):
		return false
	_note("NET", "object spawn '%s' (%s)" % [object_id, scene_path])
	send_packet("object", payload)
	return true

func spawn_item(item_key: String, pos: Vector3 = Vector3.ZERO, rot_y: float = 0.0, object_id: String = "") -> String:
	## Spawns a registered mod item (ModItems key "<mod_id>:<item_id>") locally and on
	## every synced peer running the same pack + item version. Peers without the pack
	## (or with a different version) skip it - nothing is spawned there. Returns the
	## object id to pass to remove_object(), or "" when refused.
	if !(item_key is String) or item_key.is_empty() or item_key.length() > 128:
		return ""
	var entry: Dictionary = ModItems.get_entry(item_key)
	if entry.is_empty():
		_warn("spawn_item refused: unknown item '%s' (register it first)" % item_key)
		return ""
	if !(pos is Vector3) or !pos.is_finite():
		pos = Vector3.ZERO
	if !is_finite(rot_y):
		return ""
	var oid: String = str(object_id)
	if oid.is_empty():
		var base: String = "item_" + _safe_node_name(str(entry.get("item_id", "x"))).left(24)
		oid = "%s_%d" % [base, randi() % 1000000]
		var n: int = 0
		while _synced_objects.has(oid) and n < 32:
			n += 1
			oid = "%s_%d" % [base, randi() % 1000000]
		if _synced_objects.has(oid):
			return ""
	elif !_is_plain_name(oid) or oid.length() > 64:
		_warn("spawn_item refused: invalid object id '%s'" % oid)
		return ""
	var payload: Dictionary = {"action": "create", "id": oid, "mi": item_key, "mh": str(entry.get("hash", "")), "pos": pos, "rot_y": rot_y}
	if !_handle_object_payload(payload, _self_id()):
		return ""
	send_packet("object", payload)
	return oid

func remove_object(object_id: String) -> void:
	var id: String = str(object_id)
	if !_is_plain_name(id) or id.length() > 64:
		return
	if !_synced_objects.has(id):
		return
	var entry = _synced_objects[id]
	var owner_id: int = int(entry.get("owner", 0)) if entry is Dictionary else _self_id()
	if owner_id != _self_id() and !_is_local_host():
		return
	_remove_synced_object_local(id)
	_note("NET", "object remove '%s'" % id)
	send_packet("object", {"action": "remove", "id": id})

func _remove_synced_object_local(id: String) -> void:
	if !_synced_objects.has(id):
		return
	var entry = _synced_objects[id]
	_synced_objects.erase(id)
	var node = entry.get("node") if entry is Dictionary else entry
	if node != null and is_instance_valid(node):
		if node.get_parent() != null:
			node.get_parent().remove_child(node)
		node.queue_free()

func remove_synced_object(object_id: String, broadcast: bool = true) -> void:
	var id: String = str(object_id)
	if broadcast:
		remove_object(id)
	else:
		_remove_synced_object_local(id)

func get_synced_object(object_id: String):
	_prune_synced_objects()
	if !_synced_objects.has(object_id):
		return null
	var entry = _synced_objects[object_id]
	return entry.get("node") if entry is Dictionary else entry

func get_synced_object_ids() -> Array:
	_prune_synced_objects()
	return _synced_objects.keys()


# ================================================================ host allowlisted commands

func _owner_active(owner: String) -> bool:
	## Fail-closed: empty owner is only valid in test mode; requires ModLoader + enabled mod.
	if owner.is_empty():
		return _test_mode
	if ModLoader == null:
		return _test_mode
	return ModLoader.is_mod_enabled(owner)

func register_command(cmd: String, handler: Callable, owner: String = "") -> void:
	## Registers a control command name + local handler (args: Dictionary, sender: int).
	## Only registered names can be invoked remotely, and only by the modded host.
	if !(cmd is String) or cmd.is_empty() or cmd.length() > 48 or !_is_safe_name(cmd):
		_warn("invalid command name: %s" % str(cmd))
		return
	if owner.is_empty() and !_test_mode:
		_warn("register_command('%s') refused: owner id required (use ModBase.register_net_command)." % cmd)
		return
	if !handler.is_valid():
		_warn("register_command('%s') refused: invalid handler." % cmd)
		return
	if _commands.has(cmd):
		var existing_owner: String = str(_commands[cmd].get("owner", ""))
		if !existing_owner.is_empty() and existing_owner != owner:
			_warn("register_command('%s') refused: owned by '%s'." % [cmd, existing_owner])
			return
	_commands[cmd] = {"handler": handler, "owner": owner}
	_note("NET", "command registered: '%s' (owner '%s')" % [cmd, owner])

func unregister_command(cmd: String, owner: String = "__any__") -> void:
	if !_commands.has(cmd):
		return
	var existing_owner: String = str(_commands[cmd].get("owner", ""))
	if owner != "__any__" and !existing_owner.is_empty() and existing_owner != owner:
		return
	_commands.erase(cmd)
	_note("NET", "command unregistered: '%s'" % cmd)

func register_channel(chan: String, handler: Callable, owner: String = "") -> void:
	## Registers a custom pkt channel handler(args: Dictionary, origin: int). Custom channels
	## not claimed by a handler still arrive on the loader bus topic "modnet.packet".
	if !(chan is String) or chan.is_empty() or chan.length() > 48 or !_is_safe_name(chan) or chan.contains(":") or chan == "relay_files":
		_warn("invalid custom channel name: %s" % str(chan))
		return
	if owner.is_empty() and !_test_mode:
		_warn("register_channel('%s') refused: owner id required." % chan)
		return
	if !handler.is_valid():
		_warn("register_channel('%s') refused: invalid handler." % chan)
		return
	if _channels.has(chan):
		var existing_owner: String = str(_channels[chan].get("owner", ""))
		if !existing_owner.is_empty() and existing_owner != owner:
			_warn("register_channel('%s') refused: owned by '%s'." % [chan, existing_owner])
			return
	_channels[chan] = {"handler": handler, "owner": owner}
	_note("NET", "channel registered: '%s' (owner '%s')" % [chan, owner])

func unregister_channel(chan: String, owner: String = "__any__") -> void:
	if !_channels.has(chan):
		return
	var existing_owner: String = str(_channels[chan].get("owner", ""))
	if owner != "__any__" and !existing_owner.is_empty() and existing_owner != owner:
		return
	_channels.erase(chan)
	_note("NET", "channel unregistered: '%s'" % chan)

func unregister_owner(owner: String) -> void:
	## Removes every command / snapshot provider / snapshot consumer owned by a mod.
	## Called by ModLoader when a mod is disabled or reloaded (F-13).
	if owner.is_empty():
		return
	unregister_compatibility_requirements(owner)
	ModCharacters.unregister_owner(owner)
	ModEmotes.unregister_owner(owner)
	for k in _commands.keys():
		if str(_commands[k].get("owner", "")) == owner:
			_commands.erase(k)
	for k in _channels.keys():
		if str(_channels[k].get("owner", "")) == owner:
			_channels.erase(k)
	for k in _snapshot_providers.keys():
		if str(_snapshot_providers[k].get("owner", "")) == owner:
			_snapshot_providers.erase(k)
	for k in _snapshot_consumers.keys():
		var keep: Array = []
		for e in _snapshot_consumers[k]:
			if str(e.get("owner", "")) != owner:
				keep.append(e)
		if keep.is_empty():
			_snapshot_consumers.erase(k)
		else:
			_snapshot_consumers[k] = keep
	# spawned mod items of a disabled/reloaded mod go away with it
	for oid in _synced_objects.keys():
		var se = _synced_objects[oid]
		if !(se is Dictionary) or str(se.get("owner_mod", "")) != owner:
			continue
		if int(se.get("owner", 0)) == _self_id() or _is_local_host():
			remove_object(str(oid))
		else:
			_remove_synced_object_local(str(oid))

func get_registered_command_names() -> Array:
	return _commands.keys()

func send_command(cmd: String, args: Dictionary = {}) -> bool:
	## Host only. Validates cmd is registered + args are safe, pre-encodes the envelope,
	## runs it locally, then sends it to every synced client.
	if !_is_local_host():
		return false
	if !(cmd is String) or !_commands.has(cmd):
		_warn("send_command refused: '%s' is not registered on the host." % str(cmd))
		return false
	if !(args is Dictionary) or !_is_safe_value(args, 0):
		_warn("send_command refused: unsafe args for '%s'." % str(cmd))
		return false
	var mid: int = _next_mid()
	var test_bytes: PackedByteArray = encode_message({"p": PROTO_MAGIC, "v": PROTO_VERSION, "t": "cmd", "mid": mid, "cmd": cmd, "args": args})
	if test_bytes.size() > MAX_PACKET_BYTES:
		_warn("send_command refused: packet too large.")
		return false
	var registration: Dictionary = _commands[cmd]
	var owner := str(registration.get("owner", ""))
	if !_invoke_command(cmd, args, _self_id(), true) or !is_same(_commands.get(cmd), registration):
		return false
	var targets: Array = get_synced_peers()
	targets.erase(_self_id())
	var sent := 0
	for pid in targets:
		if !_peer_contract_allows(int(pid), owner):
			continue
		_send_raw(int(pid), test_bytes)
		_count_network(owner, "sent", test_bytes.size())
		sent += 1
	_note("NET", "command '%s' run locally + sent to %d peer(s)" % [cmd, sent])
	return true

func _emit_rejected(cmd: String, sender: int, reason: String) -> void:
	_rejected_commands += 1
	if _time - _reject_emit_last < (1.0 / float(MAX_REJECT_EMITS_PER_SEC)):
		_reject_suppressed += 1
		return
	_reject_emit_last = _time
	var safe_cmd: String = cmd.left(64)
	_note("NET-WARN", "command rejected: '%s' from %d (%s)" % [safe_cmd, sender, reason])
	command_rejected.emit(safe_cmd, sender, reason)
	if ModLoader != null:
		ModLoader.publish("modnet.command_rejected", {"cmd": safe_cmd, "sender": sender, "reason": reason})

func _handle_command(identity: int, msg: Dictionary) -> void:
	## Incoming `cmd` gate — validation order: envelope types -> sender is host & synced
	## -> dedupe -> allowlist -> safe args -> rate limit -> invoke. (F-14)
	var cmd_raw = msg.get("cmd", "")
	var args = msg.get("args", {})
	var mid = msg.get("mid", 0)
	if !(cmd_raw is String) or !(args is Dictionary) or !(mid is int) or int(mid) <= 0:
		_emit_rejected(str(cmd_raw) if cmd_raw is String else "", identity, "malformed command envelope")
		return
	var cmd: String = str(cmd_raw)
	if identity != _host_id():
		_emit_rejected(cmd, identity, "sender is not the host")
		return
	if !bool(_peers.get(identity, {}).get("synced", false)):
		_emit_rejected(cmd, identity, "sender not synced")
		return
	if _is_duplicate("cmd", identity, identity, "", int(mid)):
		return
	if cmd.length() == 0 or cmd.length() > 48 or !_is_safe_name(cmd) or !_commands.has(cmd):
		_emit_rejected(cmd, identity, "command not in allowlist")
		return
	if !_is_safe_value(args, 0):
		_emit_rejected(cmd, identity, "args failed validation")
		return
	if !_allow_window(_cmd_window, identity, 1.0, MAX_CMD_PER_SEC):
		_emit_rejected(cmd, identity, "rate limited")
		return
	var owner := str(_commands[cmd].get("owner", ""))
	if _invoke_command(cmd, args, identity, false):
		_count_network(owner, "received", encode_message(msg).size())

func _invoke_command(cmd: String, args: Dictionary, sender: int, local_call: bool) -> bool:
	if !_commands.has(cmd):
		return false
	var def: Dictionary = _commands[cmd]
	var handler: Callable = def.get("handler", Callable())
	if !handler.is_valid():
		return false
	if !_owner_active(str(def.get("owner", ""))):
		if !local_call:
			_emit_rejected(cmd, sender, "owning mod is disabled")
		return false
	if !local_call and !_peer_contract_allows(sender, str(def.get("owner", ""))):
		_emit_rejected(cmd, sender, "peer does not satisfy owning mod compatibility requirements")
		return false
	handler.call(args.duplicate(true), sender)
	_note("NET", "command '%s' invoked (sender %d%s)" % [cmd, sender, ", local" if local_call else ""])
	command_received.emit(cmd, args.duplicate(true), sender)
	return true

func get_rejected_command_count() -> int:
	return _rejected_commands


# ================================================================ snapshots (late join)

func add_snapshot_provider(key: String, provider: Callable, owner: String = "") -> void:
	## Host side: provider() returns a safe value published in snapshots to joining clients.
	if !(key is String) or key.is_empty() or key.length() > 64 or !_is_safe_name(key):
		return
	if owner.is_empty() and !_test_mode:
		_warn("add_snapshot_provider('%s') refused: owner id required." % key)
		return
	if !provider.is_valid():
		_warn("add_snapshot_provider('%s') refused: invalid provider." % key)
		return
	if _snapshot_providers.has(key):
		var existing_owner: String = str(_snapshot_providers[key].get("owner", ""))
		if !existing_owner.is_empty() and existing_owner != owner:
			_warn("add_snapshot_provider('%s') refused: owned by '%s'." % [key, existing_owner])
			return
	_snapshot_providers[key] = {"provider": provider, "owner": owner}
	_note("NET", "snapshot provider '%s' (owner '%s')" % [key, owner])

func remove_snapshot_provider(key: String, owner: String = "__any__") -> void:
	if !_snapshot_providers.has(key):
		return
	var existing_owner: String = str(_snapshot_providers[key].get("owner", ""))
	if owner != "__any__" and !existing_owner.is_empty() and existing_owner != owner:
		return
	_snapshot_providers.erase(key)

func add_snapshot_consumer(key: String, consumer: Callable, owner: String = "") -> void:
	## Client side: consumer(value) runs when a snapshot contains this key.
	if !(key is String) or key.is_empty() or key.length() > 64 or !_is_safe_name(key):
		return
	if owner.is_empty() and !_test_mode:
		_warn("add_snapshot_consumer('%s') refused: owner id required." % key)
		return
	if !consumer.is_valid():
		return
	if !_snapshot_consumers.has(key):
		_snapshot_consumers[key] = []
	for existing in _snapshot_consumers[key]:
		if existing.get("consumer") == consumer:
			return
	_snapshot_consumers[key].append({"consumer": consumer, "owner": owner})
	_note("NET", "snapshot consumer '%s' (owner '%s')" % [key, owner])

func remove_snapshot_consumer(key: String, consumer: Callable = Callable(), owner: String = "__any__") -> void:
	if !_snapshot_consumers.has(key):
		return
	if !consumer.is_valid():
		if owner == "__any__":
			_snapshot_consumers.erase(key)
			return
		var keep0: Array = []
		for entry in _snapshot_consumers[key]:
			if str(entry.get("owner", "")) != owner:
				keep0.append(entry)
		if keep0.is_empty():
			_snapshot_consumers.erase(key)
		else:
			_snapshot_consumers[key] = keep0
		return
	var keep: Array = []
	for entry in _snapshot_consumers[key]:
		if entry.get("consumer") == consumer and (owner == "__any__" or str(entry.get("owner", "")) == owner):
			continue
		keep.append(entry)
	if keep.is_empty():
		_snapshot_consumers.erase(key)
	else:
		_snapshot_consumers[key] = keep

func request_snapshot() -> bool:
	## Client side: ask the modded host for a late-join snapshot.
	var host: int = _host_id()
	if host == 0 or host == _self_id():
		return false
	if !bool(_peers.get(host, {}).get("synced", false)):
		return false
	var requested: bool = _send_env(host, {"t": "snap_request", "mid": _next_mid()})
	if requested:
		_note("NET", "snapshot requested from host %d" % host)
	return requested

func send_snapshot_to(peer_id: int) -> bool:
	return _send_snapshot_to(peer_id, {})

func _send_snapshot_to(peer_id: int, only_owners: Dictionary) -> bool:
	if !_is_local_host():
		return false
	if peer_id <= 0 or peer_id == _self_id():
		return false
	if !bool(_peers.get(peer_id, {}).get("synced", false)):
		return false
	var data: Dictionary = {}
	var budget: int = MAX_SNAPSHOT_BYTES - 256
	for key in _snapshot_providers.keys():
		var def: Dictionary = _snapshot_providers[key]
		if !only_owners.is_empty() and !only_owners.has(def.get("owner", "")):
			continue
		if !_owner_active(str(def.get("owner", ""))) or !_peer_contract_allows(peer_id, str(def.get("owner", ""))):
			continue
		var provider: Callable = def.get("provider", Callable())
		if !provider.is_valid():
			continue
		var value = provider.call()
		if !_is_safe_value(value, 0):
			_warn("snapshot provider '%s' returned an unsafe value — skipped." % str(key))
			continue
		var vbytes: PackedByteArray = var_to_bytes(value)
		var key_cost: int = var_to_bytes(str(key)).size() + 8
		if vbytes.size() + key_cost > budget:
			_warn("snapshot provider '%s' too large — skipped." % str(key))
			continue
		budget -= vbytes.size() + key_cost
		data[str(key)] = value
	if !only_owners.is_empty() and data.is_empty():
		return false
	var envelope: Dictionary = {"p": PROTO_MAGIC, "v": PROTO_VERSION, "t": "snap", "mid": _next_mid(), "data": data}
	var bytes: PackedByteArray = encode_message(envelope)
	if bytes.size() > MAX_PACKET_BYTES:
		_warn("snapshot too large (%d bytes) — not sent." % bytes.size())
		return false
	_send_raw(peer_id, bytes)
	_count_network("", "sent", bytes.size())
	_note("NET", "snapshot sent to peer %d (%d key(s), %d bytes)" % [peer_id, data.size(), bytes.size()])
	return true

func _handle_snapshot(identity: int, msg: Dictionary) -> void:
	if identity != _host_id():
		return
	if !bool(_peers.get(identity, {}).get("synced", false)):
		return
	var mid = msg.get("mid", 0)
	if !(mid is int) or int(mid) <= 0:
		return
	if _is_duplicate("snap", identity, identity, "", int(mid)):
		return
	var data = msg.get("data", {})
	if !(data is Dictionary) or !_is_safe_value(data, 0):
		return
	_count_network("", "received", encode_message(msg).size())
	_note("NET", "snapshot received from host %d (%d key(s))" % [identity, data.size()])
	snapshot_received.emit(data.duplicate(true))
	for key in data.keys():
		if !_snapshot_consumers.has(key):
			continue
		for entry in _snapshot_consumers[key].duplicate():
			if !(entry is Dictionary) or !_owner_active(str(entry.get("owner", ""))):
				continue
			if !_peer_contract_allows(identity, str(entry.get("owner", ""))):
				continue
			var consumer: Callable = entry.get("consumer", Callable())
			if consumer.is_valid():
				var value = data[key]
				consumer.call(value.duplicate(true) if (value is Dictionary or value is Array) else value)
	if ModLoader != null:
		ModLoader.publish("modnet.snapshot", data.duplicate(true))


# ================================================================ validation helpers

func _is_safe_name(s: String) -> bool:
	## Names: [A-Za-z0-9_.:-] (topics, caps, mod ids, kinds).
	if s.is_empty():
		return false
	for ch in s:
		var ok: bool = (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-" or ch == "." or ch == ":"
		if !ok:
			return false
	return true

func _is_plain_name(s: String) -> bool:
	## Node / event ids: [A-Za-z0-9_-] only (no dots/colons → no node-name collisions).
	if s.is_empty():
		return false
	for ch in s:
		var ok: bool = (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-"
		if !ok:
			return false
	return true

func _safe_node_name(s: String) -> String:
	var out: String = ""
	for ch in s:
		var ok: bool = (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-"
		out += ch if ok else "_"
	return out

func _is_safe_value(value, depth: int, budget = null) -> bool:
	## Allowlist of plain, finite data types for anything sent or received over the wire.
	if budget == null:
		budget = [MAX_SAFE_VISITS]
	budget[0] = int(budget[0]) - 1
	if budget[0] < 0:
		return false
	if depth > MAX_SAFE_DEPTH:
		return false
	if value == null or value is bool or value is int:
		return true
	if value is float:
		return is_finite(value)
	if value is String:
		return value.length() <= MAX_STRING_LEN
	if value is Vector2 or value is Vector3 or value is Vector4:
		return value.is_finite()
	if value is Quaternion:
		return value.is_finite()
	if value is Color:
		return is_finite(value.r) and is_finite(value.g) and is_finite(value.b) and is_finite(value.a)
	if value is PackedByteArray:
		return value.size() <= 8192
	if value is Array:
		if value.size() > MAX_SAFE_ITEMS:
			return false
		for item in value:
			if !_is_safe_value(item, depth + 1, budget):
				return false
		return true
	if value is Dictionary:
		if value.size() > MAX_SAFE_ITEMS:
			return false
		for k in value.keys():
			if !(k is String) or k.length() > 128:
				return false
			if !_is_safe_value(value[k], depth + 1, budget):
				return false
		return true
	return false
