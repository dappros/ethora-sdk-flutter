// Scheduled calls (booking), pure rules (web calls/scheduledCall.ts,
// helpers/scheduledCallMessage.ts, RN booking/scheduledCallLink.ts and
// pushPayload.ts): the join window, the form checks, the room message meta,
// safe calendar links, deep links and the reminder push.

import '../../models/chat_message.dart';

const int kJoinLeadMinutes = 15;
const int kMinDurationMinutes = 5;
const int kMaxDurationMinutes = 480;
const int kDefaultDurationMinutes = 30;
const int kMaxScheduledTitleLength = 200;
const int kMaxScheduledDescriptionLength = 2000;
const int kStartSkewMs = 2 * 60 * 1000;
const List<int> kDurationPresets = <int>[15, 30, 45, 60, 90, 120];
const String kScheduledCallReminderPushType = 'scheduledCallReminder';

const int _minuteMs = 60 * 1000;

final RegExp _slugShape = RegExp(r'^[A-Za-z0-9_-]{16,128}$');

bool isValidScheduledCallSlug(String? slug) =>
    slug != null && _slugShape.hasMatch(slug);

enum ScheduledCallPhase { upcoming, joinable, ended, cancelled }

enum ScheduledCallStatus { scheduled, updated, cancelled }

ScheduledCallStatus parseScheduledCallStatus(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'updated':
      return ScheduledCallStatus.updated;
    case 'cancelled':
    case 'canceled':
      return ScheduledCallStatus.cancelled;
  }
  return ScheduledCallStatus.scheduled;
}

/// `<data type="scheduledCall">` of a room message (web ScheduledCallMeta).
class ScheduledCallMeta {
  const ScheduledCallMeta({
    required this.slug,
    required this.title,
    required this.startAt,
    required this.durationMinutes,
    required this.audio,
    required this.status,
    this.createdBy,
    this.joinUrl,
    this.icsUrl,
    this.googleUrl,
    this.outlookUrl,
  });

  final String slug;
  final String title;

  /// ISO 8601 UTC.
  final String startAt;
  final int durationMinutes;
  final bool audio;
  final ScheduledCallStatus status;
  final String? createdBy;
  final String? joinUrl;
  final String? icsUrl;
  final String? googleUrl;
  final String? outlookUrl;

  DateTime? get start => DateTime.tryParse(startAt);

  /// Null unless the type matches, the slug is valid and the start parses.
  static ScheduledCallMeta? fromData(Map<String, String> d) {
    if (d['type'] != 'scheduledCall') return null;
    final slug = d['scheduledCallSlug'];
    final startAt = d['scheduledCallStartAt'] ?? '';
    if (!isValidScheduledCallSlug(slug) || DateTime.tryParse(startAt) == null) {
      return null;
    }
    final duration = int.tryParse(d['scheduledCallDurationMinutes'] ?? '');
    String? opt(String k) => (d[k] ?? '').isEmpty ? null : d[k];
    return ScheduledCallMeta(
      slug: slug!,
      title: d['scheduledCallTitle'] ?? '',
      startAt: startAt,
      durationMinutes: duration == null || duration <= 0 ? 30 : duration,
      audio: (d['scheduledCallKind'] ?? '').toLowerCase() == 'audio',
      status: parseScheduledCallStatus(d['scheduledCallStatus']),
      createdBy: opt('scheduledCallCreatedBy'),
      joinUrl: opt('scheduledCallJoinUrl'),
      icsUrl: opt('scheduledCallIcsUrl'),
      googleUrl: opt('scheduledCallGoogleUrl'),
      outlookUrl: opt('scheduledCallOutlookUrl'),
    );
  }

  static ScheduledCallMeta? fromMessage(ChatMessage m) => fromData(m.data);
}

/// Web getScheduledCallPhase. An unparsable start is ended, never joinable.
ScheduledCallPhase scheduledCallPhase({
  required String startAt,
  required int durationMinutes,
  required bool cancelled,
  required int nowMs,
}) {
  if (cancelled) return ScheduledCallPhase.cancelled;
  final start = DateTime.tryParse(startAt)?.millisecondsSinceEpoch;
  if (start == null) return ScheduledCallPhase.ended;
  if (nowMs >= start + durationMinutes * _minuteMs) {
    return ScheduledCallPhase.ended;
  }
  if (nowMs >= start - kJoinLeadMinutes * _minuteMs) {
    return ScheduledCallPhase.joinable;
  }
  return ScheduledCallPhase.upcoming;
}

