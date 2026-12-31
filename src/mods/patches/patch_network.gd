extends "res://multiplayer/network.gd"
## @autoload Network
## ModLoader runtime patch for the vanilla Network autoload.
## The game's own source files are NOT modified: ModLoader swaps the script on the live
## /root/Network instance at boot (see ModLoader._install_network_patch) and copies the
## instance's state across. Overrides below then take effect for every caller.
##
## Fixes:
##  1. is_member_host / is_member_trusted fall back to the cached lobby_host_id when Steam
##     returns a 0 owner after dropping the host from lobby membership mid-match, so host
##     authority (bullets, admin-menu spawns, item spawns) keeps working.
##  2. _on_lobby_chat_update: ignores stale/foreign lobby ids and spurious self-leave
##     events (host was being kicked out of its own live lobby + "Lobby host disconnected."
##     modal), exits quietly on real host loss, and closes the P2P session on a real leave
##     (Steam.closeSessionWithUser) like vanilla does.
##  3. popup_warning: the two lobby disconnection modals are routed to non-blocking
##     Overlay toasts.
##  4. Leave packet receipt, host forwarding and member cleanup to the game's Network.
##  5. Clear per-session state when a member or the local player leaves.

func popup_warning(reason: String = "") -> void:
	if reason == "Lobby host disconnected." or reason == "Lobby no longer exists.":
		Overlay.add_tip_to_queue(reason, true)
		print("WARNING (toast): ", reason)
		Globals.hide_buffering_screen()
		return
	Globals.hide_buffering_screen()
	Globals.main.warning_label.text = reason
	Globals.main.warning_popup.visible = true
	print("WARNING : ", reason)

func is_member_host(member_id: int):
	if is_offline_lobby:
		return true
	var owner: int = Steam.getLobbyOwner(lobby_id)
	if owner == 0:
		owner = lobby_host_id
	return member_id == owner

func is_member_trusted(member_id: int):
	if is_offline_lobby:
		return true
	var owner: int = Steam.getLobbyOwner(lobby_id)
	if owner == 0:
		owner = lobby_host_id
	return member_id == owner or member_id == steam_id

func send(target_id: int, node, method: String, arguments: Array = [], channel: CHANNEL = CHANNEL.MAIN):
	## Mod-item RPCs (nodes tagged "mod_item" by ModNet.spawn_item) are addressed only to
	## the local node and to synced peers that run the item's pack. Vanilla / packless
	## clients never receive RPCs for nodes they do not have, so they stay untouched.
	## A stale deferred/queued call on an already freed node is dropped quietly (vanilla
	## would raise a type error here and stall the caller's action queue).
	if node == null or !is_instance_valid(node) or !(node is Node):
		return
	if node.has_meta("mod_item"):
		_send_mod_item(target_id, node, method, arguments, channel)
		return
	super.send(target_id, node, method, arguments, channel)

func _send_mod_item(target_id: int, node: Node, method: String, arguments: Array, channel: CHANNEL) -> void:
	var owner_mod: String = str(node.get_meta("mod_item"))
	var mn = get_node_or_null("/root/ModNet")
	var pack_peers: Array = mn.get_owner_peers(owner_mod) if mn != null and mn.has_method("get_owner_peers") else []
	var want_local: bool = false
	var remote: Array = []
	var host_id: int = get_host_member_id()
	if target_id == 0 or target_id == -1:
		want_local = target_id == 0 and (is_offline_lobby or lobby_verified_members.has(steam_id))
		remote = pack_peers.duplicate()
	elif target_id == 1:
		if host_id == steam_id:
			want_local = true
		elif host_id != 0 and pack_peers.has(host_id):
			remote = [host_id]
	elif target_id == steam_id:
		want_local = true
	elif pack_peers.has(target_id):
		remote = [target_id]
	if want_local:
		if paused and channel != CHANNEL.DISPLAY:
			try_again_buffer.append({"node_path": node.get_path(), "method": method, "arguments": arguments, "message_sender": steam_id, "attempts": 0})
		else:
			node.callv(method, [steam_id] + arguments)
	if is_offline_lobby:
		return
	for id in remote:
		if int(id) != steam_id:
			super.send(int(id), node, method, arguments, channel)

func _on_lobby_chat_update(this_lobby_id: int, change_id: int, making_change_id: int, chat_state: int) -> void:
	if this_lobby_id != lobby_id:
		return
	var leave_mask: int = Steam.CHAT_MEMBER_STATE_CHANGE_LEFT | Steam.CHAT_MEMBER_STATE_CHANGE_DISCONNECTED
	var leaving: bool = (chat_state & leave_mask) != 0
	if leaving and change_id == steam_id:
		_handle_self_leave(this_lobby_id, making_change_id, chat_state)
		return
	if leaving and is_host:
		Globals.suspicious_members.erase(change_id)
	# Steam can combine flags. Vanilla expects a single state for disconnect cleanup.
	if leaving:
		chat_state = Steam.CHAT_MEMBER_STATE_CHANGE_DISCONNECTED if chat_state & Steam.CHAT_MEMBER_STATE_CHANGE_DISCONNECTED else Steam.CHAT_MEMBER_STATE_CHANGE_LEFT
	super._on_lobby_chat_update(this_lobby_id, change_id, making_change_id, chat_state)

func _handle_self_leave(this_lobby_id: int, making_change_id: int, chat_state: int) -> void:
	# Steam reported ourselves as left/disconnected from the lobby.
	var owner_now: int = Steam.getLobbyOwner(this_lobby_id)
	print("[ModLoader/patch] self-leave event: state=%d making=%d isLobby=%s owner=%s members=%d" % [chat_state, making_change_id, str(Steam.isLobby(this_lobby_id)), str(owner_now), Steam.getNumLobbyMembers(this_lobby_id)])
	if Steam.isLobby(this_lobby_id):
		if owner_now == steam_id or (owner_now == 0 and is_host):
			# Steam blipped the host out of its own lobby while it still owns it:
			# keep the local session authoritative (is_member_host falls back to lobby_host_id).
			print("[ModLoader/patch] ignored spurious self-leave — keeping host session alive")
			lobby_host_id = steam_id
			is_host = true
			if !lobby_members.has(steam_id):
				lobby_members.append(steam_id)
			return
		if !is_host:
			print("[ModLoader/patch] ignored spurious self-leave (still in lobby)")
			return
		# Steam really transferred ownership to another member: we can no longer be host.
		print("[ModLoader/patch] Steam moved lobby ownership to %s — leaving lobby." % str(owner_now))
		leave_lobby()
		Overlay.add_tip_to_queue("Steam moved lobby ownership — returned to the menu.", true)
		return
	print("[ModLoader/patch] own lobby membership lost (state=%d) — leaving quietly." % chat_state)
	leave_lobby()
	Overlay.add_tip_to_queue("Disconnected from the Steam lobby.", true)
	return

func leave_lobby() -> void:
	super.leave_lobby()
	# Kicks are per-lobby; vanilla never cleared this list, so a kicked member stayed
	# excluded from lobby_members (and flagged as kicked on every packet) for the rest
	# of the host process, even in a brand new lobby.
	lobby_kicked_members.clear()
	if Globals != null:
		Globals.suspicious_members.clear()
