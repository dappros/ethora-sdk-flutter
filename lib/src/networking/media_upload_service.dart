import 'dart:convert';

import '../core/chat_component_log.dart';
import 'api_client.dart';

/// `POST /v2/files/secure` refused the file as explicit content (422
/// `UPLOAD_BLOCKED_SENSITIVE`). Never retried, never sent through `/v1/files/`.
class UploadBlockedException implements Exception {
  const UploadBlockedException();
  static const String code = 'upload_blocked_sensitive';
  @override
  String toString() => code;
}

/// Reads `data.code`, else `data.error.code`, else `data.errorCode`, else
/// `data.errors[0].code` of an API error body.
String? apiErrorCode(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final error = decoded['error'];
    final errors = decoded['errors'];
    final code = decoded['code'] ??
        (error is Map ? error['code'] : null) ??
        decoded['errorCode'] ??
        (errors is List && errors.isNotEmpty && errors.first is Map
            ? (errors.first as Map)['code']
            : null);
    return code is String && code.isNotEmpty ? code : null;
  } catch (_) {
    return null;
  }
}

bool isUploadBlocked(Object error) =>
    error is ApiException &&
    error.statusCode == 422 &&
    apiErrorCode(error.body) == 'UPLOAD_BLOCKED_SENSITIVE';

/// Upload endpoints, like web auth.api uploadFile. The secure route is the
/// chat-scoped one (it needs `chatName`); the legacy route is the fallback
/// for backends that do not serve it yet. Paths are relative to the v1 base
/// (see ApiClient._uri), so the legacy one is `/files/`.
const String kSecureUploadEndpoint = '/v2/files/secure';
const String kLegacyUploadEndpoint = '/files/';

class MediaUploadService {
  MediaUploadService({
    required this.apiClient,
    required this.log,
    this.endpoint = 'auto',
  });

  /// `auto`, `secure` (never fall back) or `legacy` (never call secure).
  final String endpoint;

  final ApiClient apiClient;
  final void Function(ChatLogEvent event) log;

  /// Latched for the session once the secure route answers with a real
  /// rejection, so later uploads go straight to the legacy route.
  bool _secureUnavailable = false;

  /// Uploads one file to [roomJid] and returns its `results[0]` entry.
  Future<Map<String, dynamic>> uploadFile({
    required String roomJid,
    required List<int> bytes,
    required String filename,
    required String mimeType,
  }) async {
    if (endpoint != 'legacy' && !_secureUnavailable) {
      try {
        final body = await apiClient.upload(
          kSecureUploadEndpoint,
          bytes: bytes,
          filename: filename,
          mimeType: mimeType,
          fields: <String, String>{'chatName': roomJid.split('@').first},
        );
        return _firstResult(body);
      } catch (error) {
        if (isUploadBlocked(error)) throw const UploadBlockedException();
        if (endpoint == 'secure' || !_canFallBack(error)) rethrow;
        _secureUnavailable = true;
        log(
          ChatLogEvent(
            level: ChatLogLevel.warn,
            category: ChatLogCategory.api,
            message:
                '$kSecureUploadEndpoint unavailable, falling back to $kLegacyUploadEndpoint for this session',
            timestamp: DateTime.now(),
          ),
        );
      }
    }
    final body = await apiClient.upload(
      kLegacyUploadEndpoint,
      bytes: bytes,
      filename: filename,
      mimeType: mimeType,
    );
    return _firstResult(body);
  }

  /// Web rethrows 401 (the refresh layer owns it), 413 (an oversized file
  /// fails the same way on either route) and 422 (a content check refused it;
  /// the legacy route would bypass it). Anything else falls back.
  bool _canFallBack(Object error) {
    if (error is! ApiException) return false;
    return error.statusCode != 401 &&
        error.statusCode != 413 &&
        error.statusCode != 422;
  }

  Map<String, dynamic> _firstResult(Map<String, dynamic> body) {
    final nested = body['data'];
    final results = body['results'] ??
        (nested is Map<String, dynamic> ? nested['results'] : null);
    if (results is List && results.isNotEmpty && results.first is Map) {
      return Map<String, dynamic>.from(results.first as Map);
    }
    throw Exception('media_upload_empty_response');
  }
}
