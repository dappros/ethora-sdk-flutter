// Scheduled calls REST (web scheduledCalls.api.ts). All calls carry the
// user JWT through [ApiClient].

import 'dart:convert';

import '../../networking/api_client.dart';

/// `not-found`, `not-a-member`, `forbidden`, `invalid`, `conflict`,
/// `network`.
class ScheduledCallApiError implements Exception {
  const ScheduledCallApiError(this.reason, {this.status, this.code});

  final String reason;
  final int? status;

  /// Server `code` (`START_IN_PAST`, `CALL_CANCELLED`, ...).
  final String? code;

  @override
  String toString() => 'ScheduledCallApiError($reason, $status, $code)';
}

ScheduledCallApiError scheduledCallErrorOf(Object error) {
  if (error is ScheduledCallApiError) return error;
  if (error is! ApiException) return const ScheduledCallApiError('network');
  String? code;
  String? err;
  try {
    final body = jsonDecode(error.body);
    if (body is Map) {
      code = body['code'] is String ? body['code'] as String : null;
      err = body['error'] is String ? body['error'] as String : null;
    }
  } catch (_) {}
  final reason = switch (error.statusCode) {
    404 => 'not-found',
    403 => err == 'not-a-member' || err == null ? 'not-a-member' : 'forbidden',
    400 || 422 => 'invalid',
    409 => 'conflict',
    _ => 'network',
  };
  return ScheduledCallApiError(reason, status: error.statusCode, code: code);
}

class ScheduledCall {
  const ScheduledCall({
    required this.slug,
    required this.chatName,
    required this.title,
    required this.startAt,
    required this.durationMinutes,
    required this.audio,
    required this.cancelled,
    this.description,
    this.timezone,
    this.createdBy,
    this.chatType,
  });

  final String slug;
  final String chatName;
  final String title;
  final String startAt;
  final int durationMinutes;
  final bool audio;
  final bool cancelled;
  final String? description;
  final String? timezone;
  final String? createdBy;
  final String? chatType;

  static ScheduledCall? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final slug = raw['slug'];
    if (slug is! String || slug.isEmpty) return null;
    String? s(String k) => raw[k] is String ? raw[k] as String : null;
    final duration = raw['durationMinutes'];
    return ScheduledCall(
      slug: slug,
      chatName: s('chatName') ?? '',
      title: s('title') ?? '',
      startAt: s('startAt') ?? '',
      durationMinutes: duration is num ? duration.toInt() : 30,
      audio: s('kind') == 'audio',
      cancelled: s('status') == 'cancelled',
      description: s('description'),
      timezone: s('timezone'),
      createdBy: s('createdBy'),
      chatType: s('chatType'),
    );
  }
}

class ScheduledCallLinks {
  const ScheduledCallLinks({
    this.join,
    this.ics,
    this.google,
    this.outlook,
  });

  final String? join;
  final String? ics;
  final String? google;
  final String? outlook;

  static ScheduledCallLinks fromJson(Object? raw) {
    if (raw is! Map) return const ScheduledCallLinks();
    String? s(String k) => raw[k] is String ? raw[k] as String : null;
    return ScheduledCallLinks(
      join: s('join'),
      ics: s('ics'),
      google: s('google'),
      outlook: s('outlook'),
    );
  }
}

/// `GET /v1/chats/calls/scheduled/:slug` answer.
class ScheduledCallDetails {
  const ScheduledCallDetails({
    required this.call,
    required this.links,
    this.chatJid,
    this.chatName,
    this.chatTitle,
    this.chatType,
  });

  final ScheduledCall call;
  final ScheduledCallLinks links;
  final String? chatJid;
  final String? chatName;
  final String? chatTitle;
  final String? chatType;
}

class ScheduledCallsApi {
  ScheduledCallsApi(this._api);

  final ApiClient _api;
  static const Duration _timeout = Duration(seconds: 15);
  static const String _base = '/v1/chats/calls/scheduled';

  String _slug(String slug) => '$_base/${Uri.encodeComponent(slug)}';

  Future<T> _run<T>(Future<T> Function() call) async {
    try {
      return await call().timeout(_timeout);
    } catch (e) {
      throw scheduledCallErrorOf(e);
    }
  }

  ScheduledCall _callOf(Map<String, dynamic> body) {
    final call = ScheduledCall.fromJson(body['scheduledCall']);
    if (call == null) throw const ScheduledCallApiError('network');
    return call;
  }

  Future<(ScheduledCall, ScheduledCallLinks)> create({
    required String chatName,
    required String title,
    String? description,
    required DateTime startAt,
    required int durationMinutes,
    String? timezone,
    required bool audio,
  }) =>
      _run(() async {
        final body = await _api.post(_base, body: <String, dynamic>{
          'chatName': chatName,
          'title': title,
          if ((description ?? '').isNotEmpty) 'description': description,
          'startAt': startAt.toUtc().toIso8601String(),
          'durationMinutes': durationMinutes,
          if ((timezone ?? '').isNotEmpty) 'timezone': timezone,
          'kind': audio ? 'audio' : 'video',
        });
        return (_callOf(body), ScheduledCallLinks.fromJson(body['links']));
      });

  Future<List<ScheduledCall>> list({
    String? chatName,
    DateTime? from,
    DateTime? to,
  }) =>
      _run(() async {
        final query = <String, String>{
          if (chatName != null) 'chatName': chatName,
          if (from != null) 'from': from.toUtc().toIso8601String(),
          if (to != null) 'to': to.toUtc().toIso8601String(),
        };
        final path = query.isEmpty
            ? _base
            : '$_base?${Uri(queryParameters: query).query}';
        final body = await _api.get(path);
        final items = body['items'];
        return items is List
            ? items
                .whereType<Map>()
                .map((e) => ScheduledCall.fromJson(e['scheduledCall']))
                .whereType<ScheduledCall>()
                .toList()
            : const <ScheduledCall>[];
      });

  Future<ScheduledCallDetails> get(String slug) => _run(() async {
        final body = await _api.get(_slug(slug));
        final chat = body['chat'];
        final jid = chat is Map && chat['jid'] is String ? chat['jid'] as String : null;
        if (jid == null || jid.isEmpty) {
          throw const ScheduledCallApiError('network');
        }
        String? c(String k) =>
            chat is Map && chat[k] is String ? chat[k] as String : null;
        return ScheduledCallDetails(
          call: _callOf(body),
          links: ScheduledCallLinks.fromJson(body['links']),
          chatJid: jid,
          chatName: c('name'),
          chatTitle: c('title'),
          chatType: c('type'),
        );
      });

  /// Only changed fields.
  Future<ScheduledCall> update(String slug, Map<String, dynamic> changes) =>
      _run(() async => _callOf(await _api.patch(_slug(slug), body: changes)));

  Future<ScheduledCall> cancel(String slug) =>
      _run(() async => _callOf(await _api.delete(_slug(slug))));
}
