// Sensitive media (web TrustSafety/SensitiveMedia.tsx, AgeDialog.tsx): a
// flagged file shows only its server-blurred preview until the reader taps
// it; the original is never loaded while covered.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/chat_component_controller.dart';
import '../../core/trust_safety.dart';
import '../../i18n/chat_i18n.dart';
import '../../models/chat_message.dart';
import '../../models/media_attachment.dart';
import '../../networking/secure_file_url.dart';
import '../../networking/trust_safety_service.dart';
import '../../theme/chat_theme.dart';

/// Wraps a message's media: cover, removed notice, or the media plus Hide.
class SensitiveMediaGate extends StatelessWidget {
  const SensitiveMediaGate({
    super.key,
    required this.controller,
    required this.message,
    required this.own,
    required this.fileToken,
    required this.child,
  });

  final ChatComponentController controller;
  final ChatMessage message;
  final bool own;
  final String? fileToken;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ts = controller.trustSafety;
    return ListenableBuilder(
      listenable: ts,
      builder: (context, _) {
        final theme = ChatUiScope.of(context).theme;
        final strings = ChatUiScope.of(context).strings;
        if (ts.mediaBlock(message.id) == 'moderation') {
          return _Removed(text: strings.t('ts.media.removed'));
        }
        if (!ts.isCovered(message, own: own)) {
          final flagged = message.data['isSensitive'] == 'true';
          if (!flagged) return child;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              child,
              Semantics(
                label: strings.t('ts.sensitive.hideAgain'),
                button: true,
                child: TextButton.icon(
                  onPressed: () => ts.conceal(message.id),
                  icon: Icon(Icons.visibility_off_outlined,
                      size: 16, color: theme.icons),
                  label: Text(strings.t('ts.sensitive.hide')),
                ),
              ),
            ],
          );
        }
        final unavailable = ts.isUnavailable(message.id);
        final checking = ts.isChecking(message.id);
        final label = unavailable
            ? strings.t('ts.sensitive.unavailable')
            : checking
                ? strings.t('ts.sensitive.checking')
                : strings.t('ts.sensitive.overlay');
        return GestureDetector(
          onTap: unavailable || checking ? null : () => _reveal(context),
          child: _Cover(
            previewUrl: appendFileToken(_previewUrl(), fileToken),
            label: label,
          ),
        );
      },
    );
  }

  String? _previewUrl() {
    for (final a in messageAttachments(message)) {
      final p = a['locationPreview'] ?? '';
      if (p.isNotEmpty) return p;
    }
    final p = message.data['locationPreview'] ?? '';
    return p.isEmpty ? null : p;
  }

  String? _originalUrl() {
    final all = messageAttachments(message);
    for (final a in all) {
      final mime = a['mimetype'] ?? '';
      if ((mime.startsWith('image/') || mime.startsWith('video/')) &&
          (a['location'] ?? '').isNotEmpty) {
        return a['location'];
      }
    }
    for (final a in all) {
      if ((a['location'] ?? '').isNotEmpty) return a['location'];
    }
    return message.mediaUrl;
  }

  Future<void> _reveal(BuildContext context, {bool afterDialog = false}) async {
    final ts = controller.trustSafety;
    final outcome = await ts.reveal(
      message,
      own: own,
      originalUrl: _originalUrl(),
      fileToken: fileToken,
      afterDialog: afterDialog,
    );
    if (outcome != RevealOutcome.needAge || afterDialog || !context.mounted) {
      return;
    }
    final saved = await showAgeDialog(context, ts);
    if (saved && context.mounted) await _reveal(context, afterDialog: true);
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.previewUrl, required this.label});

  final String? previewUrl;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = ChatUiScope.of(context).theme;
    final width = MediaQuery.sizeOf(context).width * 0.6;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: width < 280 ? width : 280,
        child: AspectRatio(
          aspectRatio: 4 / 3,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Container(color: theme.bgSubtle),
              if ((previewUrl ?? '').isNotEmpty)
                ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                  child: Image.network(
                    previewUrl!,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              Container(color: Colors.black.withValues(alpha: 0.35)),
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.visibility_off_outlined,
                          color: Colors.white),
                      const SizedBox(height: 6),
                      Text(
                        label,
                        textAlign: TextAlign.center,
                        style:
                            const TextStyle(color: Colors.white, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Removed extends StatelessWidget {
  const _Removed({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = ChatUiScope.of(context).theme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.shield_outlined, size: 16, color: theme.textMuted),
        const SizedBox(width: 6),
        Text(text,
            style: TextStyle(
                color: theme.textMuted, fontStyle: FontStyle.italic)),
      ],
    );
  }
}

/// Web AgeDialog: asks for a date of birth (only the year is kept). Returns
/// true when it was saved.
Future<bool> showAgeDialog(BuildContext context, TrustSafetyRuntime ts) async {
  final strings = ChatUiScope.of(context).strings;
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _AgeDialog(ts: ts, strings: strings),
  );
  return saved == true;
}

class _AgeDialog extends StatefulWidget {
  const _AgeDialog({required this.ts, required this.strings});

  final TrustSafetyRuntime ts;
  final ChatStrings strings;

  @override
  State<_AgeDialog> createState() => _AgeDialogState();
}

class _AgeDialogState extends State<_AgeDialog> {
  DateTime? _date;
  String? _error;
  bool _saving = false;

  String get _value => _date == null
      ? ''
      : '${_date!.year.toString().padLeft(4, '0')}-'
          '${_date!.month.toString().padLeft(2, '0')}-'
          '${_date!.day.toString().padLeft(2, '0')}';

  Future<void> _pick() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      firstDate: DateTime(1900),
      lastDate: now,
      initialDate: _date ?? DateTime(now.year - 20),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _save() async {
    final s = widget.strings;
    if (!isValidDateOfBirth(_value, DateTime.now())) {
      setState(() => _error = s.t('ts.age.invalid'));
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.ts.declareAge(_value);
      if (mounted) Navigator.of(context).pop(true);
    } on AgeLockedException {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = s.t('ts.age.locked');
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = s.t('ts.age.error');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    return AlertDialog(
      title: Text(s.t('ts.age.title')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(s.t('ts.age.description')),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _saving ? null : _pick,
            icon: const Icon(Icons.cake_outlined),
            label: Text(_date == null ? s.t('ts.age.dateOfBirth') : _value),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: Text(s.t('ts.age.cancel')),
        ),
        FilledButton(
          onPressed: _saving || _date == null ? null : _save,
          child: Text(s.t('ts.age.confirm')),
        ),
      ],
    );
  }
}
