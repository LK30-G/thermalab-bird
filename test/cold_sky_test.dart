import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:t2s_thermal/render/display_meter.dart';
import 'package:t2s_thermal/render/thermal_enhance.dart';
import 'package:t2s_thermal/t2s/t2s_frame.dart';
import 'package:t2s_thermal/t2s/temperature_model.dart';

const w = 256, h = 192, n = w * h;
final table = TemperatureTable.linear(
  const ModelSettings(revision: HardwareRevision.v1),
);
Uint16List scene(double sky, int spread, {bool cloudy = false}) {
  final r = math.Random(42);
  final counts = Uint16List(n);
  for (int i = 0; i < n; i++) {
    final x = i % w;
    final v = i < n * sky
        ? -24 +
              spread * (cloudy ? r.nextDouble() : x / 255) +
              (r.nextDouble() - .5) * .18
        : 3 + 9 * r.nextDouble();
    counts[i] = linearCountFor(v);
  }
  return counts;
}

(int, int) meter(DisplayMeter m, Uint16List counts, {double zoom = 1}) =>
    m.measure(
      counts,
      w,
      h,
      table,
      temperature: true,
      equalize: true,
      zoom: zoom,
      center: const Offset(.5, .5),
    );
Float32List curve(
  PlateauEqualizer eq,
  DisplayMeter m,
  double lo,
  double hi, {
  bool info = true,
  double dt = .04,
  bool headroom = false,
}) => eq.updateFromTemperatureHistogram(
  countHistogram: m.histogram,
  table: table,
  loTemp: lo,
  hiTemp: hi,
  rawSpan: hi - lo,
  minSpan: 10,
  information: info ? m.information : null,
  dt: dt,
  headroom: headroom,
);
double eval(Float32List c, double v, double lo, double hi) =>
    PlateauEqualizer.evaluateCurve(c, (v - lo) / (hi - lo));
void main() {
  test('wide sky and structured controls', () {
    final m = DisplayMeter();
    for (final area in [.20, .45, .70]) {
      double last = 0;
      for (final spread in [2, 4, 8, 12]) {
        meter(m, scene(area, spread));
        double share(bool info) => eval(
          curve(PlateauEqualizer(), m, -24, 19, info: info),
          -24.0 + spread,
          -24,
          19,
        );
        final old = share(false), now = share(true);
        // ignore: avoid_print
        print('sky $area $spread $old -> $now');
        expect(now, lessThan(.85 * old));
        expect(now, greaterThan(last));
        last = now;
        final c = curve(PlateauEqualizer(), m, -24, 19);
        for (int i = 1; i < c.length; i++) {
          expect(c[i] - c[i - 1], inInclusiveRange(.000001, 2.201 / 255));
        }
      }
    }
    for (final area in [0.0, .45]) {
      meter(m, scene(area, 12, cloudy: true));
      final a = curve(PlateauEqualizer(), m, -24, 19),
          b = curve(PlateauEqualizer(), m, -24, 19, info: false);
      for (int i = 0; i < a.length; i++) {
        expect(a[i], closeTo(b[i], .03));
      }
    }
  });
  test('subpixel tails survive display mapping and isolated hot defects', () {
    final m = DisplayMeter();
    for (final size in [10, 15, 30, 48]) {
      final a = scene(.45, 8);
      for (int j = 0; j < size; j++) {
        a[30000 + j ~/ 5 * w + j % 5] = linearCountFor(16 + j % 5 * .25);
      }
      a[40000] = linearCountFor(75);
      final (l, u) = meter(m, a);
      expect(table.lookup(u), 17);
      final lo = table.lookup(l), hi = 17 + .04 * (17 - lo);
      final c = curve(PlateauEqualizer(), m, lo, hi, headroom: true);
      double displayed(double v) =>
          unpackScalar16(packScalar16(eval(c, v, lo, hi)));
      // ignore: avoid_print
      print(
        'target $size levels ${displayed(12)} ${displayed(16)} ${displayed(17)}',
      );
      expect(displayed(17), lessThan(.94));
      expect(displayed(17) - displayed(16), greaterThan(.01));
      expect(displayed(16) - displayed(12), greaterThan(.04));
    }
  });
  test('low contrast counts stay linear and exclude outliers outside crop', () {
    final a = Uint16List(n)
      ..fillRange(0, n, 1000)
      ..fillRange(0, w * 32, 3000);
    final m = DisplayMeter();
    final limits = m.measure(
      a,
      w,
      h,
      table,
      temperature: false,
      equalize: true,
      zoom: 2,
      center: const Offset(.5, .5),
    );
    expect(limits, (1000, 1000));
    final c = PlateauEqualizer().updateFromCounts(
      counts: a,
      histogram: m.histogram,
      loCount: 900,
      hiCount: 1100,
      rawSpan: 0,
      minSpan: 200,
    );
    expect(c[64], closeTo(64 / 255, .00001));
  });
  test('zoom excludes off-screen sky', () {
    final m = DisplayMeter(), a = scene(.2, 8);
    expect(table.lookup(meter(m, a).$1), lessThan(-15));
    for (final z in [2.0, 4.0]) {
      expect(table.lookup(meter(m, a, zoom: z).$1), greaterThanOrEqualTo(3));
    }
  });
  test('physical-axis damping and hot entry/exit', () {
    final m = DisplayMeter(), eq = PlateauEqualizer(), a = scene(.45, 8);
    final hot = Uint16List.fromList(a)
      ..fillRange(30000, 30120, linearCountFor(32));
    double jump = 0;
    final values = <double>[];
    for (int i = 0; i < 90; i++) {
      final (l, u) = meter(m, i >= 5 && i < 40 ? hot : a);
      final (lo, hi) = m.smooth(table.lookup(l), table.lookup(u), .04);
      final value = 255 * eval(curve(eq, m, lo, hi), 6, lo, hi);
      if (i > 0) jump = math.max(jump, (values.last - value).abs());
      values.add(value);
    }
    // ignore: avoid_print
    print('jump $jump range ${values.first} ${values[39]} ${values.last}');
    expect(jump, lessThan(12));
    for (final v in values) {
      expect(v, inInclusiveRange(values[39] - .3, values.first + .3));
    }
    double settle(int fps) {
      final q = PlateauEqualizer();
      meter(m, a);
      curve(q, m, -24, 13);
      meter(m, hot);
      late Float32List out;
      for (int i = 0; i < fps; i++) {
        out = curve(q, m, -24, 32, dt: 1 / fps);
      }
      return eval(out, 6, -24, 32);
    }

    expect(settle(9), closeTo(settle(25), .002));
  });
  test('shaded target at .95 retains boost beside hot roof', () {
    final a = scene(0, 0);
    final m = DisplayMeter();
    meter(m, a);
    final c = curve(PlateauEqualizer(), m, 0, 20, headroom: true);
    final t = Float32List(n)
      ..fillRange(0, n, 12)
      ..fillRange(0, 80 * w, 39);
    t[128 * w + 128] = 19;
    final out = Float32List(n);
    GuidedDdeFilter().enhanceBirdToNormalized(
      temps: t,
      width: w,
      height: h,
      loTemp: 0,
      hiTemp: 20,
      strength: .8,
      toneCurve: c,
      outNormalized: out,
    );
    expect(out[128 * w + 128], greaterThan(eval(c, 19, 0, 20) + .005));
    expect(out[128 * w + 128], lessThan(1));
  });
}
