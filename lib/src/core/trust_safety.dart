// Session state of Trust & Safety (web trustSafety slice): sensitive media
// reveals, the reader's age, suspended peers and blocked users. Nothing here
// is persisted; logout clears it.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/chat_message.dart';
import '../networking/api_client.dart';
import '../networking/trust_safety_service.dart';

/// `<moderation xmlns="urn:ethora:moderation">` action, normalized.
enum ModerationAction { blur, hidden, deleted, restore, masked }

ModerationAction? normalizeModerationAction(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'blur':
    case 'blurred':
      return ModerationAction.blur;
    case 'hide':
    case 'hidden':
      return ModerationAction.hidden;
    case 'delete':
    case 'deleted':
      return ModerationAction.deleted;
    case 'restore':
    case 'restored':
    case 'keep':
      return ModerationAction.restore;
    case 'mask':
    case 'masked':
      return ModerationAction.masked;
  }
  return null;
}

/// Applies a moderation action to one stored message (web
/// applyModerationNotice). [maskName] is the notice's `mask-name="true"`.
ChatMessage applyModerationToMessage(
  ChatMessage m,
  ModerationAction action, {
  String? category,
  String? by,
  bool maskName = false,
}) {
  final masked = maskName || action == ModerationAction.masked;
  switch (action) {
    case ModerationAction.restore:
      return m.copyWith(
        clearModeration: m.moderation?.action == ModerationAction.blur.name,
        senderMasked: false,
      );
    case ModerationAction.masked:
      return m.copyWith(senderMasked: true);
    case ModerationAction.deleted:
      return m.copyWith(
        isDeleted: true,
        text: '',
        isMedia: false,
        mediaUrl: '',
        mimeType: '',
        attachments: const <Map<String, String>>[],
        reactions: const <String, ChatReaction>{},
        data: _strip(m.data, const <String>[
          'location',
          'locationPreview',
          'mimetype',
          'fileName',
        ]),
        moderation: ChatModeration(action: 'deleted', category: category, by: by),
        senderMasked: masked ? true : null,
      );
    case ModerationAction.hidden:
      return m.copyWith(
        text: '',
        isMedia: false,
        mediaUrl: '',
        mimeType: '',
        attachments: const <Map<String, String>>[],
        translations: const <String, String>{},
        data: _strip(m.data, const <String>[
          'location',
          'locationPreview',
          'mimetype',
          'fileName',
          'originalName',
          'caption',
          'captionMentions',
          'mentions',
          'quickReplies',
          'isSensitive',
        ]),
        moderation: ChatModeration(action: 'hidden', category: category, by: by),
        senderMasked: masked ? true : null,
      );
    case ModerationAction.blur:
      return m.copyWith(
        moderation: ChatModeration(action: 'blur', category: category, by: by),
        senderMasked: masked ? true : null,
      );
  }
}

Map<String, String> _strip(Map<String, String> data, List<String> keys) =>
    <String, String>{...data}..removeWhere((k, _) => keys.contains(k));

/// RN blockedIdOf: the localpart without the `<appId>_` prefix, so either
/// form matches.
String blockedIdOf(String xmppUsername) =>
    xmppUsername.split('@').first.split('/').first.split('_').last.toLowerCase();

// --- own account suspended / archived (F7) ----------------------------------

class AccountSuspension {
  const AccountSuspension({
    this.reasonCode = 'other',
    this.message,
    this.suspendedAt,
    this.until,
    this.supportContact,
  });

  final String reasonCode;
  final String? message;
  final String? suspendedAt;
  final String? until;
  final String? supportContact;
}

/// What the API said about the signed-in account (web accountBlocked).
class AccountBlockedInfo {
  const AccountBlockedInfo({
    required this.blocked,
    required this.code,
    this.suspension,
    this.body = '',
  });

  /// `suspended` or `archived`.
  final String blocked;
  final String code;
  final AccountSuspension? suspension;

  /// The original 403 body, replayed for requests refused locally.
  final String body;
}

/// A 403 with `USER_SUSPENDED` / `USER_ARCHIVED`; a bare 403 never counts.
AccountBlockedInfo? accountBlockedFromResponse(int status, String body) {
  if (status != 403) return null;
  Map<String, dynamic> data;
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    data = Map<String, dynamic>.from(decoded);
  } catch (_) {
    return null;
  }
  final error = data['error'];
  final errors = data['errors'];
  final code = data['code'] ??
      (error is Map ? error['code'] : null) ??
      (errors is List && errors.isNotEmpty && errors.first is Map
          ? (errors.first as Map)['code']
          : null);
  if (code != 'USER_SUSPENDED' && code != 'USER_ARCHIVED') return null;
  final details = data['details'];
  final raw = (details is Map ? details['suspension'] : null) ??
      data['suspension'];
  String? s(Object? v) => v is String && v.isNotEmpty ? v : null;
  return AccountBlockedInfo(
    blocked: code == 'USER_SUSPENDED' ? 'suspended' : 'archived',
    code: code as String,
    body: body,
    suspension: raw is Map
        ? AccountSuspension(
            reasonCode: s(raw['reasonCode']) ?? 'other',
            message: s(raw['message']),
            suspendedAt: s(raw['suspendedAt']),
            until: s(raw['until']),
            supportContact: s(raw['supportContact']),
          )
        : null,
  );
}

