part of 'chat_component_controller.dart';

/// What the pre-join panel shows (web ScheduledCallPreJoin states).
enum ScheduledCallPrejoinStatus { loading, ready, error }

class ScheduledCallPrejoin {
  const ScheduledCallPrejoin({
    required this.slug,
    required this.status,
    this.details,
    this.reason,
  });

  final String slug;
  final ScheduledCallPrejoinStatus status;
  final ScheduledCallDetails? details;

  /// `not-found`, `not-a-member`, `cancelled` or `network`.
  final String? reason;
}

/// Result of [ChatControllerBooking.openScheduledCall].
enum ScheduledCallOpen { opening, pending }

/// Hosts and schemes accepted for scheduled-call links before (and in
/// addition to) the chat config (web configureScheduledCallLinks).
List<String> _linkHosts = const <String>[];
List<String>? _linkSchemes;

void configureScheduledCallLinks({List<String>? hosts, List<String>? schemes}) {
  _linkHosts = hosts ?? const <String>[];
  _linkSchemes = schemes;
}

/// Scheduled calls (booking) of [ChatComponentController].
extension ChatControllerBooking on ChatComponentController {
  ScheduledCallsApi get scheduledCallsApi =>
      _booking.api ??= ScheduledCallsApi(_apiClient);

  /// Web isScheduledCallsEnabled: never on without calls.
  bool get scheduledCallsEnabled =>
      config.videoCalls?.enabled == true &&
      config.scheduledCalls?.enabled != false;

  /// The pre-join panel to show, null when none.
  ValueListenable<ScheduledCallPrejoin?> get scheduledCallPrejoin =>
      _booking.prejoin;

  void closeScheduledCallPrejoin() => _booking.prejoin.value = null;

  List<String> get _hosts => <String>[
        ..._linkHosts,
        ...?config.scheduledCalls?.hosts,
      ];

  List<String>? get _schemes =>
      config.scheduledCalls?.schemes ?? _linkSchemes;

  /// The slug of a scheduled-call link, or null.
  String? parseScheduledCallUrl(String url) =>
      parseScheduledCallLink(url, hosts: _hosts, schemes: _schemes);

  /// Parses and opens a scheduled-call link; false for any other URL so
  /// the host's own routing continues.
  bool handleScheduledCallUrl(String url) {
    final slug = parseScheduledCallUrl(url);
    if (slug == null) return false;
    unawaited(openScheduledCall(slug));
    return true;
  }

  /// A tapped reminder push (`type: scheduledCallReminder`). Checked before
  /// the generic room-open handling.
  bool handleScheduledCallPush(Map<String, dynamic> data) {
    final slug = scheduledCallSlugFromPush(data, hosts: _hosts);
    if (slug == null) return false;
    unawaited(openScheduledCall(slug));
    return true;
  }

  bool get _bookingReady =>
      (state.value.user?.token ?? '').isNotEmpty &&
      state.value.connectionState == ChatConnectionState.online;

  /// Opens the call by slug: pre-join panel now when signed in and online,
  /// else held (30 min) until the session is ready.
  Future<ScheduledCallOpen> openScheduledCall(String slug) async {
    if (!isValidScheduledCallSlug(slug)) return ScheduledCallOpen.pending;
    if (!_bookingReady) {
      await _booking.pending.hold(slug);
      _watchBookingReady();
      return ScheduledCallOpen.pending;
    }
    unawaited(_resolveAndOpen(slug));
    return ScheduledCallOpen.opening;
  }

  void _watchBookingReady() {
    if (_booking.watching) return;
    _booking.watching = true;
    unawaited(_booking.pending.restore().then((_) => _flushPendingBooking()));
    state.addListener(_flushPendingBooking);
  }

  void _flushPendingBooking() {
    if (_disposed || !_bookingReady) return;
    final slug = _booking.pending.slug;
    if (slug == null) return;
    unawaited(_booking.pending.clear());
    unawaited(_resolveAndOpen(slug));
  }

  Future<void> _resolveAndOpen(String slug) async {
    _booking.prejoin.value = ScheduledCallPrejoin(
      slug: slug,
      status: ScheduledCallPrejoinStatus.loading,
    );
    try {
      final details = await scheduledCallsApi.get(slug);
      if (_disposed) return;
      if (details.call.cancelled) {
        _prejoinError(slug, 'cancelled');
        return;
      }
      final jid = details.chatJid ??
          '${details.chatName ?? details.call.chatName}@$_conferenceHost';
      if (_roomOf(jid) == null) {
        await _adoptRoom(
          ChatRoom(
            jid: jid,
            title: details.chatTitle ?? details.chatName,
            type: details.chatType,
          ),
          event: ChatRoomEventType.joined,
        );
      }
      await selectRoom(jid);
      _booking.prejoin.value = ScheduledCallPrejoin(
        slug: slug,
        status: ScheduledCallPrejoinStatus.ready,
        details: details,
      );
    } catch (e) {
      final reason = scheduledCallErrorOf(e).reason;
      _prejoinError(
        slug,
        reason == 'not-a-member' || reason == 'not-found' ? reason : 'network',
      );
    }
  }

  void _prejoinError(String slug, String reason) {
    _booking.prejoin.value = ScheduledCallPrejoin(
      slug: slug,
      status: ScheduledCallPrejoinStatus.error,
      reason: reason,
    );
    try {
      config.scheduledCalls?.onOpenError?.call(slug: slug, reason: reason);
    } catch (e) {
      _log(ChatLogLevel.warn, ChatLogCategory.system, 'onOpenError threw: $e');
    }
  }

  /// Fresh details for Join or Edit (forced read).
  Future<ScheduledCallDetails> scheduledCallDetails(String slug) =>
      scheduledCallsApi.get(slug);

  /// Web canManageScheduledCall (RN also lets moderators).
  bool canManageScheduledCall(ScheduledCallMeta meta, ChatRoom? room) =>
      scheduledCallsEnabled &&
      canManageScheduledCallRule(
        userId: state.value.user?.id,
        createdBy: meta.createdBy,
        roomOwner: room?.canManage == true,
      );

  /// Joins through the normal call path (p2p 1:1, LiveKit group). An
  /// incoming ring for the same room is answered instead.
  Future<String?> joinScheduledCall(ScheduledCallDetails details) async {
    final jid = details.chatJid ?? '';
    final room = _roomOf(jid);
    if (room == null) return 'booking.error.joinFailed';
    final calls = _calls;
    final s = calls.state;
    if (s.isRingingIncoming && s.roomJid == jid) {
      calls.acceptIncoming();
      return null;
    }
    if (calls.isBusy) return 'booking.error.busy';
    if (!calls.canCallRoom(room)) return 'booking.error.callsOff';
    await calls.startCall(
      room,
      details.call.audio ? CallKind.audio : CallKind.video,
    );
    return null;
  }

  void _disposeBookingRuntime() {
    state.removeListener(_flushPendingBooking);
    _booking.watching = false;
    _booking.prejoin.value = null;
  }
}

class _BookingRuntime {
  ScheduledCallsApi? api;
  final PendingScheduledCall pending = PendingScheduledCall();
  final ValueNotifier<ScheduledCallPrejoin?> prejoin =
      ValueNotifier<ScheduledCallPrejoin?>(null);
  bool watching = false;
}
