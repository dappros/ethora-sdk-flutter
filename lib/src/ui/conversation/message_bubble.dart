import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/chat_component_controller.dart';
import '../../core/emoji.dart';
import '../../core/message_reference.dart';
import '../../core/receipts.dart';
import '../../core/translation.dart';
import '../../i18n/chat_i18n.dart';
import '../../models/chat_component_config.dart';
import '../../models/chat_message.dart';
import '../../models/media_attachment.dart';
import '../../theme/chat_theme.dart';
import '../media/message_attachments.dart';
import '../media/sensitive_media.dart';
import '../rooms/room_ui.dart' show SuspendedBadge;
import 'linkified_text.dart';
import 'message_menu.dart';
import 'ui_helpers.dart';

/// One chat bubble: avatar, name, quote, body (text, translation or media),
/// time, edited label, delivery ticks, reaction chips and the thread pill.
class MessageBubbleView extends StatefulWidget {
  const MessageBubbleView({
    super.key,
    required this.message,
    required this.isMine,
    required this.controller,
    required this.config,
    this.receipt,
    this.highlighted = false,
    this.threadReplyCount = 0,
    this.fileToken,
    this.readerLocale,
    this.inThread = false,
    this.onOpenThread,
    this.onQuoteTap,
  });

  final ChatMessage message;
  final bool isMine;
  final ChatComponentController controller;
  final ChatComponentConfig config;
  final ReceiptState? receipt;
  final bool highlighted;
  final int threadReplyCount;
  final String? fileToken;
  final String? readerLocale;

  /// True inside the thread panel (no thread pill, no quote).
  final bool inThread;
  final VoidCallback? onOpenThread;
  final ValueChanged<String>? onQuoteTap;

  @override
  State<MessageBubbleView> createState() => _MessageBubbleViewState();
}

/// Manual translate link phases (web MessageTranslate).
enum _TranslatePhase { idle, loading, awaiting, done, failed }

class _MessageBubbleViewState extends State<MessageBubbleView> {
  /// Auto mode: the reader tapped "Show original".
  bool _showOriginal = false;
  _TranslatePhase _phase = _TranslatePhase.idle;
  String? _manualText;
  bool _manualFromHost = false;
  Timer? _pendingTimer;
  int _pendingTimerFor = 0;
  Timer? _dwell;
  OnDemandTicket? _ticket;

  /// The reader expanded a blurred (moderated) message.
  bool _blurOpen = false;

  ChatMessage get message => widget.message;

  @override
  void initState() {
    super.initState();
    _startDwell();
  }

  @override
  void didUpdateWidget(MessageBubbleView old) {
    super.didUpdateWidget(old);
    if (old.message.id != widget.message.id ||
        old.readerLocale != widget.readerLocale) {
      _stopDwell();
      _startDwell();
    }
  }

  @override
  void dispose() {
    _pendingTimer?.cancel();
    _stopDwell();
    super.dispose();
  }

  bool get _autoTranslatable {
    final t = widget.config.translates;
    return t != null &&
        t.enabled &&
        t.mode != 'manual' &&
        !widget.isMine &&
        (widget.readerLocale ?? '').isNotEmpty;
  }

  /// Web useOnDemandTranslation: a bubble that stays built for 700 ms asks
  /// the server once. shortcut: "built" stands in for "visible" (the list
  /// builds a little past the viewport); use a visibility plugin if the
  /// extra requests matter.
  void _startDwell() {
    if (!_autoTranslatable || message.isMedia) return;
    final resolved = resolveMessageTranslation(message, widget.readerLocale);
    if (!resolved.needsTranslation || resolved.hasTranslation) return;
    _dwell = Timer(kOnDemandDwell, () {
      _dwell = null;
      if (!mounted) return;
      // Read the mark at fire time: an async server already marked it.
      if (widget.message.translationPending) return;
      if (!widget.controller.onDemandTranslationAvailable) return;
      _ticket = widget.controller
          .requestTranslation(widget.message, widget.readerLocale!);
    });
  }

  void _stopDwell() {
    _dwell?.cancel();
    _dwell = null;
    _ticket?.cancel();
    _ticket = null;
  }

