import 'package:ethora_sdk_flutter/src/core/chat_link.dart';
import 'package:ethora_sdk_flutter/src/core/trust_safety.dart';
import 'package:ethora_sdk_flutter/src/models/chat_message.dart';
import 'package:ethora_sdk_flutter/src/models/chat_user.dart';
import 'package:ethora_sdk_flutter/src/networking/api_client.dart';
import 'package:ethora_sdk_flutter/src/networking/stanza_parser.dart';
import 'package:ethora_sdk_flutter/src/networking/trust_safety_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

class _FakeService implements TrustSafetyService {
  bool gate = true;
  AgeStatus ageStatus = const AgeStatus();
  FileProbe probeResult = FileProbe.ok;
  int probes = 0;
  Set<String> suspended = <String>{};
  List<List<String>> asked = <List<String>>[];
  int? failStatus;

  @override
  ApiClient get api => throw UnimplementedError();

  @override
  Future<bool> ageGate(String appId) async => gate;

  @override
  Future<AgeStatus> getAge() async => ageStatus;

  @override
  Future<AgeStatus> putAge(String dateOfBirth) async =>
      ageStatus = const AgeStatus(isAdult: true, birthYear: 1990);

  @override
  Future<FileProbe> probe(String url, {String? fileToken}) async {
    probes++;
    return probeResult;
  }

  @override
  Future<Set<String>> suspendedStatus(List<String> xmppUsernames) async {
    asked.add(xmppUsernames);
    if (failStatus != null) throw ApiException(failStatus!, '{}');
    return suspended;
  }
}

ChatMessage _msg({
  String id = '100',
  Map<String, String> data = const <String, String>{},
  String user = 'app_bob',
  String text = 'hi',
}) =>
    ChatMessage(
      id: id,
      roomJid: 'r@c',
      text: text,
      user: ChatUser(id: user, xmppUsername: user),
      createdAtMs: 1,
      data: data,
    );

