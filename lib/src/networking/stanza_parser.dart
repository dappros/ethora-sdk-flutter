import 'dart:convert';

import 'package:xml/xml.dart';

import '../models/chat_message.dart';
import '../models/chat_user.dart';

/// Result of parsing one incoming `<message>` stanza. Mirrors the branches of
/// the web `stanzaHandlers.ts` / `getDataFromXml.ts` so a Flutter client reads
/// exactly what web and React Native write.
sealed class ParsedStanza {
  const ParsedStanza();
}

class ParsedChatMessage extends ParsedStanza {
  const ParsedChatMessage(this.message, {this.queryId});
  final ChatMessage message;

  /// MAM `queryid` when the message came from an archive page.
  final String? queryId;
}

class ParsedEdit extends ParsedStanza {
  const ParsedEdit({
    required this.roomJid,
    required this.targetId,
    required this.text,
    this.translations,
    this.translationPending = false,
  });
  final String roomJid;
  final String targetId;
  final String text;

  /// Translations of the NEW text (sync mode); null drops the old ones.
  final Map<String, String>? translations;

  /// Async mode: translations of the new text will follow.
  final bool translationPending;
}

/// A live moderation notice: a bodiless message whose `<moderation>` names
/// its targets by `stanza-id`, `origin-id` or `user`.
class ParsedModerationNotice extends ParsedStanza {
  const ParsedModerationNotice({
    required this.roomJid,
    required this.action,
    this.category,
    this.by,
    this.stanzaId,
    this.originId,
    this.user,
    this.maskName = false,
  });
  final String roomJid;
  final String action;
  final String? category;
  final String? by;
  final String? stanzaId;
  final String? originId;
  final String? user;
  final bool maskName;
}

class ParsedDelete extends ParsedStanza {
  const ParsedDelete({required this.roomJid, required this.targetId});
  final String roomJid;
  final String targetId;
}

class ParsedReaction extends ParsedStanza {
  const ParsedReaction({
    required this.roomJid,
    required this.targetId,
    required this.reactor,
    required this.reaction,
  });
  final String roomJid;
  final String targetId;

  /// Localpart of the reactor (from `<reactions from>`).
  final String reactor;
  final ChatReaction reaction;
}

class ParsedTyping extends ParsedStanza {
  const ParsedTyping({
    required this.roomJid,
    required this.nick,
    required this.fullName,
    required this.composing,
    this.senderJid,
  });
  final String roomJid;
  final String nick;
  final String fullName;
  final bool composing;
  final String? senderJid;
}

/// XEP-0184 delivery receipt (`message-received:` stanza, web
/// onReceivedReceipt). The reader is the `<received from>` localpart because
/// the MUC rewrites the outer `from`.
class ParsedReceipt extends ParsedStanza {
  const ParsedReceipt({
    required this.roomJid,
    required this.messageId,
    required this.fromXmppUsername,
  });
  final String roomJid;
  final String messageId;
  final String fromXmppUsername;
}

/// XEP-0333 read marker (`message-displayed:` stanza, web onDisplayedMarker).
/// It is a room-level watermark, not a per-message flag.
class ParsedDisplayed extends ParsedStanza {
  const ParsedDisplayed({
    required this.roomJid,
    required this.messageId,
    required this.xmppUsername,
  });
  final String roomJid;
  final String messageId;
  final String xmppUsername;
}

const _nsMam = 'urn:xmpp:mam:2';
const String kTranslateNs = 'ethora:translate';
const String kModerationNs = 'urn:ethora:moderation';
const String kStanzasNs = 'urn:ietf:params:xml:ns:xmpp-stanzas';
const _nsChatStates = 'http://jabber.org/protocol/chatstates';
const _nsReceipts = 'urn:xmpp:receipts';
const _nsChatMarkers = 'urn:xmpp:chat-markers:0';

/// Converts any id-like or date-like value to epoch milliseconds the way web
/// `getTimestampFromUnknown` does (seconds, ms, microseconds, ISO strings).
int timestampFromUnknown(String? value) {
  if (value == null) return 0;
  final trimmed = value.trim();
  if (trimmed.isEmpty) return 0;
  if (RegExp(r'^\d+$').hasMatch(trimmed)) {
    return _normalizeTimestamp(int.tryParse(trimmed) ?? 0);
  }
  final parsed = DateTime.tryParse(trimmed);
  if (parsed != null) return parsed.millisecondsSinceEpoch;
  final chunk = RegExp(r'\d{10,}').firstMatch(trimmed)?.group(0);
  if (chunk != null) return _normalizeTimestamp(int.tryParse(chunk) ?? 0);
  return 0;
}

