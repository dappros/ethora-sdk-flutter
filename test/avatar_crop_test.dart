import 'package:ethora_sdk_flutter/src/ui/rooms/avatar_crop.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('unzoomed landscape crops the left square', () {
    final r = cropRectFor(
        imageW: 400, imageH: 200, viewport: 100, scale: 1, dx: 0, dy: 0);
    expect(r.left, 0);
    expect(r.width, 200);
  });

  test('pan and zoom map to source pixels and stay inside the image', () {
    // cover = 100/200 = 0.5; zoom 2 -> side = 100/2/0.5 = 100 px
    final r = cropRectFor(
        imageW: 400, imageH: 200, viewport: 100, scale: 2, dx: -50, dy: -20);
    expect(r.width, 100);
    expect(r.left, 50);
    expect(r.top, 20);
    final clamped = cropRectFor(
        imageW: 400, imageH: 200, viewport: 100, scale: 1, dx: -999, dy: 0);
    expect(clamped.right, 400);
  });
}