void main() {
  group('REST parsing', () {
    test('age gate defaults to on and reads envelopes', () {
      expect(parseAgeGate({}), true);
      expect(parseAgeGate({'ageGate': false}), false);
      expect(parseAgeGate({'data': {'ageGate': 'false'}}), false);
      expect(
          parseAgeGate({'result': {'effective': {'ageGate': false}}}), false);
    });

    test('age status', () {
      final a = parseAgeStatus({
        'success': true,
        'data': {'age': {'birthYear': 0, 'isAdult': null}},
      });
      expect(a.birthYear, isNull);
      expect(a.isAdult, isNull);
      expect(a.canDeclareAdult, true);
      expect(parseAgeStatus({'isAdult': 'true'}).isAdult, true);
    });

    test('probe classification', () {
      expect(classifyProbe(200, null), FileProbe.ok);
      expect(classifyProbe(302, null), FileProbe.ok);
      expect(classifyProbe(403, 'age-required'), FileProbe.ageRequired);
      expect(classifyProbe(403, 'moderation'), FileProbe.moderation);
      expect(classifyProbe(403, null), FileProbe.forbidden);
      expect(classifyProbe(404, null), FileProbe.unknown);
    });

    test('date of birth validation', () {
      final today = DateTime(2026, 12, 18);
      expect(isValidDateOfBirth('2000-02-29', today), true);
      expect(isValidDateOfBirth('2001-02-29', today), false);
      expect(isValidDateOfBirth('1899-12-31', today), false);
      expect(isValidDateOfBirth('2026-12-19', today), false);
      expect(isValidDateOfBirth('2026-12-18', today), true);
    });

    test('suspended list shapes', () {
      expect(parseSuspendedList({'suspended': ['A_b@x/r']}), {'a_b'});
      expect(parseSuspendedList({'items': ['c']}), {'c'});
      expect(parseSuspendedList({'data': {'suspended': ['d']}}), {'d'});
    });
  });

  group('account blocked', () {
    test('only coded 403s count', () {
      expect(accountBlockedFromResponse(403, '{}'), isNull);
      expect(accountBlockedFromResponse(401, '{"code":"USER_SUSPENDED"}'),
          isNull);
      final info = accountBlockedFromResponse(
        403,
        '{"error":{"code":"USER_SUSPENDED"},"details":{"suspension":'
        '{"reasonCode":"spam","until":"2027-01-01T00:00:00Z"}}}',
      )!;
      expect(info.blocked, 'suspended');
      expect(info.suspension!.reasonCode, 'spam');
      expect(
        accountBlockedFromResponse(403, '{"errors":[{"code":"USER_ARCHIVED"}]}')!
            .blocked,
        'archived',
      );
    });

    test('sign-in paths stay open', () {
      expect(isSignInPath('/v1/users/login-with-email'), true);
      expect(isSignInPath('/users/login'), true);
      expect(isSignInPath('/v2/users/client'), true);
      expect(isSignInPath('/v1/users/login/refresh'), false);
      expect(isSignInPath('/v1/chats/my'), false);
    });

    test('support link rules', () {
      expect(supportContactUri('https://help.x.com')!.host, 'help.x.com');
      expect(supportContactUri('help@x.com')!.scheme, 'mailto');
      expect(supportContactUri('mailto:nobody'), isNull);
      expect(supportContactUri('help.x.com')!.scheme, 'https');
      expect(supportContactUri('javascript:alert(1)'), isNull);
    });
  });

  group('moderation', () {
    XmlElement x(String s) => XmlDocument.parse(s).rootElement;

    test('a bodiless notice is parsed, an archived one skipped', () {
      final n = parseMessageStanza(x(
        '<message type="groupchat" from="room@c/bot"><moderation xmlns="urn:ethora:moderation" '
        'action="hidden" category="toxicity" by="auto" stanza-id="55" user="app_bob" mask-name="true"/></message>',
      ))! as ParsedModerationNotice;
      expect(n.action, 'hidden');
      expect(n.stanzaId, '55');
      expect(n.maskName, true);
      final archived = parseMessageStanza(x(
        '<message><result xmlns="urn:xmpp:mam:2" id="9"><forwarded><message from="room@c/bot">'
        '<moderation xmlns="urn:ethora:moderation" action="blur" stanza-id="55"/></message>'
        '</forwarded></result></message>',
      ));
      expect(archived, isNull);
    });

    test('a moderated archived message keeps its place without a body', () {
      final m = parseMessageStanza(x(
        '<message from="room@c/bob" id="o1"><stanza-id xmlns="urn:xmpp:sid:0" id="1700000000000001"/>'
        '<moderation xmlns="urn:ethora:moderation" action="blurred" category="pii"/>'
        '<data senderFirstName="Suspended" senderLastName="account"/></message>',
      ))! as ParsedChatMessage;
      expect(m.message.moderation!.action, 'blur');
      expect(m.message.moderation!.category, 'pii');
      expect(m.message.senderMasked, true);
    });

    test('actions normalize', () {
      expect(normalizeModerationAction('Hide'), ModerationAction.hidden);
      expect(normalizeModerationAction('keep'), ModerationAction.restore);
      expect(normalizeModerationAction('mask'), ModerationAction.masked);
      expect(normalizeModerationAction('x'), isNull);
    });

    test('hidden strips content, restore lifts only blur', () {
      final hidden = applyModerationToMessage(
        _msg(data: {'caption': 'c', 'location': 'l', 'senderJID': 'j'}),
        ModerationAction.hidden,
      );
      expect(hidden.text, '');
      expect(hidden.data.containsKey('caption'), false);
      expect(hidden.data['senderJID'], 'j');
      expect(hidden.moderation!.action, 'hidden');
      final restored = applyModerationToMessage(hidden, ModerationAction.restore);
      expect(restored.moderation!.action, 'hidden');
      final blurred = applyModerationToMessage(_msg(), ModerationAction.blur,
          maskName: true);
      expect(blurred.senderMasked, true);
      final lifted = applyModerationToMessage(blurred, ModerationAction.restore);
      expect(lifted.moderation, isNull);
      expect(lifted.senderMasked, false);
    });
  });

  group('reveal flow', () {
    TrustSafetyRuntime rt(_FakeService s) =>
        TrustSafetyRuntime(service: s, appId: () => 'app', selfLocal: () => 'me');

    test('own media reveals without checks', () async {
      final s = _FakeService();
      final r = rt(s);
      final m = _msg(data: {'isSensitive': 'true'});
      expect(r.isCovered(m, own: true), true);
      expect(await r.reveal(m, own: true), RevealOutcome.revealed);
      expect(s.probes, 0);
      expect(r.isCovered(m, own: true), false);
    });

    test('unknown age asks, adult reveals after the probe', () async {
      final s = _FakeService();
      final r = rt(s);
      final m = _msg(data: {'isSensitive': 'true'});
      expect(await r.reveal(m, own: false, originalUrl: 'https://f/x.png'),
          RevealOutcome.needAge);
      await r.declareAge('1990-01-01');
      expect(
        await r.reveal(m,
            own: false, originalUrl: 'https://f/x.png', afterDialog: true),
        RevealOutcome.revealed,
      );
    });

    test('minor and moderation outcomes', () async {
      final s = _FakeService()..ageStatus = const AgeStatus(isAdult: false);
      final r = rt(s);
      expect(await r.reveal(_msg(), own: false), RevealOutcome.unavailable);
      final s2 = _FakeService()
        ..gate = false
        ..probeResult = FileProbe.moderation;
      final r2 = rt(s2);
      expect(await r2.reveal(_msg(id: '7'), own: false, originalUrl: 'u'),
          RevealOutcome.removed);
      expect(r2.mediaBlock('7'), 'moderation');
    });
  });

  group('suspended peers', () {
    test('batches names, skips self and keeps answers 5 minutes', () async {
      final s = _FakeService()..suspended = {'app_bob'};
      var now = 1000000;
      final r = TrustSafetyRuntime(
        service: s,
        appId: () => 'app',
        selfLocal: () => 'app_me',
        now: () => now,
      );
      r.watch(['app_bob@x', 'APP_ME', 'app_ann']);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(s.asked.single.toSet(), {'app_bob', 'app_ann'});
      expect(r.isSuspended('app_bob'), true);
      expect(r.isSuspended('app_ann'), false);
      r.watch(['app_bob']);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(s.asked, hasLength(1));
      now += 5 * 60 * 1000 + 1;
      r.watch(['app_bob']);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(s.asked, hasLength(2));
    });

    test('a missing route stops lookups', () async {
      final s = _FakeService()..failStatus = 404;
      final r = TrustSafetyRuntime(
          service: s, appId: () => 'a', selfLocal: () => 'me');
      r.watch(['x']);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      r.watch(['y']);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(s.asked, hasLength(1));
    });
  });

  test('blocked ids match with or without the app prefix', () {
    expect(blockedIdOf('appid_user@x/r'), 'user');
    expect(blockedIdOf('user'), 'user');
  });

  group('chat links', () {
    test('chatId / qrChatId with optional message', () {
      final t = parseChatLink('https://app.x.com/?chatId=room1&msgId=55',
          conference: 'conference.x')!;
      expect(t.roomJid, 'room1@conference.x');
      expect(t.messageId, '55');
      expect(
        parseChatLink('https://x/?qrChatId=a@b', conference: '')!.roomJid,
        'a@b',
      );
      expect(parseChatLink('https://x/?chatId=a', conference: ''), isNull);
      expect(parseChatLink('ftp://x/?chatId=a', conference: 'c'), isNull);
      expect(parseChatLink('https://x/?other=1', conference: 'c'), isNull);
    });

    test('room access classification', () {
      expect(roomAccessFromFeatures(['muc_open', 'muc_membersonly']),
          RoomAccess.membersOnly);
      expect(roomAccessFromFeatures(['muc_open']), RoomAccess.open);
      expect(roomAccessFromError('item-not-found'), RoomAccess.notFound);
      expect(roomAccessFromError('registration-required'),
          RoomAccess.membersOnly);
      expect(roomAccessFromError('remote-server-timeout'), RoomAccess.unknown);
    });
  });
}
