// Scheduled call (booking) UI (web components/ScheduledCalls/*): the invite
// card in the transcript, the schedule / edit form, the cancel confirm and
// the pre-join panel. Booking only decides WHEN; Join uses the normal call
// path.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../calls/booking/scheduled_call_rules.dart';
import '../../../calls/booking/scheduled_calls_api.dart';
import '../../../calls/call_display.dart' show safeCallName;
import '../../../core/chat_component_controller.dart';
import '../../../i18n/chat_i18n.dart';
import '../../../models/chat_room.dart';
import '../../../theme/chat_theme.dart';
import '../../rooms/room_ui.dart';

String _day(BuildContext context, DateTime utc) =>
    MaterialLocalizations.of(context).formatMediumDate(utc.toLocal());

String _clock(BuildContext context, DateTime utc) => MaterialLocalizations.of(
      context,
    ).formatTimeOfDay(TimeOfDay.fromDateTime(utc.toLocal()));

String _range(BuildContext context, DateTime start, int minutes) =>
    '${_clock(context, start)} - '
    '${_clock(context, start.add(Duration(minutes: minutes)))}';

String _durationText(ChatStrings s, int minutes) {
  final d = scheduledDurationLabel(minutes);
  return s.t(d.key, d.vars);
}

String _title(ChatStrings s, String title) =>
    isDefaultScheduledTitle(title) ? s.t('scheduledCall.default.title') : title;

