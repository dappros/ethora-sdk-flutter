// Held scheduled-call links (RN booking/pendingScheduledCall.ts): one slot,
// the newest slug wins, kept 30 minutes, persisted so a cold start after
// sign-in still opens it.

import 'dart:convert';

import '../../push/push_storage.dart';
import 'scheduled_call_rules.dart';

const String kPendingScheduledCallKey = 'ethora_pending_scheduled_call';
const int kPendingScheduledCallTtlMs = 30 * 60 * 1000;

class PendingScheduledCall {
  PendingScheduledCall({PushStorage? storage, int Function()? now})
      : _storage = storage ?? const SharedPreferencesPushStorage(),
        _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  final PushStorage _storage;
  final int Function() _now;
  ({String slug, int at})? _held;
  bool _restored = false;

  String? get slug {
    final h = _held;
    if (h == null) return null;
    if (_now() - h.at > kPendingScheduledCallTtlMs) {
      _held = null;
      return null;
    }
    return h.slug;
  }

  Future<void> hold(String slug) async {
    _held = (slug: slug, at: _now());
    try {
      await _storage.write(
        kPendingScheduledCallKey,
        jsonEncode(<String, Object>{'slug': slug, 'at': _held!.at}),
      );
    } catch (_) {}
  }

  /// Once per launch; a link that arrived meanwhile wins.
  Future<void> restore() async {
    if (_restored) return;
    _restored = true;
    try {
      final raw = await _storage.read(kPendingScheduledCallKey);
      if (raw == null || _held != null) return;
      final d = jsonDecode(raw);
      if (d is! Map) return;
      final slug = '${d['slug'] ?? ''}';
      final at = d['at'];
      if (!isValidScheduledCallSlug(slug) || at is! num) return;
      if (_now() - at.toInt() > kPendingScheduledCallTtlMs) {
        await clear();
        return;
      }
      _held = (slug: slug, at: at.toInt());
    } catch (_) {}
  }

  Future<void> clear() async {
    _held = null;
    try {
      await _storage.remove(kPendingScheduledCallKey);
    } catch (_) {}
  }
}
