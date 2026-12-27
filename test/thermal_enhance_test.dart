import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:t2s_thermal/probe/probe_controller.dart';
import 'package:t2s_thermal/render/geometry.dart';
import 'package:t2s_thermal/render/palette.dart';
import 'package:t2s_thermal/render/scene_layout.dart';
import 'package:t2s_thermal/render/scene_painter.dart';
import 'package:t2s_thermal/render/thermal_enhance.dart';
import 'package:t2s_thermal/t2s/t2s_frame.dart';
import 'package:t2s_thermal/t2s/temperature_model.dart';

Future<ui.Image> _decodeRgba(Uint32List pixels, int w, int h) {
  final Completer<ui.Image> completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels.buffer.asUint8List(),
    w,
    h,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}

double _stdDev(List<double> values) {
  final double mean = values.reduce((a, b) => a + b) / values.length;
  double sumSq = 0;
  for (final double v in values) {
    final double d = v - mean;
    sumSq += d * d;
  }
  return math.sqrt(sumSq / values.length);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('legacy enhancement and crosshair preferences migrate safely', () {
    expect(ThermalEnhanceConfig.parseMode('mfsr'), kDefaultEnhanceMode);
    final base = SceneLayout.fromJson({});
    expect(base.crosshairStyle, CrosshairStyle.crossDot);
    expect(base.crosshairColor, CrosshairColor.cyan);
    for (final style in CrosshairStyle.values) {
      for (final color in CrosshairColor.values) {
        final saved = base.copyWith(crosshairStyle: style, crosshairColor: color);
        final loaded = SceneLayout.fromJson(saved.toJson());
        expect(loaded.crosshairStyle, style);
        expect(loaded.crosshairColor, color);
      }
    }
  });

  test('crosshair shapes and night tint render in pure view', () async {
    final bg = await _decodeRgba(Uint32List.fromList([0xff000000]), 1, 1);
    addTearDown(bg.dispose);
    for (final style in CrosshairStyle.values) {
      for (final night in [false, true]) {
        final image = await renderScene(SceneData(
          image: bg, sensorWidth: 1, sensorHeight: 1, quarterTurns: 0,
          pureView: true, nightUi: night, palette: Palette.whiteHot,
          scaleLow: 0, scaleHigh: 1, markers: [], timestamp: DateTime(2026),
          layout: SceneLayout(crosshairStyle: style, crosshairColor: CrosshairColor.green),
        ), const ui.Size(360, 360));
        final bytes = (await image.toByteData())!;
        image.dispose();
        int channel(int x, int c) => bytes.getUint8((180 * 360 + 180 + x) * 4 + c);
        for (final x in [0, 5, 12]) {
          final lit = switch(style) {
            CrosshairStyle.dot => x == 0,
            CrosshairStyle.crossDot => true,
            CrosshairStyle.cross => x != 0,
            CrosshairStyle.ring => x == 5,
          };
          expect(channel(x, night ? 0 : 1) > 40, lit, reason: '$style $night $x');
          if (night) expect(channel(x, 1), lessThan(40));
        }
      }
    }
  });

  group('Bird enhancement', () {
    const w = 64, h = 48;
    final filter = GuidedDdeFilter();
    Float32List render(Float32List input) {
      final out = Float32List(w * h);
      filter.enhanceBirdToNormalized(
        temps: input, width: w, height: h, loTemp: -20, hiTemp: 35,
        strength: .6, warmRefTemp: 11, outNormalized: out,
      );
      return out;
    }

    test('empty canopy and thin branches against night sky stay neutral', () {
      final temps = Float32List(w * h)..fillRange(0, w * h, 11);
      temps.fillRange(0, w * 24, -20);
      for (int y = 4; y < 24; y++) {
        temps[y * w + 30] = 11;
      }
      final out = render(temps);
      var error = 0.0;
      for (int i = 0; i < out.length; i++) {
        error = math.max(error, (out[i] * 55 - 20 - temps[i]).abs());
      }
      expect(error, lessThan(.031));
      // ignore: avoid_print
      print('Branch max display-equivalent error: $error');
    });

    test('3x3 warm target gains contrast despite a hotter distractor', () {
      final temps = Float32List(w * h)..fillRange(0, w * h, 11);
      temps.fillRange(0, w * 10, -20);
      final target = <int>[];
      for (int y = 24; y < 27; y++) {
        for (int x = 24; x < 27; x++) {
          target.add(y * w + x);
          temps[y * w + x] = 16;
          temps[y * w + x + 24] = 35;
        }
      }
      final out = render(temps);
      final contrast = target.map((i) => out[i]).reduce((a,b) => a+b) / 9 - out[25*w+8];
      final gain = contrast / (5 / 55);
      // ignore: avoid_print
      print('Target contrast gain: $gain');
      expect(gain, greaterThanOrEqualTo(1.5));
    });

    test('invalid regions remain isolated and input bytes stay intact', () {
      final temps = Float32List(w*h)..fillRange(0, w*h, 11);
      temps.fillRange(0, w * 12, double.nan);
      final before = Uint8List.fromList(temps.buffer.asUint8List());
      final out = render(temps);
      expect(temps.buffer.asUint8List(), before);
      expect(out.take(w*12), everyElement(isNaN));
      expect(out.skip(w*12), everyElement(closeTo(31/55, 1e-6)));
    });

    test('dual plateau preserves a 15-pixel tail and strict ordering', () {
      final counts = Uint16List.fromList([
        for (var i = 0; i < 49000; i++) i % 80 + 20,
        for (var i = 0; i < 15; i++) 220 + i,
      ]);
      Float32List curve(PlateauEqualizer eq) =>
          eq.updateFromCounts(counts: counts, loCount: 0, hiCount: 255);
      final old = curve(PlateauEqualizer(plateauFactor: 4, lowerPlateauFactor: 0, maxHeBlend: .45));
      final dual = curve(PlateauEqualizer());
      for (int i = 1; i < dual.length; i++) {
        expect(dual[i], greaterThan(dual[i-1]));
      }
      double tail(Float32List c) => c[234] - c[219];
      // ignore: avoid_print
      print('Tail share: ${tail(old)} -> ${tail(dual)}');
      expect(tail(dual), greaterThan(tail(old)));
      expect(tail(dual), greaterThan(tail(curve(PlateauEqualizer(lowerPlateauFactor: 0)))));
    });

    test('Bird preference survives reload', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await ThermalEnhanceConfig.fromPrefs(prefs).copyWith(enhanceMode: EnhanceMode.bird).saveToPrefs(prefs);
      expect(ThermalEnhanceConfig.fromPrefs(prefs).enhanceMode, EnhanceMode.bird);
    });
  });

  test('colour scale has one stop per 17 palette steps', () {
    final stops = colourScaleStops(Palette.whiteHot);
    expect(stops.length, 16);
    for (var i = 0; i < stops.length; i++) {
      expect(stops[i].toARGB32() & 255, 255 - 17 * i);
    }
  });

  test('missing support does not pull a flat edge towards the scene mean', () {
    final temps = Float32List.fromList([10, 10, 10, double.nan, double.nan, 70, 70]);
    final (base, detail) = GuidedDdeFilter(radius: 1).decompose(temps, 7, 1);
    expect(base[2], closeTo(10, .0001));
    expect(detail[2], closeTo(0, .0001));
    expect(base[3], isNaN);
  });

  group('16-bit scalar packing', () {
    test('round-trips endpoints, midpoint, and clamps out-of-range values', () {
      expect(unpackScalar16(packScalar16(0.0)), closeTo(0.0, 1e-6));
      expect(unpackScalar16(packScalar16(0.5)), closeTo(0.5, 1.0 / 65535));
      expect(unpackScalar16(packScalar16(1.0)), closeTo(1.0, 1e-6));
      expect(unpackScalar16(packScalar16(-0.5)), closeTo(0.0, 1e-6));
      expect(unpackScalar16(packScalar16(1.5)), closeTo(1.0, 1e-6));

      final int valid = packScalar16(0.42);
      expect(isScalarPixelValid(valid), isTrue);
      // Alpha byte must stay 255 so premultiplied alpha does not alter R/G.
      expect((valid >> 24) & 0xFF, 0xFF);
    });

    test('preserves strict monotonicity across 8-bit carry boundaries', () {
      double prev = -1.0;
      for (int q = 0; q <= 65535; q += 1) {
        if (q > 520 && q < 65000 && (q & 0xFF) > 2 && (q & 0xFF) < 254) {
          continue;
        }
        final double input = q / 65535.0;
        final int packed = packScalar16(input);
        final double back = unpackScalar16(packed);
        expect(back, closeTo(input, 1e-6));
        expect(back, greaterThan(prev));
        prev = back;
      }
    });

    test('marks null and NaN pixels as invalid black', () {
      final int pNull = packScalar16(null);
      final int pNan = packScalar16(double.nan);
      expect(isScalarPixelValid(pNull), isFalse);
      expect(isScalarPixelValid(pNan), isFalse);
      expect(pNull, 0xFF000000);
      expect(pNan, 0xFF000000);
    });
  });

  group('PlateauEqualizer', () {
    test('keeps the room background below the bird alert warm band', () {
      final counts = Uint16List.fromList([
        for (int i = 0; i < 1000; i++)
          if (i < 950) 162 + i % 28 else if (i < 990) 190 + i % 10 else 315 + i % 3,
      ]);
      final curve = PlateauEqualizer().updateFromCounts(
        counts: counts, loCount: 162, hiCount: 317,
      );
      const p95 = (189 - 162) / (317 - 162);
      expect(PlateauEqualizer.evaluateCurve(curve, p95), lessThan(0.82));
      expect(PlateauEqualizer.evaluateCurve(curve, (315 - 162) / (317 - 162)),
          greaterThan(0.96));
    });

    test('compresses large cold-sky background and stays strictly monotonic', () {
      final TemperatureTable table = TemperatureTable.linear(
        const ModelSettings(revision: HardwareRevision.v1),
      );
      int countFor(double tempC) =>
          ((tempC + kLinearOffsetC) * kLinearCountsPerC)
              .round()
              .clamp(0, kTableSize - 1);

      const int total = 256 * 192;
      final Uint32List hist = Uint32List(kTableSize);
      final int skyPixels = (total * 0.45).round();
      final int canopyPixels = (total * 0.52).round();
      final int birdPixels = total - skyPixels - canopyPixels;

      for (int i = 0; i < skyPixels; i++) {
        hist[countFor(-28.0 + 3.0 * (i % 30) / 30.0)]++;
      }
      for (int i = 0; i < canopyPixels; i++) {
        hist[countFor(14.0 + 6.0 * (i % 120) / 120.0)]++;
      }
      for (int i = 0; i < birdPixels; i++) {
        hist[countFor(28.0 + 5.0 * (i % 50) / 50.0)]++;
      }

      final PlateauEqualizer eq = PlateauEqualizer();
      final Float32List curve = eq.updateFromTemperatureHistogram(
        countHistogram: hist,
        table: table,
        loTemp: -28.0,
        hiTemp: 33.0,
        rawSpan: 61.0,
        minSpan: 10.0,
      );

      expect(curve.length, 256);
      expect(curve.first, 0.0);
      expect(curve.last, 1.0);
      for (int i = 1; i < curve.length; i++) {
        expect(curve[i], greaterThan(curve[i - 1]));
      }

      final double canopyStartLinear = (14.0 - (-28.0)) / (33.0 - (-28.0));
      final double canopyStartEq =
          PlateauEqualizer.evaluateCurve(curve, canopyStartLinear);
      final double canopyBirdShareLinear = 1.0 - canopyStartLinear;
      final double canopyBirdShareEq = 1.0 - canopyStartEq;

      expect(canopyBirdShareEq, greaterThan(canopyBirdShareLinear + 0.13));
      expect(canopyBirdShareEq, greaterThan(0.44));
    });

    test('EMA smooths sudden scene transitions and reset clears history', () {
      final PlateauEqualizer eq = PlateauEqualizer(emaAlpha: 0.25);
      final Uint16List darkScene = Uint16List.fromList(
        <int>[for (int i = 0; i < 400; i++) i < 360 ? 100 : 200],
      );
      final Uint16List brightScene = Uint16List.fromList(
        <int>[for (int i = 0; i < 400; i++) i < 40 ? 100 : 200],
      );

      final c1 = eq.updateFromCounts(counts: darkScene, loCount: 100, hiCount: 200);
      final snapshot = Float32List.fromList(c1);
      final Float32List c2 = Float32List.fromList(
        eq.updateFromCounts(counts: brightScene, loCount: 100, hiCount: 200),
      );

      final PlateauEqualizer fresh = PlateauEqualizer(emaAlpha: 0.25);
      final Float32List target = Float32List.fromList(
        fresh.updateFromCounts(counts: brightScene, loCount: 100, hiCount: 200),
      );

      expect(c1, snapshot);
      final double midC1 = c1[128];
      final double midC2 = c2[128];
      final double midTarget = target[128];
      expect(midC2, closeTo(midC1 * 0.75 + midTarget * 0.25, 1e-4));

      eq.reset();
      final Float32List afterReset = eq.updateFromCounts(
        counts: brightScene,
        loCount: 100,
        hiCount: 200,
      );
      expect(afterReset[128], closeTo(midTarget, 1e-4));
    });

    test('backs off toward linear when scene span is narrower than minSpan', () {
      final TemperatureTable table = TemperatureTable.linear(
        const ModelSettings(revision: HardwareRevision.v1),
      );
      final Uint32List hist = Uint32List(kTableSize);
      final int center = ((22.0 + kLinearOffsetC) * kLinearCountsPerC).round();
      hist[center] = 20000;
      hist[center + 10] = 20000;

      final PlateauEqualizer eq = PlateauEqualizer();
      final Float32List curve = eq.updateFromTemperatureHistogram(
        countHistogram: hist,
        table: table,
        loTemp: 17.0,
        hiTemp: 27.0,
        rawSpan: 0.5,
        minSpan: 10.0,
      );

      expect(PlateauEqualizer.evaluateCurve(curve, 0.25), closeTo(0.25, 0.06));
      expect(PlateauEqualizer.evaluateCurve(curve, 0.75), closeTo(0.75, 0.06));
    });
  });

  group('GuidedDdeFilter (temperature-domain Self-Guided DDE)', () {
    test('boosts subtle thermal edges while not amplifying 50 mK flat noise', () {
      const int w = 64;
      const int h = 48;
      const int n = w * h;
      final Float32List temps = Float32List(n);
      final math.Random rng = math.Random(42);

      // Left half: flat background at 18.0 °C + simulated 50 mK Gaussian noise.
      // Right half: subtle 0.45 °C warm structure (18.45 °C) inside a 15 °C display span.
      double gaussian() {
        final double u1 = math.max(1e-7, rng.nextDouble());
        final double u2 = rng.nextDouble();
        return math.sqrt(-2.0 * math.log(u1)) * math.cos(2.0 * math.pi * u2);
      }

      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final double base = (x >= 32 && x < 48 && y >= 12 && y < 36) ? 18.45 : 18.0;
          temps[y * w + x] = base + 0.05 * gaussian();
        }
      }
      final Float32List tempsSnapshot = Float32List.fromList(temps);

      final GuidedDdeFilter filter = GuidedDdeFilter();
      final Float32List linearOut = Float32List(n);
      final Float32List ddeOut = Float32List(n);

      filter.enhanceToNormalized(
        temps: temps,
        width: w,
        height: h,
        loTemp: 12.0,
        hiTemp: 27.0, // 15 °C span
        strength: 0.0,
        outNormalized: linearOut,
      );
      filter.enhanceToNormalized(
        temps: temps,
        width: w,
        height: h,
        loTemp: 12.0,
        hiTemp: 27.0,
        strength: kDefaultDdeStrength,
        outNormalized: ddeOut,
      );

      // Input temperature array must never be mutated.
      expect(temps, orderedEquals(tempsSnapshot));

      // Flat region (x in 4..24, y in 4..44): DDE must NOT amplify 50 mK noise.
      final List<double> flatLinear = <double>[];
      final List<double> flatDde = <double>[];
      for (int y = 4; y < 44; y++) {
        for (int x = 4; x < 24; x++) {
          flatLinear.add(linearOut[y * w + x]);
          flatDde.add(ddeOut[y * w + x]);
        }
      }
      final double flatStdLinear = _stdDev(flatLinear);
      final double flatStdDde = _stdDev(flatDde);
      expect(flatStdDde, lessThanOrEqualTo(flatStdLinear));

      // Subtle 0.45 °C step edge at x=32 (y in 16..32): DDE must boost local contrast.
      double edgeContrastLinear = 0;
      double edgeContrastDde = 0;
      int samples = 0;
      for (int y = 16; y < 32; y++) {
        edgeContrastLinear += (linearOut[y * w + 33] - linearOut[y * w + 30]).abs();
        edgeContrastDde += (ddeOut[y * w + 33] - ddeOut[y * w + 30]).abs();
        samples++;
      }
      edgeContrastLinear /= samples;
      edgeContrastDde /= samples;
      expect(edgeContrastDde, greaterThan(edgeContrastLinear * 1.35));
    });

    test('preserves NaN pixels without poisoning neighbors and avoids strong-edge halos', () {
      const int w = 48;
      const int h = 48;
      const int n = w * h;
      final Float32List temps = Float32List(n);
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          temps[y * w + x] = x < 24 ? 10.0 : 25.0; // Strong 15 °C step edge
        }
      }
      temps[5 * w + 5] = double.nan;

      final GuidedDdeFilter filter = GuidedDdeFilter();
      final Float32List out = Float32List(n);
      filter.enhanceToNormalized(
        temps: temps,
        width: w,
        height: h,
        loTemp: 5.0,
        hiTemp: 30.0,
        strength: 0.8,
        outNormalized: out,
      );

      // NaN stays NaN and neighbors stay finite.
      expect(out[5 * w + 5].isNaN, isTrue);
      expect(out[5 * w + 6].isFinite, isTrue);
      expect(out[6 * w + 5].isFinite, isTrue);

      // Strong step edge (norm 0.2 -> 0.8) has minimal/no dark/bright halo ringing.
      final double expectedLow = (10.0 - 5.0) / 25.0; // 0.2
      final double expectedHigh = (25.0 - 5.0) / 25.0; // 0.8
      for (int x = 16; x < 24; x++) {
        expect(out[24 * w + x], greaterThanOrEqualTo(expectedLow - 0.03));
      }
      for (int x = 24; x < 32; x++) {
        expect(out[24 * w + x], lessThanOrEqualTo(expectedHigh + 0.03));
      }
    });
  });

  group('thermal_upscale.frag shader & ScenePainter integration', () {
    test('V1 and V2 shaders compile, preserve all rotations/mirrors, and support fallback', () async {
      final ui.FragmentProgram program = await ui.FragmentProgram.fromAsset(
        ProbeController.enhanceShaderAsset,
      );
      final ui.Image lut = await Palette.whiteHot.loadLutImage();

      const int sw = 8;
      const int sh = 6;
      final Uint32List scalarPx = Uint32List(sw * sh);
      final Uint32List fallbackPx = Uint32List(sw * sh);
      for (int y = 0; y < sh; y++) {
        for (int x = 0; x < sw; x++) {
          final bool hot = x < 4 && y < 3;
          final bool invalid = x == 7 && y == 5;
          final double v = hot ? 0.9 : 0.1;
          scalarPx[y * sw + x] = invalid ? packScalar16(null) : packScalar16(v);
          fallbackPx[y * sw + x] =
              invalid ? 0xFF000000 : Palette.whiteHot.rgba[(v * 255).round()];
        }
      }
      final ui.Image scalarImg = await _decodeRgba(scalarPx, sw, sh);
      final ui.Image fallbackImg = await _decodeRgba(fallbackPx, sw, sh);

      const SceneLayout cleanLayout = SceneLayout(
        showClock: false,
        showScale: false,
        showCrosshair: false,
        showHottest: false,
        showColdest: false,
      );

      try {
        for (final EnhanceMode mode in <EnhanceMode>[EnhanceMode.v1, EnhanceMode.v2, EnhanceMode.bird]) {
          for (final bool mirror in <bool>[false, true]) {
            for (int turns = 0; turns < 4; turns++) {
              final SceneData data = SceneData(
                image: fallbackImg,
                sensorWidth: sw,
                sensorHeight: sh,
                quarterTurns: turns,
                palette: Palette.whiteHot,
                scaleLow: 10,
                scaleHigh: 40,
                markers: const <SceneMarker>[],
                timestamp: DateTime(2026, 12, 9),
                layout: cleanLayout,
                mirror: mirror,
                scalarImage: scalarImg,
                paletteImage: lut,
                enhanceProgram: program,
                enhanceEnabled: true,
                enhanceMode: mode,
                enhanceStrength: 0.5,
              );
              expect(data.usesEnhanceShader, isTrue);

              final ui.Size outSize =
                  turns.isOdd ? const ui.Size(48, 64) : const ui.Size(64, 48);
              final ui.Image out = await renderScene(data, outSize);
              final ByteData bytes =
                  (await out.toByteData(format: ui.ImageByteFormat.rawRgba))!;
              final int ow = out.width;
              final int oh = out.height;
              out.dispose();

              int redAt(double dispX, double dispY) {
                final int px = (dispX * ow).floor().clamp(0, ow - 1);
                final int py = (dispY * oh).floor().clamp(0, oh - 1);
                return bytes.getUint8((py * ow + px) * 4);
              }

              final (double hotX, double hotY) =
                  sensorToDisplay(0.25, 0.25, turns, mirror: mirror);
              final (double coldX, double coldY) =
                  sensorToDisplay(0.75, 0.75, turns, mirror: mirror);

              expect(
                redAt(hotX, hotY),
                greaterThan(200),
                reason: '$mode hot bright for turns=$turns mirror=$mirror',
              );
              expect(
                redAt(coldX, coldY),
                lessThan(55),
                reason: '$mode cold dark for turns=$turns mirror=$mirror',
              );

              final (double nanX, double nanY) =
                  sensorToDisplay(7.5 / sw, 5.5 / sh, turns, mirror: mirror);
              expect(
                redAt(nanX, nanY),
                equals(0),
                reason: '$mode NaN black for turns=$turns mirror=$mirror',
              );
            }
          }
        }

        // Verify safe fallback path when enhanceMode is off.
        final SceneData disabled = SceneData(
          image: fallbackImg,
          sensorWidth: sw,
          sensorHeight: sh,
          quarterTurns: 0,
          palette: Palette.whiteHot,
          scaleLow: 10,
          scaleHigh: 40,
          markers: const <SceneMarker>[],
          timestamp: DateTime(2026, 12, 9),
          scalarImage: scalarImg,
          paletteImage: lut,
          enhanceProgram: program,
          enhanceEnabled: false,
          enhanceMode: EnhanceMode.off,
          enhanceStrength: 0.5,
        );
        expect(disabled.usesEnhanceShader, isFalse);
        final ui.Image fallbackOut =
            await renderScene(disabled, const ui.Size(64, 48));
        expect(fallbackOut.width, 64);
        expect(fallbackOut.height, 48);
        fallbackOut.dispose();
      } finally {
        scalarImg.dispose();
        fallbackImg.dispose();
      }
    });

    test('CPU, V1 and V2 agree on a clamped zoom crop after rotation and mirror', () async {
      const int n = 16;
      final lut = await Palette.whiteHot.loadLutImage();
      final program = await ui.FragmentProgram.fromAsset(ProbeController.enhanceShaderAsset);
      double level(int i) => i % n < n / 2 && i ~/ n < n / 2 ? .9 : .2;
      final scalar = await _decodeRgba(
        Uint32List.fromList(List.generate(n * n, (i) => packScalar16(level(i)))), n, n,
      );
      final fallback = await _decodeRgba(
        Uint32List.fromList(List.generate(n * n, (i) => Palette.whiteHot.rgba[(255 * level(i)).round()])), n, n,
      );
      addTearDown(scalar.dispose);
      addTearDown(fallback.dispose);

      for (final zoom in [1.0, 2.0, 4.0]) {
        for (final mode in EnhanceMode.values) {
          for (int turns = 0; turns < 4; turns++) {
            for (final mirror in [false, true]) {
              final scene = SceneData(
                image: fallback,
                sensorWidth: n,
                sensorHeight: n,
                quarterTurns: turns,
                mirror: mirror,
                zoomFactor: zoom,
                pureView: true,
                layout: const SceneLayout(crosshairPos: ui.Offset(.08, .1), showCrosshair: false),
                palette: Palette.whiteHot,
                scaleLow: 0,
                scaleHigh: 1,
                markers: [],
                timestamp: DateTime(2026, 12, 10),
                scalarImage: scalar,
                paletteImage: lut,
                enhanceProgram: program,
                enhanceMode: mode,
              );
              final image = await renderScene(scene, const ui.Size(48, 48));
              try {
                final pixels = (await image.toByteData())!;
                // The full frame includes the cold quadrant. A 2x or 4x
                // clamped crop at the upper left fills the output with hot pixels.
                final (x, y) = sensorToDisplay(.8, .8, turns, mirror: mirror);
                final int idx = ((y * 48).floor() * 48 + (x * 48).floor()) * 4;
                expect(pixels.getUint8(idx), zoom == 1 ? lessThan(65) : greaterThan(210),
                    reason: '$zoom $mode turns=$turns mirror=$mirror');
                expect(pixels.getUint8(idx + 3), 255);
              } finally {
                image.dispose();
              }
            }
          }
        }
      }
    });

    test('V1 anti-ringing Catmull-Rom stays bounded and RCAS sharpens step edges', () async {
      final ui.FragmentProgram program = await ui.FragmentProgram.fromAsset(
        ProbeController.enhanceShaderAsset,
      );
      final ui.Image lut = await Palette.whiteHot.loadLutImage();

      const int n = 16;
      final Uint32List scalarPx = Uint32List(n * n);
      final Uint32List fallbackPx = Uint32List(n * n);
      for (int y = 0; y < n; y++) {
        for (int x = 0; x < n; x++) {
          final double v = x < 8 ? 0.2 : 0.8;
          scalarPx[y * n + x] = packScalar16(v);
          fallbackPx[y * n + x] = Palette.whiteHot.rgba[(v * 255).round()];
        }
      }
      final ui.Image scalarImg = await _decodeRgba(scalarPx, n, n);
      final ui.Image fallbackImg = await _decodeRgba(fallbackPx, n, n);

      const SceneLayout cleanLayout = SceneLayout(
        showClock: false,
        showScale: false,
        showCrosshair: false,
        showHottest: false,
        showColdest: false,
      );

      Future<List<int>> renderMiddleRow(double strength) async {
        final SceneData data = SceneData(
          image: fallbackImg,
          sensorWidth: n,
          sensorHeight: n,
          quarterTurns: 0,
          palette: Palette.whiteHot,
          scaleLow: 0,
          scaleHigh: 100,
          markers: const <SceneMarker>[],
          timestamp: DateTime(2026, 12, 9),
          layout: cleanLayout,
          scalarImage: scalarImg,
          paletteImage: lut,
          enhanceProgram: program,
          enhanceEnabled: true,
          enhanceMode: EnhanceMode.v1,
          enhanceStrength: strength,
        );
        final ui.Image img = await renderScene(data, const ui.Size(64, 64));
        final ByteData bytes =
            (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        final List<int> row = <int>[
          for (int x = 0; x < 64; x++) bytes.getUint8((32 * 64 + x) * 4),
        ];
        img.dispose();
        return row;
      }

      try {
        final List<int> crRow = await renderMiddleRow(0.0);
        final int minExpected = (0.2 * 255).floor() - 2;
        final int maxExpected = (0.8 * 255).ceil() + 2;
        for (final int v in crRow) {
          expect(v, greaterThanOrEqualTo(minExpected));
          expect(v, lessThanOrEqualTo(maxExpected));
        }

        final List<int> rcasRow = await renderMiddleRow(0.8);
        int maxGrad(List<int> r) {
          int best = 0;
          for (int i = 1; i < r.length; i++) {
            final int g = (r[i] - r[i - 1]).abs();
            if (g > best) best = g;
          }
          return best;
        }

        expect(maxGrad(rcasRow), greaterThanOrEqualTo(maxGrad(crRow)));
        expect((rcasRow[4] - crRow[4]).abs(), lessThanOrEqualTo(2));
        expect((rcasRow[60] - crRow[60]).abs(), lessThanOrEqualTo(2));
      } finally {
        scalarImg.dispose();
        fallbackImg.dispose();
      }
    });

    test('V2 SGSR reconstructs 45-degree diagonal edges without ringing and smoother than bilinear', () async {
      final ui.FragmentProgram program = await ui.FragmentProgram.fromAsset(
        ProbeController.enhanceShaderAsset,
      );
      final ui.Image lut = await Palette.whiteHot.loadLutImage();

      // 16x16 crisp 45-degree diagonal step edge: x + y < 16 -> 0.2, else 0.8.
      const int n = 16;
      final Uint32List scalarPx = Uint32List(n * n);
      final Uint32List fallbackPx = Uint32List(n * n);
      for (int y = 0; y < n; y++) {
        for (int x = 0; x < n; x++) {
          final double v = (x + y) < n ? 0.2 : 0.8;
          scalarPx[y * n + x] = packScalar16(v);
          fallbackPx[y * n + x] = Palette.whiteHot.rgba[(v * 255).round()];
        }
      }
      final ui.Image scalarImg = await _decodeRgba(scalarPx, n, n);
      final ui.Image fallbackImg = await _decodeRgba(fallbackPx, n, n);

      const SceneLayout cleanLayout = SceneLayout(
        showClock: false,
        showScale: false,
        showCrosshair: false,
        showHottest: false,
        showColdest: false,
      );

      Future<Uint8List> renderGrid(EnhanceMode mode, double strength) async {
        final SceneData data = SceneData(
          image: fallbackImg,
          sensorWidth: n,
          sensorHeight: n,
          quarterTurns: 0,
          palette: Palette.whiteHot,
          scaleLow: 0,
          scaleHigh: 100,
          markers: const <SceneMarker>[],
          timestamp: DateTime(2026, 12, 9),
          layout: cleanLayout,
          scalarImage: scalarImg,
          paletteImage: lut,
          enhanceProgram: program,
          enhanceEnabled: mode != EnhanceMode.off,
          enhanceMode: mode,
          enhanceStrength: strength,
        );
        final ui.Image img = await renderScene(data, const ui.Size(64, 64));
        final ByteData bytes =
            (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        final Uint8List gray = Uint8List(64 * 64);
        for (int i = 0; i < 64 * 64; i++) {
          gray[i] = bytes.getUint8(i * 4);
        }
        img.dispose();
        return gray;
      }

      try {
        final Uint8List sgsrPure = await renderGrid(EnhanceMode.v2, 0.0);
        final Uint8List sgsrSharp = await renderGrid(EnhanceMode.v2, 0.7);
        final Uint8List bilinear = await renderGrid(EnhanceMode.off, 0.0);

        // Pure SGSR (strength=0) must strictly stay within [0.2, 0.8] (zero ringing).
        final int minExpected = (0.2 * 255).floor() - 2;
        final int maxExpected = (0.8 * 255).ceil() + 2;
        for (final int v in sgsrPure) {
          expect(v, greaterThanOrEqualTo(minExpected));
          expect(v, lessThanOrEqualTo(maxExpected));
        }

        // Along the anti-diagonal (x + y == 63, x in 16..48), a stair-stepped
        // filter oscillates strongly; directional SGSR must stay smooth along
        // the edge while keeping a sharper cross-edge transition than bilinear.
        double alongVariation(Uint8List g) {
          double total = 0;
          for (int x = 17; x <= 46; x++) {
            final int y = 63 - x;
            final int prevY = 63 - (x - 1);
            total += (g[y * 64 + x] - g[prevY * 64 + (x - 1)]).abs();
          }
          return total / 30.0;
        }

        int crossPeakGrad(Uint8List g) {
          int peak = 0;
          for (int k = 16; k < 48; k++) {
            final int d = (g[(k + 1) * 64 + (k + 1)] - g[k * 64 + k]).abs();
            if (d > peak) peak = d;
          }
          return peak;
        }

        // Cross-edge transition of SGSR+RCAS must be strictly crisper than bilinear.
        expect(crossPeakGrad(sgsrPure), greaterThanOrEqualTo(crossPeakGrad(bilinear)));
        expect(crossPeakGrad(sgsrSharp), greaterThan(crossPeakGrad(bilinear)));
        // Along-edge oscillation stays low (no jagged stair-stepping artifacts).
        expect(alongVariation(sgsrPure), lessThan(20.0));
        // Flat corners remain undisturbed.
        expect((sgsrSharp[4 * 64 + 4] - sgsrPure[4 * 64 + 4]).abs(), lessThanOrEqualTo(2));
        expect((sgsrSharp[59 * 64 + 59] - sgsrPure[59 * 64 + 59]).abs(), lessThanOrEqualTo(2));
      } finally {
        scalarImg.dispose();
        fallbackImg.dispose();
      }
    });
  });

  group('Enhancement settings persistence & migration', () {
    test('defaults to V2 and round-trips all modes, strengths, and plateauHe', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SharedPreferences prefs = await SharedPreferences.getInstance();

      final ThermalEnhanceConfig defaults = ThermalEnhanceConfig.fromPrefs(prefs);
      expect(defaults.enhanceMode, EnhanceMode.v2);
      expect(defaults.enhanceEnabled, isTrue);
      expect(defaults.enhanceStrength, kDefaultEnhanceStrength);
      expect(defaults.ddeStrength, kDefaultDdeStrength);
      expect(defaults.plateauHe, isFalse);

      final ThermalEnhanceConfig updated = defaults.copyWith(
        enhanceMode: EnhanceMode.v1,
        enhanceStrength: 1.5, // clamped to 1.0
        ddeStrength: -0.2, // clamped to 0.0
        plateauHe: false,
      );
      expect(updated.enhanceStrength, 1.0);
      expect(updated.ddeStrength, 0.0);

      final ThermalEnhanceConfig saved = updated.copyWith(
        enhanceMode: EnhanceMode.v2,
        enhanceStrength: 0.65,
        ddeStrength: 0.75,
      );
      await saved.saveToPrefs(prefs);

      final ThermalEnhanceConfig reloaded = ThermalEnhanceConfig.fromPrefs(prefs);
      expect(reloaded.enhanceMode, EnhanceMode.v2);
      expect(reloaded.enhanceEnabled, isTrue);
      expect(reloaded.enhanceStrength, closeTo(0.65, 1e-6));
      expect(reloaded.ddeStrength, closeTo(0.75, 1e-6));
      expect(reloaded.plateauHe, isFalse);

      await reloaded.copyWith(enhanceMode: EnhanceMode.off).saveToPrefs(prefs);
      final ThermalEnhanceConfig off = ThermalEnhanceConfig.fromPrefs(prefs);
      expect(off.enhanceMode, EnhanceMode.off);
      expect(off.enhanceEnabled, isFalse);
    });

    test('smoothly migrates legacy V1 SharedPreferences without losing user settings', () async {
      // Legacy user who had explicitly turned enhancement OFF.
      SharedPreferences.setMockInitialValues(<String, Object>{
        ThermalEnhanceConfig.keyEnhanceEnabled: false,
        ThermalEnhanceConfig.keyEnhanceStrength: 0.35,
        ThermalEnhanceConfig.keyPlateauHe: false,
      });
      SharedPreferences prefs = await SharedPreferences.getInstance();
      ThermalEnhanceConfig migrated = ThermalEnhanceConfig.fromPrefs(prefs);
      expect(migrated.enhanceMode, EnhanceMode.off);
      expect(migrated.enhanceEnabled, isFalse);
      expect(migrated.enhanceStrength, closeTo(0.35, 1e-6));
      expect(migrated.ddeStrength, kDefaultDdeStrength);
      expect(migrated.plateauHe, isFalse);

      // Legacy user who had enhancement ON upgrades smoothly to V2 while keeping strength.
      SharedPreferences.setMockInitialValues(<String, Object>{
        ThermalEnhanceConfig.keyEnhanceEnabled: true,
        ThermalEnhanceConfig.keyEnhanceStrength: 0.8,
        ThermalEnhanceConfig.keyPlateauHe: true,
      });
      prefs = await SharedPreferences.getInstance();
      migrated = ThermalEnhanceConfig.fromPrefs(prefs);
      expect(migrated.enhanceMode, EnhanceMode.v2);
      expect(migrated.enhanceEnabled, isTrue);
      expect(migrated.enhanceStrength, closeTo(0.8, 1e-6));
      expect(migrated.plateauHe, isTrue);
    });
  });
}