int _normalizeTimestamp(int value) {
  if (value <= 0) return 0;
  if (value < 100000000000) return value * 1000;
  if (value > 100000000000000000) return value ~/ 1000000;
  if (value > 100000000000000) return value ~/ 1000;
  return value;
}

String localPart(String? jid) {
  final value = (jid ?? '').trim();
  if (value.isEmpty) return '';
  return value.split('@').first;
}

XmlElement? childOf(XmlElement? parent, String localName, {String? xmlns}) {
  if (parent == null) return null;
  for (final child in parent.childElements) {
    if (child.name.local != localName) continue;
    if (xmlns == null ||
        child.namespaceUri == xmlns ||
        child.getAttribute('xmlns') == xmlns) {
      return child;
    }
  }
  return null;
}

/// Unwraps a MUC-SUB pubsub event (`event > items > item > message`) like web.
XmlElement unwrapMucSub(XmlElement message) {
  final event = childOf(message, 'event');
  final inner = childOf(childOf(childOf(event, 'items'), 'item'), 'message');
  return inner ?? message;
}

/// Parses one `<message>` element. Returns null for stanzas the chat
/// pipeline ignores (headlines, call signalling, empty bodies, errors).
ParsedStanza? parseMessageStanza(XmlElement stanza) {
  if (stanza.getAttribute('type') == 'error') return null;
  if (stanza.getAttribute('type') == 'headline') return null;

  final result =
      childOf(stanza, 'result', xmlns: _nsMam) ?? childOf(stanza, 'result');
  final forwarded = childOf(result, 'forwarded');
  final unwrapped = unwrapMucSub(stanza);
  final full = childOf(forwarded, 'message') ?? unwrapped;
  final queryId = result?.getAttribute('queryid');

  final from = full.getAttribute('from') ?? '';
  final slash = from.indexOf('/');
  final roomJid = slash >= 0 ? from.substring(0, slash) : from;
  final resource = slash >= 0 ? from.substring(slash + 1) : '';
  if (roomJid.isEmpty) return null;

  final xmppId = full.getAttribute('id');
  final stanzaIdValue = childOf(full, 'stanza-id')?.getAttribute('id') ??
      childOf(stanza, 'stanza-id')?.getAttribute('id');
  final archiveId = result?.getAttribute('id') ?? stanzaIdValue ?? xmppId;
  final data = childOf(full, 'data') ?? childOf(stanza, 'data');

  // Receipts and read markers are live only: web ignores them in MAM.
  if (result == null) {
    final received = childOf(full, 'received', xmlns: _nsReceipts);
    if (received != null && (xmppId ?? '').contains('message-received')) {
      final messageId = received.getAttribute('id') ?? '';
      final reader = localPart(received.getAttribute('from'));
      if (messageId.isEmpty || reader.isEmpty) return null;
      return ParsedReceipt(
        roomJid: roomJid,
        messageId: messageId,
        fromXmppUsername: reader,
      );
    }
    final displayed = childOf(full, 'displayed', xmlns: _nsChatMarkers);
    if (displayed != null && (xmppId ?? '').contains('message-displayed')) {
      final messageId = displayed.getAttribute('id') ?? '';
      final reader = localPart(displayed.getAttribute('from'));
      if (messageId.isEmpty || reader.isEmpty) return null;
      return ParsedDisplayed(
        roomJid: roomJid,
        messageId: messageId,
        xmppUsername: reader,
      );
    }
  }

  // Call signalling never reaches the chat list (web dispatchStanza).
  final dataType = data?.getAttribute('type') ?? '';
  if (dataType.startsWith('call-') &&
      data?.getAttribute('isSystemMessage') != 'true') {
    return null;
  }

  final replace = childOf(full, 'replace');
  if (replace != null && (xmppId ?? '').contains('edit-message')) {
    final target = replace.getAttribute('id') ?? '';
    if (target.isEmpty) return null;
    final editTranslations = parseTranslationsValue(
      childOf(full, 'translations')?.getAttribute('value'),
    );
    return ParsedEdit(
      roomJid: roomJid,
      targetId: target,
      text: replace.getAttribute('text') ?? '',
      translations: editTranslations,
      translationPending: editTranslations == null &&
          childOf(full, 'translation-pending', xmlns: kTranslateNs) != null,
    );
  }

  final delete = childOf(full, 'delete');
  if (delete != null) {
    final target = delete.getAttribute('id') ?? '';
    if (target.isEmpty) return null;
    final by = childOf(full, 'stanza-id')?.getAttribute('by');
    return ParsedDelete(
      roomJid: (by ?? '').isNotEmpty ? by! : roomJid,
      targetId: target,
    );
  }

  final reactions = childOf(full, 'reactions');
  if (reactions != null) {
    final target = reactions.getAttribute('id') ?? '';
    if (target.isEmpty) return null;
    final reactor = localPart(reactions.getAttribute('from') ?? from);
    return ParsedReaction(
      roomJid: roomJid,
      targetId: target,
      reactor: reactor,
      reaction: ChatReaction(
        emoji: reactions.childElements
            .where((e) => e.name.local == 'reaction')
            .map((e) => e.innerText.trim())
            .where((e) => e.isNotEmpty)
            .toList(),
        senderFirstName: data?.getAttribute('senderFirstName'),
        senderLastName: data?.getAttribute('senderLastName'),
        ts: stanzaIdValue ?? result?.getAttribute('id'),
      ),
    );
  }

  final composing = childOf(full, 'composing', xmlns: _nsChatStates) ??
      childOf(full, 'composing');
  final paused =
      childOf(full, 'paused', xmlns: _nsChatStates) ?? childOf(full, 'paused');
  if (composing != null || paused != null) {
    if (result != null) return null;
    return ParsedTyping(
      roomJid: roomJid,
      nick: resource,
      fullName: data?.getAttribute('fullName') ?? resource,
      composing: composing != null,
      senderJid: data?.getAttribute('senderJID'),
    );
  }

  final deleted = childOf(full, 'deleted') != null;
  final body = childOf(full, 'body')?.innerText;
  final moderationEl = childOf(full, 'moderation', xmlns: kModerationNs);
  final bodyEmpty = body == null || body.trim().isEmpty;
  if (moderationEl != null && bodyEmpty) {
    String? a(String n) {
      final v = moderationEl.getAttribute(n);
      return v == null || v.isEmpty ? null : v;
    }
    if (a('stanza-id') != null || a('origin-id') != null || a('user') != null) {
      // A notice; an archived copy of one only held a place in the log.
      if (result != null) return null;
      return ParsedModerationNotice(
        roomJid: roomJid,
        action: (a('action') ?? '').toLowerCase(),
        category: a('category'),
        by: a('by'),
        stanzaId: a('stanza-id'),
        originId: a('origin-id'),
        user: a('user'),
        maskName: a('mask-name') == 'true',
      );
    }
  }
  // A moderated message keeps its place even without a body.
  if (bodyEmpty && !deleted && moderationEl == null) return null;

  final attrs = <String, String>{
    for (final a in data?.attributes ?? const <XmlAttribute>[])
      if (a.name.local != 'xmlns') a.name.local: a.value,
  };

  final delay = childOf(forwarded, 'delay') ??
      childOf(full, 'delay') ??
      childOf(full, 'x', xmlns: 'jabber:x:delay');
  var ts = timestampFromUnknown(delay?.getAttribute('stamp'));
  if (ts == 0) ts = timestampFromUnknown(stanzaIdValue);
  if (ts == 0) ts = timestampFromUnknown(xmppId);
  if (ts == 0) ts = timestampFromUnknown(archiveId);
  if (ts == 0) ts = DateTime.now().millisecondsSinceEpoch;

  final senderLocal =
      resource.isNotEmpty ? resource : localPart(attrs['senderJID']);
  final photo = attrs['photo'] ?? attrs['photoURL'] ?? attrs['profileImage'];
  final user = ChatUser(
    id: senderLocal,
    username: senderLocal,
    xmppUsername: senderLocal,
    firstName: attrs['senderFirstName'],
    lastName: attrs['senderLastName'],
    walletAddress: attrs['senderWalletAddress'],
    photoUrl: photo,
  );

  final translations = parseTranslationsValue(
    childOf(full, 'translations')?.getAttribute('value'),
  );
  // Archive copies never carry the mark; only the namespaced one counts.
  final translationPending = translations == null &&
      result == null &&
      childOf(full, 'translation-pending', xmlns: kTranslateNs) != null;

  final attachments = parseAttachments(attrs['attachments']);
  final isMedia = attrs['isMediafile'] == 'true' || attachments.isNotEmpty;
  final mediaUrl = attrs['location'] ??
      (attachments.isNotEmpty ? attachments.first['location'] : null);
  final mimeType = attrs['mimetype'] ??
      (attachments.isNotEmpty ? attachments.first['mimetype'] : null);
  final isSystem = attrs['isSystemMessage'] == 'true';

  final message = ChatMessage(
    id: archiveId ?? (xmppId ?? '$ts'),
    roomJid: roomJid,
    text: (body ?? '').trim(),
    user: user,
    createdAtMs: ts,
    timestamp: ts,
    xmppId: xmppId,
    isMedia: isMedia && (mediaUrl ?? '').isNotEmpty,
    mediaUrl: mediaUrl,
    mimeType: mimeType,
    system: isSystem,
    isReply: attrs['isReply'] == 'true',
    showInChannel: attrs['showInChannel'] == 'true' ||
        (attrs['isReply'] != 'true' && (attrs['mainMessage'] ?? '').isEmpty),
    mainMessage:
        (attrs['mainMessage'] ?? '').isEmpty ? null : attrs['mainMessage'],
    isDeleted: deleted || _moderationOf(moderationEl)?.action == 'deleted',
    isHistory: delay != null || result != null,
    langSource: childOf(full, 'translate')?.getAttribute('source'),
    translations: translations ?? const <String, String>{},
    moderation: _moderationOf(moderationEl),
    senderMasked: _maskedSender(attrs),
    translationPending: translationPending,
    translationPendingSince:
        translationPending ? DateTime.now().millisecondsSinceEpoch : null,
    attachments: attachments,
    data: attrs,
  );
  return ParsedChatMessage(message, queryId: queryId);
}

