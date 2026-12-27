import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/render/thermal_mfsr.dart';

Float32List scene(double dx, double dy) {
  final a = Float32List(256 * 192);
  for (int i = 0; i < a.length; i++) {
    final x = i % 256 - dx, y = i ~/ 256 - dy;
    a[i] = 12 + sin(x * .17) + cos(y * .23) + .6 * sin(x * .08 + y * .16);
  }
  return a;
}

double std(Float32List a) {
  final mean = a.reduce((x, y) => x + y) / a.length;
  return sqrt(
    a.fold<double>(0, (s, v) => s + (v - mean) * (v - mean)) / a.length,
  );
}

void main() {
  test('four subpixel translations register within .08 sensor pixels', () {
    final sr = MultiFrameThermalSr();
    for (int i = 0; i < 4; i++) {
      final a = scene(i * .49, -i * .32);
      final before = Float32List.fromList(a);
      final out = sr.push(a, sequence: i);
      expect(a, before);
      expect(sr.accepted, i);
      if (i > 0) {
        expect(out!.length, 512 * 384);
        final x = sr.dx + .49, y = sr.dy - .32;
        expect(sqrt(x * x + y * y), lessThan(.08));
      }
      sr.push(a, sequence: i);
      expect(sr.accepted, i);
    }
  });
  test('flat sensor noise standard deviation falls by at least 35%', () {
    final rng = Random(42), sr = MultiFrameThermalSr();
    late Float32List a;
    Float32List? out;
    for (int i = 0; i < 4; i++) {
      a = Float32List(256 * 192);
      for (int p = 0; p < a.length; p++) {
        a[p] = 10 + (rng.nextDouble() - .5) * .208;
      }
      out = sr.push(a);
    }
    expect(sr.accepted, 3);
    expect(std(out!) / std(a), lessThanOrEqualTo(.65));
  });
  test('4px/frame pan and photometric jump select single frame', () {
    final sr = MultiFrameThermalSr();
    for (int i = 0; i < 4; i++) {
      expect(sr.push(scene(i * 4.0, 0)), isNull);
    }
    final changed = scene(12, 0);
    for (int i = 0; i < changed.length; i++) {
      changed[i] += 1;
    }
    expect(sr.push(changed), isNull);
  });
  test(
    'moving 8x6 warm bird leaves no trail, NaN stays local, reset clears history',
    () {
      final sr = MultiFrameThermalSr();
      for (int i = 0; i < 4; i++) {
        final a = scene(0, 0);
        for (int y = 80; y < 86; y++) {
          for (int x = 80 + i * 10; x < 88 + i * 10; x++) {
            a[y * 256 + x] += 5;
          }
        }
        a[0] = double.nan;
        final out = sr.push(a);
        if (i == 0) continue;
        expect(out, isNotNull);
        expect(out![0].isNaN, isTrue);
        expect(out[2].isFinite, isTrue);
        for (int x = 80; x < 118; x++) {
          expect(out[164 * 512 + 2 * x], closeTo(a[82 * 256 + x], .05));
        }
      }
      sr.reset();
      expect(sr.accepted, 0);
      expect(sr.push(scene(0, 0)), isNull);
    },
  );
}
