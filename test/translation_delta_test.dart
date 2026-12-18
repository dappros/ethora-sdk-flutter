import 'package:ethora_sdk_flutter/src/core/translation.dart';
import 'package:ethora_sdk_flutter/src/models/chat_component_config.dart';
import 'package:ethora_sdk_flutter/src/models/chat_message.dart';
import 'package:ethora_sdk_flutter/src/models/chat_user.dart';
import 'package:flutter_test/flutter_test.dart';

ChatMessage _m({
  String id = '1796456421673119',
  bool pending = false,
  int? since,
  Map<String, String> t = const <String, String>{},
}) =>
    ChatMessage(
      id: id,
      roomJid: 'r@c',
      text: 'bonjour tout le monde',
      user: const ChatUser(id: 'x'),
      createdAtMs: 1000,
      langSource: 'fr',
      translations: t,
      translationPending: pending,
      translationPendingSince: since,
    );

void main() {
  group('pending translation', () {
    test('pending lasts 3 minutes from the mark', () {
      const since = 1700000000000;
      final r = resolveMessageTranslation(_m(pending: true, since: since), 'en',
          nowMs: since + 1000);
      expect(r.isPending, true);
      expect(r.pendingUntil, since + kTranslationPendingMaxAgeMs);
      final late = resolveMessageTranslation(_m(pending: true, since: since),
          'en',
          nowMs: since + kTranslationPendingMaxAgeMs + 1);
      expect(late.isPending, false);
    });

    test('archive id gives the start when no mark time', () {
      final r = resolveMessageTranslation(_m(pending: true), 'en',
          nowMs: 1796456421673 + 10);
      expect(r.pendingUntil, 1796456421673 + kTranslationPendingMaxAgeMs);
    });

    test('never pending with a translation', () {
      final r = resolveMessageTranslation(
          _m(pending: true, since: 1, t: {'en': 'hello everyone'}), 'en',
          nowMs: 2);
      expect(r.hasTranslation, true);
      expect(r.isPending, false);
    });
  });

  group('on-demand scheduler', () {
    test('skips non-numeric ids, caps concurrency, shares a key', () async {
      final scheduler = OnDemandScheduler(maxConcurrent: 1);
      var calls = 0;
      Future<OnDemandResult> req(String r, String id, String l) async {
        calls++;
        return const OnDemandResult(OnDemandStatus.done,
            translations: {'en': 'x'});
      }

      expect(
        scheduler.request(
            roomJid: 'r', archiveId: 'send-1', lang: 'en', requester: req),
        isNull,
      );
      final a = scheduler.request(
          roomJid: 'r', archiveId: '1', lang: 'en', requester: req)!;
      final b = scheduler.request(
          roomJid: 'r', archiveId: '1', lang: 'en', requester: req)!;
      expect(identical(a.future, b.future), true);
      expect((await a.future)!.status, OnDemandStatus.done);
      expect(calls, 1);
    });

    test('unsupported stops the session, failed keys need force', () async {
      final scheduler = OnDemandScheduler();
      final first = scheduler.request(
        roomJid: 'r',
        archiveId: '2',
        lang: 'en',
        requester: (_, __, ___) async =>
            const OnDemandResult(OnDemandStatus.failed, reason: 'timeout'),
      )!;
      await first.future;
      Future<OnDemandResult> ok(String r, String i, String l) async =>
          const OnDemandResult(OnDemandStatus.unsupported);
      expect(
        scheduler.request(
            roomJid: 'r', archiveId: '2', lang: 'en', requester: ok),
        isNull,
      );
      final forced = scheduler.request(
          roomJid: 'r', archiveId: '2', lang: 'en', requester: ok, force: true)!;
      await forced.future;
      expect(scheduler.isAvailable, false);
    });

    test('a queued request is dropped when every holder cancels', () async {
      final scheduler = OnDemandScheduler(maxConcurrent: 0);
      Map<String, String>? settled = {'never': 'x'};
      final t = scheduler.request(
        roomJid: 'r',
        archiveId: '3',
        lang: 'en',
        requester: (_, __, ___) async =>
            const OnDemandResult(OnDemandStatus.done),
        onSettle: (v) => settled = v,
      )!;
      t.cancel();
      expect(await t.future, isNull);
      expect(settled, isNull);
    });

    test('IQ outcomes', () {
      expect(onDemandResultFromIq(errorCondition: 'service-unavailable').status,
          OnDemandStatus.unsupported);
      expect(
          onDemandResultFromIq(errorCondition: 'feature-not-implemented')
              .status,
          OnDemandStatus.unsupported);
      expect(onDemandResultFromIq(errorCondition: 'forbidden').status,
          OnDemandStatus.failed);
      expect(onDemandResultFromIq().reason, 'bad-response');
      expect(onDemandResultFromIq(translations: {'en': 'x'}).status,
          OnDemandStatus.done);
    });
  });

  group('language choices', () {
    const builtins = <ChatLanguageOption>[
      ChatLanguageOption(id: 'en-CA', name: 'English (Canada)'),
    ];
    test('canonicalize', () {
      expect(canonicalizeLanguageTags(['en-ca', 'fr_CA', 'bad tag', 'en-CA']),
          ['en-CA', 'fr-CA']);
    });
    test('server list drives chat and app lists', () {
      const config = ChatComponentConfig(
        translates: ChatTranslatesConfig(languages: ['en-CA', 'de-DE']),
      );
      expect(chatLanguageChoices(config, builtins).map((o) => o.name),
          ['English (Canada)', 'Deutsch']);
      expect(appLanguageChoices(config, builtins).map((o) => o.id), ['en-CA']);
    });
    test('empty server list means no chat languages', () {
      const config =
          ChatComponentConfig(translates: ChatTranslatesConfig(languages: []));
      expect(chatLanguageChoices(config, builtins), isEmpty);
      expect(appLanguageChoices(config, builtins), builtins);
    });
  });
}