/// Session-start sign-in stays allowed while blocked.
bool isSignInPath(String path) => RegExp(
      r'^/?(v[12]/)?users/(login-with-email|login|client)/?(\?.*)?$',
    ).hasMatch(path.startsWith('/') ? path.substring(1) : path);

/// Web support link rules: http(s) as is, mailto kept with `@`, bare email
/// becomes mailto, bare host gets https, any other scheme is plain text
/// (null).
Uri? supportContactUri(String raw) {
  final v = raw.trim();
  if (v.isEmpty) return null;
  final lower = v.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    final u = Uri.tryParse(v);
    return u != null && u.host.isNotEmpty ? u : null;
  }
  if (lower.startsWith('mailto:')) return v.contains('@') ? Uri.tryParse(v) : null;
  if (RegExp(r'^[a-z][a-z0-9+.-]*:', caseSensitive: false).hasMatch(v)) {
    return null;
  }
  if (v.contains('@')) return Uri.tryParse('mailto:$v');
  final u = Uri.tryParse('https://$v');
  return u != null && u.host.contains('.') ? u : null;
}

// --- reveal flow and suspended peers ----------------------------------------

enum RevealOutcome { revealed, needAge, unavailable, removed }

class TrustSafetyRuntime extends ChangeNotifier {
  TrustSafetyRuntime({
    required this.service,
    required this.appId,
    required this.selfLocal,
    this.disableSuspendedPeers = false,
    int Function()? now,
  }) : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  final TrustSafetyService service;
  final String Function() appId;
  final String Function() selfLocal;
  final bool disableSuspendedPeers;
  final int Function() _now;

  // sensitive media
  final Set<String> _revealed = <String>{};
  final Set<String> _checking = <String>{};
  final Set<String> _unavailable = <String>{};

  /// messageId -> `age-required` / `moderation`.
  final Map<String, String> _mediaBlocked = <String, String>{};
  final Map<String, Future<bool>> _ageGate = <String, Future<bool>>{};
  Future<AgeStatus?>? _ageLoad;
  AgeStatus? age;
  final Map<String, FileProbe> _probes = <String, FileProbe>{};

  bool isRevealed(String id) => _revealed.contains(id);
  bool isChecking(String id) => _checking.contains(id);
  bool isUnavailable(String id) => _unavailable.contains(id);
  String? mediaBlock(String id) => _mediaBlocked[id];

  void conceal(String id) {
    if (_revealed.remove(id)) notifyListeners();
  }

  /// Covered unless revealed: flagged, or a probe said `age-required`.
  bool isCovered(ChatMessage m, {required bool own}) {
    if (_revealed.contains(m.id)) return false;
    final flag = m.data['isSensitive'];
    if (flag == 'true') return true;
    return !own && _mediaBlocked[m.id] == 'age-required';
  }

  Future<AgeStatus?> _loadAge() => _ageLoad ??= service
          .getAge()
          .then<AgeStatus?>((a) => age = a)
          .catchError((Object _) {
        _ageLoad = null;
        return null;
      });

  /// One tap on a cover (web useSensitiveReveal). [afterDialog] is the run
  /// right after the age dialog saved a date of birth.
  Future<RevealOutcome> reveal(
    ChatMessage m, {
    required bool own,
    String? originalUrl,
    String? fileToken,
    bool afterDialog = false,
  }) async {
    if (own) return _setRevealed(m.id);
    _checking.add(m.id);
    notifyListeners();
    try {
      final app = appId();
      final gated = app.isEmpty
          ? true
          : await (_ageGate[app] ??= service.ageGate(app));
      if (gated) {
        final a = afterDialog ? age : (age ?? await _loadAge());
        if (a?.isAdult == false) return _setUnavailable(m.id);
        if (a?.isAdult == null) {
          return afterDialog ? _setUnavailable(m.id) : RevealOutcome.needAge;
        }
      }
      if ((originalUrl ?? '').isNotEmpty) {
        final key = originalUrl!.split('?').first;
        final probe = await service.probe(originalUrl, fileToken: fileToken);
        if (_probes.length >= 300) _probes.remove(_probes.keys.first);
        _probes[key] = probe;
        switch (probe) {
          case FileProbe.moderation:
            _mediaBlocked[m.id] = 'moderation';
            return RevealOutcome.removed;
          case FileProbe.ageRequired:
            _mediaBlocked[m.id] = 'age-required';
            if (age?.isAdult != null || afterDialog) {
              return _setUnavailable(m.id);
            }
            return RevealOutcome.needAge;
          case FileProbe.forbidden:
            return _setUnavailable(m.id);
          case FileProbe.ok:
          case FileProbe.unknown:
            break;
        }
      }
      return _setRevealed(m.id);
    } finally {
      _checking.remove(m.id);
      notifyListeners();
    }
  }

