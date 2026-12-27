// Scalar-domain thermal enhancement utilities:
//   - Enhancement mode & persistent configuration (Off / V1 / V2)
//   - 16-bit RGBA8888 scalar packing
//   - Plateau Histogram Equalization (Plateau HE) for cold-sky suppression
//   - O(N) temperature-domain Self-Guided Filter DDE with NETD soft noise gate
//
// Pure Dart so it can be unit-tested and benchmarked without a GPU or camera.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

import '../t2s/temperature_model.dart';

/// Spatial enhancement mode for thermal preview, photo and video output.
enum EnhanceMode {
  /// Native bilinear upscaling on CPU-palettised RGBA image.
  off,

  /// V1: scalar-domain Clamped Catmull-Rom 4x4 + RCAS sharpening.
  v1,

  /// V2 (recommended): temperature-domain Self-Guided DDE + single-pass
  /// 12-tap SGSR edge-directed upscaling + RCAS sharpening.
  v2,

  /// Warm-target DDE with clamped cubic upscaling.
  bird,
  ai,
}

/// Default enhancement parameters tuned for birding / wildlife viewing on
/// modded 10mm InfiRay T2 (~48–60 mK NETD).
const EnhanceMode kDefaultEnhanceMode = EnhanceMode.v2;
const bool kDefaultEnhanceEnabled = true;
const double kDefaultEnhanceStrength = 0.5;
const double kDefaultDdeStrength = 0.6;
const bool kDefaultPlateauHeEnabled = false;

/// Default sensor noise floor (NETD, in °C) for soft DDE noise gating.
const double kDefaultDdeNoiseSigmaC = 0.06;

/// Persistent user configuration for scalar-domain enhancement, DDE and Plateau HE.
class ThermalEnhanceConfig {
  const ThermalEnhanceConfig({
    this.enhanceMode = kDefaultEnhanceMode,
    this.enhanceStrength = kDefaultEnhanceStrength,
    this.ddeStrength = kDefaultDdeStrength,
    this.plateauHe = kDefaultPlateauHeEnabled,
  });

  static const String keyEnhanceMode = 'enhanceMode';
  static const String keyEnhanceEnabled = 'enhanceEnabled';
  static const String keyEnhanceStrength = 'enhanceStrength';
  static const String keyDdeStrength = 'ddeStrength';
  static const String keyPlateauHe = 'plateauHe';

  final EnhanceMode enhanceMode;
  final double enhanceStrength;
  final double ddeStrength;
  final bool plateauHe;

  /// Backwards-compatible boolean view (`true` for V1 or V2).
  bool get enhanceEnabled => enhanceMode != EnhanceMode.off;

  ThermalEnhanceConfig copyWith({
    EnhanceMode? enhanceMode,
    bool? enhanceEnabled,
    double? enhanceStrength,
    double? ddeStrength,
    bool? plateauHe,
  }) {
    EnhanceMode nextMode = enhanceMode ?? this.enhanceMode;
    if (enhanceMode == null && enhanceEnabled != null) {
      if (!enhanceEnabled) {
        nextMode = EnhanceMode.off;
      } else if (nextMode == EnhanceMode.off) {
        nextMode = kDefaultEnhanceMode;
      }
    }
    return ThermalEnhanceConfig(
      enhanceMode: nextMode,
      enhanceStrength: (enhanceStrength ?? this.enhanceStrength).clamp(
        0.0,
        1.0,
      ),
      ddeStrength: (ddeStrength ?? this.ddeStrength).clamp(0.0, 1.0),
      plateauHe: plateauHe ?? this.plateauHe,
    );
  }

  /// Parses [EnhanceMode] from its persisted name, returning `null` if unknown.
  static EnhanceMode? parseMode(String? name) {
    if (name == null) return null;
    switch (name.trim().toLowerCase()) {
      case 'off':
        return EnhanceMode.off;
      case 'v1':
        return EnhanceMode.v1;
      case 'ai':
        return EnhanceMode.ai;
      case 'mfsr':
        return kDefaultEnhanceMode;
      case 'bird':
        return EnhanceMode.bird;
      case 'v2':
        return EnhanceMode.v2;
      default:
        return null;
    }
  }

