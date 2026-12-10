import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/render/palette.dart';

void main() {
  test('palette order and persisted protocol names stay stable', () {
    expect(Palette.all.map((p) => p.name), [
      'Iron',
      'White hot',
      'Black hot',
      'Rainbow',
      'Bird alert',
      'Bird dusk',
    ]);
  });

  test('disabled and non-finite spans reuse all base LUTs byte for byte', () {
    for (final palette in Palette.all) {
      final bytes = palette.rgba.buffer.asUint8List().toList();
      for (final span in [0.0, -0.1, double.nan, double.infinity]) {
        final result = palette.withHighlight(span);
        expect(result, same(palette));
        expect(result.rgba.buffer.asUint8List(), bytes);
      }
      expect(
        palette.withHighlight(0.001).rgba,
        palette.withHighlight(0.01).rgba,
      );
      expect(
        palette.withHighlight(0.75).rgba,
        palette.withHighlight(0.50).rgba,
      );
    }
  });

  for (final palette in Palette.all.where((p) => p.backgroundCutoff == null)) {
    test(
      '${palette.name} preserves cold entries and blends the highlight seam',
      () {
        final highlighted = palette.withHighlight(0.20);
        expect(highlighted.name, palette.name);
        expect(highlighted.rgba.take(204), palette.rgba.take(204));
        expect(highlighted.rgba[204], palette.rgba[204]);
        expect(highlighted.rgba.last, 0xFFFFFFFF);
        expect(highlighted.rgba.map((color) => color >> 24), everyElement(255));
        for (final shift in [0, 8, 16]) {
          final before = (highlighted.rgba[204] >> shift) & 255;
          final after = (highlighted.rgba[205] >> shift) & 255;
          expect((after - before).abs(), lessThan(36));
        }
      },
    );
  }

  for (final palette in [Palette.birdAlert, Palette.birdNight]) {
    for (final span in [0.05, 0.10, 0.35]) {
      test('${palette.name} at $span contains one highlight band', () {
        final highlighted = palette.withHighlight(span);
        expect(highlighted.name, palette.name);
        expect(highlighted.backgroundCutoff, palette.backgroundCutoff);
        expect(highlighted.rgba.first, palette.rgba.first);
        final start = ((1 - span) * 255).ceil();
        for (final color in highlighted.rgba.take(start)) {
          // The cold gray or blue ramp always has at least as much blue as red.
          expect(color & 255, lessThanOrEqualTo((color >> 16) & 255));
        }
        expect(highlighted.rgba[start], isNot(highlighted.rgba[start - 1]));
        for (final shift in [0, 8, 16]) {
          final before = (highlighted.rgba[start - 1] >> shift) & 255;
          final after = (highlighted.rgba[start] >> shift) & 255;
          expect((after - before).abs(), lessThan(115));
        }
        final orange =
            highlighted.rgba[((1 - span + 0.35 * span) * 255).round()];
        final yellow =
            highlighted.rgba[((1 - span + 0.72 * span) * 255).round()];
        expect(orange & 255, greaterThan(225));
        expect((orange >> 8) & 255, inInclusiveRange(100, 155));
        expect((yellow >> 8) & 255, greaterThan(200));
        expect(highlighted.rgba.last, 0xFFFFFFFF);
        expect(highlighted.rgba.map((color) => color >> 24), everyElement(255));
      });
    }
  }

  test('black hot is an opaque, descending 256-step grayscale ramp', () {
    expect(Palette.blackHot.rgba, hasLength(256));
    for (int i = 0; i < 256; i++) {
      final int gray = 255 - i;
      expect(Palette.blackHot.rgba[i], 0xFF000000 | (gray * 0x010101));
    }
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
