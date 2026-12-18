import 'dart:async';
import 'dart:collection';

import '../i18n/chat_i18n.dart';
import '../models/chat_component_config.dart';
import '../models/chat_message.dart';

/// Result of [resolveMessageTranslation] (web `ResolvedMessageTranslation`).
class ResolvedMessageTranslation {
  const ResolvedMessageTranslation({
    required this.needsTranslation,
    required this.hasTranslation,
    required this.originalText,
    required this.displayText,
    this.isPending = false,
    this.pendingUntil = 0,
  });

  /// A known source language that differs from the reader's, with real text.
  final bool needsTranslation;

  /// A non-identical translation is already attached to the message.
  final bool hasTranslation;
  final String originalText;

  /// The translation when [hasTranslation], else the original.
  final String displayText;

  /// A translation is on its way ("Translating..."). Never with
  /// [hasTranslation].
  final bool isPending;

  /// Epoch ms when the pending state lapses (0 = never pending); the bubble
  /// re-renders then.
  final int pendingUntil;
}

/// A "Translating..." mark lapses after this long (web
/// TRANSLATION_PENDING_MAX_AGE_MS).
const int kTranslationPendingMaxAgeMs = 180000;

/// First 13 digits of a numeric archive id (microsecond stamps), else the
/// message time.
int _sentAtMs(ChatMessage m) {
  final match = RegExp(r'^\d{13}').firstMatch(m.id);
  if (match != null) return int.parse(match.group(0)!);
  return m.createdAtMs;
}

final RegExp _letter = RegExp(r'\p{L}', unicode: true);

/// Web `resolveMessageTranslation`: pure lookup of the translation the
/// server attached (`<translations>`) for [readerLocale]. Regions are
/// ignored (en-US vs en-CA is not a translation job).
ResolvedMessageTranslation resolveMessageTranslation(
  ChatMessage message,
  String? readerLocale, {
  int? nowMs,
}) {
  final original = message.text;
  final source = message.langSource;
  final targetBase = toBaseLanguage(readerLocale ?? 'en');
  final sourceBase = toBaseLanguage(source);
  final trimmed = original.trim();
  final needs = trimmed.isNotEmpty &&
      (source ?? '').isNotEmpty &&
      sourceBase != targetBase &&
      _letter.hasMatch(trimmed);
  String? result;
  if (needs) {
    result = message.translations[readerLocale ?? ''] ??
        message.translations[targetBase];
  }
  final real = result != null && result.trim() != trimmed;
  final sentAt = message.translationPending
      ? (message.translationPendingSince ?? _sentAtMs(message))
      : 0;
  final pendingUntil = (needs && !real && sentAt > 0)
      ? sentAt + kTranslationPendingMaxAgeMs
      : 0;
  final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  return ResolvedMessageTranslation(
    needsTranslation: needs,
    hasTranslation: real,
    originalText: original,
    displayText: real ? result : original,
    isPending: pendingUntil > now,
    pendingUntil: pendingUntil,
  );
}

// --- on-demand translation (web T3) -----------------------------------------

/// Delay a bubble must stay on screen before it asks for a translation.
const Duration kOnDemandDwell = Duration(milliseconds: 700);

enum OnDemandStatus { done, failed, unsupported }

class OnDemandResult {
  const OnDemandResult(this.status, {this.translations, this.reason});
  final OnDemandStatus status;
  final Map<String, String>? translations;
  final String? reason;
}

/// Sends the IQ for one message: room, archive id, base language.
typedef OnDemandRequester = Future<OnDemandResult> Function(
  String roomJid,
  String archiveId,
  String lang,
);

/// A caller's hold on a request: [cancel] drops a queued request once every
/// holder gave up (a sent one runs to the end).
class OnDemandTicket {
  OnDemandTicket._(this._entry);
  final _OnDemandEntry _entry;
  bool _cancelled = false;

  Future<OnDemandResult?> get future => _entry.completer.future;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _entry.holders -= 1;
    _entry.owner._maybeDrop(_entry);
  }
}

class _OnDemandEntry {
  _OnDemandEntry(this.owner, this.key, this.run);
  final OnDemandScheduler owner;
  final String key;
  final Future<OnDemandResult> Function() run;
  final Completer<OnDemandResult?> completer = Completer<OnDemandResult?>();
  int holders = 0;
  bool pinned = false;
  bool sent = false;
  void Function()? onStart;
  void Function(Map<String, String>? translations)? onSettle;
}

/// Session scheduler of on-demand requests: key `room|id|lang`, numeric
/// archive ids only, at most [maxConcurrent] in flight (FIFO queue), a key
/// that failed is not asked again unless forced, `unsupported` stops all.
class OnDemandScheduler {
  OnDemandScheduler({this.maxConcurrent = 4});

  final int maxConcurrent;
  bool _unsupported = false;
  final Set<String> _failed = <String>{};
  final Map<String, _OnDemandEntry> _entries = <String, _OnDemandEntry>{};
  final Queue<_OnDemandEntry> _queue = Queue<_OnDemandEntry>();
  int _running = 0;

  bool get isAvailable => !_unsupported;

  static bool canAsk(String archiveId) => RegExp(r'^\d+$').hasMatch(archiveId);

