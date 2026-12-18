// Live config and remoteAppearance (web helpers/liveConfig.ts,
// useRemoteAppearance.ts): visual keys that may change on a mounted chat,
// their validators, and the public server record that overrides them.

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/chat_component_config.dart';

final RegExp _color = RegExp(
  r'^(#?[0-9a-f]{3,8}|(rgb|rgba|hsl|hsla)\([0-9.,%\s/]+\)|[a-z]{3,20})$',
  caseSensitive: false,
);
final RegExp _fontFamily = RegExp(r'''^[\p{L}\p{N} ,'"_-]{1,120}$''', unicode: true);
final RegExp _fontSize = RegExp(r'^(\d+(?:\.\d+)?)(px|rem|em)?$');
final RegExp _googleFamily = RegExp(r'^[A-Za-z0-9 +]{1,80}$');
final RegExp _appIdShape = RegExp(r'^[A-Za-z0-9_-]{1,64}$');
final RegExp _versionShape = RegExp(r'^[A-Za-z0-9._-]{1,40}$');

bool isValidRemoteAppId(String? v) => v != null && _appIdShape.hasMatch(v);
bool isValidRemoteVersion(String? v) => v != null && _versionShape.hasMatch(v);

enum _Kind { scheme, color, fontFamily, fontSize, googleFamily, flag, text, position }

const Map<String, _Kind> _allow = <String, _Kind>{
  'colorScheme': _Kind.scheme,
  'colors.primary': _Kind.color,
  'colors.secondary': _Kind.color,
  'colors.icons': _Kind.color,
  'colors.iconsBg': _Kind.color,
  'colors.ownMessageBackground': _Kind.color,
  'colors.otherMessageBackground': _Kind.color,
  'colors.inputBackground': _Kind.color,
  'backgroundChat.color': _Kind.color,
  'typography.fontFamily': _Kind.fontFamily,
  'typography.fontSize': _Kind.fontSize,
  'typography.googleFontsFamily': _Kind.googleFamily,
  'disableHeader': _Kind.flag,
  'disableMedia': _Kind.flag,
  'disableRooms': _Kind.flag,
  'disableRoomMenu': _Kind.flag,
  'disableNewChatButton': _Kind.flag,
  'disableUserCount': _Kind.flag,
  'disableTypingIndicator': _Kind.flag,
  'disableProfilesInteractions': _Kind.flag,
  'chatHeaderBurgerMenu': _Kind.flag,
  'chatHeaderSettings.hideSearch': _Kind.flag,
  'blockMessageSendingWhenProcessing': _Kind.flag,
  'customTypingIndicator.enabled': _Kind.flag,
  'translates.enabled': _Kind.flag,
  'secondarySendButton.enabled': _Kind.flag,
  'customTypingIndicator.text': _Kind.text,
  'customTypingIndicator.position': _Kind.position,
};

Object? _validate(_Kind kind, Object? raw) {
  if (raw is! String && raw is! bool && raw is! num) return null;
  switch (kind) {
    case _Kind.scheme:
      final v = '$raw'.trim().toLowerCase();
      return const <String>{'light', 'dark', 'system'}.contains(v) ? v : null;
    case _Kind.color:
      if (raw is! String) return null;
      final v = raw.trim();
      return _color.hasMatch(v) ? v : null;
    case _Kind.fontFamily:
      if (raw is! String) return null;
      final v = raw.trim();
      return _fontFamily.hasMatch(v) ? v : null;
    case _Kind.googleFamily:
      if (raw is! String) return null;
      final v = raw.trim();
      return _googleFamily.hasMatch(v) ? v : null;
    case _Kind.fontSize:
      final m = _fontSize.firstMatch('$raw'.trim());
      if (m == null) return null;
      var px = double.parse(m.group(1)!);
      if (m.group(2) == 'rem' || m.group(2) == 'em') px *= 16;
      if (px <= 0 || px > 96) return null;
      return (px * 100).round() / 100;
    case _Kind.flag:
      if (raw is bool) return raw;
      final v = '$raw'.trim().toLowerCase();
      if (const <String>{'true', '1', 'yes'}.contains(v)) return true;
      if (const <String>{'false', '0', 'no'}.contains(v)) return false;
      return null;
    case _Kind.text:
      if (raw is! String) return null;
      if (raw.length > 80) return null;
      if (RegExp(r'[\u0000-\u001F\u007F]').hasMatch(raw)) return null;
      return raw;
    case _Kind.position:
      final v = '$raw'.trim();
      return const <String>{'bottom', 'top', 'overlay', 'floating'}.contains(v)
          ? v
          : null;
  }
}

/// Keeps only allowlisted dotted keys whose value passes its validator
/// (web parseRemoteConfigRecord).
Map<String, Object> parseRemoteConfigRecord(Object? raw) {
  final out = <String, Object>{};
  if (raw is! Map) return out;
  raw.forEach((key, value) {
    final kind = _allow['$key'];
    if (kind == null) return;
    final v = _validate(kind, value);
    if (v != null) out['$key'] = v;
  });
  return out;
}

