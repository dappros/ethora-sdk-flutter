import 'package:ethora_sdk_flutter/src/core/send_queue_service.dart';
import 'package:ethora_sdk_flutter/src/networking/api_client.dart';
import 'package:ethora_sdk_flutter/src/networking/media_upload_service.dart';
import 'package:ethora_sdk_flutter/src/networking/stanza_parser.dart';
import 'package:ethora_sdk_flutter/src/networking/xmpp_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

XmlElement _x(String xml) => XmlDocument.parse(xml).rootElement;

void main() {
  group('message error', () {
    test('server dedup conflict is tied to the message id', () {
      final e = parseMessageError(_x(
        '<message type="error" id="send-text-message-1" from="room@conference.host" to="me@host/res">'
        '<error type="cancel"><conflict xmlns="urn:ietf:params:xml:ns:xmpp-stanzas"/>'
        '<text xmlns="urn:ietf:params:xml:ns:xmpp-stanzas">Duplicate message: already received</text>'
        '</error></message>',
      ))!;
      expect(e.id, 'send-text-message-1');
      expect(e.roomJid, 'room@conference.host');
      expect(e.isDuplicate, true);
      expect(e.peerSuspended, false);
    });

    test('other conditions give the rejection reason', () {
      final e = parseMessageError(_x(
        '<message type="error" id="m1" from="room@c/x"><error type="auth">'
        '<forbidden xmlns="urn:ietf:params:xml:ns:xmpp-stanzas"/>'
        '<text xmlns="urn:ietf:params:xml:ns:xmpp-stanzas">no</text></error></message>',
      ))!;
      expect(e.isDuplicate, false);
      expect(messageRejectionReason(e),
          'Server rejected the message: forbidden (no)');
      final bare = parseMessageError(
          _x('<message type="error" id="m2" from="r@c"><error/></message>'))!;
      expect(messageRejectionReason(bare),
          'Server rejected the message: unknown');
    });

    test('suspended bounce is flagged', () {
      final e = parseMessageError(_x(
        '<message type="error" id="m1" from="peer@host"><error type="cancel">'
        '<suspended xmlns="urn:ethora:moderation"/></error></message>',
      ))!;
      expect(e.peerSuspended, true);
    });

    test('non-error and id-less stanzas are ignored', () {
      expect(parseMessageError(_x('<message id="a" from="r@c"/>')), isNull);
      expect(parseMessageError(_x('<message type="error" from="r@c"/>')),
          isNull);
    });
  });

  group('translations', () {
    test('parseTranslationsValue keys by language and never throws', () {
      expect(parseTranslationsValue(null), isNull);
      expect(parseTranslationsValue(''), isNull);
      expect(parseTranslationsValue('{bad'), isEmpty);
      expect(
        parseTranslationsValue(
          '{"translates":[{"translatedText":"Ola","language":"pt","languageName":"Portuguese"},'
          '{"translatedText":"x","language":"fr"}]}',
        ),
        {'pt': 'Ola'},
      );
    });

    test('live message carries the namespaced pending mark only', () {
      final parsed = parseMessageStanza(_x(
        '<message from="room@conference.host/nick" type="groupchat" id="msg-1">'
        '<body>hello</body><translate source="en"/>'
        '<stanza-id xmlns="urn:xmpp:sid:0" by="room@conference.host" id="1796456421673119"/>'
        '<translation-pending xmlns="ethora:translate"/></message>',
      ))! as ParsedChatMessage;
      expect(parsed.message.translationPending, true);
      final plain = parseMessageStanza(_x(
        '<message from="room@c/n" type="groupchat" id="m"><body>hi</body>'
        '<translation-pending/></message>',
      ))! as ParsedChatMessage;
      expect(plain.message.translationPending, false);
    });

    test('translation-update needs a bare room sender', () {
      final u = parseTranslationUpdate(_x(
        '<message type="headline" from="room@c" id="t1">'
        '<translation-update xmlns="ethora:translate" id="123" xmppId="send-1" status="done" '
        'value="{&quot;translates&quot;:[{&quot;translatedText&quot;:&quot;Hi&quot;,&quot;language&quot;:&quot;en&quot;,&quot;languageName&quot;:&quot;English&quot;}]}"/>'
        '</message>',
      ))!;
      expect(u.roomJid, 'room@c');
      expect(u.ids, ['123', 'send-1']);
      expect(u.translations, {'en': 'Hi'});
      final failed = parseTranslationUpdate(_x(
        '<message type="headline" from="room@c/x">'
        '<translation-update xmlns="ethora:translate" id="1" status="failed"/></message>',
      ))!;
      expect(failed.roomJid, '');
      expect(failed.translations, isNull);
    });

    test('edit drops or replaces translations', () {
      final pending = parseMessageStanza(_x(
        '<message from="room@c/n" type="groupchat" id="edit-message-1">'
        '<replace id="55" text="new"/><translation-pending xmlns="ethora:translate"/></message>',
      ))! as ParsedEdit;
      expect(pending.translations, isNull);
      expect(pending.translationPending, true);
      final sync = parseMessageStanza(_x(
        '<message from="room@c/n" type="groupchat" id="edit-message-2">'
        '<replace id="55" text="new"/><translations value="{&quot;translates&quot;:[]}"/></message>',
      ))! as ParsedEdit;
      expect(sync.translations, isEmpty);
      expect(sync.translationPending, false);
    });
  });

  group('forced exit presence', () {
    ParsedPresence p(String xml) => parsePresenceStanza(_x(xml))!;
    const head =
        '<presence from="room@conference.x/me" type="unavailable"><x xmlns="http://jabber.org/protocol/muc#user">';

    test('destroy counts without 110', () {
      expect(p('$head<destroy/></x></presence>').isForcedExit(), true);
    });
    test('outcast with own nick counts without 110 or 321', () {
      expect(
        p('$head<item affiliation="outcast"/></x></presence>')
            .isForcedExit(myLocal: 'ME'),
        true,
      );
    });
    test('someone else leaving is ignored', () {
      expect(
        p('<presence from="room@conference.x/bob" type="unavailable">'
                '<x xmlns="http://jabber.org/protocol/muc#user"><item affiliation="none"/>'
                '<status code="321"/></x></presence>')
            .isForcedExit(myLocal: 'me'),
        false,
      );
    });
    test('join error carries the condition', () {
      final e = p('<presence from="room@c/me" type="error"><error type="auth">'
          '<forbidden xmlns="urn:ietf:params:xml:ns:xmpp-stanzas"/></error></presence>');
      expect(e.errorCondition, 'forbidden');
    });
  });

  group('send watchdog', () {
    test('offline extends once then fails', () {
      expect(textWatchdogStep(online: false, extended: false, ageMs: 10000),
          TextWatchdogStep.extend);
      expect(textWatchdogStep(online: false, extended: true, ageMs: 20000),
          TextWatchdogStep.failOffline);
    });
    test('resend until 60 s, then time out', () {
      expect(textWatchdogStep(online: true, extended: false, ageMs: 50000),
          TextWatchdogStep.resend);
      expect(textWatchdogStep(online: true, extended: false, ageMs: 60000),
          TextWatchdogStep.failTimeout);
    });
  });

  group('uploads', () {
    test('422 UPLOAD_BLOCKED_SENSITIVE is a block, plain 422 is not', () {
      expect(
        isUploadBlocked(
            ApiException(422, '{"code":"UPLOAD_BLOCKED_SENSITIVE"}')),
        true,
      );
      expect(
        isUploadBlocked(ApiException(
            422, '{"error":{"code":"UPLOAD_BLOCKED_SENSITIVE"}}')),
        true,
      );
      expect(isUploadBlocked(ApiException(422, '{}')), false);
      expect(isUploadBlocked(ApiException(403, '{"code":"X"}')), false);
    });

    test('first flagged file names the category', () {
      expect(sensitiveOfUploads([{'location': 'a'}]), isNull);
      expect(
        sensitiveOfUploads([
          {'location': 'a'},
          {'sensitive': 'true', 'sensitiveCategory': 'nudity'},
          {'sensitive': true, 'sensitiveCategory': 'other'},
        ]),
        'nudity',
      );
      expect(sensitiveOfUploads([{'sensitive': true}]), '');
    });
  });
}
