import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/render/palette.dart';

void main() {
  test('palette order and persisted protocol names stay stable', () {
    expect(Palette.all.map((p) => p.name), [
      'Iron',
      'White hot',
      'Rainbow',
      'Bird alert',
      'Bird dusk',
    ]);
  });

  for (final (Palette palette, int first, int last) in [
    (Palette.birdAlert, 0xFF0C0908, 0xFFFFFFFF),
    (Palette.birdNight, 0xFF120703, 0xFFE6FBFF),
  ]) {
    test('${palette.name} has an opaque RGBA ramp with increasing red', () {
      expect(palette.rgba, hasLength(256));
      expect(palette.rgba.first, first);
      expect(palette.rgba.last, last);
      int previousRed = -1;
      for (final int color in palette.rgba) {
        expect(color >> 24, 255);
        final int red = color & 255;
        expect(red, greaterThanOrEqualTo(previousRed));
        previousRed = red;
      }
    });
  }
}