ChatModeration? _moderationOf(XmlElement? el) {
  if (el == null) return null;
  final raw = (el.getAttribute('action') ?? '').trim().toLowerCase();
  final action = switch (raw) {
    'blur' || 'blurred' => 'blur',
    'hide' || 'hidden' => 'hidden',
    'delete' || 'deleted' => 'deleted',
    _ => null,
  };
  if (action == null) return null;
  return ChatModeration(
    action: action,
    category: el.getAttribute('category'),
    by: el.getAttribute('by'),
  );
}

bool _maskedSender(Map<String, String> attrs) {
  String n(String? v) => (v ?? '').trim().toLowerCase();
  return (n(attrs['senderFirstName']) == 'suspended' &&
          n(attrs['senderLastName']) == 'account') ||
      n(attrs['fullName']) == 'suspended account';
}

/// Web `parseTranslationsValue`: `{"translates":[{translatedText, language,
/// languageName}]}` keyed by `language`. Null when there is no value, an
/// empty map when it does not parse (never throws).
Map<String, String>? parseTranslationsValue(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final out = <String, String>{};
  try {
    final decoded = jsonDecode(raw);
    final list = decoded is Map ? decoded['translates'] : null;
    if (list is List) {
      for (final item in list) {
        if (item is Map &&
            item['translatedText'] is String &&
            item['language'] is String &&
            item['languageName'] is String) {
          out[item['language'] as String] = item['translatedText'] as String;
        }
      }
    }
  } catch (_) {}
  return out;
}

