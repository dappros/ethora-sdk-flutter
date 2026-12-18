import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/trust_safety.dart';
import '../theme/chat_theme.dart';

/// Web AccountBlockedNotice: replaces the whole chat (login form included)
/// when the API reports the signed-in account suspended or archived.
class AccountBlockedNotice extends StatelessWidget {
  const AccountBlockedNotice({super.key, required this.info, this.onSignOut});

  final AccountBlockedInfo info;

  /// Shown only when the SDK runs its own login form.
  final Future<void> Function()? onSignOut;

  static const Set<String> _reasons = <String>{
    'child_safety',
    'terms_violation',
    'spam',
    'security',
    'other',
  };

  @override
  Widget build(BuildContext context) {
    final ui = ChatUiScope.of(context);
    final s = ui.strings;
    final theme = ui.theme;
    final suspended = info.blocked == 'suspended';
    final sus = info.suspension;
    final until = DateTime.tryParse(sus?.until ?? '')?.toLocal();
    final untilText = until == null
        ? null
        : '${MaterialLocalizations.of(context).formatMediumDate(until)} '
            '${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(until))}';
    final reason = _reasons.contains(sus?.reasonCode) ? sus!.reasonCode : 'other';
    final support = (sus?.supportContact ?? '').trim();
    final supportUri = support.isEmpty ? null : supportContactUri(support);
    final muted = TextStyle(color: theme.textMuted, fontSize: 13);

    return Semantics(
      liveRegion: true,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.block_rounded, size: 40, color: theme.danger),
                const SizedBox(height: 12),
                Text(
                  s.t(suspended
                      ? 'account.suspended.title'
                      : 'account.archived.title'),
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: theme.text,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  suspended
                      ? (untilText == null
                          ? s.t('account.suspended.description')
                          : s.t('account.suspended.descriptionUntil',
                              {'date': untilText}))
                      : s.t('account.archived.description'),
                  style: TextStyle(color: theme.text),
                ),
                if (suspended) ...[
                  const SizedBox(height: 12),
                  Text(s.t('account.suspended.reasonLabel'), style: muted),
                  Text(s.t('account.suspended.reason.$reason'),
                      style: TextStyle(color: theme.text)),
                  if ((sus?.message ?? '').isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(s.t('account.suspended.messageLabel'), style: muted),
                    Text(sus!.message!, style: TextStyle(color: theme.text)),
                  ],
                  if (support.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(s.t('account.suspended.supportLabel'), style: muted),
                    supportUri == null
                        ? Text(support, style: TextStyle(color: theme.text))
                        : InkWell(
                            onTap: () => launchUrl(supportUri),
                            child: Text(
                              support.replaceFirst(
                                  RegExp('^mailto:', caseSensitive: false), ''),
                              style: TextStyle(
                                color: theme.primaryText,
                                decoration: TextDecoration.underline,
                              ),
                            ),
                          ),
                  ],
                ],
                if (onSignOut != null) ...[
                  const SizedBox(height: 20),
                  OutlinedButton(
                    onPressed: onSignOut,
                    child: Text(s.t('account.blocked.signOut')),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
