part of 'chat_component_controller.dart';

class _LiveConfigRuntime {
  int seq = 0;
  String? shownVersion;
  final Map<String, String> seenVersions = <String, String>{};
  final Map<String, Timer> debounce = <String, Timer>{};
}

/// Live config (web C1), `remoteAppearance` (C2) and `onXmppEvent` (C4) of
/// [ChatComponentController].
extension ChatControllerConfig on ChatComponentController {
  /// Applies a new host config to a mounted chat: look and layout keys
  /// change at once; connection, rooms, messages and session are untouched.
  void updateConfig(ChatComponentConfig next) {
    if (_disposed || identical(next, _hostConfig)) return;
    _hostConfig = _hostConfig.withVisualFrom(next);
    _publishConfig();
  }

  void _publishConfig() {
    _config = applyRemoteConfigRecord(_hostConfig, _remoteRecord);
    if (!_disposed) liveConfig.value = _config;
  }

  RemoteAppearanceConfig? get _remote {
    final r = _hostConfig.remoteAppearance;
    return r != null && isValidRemoteAppId(r.appId) ? r : null;
  }

  /// First read: holds the first paint until it settles or
  /// `initialWaitMs` passes.
  Future<void> _startRemoteAppearance() async {
    final remote = _remote;
    if (remote == null) return;
    final read = _readRemoteAppearance();
    final wait = remote.initialWaitMs < 0 ? 0 : remote.initialWaitMs;
    await Future.any(<Future<void>>[
      read,
      Future<void>.delayed(Duration(milliseconds: wait)),
    ]);
  }

  /// Newest read wins (sequence number). A failure keeps the current look.
  Future<void> _readRemoteAppearance({String? version}) async {
    final remote = _remote;
    if (remote == null) return;
    final seq = ++_live.seq;
    try {
      final result = await fetchRemoteConfig(
        origin: remoteConfigOrigin(remote.baseUrl ?? _hostConfig.baseUrl),
        appId: remote.appId,
        version: version,
      );
      if (_disposed || seq != _live.seq) return;
      _remoteRecord = result.record;
      _live.shownVersion = result.version;
      _publishConfig();
    } catch (e) {
      _log(ChatLogLevel.warn, ChatLogCategory.api,
          'remoteAppearance read failed: $e');
    }
  }

  /// `chat-component-config-updated` (web chatComponentConfigEvents):
  /// trusted sender (bare user of our domain, or the domain itself), valid
  /// app and version, for our app; 300 ms debounce per app.
  bool _onConfigUpdatedEvent(ParsedEthoraEvent event, String ownDomain) {
    if (event.type != kChatComponentConfigUpdated) return false;
    if (!isTrustedConfigEventSender(
      event.from,
      ownDomain,
      trustedSenders: _hostConfig.trustedEventSenders,
    )) {
      return true;
    }
    final appId = event.attributes['appId'];
    final version = event.attributes['version'];
    if (!isValidRemoteAppId(appId) || !isValidRemoteVersion(version)) {
      return true;
    }
    final ours = appId == (_hostConfig.appId ?? '') ||
        appId == _hostConfig.remoteAppearance?.appId;
    if (!ours || _live.seenVersions[appId] == version) return true;
    _live.debounce.remove(appId)?.cancel();
    _live.debounce[appId!] = Timer(const Duration(milliseconds: 300), () {
      _live.debounce.remove(appId);
      if (_disposed || _live.seenVersions[appId] == version) return;
      _live.seenVersions[appId] = version!;
      try {
        _hostConfig.eventHandlers?.onChatComponentConfigUpdated
            ?.call(appId: appId, version: version);
      } catch (e) {
        _log(ChatLogLevel.warn, ChatLogCategory.system,
            'onChatComponentConfigUpdated threw: $e');
      }
      if (_remote?.appId == appId && _live.shownVersion != version) {
        unawaited(_readRemoteAppearance(version: version));
      }
    });
    return true;
  }

  /// Web notifyXmppEvent: the raw stanza to the host hook, never letting a
  /// throw interrupt stanza handling.
  void _notifyXmppEvent(XmlElement stanza) {
    final hook = _hostConfig.eventHandlers?.onXmppEvent;
    if (hook == null) return;
    try {
      hook(XmppMessageEvent(
        stanza: stanza.toXmlString(),
        from: stanza.getAttribute('from'),
        to: stanza.getAttribute('to'),
        id: stanza.getAttribute('id'),
        type: stanza.getAttribute('type'),
      ));
    } catch (e) {
      _log(ChatLogLevel.warn, ChatLogCategory.system, 'onXmppEvent threw: $e');
    }
  }

  void _disposeLiveConfig() {
    for (final t in _live.debounce.values) {
      t.cancel();
    }
    _live.debounce.clear();
  }
}

const String kChatComponentConfigUpdated = 'chat-component-config-updated';