Future<void> _open(String url) async {
  final uri = Uri.tryParse(url);
  if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// Re-renders at the next phase change (join opens, call ends).
mixin _PhaseTimer<T extends StatefulWidget> on State<T> {
  Timer? _phaseTimer;

  void schedulePhaseTimer(String startAt, int minutes) {
    _phaseTimer?.cancel();
    final now = DateTime.now().millisecondsSinceEpoch;
    final next = nextPhaseChangeMs(
        startAt: startAt, durationMinutes: minutes, nowMs: now);
    if (next == null) return;
    // shortcut: one timer is capped like RN (2e9 ms); a card older than that
    // simply re-arms on its next rebuild.
    final wait = (next - now + 50).clamp(0, 2000000000);
    _phaseTimer = Timer(Duration(milliseconds: wait), () {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _phaseTimer?.cancel();
    super.dispose();
  }
}

// --- invite card --------------------------------------------------------------

class ScheduledCallCard extends StatefulWidget {
  const ScheduledCallCard({
    super.key,
    required this.controller,
    required this.meta,
    required this.room,
  });

  final ChatComponentController controller;
  final ScheduledCallMeta meta;
  final ChatRoom? room;

  @override
  State<ScheduledCallCard> createState() => _ScheduledCallCardState();
}

class _ScheduledCallCardState extends State<ScheduledCallCard>
    with _PhaseTimer<ScheduledCallCard> {
  bool _busy = false;

  ScheduledCallMeta get meta => widget.meta;

  Future<void> _join() async {
    final s = ChatUiScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final details = await widget.controller.scheduledCallDetails(meta.slug);
      if (!mounted) return;
      await showScheduledCallPrejoin(
        context,
        controller: widget.controller,
        prejoin: ScheduledCallPrejoin(
          slug: meta.slug,
          status: ScheduledCallPrejoinStatus.ready,
          details: details,
        ),
      );
    } catch (_) {
      if (mounted) showChatSnack(context, s.t('scheduledCall.error.network'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit() async {
    final s = ChatUiScope.of(context).strings;
    final room = widget.room;
    if (room == null) return;
    setState(() => _busy = true);
    try {
      final details = await widget.controller.scheduledCallDetails(meta.slug);
      if (!mounted) return;
      await showScheduleCallSheet(
        context,
        controller: widget.controller,
        room: room,
        existing: details.call,
      );
    } catch (_) {
      if (mounted) showChatSnack(context, s.t('scheduledCall.error.network'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel() async {
    final s = ChatUiScope.of(context).strings;
    final ok = await confirmChatAction(
      context,
      title: s.t('scheduledCall.cancelConfirm.title'),
      message: s.t('scheduledCall.cancelConfirm.description'),
      confirmLabel: s.t('scheduledCall.cancelConfirm.confirm'),
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await widget.controller.scheduledCallsApi.cancel(meta.slug);
      if (mounted) showChatSnack(context, s.t('scheduledCall.toast.cancelled'));
    } catch (e) {
      if (!mounted) return;
      final status = scheduledCallErrorOf(e).status;
      showChatSnack(
        context,
        s.t(status == 403
            ? 'scheduledCall.error.forbidden'
            : 'scheduledCall.toast.cancelFailed'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ui = ChatUiScope.of(context);
    final s = ui.strings;
    final theme = ui.theme;
    final c = widget.controller;
    final start = meta.start!;
    schedulePhaseTimer(meta.startAt, meta.durationMinutes);
    final phase = scheduledCallPhase(
      startAt: meta.startAt,
      durationMinutes: meta.durationMinutes,
      cancelled: meta.status == ScheduledCallStatus.cancelled,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    final live = phase == ScheduledCallPhase.upcoming ||
        phase == ScheduledCallPhase.joinable;
    final enabled = c.scheduledCallsEnabled;
    final room = widget.room;
    final canCall = room != null && c.calls.canCallRoom(room);
    final canManage = live && c.canManageScheduledCall(meta, room);
    final dim = !live;
    final strike = phase == ScheduledCallPhase.cancelled
        ? TextDecoration.lineThrough
        : null;

    final (String? badge, Color badgeColor) = switch (phase) {
      ScheduledCallPhase.cancelled => (
          s.t('scheduledCall.status.cancelled'),
          theme.danger
        ),
      ScheduledCallPhase.ended => (
          s.t('scheduledCall.status.ended'),
          theme.textMuted
        ),
      ScheduledCallPhase.joinable => (
          s.t('scheduledCall.status.open'),
          Colors.green.shade700
        ),
      ScheduledCallPhase.upcoming =>
        meta.status == ScheduledCallStatus.updated
            ? (s.t('scheduledCall.status.updated'), theme.primaryText)
            : (null, theme.textMuted),
    };

    final links = <(String, String)>[
      if (live) ...<(String, String)>[
        if (safeCalendarLink(meta.googleUrl, kind: 'google', slug: meta.slug)
            case final url?)
          (s.t('scheduledCall.calendar.google'), url),
        if (safeCalendarLink(meta.outlookUrl, kind: 'outlook', slug: meta.slug)
            case final url?)
          (s.t('scheduledCall.calendar.outlook'), url),
        if (safeCalendarLink(meta.icsUrl,
                kind: 'ics',
                slug: meta.slug,
                apiOrigin: Uri.tryParse(c.config.normalizedBaseUrl)?.origin)
            case final url?)
          (s.t('scheduledCall.calendar.ics'), url),
      ],
    ];

    return Center(
      child: Opacity(
        opacity: dim ? 0.65 : 1,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 380),
          margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.bg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: theme.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.event_outlined, size: 16, color: theme.icons),
                  const SizedBox(width: 4),
                  Icon(meta.audio ? Icons.call_outlined : Icons.videocam_outlined,
                      size: 16, color: theme.icons),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      s.t(meta.audio
                          ? 'scheduledCall.kind.audio'
                          : 'scheduledCall.kind.video'),
                      style: TextStyle(fontSize: 12, color: theme.textMuted),
                    ),
                  ),
                  if (badge != null)
                    Text(badge,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: badgeColor,
                        )),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                _title(s, meta.title),
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: theme.text,
                  decoration: strike,
                ),
              ),
              Text(
                '${_day(context, start)}, '
                '${_range(context, start, meta.durationMinutes)} '
                '(${_durationText(s, meta.durationMinutes)})',
                style: TextStyle(
                  fontSize: 13,
                  color: theme.textSecondary,
                  decoration: strike,
                ),
              ),
              if (phase == ScheduledCallPhase.upcoming && enabled && canCall)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    s.t('scheduledCall.joinOpensAt', {
                      'time': _clock(
                          context,
                          start.subtract(
                              const Duration(minutes: kJoinLeadMinutes))),
                    }),
                    style: TextStyle(fontSize: 12, color: theme.textMuted),
                  ),
                ),
              if (links.isNotEmpty)
                Wrap(
                  spacing: 4,
                  children: [
                    for (final (label, url) in links)
                      TextButton(
                        onPressed: () => _open(url),
                        child: Text(label),
                      ),
                  ],
                ),
              if (live && enabled && (canCall || canManage))
                Wrap(
                  spacing: 8,
                  children: [
                    if (canCall)
                      FilledButton(
                        onPressed: phase == ScheduledCallPhase.joinable &&
                                !_busy &&
                                !c.calls.isBusy
                            ? _join
                            : null,
                        child: Text(s.t('scheduledCall.action.join')),
                      ),
                    if (canManage)
                      OutlinedButton(
                        onPressed: _busy ? null : _edit,
                        child: Text(s.t('scheduledCall.action.edit')),
                      ),
                    if (canManage)
                      TextButton(
                        onPressed: _busy ? null : _cancel,
                        style: TextButton.styleFrom(
                            foregroundColor: theme.danger),
                        child: Text(s.t('scheduledCall.action.cancel')),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// --- schedule / edit form -----------------------------------------------------

Future<void> showScheduleCallSheet(
  BuildContext context, {
  required ChatComponentController controller,
  required ChatRoom room,
  ScheduledCall? existing,
}) {
  return showChatSheet<void>(
    context,
    fullHeight: true,
    builder: (_) => _ScheduleForm(
      controller: controller,
      room: room,
      existing: existing,
    ),
  );
}

class _ScheduleForm extends StatefulWidget {
  const _ScheduleForm({
    required this.controller,
    required this.room,
    this.existing,
  });

  final ChatComponentController controller;
  final ChatRoom room;
  final ScheduledCall? existing;

  @override
  State<_ScheduleForm> createState() => _ScheduleFormState();
}

class _ScheduleFormState extends State<_ScheduleForm> {
  late final TextEditingController _title;
  late final TextEditingController _about;
  late DateTime _date;
  late TimeOfDay _time;
  late int _duration;
  late bool _audio;
  Set<ScheduleFormError> _errors = <ScheduleFormError>{};
  String? _saveError;
  bool _saving = false;
  DateTime? _originalStart;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    final start = e == null
        ? defaultScheduleStart(DateTime.now())
        : (DateTime.tryParse(e.startAt)?.toLocal() ??
            defaultScheduleStart(DateTime.now()));
    _originalStart = e == null ? null : start;
    _title = TextEditingController(
        text: e == null || isDefaultScheduledTitle(e.title) ? '' : e.title);
    _about = TextEditingController(text: e?.description ?? '');
    _date = DateTime(start.year, start.month, start.day);
    _time = TimeOfDay.fromDateTime(start);
    _duration = e?.durationMinutes ?? kDefaultDurationMinutes;
    _audio = e?.audio ?? false;
  }

  @override
  void dispose() {
    _title.dispose();
    _about.dispose();
    super.dispose();
  }

  DateTime? get _start => combineLocalDateTime(
      _date.year, _date.month, _date.day, _time.hour, _time.minute);

  Future<void> _submit() async {
    final s = ChatUiScope.of(context).strings;
    final start = _start;
    final unchanged = _originalStart != null && start == _originalStart;
    final errors = validateScheduleForm(
      title: _title.text,
      description: _about.text,
      start: start,
      durationMinutes: _duration,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      skipPastCheck: unchanged,
    );
    setState(() {
      _errors = errors;
      _saveError = null;
    });
    if (errors.isNotEmpty || start == null) return;
    setState(() => _saving = true);
    final api = widget.controller.scheduledCallsApi;
    final title = _title.text.trim().isEmpty
        ? s.t('scheduledCall.default.title')
        : _title.text.trim();
    try {
      final e = widget.existing;
      if (e == null) {
        await api.create(
          chatName: widget.room.jid.split('@').first,
          title: title,
          description: _about.text.trim(),
          startAt: start,
          durationMinutes: _duration,
          audio: _audio,
        );
        if (mounted) showChatSnack(context, s.t('scheduledCall.toast.scheduled'));
      } else {
        final changes = <String, dynamic>{
          if (title != e.title) 'title': title,
          if (_about.text.trim() != (e.description ?? ''))
            'description': _about.text.trim(),
          if (!unchanged) 'startAt': start.toUtc().toIso8601String(),
          if (_duration != e.durationMinutes) 'durationMinutes': _duration,
          if (_audio != e.audio) 'kind': _audio ? 'audio' : 'video',
        };
        if (changes.isNotEmpty) await api.update(e.slug, changes);
        if (mounted) showChatSnack(context, s.t('scheduledCall.toast.updated'));
      }
      if (mounted) Navigator.of(context).maybePop();
    } catch (err) {
      final e = scheduledCallErrorOf(err);
      setState(() {
        _saving = false;
        if (e.code == 'START_IN_PAST') {
          _errors = <ScheduleFormError>{ScheduleFormError.startPast};
        } else {
          _saveError = s.t(e.status == 403
              ? 'scheduledCall.error.forbidden'
              : 'scheduledCall.form.error.save');
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ui = ChatUiScope.of(context);
    final s = ui.strings;
    final theme = ui.theme;
    final audioAllowed = widget.controller.config.videoCalls?.enableAudioCalls ==
            true ||
        widget.existing?.audio == true;
    final presets = <int>{
      ...kDurationPresets,
      if (widget.existing != null) widget.existing!.durationMinutes,
    }.toList()
      ..sort();
    String? err(ScheduleFormError e, String key) =>
        _errors.contains(e) ? s.t(key) : null;
    final tz = DateTime.now().timeZoneName;

    return Column(
      children: [
        ChatSheetTitleBar(
          title: s.t(widget.existing == null
              ? 'scheduledCall.form.titleCreate'
              : 'scheduledCall.form.titleEdit'),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              TextField(
                controller: _title,
                decoration: InputDecoration(
                  labelText: s.t('scheduledCall.form.title'),
                  hintText: s.t('scheduledCall.form.titlePlaceholder'),
                  errorText: err(ScheduleFormError.title,
                      'scheduledCall.form.error.title'),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.calendar_today_outlined),
                      label: Text(MaterialLocalizations.of(context)
                          .formatMediumDate(_date)),
                      onPressed: () async {
                        final now = DateTime.now();
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: _date.isBefore(now) ? now : _date,
                          firstDate: DateTime(now.year, now.month, now.day),
                          lastDate: DateTime(now.year + 2),
                          helpText: s.t('scheduledCall.form.date'),
                        );
                        if (picked != null) setState(() => _date = picked);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.schedule_outlined),
                      label: Text(_time.format(context)),
                      onPressed: () async {
                        final picked = await showTimePicker(
                          context: context,
                          initialTime: _time,
                          helpText: s.t('scheduledCall.form.time'),
                        );
                        if (picked != null) setState(() => _time = picked);
                      },
                    ),
                  ),
                ],
              ),
              if (err(ScheduleFormError.start, 'scheduledCall.form.error.start') ??
                      err(ScheduleFormError.startPast,
                          'scheduledCall.form.error.startPast')
                  case final msg?)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(msg, style: TextStyle(color: theme.danger)),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  s.t('scheduledCall.form.timezone', {'tz': tz}),
                  style: TextStyle(fontSize: 12, color: theme.textMuted),
                ),
              ),
              const SizedBox(height: 12),
              InputDecorator(
                decoration: InputDecoration(
                  labelText: s.t('scheduledCall.form.duration'),
                  errorText: err(ScheduleFormError.duration,
                      'scheduledCall.form.error.duration'),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<int>(
                    value: _duration,
                    isExpanded: true,
                    items: [
                      for (final m in presets)
                        DropdownMenuItem<int>(
                            value: m, child: Text(_durationText(s, m))),
                    ],
                    onChanged: (v) =>
                        setState(() => _duration = v ?? _duration),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(s.t('scheduledCall.form.type'),
                  style: TextStyle(color: theme.textMuted)),
              SegmentedButton<bool>(
                segments: [
                  ButtonSegment<bool>(
                    value: false,
                    label: Text(s.t('scheduledCall.kind.video')),
                  ),
                  if (audioAllowed)
                    ButtonSegment<bool>(
                      value: true,
                      label: Text(s.t('scheduledCall.kind.audio')),
                    ),
                ],
                selected: <bool>{_audio && audioAllowed},
                onSelectionChanged: (v) => setState(() => _audio = v.first),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _about,
                minLines: 2,
                maxLines: 5,
                decoration: InputDecoration(
                  labelText: s.t('scheduledCall.form.description'),
                  errorText: err(ScheduleFormError.description,
                      'scheduledCall.form.error.description'),
                ),
              ),
              if (_saveError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child:
                      Text(_saveError!, style: TextStyle(color: theme.danger)),
                ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _saving ? null : _submit,
                child: Text(s.t(widget.existing == null
                    ? 'scheduledCall.form.submitCreate'
                    : 'scheduledCall.form.submitEdit')),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// --- pre-join -----------------------------------------------------------------

Future<void> showScheduledCallPrejoin(
  BuildContext context, {
  required ChatComponentController controller,
  required ScheduledCallPrejoin prejoin,
}) {
  return showChatSheet<void>(
    context,
    builder: (_) => ScheduledCallPrejoinView(
      controller: controller,
      prejoin: prejoin,
    ),
  );
}

class ScheduledCallPrejoinView extends StatefulWidget {
  const ScheduledCallPrejoinView({
    super.key,
    required this.controller,
    required this.prejoin,
  });

  final ChatComponentController controller;
  final ScheduledCallPrejoin prejoin;

  @override
  State<ScheduledCallPrejoinView> createState() =>
      _ScheduledCallPrejoinViewState();
}

class _ScheduledCallPrejoinViewState extends State<ScheduledCallPrejoinView>
    with _PhaseTimer<ScheduledCallPrejoinView> {
  Future<void> _join(ScheduledCallDetails d) async {
    final s = ChatUiScope.of(context).strings;
    Navigator.of(context).maybePop();
    widget.controller.closeScheduledCallPrejoin();
    final error = await widget.controller.joinScheduledCall(d);
    if (error != null && mounted) showChatSnack(context, s.t(error));
  }

  @override
  Widget build(BuildContext context) {
    final ui = ChatUiScope.of(context);
    final s = ui.strings;
    final theme = ui.theme;
    final p = widget.prejoin;
    final c = widget.controller;

    Widget body;
    if (p.status == ScheduledCallPrejoinStatus.loading) {
      body = const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (p.status == ScheduledCallPrejoinStatus.error ||
        p.details == null) {
      final key = switch (p.reason) {
        'not-found' => 'scheduledCall.error.notFound',
        'not-a-member' => 'scheduledCall.error.notMember',
        'cancelled' => 'scheduledCall.error.cancelled',
        _ => 'scheduledCall.error.network',
      };
      body = Padding(
        padding: const EdgeInsets.all(16),
        child: Text(s.t(key), style: TextStyle(color: theme.danger)),
      );
    } else {
      final d = p.details!;
      final call = d.call;
      schedulePhaseTimer(call.startAt, call.durationMinutes);
      final start = DateTime.tryParse(call.startAt);
      final phase = scheduledCallPhase(
        startAt: call.startAt,
        durationMinutes: call.durationMinutes,
        cancelled: call.cancelled,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      final room = c.state.value.rooms
          .where((r) => r.jid == d.chatJid)
          .firstOrNull;
      final callsAllowed = room != null && c.calls.canCallRoom(room);
      final busy = c.calls.isBusy;
      final chat = safeCallName(d.chatTitle) ??
          safeCallName(room == null ? null : roomDisplayTitle(room)) ??
          '';
      final notice = switch (phase) {
        ScheduledCallPhase.cancelled => s.t('scheduledCall.prejoin.cancelled'),
        ScheduledCallPhase.ended => s.t('scheduledCall.prejoin.ended'),
        _ when !callsAllowed => s.t('scheduledCall.prejoin.unavailable'),
        _ when busy => s.t('scheduledCall.prejoin.busy'),
        ScheduledCallPhase.upcoming when start != null => stripDoubledFinalDot(
            s.t('scheduledCall.prejoin.notOpen', {
              'time': _clock(context,
                  start.subtract(const Duration(minutes: kJoinLeadMinutes))),
            }),
          ),
        _ => null,
      };
      final live = phase == ScheduledCallPhase.upcoming ||
          phase == ScheduledCallPhase.joinable;
      final links = <(String, String)>[
        if (live) ...<(String, String)>[
          if (httpOnly(d.links.google) case final u?)
            (s.t('scheduledCall.calendar.google'), u),
          if (httpOnly(d.links.outlook) case final u?)
            (s.t('scheduledCall.calendar.outlook'), u),
          if (httpOnly(d.links.ics) case final u?)
            (s.t('scheduledCall.calendar.ics'), u),
        ],
      ];
      final canJoin =
          phase == ScheduledCallPhase.joinable && callsAllowed && !busy;
      body = Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_title(s, call.title),
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: theme.text)),
            const SizedBox(height: 4),
            Text(
              '${s.t(call.audio ? 'scheduledCall.kind.audio' : 'scheduledCall.kind.video')}'
              ' · ${_durationText(s, call.durationMinutes)}',
              style: TextStyle(color: theme.textSecondary),
            ),
            if (start != null)
              Text(
                '${_day(context, start)}, '
                '${_range(context, start, call.durationMinutes)}',
                style: TextStyle(color: theme.textSecondary),
              ),
            if (chat.isNotEmpty)
              Text(s.t('scheduledCall.prejoin.chat', {'chat': chat}),
                  style: TextStyle(color: theme.textSecondary)),
            if (notice != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(notice, style: TextStyle(color: theme.text)),
              ),
            if (links.isNotEmpty)
              Wrap(
                spacing: 4,
                children: [
                  for (final (label, url) in links)
                    TextButton(onPressed: () => _open(url), child: Text(label)),
                ],
              ),
            const SizedBox(height: 8),
            Text(s.t('scheduledCall.prejoin.hint'),
                style: TextStyle(fontSize: 12, color: theme.textMuted)),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () {
                    c.closeScheduledCallPrejoin();
                    Navigator.of(context).maybePop();
                  },
                  child: Text(s.t('action.close')),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: canJoin ? () => _join(d) : null,
                  child: Text(s.t('scheduledCall.action.joinCall')),
                ),
              ],
            ),
          ],
        ),
      );
    }

    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ChatSheetTitleBar(title: s.t('scheduledCall.prejoin.title')),
          body,
        ],
      ),
    );
  }
}
