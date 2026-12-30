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
##  4. read_direct_display / read_messages: traffic from senders who are not verified
##     lobby members (in-flight packets racing a leave / kick, or strangers) is dropped
##     silently instead of calling Globals.add_suspicion() per packet. Vanilla counted
##     every display packet + every RPC_ping from a just-departed member as a strike:
##     one queued bone-sync burst (500 packets) + pings = 513 strikes, auto-banning a
##     vanilla friend at 8 and writing them into settings_banned_users for good.
##  5. leave_lobby / member leave: clears lobby_kicked_members (vanilla never did, so a
##     kicked member stayed filtered out of get_lobby_members() in every later lobby the
##     same host process opened) and clears/prunes Globals.suspicious_members so strikes
##     are per-session (the Globals patch's add_suspicion is the accounting chokepoint).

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

func read_direct_display():
	## Vanilla counterpart minus the per-packet suspicion. The unreliable DISPLAY channel
	## carries bone/prop sync every frame; when a member leaves, packets already in flight
	## (or queued before the session closes) arrive while they are no longer verified.
	## Vanilla calls Globals.add_suspicion() for each, so 8 queued packets = auto-ban + a
	## permanent settings_banned_users entry for an innocent vanilla friend. Drop quietly.
	var messages: Array = Steam.receiveMessagesOnChannel(CHANNEL.DISPLAY, MESSAGE_READ_LIMIT)
	if messages.is_empty():
		return
	for message in messages:
		if message.is_empty() or message == null:
			push_warning("Read an empty message with non-zero size!")
			continue
		if paused:
			continue
		var payload: Dictionary = bytes_to_var(message.payload)
		var message_sender: int = message.identity
		if !lobby_verified_members.has(message_sender) or lobby_kicked_members.has(message_sender):
			continue
		var node: MultiVector3Networker = get_node_or_null(payload.node_path)
		var contents = payload.contents
		if !is_instance_valid(node):
			continue
		node.RPC_recieve_data(message_sender, contents)

func read_messages(channel: CHANNEL):
	## Vanilla counterpart where unverified / kicked senders and failed verify_read calls
	## are dropped silently (never applied) instead of piling up Globals.add_suspicion()
	## strikes against a member whose leave event raced their last RPCs.
	var messages: Array = Steam.receiveMessagesOnChannel(channel, MESSAGE_READ_LIMIT)
	if messages.is_empty():
		return
	for message in messages:
		if message.is_empty() or message == null:
			push_warning("Read an empty message with non-zero size!")
			continue
		if message.payload == null or message.payload.is_empty():
			continue
		var payload: Dictionary = {}
		if channel == CHANNEL.HEAVY:
			payload = bytes_to_var(message.payload.decompress_dynamic(-1, FileAccess.COMPRESSION_FASTLZ))
		else:
			payload = bytes_to_var(message.payload)
		var message_sender: int = message.identity
		var message_number: int = message.message_number
		var node = get_node_or_null(payload.node_path)
		var method = payload.method
		var arguments = [message_sender] + payload.arguments
		if payload.node_path == null or method == null or arguments == null:
			continue
		if channel == CHANNEL.CONSTANT and !always_permitted_methods_constant.has(method):
			push_error("Tring to call method '%s' in constant channel (not allowed)." % [method])
			continue
		if !lobby_verified_members.has(message_sender) and !always_permitted_methods.has(method):
			continue
		if lobby_kicked_members.has(message_sender):
			continue
		if paused and channel != CHANNEL.CONSTANT:
			if channel != CHANNEL.DISPLAY and channel != CHANNEL.COMMUNICATION:
				print("Node '%s' WAS found trying to call method '%s' with '%s', but network events are paused!" % [payload.node_path, method, arguments])
				payload.message_sender = message_sender
				payload.attempts = 0
				try_again_buffer.append(payload)
			continue
		if !node:
			if channel != CHANNEL.DISPLAY and channel != CHANNEL.COMMUNICATION:
				push_error("Node '%s' not found while trying to call method '%s' with '%s'." % [payload.node_path, method, arguments])
				payload.message_sender = message_sender
				payload.attempts = 0
				try_again_buffer.append(payload)
			continue
		if !verify_read(node, method, arguments):
			continue
		node.callv(method, arguments)

func _on_lobby_chat_update(this_lobby_id: int, change_id: int, making_change_id: int, chat_state: int) -> void:
	if this_lobby_id != lobby_id:
		return
	var changer_name: String = Steam.getFriendPersonaName(change_id)
	var final_message: String = ""
	var leave_mask: int = Steam.CHAT_MEMBER_STATE_CHANGE_LEFT | Steam.CHAT_MEMBER_STATE_CHANGE_DISCONNECTED
	if chat_state & Steam.CHAT_MEMBER_STATE_CHANGE_ENTERED:
		final_message = "%s joined." % changer_name
	elif chat_state & leave_mask:
		print("leaver: %s. host: %s" % [change_id, lobby_host_id])
		if change_id == steam_id:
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
		if is_host:
			var player: Player = Globals.get_player_by_id(change_id)
			if player and player.avatar:
				if player.avatar is Human:
					var all_items: Array[Item] = player.avatar.inventory.get_all_items()
					for item: Item in all_items:
						send(0, item, "RPC_detach", [0.0, Vector3.ZERO, true])
					send(0, player.avatar, "RPC_kill")
					Globals.remove_human(player.avatar)
				elif player.avatar is SecurityCameraNavigator or player.avatar is LevelCamera:
					Globals.remove_object(player.avatar)
			if lobby_verified_members.has(change_id):
				lobby_verified_members.erase(change_id)
				send(0, self, "RPC_update_verified_members", [lobby_verified_members])
			if lobby_waitlisted_members.has(change_id):
				lobby_waitlisted_members.erase(change_id)
			Globals.remove_player(change_id)
			Globals.suspicious_members.erase(change_id)
		if change_id == lobby_host_id:
			leave_lobby()
			popup_warning("Lobby host disconnected.")
		# vanilla closes the P2P session here; without it a leaver's client keeps pinging
		# the host over the lingering session (each RPC_ping was another suspicion strike)
		Steam.closeSessionWithUser(change_id)
		lobby_kicked_members.erase(change_id)
		final_message = "%s left." % changer_name
	elif chat_state & Steam.CHAT_MEMBER_STATE_CHANGE_KICKED:
		final_message = "%s was kicked." % changer_name
	elif chat_state & Steam.CHAT_MEMBER_STATE_CHANGE_BANNED:
		final_message = "%s was banned." % changer_name
	else:
		final_message = "%s was changed." % changer_name
	print_rich("[color=red][b]%s[/b][/color]" % final_message)
	determine_host()
	get_lobby_members()

func leave_lobby() -> void:
	super.leave_lobby()
	# Kicks are per-lobby; vanilla never cleared this list, so a kicked member stayed
	# excluded from lobby_members (and flagged as kicked on every packet) for the rest
	# of the host process, even in a brand new lobby.
	lobby_kicked_members.clear()
	if Globals != null:
		Globals.suspicious_members.clear()
