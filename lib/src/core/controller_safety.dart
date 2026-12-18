part of 'chat_component_controller.dart';

/// Trust & Safety, blocking, room policy and shared links of
/// [ChatComponentController] (web delta 2612).
extension ChatControllerSafety on ChatComponentController {
  /// Sensitive media reveals, age, suspended peers, blocked users.
  TrustSafetyRuntime get trustSafety => _ts;

  void _wireSafety(XmppClient xmpp) {
    xmpp.onModeration = _handleModeration;
  }

  // --- moderation (F4, F5) --------------------------------------------------

  void _handleModeration(ParsedModerationNotice notice) {
    final action = normalizeModerationAction(notice.action);
    if (action == null && !notice.maskName) return;
    final ids = <String>{
      if ((notice.stanzaId ?? '').isNotEmpty) notice.stanzaId!,
      if ((notice.originId ?? '').isNotEmpty) notice.originId!,
    };
    final user = (notice.user ?? '').toLowerCase();
    bool isTarget(ChatMessage m) {
      if (m.id == 'delimiter-new') return false;
      if (ids.isNotEmpty) {
        return ids.contains(m.id) || (m.xmppId != null && ids.contains(m.xmppId));
      }
      return user.isNotEmpty &&
          localPart(m.user.xmppUsername ?? m.user.id).toLowerCase() == user;
    }

    final targets = <ChatMessage>[];
    _updateMessagesWhere(notice.roomJid, isTarget, (m) {
      targets.add(m);
      return applyModerationToMessage(
        m,
        action ?? ModerationAction.masked,
        category: notice.category,
        by: notice.by,
        maskName: notice.maskName,
      );
    });
    _recalculateUnread();
    if (action != ModerationAction.restore) return;
    final refetch = targets
        .where((m) =>
            m.senderMasked ||
            m.moderation?.action == 'hidden' ||
            m.moderation?.action == 'deleted')
        .map((m) => m.id)
        .where(OnDemandScheduler.canAsk)
        .toSet();
    if (refetch.isNotEmpty) {
      unawaited(_refreshModerated(notice.roomJid, refetch));
    }
  }

  /// Re-reads restored messages from MAM and replaces only the stored
  /// copies with the same id (web refreshArchivedMessages): 50 per page, at
  /// most 4 pages.
  Future<void> _refreshModerated(String roomJid, Set<String> ids) async {
    final xmpp = _xmpp;
    if (xmpp == null) return;
    final sorted = ids.map(BigInt.parse).toList()..sort();
    var cursor = (sorted.first - BigInt.one).toString();
    final max = sorted.last;
    final fresh = <String, ChatMessage>{};
    for (var page = 0; page < 4; page++) {
      final result = await xmpp.requestHistory(
        roomJid: roomJid,
        max: 50,
        afterId: cursor,
        deliver: false,
      );
      for (final m in result.messages) {
        if (ids.contains(m.id)) fresh[m.id] = m;
      }
      final last = result.last;
      if (result.complete || last == null || last == cursor) break;
      final lastValue = BigInt.tryParse(last);
      if (lastValue == null || lastValue >= max) break;
      cursor = last;
    }
    if (fresh.isEmpty || _disposed) return;
    _updateMessagesWhere(roomJid, (m) => fresh.containsKey(m.id), (m) {
      final f = fresh[m.id]!;
      return f.copyWith(
        reactions: m.reactions,
        receivedBy: m.receivedBy,
        xmppId: f.xmppId ?? m.xmppId,
      );
    });
  }

  // --- own account suspended / archived (F7) --------------------------------

  void _onAccountBlocked(AccountBlockedInfo info) {
    if (_disposed) return;
    _accountBlockedFor ??= state.value.user?.xmppUsername;
    _apiClient.auth.stopProactive();
    final xmpp = _xmpp;
    _xmpp = null;
    unawaited(xmpp?.disconnect());
    state.value = state.value.copyWith(
      accountBlocked: info,
      isLoading: false,
      globalLoading: false,
    );
    try {
      config.onAccountBlocked?.call(info);
    } catch (e) {
      _log(ChatLogLevel.warn, ChatLogCategory.system,
          'onAccountBlocked threw: $e');
    }
  }

