// Scalar-domain thermal enhancement utilities: 16-bit RGBA8888 scalar packing
// and Plateau Histogram Equalization (Plateau HE) for cold-sky suppression.
//
// Pure Dart so it can be unit-tested without a GPU or camera.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

import '../t2s/temperature_model.dart';

/// Default enhancement parameters for birding / wildlife viewing.
const bool kDefaultEnhanceEnabled = true;
const double kDefaultEnhanceStrength = 0.5;
const bool kDefaultPlateauHeEnabled = true;

/// Persistent user configuration for scalar-domain enhancement and Plateau HE.
class ThermalEnhanceConfig {
  const ThermalEnhanceConfig({
    this.enhanceEnabled = kDefaultEnhanceEnabled,
    this.enhanceStrength = kDefaultEnhanceStrength,
    this.plateauHe = kDefaultPlateauHeEnabled,
  });

  static const String keyEnhanceEnabled = 'enhanceEnabled';
  static const String keyEnhanceStrength = 'enhanceStrength';
  static const String keyPlateauHe = 'plateauHe';

  final bool enhanceEnabled;
  final double enhanceStrength;
  final bool plateauHe;

  ThermalEnhanceConfig copyWith({
    bool? enhanceEnabled,
    double? enhanceStrength,
    bool? plateauHe,
  }) => ThermalEnhanceConfig(
    enhanceEnabled: enhanceEnabled ?? this.enhanceEnabled,
    enhanceStrength: (enhanceStrength ?? this.enhanceStrength).clamp(0.0, 1.0),
    plateauHe: plateauHe ?? this.plateauHe,
  );

  static ThermalEnhanceConfig fromPrefs(SharedPreferences prefs) =>
      ThermalEnhanceConfig(
        enhanceEnabled:
            prefs.getBool(keyEnhanceEnabled) ?? kDefaultEnhanceEnabled,
        enhanceStrength:
            (prefs.getDouble(keyEnhanceStrength) ?? kDefaultEnhanceStrength)
                .clamp(0.0, 1.0),
        plateauHe: prefs.getBool(keyPlateauHe) ?? kDefaultPlateauHeEnabled,
      );

  Future<void> saveToPrefs(SharedPreferences prefs) async {
    await prefs.setBool(keyEnhanceEnabled, enhanceEnabled);
    await prefs.setDouble(keyEnhanceStrength, enhanceStrength.clamp(0.0, 1.0));
    await prefs.setBool(keyPlateauHe, plateauHe);
  }
}

/// Packs a normalised scalar in [0.0, 1.0] into a little-endian RGBA8888 word:
///   R (bits  0..7)  = high 8 bits of 16-bit quantised scalar
///   G (bits  8..15) = low  8 bits of 16-bit quantised scalar
///   B (bits 16..23) = 255 if valid, 0 if NaN / invalid
///   A (bits 24..31) = 255 (opaque so premultiplied alpha preserves R & G)
int packScalar16(double? normalized) {
  if (normalized == null || normalized.isNaN) {
    return 0xFF000000;
  }
  final int q = (normalized.clamp(0.0, 1.0) * 65535.0).round();
  final int hi = (q >> 8) & 0xFF;
  final int lo = q & 0xFF;
  return 0xFFFF0000 | (lo << 8) | hi;
}

/// Returns whether a packed scalar pixel carries a valid (non-NaN) value.
bool isScalarPixelValid(int rgba) => ((rgba >> 16) & 0xFF) >= 128;

/// Exact inverse of [packScalar16], matching the GLSL decoder
/// `(c.r * 256.0 + c.g) / 257.0`.
double unpackScalar16(int rgba) {
  final double r = (rgba & 0xFF) / 255.0;
  final double g = ((rgba >> 8) & 0xFF) / 255.0;
  return (r * 256.0 + g) / 257.0;
}

/// Plateau Histogram Equalization (Plateau HE) tone-mapping curve with
/// temporal EMA smoothing.
///
/// Caps every histogram bin at `plateauFactor * total / bins` so a large
/// uniform background (such as cold sky when looking up into tree canopies)
/// consumes only a small slice of the colour scale, leaving the remaining
/// dynamic range for branches and wildlife.
///
/// Mixes up to [maxHeBlend] (85%) equalised CDF with (1 - blend) (15%+) linear
/// ramp so the mapping remains strictly monotonically increasing and preserves
/// "warmer = higher" physical intuition.
class PlateauEqualizer {
  PlateauEqualizer({
    this.bins = 256,
    this.plateauFactor = 4.0,
    this.maxHeBlend = 0.85,
    this.emaAlpha = 0.25,
  });

  final int bins;
  final double plateauFactor;
  final double maxHeBlend;
  final double emaAlpha;

  Float32List? _emaCurve;