  /// Loads enhancement settings from [prefs], smoothly migrating legacy V1
  /// preferences (`enhanceEnabled` bool without `enhanceMode`).
  static ThermalEnhanceConfig fromPrefs(SharedPreferences prefs) {
    final EnhanceMode? storedMode = parseMode(prefs.getString(keyEnhanceMode));
    final EnhanceMode mode;
    if (storedMode != null) {
      mode = storedMode;
    } else {
      final bool? legacyEnabled = prefs.getBool(keyEnhanceEnabled);
      mode = legacyEnabled == false ? EnhanceMode.off : kDefaultEnhanceMode;
    }
    return ThermalEnhanceConfig(
      enhanceMode: mode,
      enhanceStrength:
          (prefs.getDouble(keyEnhanceStrength) ?? kDefaultEnhanceStrength)
              .clamp(0.0, 1.0),
      ddeStrength: (prefs.getDouble(keyDdeStrength) ?? kDefaultDdeStrength)
          .clamp(0.0, 1.0),
      plateauHe: prefs.getBool(keyPlateauHe) ?? kDefaultPlateauHeEnabled,
    );
  }

  Future<void> saveToPrefs(SharedPreferences prefs) async {
    await prefs.setString(keyEnhanceMode, enhanceMode.name);
    await prefs.setBool(keyEnhanceEnabled, enhanceEnabled);
    await prefs.setDouble(keyEnhanceStrength, enhanceStrength.clamp(0.0, 1.0));
    await prefs.setDouble(keyDdeStrength, ddeStrength.clamp(0.0, 1.0));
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
/// Floors occupied bins to protect sparse targets and caps each bin at `plateauFactor * total / bins` so a large
/// uniform background (such as cold sky when looking up into tree canopies)
/// consumes only a small slice of the colour scale, leaving the remaining
/// dynamic range for branches and wildlife.
///
/// Mixes up to [maxHeBlend] (50%) equalised CDF with (1 - blend) (50%+) linear
/// ramp so the mapping remains strictly monotonically increasing and preserves
/// "warmer = higher" physical intuition.
class PlateauEqualizer {
  PlateauEqualizer({
    this.bins = 256,
    this.plateauFactor = 2.5,
    this.lowerPlateauFactor = 0.30,
    this.maxHeBlend = 0.50,
    this.emaAlpha = 0.20,
  });

  final int bins;
  final double plateauFactor;
  final double lowerPlateauFactor;
  final double maxHeBlend;
  final double emaAlpha;

  Float32List? _emaCurve;
  double _prevLo = 0, _prevHi = 1;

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
    Float32List? information,
    double? dt,
    bool headroom = false,
  }) {
    final info = Float64List(bins);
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
      if (information != null) info[b] += information[c];
      totalValid += n;
    }

