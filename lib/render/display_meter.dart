import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../t2s/temperature_model.dart';
import 'geometry.dart';

/// Display-only scratch. Never changes counts or the radiometric lookup table.
class DisplayMeter {
  final histogram = Uint32List(kTableSize);
  final information = Float32List(kTableSize);
  final sigma = Float32List(kTableSize);
  TemperatureTable? _table;
  int samples = 0;
  double? _low, _high;

  void reset() {
    _low = _high = null;
  }

  void prepareNoise(TemperatureTable table) {
    if (identical(table, _table)) return;
    _table = table;
    final v = table.values;
    double nearest = double.infinity, reference = .01;
    for (int i = 0; i < v.length; i++) {
      final a = math.max(0, i - 2), b = math.min(v.length - 1, i + 2);
      final slope = (v[b] - v[a]).abs() / (b - a);
      sigma[i] = slope;
      final distance = (v[i] - 20).abs();
      if (distance < nearest && slope.isFinite && slope > 0) {
        nearest = distance;
        reference = slope;
      }
    }
    for (int i = 0; i < v.length; i++) {
      sigma[i] = sigma[i].isFinite
          ? (.06 * sigma[i] / reference).clamp(.06, .24)
          : .24;
    }
  }

  int percentile(double q) {
    int left = math.min(samples - 1, (samples * q).round());
    for (int i = 0; i < histogram.length; i++) {
      left -= histogram[i];
      if (left < 0) return i;
    }
    return 0;
  }

  (int, int) measure(
    Uint16List counts,
    int width,
    int height,
    TemperatureTable table, {
    required bool temperature,
    required bool equalize,
    required double zoom,
    required Offset center,
  }) {
    final crop = zoomCropRect(center, zoom);
    final x0 = (crop.left * width).round(), x1 = (crop.right * width).round();
    final y0 = (crop.top * height).round(), y1 = (crop.bottom * height).round();
    histogram.fillRange(0, kTableSize, 0);
    information.fillRange(0, kTableSize, 0);
    samples = 0;
    final t = table.values;
    if (temperature) prepareNoise(table);
    for (int y = y0; y < y1; y++) {
      for (int x = x0; x < x1; x++) {
        final p = y * width + x, c = counts[p].clamp(0, kTableSize - 1);
        if (temperature && !t[c].isFinite) continue;
        histogram[c]++;
        samples++;
        if (!temperature || !equalize) continue;
        final left = x > x0 ? counts[p - 1] : c,
            up = y > y0 ? counts[p - width] : c;
        final dx = left < kTableSize ? (t[c] - t[left]).abs() : 0.0;
        final dy = up < kTableSize ? (t[c] - t[up]).abs() : 0.0;
        final g =
            math.max(dx.isFinite ? dx : 0.0, dy.isFinite ? dy : 0.0) / sigma[c];
        information[c] += .10 + .90 * ((g - 3) / 5).clamp(0.0, 1.0);
      }
    }
    final low = percentile(equalize ? 0.001 : .005);
    int high = percentile(
      equalize && temperature && samples > 3
          ? math.min(.999, (samples - 3) / samples)
          : equalize
          ? .999
          : .995,
    );
    if (equalize && temperature && samples > 3) {
      // Rescue compact warm tails only when supported by two local peers.
      for (int y = y0; y < y1; y++) {
        for (int x = x0; x < x1; x++) {
          final c = counts[y * width + x];
          if (c <= high || c >= kTableSize || !t[c].isFinite) continue;
          int peers = 0;
          for (int j = math.max(y0, y - 1); j <= math.min(y1 - 1, y + 1); j++) {
            for (
              int i = math.max(x0, x - 1);
              i <= math.min(x1 - 1, x + 1);
              i++
            ) {
              final other = counts[j * width + i];
              if (other < kTableSize && (t[c] - t[other]).abs() <= 2) peers++;
            }
          }
          if (peers >= 3) high = c;
        }
      }
    }
    return (low, high);
  }

  (double, double) smooth(double lo, double hi, double dt) {
    double follow(double? old, double target, bool upper) {
      if (old == null) return target;
      final d = target - old;
      if (d.abs() < .025) return old;
      return old + d * (1 - math.exp(-dt / ((d > 0) == upper ? 0.085 : .32)));
    }

    final a = follow(_low, lo, false), b = follow(_high, hi, true);
    _low = a;
    _high = b;
    return (a, b);
  }
}
