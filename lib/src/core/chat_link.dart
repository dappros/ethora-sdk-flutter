// Shared chat links (web helpers/chatLinkTarget.ts): an http(s) URL with
// `chatId` or `qrChatId` opens that room in place, optionally at
// `messageId` / `msgId`.

class ChatLinkTarget {
  const ChatLinkTarget({required this.roomJid, this.messageId});
  final String roomJid;
  final String? messageId;
}

/// Null when [url] is not a chat link. A value without `@` gets
/// `@<conference>`; no conference means no chat link.
ChatLinkTarget? parseChatLink(String url, {required String conference}) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return null;
  }
  String? first(List<String> keys) {
    for (final k in keys) {
      final v = (uri.queryParameters[k] ?? '').trim();
      if (v.isNotEmpty) return v;
    }
    return null;
  }

  final id = first(const <String>['chatId', 'qrChatId']);
  if (id == null) return null;
  String jid;
  final at = id.indexOf('@');
  if (at > 0 && at < id.length - 1) {
    jid = id;
  } else if (at >= 0) {
    return null;
  } else {
    if (conference.isEmpty) return null;
    jid = '$id@$conference';
  }
  return ChatLinkTarget(
    roomJid: jid,
    messageId: first(const <String>['messageId', 'msgId']),
  );
}

/// Web getRoomAccess result.
enum RoomAccess { open, membersOnly, notFound, unknown }

/// disco#info features to an access level.
RoomAccess roomAccessFromFeatures(Iterable<String> features) {
  final set = features.toSet();
  if (set.contains('muc_membersonly')) return RoomAccess.membersOnly;
  if (set.contains('muc_open')) return RoomAccess.open;
  return RoomAccess.unknown;
}

/// IQ error condition to an access level.
RoomAccess roomAccessFromError(String condition) {
  switch (condition) {
    case 'item-not-found':
      return RoomAccess.notFound;
    case 'forbidden':
    case 'registration-required':
      return RoomAccess.membersOnly;
  }
  return RoomAccess.unknown;
}
