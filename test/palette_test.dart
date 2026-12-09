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

  test('bird alert keeps cooler pixels neutral while dusk warms earlier', () {
    final neutral = Palette.birdAlert.rgba[(0.82 * 255).floor()];
    final hot = Palette.birdAlert.rgba[(0.87 * 255).round()];
    final dusk = Palette.birdNight.rgba[(0.82 * 255).floor()];
    int warmth(int rgba) => (rgba & 255) - ((rgba >> 16) & 255);
    expect(warmth(neutral), lessThan(0));
    expect(warmth(hot), greaterThan(150));
    expect(warmth(dusk), greaterThan(0));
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