/// A headline with `<translation-update xmlns="ethora:translate">`
/// carrying `id`, `xmppId`, `status` and `value` (web translationUpdate.ts).
class ParsedTranslationUpdate {
  const ParsedTranslationUpdate({
    required this.roomJid,
    required this.ids,
    this.translations,
  });

  /// Bare room JID, or empty when `from` carried a resource (ignore it).
  final String roomJid;
  final List<String> ids;

  /// Null for `status="failed"`: none is coming.
  final Map<String, String>? translations;
}

ParsedTranslationUpdate? parseTranslationUpdate(XmlElement stanza) {
  if (stanza.getAttribute('type') != 'headline') return null;
  final update = childOf(stanza, 'translation-update', xmlns: kTranslateNs);
  if (update == null) return null;
  final from = stanza.getAttribute('from') ?? '';
  final ids = <String>[
    for (final key in const <String>['id', 'xmppId'])
      if ((update.getAttribute(key) ?? '').isNotEmpty) update.getAttribute(key)!,
  ];
  return ParsedTranslationUpdate(
    roomJid: from.contains('/') ? '' : from,
    ids: ids,
    translations: update.getAttribute('status') == 'done'
        ? parseTranslationsValue(update.getAttribute('value'))
        : null,
  );
}

/// A `<message type="error">` tied to the message id we sent (server dedup
/// `<conflict/>`, a rejection, or an Ethora `<suspended/>` bounce).
class ParsedMessageError {
  const ParsedMessageError({
    required this.id,
    required this.roomJid,
    required this.condition,
    this.text,
    this.peerSuspended = false,
  });