/// The next phase change after [nowMs] (join opens, then the end), for a
/// single timer; null when nothing changes any more.
int? nextPhaseChangeMs({
  required String startAt,
  required int durationMinutes,
  required int nowMs,
}) {
  final start = DateTime.tryParse(startAt)?.millisecondsSinceEpoch;
  if (start == null) return null;
  final opens = start - kJoinLeadMinutes * _minuteMs;
  final end = start + durationMinutes * _minuteMs;
  if (nowMs < opens) return opens;
  if (nowMs < end) return end;
  return null;
}

/// Next quarter hour at least 15 minutes ahead.
DateTime defaultScheduleStart(DateTime now) {
  const quarter = 15 * _minuteMs;
  final ms = now.millisecondsSinceEpoch + 15 * _minuteMs;
  return DateTime.fromMillisecondsSinceEpoch((ms / quarter).ceil() * quarter);
}

/// Empty or the backend default "Call" -> the localized default title.
bool isDefaultScheduledTitle(String title) {
  final t = title.trim();
  return t.isEmpty || t == 'Call';
}

enum ScheduleFormError { title, description, start, startPast, duration }

/// Client mirror of the server rules. [start] null means the date and time
/// do not form a real local date.
Set<ScheduleFormError> validateScheduleForm({
  required String title,
  required String description,
  required DateTime? start,
  required int durationMinutes,
  required int nowMs,
  bool skipPastCheck = false,
}) {
  final errors = <ScheduleFormError>{};
  if (title.trim().length > kMaxScheduledTitleLength) {
    errors.add(ScheduleFormError.title);
  }
  if (description.trim().length > kMaxScheduledDescriptionLength) {
    errors.add(ScheduleFormError.description);
  }
  if (start == null) {
    errors.add(ScheduleFormError.start);
  } else if (!skipPastCheck &&
      start.millisecondsSinceEpoch < nowMs - kStartSkewMs) {
    errors.add(ScheduleFormError.startPast);
  }
  if (durationMinutes < kMinDurationMinutes ||
      durationMinutes > kMaxDurationMinutes) {
    errors.add(ScheduleFormError.duration);
  }
  return errors;
}

/// Local date and time parts to a DateTime; null for a date that does not
/// exist (Feb 30).
DateTime? combineLocalDateTime(int y, int mo, int d, int h, int mi) {
  final out = DateTime(y, mo, d, h, mi);
  if (out.year != y || out.month != mo || out.day != d ||
      out.hour != h || out.minute != mi) {
    return null;
  }
  return out;
}

/// The duration keys of the strings table: "30 min", "2 h", "1 h 30 min".
({String key, Map<String, Object> vars}) scheduledDurationLabel(int minutes) {
  final total = minutes < 0 ? 0 : minutes;
  final h = total ~/ 60;
  final m = total % 60;
  if (h == 0) return (key: 'scheduledCall.duration.min', vars: {'n': m});
  if (m == 0) return (key: 'scheduledCall.duration.hour', vars: {'n': h});
  return (key: 'scheduledCall.duration.hourMin', vars: {'h': h, 'm': m});
}

/// Web canManageScheduledCall: the creator, the room creator, or the room
/// owner. An unknown creator grants nothing on its own.
bool canManageScheduledCallRule({
  required String? userId,
  required String? createdBy,
  String? roomCreatedBy,
  bool roomOwner = false,
}) {
  final me = (userId ?? '').trim();
  if (roomOwner) return true;
  if (me.isEmpty) return false;
  return me == (createdBy ?? '').trim() || me == (roomCreatedBy ?? '').trim();
}

/// Ids of the messages that render a card: per slug only the newest (by
/// time, ties: the later one in the list).
Set<String> latestScheduledCallMessageIds(List<ChatMessage> messages) {
  final best = <String, (int, int, String)>{};
  for (var i = 0; i < messages.length; i++) {
    final m = messages[i];
    final meta = ScheduledCallMeta.fromMessage(m);
    if (meta == null) continue;
    final current = best[meta.slug];
    if (current == null ||
        m.createdAtMs > current.$1 ||
        (m.createdAtMs == current.$1 && i > current.$2)) {
      best[meta.slug] = (m.createdAtMs, i, m.id);
    }
  }
  return best.values.map((e) => e.$3).toSet();
}

// --- link safety ------------------------------------------------------------

