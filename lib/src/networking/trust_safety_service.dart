// Trust & Safety REST (web trustSafety.api.ts, fileAccessProbe.ts): app
// policy, the reader's age, the original-file probe and suspended peers.

import 'package:http/http.dart' as http;

import 'api_client.dart';
import 'media_upload_service.dart' show apiErrorCode;

/// The reader's declared age (`GET/PUT /v2/users/me/age`).
class AgeStatus {
  const AgeStatus({
    this.birthYear,
    this.isAdult,
    this.declaredAt,
    this.canDeclareAdult = true,
  });

  final int? birthYear;

  /// null: never declared.
  final bool? isAdult;
  final String? declaredAt;
  final bool canDeclareAdult;
}

/// Outcome of a HEAD on an original file.
enum FileProbe { ok, ageRequired, moderation, forbidden, unknown }

/// `PUT /v2/users/me/age` refused a change (409 or `AGE_LOCKED`).
class AgeLockedException implements Exception {
  const AgeLockedException();
}

Map<String, dynamic> _payload(Map<String, dynamic> body) {
  for (final key in const <String>['data', 'result']) {
    final v = body[key];
    if (v is Map) return Map<String, dynamic>.from(v);
  }
  return body;
}

bool? _bool(Object? v) {
  if (v is bool) return v;
  if (v is String) {
    final s = v.trim().toLowerCase();
    if (s == 'true') return true;
    if (s == 'false') return false;
  }
  return null;
}

/// `ageGate ?? effective.ageGate ?? true`.
bool parseAgeGate(Map<String, dynamic> body) {
  final p = _payload(body);
  final effective = p['effective'];
  return _bool(p['ageGate']) ??
      (effective is Map ? _bool(effective['ageGate']) : null) ??
      true;
}

AgeStatus parseAgeStatus(Map<String, dynamic> body) {
  var p = _payload(body);
  final nested = p['age'];
  if (nested is Map) p = Map<String, dynamic>.from(nested);
  final year = p['birthYear'];
  final y = year is num ? year.toInt() : int.tryParse('${year ?? ''}');
  final declared = p['declaredAt'];
  return AgeStatus(
    birthYear: y != null && y > 0 ? y : null,
    isAdult: _bool(p['isAdult']),
    declaredAt: declared is String ? declared : null,
    canDeclareAdult: _bool(p['canDeclareAdult']) ?? true,
  );
}

FileProbe classifyProbe(int status, String? blockHeader) {
  if (status >= 200 && status < 400) return FileProbe.ok;
  if (status == 403) {
    switch ((blockHeader ?? '').trim().toLowerCase()) {
      case 'age-required':
        return FileProbe.ageRequired;
      case 'moderation':
        return FileProbe.moderation;
      default:
        return FileProbe.forbidden;
    }
  }
  return FileProbe.unknown;
}

/// `{suspended: [...]}`, a bare list, or a `data`/`result` envelope.
Set<String> parseSuspendedList(Map<String, dynamic> body) {
  Object? list = body['suspended'] ?? body['items'];
  if (list == null) {
    final p = _payload(body);
    list = p['suspended'] ?? p['items'];
  }
  if (list is! List) return <String>{};
  return list
      .map((e) => '$e'.split('@').first.split('/').first.toLowerCase())
      .where((e) => e.isNotEmpty)
      .toSet();
}

/// Validates a `YYYY-MM-DD` date of birth: year >= 1900, a real date, not
/// after [today].
bool isValidDateOfBirth(String value, DateTime today) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value.trim());
  if (m == null) return false;
  final y = int.parse(m.group(1)!);
  final mo = int.parse(m.group(2)!);
  final d = int.parse(m.group(3)!);
  if (y < 1900 || mo < 1 || mo > 12 || d < 1) return false;
  final date = DateTime(y, mo, d);
  if (date.month != mo || date.day != d) return false;
  return !date.isAfter(DateTime(today.year, today.month, today.day));
}

class TrustSafetyService {
  TrustSafetyService({required this.api, http.Client? client})
      : _http = client ?? http.Client();

  final ApiClient api;
  final http.Client _http;

  /// App policy; failure counts as gated.
  Future<bool> ageGate(String appId) async {
    try {
      final body =
          await api.get('/v2/apps/${Uri.encodeComponent(appId)}/trust-safety');
      return parseAgeGate(body);
    } catch (_) {
      return true;
    }
  }

  Future<AgeStatus> getAge() async =>
      parseAgeStatus(await api.get('/v2/users/me/age'));

  /// Throws [AgeLockedException] on 409 / `AGE_LOCKED`.
  Future<AgeStatus> putAge(String dateOfBirth) async {
    try {
      return parseAgeStatus(
        await api.put(
          '/v2/users/me/age',
          body: <String, dynamic>{'dateOfBirth': dateOfBirth},
        ),
      );
    } on ApiException catch (e) {
      if (e.statusCode == 409 || apiErrorCode(e.body) == 'AGE_LOCKED') {
        throw const AgeLockedException();
      }
      rethrow;
    }
  }

  /// HEAD on the original (secure URLs get `?ft=`), no cache.
  Future<FileProbe> probe(String url, {String? fileToken}) async {
    try {
      var uri = Uri.parse(url);
      if ((fileToken ?? '').isNotEmpty && !uri.queryParameters.containsKey('ft')) {
        uri = uri.replace(
          queryParameters: <String, String>{
            ...uri.queryParameters,
            'ft': fileToken!,
          },
        );
      }
      final response = await _http.head(
        uri,
        headers: const <String, String>{'Cache-Control': 'no-cache'},
      );
      return classifyProbe(
          response.statusCode, response.headers['x-ethora-block']);
    } catch (_) {
      return FileProbe.unknown;
    }
  }

  /// `POST /v2/users/suspended-status`. Throws [ApiException] on failure.
  Future<Set<String>> suspendedStatus(List<String> xmppUsernames) async {
    final body = await api.post(
      '/v2/users/suspended-status',
      body: <String, dynamic>{'xmppUsernames': xmppUsernames},
    );
    return parseSuspendedList(body);
  }
}