  /// Re-render when a "Translating..." mark lapses.
  void _scheduleRerenderAt(int pendingUntil) {
    if (pendingUntil <= 0 || pendingUntil == _pendingTimerFor) return;
    _pendingTimer?.cancel();
    _pendingTimerFor = pendingUntil;
    final left = pendingUntil - DateTime.now().millisecondsSinceEpoch;
    if (left <= 0) return;
    _pendingTimer = Timer(Duration(milliseconds: left + 50), () {
      if (mounted) setState(() {});
    });
  }

  bool get _canAskServer =>
      widget.controller.onDemandTranslationAvailable &&
      message.roomJid.isNotEmpty &&
      OnDemandScheduler.canAsk(message.id);

  Future<void> _revealManually(ResolvedMessageTranslation resolved) async {
    final translates = widget.config.translates;
    final hook = translates?.onTranslate;
    // A result from the host hook (or a fetch) is reused without a request.
    if (_manualText != null && (_manualFromHost || !resolved.hasTranslation)) {
      setState(() => _phase = _TranslatePhase.done);
      return;
    }
    if (hook != null) {
      setState(() => _phase = _TranslatePhase.loading);
      try {
        final text = await hook(
          message.text,
          ChatTranslateContext(
            sourceLocale: message.langSource,
            targetLocale: widget.readerLocale ?? 'en',
            messageId: message.id,
          ),
        );
        if (!mounted) return;
        setState(() {
          final ok = text.trim().isNotEmpty;
          _manualText = ok ? text : null;
          _manualFromHost = ok;
          _phase = ok ? _TranslatePhase.done : _TranslatePhase.failed;
        });
      } catch (_) {
        if (!mounted) return;
        setState(() => _phase = _TranslatePhase.failed);
      }
      return;
    }
    if (resolved.hasTranslation) {
      setState(() {
        _manualText = resolved.displayText;
        _phase = _TranslatePhase.done;
      });
      return;
    }
    if (resolved.isPending) {
      setState(() => _phase = _TranslatePhase.awaiting);
      return;
    }
    final locale = widget.readerLocale;
    final ticket = _canAskServer && (locale ?? '').isNotEmpty
        ? widget.controller.requestTranslation(message, locale!, force: true)
        : null;
    if (ticket == null) {
      setState(() => _phase = _TranslatePhase.failed);
      return;
    }
    setState(() => _phase = _TranslatePhase.awaiting);
    final result = await ticket.future;
    if (!mounted || _phase != _TranslatePhase.awaiting) return;
    if (result?.status != OnDemandStatus.done) {
      setState(() => _phase = _TranslatePhase.failed);
    }
  }

