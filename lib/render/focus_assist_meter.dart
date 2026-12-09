import 'dart:typed_data';
import 'dart:ui';

class FocusAssistMeter {
  double score = 0;
  double peakScore = 0;

  double get ratio => peakScore > 0 ? score / peakScore : 0;

  void reset() {
    score = 0;
    peakScore = 0;
  }

  void update(Uint16List counts, int width, int height, Offset center) {
    if (width < 3 || height < 3 || counts.length < width * height) {
      score = 0;
      return;
    }

    final int left = ((center.dx - .25) * width).floor().clamp(1, width - 2);
    final int right = ((center.dx + .25) * width).ceil().clamp(1, width - 2);
    final int top = ((center.dy - .25) * height).floor().clamp(1, height - 2);
    final int bottom = ((center.dy + .25) * height).ceil().clamp(1, height - 2);
    int energy = 0;
    int samples = 0;
    for (int y = top; y <= bottom; y += 2) {
      for (int x = left; x <= right; x += 2) {
        final int i = y * width + x;
        final int nw = counts[i - width - 1];
        final int ne = counts[i - width + 1];
        final int sw = counts[i + width - 1];
        final int se = counts[i + width + 1];
        final int gx = ne - nw + 2 * (counts[i + 1] - counts[i - 1]) + se - sw;
        final int gy =
            sw - nw + 2 * (counts[i + width] - counts[i - width]) + se - ne;
        energy += gx * gx + gy * gy;
        samples++;
      }
    }
    score = energy / samples;
    if (score > peakScore) peakScore = score;
  }
}