  /// Clears temporal smoothing history (call on camera disconnect or mode toggle).
  void reset() {
    _emaCurve = null;
  }

  /// Updates and returns the smoothed [bins]-entry tone curve from a 14-bit
  /// count histogram and its [TemperatureTable] over `[loTemp, hiTemp]`.
  ///
  /// [rawSpan] is the measured scene temperature span before [minSpan]
  /// expansion; when `rawSpan < minSpan`, the equalisation weight smoothly
  /// backs off towards linear so uniform low-contrast scenes stay calm.
  Float32List updateFromTemperatureHistogram({
    required Uint32List countHistogram,
    required TemperatureTable table,
    required double loTemp,
    required double hiTemp,
    required double rawSpan,
    required double minSpan,
  }) {
    final Float64List binCounts = Float64List(bins);
    final double span = math.max(hiTemp - loTemp, 0.5);
    final double scale = (bins - 1) / span;
    int totalValid = 0;

    final int limit = math.min(countHistogram.length, table.values.length);
    for (int c = 0; c < limit; c++) {
      final int n = countHistogram[c];
      if (n == 0) continue;
      final double temp = table.values[c];
      if (temp.isNaN) continue;
      final int b = ((temp - loTemp) * scale).round().clamp(0, bins - 1);
      binCounts[b] += n;
      totalValid += n;
    }

    final double heBlend = minSpan <= 0
        ? maxHeBlend
        : maxHeBlend * (rawSpan / minSpan).clamp(0.0, 1.0);
    return _updateCurve(binCounts, totalValid, heBlend);
  }

  /// Updates and returns the smoothed [bins]-entry tone curve from raw/corrected
  /// counts over `[loCount, hiCount]`.
  Float32List updateFromCounts({
    required Uint16List counts,
    required int loCount,
    required int hiCount,
  }) {
    final Float64List binCounts = Float64List(bins);
    final double span = math.max(1, hiCount - loCount).toDouble();
    final double scale = (bins - 1) / span;
    for (int i = 0; i < counts.length; i++) {
      final int b = ((counts[i] - loCount) * scale).round().clamp(0, bins - 1);
      binCounts[b] += 1;
    }
    return _updateCurve(binCounts, counts.length, maxHeBlend);
  }

  Float32List _updateCurve(
    Float64List binCounts,
    int totalValid,
    double heBlend,
  ) {
    final Float32List instant = Float32List(bins);
    if (totalValid <= 0) {
      for (int i = 0; i < bins; i++) {
        instant[i] = i / (bins - 1);
      }
      return _smooth(instant);
    }

    final double plateau = math.max(1.0, plateauFactor * totalValid / bins);
    final Float64List cdf = Float64List(bins);
    double acc = 0;
    for (int i = 0; i < bins; i++) {
      final double clipped = math.min(binCounts[i], plateau);
      acc += clipped;
      cdf[i] = acc;
    }

    final double totalClipped = acc;
    final double blend = heBlend.clamp(0.0, maxHeBlend);
    final double linWeight = 1.0 - blend;

    // Anchor CDF so cdfNorm[0] starts at 0 when bin 0 has mass, keeping
    // the full [0, 1] output range well utilised.
    final double first = cdf[0];
    final double denom = totalClipped - first;
    for (int i = 0; i < bins; i++) {
      final double lin = i / (bins - 1);
      final double eq = denom > 0 ? (cdf[i] - first) / denom : lin;
      instant[i] = (blend * eq + linWeight * lin).clamp(0.0, 1.0);
    }
    instant[0] = 0.0;
    instant[bins - 1] = 1.0;

    return _smooth(instant);
  }

  Float32List _smooth(Float32List instant) {
    final Float32List? prev = _emaCurve;
    if (prev == null || prev.length != bins) {
      _emaCurve = Float32List.fromList(instant);
      return _emaCurve!;
    }
    final double a = emaAlpha.clamp(0.01, 1.0);
    final double inv = 1.0 - a;
    for (int i = 0; i < bins; i++) {
      prev[i] = (inv * prev[i] + a * instant[i]).clamp(0.0, 1.0);
    }
    prev[0] = 0.0;
    prev[bins - 1] = 1.0;
    return prev;
  }

  /// Evaluates a [bins]-entry curve at normalised position [t] in `[0.0, 1.0]`
  /// using linear interpolation for smooth 16-bit output.
  static double evaluateCurve(Float32List curve, double t) {
    final int last = curve.length - 1;
    if (last <= 0) return t.clamp(0.0, 1.0);
    final double pos = t.clamp(0.0, 1.0) * last;
    final int i0 = pos.floor().clamp(0, last);
    final int i1 = math.min(i0 + 1, last);
    final double frac = pos - i0;
    return curve[i0] + (curve[i1] - curve[i0]) * frac;
  }
}