  /// A different user signing in clears the block; the same user keeps it.
  void _resetAccountBlockFor(ChatUser user) {
    final key = user.xmppUsername ?? user.username ?? '';
    if (_apiClient.accountBlocked == null) return;
    if (_accountBlockedFor == null) {
      _accountBlockedFor = key;
      return;
    }
    if (_accountBlockedFor == key) return;
    _apiClient.accountBlocked = null;
    _accountBlockedFor = null;
    state.value = state.value.copyWith(clearAccountBlocked: true);
  }

  // --- blocked users (F8) ---------------------------------------------------

  bool get userBlockEnabled => config.userBlockEnabled;

  /// A message of a blocked user (never mine): shown as a muted row and
  /// never counted as unread.
  bool isBlockedSender(ChatMessage m) =>
      userBlockEnabled &&
      !isOwnMessage(m) &&
      _ts.isBlocked(m.user.xmppUsername ?? m.user.id);

  /// RN blockAccountOf: `<appId>_<local>` when [peer] has no underscore.
  String _blockAccountOf(String peer) {
    final local = localPart(peer);
    if (local.contains('_')) return local;
    final mine = _myWireLocal;
    final cut = mine.indexOf('_');
    return cut > 0 ? '${mine.substring(0, cut)}_$local' : local;
  }

  /// Blocks [peer] (xmpp username): server first, then hides our private
  /// chats with them. Throws on failure (the caller shows
  /// `toast.blockFailed`).
  Future<void> blockUser(String peer) async {
    if (!userBlockEnabled) return;
    await roomActions.blockUser(_blockAccountOf(peer));
    _ts.addBlocked(peer);
    String? reportIn;
    for (final room in List<ChatRoom>.of(state.value.rooms)) {
      if (room.type != 'private') continue;
      final other = privatePeerOf(room);
      if (other != null && blockedIdOf(other) == blockedIdOf(peer)) {
        reportIn ??= room.jid;
        final wasSelected = state.value.selectedRoomJid == room.jid;
        _removeRoomLocally(room.jid);
        final next = state.value.rooms.firstOrNull;
        if (wasSelected && next != null && config.disableRooms != true) {
          unawaited(selectRoom(next.jid));
        }
      }
    }
    _recalculateUnread();
    // RN (App Store 1.2): moderators are told to review the blocked user.
    if (reportIn != null) {
      unawaited(roomActions
          .reportRoom(localPart(reportIn),
              category: 'other', text: 'Blocked user: $peer')
          .catchError((Object _) {}));
    }
  }

  /// Unblocks [peer] and re-reads the room list to bring the chats back.
  Future<void> unblockUser(String peer) async {
    await roomActions.unblockUser(_blockAccountOf(peer));
    _ts.removeBlocked(peer);
    try {
      final rooms = await _roomsService.getRooms();
      final known = state.value.rooms.map((r) => r.jid).toSet();
      final add = rooms.where((r) => !known.contains(r.jid)).toList();
      if (add.isNotEmpty) {
        state.value = state.value
            .copyWith(rooms: <ChatRoom>[...state.value.rooms, ...add]);
      }
    } catch (_) {}
    _recalculateUnread();
  }

  /// Login hydration: `GET /v1/chats/blocked` once per user and token.
  Future<void> _hydrateBlockedUsers() async {
    if (!userBlockEnabled) return;
    final fromList = _roomsService.lastBlockedUsers;
    if (fromList != null) _ts.setBlocked(fromList);
    final user = state.value.user;
    final key = '${user?.xmppUsername}|${user?.token}';
    if (user == null || key == _blockedHydratedFor) return;
    _blockedHydratedFor = key;
    try {
      _ts.setBlocked(await roomActions.blockedUsers());
      _recalculateUnread();
    } catch (_) {
      _blockedHydratedFor = null;
    }
  }

  // --- suspended peers (F6) -------------------------------------------------

  /// The other member of a 1:1 room, or null.
  String? privatePeerOf(ChatRoom room) {
    if (room.type != 'private') return null;
    final me = _myLocal;
    for (final m in room.members) {
      final local = localPart(m.xmppUsername);
      if (local.isNotEmpty && local.toLowerCase() != me) return m.xmppUsername;
    }
    return null;
  }

  /// A 1:1 room whose peer is suspended: no composer, no calls.
  bool isPeerSuspendedRoom(ChatRoom room) {
    if (config.disableSuspendedPeers == true) return false;
    return _ts.isSuspended(privatePeerOf(room));
  }

