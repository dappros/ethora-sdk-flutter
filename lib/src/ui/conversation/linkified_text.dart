import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

final RegExp _url = RegExp(r'''https?://[^\s<>"']+''', caseSensitive: false);

/// Plain text with tappable http(s) links.
class LinkifiedText extends StatefulWidget {
  const LinkifiedText({
    super.key,
    required this.text,
    required this.style,
    required this.linkColor,
    required this.onTapLink,
  });

  final String text;
  final TextStyle style;
  final Color linkColor;
  final ValueChanged<String> onTapLink;

  @override
  State<LinkifiedText> createState() => _LinkifiedTextState();
}

class _LinkifiedTextState extends State<LinkifiedText> {
  final List<TapGestureRecognizer> _recognizers = <TapGestureRecognizer>[];

  void _clear() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _clear();
    final text = widget.text;
    final matches = _url.allMatches(text).toList();
    if (matches.isEmpty) return Text(text, style: widget.style);
    final spans = <InlineSpan>[];
    var at = 0;
    for (final m in matches) {
      if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
      // Trailing punctuation is rarely part of a link.
      var url = m.group(0)!;
      final trimmed = url.replaceFirst(RegExp(r'[.,;:!?)\]]+$'), '');
      final tail = url.substring(trimmed.length);
      url = trimmed;
      final recognizer = TapGestureRecognizer()
        ..onTap = () => widget.onTapLink(url);
      _recognizers.add(recognizer);
      spans.add(TextSpan(
        text: url,
        style: TextStyle(
          color: widget.linkColor,
          decoration: TextDecoration.underline,
        ),
        recognizer: recognizer,
      ));
      if (tail.isNotEmpty) spans.add(TextSpan(text: tail));
      at = m.end;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    return Text.rich(TextSpan(style: widget.style, children: spans));
  }
}
