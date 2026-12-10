import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'geometry.dart';

class FocusAssistMeter {
  static const double noiseDeadzone = 20.0;
  static const double contrastFloor = 20.0;
  static const double emaAlpha = 0.35;
  static const int peakHoldFrames = 50;
  static const double peakDecay = 0.985;

  bool _hasScore = false;
  int _framesSincePeak = 0;
  double score = 0;
  double peakScore = 0;

  double get ratio => peakScore > 0 ? (score / peakScore).clamp(0.0, 1.0) : 0.0;

  void reset() {
    score = 0;
    peakScore = 0;
    _hasScore = false;
    _framesSincePeak = 0;
  }

  void update(
    Uint16List counts,
    int width,
    int height,
    Offset center, {
    double zoomFactor = 1.0,
  }) {
    if (width < 3 || height < 3 || counts.length < width * height) {
      score = 0;
      return;
    }

    final double cx = center.dx.clamp(0.0, 1.0);
    final double cy = center.dy.clamp(0.0, 1.0);
    final Rect crop = zoomCropRect(Offset(cx, cy), zoomFactor);
    final double halfW = math.max(crop.width * .175, 12.0 / width);
    final double halfH = math.max(crop.height * .175, 12.0 / height);
    final int left = ((cx - halfW) * width).floor().clamp(1, width - 2);
    final int right = ((cx + halfW) * width).ceil().clamp(1, width - 2);
    final int top = ((cy - halfH) * height).floor().clamp(1, height - 2);
    final int bottom = ((cy + halfH) * height).ceil().clamp(1, height - 2);
    final int base = counts[top * width + left];
    int sum = 0;
    int sumSquared = 0;
    double excessEnergy = 0;
    for (int y = top; y <= bottom; y++) {
      for (int x = left; x <= right; x++) {
        final int i = y * width + x;
        final int d = counts[i] - base;
        sum += d;
        sumSquared += d * d;
        final int nw = counts[i - width - 1];
        final int ne = counts[i - width + 1];
        final int sw = counts[i + width - 1];
        final int se = counts[i + width + 1];
        final int gx = ne - nw + 2 * (counts[i + 1] - counts[i - 1]) + se - sw;
        final int gy =
            sw - nw + 2 * (counts[i + width] - counts[i - width]) + se - ne;
        final double gradMag = math.sqrt(gx * gx + gy * gy);
        final double excess = math.max(0.0, gradMag - noiseDeadzone);
        excessEnergy += excess * excess;
      }
    }
    final int samples = (right - left + 1) * (bottom - top + 1);
    final double mean = sum / samples;
    final double roiStdDev = math.sqrt(
      math.max(0.0, sumSquared / samples - mean * mean),
    );
    final double rawScore =
        math.sqrt(excessEnergy / samples) / (roiStdDev + contrastFloor);
    score = _hasScore ? emaAlpha * rawScore + (1 - emaAlpha) * score : rawScore;
    _hasScore = true;

    if (score >= peakScore) {
      peakScore = score;
      _framesSincePeak = 0;
    } else if (++_framesSincePeak > peakHoldFrames) {
      peakScore = math.max(score, peakScore * peakDecay);
    }
  }
}