    final double heBlend = minSpan <= 0
        ? maxHeBlend
        : maxHeBlend * (rawSpan / minSpan).clamp(0.0, 1.0);
    final curve = _updateCurve(
      binCounts,
      totalValid,
      heBlend,
      loTemp,
      hiTemp,
      dt,
      information == null ? null : info,
    );
    if (headroom) {
      for (int i = 0; i < bins; i++) {
        curve[i] = .02 + .92 * curve[i];
      }
    }
    return curve;
  }

  /// Updates and returns the smoothed [bins]-entry tone curve from raw/corrected
  /// counts over `[loCount, hiCount]`.
  Float32List updateFromCounts({
    required Uint16List counts,
    required int loCount,
    required int hiCount,
    double? dt,
    double minSpan = 0,
    double? rawSpan,
    Uint32List? histogram,
  }) {
    final Float64List binCounts = Float64List(bins);
    final double span = math.max(1, hiCount - loCount).toDouble();
    final double scale = (bins - 1) / span;
    int total = 0;
    for (int i = 0; i < (histogram?.length ?? counts.length); i++) {
      final n = histogram?[i] ?? 1;
      if (n == 0) continue;
      total += n;
      final int b = (((histogram == null ? counts[i] : i) - loCount) * scale)
          .round()
          .clamp(0, bins - 1);
      binCounts[b] += n;
    }
    final blend = minSpan > 0
        ? maxHeBlend * ((rawSpan ?? span) / minSpan).clamp(0.0, 1.0)
        : maxHeBlend;
    return _updateCurve(
      binCounts,
      total,
      blend,
      loCount.toDouble(),
      hiCount.toDouble(),
      dt,
      null,
    );
  }

  Float32List _updateCurve(
    Float64List binCounts,
    int totalValid,
    double heBlend,
    double lo,
    double hi,
    double? dt,
    Float64List? info,
  ) {
    final Float32List instant = Float32List(bins);
    if (totalValid <= 0) {
      for (int i = 0; i < bins; i++) {
        instant[i] = i / (bins - 1);
      }
      return _smooth(instant, lo, hi, dt);
    }

    final double plateau = math.max(1.0, plateauFactor * totalValid / bins);
    final floor = (lowerPlateauFactor * totalValid / bins).clamp(0.0, plateau);
    final Float64List cdf = Float64List(bins);
    double acc = 0;
    for (int i = 0; i < bins; i++) {
      if (binCounts[i] > 0) {
        // Weight after clipping so large flat bins cannot regain full mass.
        final w = info == null ? 1.0 : (info[i] / binCounts[i]).clamp(.1, 1.0);
        acc += binCounts[i].clamp(floor, plateau) * w;
      }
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

    return _smooth(instant, lo, hi, dt);
  }

  void _limit(Float32List instant, double step) {
    // Limit local slope and redistribute clipped contrast linearly. Preserve
    // both resampled endpoints instead of forcing clipped tails to 0 and 1.
    final start = instant.first, end = instant.last;
    final span = end - start;
    double previous = start, acc = start;
    for (int i = 1; i < bins; i++) {
      final value = instant[i];
      acc += (value - previous).clamp(0.0, 4 * step);
      previous = value;
      instant[i] = acc;
    }
    final residual = end - acc;
    for (int i = 1; i < bins; i++) {
      final x = i * step;
      instant[i] =
          .999 * (instant[i] + residual * x) + .001 * (start + span * x);
    }
  }

  Float32List _smooth(Float32List instant, double lo, double hi, double? dt) {
    final prev = _emaCurve;
    final a = dt == null
        ? emaAlpha.clamp(.01, 1.0)
        : 1 - math.exp(-math.max(0, dt) / .18);
    final step = 1 / (bins - 1);
    _limit(instant, step);
    if (prev != null && _prevHi > _prevLo) {
      for (int i = 0; i < bins; i++) {
        final t = lo + (hi - lo) * i * step;
        final old = evaluateCurve(prev, (t - _prevLo) / (_prevHi - _prevLo));
        instant[i] = old + a * (instant[i] - old);
      }
    }
    if (prev != null && hi - lo > _prevHi - _prevLo) {
      for (int i = 1; i < bins; i++) {
        if (instant[i] - instant[i - 1] > 5 * step) {
          _limit(instant, step);
          break;
        }
      }
    }
    _prevLo = lo;
    _prevHi = hi;
    _emaCurve = Float32List.fromList(instant);
    return instant;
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

/// Fast, strictly monotonic rational Padé approximation of `tanh(x)` accurate
/// to `< 5e-4` over `[-3.2, 3.2]` without calling `math.exp`.
double _fastTanh(double x) {
  if (x >= 3.2) return 1.0;
  if (x <= -3.2) return -1.0;
  final double x2 = x * x;
  final double x4 = x2 * x2;
  final double num = x * (945.0 + 105.0 * x2 + x4);
  final double den = 945.0 + 420.0 * x2 + 15.0 * x4;
  return (num / den).clamp(-1.0, 1.0);
}

/// O(N) temperature-domain Self-Guided Filter Digital Detail Enhancement (DDE)
/// with NETD soft noise gating and `tanh` overshoot limiting.
///
/// Splits the 256×192 temperature field `T` into an edge-preserving base `B`
/// and local detail `d = T - B` using a separable sliding-window box filter
/// (He et al. 2013, inspired by `rotorB/dynamic_contrast.py`):
///   - Across large thermal step edges (e.g. warm bird vs cold sky, `var >> eps`),
///     `B` tracks `T` so `d -> 0`, preventing ringing halos.
///   - On subtle structures (0.15–1.5 °C twigs, feathers, foliage), `d` captures
///     the physical temperature detail, passes the NETD soft gate
///     `d² / (d² + σ_n²)` (`σ_n = 0.06 °C`), is bounded via `tanh`, and is
///     recombined with the tone-mapped base (working seamlessly with Plateau HE).
///   - In uniform/flat regions (`|d| <= σ_n`), `B` suppresses sensor noise and
///     the soft gate attenuates `d`, so flat-area noise is not amplified.
///
/// Reuses internal scratch buffers for zero per-frame heap allocations on
/// fixed-size frames and never modifies the caller's raw/processed count arrays.
class GuidedDdeFilter {
  GuidedDdeFilter({
    this.radius = 4,
    this.edgeSigmaC = 0.9,
    this.noiseSigmaC = kDefaultDdeNoiseSigmaC,
    this.detailScaleC = 0.65,
    this.maxDetailBoost = 0.30,
  });

  /// Box-filter half-width in sensor pixels (`radius = 4` -> 9×9 window).
  final int radius;

  /// Edge-preserving temperature scale in °C (`eps = edgeSigmaC²`).
  final double edgeSigmaC;

  /// Sensor NETD noise floor in °C for soft gate `d² / (d² + σ_n²)`.
  final double noiseSigmaC;

  /// Saturation temperature scale in °C for `tanh(d_gated / detailScaleC)`.
  final double detailScaleC;

  /// Maximum normalised scalar boost at `ddeStrength = 1.0`.
  final double maxDetailBoost;

  int _cap = 0;
  Float32List _centered = Float32List(0);
  Float32List _sq = Float32List(0);
  Float32List _tmp1 = Float32List(0);
  Float32List _tmp2 = Float32List(0);
  Float32List _meanI = Float32List(0);
  Float32List _meanII = Float32List(0);
  Float32List _a = Float32List(0);
  Float32List _b = Float32List(0);
  Float32List _meanA = Float32List(0);
  Float32List _meanB = Float32List(0);
  Float32List _base = Float32List(0);
  Float32List _detail = Float32List(0);

  void _ensureCapacity(int n) {
    if (_cap >= n) return;
    _cap = n;
    _centered = Float32List(n);
    _sq = Float32List(n);
    _tmp1 = Float32List(n);
    _tmp2 = Float32List(n);
    _meanI = Float32List(n);
    _meanII = Float32List(n);
    _a = Float32List(n);
    _b = Float32List(n);
    _meanA = Float32List(n);
    _meanB = Float32List(n);
    _base = Float32List(n);
    _detail = Float32List(n);
  }

  /// Decomposes [temps] (`width * height` °C values, NaNs allowed) into
  /// edge-preserving base (`outBase`) and detail (`outDetail = T - B`).
  ///
  /// Returns `(base, detail)` views backed by internal scratch buffers (valid
  /// until the next call on this instance).
  (Float32List base, Float32List detail) decompose(
    Float32List temps,
    int width,
    int height,
  ) {
    _decompose(temps, width, height, radius, edgeSigmaC);
    return (_base, _detail);
  }

  void _decompose(
    Float32List temps,
    int width,
    int height,
    int radius,
    double edgeSigmaC,
  ) {
    final int n = width * height;
    _ensureCapacity(n);

    // Compute mean of valid pixels to centre temperatures before squaring,
    // avoiding float32 catastrophic cancellation in Var(I) = E[I²] - E[I]².
    double sumValid = 0.0;
    int countValid = 0;
    for (int i = 0; i < n; i++) {
      final double v = temps[i];
      if (!v.isNaN) {
        sumValid += v;
        countValid++;
      }
    }
    final double frameMean = countValid > 0 ? sumValid / countValid : 0.0;

    final Float32List centered = _centered;
    final Float32List sq = _sq;
    for (int i = 0; i < n; i++) {
      final double v = temps[i];
      final double c = v.isNaN ? 0.0 : v - frameMean;
      centered[i] = c;
      sq[i] = c * c;
    }

    // Reuse the output buffers until reconstruction. Both passes share
    // the same support and must divide by the valid fraction of the box.
    final masked = countValid != n;
    if (masked) {
      for (int i = 0; i < n; i++) {
        _base[i] = temps[i].isNaN ? 0 : 1;
      }
      _boxFilterPair(
        _base,
        _base,
        _tmp1,
        _tmp2,
        _detail,
        _base,
        width,
        height,
        radius,
      );
    }

    // Pass 1: fused separable box filter of I and I².
    _boxFilterPair(
      centered,
      sq,
      _tmp1,
      _tmp2,
      _meanI,
      _meanII,
      width,
      height,
      radius,
    );

    final double eps = math.max(1e-6, edgeSigmaC * edgeSigmaC);
    final Float32List meanI = _meanI;
    final Float32List meanII = _meanII;
    final Float32List a = _a;
    final Float32List b = _b;
    for (int i = 0; i < n; i++) {
      if (masked && temps[i].isNaN) {
        a[i] = b[i] = 0;
        continue;
      }
      final weight = masked ? 1.0 / _detail[i] : 1.0;
      final double mi = meanI[i] * weight;
      final double variance = math.max(0.0, meanII[i] * weight - mi * mi);
      final double ai = variance / (variance + eps);
      a[i] = ai;
      b[i] = (1.0 - ai) * mi;
    }

    // Pass 2: fused separable box filter of linear coefficients a and b.
    _boxFilterPair(a, b, _tmp1, _tmp2, _meanA, _meanB, width, height, radius);

    final Float32List meanA = _meanA;
    final Float32List meanB = _meanB;
    final Float32List base = _base;
    final Float32List detail = _detail;
    for (int i = 0; i < n; i++) {
      final double v = temps[i];
      if (v.isNaN) {
        base[i] = double.nan;
        detail[i] = 0.0;
      } else {
        final double bi =
            (meanA[i] * centered[i] + meanB[i]) / (masked ? detail[i] : 1.0) +
            frameMean;
        base[i] = bi;
        detail[i] = v - bi;
      }
    }
  }

  /// Boost only positive residuals above the warm background. The input
  /// remains read-only. Scratch storage is reused after the first frame.
  void enhanceBirdToNormalized({
    required Float32List temps,
    required int width,
    required int height,
    required double loTemp,
    required double hiTemp,
    required double strength,
    double? warmRefTemp,
    required Float32List outNormalized,
    Float32List? toneCurve,
    Float32List? noise,
    int radius = 5,
    double edgeSigmaC = 1.4,
    double detailScaleC = 0.85,
    double maxDetailBoost = 0.28,
  }) {
    final s = strength.clamp(0.0, 1.0);
    if (s == 0) {
      enhanceToNormalized(
        temps: temps,
        width: width,
        height: height,
        loTemp: loTemp,
        hiTemp: hiTemp,
        strength: 0,
        toneCurve: toneCurve,
        outNormalized: outNormalized,
      );
      return;
    }
    _decompose(temps, width, height, radius, edgeSigmaC);
    final invSpan = 1.0 / math.max(hiTemp - loTemp, .5);
    // A wider masked box estimates the local canopy independently of hot roofs.
    for (int i = 0; i < width * height; i++) {
      _centered[i] = temps[i].isFinite ? temps[i] : 0;
      _sq[i] = temps[i].isFinite ? 1 : 0;
    }
    _boxFilterPair(
      _centered,
      _sq,
      _tmp1,
      _tmp2,
      _meanI,
      _meanII,
      width,
      height,
      14,
    );
    final mix = math.min(1.0, s * 5);
    for (int i = 0; i < width * height; i++) {
      final v = temps[i];
      if (!v.isFinite) {
        outNormalized[i] = double.nan;
        continue;
      }
      var orig = ((v - loTemp) * invSpan).clamp(0.0, 1.0);
      var base = ((_base[i] - loTemp) * invSpan).clamp(0.0, 1.0);
      if (toneCurve != null) {
        orig = PlateauEqualizer.evaluateCurve(toneCurve, orig);
        base = PlateauEqualizer.evaluateCurve(toneCurve, base);
      }
      final sigma = noise?[i] ?? noiseSigmaC;
      final sigma2 = sigma * sigma;
      final local = _meanI[i] / math.max(1e-8, _meanII[i]);
      // At a sky/silhouette boundary the cold side is not canopy background.
      // Fade out the extra detail for already high-contrast silhouettes.
      final silhouette = ((v - local - 8) / 6).clamp(0.0, 1.0);
      final reference = warmRefTemp ?? local;
      final d = _detail[i];
      final gate = 1.0 - mix * sigma2 / math.max(1e-12, d * d + sigma2);
      var value = base + gate * (orig - base);
      final excess = d - 2 * sigma;
      if (excess > 0 && v > reference + .3) {
        final x = ((v - reference - .3) / 1.5).clamp(0.0, 1.0);
        final warm = x * x * (3 - 2 * x);
        final e2 = excess * excess;
        final gated = excess * e2 / (e2 + sigma2);
        // tanh with a non-positive exponent, even for very hot outliers.
        final exp = math.exp(-2 * gated / detailScaleC);
        final boost =
            (1 - silhouette) *
            s *
            maxDetailBoost *
            warm *
            (1 - exp) /
            (1 + exp);
        value += toneCurve == null
            ? boost
            : boost * (1 - value) / (1 - value + boost + 1e-9);
      }
      outNormalized[i] = value.clamp(0.0, 1.0);
    }
  }

  /// Applies temperature-domain Self-Guided DDE on [temps] and writes the
  /// resulting normalised display scalars in `[0.0, 1.0]` (or `NaN` for invalid
  /// pixels) into [outNormalized] (length `>= width * height`).
  ///
  /// Works seamlessly with linear `[loTemp, hiTemp]` mapping and optional
  /// Plateau HE [toneCurve]. When [strength] <= `0.001`, bypasses the filter
  /// and outputs the direct tone-mapped scalar at zero filtering cost.
  void enhanceToNormalized({
    required Float32List temps,
    required int width,
    required int height,
    required double loTemp,
    required double hiTemp,
    required double strength,
    Float32List? toneCurve,
    Float32List? noise,
    required Float32List outNormalized,
  }) {
    final int n = width * height;
    final double span = math.max(hiTemp - loTemp, 0.5);
    final double invSpan = 1.0 / span;
    final double s = strength.clamp(0.0, 1.0);

    if (s <= 0.001) {
      if (toneCurve == null) {
        for (int i = 0; i < n; i++) {
          final double v = temps[i];
          if (v.isNaN) {
            outNormalized[i] = double.nan;
          } else {
            double norm = (v - loTemp) * invSpan;
            if (norm < 0.0) {
              norm = 0.0;
            } else if (norm > 1.0) {
              norm = 1.0;
            }
            outNormalized[i] = norm;
          }
        }
      } else {
        final int last = toneCurve.length - 1;
        for (int i = 0; i < n; i++) {
          final double v = temps[i];
          if (v.isNaN) {
            outNormalized[i] = double.nan;
          } else {
            double norm = (v - loTemp) * invSpan;
            if (norm < 0.0) {
              norm = 0.0;
            } else if (norm > 1.0) {
              norm = 1.0;
            }
            final double pos = norm * last;
            final int i0 = pos.toInt();
            final int i1 = i0 < last ? i0 + 1 : last;
            outNormalized[i] =
                toneCurve[i0] + (toneCurve[i1] - toneCurve[i0]) * (pos - i0);
          }
        }
      }
      return;
    }

    final (Float32List base, Float32List detail) = decompose(
      temps,
      width,
      height,
    );

    // Soft deadzone at 1.5 * NETD (0.09 °C) on the additive boost term keeps
    // ~93% of flat-region sensor noise at zero boost regardless of scene span,
    // while giving full C¹-smooth boost to real thermal edges (>= 0.2 °C).

    final double invDetailScale = 1.0 / math.max(1e-4, detailScaleC);
    final double boostAmp = maxDetailBoost * s;
    // Smoothly fade in base denoising from strength 0.0 -> 0.2 so low slider
    // positions transition continuously from the unfiltered signal.
    final double denoiseMix = (s * 5.0).clamp(0.0, 1.0);
    final int curveLast = toneCurve != null ? toneCurve.length - 1 : 0;

    for (int i = 0; i < n; i++) {
      final double v = temps[i];
      if (v.isNaN) {
        outNormalized[i] = double.nan;
        continue;
      }

      double origNorm = (v - loTemp) * invSpan;
      if (origNorm < 0.0) {
        origNorm = 0.0;
      } else if (origNorm > 1.0) {
        origNorm = 1.0;
      }
      double baseNorm = (base[i] - loTemp) * invSpan;
      if (baseNorm < 0.0) {
        baseNorm = 0.0;
      } else if (baseNorm > 1.0) {
        baseNorm = 1.0;
      }
      if (toneCurve != null && curveLast > 0) {
        final double po = origNorm * curveLast;
        final int o0 = po.toInt();
        final int o1 = o0 < curveLast ? o0 + 1 : curveLast;
        origNorm = toneCurve[o0] + (toneCurve[o1] - toneCurve[o0]) * (po - o0);

        final double pb = baseNorm * curveLast;
        final int b0 = pb.toInt();
        final int b1 = b0 < curveLast ? b0 + 1 : curveLast;
        baseNorm = toneCurve[b0] + (toneCurve[b1] - toneCurve[b0]) * (pb - b0);
      }

      final sigma = noise?[i] ?? noiseSigmaC;
      final sigma2 = math.max(1e-8, sigma * sigma);
      final boostDeadzone = 1.5 * sigma;
      final double d = detail[i];
      final double d2 = d * d;
      // Soft NETD noise gate: suppresses |d| <= sigma_n while preserving
      // real thermal edges (|d| >= 2.5 * sigma_n -> gate >= 0.86).
      final double gate = d2 / (d2 + sigma2);

      // Denoised base+detail reconstruction: flat sensor noise is filtered out
      // via baseNorm + gated residual, while real edges keep full fidelity.
      final double effGate = 1.0 - denoiseMix * (1.0 - gate);
      final double denoisedNorm = baseNorm + effGate * (origNorm - baseNorm);

      // Bounded tanh detail boost only above the NETD deadzone.
      final double absD = d < 0.0 ? -d : d;
      double boost = 0.0;
      if (absD > boostDeadzone) {
        final double excess = absD - boostDeadzone;
        final double excess2 = excess * excess;
        final double excessGate = excess2 / (excess2 + sigma2);
        final double signedGated = (d < 0.0 ? -excess : excess) * excessGate;
        boost = boostAmp * _fastTanh(signedGated * invDetailScale);
      }
      if (toneCurve != null) {
        final room = boost > 0 ? 1 - denoisedNorm : denoisedNorm;
        boost *= room / (room + boost.abs() + 1e-9);
      }
      double out = denoisedNorm + boost;
      if (out < 0.0) {
        out = 0.0;
      } else if (out > 1.0) {
        out = 1.0;
      }
      outNormalized[i] = out;
    }
  }

  /// Fused O(N) separable sliding-window box filter over two co-located arrays
  /// (`in1`, `in2`) with edge-clamp boundary handling and double-precision
  /// running accumulators to eliminate drift.
  static void _boxFilterPair(
    Float32List in1,
    Float32List in2,
    Float32List tmp1,
    Float32List tmp2,
    Float32List out1,
    Float32List out2,
    int width,
    int height,
    int radius,
  ) {
    final int r = math.max(1, radius);
    final double invWin = 1.0 / (2 * r + 1);
    final int wMinus1 = width - 1;
    final int hMinus1 = height - 1;

    // Horizontal pass (split left-border / branchless interior / right-border).
    final int midEndX = width - r;
    for (int y = 0; y < height; y++) {
      final int row = y * width;
      final double first1 = in1[row];
      final double first2 = in2[row];
      double s1 = first1 * (r + 1);
      double s2 = first2 * (r + 1);
      for (int dx = 1; dx <= r; dx++) {
        final int idx = row + (dx < width ? dx : wMinus1);
        s1 += in1[idx];
        s2 += in2[idx];
      }
      tmp1[row] = s1 * invWin;
      tmp2[row] = s2 * invWin;

      if (midEndX > r + 1) {
        final double last1 = in1[row + wMinus1];
        final double last2 = in2[row + wMinus1];
        for (int x = 1; x <= r; x++) {
          s1 += in1[row + x + r] - first1;
          s2 += in2[row + x + r] - first2;
          tmp1[row + x] = s1 * invWin;
          tmp2[row + x] = s2 * invWin;
        }
        for (int x = r + 1; x < midEndX; x++) {
          final int addIdx = row + x + r;
          final int subIdx = row + x - r - 1;
          s1 += in1[addIdx] - in1[subIdx];
          s2 += in2[addIdx] - in2[subIdx];
          tmp1[row + x] = s1 * invWin;
          tmp2[row + x] = s2 * invWin;
        }
        for (int x = midEndX; x < width; x++) {
          final int subIdx = row + x - r - 1;
          s1 += last1 - in1[subIdx];
          s2 += last2 - in2[subIdx];
          tmp1[row + x] = s1 * invWin;
          tmp2[row + x] = s2 * invWin;
        }
      } else {
        for (int x = 1; x < width; x++) {
          final int addX = x + r;
          final int subX = x - r - 1;
          final int addIdx = row + (addX < width ? addX : wMinus1);
          final int subIdx = row + (subX > 0 ? subX : 0);
          s1 += in1[addIdx] - in1[subIdx];
          s2 += in2[addIdx] - in2[subIdx];
          tmp1[row + x] = s1 * invWin;
          tmp2[row + x] = s2 * invWin;
        }
      }
    }

    // Vertical pass (row-major scan using rolling column accumulators is
    // L1-cache-friendly on 256-wide rows).
    final int midEndY = height - r;
    for (int x = 0; x < width; x++) {
      final double first1 = tmp1[x];
      final double first2 = tmp2[x];
      double s1 = first1 * (r + 1);
      double s2 = first2 * (r + 1);
      for (int dy = 1; dy <= r; dy++) {
        final int idx = (dy < height ? dy : hMinus1) * width + x;
        s1 += tmp1[idx];
        s2 += tmp2[idx];
      }
      out1[x] = s1 * invWin;
      out2[x] = s2 * invWin;

      if (midEndY > r + 1) {
        final int lastRowOffset = hMinus1 * width + x;
        final double last1 = tmp1[lastRowOffset];
        final double last2 = tmp2[lastRowOffset];
        for (int y = 1; y <= r; y++) {
          final int addIdx = (y + r) * width + x;
          s1 += tmp1[addIdx] - first1;
          s2 += tmp2[addIdx] - first2;
          final int dst = y * width + x;
          out1[dst] = s1 * invWin;
          out2[dst] = s2 * invWin;
        }
        for (int y = r + 1; y < midEndY; y++) {
          final int addIdx = (y + r) * width + x;
          final int subIdx = (y - r - 1) * width + x;
          s1 += tmp1[addIdx] - tmp1[subIdx];
          s2 += tmp2[addIdx] - tmp2[subIdx];
          final int dst = y * width + x;
          out1[dst] = s1 * invWin;
          out2[dst] = s2 * invWin;
        }
        for (int y = midEndY; y < height; y++) {
          final int subIdx = (y - r - 1) * width + x;
          s1 += last1 - tmp1[subIdx];
          s2 += last2 - tmp2[subIdx];
          final int dst = y * width + x;
          out1[dst] = s1 * invWin;
          out2[dst] = s2 * invWin;
        }
      } else {
        for (int y = 1; y < height; y++) {
          final int addY = y + r;
          final int subY = y - r - 1;
          final int addIdx = (addY < height ? addY : hMinus1) * width + x;
          final int subIdx = (subY > 0 ? subY : 0) * width + x;
          s1 += tmp1[addIdx] - tmp1[subIdx];
          s2 += tmp2[addIdx] - tmp2[subIdx];
          final int dst = y * width + x;
          out1[dst] = s1 * invWin;
          out2[dst] = s2 * invWin;
        }
      }
    }
  }
}
