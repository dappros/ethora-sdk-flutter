import 'package:ethora_sdk_flutter/src/calls/call_log.dart';
import 'package:ethora_sdk_flutter/src/calls/call_push.dart';
import 'package:ethora_sdk_flutter/src/calls/call_mode.dart';
import 'package:ethora_sdk_flutter/src/calls/call_state.dart';
import 'package:ethora_sdk_flutter/src/calls/call_timing.dart';
import 'package:ethora_sdk_flutter/src/i18n/chat_i18n.dart';
import 'package:ethora_sdk_flutter/src/models/chat_message.dart';
import 'package:ethora_sdk_flutter/src/models/chat_user.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const t0 = 1760000000000;

  test('answerUntil: server expiresAt, else issuedAt + 60 s, minus 5 s', () {
    expect(computeAnswerUntil(tokenIssuedAt: t0), t0 + 55000);
    expect(
      computeAnswerUntil(tokenIssuedAt: t0, ringExpiresAt: t0 + 30000),
      t0 + 25000,
    );
    expect(
      computeAnswerUntil(tokenIssuedAt: t0, jwtExpMs: t0 + 20000),
      t0 + 15000,
    );
  });

  test('outgoing result deadline is ring end + 5 s', () {
    expect(outgoingResultDeadline(startedAt: t0), t0 + 65000);
    expect(
      outgoingResultDeadline(startedAt: t0, ringExpiresAt: t0 + 40000),
      t0 + 45000,
    );
  });

  test('push freshness takes the earliest deadline', () {
    expect(pushAnswerUntil(receivedAt: t0), t0 + 55000);
    expect(
      pushAnswerUntil(
          receivedAt: t0, expiresAt: t0 + 30000, jwtExpMs: t0 + 40000),
      t0 + 25000,
    );
    expect(
      pushAnswerUntil(receivedAt: t0, answerUntil: t0 + 10000),
      t0 + 10000,
    );
  });

  test('late or duplicate tokens never replace a call in progress', () {
    const idle = CallSessionState.idle;
    expect(shouldIgnoreIncomingToken(idle, roomJid: 'r'), false);
    final ringing = CallSessionState.incoming(
      roomJid: 'r@c',
      token: 't',
      callId: 'a',
      nowMs: t0,
    );
    expect(shouldIgnoreIncomingToken(ringing, callId: 'a', roomJid: 'r@c'),
        true);
    expect(shouldIgnoreIncomingToken(ringing, callId: 'b', roomJid: 'r@c'),
        false);
    final connecting = ringing.accepted(t0);
    expect(shouldIgnoreIncomingToken(connecting, callId: 'b', roomJid: 'x'),
        true);
  });

  test('missed call-state detection', () {
    expect(isMissedCallState({'missed': '1'}), true);
    expect(isMissedCallState({'state': 'missed'}), true);
    expect(isMissedCallState({'reason': 'missed'}), true);
    expect(isMissedCallState({'state': 'ended'}), false);
  });

  test('handled calls are remembered for 2 minutes', () {
    var now = t0;
    final handled = HandledCalls(now: () => now);
    handled.mark(HandledCalls.keyOf(callId: 'c1'));
    expect(handled.contains('c1'), true);
    expect(HandledCalls.keyOf(roomBareName: 'r'), 'room:r');
    now += kHandledCallsTtlMs + 1;
    expect(handled.contains('c1'), false);
  });

  test('offer is re-sent every 4 s through the ring window', () {
    expect(kP2pOfferResendMs.length, 14);
    expect(kP2pOfferResendMs.last, 56000);
  });

  test('call push defaults to audio and reads the deadlines', () {
    final push = parseCallPush({
      'type': 'call',
      'callId': 'c',
      'expiresAt': '${t0 + 1000}',
      'answerUntil': '${t0 + 500}',
    });
    expect(push.kind, CallKind.audio);
    expect(push.expiresAt, t0 + 1000);
    expect(push.answerUntil, t0 + 500);
    expect(parseCallPush({'kind': 'video'}).kind, CallKind.video);
  });

  group('call log outcome', () {
    ChatMessage log(Map<String, String> data, {String id = 'x'}) =>
        ChatMessage(
          id: id,
          roomJid: 'r@c',
          text: 'call-state',
          user: const ChatUser(id: 'me'),
          createdAtMs: t0,
          data: <String, String>{'type': 'call-state', ...data},
        );
    final strings = ChatStrings.resolve('en', null);

    test('declined and missed labels', () {
      final declined = CallLogInfo.fromMessage(
        log({'callId': 'c', 'declined': 'true', 'callerXmppUsername': 'me'}),
        selfXmppUsername: 'me',
      )!;
      expect(declined.label(strings), 'Declined');
      final missedOut = CallLogInfo.fromMessage(
        log({'callId': 'c', 'missed': '1', 'callerXmppUsername': 'me'}),
        selfXmppUsername: 'me',
      )!;
      expect(missedOut.label(strings), 'No answer');
    });

    test('an explicit outcome wins the merge', () {
      final local = log({'callId': 'c', 'durationMs': '0'}, id: 'calllog-c');
      final server = log({'callId': 'c', 'missed': 'true'}, id: '99');
      expect(mergeCallLog(local, server).id, '99');
      expect(mergeCallLog(server, local).id, '99');
    });
  });
}
