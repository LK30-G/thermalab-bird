import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/render/focus_assist_meter.dart';
import 'package:t2s_thermal/render/geometry.dart';

void main() {
  test('zoom keeps the crop in bounds and centres an interior crosshair', () {
    expect(
      zoomCropRect(const Offset(.6, .4), 1),
      Offset.zero & const Size(1, 1),
    );
    expect(zoomCropRect(const Offset(.6, .4), 2).center, const Offset(.6, .4));
    expect(
      zoomCropRect(const Offset(0, 1), 4),
      const Rect.fromLTWH(0, .75, .25, .25),
    );
    expect(
      zoomCropRect(const Offset(1, 0), 4),
      const Rect.fromLTWH(.75, 0, .25, .25),
    );
  });

  test(
    'sensor and screen coordinates round-trip at all zooms and orientations',
    () {
      for (final zoom in [1.0, 2.0, 4.0]) {
        final crop = zoomCropRect(const Offset(.96, .08), zoom);
        for (final marker in [crop.center, crop.topLeft, crop.bottomRight]) {
          final uv = crop.fromSensor(marker);
          for (int turns = 0; turns < 4; turns++) {
            for (final mirror in [false, true]) {
              final (x, y) = sensorToDisplay(
                uv.dx,
                uv.dy,
                turns,
                mirror: mirror,
              );
              for (int uiTurns = 0; uiTurns < 4; uiTurns++) {
                final (a, b) = sensorToDisplay(x, y, uiTurns);
                final (dx, dy) = displayToSensor(a, b, uiTurns);
                final (u, v) = displayToSensor(dx, dy, turns, mirror: mirror);
                expect(
                  (crop.toSensor(u, v) - marker).distance,
                  closeTo(0, 1e-12),
                );
              }
            }
          }
        }
      }
    },
  );

  test('Tenengrad favours a sharp edge and tracks the peak until reset', () {
    const w = 256;
    const h = 192;
    final sharp = Uint16List(w * h);
    final blurred = Uint16List(w * h);
    for (int i = 0; i < sharp.length; i++) {
      final int x = i % w;
      sharp[i] = x < 128 ? 8000 : 9000;
      blurred[i] = 8000 + ((x - 112) * 1000 ~/ 32).clamp(0, 1000);
    }
    final meter = FocusAssistMeter();
    meter.update(sharp, w, h, const Offset(.5, .5));
    final double peak = meter.score;
    expect(peak, greaterThan(0));
    expect(meter.ratio, 1);
    meter.update(blurred, w, h, const Offset(.5, .5));
    expect(meter.score, lessThan(peak / 4));
    expect(meter.peakScore, peak);
    expect(meter.ratio, closeTo(meter.score / peak, 1e-12));
    meter.reset();
    expect((meter.score, meter.peakScore, meter.ratio), (0, 0, 0));
    for (final center in [const Offset(-1, 2), const Offset(1, 0)]) {
      meter.update(sharp, w, h, center);
      expect(meter.score, 0);
      expect(meter.ratio.isFinite, isTrue);
    }
    meter.update(Uint16List(4), 2, 2, const Offset(.5, .5));
    expect(meter.score, 0);
  });
}
