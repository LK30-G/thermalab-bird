import 'dart:math' show Random;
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

  const width = 256;
  const height = 192;
  const center = Offset(.5, .5);
  Uint16List edge(int contrast, {int at = 128, int blur = 0}) =>
      Uint16List.fromList(
        List.generate(width * height, (i) {
          final int x = i % width;
          return 8000 +
              (blur == 0
                  ? (x < at ? 0 : contrast)
                  : ((x - at + blur ~/ 2) * contrast ~/ blur).clamp(
                      0,
                      contrast,
                    ));
        }),
      );

  double score(Uint16List frame, {double zoom = 1.0}) {
    final meter = FocusAssistMeter()
      ..update(frame, width, height, center, zoomFactor: zoom);
    return meter.score;
  }

  test('normalized focus distinguishes sharp edges from blur and noise', () {
    final high = score(edge(1000));
    final low = score(edge(30));
    final random = Random(42);
    final noise = Uint16List.fromList(
      List.generate(width * height, (_) => 8000 + random.nextInt(11) - 5),
    );
    expect(score(edge(1000, blur: 64)), lessThan(high / 3));
    expect(score(edge(30, blur: 64)), lessThan(low / 3));
    expect(score(noise), lessThan(low / 3));
    expect(high / low, lessThan(5));
  });

  test('EMA smooths transitions and peak recovers after its hold', () {
    final high = edge(1000);
    final low = edge(30);
    final meter = FocusAssistMeter()..update(high, width, height, center);
    final peak = score(high);
    final lowScore = score(low);
    expect(meter.score, peak);
    expect(meter.ratio, 1);
    meter.update(low, width, height, center);
    expect(meter.score, closeTo(.35 * lowScore + .65 * peak, 1e-12));
    for (int i = 1; i < 50; i++) {
      meter.update(low, width, height, center);
    }
    expect(meter.peakScore, peak);
    meter.update(low, width, height, center);
    expect(meter.peakScore, closeTo(peak * .985, 1e-12));
    for (int i = 0; i < 150; i++) {
      meter.update(low, width, height, center);
    }
    expect(meter.score, closeTo(lowScore, 1e-12));
    expect(meter.peakScore, lessThan(peak));
    expect(meter.ratio, greaterThanOrEqualTo(.85));
  });

  test('zoom excludes peripheral edges while preserving the minimum ROI', () {
    final peripheral = edge(1000, at: 164);
    expect(score(peripheral), greaterThan(0));
    expect(score(peripheral, zoom: 2), 0);
    expect(score(peripheral, zoom: 4), 0);
    // x=139 is inside the 12-pixel half-width, beyond 35% of the 4x crop.
    expect(score(edge(1000, at: 139), zoom: 4), greaterThan(0));
  });

  test('reset and invalid frames leave finite values at the sensor edges', () {
    final sharp = edge(1000);
    final meter = FocusAssistMeter()..update(sharp, width, height, center);
    meter.reset();
    expect((meter.score, meter.peakScore, meter.ratio), (0, 0, 0));
    meter.update(Uint16List(4), 2, 2, center);
    expect(meter.score, 0);
    meter.update(sharp, width, height, center);
    expect(meter.score, score(sharp));
    meter.update(Uint16List(8), 3, 3, center);
    expect(meter.score, 0);
    for (final at in [
      const Offset(-1, 2),
      const Offset(1, 0),
      const Offset(double.infinity, double.nan),
    ]) {
      meter.reset();
      meter.update(sharp, width, height, at, zoomFactor: 4);
      expect(meter.score, 0);
      expect(meter.ratio.isFinite, isTrue);
    }
    meter.update(Uint16List(9), 3, 3, center, zoomFactor: 4);
    expect(meter.ratio, 0);
  });
}
