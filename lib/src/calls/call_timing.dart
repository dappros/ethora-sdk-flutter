// Ring timing and call outcome rules (web calls/callTiming.ts, DPP-890 /
// DPP-818). Pure functions so the coordinator and the push path agree and
// unit tests can pin every deadline.

import 'call_state.dart';

/// Backend call TTL: the whole ring window.
const int kCallRingTimeoutMs = 60000;

/// Stop offering Answer this long before the ring ends (time to connect).
const int kCallAnswerBufferMs = 5000;

/// After the ring window the caller waits this long for the server's final
/// call-state before it shows "No answer" itself.
const int kCallResultDeliveryTimeoutMs = 5000;

/// A call that was accepted, declined or cancelled never rings again within
/// this window (replayed call-token or a repeated push).
const int kHandledCallsTtlMs = 120000;

/// Error text of an unanswered outgoing call (web CALL_NO_ANSWER_MESSAGE).
const String kCallNoAnswerMessage = 'No answer';

/// P2P offer re-sends through the whole ring window (every 4 s, 14 times),
/// so a callee that reconnects late still gets an offer.
const List<int> kP2pOfferResendMs = <int>[
  4000, 8000, 12000, 16000, 20000, 24000, 28000, //
  32000, 36000, 40000, 44000, 48000, 52000, 56000,
];

/// Callee deadline for Answer: `(ringExpiresAt ?? issuedAt + window) - 5 s`,
/// never later than the LiveKit token's own `exp` minus the buffer.
int computeAnswerUntil({
  required int tokenIssuedAt,
  int? ringExpiresAt,
  int? jwtExpMs,
  int ringWindowMs = kCallRingTimeoutMs,
  int bufferMs = kCallAnswerBufferMs,
}) {
  var until = (ringExpiresAt ?? tokenIssuedAt + ringWindowMs) - bufferMs;
  if (jwtExpMs != null && jwtExpMs > 0 && jwtExpMs - bufferMs < until) {
    until = jwtExpMs - bufferMs;
  }
  return until;
}

/// Caller deadline: end of the ring window plus the result delivery window.
int outgoingResultDeadline({
  required int startedAt,
  int? ringExpiresAt,
  int ringWindowMs = kCallRingTimeoutMs,
  int resultDeliveryMs = kCallResultDeliveryTimeoutMs,
}) =>
    (ringExpiresAt ?? startedAt + ringWindowMs) + resultDeliveryMs;

/// Push freshness (web callPush, RN incomingCallFromPush):
/// `min(receivedAt + 60 s, expiresAt, jwt.exp) - 5 s`, then `answerUntil`
/// from the payload when it is earlier.
int pushAnswerUntil({
  required int receivedAt,
  int? expiresAt,
  int? answerUntil,
  int? jwtExpMs,
}) {
  var end = receivedAt + kCallRingTimeoutMs;
  if (expiresAt != null && expiresAt > 0 && expiresAt < end) end = expiresAt;
  if (jwtExpMs != null && jwtExpMs > 0 && jwtExpMs < end) end = jwtExpMs;
  var until = end - kCallAnswerBufferMs;
  if (answerUntil != null && answerUntil > 0 && answerUntil < until) {
    until = answerUntil;
  }
  return until;
}

/// Web callSlice.shouldIgnoreIncomingToken: a new ring may replace only an
/// idle or failed call, or a ring whose cancel was lost (different callId).
bool shouldIgnoreIncomingToken(
  CallSessionState current, {
  String? callId,
  required String roomJid,
}) {
  if (current.phase == CallPhase.idle || current.phase == CallPhase.error) {
    return false;
  }
  if (!current.isRingingIncoming) return true;
  final a = current.callId ?? '';
  final b = callId ?? '';
  if (a.isNotEmpty || b.isNotEmpty) return a == b;
  return current.roomJid == roomJid;
}

bool _trueish(String? v) {
  final s = (v ?? '').trim().toLowerCase();
  return s == 'true' || s == '1';
}

/// A call-state counts as missed when `missed` is true/1, or `state`,
/// `event` or `reason` is `missed`.
bool isMissedCallState(Map<String, String> attrs) =>
    _trueish(attrs['missed']) ||
    (attrs['state'] ?? '').toLowerCase() == 'missed' ||
    (attrs['event'] ?? '').toLowerCase() == 'missed' ||
    (attrs['reason'] ?? '').toLowerCase() == 'missed';

bool isDeclinedCallState(Map<String, String> attrs) =>
    _trueish(attrs['declined']);

/// Short-lived memory of calls already accepted, declined or cancelled.
class HandledCalls {
  HandledCalls({int Function()? now})
      : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  final int Function() _now;
  final Map<String, int> _at = <String, int>{};

  /// Notification key: `callId`, else `room:<bare room>`.
  static String keyOf({String? callId, String? roomBareName}) {
    if ((callId ?? '').isNotEmpty) return callId!;
    if ((roomBareName ?? '').isNotEmpty) return 'room:$roomBareName';
    return 'incoming-call';
  }

  void mark(String key) {
    _purge();
    _at[key] = _now();
  }

  bool contains(String key) {
    _purge();
    return _at.containsKey(key);
  }

  void clear() => _at.clear();

  void _purge() {
    final cutoff = _now() - kHandledCallsTtlMs;
    _at.removeWhere((_, at) => at < cutoff);
  }
}