/// Web safeCalendarLink for links that come from a room message (anyone
/// could forge one). [kind] is `google`, `outlook` or `ics`.
String? safeCalendarLink(
  String? url, {
  required String kind,
  required String slug,
  String? apiOrigin,
}) {
  final uri = Uri.tryParse((url ?? '').trim());
  if (uri == null || uri.host.isEmpty) return null;
  final host = uri.host.toLowerCase();
  switch (kind) {
    case 'google':
      return uri.scheme == 'https' &&
              const <String>{'calendar.google.com', 'www.google.com'}
                  .contains(host)
          ? url!.trim()
          : null;
    case 'outlook':
      return uri.scheme == 'https' &&
              const <String>{
                'outlook.live.com',
                'outlook.office.com',
                'outlook.office365.com',
              }.contains(host)
          ? url!.trim()
          : null;
    case 'ics':
      if (uri.scheme != 'https' && uri.scheme != 'http') return null;
      if (!uri.path.endsWith('/calls/scheduled/$slug.ics')) return null;
      if (apiOrigin != null && apiOrigin.isNotEmpty) {
        final api = Uri.tryParse(apiOrigin);
        if (api == null || api.origin != uri.origin) return null;
      }
      return url!.trim();
  }
  return null;
}

/// Links from the authenticated GET: trusted for origin, http(s) only.
String? httpOnly(String? url) {
  final uri = Uri.tryParse((url ?? '').trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return null;
  }
  return url!.trim();
}

// --- deep links (RN scheduledCallLink.ts) ------------------------------------

const String kScheduledCallDefaultHost = 'app.chat.ethora.com';
const Set<String> _forbiddenSchemes = <String>{
  'http',
  'javascript',
  'data',
  'file',
  'blob',
  'about',
  'vbscript',
};

/// The slug of `https://<host>/call/<slug>` (allowed hosts only) or
/// `<scheme>://call/<slug>` / `<scheme>:///call/<slug>`; null otherwise.
String? parseScheduledCallLink(
  String url, {
  List<String> hosts = const <String>[],
  List<String>? schemes,
}) {
  final raw = url.trim();
  final schemeMatch = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*):').firstMatch(raw);
  if (schemeMatch == null) return null;
  final scheme = schemeMatch.group(1)!.toLowerCase();
  final rest = raw.substring(schemeMatch.end);
  if (!rest.startsWith('//')) return null;
  final afterSlashes = rest.substring(2);
  final authorityEnd = afterSlashes.indexOf(RegExp(r'[/?#]'));
  final authority =
      authorityEnd < 0 ? afterSlashes : afterSlashes.substring(0, authorityEnd);
  var pathAndMore =
      authorityEnd < 0 ? '' : afterSlashes.substring(authorityEnd);
  if (authority.contains('@')) return null;
  final cut = pathAndMore.indexOf(RegExp(r'[?#]'));
  if (cut >= 0) pathAndMore = pathAndMore.substring(0, cut);

  String path;
  if (scheme == 'https') {
    final host = authority.split(':').first.toLowerCase();
    final allowed = <String>{
      kScheduledCallDefaultHost,
      ...hosts.map((h) => h
          .trim()
          .toLowerCase()
          .replaceFirst(RegExp(r'^https?://'), '')
          .split('/')
          .first
          .split(':')
          .first),
    };
    if (!allowed.contains(host)) return null;
    path = pathAndMore;
  } else {
    if (_forbiddenSchemes.contains(scheme)) return null;
    if (schemes != null &&
        !schemes.map((s) => s.toLowerCase().replaceAll('://', '')).contains(scheme)) {
      return null;
    }
    // `<scheme>://call/<slug>` puts "call" in the authority.
    if (authority.isEmpty) {
      path = pathAndMore;
    } else if (authority.toLowerCase() == 'call') {
      path = '/call$pathAndMore';
    } else {
      return null;
    }
  }
  final m = RegExp(r'^/call/([^/]+)/?$').firstMatch(path);
  if (m == null) return null;
  String slug;
  try {
    slug = Uri.decodeComponent(m.group(1)!);
  } catch (_) {
    return null;
  }
  return isValidScheduledCallSlug(slug) ? slug : null;
}

// --- reminder push (RN pushPayload.ts) ---------------------------------------

bool isScheduledCallReminderPush(Map<String, dynamic>? data) =>
    data != null && '${data['type'] ?? ''}' == kScheduledCallReminderPushType;

/// `slug` when valid, else parsed from `joinUrl`.
String? scheduledCallSlugFromPush(
  Map<String, dynamic>? data, {
  List<String> hosts = const <String>[],
}) {
  if (!isScheduledCallReminderPush(data)) return null;
  final slug = '${data!['slug'] ?? ''}'.trim();
  if (isValidScheduledCallSlug(slug)) return slug;
  final join = '${data['joinUrl'] ?? ''}'.trim();
  return join.isEmpty ? null : parseScheduledCallLink(join, hosts: hosts);
}

/// Pre-join "In {chat}": never a raw room name.
String stripDoubledFinalDot(String text) =>
    text.endsWith('..') ? text.substring(0, text.length - 1) : text;