  /// Null when it will not be asked (unsupported, not numeric, failed before
  /// and not forced).
  OnDemandTicket? request({
    required String roomJid,
    required String archiveId,
    required String lang,
    required OnDemandRequester requester,
    bool force = false,
    void Function()? onStart,
    void Function(Map<String, String>? translations)? onSettle,
  }) {
    if (_unsupported || !canAsk(archiveId) || lang.isEmpty) return null;
    final key = '$roomJid|$archiveId|$lang';
    if (_failed.contains(key) && !force) return null;
    var entry = _entries[key];
    if (entry == null) {
      entry = _OnDemandEntry(
        this,
        key,
        () => requester(roomJid, archiveId, lang),
      )
        ..onStart = onStart
        ..onSettle = onSettle;
      _entries[key] = entry;
      _queue.add(entry);
      onStart?.call();
    }
    entry.holders += 1;
    if (force) entry.pinned = true;
    final ticket = OnDemandTicket._(entry);
    _pump();
    return ticket;
  }

  void _maybeDrop(_OnDemandEntry entry) {
    if (entry.sent || entry.pinned || entry.holders > 0) return;
    _queue.remove(entry);
    _entries.remove(entry.key);
    if (!entry.completer.isCompleted) entry.completer.complete(null);
    entry.onSettle?.call(null);
  }

  void _pump() {
    while (_running < maxConcurrent && _queue.isNotEmpty) {
      final entry = _queue.removeFirst();
      entry.sent = true;
      _running += 1;
      unawaited(_send(entry));
    }
  }

  Future<void> _send(_OnDemandEntry entry) async {
    OnDemandResult result;
    try {
      result = await entry.run();
    } catch (e) {
      result = OnDemandResult(OnDemandStatus.failed, reason: '$e');
    }
    _running -= 1;
    _entries.remove(entry.key);
    if (result.status == OnDemandStatus.unsupported) _unsupported = true;
    if (result.status != OnDemandStatus.done) _failed.add(entry.key);
    entry.onSettle?.call(
      result.status == OnDemandStatus.done ? result.translations : null,
    );
    if (!entry.completer.isCompleted) entry.completer.complete(result);
    _pump();
  }

  void reset() {
    _unsupported = false;
    _failed.clear();
    for (final e in _queue) {
      if (!e.completer.isCompleted) e.completer.complete(null);
    }
    _queue.clear();
    _entries.clear();
  }
}

/// Maps an IQ answer to an outcome (web requestTranslation.xmpp.ts).
OnDemandResult onDemandResultFromIq({
  Map<String, String>? translations,
  String? errorCondition,
}) {
  if (errorCondition != null) {
    if (errorCondition == 'service-unavailable' ||
        errorCondition == 'feature-not-implemented') {
      return const OnDemandResult(OnDemandStatus.unsupported);
    }
    return OnDemandResult(OnDemandStatus.failed, reason: errorCondition);
  }
  if (translations == null) {
    return const OnDemandResult(OnDemandStatus.failed, reason: 'bad-response');
  }
  return OnDemandResult(OnDemandStatus.done, translations: translations);
}

// --- language lists from get-config (RN T6) ---------------------------------

final RegExp _langTag = RegExp(r'^([A-Za-z]{2,3})(?:[-_]([A-Za-z0-9]{2,8}))?$');

/// `en-ca` -> `en-CA`; invalid entries dropped; deduplicated, order kept.
List<String> canonicalizeLanguageTags(List<String> tags) {
  final out = <String>[];
  for (final raw in tags) {
    final m = _langTag.firstMatch(raw.trim());
    if (m == null) continue;
    final base = m.group(1)!.toLowerCase();
    var region = m.group(2);
    if (region != null && region.length == 2) region = region.toUpperCase();
    final tag = region == null ? base : '$base-$region';
    if (!out.contains(tag)) out.add(tag);
  }
  return out;
}

const Map<String, String> _autonyms = <String, String>{
  'en': 'English',
  'es': 'Español',
  'fr': 'Français',
  'pt': 'Português',
  'ht': 'Kreyòl ayisyen',
  'zh': '中文',
  'de': 'Deutsch',
  'it': 'Italiano',
  'uk': 'Українська',
  'ru': 'Русский',
  'pl': 'Polski',
  'tr': 'Türkçe',
  'ar': 'العربية',
  'hi': 'हिन्दी',
  'ja': '日本語',
  'ko': '한국어',
  'nl': 'Nederlands',
  'sv': 'Svenska',
};

String _labelFor(String tag, List<ChatLanguageOption> builtins) {
  for (final o in builtins) {
    if (o.id.toLowerCase() == tag.toLowerCase()) return o.name;
  }
  return _autonyms[toBaseLanguage(tag)] ?? tag;
}

List<ChatLanguageOption> _options(
  List<String> tags,
  List<ChatLanguageOption> builtins,
) =>
    canonicalizeLanguageTags(tags)
        .map((t) => ChatLanguageOption(id: t, name: _labelFor(t, builtins)))
        .toList();

/// Chat language choices: settings list, else `translates.languages` (even
/// empty: no translation server), else [builtins].
List<ChatLanguageOption> chatLanguageChoices(
  ChatComponentConfig config,
  List<ChatLanguageOption> builtins,
) {
  final configured = config.settings?.languages?.chatLanguages;
  if (configured != null && configured.isNotEmpty) return configured;
  final server = config.translates?.languages;
  if (server != null) return _options(server, builtins);
  return builtins;
}

/// App (UI) language choices: settings list, else `translates.languages`
/// limited to languages with a built-in caption table, else [builtins].
List<ChatLanguageOption> appLanguageChoices(
  ChatComponentConfig config,
  List<ChatLanguageOption> builtins,
) {
  final configured = config.settings?.languages?.appLanguages;
  if (configured != null && configured.isNotEmpty) return configured;
  final server = config.translates?.languages;
  if (server != null) {
    final filtered = _options(server, builtins)
        .where((o) => kBuiltinUiLanguages.contains(toBaseLanguage(o.id)))
        .toList();
    if (filtered.isNotEmpty) return filtered;
  }
  return builtins;
}
