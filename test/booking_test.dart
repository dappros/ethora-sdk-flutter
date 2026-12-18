import 'package:ethora_sdk_flutter/src/calls/booking/pending_scheduled_call.dart';
import 'package:ethora_sdk_flutter/src/calls/booking/scheduled_call_rules.dart';
import 'package:ethora_sdk_flutter/src/calls/booking/scheduled_calls_api.dart';
import 'package:ethora_sdk_flutter/src/models/chat_message.dart';
import 'package:ethora_sdk_flutter/src/models/chat_user.dart';
import 'package:ethora_sdk_flutter/src/networking/api_client.dart';
import 'package:ethora_sdk_flutter/src/push/push_storage.dart';
import 'package:flutter_test/flutter_test.dart';

const _slug = 'AbCdEfGhIjKlMnOpQr12';

void main() {
  group('phase', () {
    const start = '2026-12-18T15:00:00Z';
    final t = DateTime.parse(start).millisecondsSinceEpoch;
    ScheduledCallPhase at(int ms, {bool cancelled = false}) =>
        scheduledCallPhase(
            startAt: start,
            durationMinutes: 30,
            cancelled: cancelled,
            nowMs: ms);
    test('upcoming, joinable 15 min before, ended after duration', () {
      expect(at(t - 16 * 60000), ScheduledCallPhase.upcoming);
      expect(at(t - 15 * 60000), ScheduledCallPhase.joinable);
      expect(at(t + 29 * 60000), ScheduledCallPhase.joinable);
      expect(at(t + 30 * 60000), ScheduledCallPhase.ended);
      expect(at(t, cancelled: true), ScheduledCallPhase.cancelled);
      expect(
          scheduledCallPhase(
              startAt: 'nope', durationMinutes: 30, cancelled: false, nowMs: t),
          ScheduledCallPhase.ended);
    });
    test('next transition', () {
      expect(nextPhaseChangeMs(startAt: start, durationMinutes: 30, nowMs: t - 3600000),
          t - 15 * 60000);
      expect(nextPhaseChangeMs(startAt: start, durationMinutes: 30, nowMs: t),
          t + 30 * 60000);
      expect(nextPhaseChangeMs(startAt: start, durationMinutes: 30, nowMs: t + 3600000),
          isNull);
    });
  });

  test('default start is the next quarter hour 15+ min ahead', () {
    final out = defaultScheduleStart(DateTime.utc(2026, 1, 1, 10, 2));
    expect(out.toUtc(), DateTime.utc(2026, 1, 1, 10, 30));
  });

  test('form validation', () {
    final now = DateTime(2026, 6, 1, 12).millisecondsSinceEpoch;
    expect(
      validateScheduleForm(
        title: 'x' * 201,
        description: '',
        start: null,
        durationMinutes: 4,
        nowMs: now,
      ),
      {ScheduleFormError.title, ScheduleFormError.start, ScheduleFormError.duration},
    );
    expect(
      validateScheduleForm(
        title: '',
        description: '',
        start: DateTime(2026, 6, 1, 11, 50),
        durationMinutes: 30,
        nowMs: now,
      ),
      {ScheduleFormError.startPast},
    );
    expect(
      validateScheduleForm(
        title: '',
        description: '',
        start: DateTime(2026, 6, 1, 11, 50),
        durationMinutes: 30,
        nowMs: now,
        skipPastCheck: true,
      ),
      isEmpty,
    );
    expect(combineLocalDateTime(2026, 2, 30, 10, 0), isNull);
  });

  test('duration labels', () {
    expect(scheduledDurationLabel(30).key, 'scheduledCall.duration.min');
    expect(scheduledDurationLabel(120).key, 'scheduledCall.duration.hour');
    expect(scheduledDurationLabel(90).vars, {'h': 1, 'm': 30});
  });

  group('room message meta', () {
    Map<String, String> data([Map<String, String> more = const {}]) => {
          'type': 'scheduledCall',
          'scheduledCallSlug': _slug,
          'scheduledCallStartAt': '2026-12-18T15:00:00Z',
          'scheduledCallDurationMinutes': '0',
          'scheduledCallKind': 'audio',
          'scheduledCallStatus': 'canceled',
          ...more,
        };
    test('parse and defaults', () {
      final m = ScheduledCallMeta.fromData(data())!;
      expect(m.durationMinutes, 30);
      expect(m.audio, true);
      expect(m.status, ScheduledCallStatus.cancelled);
      expect(ScheduledCallMeta.fromData(data({'scheduledCallSlug': 'short'})),
          isNull);
      expect(ScheduledCallMeta.fromData(data({'scheduledCallStartAt': 'x'})),
          isNull);
    });
    test('one card per slug, newest wins', () {
      ChatMessage msg(String id, int at) => ChatMessage(
            id: id,
            roomJid: 'r',
            text: 'x',
            user: const ChatUser(id: 'sys'),
            createdAtMs: at,
            data: data(),
          );
      expect(latestScheduledCallMessageIds([msg('a', 1), msg('b', 2), msg('c', 2)]),
          {'c'});
    });
  });

  test('who may edit', () {
    expect(canManageScheduledCallRule(userId: 'u', createdBy: 'u'), true);
    expect(canManageScheduledCallRule(userId: 'u', createdBy: null), false);
    expect(canManageScheduledCallRule(userId: 'u', createdBy: 'x', roomOwner: true),
        true);
    expect(canManageScheduledCallRule(userId: 'u', createdBy: 'x', roomCreatedBy: 'u'),
        true);
  });

  test('calendar link safety', () {
    expect(
        safeCalendarLink('https://calendar.google.com/x',
            kind: 'google', slug: _slug),
        isNotNull);
    expect(safeCalendarLink('http://calendar.google.com/x',
        kind: 'google', slug: _slug), isNull);
    expect(safeCalendarLink('https://evil.com/x', kind: 'outlook', slug: _slug),
        isNull);
    expect(
        safeCalendarLink('https://api.x/v1/chats/calls/scheduled/$_slug.ics',
            kind: 'ics', slug: _slug, apiOrigin: 'https://api.x'),
        isNotNull);
    expect(
        safeCalendarLink('https://evil/v1/chats/calls/scheduled/$_slug.ics',
            kind: 'ics', slug: _slug, apiOrigin: 'https://api.x'),
        isNull);
  });

  group('deep links', () {
    test('https on allowed hosts only', () {
      expect(parseScheduledCallLink('https://app.chat.ethora.com/call/$_slug'),
          _slug);
      expect(parseScheduledCallLink('https://app.chat.ethora.com/call/$_slug/?x=1#y'),
          _slug);
      expect(parseScheduledCallLink('https://other.com/call/$_slug'), isNull);
      expect(
          parseScheduledCallLink('https://other.com/call/$_slug',
              hosts: ['https://Other.com']),
          _slug);
      expect(parseScheduledCallLink('http://app.chat.ethora.com/call/$_slug'),
          isNull);
      expect(
          parseScheduledCallLink('https://u@app.chat.ethora.com/call/$_slug'),
          isNull);
      expect(parseScheduledCallLink('https://app.chat.ethora.com/x/call/$_slug'),
          isNull);
    });
    test('custom schemes', () {
      expect(parseScheduledCallLink('myapp://call/$_slug'), _slug);
      expect(parseScheduledCallLink('myapp:///call/$_slug'), _slug);
      expect(parseScheduledCallLink('myapp://call/$_slug', schemes: ['other']),
          isNull);
      expect(parseScheduledCallLink('javascript://call/$_slug'), isNull);
    });
  });

  test('reminder push', () {
    expect(isScheduledCallReminderPush({'type': 'scheduledCallReminder'}), true);
    expect(scheduledCallSlugFromPush({'type': 'scheduledCallReminder', 'slug': _slug}),
        _slug);
    expect(
        scheduledCallSlugFromPush({
          'type': 'scheduledCallReminder',
          'slug': 'bad',
          'joinUrl': 'https://app.chat.ethora.com/call/$_slug',
        }),
        _slug);
    expect(scheduledCallSlugFromPush({'type': 'message', 'slug': _slug}), isNull);
  });

  test('api errors map to reasons', () {
    expect(scheduledCallErrorOf(ApiException(404, '{}')).reason, 'not-found');
    expect(scheduledCallErrorOf(ApiException(403, '{"error":"not-a-member"}')).reason,
        'not-a-member');
    expect(scheduledCallErrorOf(ApiException(403, '{"error":"nope"}')).reason,
        'forbidden');
    expect(scheduledCallErrorOf(ApiException(400, '{"code":"START_IN_PAST"}')).code,
        'START_IN_PAST');
    expect(scheduledCallErrorOf(StateError('x')).reason, 'network');
  });

  test('held link keeps the newest slug for 30 minutes', () async {
    var now = 1000000;
    final storage = MemoryPushStorage();
    final p = PendingScheduledCall(storage: storage, now: () => now);
    await p.hold(_slug);
    expect(p.slug, _slug);
    final restored = PendingScheduledCall(storage: storage, now: () => now);
    await restored.restore();
    expect(restored.slug, _slug);
    now += kPendingScheduledCallTtlMs + 1;
    expect(restored.slug, isNull);
  });
}
