import 'dart:async';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
      // Check around every 8-bit carry boundary plus dense samples.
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
    test('compresses large cold-sky background and stays strictly monotonic', () {
      final TemperatureTable table = TemperatureTable.linear(
        const ModelSettings(revision: HardwareRevision.v1),
      );
      int countFor(double tempC) =>
          ((tempC + kLinearOffsetC) * kLinearCountsPerC)
              .round()
              .clamp(0, kTableSize - 1);

      // Simulate 256x192 upward 10mm-telephoto birdwatching frame:
      // 45% cold sky (-28..-25°C), 52% canopy (14..20°C), 3% warm bird (28..33°C).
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

      // Linear mapping allocates (14 - (-28)) / 61 = 68.9% of palette to cold sky+gap,
      // leaving only 31.1% for canopy+bird (14..33°C).
      // Plateau HE must give canopy+bird substantially more dynamic range.
      final double canopyStartLinear = (14.0 - (-28.0)) / (33.0 - (-28.0));
      final double canopyStartEq =
          PlateauEqualizer.evaluateCurve(curve, canopyStartLinear);
      final double canopyBirdShareLinear = 1.0 - canopyStartLinear;
      final double canopyBirdShareEq = 1.0 - canopyStartEq;

      expect(canopyBirdShareEq, greaterThan(canopyBirdShareLinear + 0.25));
      expect(canopyBirdShareEq, greaterThan(0.58));
    });

    test('EMA smooths sudden scene transitions and reset clears history', () {
      final PlateauEqualizer eq = PlateauEqualizer(emaAlpha: 0.25);
      final Uint16List darkScene = Uint16List.fromList(
        <int>[for (int i = 0; i < 400; i++) i < 360 ? 100 : 200],
      );
      final Uint16List brightScene = Uint16List.fromList(
        <int>[for (int i = 0; i < 400; i++) i < 40 ? 100 : 200],
      );

      final Float32List c1 = Float32List.fromList(
        eq.updateFromCounts(counts: darkScene, loCount: 100, hiCount: 200),
      );
      final Float32List c2 = Float32List.fromList(
        eq.updateFromCounts(counts: brightScene, loCount: 100, hiCount: 200),
      );

      // Fresh equalizer on brightScene gives the unsmoothed target curve.
      final PlateauEqualizer fresh = PlateauEqualizer(emaAlpha: 0.25);
      final Float32List target = Float32List.fromList(
        fresh.updateFromCounts(counts: brightScene, loCount: 100, hiCount: 200),
      );

      // Smoothed mid-curve value must lie strictly between c1 and target.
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
      hist[center + 10] = 20000; // ~0.5°C span

      final PlateauEqualizer eq = PlateauEqualizer();
      final Float32List curve = eq.updateFromTemperatureHistogram(
        countHistogram: hist,
        table: table,
        loTemp: 17.0,
        hiTemp: 27.0,
        rawSpan: 0.5,
        minSpan: 10.0,
      );

      // With rawSpan/minSpan = 0.05, curve should stay very close to linear.
      expect(PlateauEqualizer.evaluateCurve(curve, 0.25), closeTo(0.25, 0.06));
      expect(PlateauEqualizer.evaluateCurve(curve, 0.75), closeTo(0.75, 0.06));
    });
  });

  group('thermal_upscale.frag shader & ScenePainter integration', () {
    test('compiles, preserves rotation/mirror orientation, and supports fallback', () async {
      final ui.FragmentProgram program = await ui.FragmentProgram.fromAsset(
        ProbeController.enhanceShaderAsset,
      );
      final ui.Image lut = await Palette.whiteHot.loadLutImage();

      // 8x6 synthetic scalar frame: hot quadrant in sensor top-left (x<4, y<3),
      // cold elsewhere, and a single invalid NaN pixel at (7, 5).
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
        showCentre: false,
        showHottest: false,
        showColdest: false,
      );

      try {
        // Verify orientation matches displayToSensor across all 4 rotations & mirror.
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

            // Sensor centre of hot quadrant (u=0.25, v=0.25) maps to bright pixel.
            final (double hotX, double hotY) =
                sensorToDisplay(0.25, 0.25, turns, mirror: mirror);
            // Opposite cold quadrant (u=0.75, v=0.75) maps to dark pixel.
            final (double coldX, double coldY) =
                sensorToDisplay(0.75, 0.75, turns, mirror: mirror);

            expect(
              redAt(hotX, hotY),
              greaterThan(200),
              reason: 'hot quadrant bright for turns=$turns mirror=$mirror',
            );
            expect(
              redAt(coldX, coldY),
              lessThan(55),
              reason: 'cold quadrant dark for turns=$turns mirror=$mirror',
            );

            // Invalid NaN sensor corner (7.5/8, 5.5/6) renders black.
            final (double nanX, double nanY) =
                sensorToDisplay(7.5 / sw, 5.5 / sh, turns, mirror: mirror);
            expect(
              redAt(nanX, nanY),
              equals(0),
              reason: 'NaN pixel renders black for turns=$turns mirror=$mirror',
            );
          }
        }

        // Verify safe fallback path when enhanceEnabled is false or program is null.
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

    test('anti-ringing Catmull-Rom stays bounded and RCAS sharpens step edges', () async {
      final ui.FragmentProgram program = await ui.FragmentProgram.fromAsset(
        ProbeController.enhanceShaderAsset,
      );
      final ui.Image lut = await Palette.whiteHot.loadLutImage();

      // 16x16 vertical step edge: left half 0.2, right half 0.8.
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
        showCentre: false,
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
        // Strength 0.0: pure Clamped Catmull-Rom -> zero overshoot outside [0.2, 0.8].
        final List<int> crRow = await renderMiddleRow(0.0);
        final int minExpected = (0.2 * 255).floor() - 2;
        final int maxExpected = (0.8 * 255).ceil() + 2;
        for (final int v in crRow) {
          expect(v, greaterThanOrEqualTo(minExpected));
          expect(v, lessThanOrEqualTo(maxExpected));
        }

        // Strength 0.8: RCAS increases gradient sharpness at the edge without clipping.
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
        // Flat regions far from the edge remain undisturbed.
        expect((rcasRow[4] - crRow[4]).abs(), lessThanOrEqualTo(2));
        expect((rcasRow[60] - crRow[60]).abs(), lessThanOrEqualTo(2));
      } finally {
        scalarImg.dispose();
        fallbackImg.dispose();
      }
    });
  });

  group('Enhancement settings persistence', () {
    test('persists and reloads enhanceEnabled, enhanceStrength, and plateauHe', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SharedPreferences prefs = await SharedPreferences.getInstance();

      final ThermalEnhanceConfig defaults = ThermalEnhanceConfig.fromPrefs(prefs);
      expect(defaults.enhanceEnabled, kDefaultEnhanceEnabled);
      expect(defaults.enhanceStrength, kDefaultEnhanceStrength);
      expect(defaults.plateauHe, kDefaultPlateauHeEnabled);

      final ThermalEnhanceConfig updated = defaults.copyWith(
        enhanceEnabled: false,
        enhanceStrength: 1.5, // clamped to 1.0
        plateauHe: false,
      );
      expect(updated.enhanceStrength, 1.0);

      final ThermalEnhanceConfig saved = updated.copyWith(enhanceStrength: 0.65);
      await saved.saveToPrefs(prefs);

      final ThermalEnhanceConfig reloaded = ThermalEnhanceConfig.fromPrefs(prefs);
      expect(reloaded.enhanceEnabled, isFalse);
      expect(reloaded.enhanceStrength, closeTo(0.65, 1e-6));
      expect(reloaded.plateauHe, isFalse);
    });
  });
}
