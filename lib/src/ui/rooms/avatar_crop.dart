// Square avatar crop before upload (web 65fdafd8), with dart:ui only: the
// picked image pans and zooms under a circular guide; Save renders the
// selected square at the source pixel size as `avatar.png`.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../models/media_attachment.dart';
import '../../theme/chat_theme.dart';
import 'room_ui.dart';

/// The square of the source image (in source pixels) shown in a [viewport]
/// square, for an image of [imageW] x [imageH] drawn to cover it and then
/// transformed by [scale] and [dx]/[dy] (an InteractiveViewer matrix).
Rect cropRectFor({
  required double imageW,
  required double imageH,
  required double viewport,
  required double scale,
  required double dx,
  required double dy,
}) {
  final cover = viewport / (imageW < imageH ? imageW : imageH);
  final side = viewport / scale / cover;
  var left = -dx / scale / cover;
  var top = -dy / scale / cover;
  left = left.clamp(0, imageW - side).toDouble();
  top = top.clamp(0, imageH - side).toDouble();
  return Rect.fromLTWH(left, top, side, side);
}

/// Opens the crop dialog for [file]. Returns the cropped PNG, or null when
/// the reader cancels. A file that cannot be decoded shows
/// `avatar.cropError` and returns null.
Future<MediaFileInput?> cropAvatar(
  BuildContext context,
  MediaFileInput file,
) async {
  final scope = ChatUiScope.of(context);
  ui.Image image;
  try {
    final codec =
        await ui.instantiateImageCodec(Uint8List.fromList(file.bytes));
    image = (await codec.getNextFrame()).image;
  } catch (_) {
    if (context.mounted) {
      showChatSnack(context, scope.strings.t('avatar.cropError'));
    }
    return null;
  }
  if (!context.mounted) return null;
  return showChatDialog<MediaFileInput>(
    context,
    builder: (_) => _CropDialog(image: image),
  );
}

class _CropDialog extends StatefulWidget {
  const _CropDialog({required this.image});

  final ui.Image image;

  @override
  State<_CropDialog> createState() => _CropDialogState();
}

class _CropDialogState extends State<_CropDialog> {
  final TransformationController _matrix = TransformationController();
  static const double _viewport = 260;
  bool _saving = false;

  @override
  void dispose() {
    _matrix.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final s = ChatUiScope.of(context).strings;
    setState(() => _saving = true);
    try {
      final m = _matrix.value;
      final img = widget.image;
      final src = cropRectFor(
        imageW: img.width.toDouble(),
        imageH: img.height.toDouble(),
        viewport: _viewport,
        scale: m.getMaxScaleOnAxis(),
        dx: m.storage[12],
        dy: m.storage[13],
      );
      final size = src.width.round().clamp(1, 4096);
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawImageRect(
        img,
        src,
        Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
        Paint()..filterQuality = FilterQuality.high,
      );
      final out = await recorder.endRecording().toImage(size, size);
      final data = await out.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('png');
      if (!mounted) return;
      Navigator.of(context).pop(MediaFileInput(
        bytes: data.buffer.asUint8List(),
        filename: 'avatar.png',
        mimeType: 'image/png',
      ));
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      showChatSnack(context, s.t('avatar.cropError'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = ChatUiScope.of(context);
    final s = scope.strings;
    final img = widget.image;
    final cover = _viewport / (img.width < img.height ? img.width : img.height);
    return AlertDialog(
      title: Text(s.t('avatar.cropTitle')),
      content: SizedBox(
        width: _viewport,
        height: _viewport,
        child: ClipRect(
          child: Stack(
            children: [
              InteractiveViewer(
                transformationController: _matrix,
                constrained: false,
                minScale: 1,
                maxScale: 6,
                child: SizedBox(
                  width: img.width * cover,
                  height: img.height * cover,
                  child: RawImage(image: img, fit: BoxFit.fill),
                ),
              ),
              IgnorePointer(
                child: CustomPaint(
                  size: const Size.square(_viewport),
                  painter: _CircleGuide(scope.theme.primary),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(s.t('action.cancel')),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(s.t('action.save')),
        ),
      ],
    );
  }
}

class _CircleGuide extends CustomPainter {
  _CircleGuide(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addOval(Rect.fromCircle(center: Offset(r, r), radius: r));
    canvas.drawPath(outside, Paint()..color = Colors.black45);
    canvas.drawCircle(
      Offset(r, r),
      r - 1,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_CircleGuide old) => old.color != color;
}