  final String id;

  /// Bare `from`.
  final String roomJid;

  /// First child of `<error>` in the stanzas namespace other than `text`,
  /// `unknown` when there is none.
  final String condition;
  final String? text;

  /// `<suspended xmlns="urn:ethora:moderation"/>` inside the error.
  final bool peerSuspended;

  bool get isDuplicate => condition == 'conflict';
}

ParsedMessageError? parseMessageError(XmlElement stanza) {
  if (stanza.getAttribute('type') != 'error') return null;
  final id = stanza.getAttribute('id') ?? '';
  final roomJid = (stanza.getAttribute('from') ?? '').split('/').first;
  if (id.isEmpty || roomJid.isEmpty) return null;
  final error = childOf(stanza, 'error');
  var condition = 'unknown';
  String? text;
  var suspended = false;
  for (final child in error?.childElements ?? const <XmlElement>[]) {
    final local = child.name.local;
    final ns = child.namespaceUri ?? child.getAttribute('xmlns');
    if (local == 'suspended' && ns == 'urn:ethora:moderation') {
      suspended = true;
    } else if (local == 'text') {
      text = child.innerText.trim();
    } else if (ns == kStanzasNs && condition == 'unknown') {
      condition = local;
    }
  }
  return ParsedMessageError(
    id: id,
    roomJid: roomJid,
    condition: condition,
    text: text,
    peerSuspended: suspended,
  );
}

/// Web `rejectPendingSend` reason text.
String messageRejectionReason(ParsedMessageError error) {
  final text = (error.text ?? '').isEmpty ? '' : ' (${error.text})';
  return 'Server rejected the message: ${error.condition}$text';
}

/// Parses the web `attachments` JSON attribute (max 10 entries).
List<Map<String, String>> parseAttachments(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const <Map<String, String>>[];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const <Map<String, String>>[];
    return decoded
        .whereType<Map>()
        .take(10)
        .map(
          (item) => <String, String>{
            for (final entry in item.entries)
              if (entry.value != null) '${entry.key}': '${entry.value}',
          },
        )
        .where((item) => (item['location'] ?? '').isNotEmpty)
        .toList();
  } catch (_) {
    return const <Map<String, String>>[];
  }
}

/// Escapes a value for use inside an XML attribute or text node.
String xmlEscape(String input) {
  return input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}

// --- Server push: <ethora-event>, MUC membership, occupant presence -----------
//
// These are not chat messages, so they are plain classes (not ParsedStanza
// subtypes) and the controller acts on them through their own callbacks.

const _nsMucUser = 'http://jabber.org/protocol/muc#user';
const _nsEthoraEvents = 'urn:ethora:events:1';

/// `<ethora-event>` inside a `type="headline"` message from the server admin
/// (web ethoraEvents.ts). The payload is a pointer only: the client re-reads
/// the room through the REST API, so attributes are never shown or stored.
class ParsedEthoraEvent {
  const ParsedEthoraEvent({
    required this.from,
    required this.type,
    required this.attributes,
  });

  /// Raw `from` of the carrier message (must be a bare server JID to trust).
  final String from;
  final String type;
  final Map<String, String> attributes;
}

/// Server message about a room membership change: `x muc#user` with an `item jid
/// affiliation` without an invite (web onRoomMembershipChange).
class ParsedMembership {
  const ParsedMembership({
    required this.roomJid,
    required this.affiliation,
    required this.xmppUsername,
  });

  final String roomJid;
  final String affiliation;
  final String xmppUsername;
}

/// Occupant presence in a MUC (`from="room/nick"`).
class ParsedPresence {
  const ParsedPresence({
    required this.roomJid,
    required this.nick,
    required this.unavailable,
    required this.statusCodes,
    required this.affiliation,
    this.jid,
    this.destroyed = false,
    this.errorCondition,
  });

  final String roomJid;
  final String nick;
  final bool unavailable;
  final Set<String> statusCodes;
  final String affiliation;
  final String? jid;

  /// `<destroy/>` inside the muc#user `x`: the room is gone.
  final bool destroyed;

  /// For `type="error"`: the error condition (`forbidden`, ...).
  final String? errorCondition;

  /// True when this presence is about me: status 110 or my own nick.
  bool isOwn(String myLocal) =>
      statusCodes.contains('110') ||
      (myLocal.isNotEmpty && nick.toLowerCase() == myLocal.toLowerCase());

