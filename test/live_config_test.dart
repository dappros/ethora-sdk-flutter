import 'package:ethora_sdk_flutter/src/core/live_config.dart';
import 'package:ethora_sdk_flutter/src/models/chat_component_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('remote record keeps only valid allowlisted keys', () {
    final r = parseRemoteConfigRecord({
      'colorScheme': 'DARK',
      'colors.primary': ' #ff0000 ',
      'colors.secondary': 'url(javascript:x)',
      'typography.fontSize': '1.5rem',
      'typography.fontFamily': 'Inter, sans-serif',
      'disableHeader': 'yes',
      'disableMedia': 'maybe',
      'customTypingIndicator.text': 'a\u0001b',
      'customTypingIndicator.position': 'top',
      'appId': 'nope',
      'xmppSettings.host': 'evil',
    });
    expect(r, {
      'colorScheme': 'dark',
      'colors.primary': '#ff0000',
      'typography.fontSize': 24.0,
      'typography.fontFamily': 'Inter, sans-serif',
      'disableHeader': true,
      'customTypingIndicator.position': 'top',
    });
    expect(parseRemoteConfigRecord({'typography.fontSize': '200px'}), isEmpty);
  });

  test('record lays over the host config, siblings kept', () {
    const base = ChatComponentConfig(
      appId: 'a',
      colors: ChatColors(primary: '#111111', secondary: '#222222'),
      disableHeader: false,
    );
    final out = applyRemoteConfigRecord(base, {
      'colors.primary': '#333333',
      'disableHeader': true,
      'colorScheme': 'dark',
    });
    expect(out.colors!.primary, '#333333');
    expect(out.colors!.secondary, '#222222');
    expect(out.disableHeader, true);
    expect(out.colorScheme, ChatColorScheme.dark);
    expect(out.appId, 'a');
  });

  test('withVisualFrom takes look and layout only; removed typography resets',
      () {
    const current = ChatComponentConfig(
      appId: 'a',
      baseUrl: 'https://x',
      typography: ChatTypography(fontFamily: 'Inter'),
    );
    const next = ChatComponentConfig(appId: 'b', disableRooms: true);
    final out = current.withVisualFrom(next);
    expect(out.appId, 'a');
    expect(out.baseUrl, 'https://x');
    expect(out.disableRooms, true);
    expect(out.typography, isNull);
  });

  test('origin strips the api version', () {
    expect(remoteConfigOrigin('https://api.chat.ethora.com/v1/'),
        'https://api.chat.ethora.com');
    expect(remoteConfigOrigin('https://h/v2'), 'https://h');
  });

  test('fetch is public and reads the version', () async {
    late http.Request seen;
    final client = MockClient((r) async {
      seen = r;
      return http.Response(
        '{"config":{"colors.primary":"#000"},"version":"bad version!"}',
        200,
      );
    });
    final result = await fetchRemoteConfig(
      origin: 'https://h',
      appId: 'app_1',
      version: '7',
      client: client,
    );
    expect(seen.url.toString(),
        'https://h/v2/chat-component/config?appId=app_1&v=7');
    expect(seen.headers.containsKey('Authorization'), false);
    expect(result.record, {'colors.primary': '#000'});
    expect(result.version, '0');
  });

  test('config event sender rules', () {
    expect(isTrustedConfigEventSender('xmpp.test', 'xmpp.test'), true);
    expect(isTrustedConfigEventSender('admin@xmpp.test', 'xmpp.test'), true);
    expect(isTrustedConfigEventSender('xmpp.test/r', 'xmpp.test'), false);
    expect(isTrustedConfigEventSender('evil.test', 'xmpp.test'), false);
    expect(
      isTrustedConfigEventSender('xmpp.test', 'xmpp.test',
          trustedSenders: ['admin']),
      false,
    );
    expect(isValidRemoteAppId('app_1'), true);
    expect(isValidRemoteVersion('v 1'), false);
  });
}