  RevealOutcome _setRevealed(String id) {
    _revealed.add(id);
    notifyListeners();
    return RevealOutcome.revealed;
  }

  RevealOutcome _setUnavailable(String id) {
    _unavailable.add(id);
    return RevealOutcome.unavailable;
  }

  /// Saves the date of birth from the age dialog.
  Future<AgeStatus> declareAge(String dateOfBirth) async {
    final a = await service.putAge(dateOfBirth);
    age = a;
    _ageLoad = Future<AgeStatus?>.value(a);
    notifyListeners();
    return a;
  }

  // --- suspended peers (F6) ------------------------------------------------

  static const int _ttlMs = 5 * 60 * 1000;
  static const int _failSkipMs = 60 * 1000;
  final Map<String, ({bool suspended, int checkedAt})> _peers =
      <String, ({bool suspended, int checkedAt})>{};
  final Map<String, int> _skipUntil = <String, int>{};
  final Set<String> _queue = <String>{};
  Timer? _quiet;
  Timer? _maxWait;
  bool _routeMissing = false;

  bool isSuspended(String? xmppUsername) {
    if (xmppUsername == null || xmppUsername.isEmpty) return false;
    return _peers[_key(xmppUsername)]?.suspended == true;
  }

  String _key(String v) => v.split('@').first.split('/').first.toLowerCase();

  void markSuspended(String xmppUsername) {
    final k = _key(xmppUsername);
    if (k.isEmpty) return;
    _peers[k] = (suspended: true, checkedAt: _now());
    notifyListeners();
  }

  /// Queues names shown on screen (flush after 250 ms quiet, 1500 ms max).
  void watch(Iterable<String> names) {
    if (disableSuspendedPeers || _routeMissing) return;
    final self = _key(selfLocal());
    final now = _now();
    var added = false;
    for (final raw in names) {
      final k = _key(raw);
      if (k.isEmpty || k == self) continue;
      final known = _peers[k];
      if (known != null && now - known.checkedAt < _ttlMs) continue;
      if ((_skipUntil[k] ?? 0) > now) continue;
      if (_queue.add(k)) added = true;
    }
    if (!added) return;
    _quiet?.cancel();
    _quiet = Timer(const Duration(milliseconds: 250), _flush);
    _maxWait ??= Timer(const Duration(milliseconds: 1500), _flush);
  }

  Future<void> _flush() async {
    _quiet?.cancel();
    _maxWait?.cancel();
    _quiet = null;
    _maxWait = null;
    if (_queue.isEmpty) return;
    final batch = _queue.take(500).toList();
    _queue.removeAll(batch);
    try {
      final suspended = await service.suspendedStatus(batch);
      final now = _now();
      for (final name in batch) {
        _peers[name] = (suspended: suspended.contains(name), checkedAt: now);
      }
      notifyListeners();
    } on ApiException catch (e) {
      if (e.statusCode == 404 || e.statusCode == 405 || e.statusCode == 501) {
        _routeMissing = true;
      } else {
        _skip(batch);
      }
    } catch (_) {
      _skip(batch);
    }
    if (_queue.isNotEmpty) {
      _quiet = Timer(const Duration(milliseconds: 250), _flush);
    }
  }

  void _skip(List<String> batch) {
    final until = _now() + _failSkipMs;
    for (final n in batch) {
      _skipUntil[n] = until;
    }
  }

  // --- blocked users (F8) --------------------------------------------------

  final Set<String> _blocked = <String>{};
  Set<String> get blockedUserIds => Set<String>.unmodifiable(_blocked);
  bool isBlocked(String? xmppUsername) =>
      xmppUsername != null &&
      xmppUsername.isNotEmpty &&
      _blocked.contains(blockedIdOf(xmppUsername));

  void setBlocked(Iterable<String> xmppUsernames) {
    _blocked
      ..clear()
      ..addAll(xmppUsernames.map(blockedIdOf).where((e) => e.isNotEmpty));
    notifyListeners();
  }

  void addBlocked(String xmppUsername) {
    if (_blocked.add(blockedIdOf(xmppUsername))) notifyListeners();
  }

  void removeBlocked(String xmppUsername) {
    if (_blocked.remove(blockedIdOf(xmppUsername))) notifyListeners();
  }

  /// Logout: everything goes.
  void reset() {
    _revealed.clear();
    _checking.clear();
    _unavailable.clear();
    _mediaBlocked.clear();
    _ageGate.clear();
    _ageLoad = null;
    age = null;
    _probes.clear();
    _peers.clear();
    _skipUntil.clear();
    _queue.clear();
    _quiet?.cancel();
    _maxWait?.cancel();
    _quiet = null;
    _maxWait = null;
    _routeMissing = false;
    _blocked.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _quiet?.cancel();
    _maxWait?.cancel();
    super.dispose();
  }
}