  /// Web onRoomKicked: the room was destroyed, or I was removed (321
  /// affiliation change, `none`+321, or `outcast`).
  bool isForcedExit({String myLocal = ''}) {
    if (!unavailable) return false;
    if (destroyed) return true;
    final changed = statusCodes.contains('321');
    final removed = (affiliation == 'none' && changed) || affiliation == 'outcast';
    return isOwn(myLocal) && (changed || removed);
  }

  bool get isKicked => isForcedExit();
}

/// Parses an `<ethora-event>` carried by the stanza itself or by a MUC-SUB
/// wrapper. Returns null for every other message.
ParsedEthoraEvent? parseEthoraEventStanza(XmlElement stanza) {
  for (final carrier in <XmlElement>[stanza, unwrapMucSub(stanza)]) {
    if (carrier.getAttribute('type') != 'headline') continue;
    final event = childOf(carrier, 'ethora-event', xmlns: _nsEthoraEvents);
    if (event == null) continue;
    return ParsedEthoraEvent(
      from: carrier.getAttribute('from') ?? '',
      type: event.getAttribute('type') ?? '',
      attributes: <String, String>{
        for (final a in event.attributes)
          if (a.name.local != 'xmlns') a.name.local: a.value,
      },
    );
  }
  return null;
}

ParsedMembership? parseMembershipStanza(XmlElement stanza) {
  if (stanza.name.local != 'message') return null;
  if (stanza.getAttribute('type') == 'error') return null;
  final roomJid = (stanza.getAttribute('from') ?? '').split('/').first;
  if (roomJid.isEmpty) return null;
  final x = childOf(stanza, 'x', xmlns: _nsMucUser);
  if (x == null || childOf(x, 'invite') != null) return null;
  final item = childOf(x, 'item');
  final memberJid = item?.getAttribute('jid') ?? '';
  if (item == null || memberJid.isEmpty) return null;
  return ParsedMembership(
    roomJid: roomJid,
    affiliation: item.getAttribute('affiliation') ?? '',
    xmppUsername: localPart(memberJid),
  );
}

ParsedPresence? parsePresenceStanza(XmlElement stanza) {
  final from = stanza.getAttribute('from') ?? '';
  final slash = from.indexOf('/');
  if (slash <= 0) return null;
  final x = childOf(stanza, 'x', xmlns: _nsMucUser);
  final codes = <String>{
    for (final s in x?.childElements ?? const <XmlElement>[])
      if (s.name.local == 'status' && s.getAttribute('code') != null)
        s.getAttribute('code')!,
  };
  final item = childOf(x, 'item');
  String? errorCondition;
  if (stanza.getAttribute('type') == 'error') {
    final error = childOf(stanza, 'error');
    errorCondition = error == null || error.childElements.isEmpty
        ? 'unknown'
        : error.childElements
            .firstWhere((e) => e.name.local != 'text',
                orElse: () => error.childElements.first)
            .name
            .local;
  }
  return ParsedPresence(
    roomJid: from.substring(0, slash),
    nick: from.substring(slash + 1),
    unavailable: stanza.getAttribute('type') == 'unavailable',
    statusCodes: codes,
    affiliation: item?.getAttribute('affiliation') ?? '',
    jid: item?.getAttribute('jid'),
    destroyed: childOf(x, 'destroy') != null,
    errorCondition: errorCondition,
  );
}

/// Web isTrustedEventSender: `from` must be a BARE jid (a user or an occupant
/// always carries a resource) on this session's own XMPP domain.
bool isTrustedEventSender(String from, String ownDomain) {
  final value = from.trim();
  if (value.isEmpty || value.contains('/')) return false;
  final at = value.indexOf('@');
  if (at <= 0 || value.indexOf('@', at + 1) != -1) return false;
  final domain = value.substring(at + 1).toLowerCase();
  return ownDomain.isNotEmpty && domain == ownDomain.toLowerCase();
}

final RegExp _eventKeyShape = RegExp(r'^[A-Za-z0-9_-]+$');

/// Web isSafeEventKey: `<appId>_<id>` shape that is safe as a URL segment.
bool isSafeEventKey(String? value, {String appId = ''}) {
  if (value == null || value.isEmpty || value.length > 128) return false;
  if (!_eventKeyShape.hasMatch(value) || !value.contains('_')) return false;
  if (appId.isNotEmpty && !value.startsWith('${appId}_')) return false;
  return true;
}