  Widget? _machineNotice(ChatTheme theme, ChatStrings strings) {
    if (widget.config.translates?.showMachineTranslationNotice == false) {
      return null;
    }
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        strings.t('translation.machineNotice'),
        style: TextStyle(
          fontSize: 12,
          height: 1.35,
          fontStyle: FontStyle.italic,
          color: theme.textMuted,
        ),
      ),
    );
  }

  Widget _translatingLine(ChatTheme theme, ChatStrings strings) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          strings.t('translation.translating'),
          style: TextStyle(
            fontSize: 12,
            fontStyle: FontStyle.italic,
            color: theme.textMuted,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final ui = ChatUiScope.of(context);
    final theme = ui.theme;
    final strings = ui.strings;
    final isMine = widget.isMine;
    final bg = widget.highlighted
        ? theme.primarySoft
        : (isMine ? theme.ownMessageBackground : theme.otherMessageBackground);
    final reactions = _groupReactions();
    final quote = (!widget.inThread && message.isReply && message.showInChannel)
        ? parseMessageReference(message.mainMessage)
        : null;

    final bubble = Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(16),
          topRight: const Radius.circular(16),
          bottomLeft: Radius.circular(isMine ? 16 : 4),
          bottomRight: Radius.circular(isMine ? 4 : 16),
        ),
        border: Border.all(
          color: widget.highlighted ? theme.primary : theme.border,
          width: widget.highlighted ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!isMine)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      message.senderMasked
                          ? strings.t('user.suspendedAccount')
                          : message.user.displayName,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: message.senderMasked
                            ? theme.textMuted
                            : theme.primaryText,
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  if (!message.senderMasked &&
                      widget.config.disableSuspendedPeers != true &&
                      widget.controller.trustSafety
                          .isSuspended(message.user.xmppUsername))
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: SuspendedBadge(
                          label: strings.t('peer.suspended.badge')),
                    ),
                ],
              ),
            ),
          if (quote != null) _buildQuote(theme, quote),
          _buildBody(theme, strings),
          const SizedBox(height: 4),
          _buildFooter(theme, strings),
        ],
      ),
    );

    final interactive = widget.config.disableInteractions != true;
    final tappable = GestureDetector(
      onLongPress: interactive
          ? () => showMessageMenu(
                context,
                controller: widget.controller,
                config: widget.config,
                message: message,
              )
          : null,
      child: bubble,
    );

    return Align(
      alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: (MediaQuery.sizeOf(context).width * 0.82).clamp(220, 580),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (!isMine) ...[
                message.senderMasked
                    ? CircleAvatar(
                        radius: 14,
                        backgroundColor: theme.bgSubtle,
                        child: Icon(Icons.person_outline,
                            size: 16, color: theme.textMuted),
                      )
                    : ChatAvatar(user: message.user),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Column(
                  crossAxisAlignment:
                      isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                  children: [
                    tappable,
                    if (reactions.isNotEmpty) _buildReactions(theme, strings, reactions),
                    if (!widget.inThread &&
                        !message.isReply &&
                        widget.threadReplyCount > 0)
                      _buildThreadPill(theme, strings),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildQuote(ChatTheme theme, MessageReference ref) {
    return GestureDetector(
      onTap: ref.id == null ? null : () => widget.onQuoteTap?.call(ref.id!),
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        decoration: BoxDecoration(
          color: theme.bgSubtle,
          borderRadius: BorderRadius.circular(8),
          border: Border(left: BorderSide(color: theme.primary, width: 3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if ((ref.userName ?? '').isNotEmpty)
              Text(
                ref.userName!,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: theme.primaryText,
                ),
              ),
            Text(
              ref.text ?? '',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: theme.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(ChatTheme theme, ChatStrings strings) {
    final moderation = message.moderation?.action;
    if (moderation == 'hidden') {
      return _moderationPill(theme, strings.t('ts.message.hidden'));
    }
    if (moderation == 'blur' && !_blurOpen) {
      final personal =
          const <String>{'pii', 'phi'}.contains(message.moderation?.category);
      return InkWell(
        onTap: () => setState(() => _blurOpen = true),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.visibility_off_outlined, size: 16, color: theme.textMuted),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                strings.t(personal
                    ? 'ts.message.blurredPersonal'
                    : 'ts.message.blurred'),
                style: TextStyle(color: theme.textMuted, fontSize: 13),
              ),
            ),
          ],
        ),
      );
    }
    if (message.isMedia) {
      final caption = (message.data['caption'] ?? '').trim();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SensitiveMediaGate(
            controller: widget.controller,
            message: message,
            own: widget.isMine,
            fileToken: widget.fileToken,
            child: MessageAttachments(
              attachments: messageAttachments(message),
              fileToken: widget.fileToken,
            ),
          ),
          if (caption.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(caption, style: TextStyle(color: theme.text)),
            ),
        ],
      );
    }

    final translates = widget.config.translates;
    final translatable = translates?.enabled == true && !widget.isMine;
    final resolved = translatable
        ? resolveMessageTranslation(message, widget.readerLocale)
        : null;
    var text = message.text;
    Widget? link;
    Widget? notice;
    Widget? pendingLine;
    if (resolved != null) {
      _scheduleRerenderAt(resolved.pendingUntil);
      final manual = translates!.mode == 'manual';
      if (!manual) {
        if (resolved.hasTranslation) {
          text = _showOriginal ? resolved.originalText : resolved.displayText;
          if (!_showOriginal) notice = _machineNotice(theme, strings);
          link = _linkText(
            theme,
            _showOriginal
                ? strings.t('action.translate')
                : strings.t('action.showOriginal'),
            () => setState(() => _showOriginal = !_showOriginal),
          );
        } else if (resolved.isPending) {
          pendingLine = _translatingLine(theme, strings);
        }
      } else {
        // The awaited answer arrived on the message (or never will).
        if (_phase == _TranslatePhase.awaiting) {
          if (resolved.hasTranslation) {
            _phase = _TranslatePhase.done;
            _manualText = resolved.displayText;
          } else if (!resolved.isPending) {
            _phase = _TranslatePhase.idle;
          }
        }
        final show = translates.showTranslateForMessage != null
            ? translates.showTranslateForMessage!(message)
            : resolved.needsTranslation &&
                (resolved.hasTranslation ||
                    translates.onTranslate != null ||
                    resolved.isPending ||
                    _canAskServer);
        if (show) {
          switch (_phase) {
            case _TranslatePhase.done:
              text = _manualText ?? text;
              notice = _machineNotice(theme, strings);
              // "Show original" closes the translation (no in-place toggle).
              link = _linkText(
                theme,
                strings.t('action.showOriginal'),
                () => setState(() => _phase = _TranslatePhase.idle),
              );
            case _TranslatePhase.loading:
            case _TranslatePhase.awaiting:
              link = _linkText(
                  theme, strings.t('translation.translating'), null);
            case _TranslatePhase.idle:
            case _TranslatePhase.failed:
              link = _linkText(
                theme,
                _phase == _TranslatePhase.failed
                    ? strings.t('translation.failed')
                    : strings.t('action.translate'),
                () => _revealManually(resolved),
              );
          }
        }
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LinkifiedText(
          text: text,
          style: TextStyle(color: theme.text, fontSize: 15),
          linkColor: theme.primaryText,
          onTapLink: _openLink,
        ),
        if (notice != null) notice,
        if (pendingLine != null) pendingLine,
        if (link != null) link,
      ],
    );
  }

  /// A shared chat link opens in place; anything else in the browser.
  Future<void> _openLink(String url) async {
    if (await widget.controller.openChatLink(url)) return;
    final uri = Uri.tryParse(url);
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  Widget _moderationPill(ChatTheme theme, String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: theme.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.shield_outlined, size: 14, color: theme.textMuted),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                text,
                style: TextStyle(
                  color: theme.textMuted,
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _linkText(ChatTheme theme, String label, VoidCallback? onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          label,
          style: TextStyle(
            color: theme.primaryText,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildFooter(ChatTheme theme, ChatStrings strings) {
    final muted = theme.textMuted;
    final children = <Widget>[
      Text(
        formatClock(message.createdAtMs),
        style: TextStyle(fontSize: 10, color: muted),
      ),
    ];
    if (message.isEdited) {
      children.add(const SizedBox(width: 6));
      children.add(
        Text(
          '(${strings.t('message.edited')})',
          style: TextStyle(fontSize: 10, color: muted),
        ),
      );
    }
    if (message.failed && message.failedReason == 'peer-suspended') {
      children.add(const SizedBox(width: 6));
      children.add(
        Text(
          strings.t('peer.suspended.notDelivered'),
          style: TextStyle(fontSize: 10, color: theme.danger),
        ),
      );
    } else if (message.failed) {
      children.add(const SizedBox(width: 6));
      children.add(
        GestureDetector(
          onTap: () => widget.controller
              .retryMessage(message.roomJid, message.id),
          child: Text(
            strings.t('message.failedTapToRetry'),
            style: TextStyle(
              fontSize: 10,
              color: theme.danger,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
    } else if (message.pending) {
      children.add(const SizedBox(width: 6));
      children.add(
        Text(
          strings.t('message.sending'),
          style: TextStyle(
            fontSize: 10,
            color: muted,
            fontStyle: FontStyle.italic,
          ),
        ),
      );
    } else if (widget.isMine && !message.system) {
      children.add(const SizedBox(width: 4));
      children.add(_tick(theme, strings));
    }
    return Row(mainAxisSize: MainAxisSize.min, children: children);
  }

  Widget _tick(ChatTheme theme, ChatStrings strings) {
    final receipt = widget.receipt;
    final seen = receipt?.seen ?? false;
    final delivered = receipt?.delivered ?? false;
    final label = seen
        ? strings.t('message.receipt.read')
        : delivered
            ? strings.t('message.receipt.delivered')
            : strings.t('message.receipt.sent');
    return Tooltip(
      message: label,
      child: Icon(
        delivered || seen ? Icons.done_all : Icons.done,
        size: 14,
        color: seen ? theme.primary : theme.textMuted,
      ),
    );
  }

  /// emoji shortcode -> reactors (key, reaction), in arrival order.
  Map<String, List<MapEntry<String, ChatReaction>>> _groupReactions() {
    final grouped = <String, List<MapEntry<String, ChatReaction>>>{};
    for (final entry in message.reactions.entries) {
      for (final emoji in entry.value.emoji) {
        if (emoji.isEmpty) continue;
        grouped
            .putIfAbsent(emoji, () => <MapEntry<String, ChatReaction>>[])
            .add(entry);
      }
    }
    return grouped;
  }

  String _reactorName(MapEntry<String, ChatReaction> entry) {
    final name = [entry.value.senderFirstName, entry.value.senderLastName]
        .where((e) => (e ?? '').isNotEmpty)
        .join(' ');
    return name.isEmpty ? entry.key : name;
  }

  Widget _buildReactions(
    ChatTheme theme,
    ChatStrings strings,
    Map<String, List<MapEntry<String, ChatReaction>>> grouped,
  ) {
    final me = widget.controller.state.value.user?.xmppUsername ?? '';
    final meLocal = me.split('@').first.toLowerCase();
    final interactive = widget.controller.reactionsEnabled;
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final item in grouped.entries)
            _chip(
              theme,
              strings,
              emoji: item.key,
              reactors: item.value,
              mine: item.value.any((e) => e.key.toLowerCase() == meLocal),
              interactive: interactive,
            ),
        ],
      ),
    );
  }

  Widget _chip(
    ChatTheme theme,
    ChatStrings strings, {
    required String emoji,
    required List<MapEntry<String, ChatReaction>> reactors,
    required bool mine,
    required bool interactive,
  }) {
    return GestureDetector(
      onTap: interactive
          ? () => widget.controller
              .toggleReaction(message.roomJid, message.id, emoji)
          : null,
      onLongPress: () => _showReactors(strings, emoji, reactors),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: mine ? theme.primarySoft : theme.bgSubtle,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: mine ? theme.primary : theme.border,
          ),
        ),
        child: Text(
          '${emojiGlyph(emoji)} ${reactors.length}',
          style: TextStyle(fontSize: 13, color: theme.text),
        ),
      ),
    );
  }

  void _showReactors(
    ChatStrings strings,
    String emoji,
    List<MapEntry<String, ChatReaction>> reactors,
  ) {
    final names = reactors.map(_reactorName).toList();
    final glyph = emojiGlyph(emoji);
    final String text;
    if (names.length == 1) {
      text = strings.t('reaction.tooltip.one', {'name': names[0], 'emoji': glyph});
    } else if (names.length == 2) {
      text = strings.t('reaction.tooltip.two',
          {'first': names[0], 'second': names[1], 'emoji': glyph});
    } else {
      final others = names.length - 2;
      text = strings.t(
        others == 1 ? 'reaction.tooltip.other' : 'reaction.tooltip.others',
        {'first': names[0], 'second': names[1], 'count': others, 'emoji': glyph},
      );
    }
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 3)),
    );
  }

  Widget _buildThreadPill(ChatTheme theme, ChatStrings strings) {
    final count = widget.threadReplyCount;
    final label = count == 1
        ? strings.t('message.replyCountOne')
        : strings.t('message.replyCountOther', {'count': count});
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: GestureDetector(
        onTap: widget.onOpenThread,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: theme.bgSubtle,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: theme.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.forum_outlined, size: 14, color: theme.primaryText),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  color: theme.primaryText,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
