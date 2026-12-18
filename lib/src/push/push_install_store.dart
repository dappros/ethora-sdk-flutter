// One push token per install (RN pushInstallStore.ts): a random device id
// kept in device-only secure storage, and the tokens this install
// registered, so a rotated token replaces the old one on the server.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

const String kPushDeviceIdKey = 'ethora_push_device_id';
const String kPushRegistrationsKey = 'ethora_push_registrations';
const int kMaxRememberedRegistrations = 8;

abstract class PushInstallStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

/// Keychain (this device only, after first unlock) / Android keystore
/// backed storage: never restored from a backup onto another device.
class SecurePushInstallStore implements PushInstallStore {
  SecurePushInstallStore()
      : _storage = const FlutterSecureStorage(
          iOptions: IOSOptions(
            accountName: 'ethora.push.install',
            accessibility: KeychainAccessibility.first_unlock_this_device,
          ),
          aOptions: AndroidOptions(encryptedSharedPreferences: true),
        );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
}

class MemoryPushInstallStore implements PushInstallStore {
  final Map<String, String> values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

final RegExp _deviceIdShape = RegExp(r'^[0-9a-f]{32}$');

/// The install's device id: created once (16 random bytes, hex), verified
/// by reading it back. Null when storage does not keep it or takes over 3 s.
Future<String?> loadPushDeviceId(PushInstallStore store) async {
  Future<String?> run() async {
    final existing = await store.read(kPushDeviceIdKey);
    if (existing != null && _deviceIdShape.hasMatch(existing)) return existing;
    final rnd = Random.secure();
    final id = List<int>.generate(16, (_) => rnd.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    await store.write(kPushDeviceIdKey, id);
    final back = await store.read(kPushDeviceIdKey);
    return back == id ? id : null;
  }

  try {
    return await run().timeout(const Duration(seconds: 3));
  } catch (_) {
    return null;
  }
}

/// A token this install registered.
class RememberedPushRegistration {
  const RememberedPushRegistration({
    required this.token,
    required this.tokenType,
    required this.appId,
    required this.xmppUsername,
    required this.server,
  });

  final String token;
  final String tokenType;
  final String appId;
  final String xmppUsername;
  final String server;

  Map<String, String> toJson() => <String, String>{
        'token': token,
        'tokenType': tokenType,
        'appId': appId,
        'xmppUsername': xmppUsername,
        'server': server,
      };

  static RememberedPushRegistration? fromJson(Object? raw) {
    if (raw is! Map) return null;
    String f(String k) => '${raw[k] ?? ''}';
    if (f('token').isEmpty) return null;
    return RememberedPushRegistration(
      token: f('token'),
      tokenType: f('tokenType'),
      appId: f('appId'),
      xmppUsername: f('xmppUsername'),
      server: f('server'),
    );
  }

  bool sameAccount(RememberedPushRegistration o) =>
      appId == o.appId && xmppUsername == o.xmppUsername && server == o.server;
}

Future<List<RememberedPushRegistration>> readRememberedRegistrations(
  PushInstallStore store,
) async {
  try {
    final raw = await store.read(kPushRegistrationsKey);
    if (raw == null || raw.isEmpty) return <RememberedPushRegistration>[];
    final decoded = jsonDecode(raw);
    if (decoded is! List) return <RememberedPushRegistration>[];
    return decoded
        .map(RememberedPushRegistration.fromJson)
        .whereType<RememberedPushRegistration>()
        .toList();
  } catch (_) {
    return <RememberedPushRegistration>[];
  }
}

Future<void> writeRememberedRegistrations(
  PushInstallStore store,
  List<RememberedPushRegistration> list,
) async {
  final kept = list.length > kMaxRememberedRegistrations
      ? list.sublist(list.length - kMaxRememberedRegistrations)
      : list;
  try {
    await store.write(
      kPushRegistrationsKey,
      jsonEncode(kept.map((e) => e.toJson()).toList()),
    );
  } catch (_) {
    // Best effort: the next registration still works.
  }
}

/// Older tokens of the same slot (chat vs VoIP) and account with a
/// different token: the ones to delete after [fresh] registered.
List<RememberedPushRegistration> staleRegistrations(
  List<RememberedPushRegistration> remembered,
  RememberedPushRegistration fresh, {
  required bool Function(String tokenType) isVoip,
}) =>
    remembered
        .where((r) =>
            r.sameAccount(fresh) &&
            r.token != fresh.token &&
            isVoip(r.tokenType) == isVoip(fresh.tokenType))
        .toList();

/// "...last n" of a secret for diagnostics.
String tailOf(String value, int n) =>
    value.length <= n ? value : value.substring(value.length - n);