/// Lays [record] over [base] (server wins for the keys it holds). Keys the
/// Flutter config has no field for (background colour, Google fonts,
/// custom typing indicator, secondary send button, block while processing)
/// are accepted and ignored.
ChatComponentConfig applyRemoteConfigRecord(
  ChatComponentConfig base,
  Map<String, Object> record,
) {
  if (record.isEmpty) return base;
  bool? flag(String k) => record[k] as bool?;
  String? str(String k) => record[k] as String?;

  ChatColors? colors = base.colors;
  final colorKeys = record.keys.where((k) => k.startsWith('colors.'));
  if (colorKeys.isNotEmpty) {
    final primary = str('colors.primary') ?? colors?.primary;
    final secondary = str('colors.secondary') ?? colors?.secondary ?? primary;
    if (primary != null && secondary != null) {
      colors = ChatColors(
        primary: primary,
        secondary: secondary,
        icons: str('colors.icons') ?? colors?.icons,
        iconsBg: str('colors.iconsBg') ?? colors?.iconsBg,
        ownMessageBackground: str('colors.ownMessageBackground') ??
            colors?.ownMessageBackground,
        otherMessageBackground: str('colors.otherMessageBackground') ??
            colors?.otherMessageBackground,
        inputBackground:
            str('colors.inputBackground') ?? colors?.inputBackground,
      );
    }
  }

  ChatTypography? typography = base.typography;
  if (record.containsKey('typography.fontFamily') ||
      record.containsKey('typography.fontSize')) {
    typography = ChatTypography(
      fontFamily: str('typography.fontFamily') ?? typography?.fontFamily,
      fontSize: record['typography.fontSize'] ?? typography?.fontSize,
      weights: typography?.weights,
    );
  }

  ChatHeaderSettingsConfig? header = base.chatHeaderSettings;
  final hideSearch = flag('chatHeaderSettings.hideSearch');
  if (hideSearch != null) {
    header = ChatHeaderSettingsConfig(
      roomTitleOverrides: header?.roomTitleOverrides ?? const <String, String>{},
      chatInfoButtonDisabled: header?.chatInfoButtonDisabled ?? false,
      backButtonDisabled: header?.backButtonDisabled ?? false,
      hideSearch: hideSearch,
    );
  }

  ChatTranslatesConfig? translates = base.translates;
  final tEnabled = flag('translates.enabled');
  if (tEnabled != null) {
    final t = translates;
    translates = ChatTranslatesConfig(
      enabled: tEnabled,
      mode: t?.mode ?? 'auto',
      readerLocale: t?.readerLocale,
      onTranslate: t?.onTranslate,
      showTranslateForMessage: t?.showTranslateForMessage,
      showMachineTranslationNotice: t?.showMachineTranslationNotice,
      languages: t?.languages,
    );
  }

  final scheme = switch (str('colorScheme')) {
    'light' => ChatColorScheme.light,
    'dark' => ChatColorScheme.dark,
    'system' => ChatColorScheme.system,
    _ => null,
  };

  return base.copyWithVisual(
    colorScheme: scheme,
    colors: colors,
    typography: typography,
    disableHeader: flag('disableHeader'),
    disableMedia: flag('disableMedia'),
    disableRooms: flag('disableRooms'),
    disableRoomMenu: flag('disableRoomMenu'),
    disableNewChatButton: flag('disableNewChatButton'),
    disableUserCount: flag('disableUserCount'),
    disableTypingIndicator: flag('disableTypingIndicator'),
    disableProfilesInteractions: flag('disableProfilesInteractions'),
    chatHeaderBurgerMenu: flag('chatHeaderBurgerMenu'),
    chatHeaderSettings: header,
    translates: translates,
  );
}

/// API origin of the public config route: trailing slashes and `/v1` or
/// `/v2` stripped.
String remoteConfigOrigin(String? baseUrl) {
  var v = (baseUrl ?? 'https://api.chat.ethora.com').trim();
  v = v.replaceFirst(RegExp(r'/+$'), '');
  v = v.replaceFirst(RegExp(r'/v[12]$'), '');
  return v.replaceFirst(RegExp(r'/+$'), '');
}

class RemoteConfigResult {
  const RemoteConfigResult(this.record, this.version);
  final Map<String, Object> record;
  final String version;
}

/// `GET {origin}/v2/chat-component/config?appId=..[&v=..]`: public, no auth
/// header, no cookies. Throws on a non-2xx answer or a network error.
Future<RemoteConfigResult> fetchRemoteConfig({
  required String origin,
  required String appId,
  String? version,
  http.Client? client,
}) async {
  final query = <String, String>{
    'appId': appId,
    if (isValidRemoteVersion(version)) 'v': version!,
  };
  final uri = Uri.parse('$origin/v2/chat-component/config')
      .replace(queryParameters: query);
  final c = client ?? http.Client();
  final response = await c
      .get(uri, headers: const <String, String>{'Accept': 'application/json'});
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw StateError('remote_config_http_${response.statusCode}');
  }
  final body = jsonDecode(response.body);
  final map = body is Map ? body : const <String, dynamic>{};
  final v = map['version'];
  return RemoteConfigResult(
    parseRemoteConfigRecord(map['config']),
    isValidRemoteVersion(v is String ? v : null) ? v as String : '0',
  );
}

/// Trust rule of `chat-component-config-updated`: the usual bare
/// `local@ownDomain` sender, or the bare own domain itself (announce). A
/// pinned [trustedSenders] list must name the domain.
bool isTrustedConfigEventSender(
  String from,
  String ownDomain, {
  List<String>? trustedSenders,
}) {
  final value = from.trim().toLowerCase();
  if (value.isEmpty || value.contains('/')) return false;
  final domain = ownDomain.toLowerCase();
  if (!value.contains('@')) {
    if (value != domain || domain.isEmpty) return false;
    if (trustedSenders == null || trustedSenders.isEmpty) return true;
    return trustedSenders.any((e) => e.trim().toLowerCase() == value);
  }
  final at = value.indexOf('@');
  if (value.substring(at + 1) != domain) return false;
  if (trustedSenders == null || trustedSenders.isEmpty) return true;
  final local = value.substring(0, at);
  return trustedSenders.any((e) {
    final t = e.trim().toLowerCase();
    return t == value || t == local;
  });
}
