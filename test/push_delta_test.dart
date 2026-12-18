import 'package:ethora_sdk_flutter/src/models/chat_message.dart';
import 'package:ethora_sdk_flutter/src/models/chat_user.dart';
import 'package:ethora_sdk_flutter/src/networking/xmpp_client.dart';
import 'package:ethora_sdk_flutter/src/push/push_api.dart';
import 'package:ethora_sdk_flutter/src/push/push_install_store.dart';
import 'package:ethora_sdk_flutter/src/push/push_payload.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('push language order', () {
    expect(resolvePushLanguage(readerLocale: ' fr-CA ', uiLocale: 'en'),
        'fr-CA');
    expect(resolvePushLanguage(uiLocale: '', chatLanguage: 'es'), 'es');
    expect(resolvePushLanguage(), isNull);
  });

  test('device id is 32 hex chars and stable', () async {
    final store = MemoryPushInstallStore();
    final a = await loadPushDeviceId(store);
    expect(a, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(await loadPushDeviceId(store), a);
  });

  test('only the same slot and account are stale', () {
    const fresh = RememberedPushRegistration(
        token: 'new', tokenType: 'fcm', appId: 'a', xmppUsername: 'u', server: 's');
    final list = <RememberedPushRegistration>[
      const RememberedPushRegistration(
          token: 'old', tokenType: 'fcm', appId: 'a', xmppUsername: 'u', server: 's'),
      const RememberedPushRegistration(
          token: 'voip', tokenType: 'apns-voip', appId: 'a', xmppUsername: 'u', server: 's'),
      const RememberedPushRegistration(
          token: 'other', tokenType: 'fcm', appId: 'a', xmppUsername: 'x', server: 's'),
      const RememberedPushRegistration(
          token: 'srv', tokenType: 'fcm', appId: 'a', xmppUsername: 'u', server: 't'),
    ];
    final stale =
        staleRegistrations(list, fresh, isVoip: (t) => t == 'apns-voip');
    expect(stale.map((e) => e.token), ['old']);
  });

  test('remembered registrations keep the last 8', () async {
    final store = MemoryPushInstallStore();
    await writeRememberedRegistrations(store, [
      for (var i = 0; i < 10; i++)
        RememberedPushRegistration(
            token: 't$i', tokenType: 'fcm', appId: 'a', xmppUsername: 'u', server: 's'),
    ]);
    final back = await readRememberedRegistrations(store);
    expect(back.length, 8);
    expect(back.first.token, 't2');
  });

  group('reaction push hint', () {
    final target = ChatMessage(
      id: '1',
      roomJid: 'r@c',
      text: 'x' * 200,
      user: const ChatUser(id: 'bob', xmppUsername: 'app_bob'),
      createdAtMs: 1,
    );
    test('adding to someone else sends the hints, text cut to 120', () {
      final hint = reactionPushHint(
          target: target,
          adding: true,
          next: ['+1'],
          targetIsMine: false,
          e2ee: false)!;
      expect(hint.attributes['push'], 'true');
      expect(hint.attributes['messageAuthor'], 'app_bob');
      expect(hint.messageText.length, kReactionMessageTextMax);
    });
    test('no hint when removing, on my own message, e2ee has no text', () {
      expect(
          reactionPushHint(
              target: target,
              adding: false,
              next: ['+1'],
              targetIsMine: false,
              e2ee: false),
          isNull);
      expect(
          reactionPushHint(
              target: target,
              adding: true,
              next: ['+1'],
              targetIsMine: true,
              e2ee: false),
          isNull);
      expect(
          reactionPushHint(
                  target: target,
                  adding: true,
                  next: ['+1'],
                  targetIsMine: false,
                  e2ee: true)!
              .messageText,
          '');
    });
  });

  test('reaction push detection', () {
    expect(isReactionPush({'type': 'reaction'}), true);
    expect(isReactionPush({'type': 'message'}), false);
  });
}