  /// Looks up the peers of every private room and the senders of [roomJid].
  void watchSuspendedPeers({String? roomJid}) {
    if (config.disableSuspendedPeers == true) return;
    final names = <String>[
      for (final room in state.value.rooms)
        if (privatePeerOf(room) != null) privatePeerOf(room)!,
      if (roomJid != null) ...<String>[
        for (final m in _roomOf(roomJid)?.members ?? const <ChatRoomMember>[])
          m.xmppUsername,
        for (final m in state.value.messagesByRoom[roomJid] ??
            const <ChatMessage>[])
          if (!m.system && !m.senderMasked) m.user.xmppUsername ?? '',
      ],
    ];
    _ts.watch(names);
  }

  // --- room policy (F9, F10, F14, F15) --------------------------------------

  /// Web hides Report for room moderators.
  bool canReportRoom(ChatRoom room) => !room.canManage;

  /// Web canLeaveRoom: an app room from `defaultRooms` is left only when
  /// it is `removable`.
  bool canLeaveRoom(ChatRoom room) {
    final jid = room.jid.split('/').first.toLowerCase();
    if (jid.isEmpty) return true;
    for (final r in config.defaultRooms ?? const <ChatRoom>[]) {
      if (r.jid.split('/').first.toLowerCase() == jid) return r.removable;
    }
    return true;
  }

  /// Moderators of group and public rooms may delete and rename them.
  bool canManageRoomInfo(ChatRoom room) =>
      room.canManage &&
      room.type != 'private' &&
      config.disableRoomConfig != true;

  // --- room access and shared links (F17, F18) ------------------------------

  /// Web getRoomAccess: disco#info of [roomJid]. Never throws.
  Future<RoomAccess> getRoomAccess(String roomJid) async =>
      await _xmpp?.getRoomAccess(roomJid) ?? RoomAccess.unknown;

  /// The chat link in [url], or null for any other URL.
  ChatLinkTarget? chatLinkTarget(String url) =>
      parseChatLink(url, conference: _conferenceHost);

  /// Opens a shared chat link in place (web b3de5b19). Returns false when
  /// [url] is not a chat link, so the caller opens it externally.
  Future<bool> openChatLink(String url) async {
    final target = chatLinkTarget(url);
    if (target == null) return false;
    final jid = target.roomJid;
    if (_roomOf(jid) == null) {
      await _adoptRoom(ChatRoom(jid: jid), event: ChatRoomEventType.joined);
      unawaited(_reconcileLinkedRoom(jid));
    }
    await selectRoom(jid);
    final messageId = target.messageId;
    if (messageId != null) {
      await jumpToMessage(roomJid: jid, ids: <String>[messageId]);
    }
    return true;
  }

  /// A room joined by link: `/chats/my` first, then the single-room GET,
  /// retried after 1, 2.5, 5 and 8 s.
  Future<void> _reconcileLinkedRoom(String jid) async {
    final name = localPart(jid);
    for (final delayMs in const <int>[0, 1000, 2500, 5000, 8000]) {
      if (delayMs > 0) await Future<void>.delayed(Duration(milliseconds: delayMs));
      if (_disposed || _roomOf(jid) == null) return;
      try {
        final rooms = await _roomsService.getRooms();
        final listed = rooms.where((r) => r.jid == jid).firstOrNull;
        if (listed != null) {
          _updateRoom(jid, (r) => r.copyWith(
                title: listed.title,
                type: listed.type,
                members: listed.members,
                usersCnt: listed.usersCnt,
                picture: listed.picture,
                description: listed.description,
              ));
          return;
        }
        final api = _unwrapRoom(await roomActions.roomByName(name));
        _updateRoom(jid, (r) => applyChatMeta(r, api, myLocal: _myLocal));
        return;
      } catch (_) {
        // try again later
      }
    }
  }

  // --- peer avatar (F21) ----------------------------------------------------

  /// Picture of a 1:1 room without its own icon: the peer's photo.
  String? peerAvatarOf(ChatRoom room) {
    if ((room.picture ?? '').isNotEmpty || room.type != 'private') return null;
    final me = _myLocal;
    for (final m in room.members) {
      if (localPart(m.xmppUsername).toLowerCase() == me) continue;
      if (m.profileImage.isNotEmpty) return m.profileImage;
    }
    return null;
  }
}

extension _SafetyRoomLookup on ChatComponentController {
  ChatRoom? _roomOf(String roomJid) =>
      state.value.rooms.where((r) => r.jid == roomJid).firstOrNull;
}
