import 'dart:math' as math;
import 'dart:typed_data';

class _Frame {
  final full = Float32List(256 * 192);
  final half = Float32List(128 * 96);
  final coarse = Float32List(64 * 48);

  void load(Float32List src) {
    full.setAll(0, src);
    _reduce(full, half, 256);
    _reduce(half, coarse, 128);
  }

  static void _reduce(Float32List src, Float32List dst, int stride) {
    for (int i = 0; i < dst.length; i++) {
      final p = 2 * i + (i ~/ (stride ~/ 2)) * stride;
      double sum = 0;
      int n = 0;
      for (int k = 0; k < 4; k++) {
        final v = src[p + k % 2 + (k ~/ 2) * stride];
        if (v.isFinite) {
          sum += v;
          n++;
        }
      }
      dst[i] = n == 0 ? double.nan : sum / n;
    }
  }
}

/// Four-frame temperature-domain reconstruction for the 256x192 sensor.
/// dx, dy map a current pixel to its location in the previous frame.
class MultiFrameThermalSr {
  final _ring = List.generate(4, (_) => _Frame());
  final _sum = Float32List(512 * 384), _weight = Float32List(512 * 384);
  int _head = 0, _count = 0;
  int accepted = 0;
  double dx = 0, dy = 0, mad = 0;
  double _x = 0, _y = 0, _mad = 0;
  int? _sequence;

  void reset() {
    _head = _count = accepted = 0;
    dx = dy = mad = 0;
    _sequence = null;
  }

  /// Null selects the single-frame path. Repaints must not grow the window.
  Float32List? push(Float32List src, {int? sequence}) {
    if (src.length != 256 * 192) throw ArgumentError('Expected 256x192');
    if (sequence != null && sequence == _sequence) {
      return accepted > 0 ? _sum : null;
    }
    _sequence = sequence;
    _head = (_head + 1) % 4;
    final now = _ring[_head]..load(src);
    accepted = 0;
    for (int age = 1; age <= _count; age++) {
      final old = _ring[(_head - age) % 4];
      final ok = _register(now, old);
      if (age == 1) {
        dx = _x;
        dy = _y;
        mad = _mad;
      }
      if (!ok) continue;
      if (accepted++ == 0) {
        _sum.fillRange(0, _sum.length, 0);
        _weight.fillRange(0, _weight.length, 0);
        _splat(src, src, 0, 0, 1);
      }
      _splat(old.full, src, -_x, -_y, const [1.0, .75, .55, .40][age]);
    }
    if (_count < 3) _count++;
    if (accepted == 0) return null;
    for (int p = 0; p < _sum.length; p++) {
      final x = p % 512, y = p ~/ 512;
      if (!src[(y ~/ 2) * 256 + x ~/ 2].isFinite) {
        _sum[p] = double.nan;
      } else if (_weight[p] >= .25) {
        _sum[p] /= _weight[p];
      } else {
        final v = _sample(
          src,
          256,
          (x * .5 - .25).clamp(0, 255),
          (y * .5 - .25).clamp(0, 191),
        );
        _sum[p] = v.isFinite ? v : src[(y ~/ 2) * 256 + x ~/ 2];
      }
    }
    return _sum;
  }

  static double _sample(Float32List a, int w, double x, double y) {
    final i = math.min(x.floor(), w - 2),
        j = math.min(y.floor(), a.length ~/ w - 2);
    final p = j * w + i;
    final u = x - i, v = y - j;
    return (a[p] * (1 - u) + a[p + 1] * u) * (1 - v) +
        (a[p + w] * (1 - u) + a[p + w + 1] * u) * v;
  }

  bool _register(_Frame now, _Frame old) {
    double best = double.infinity;
    _x = _y = 0;
    _mad = double.infinity;
    for (int j = -2; j <= 2; j++) {
      for (int i = -2; i <= 2; i++) {
        double sad = 0;
        int n = 0;
        for (int y = 2; y < 46; y++) {
          for (int x = 2; x < 62; x++) {
            final p = y * 64 + x;
            final d = now.coarse[p] - old.coarse[p + j * 64 + i];
            if (d.isFinite) {
              sad += d.abs();
              n++;
            }
          }
        }
        if (n >= 128 &&
            (sad / n < best || (sad / n == best && i == 0 && j == 0))) {
          best = sad / n;
          _x = i * 2.0;
          _y = j * 2.0;
        }
      }
    }
    if (!best.isFinite) return false;
    final a = now.half, b = old.half;
    // Inverse compositional LK: template derivatives stay in current coordinates.
    for (int pass = 0; pass < 3; pass++) {
      double xx = 0, xy = 0, yy = 0, xt = 0, yt = 0;
      int n = 0;
      for (int y = 12; y < 84; y++) {
        for (int x = 16; x < 112; x++) {
          final p = y * 128 + x;
          final gx = (a[p + 1] - a[p - 1]) * .5,
              gy = (a[p + 128] - a[p - 128]) * .5;
          final r = a[p] - _sample(b, 128, x + _x, y + _y);
          if (!(gx + gy + r).isFinite) continue;
          xx += gx * gx;
          xy += gx * gy;
          yy += gy * gy;
          xt += gx * r;
          yt += gy * r;
          n++;
        }
      }
      if (n < 128) return false;
      // Flat NETD noise carries no usable translation signal.
      if (xx + yy < n * .0016) {
        _x = _y = 0;
        break;
      }
      xx += .00001;
      yy += .00001;
      final det = xx * yy - xy * xy;
      _x += ((yy * xt - xy * yt) / det).clamp(-2, 2);
      _y += ((xx * yt - xy * xt) / det).clamp(-2, 2);
      if (_x.abs() > 5 || _y.abs() > 5) return false;
    }
    double residual = 0;
    int n = 0;
    for (int y = 12; y < 84; y++) {
      for (int x = 16; x < 112; x++) {
        final r = a[y * 128 + x] - _sample(b, 128, x + _x, y + _y);
        if (r.isFinite) {
          residual += r.abs();
          n++;
        }
      }
    }
    _mad = n == 0 ? double.infinity : residual / n;
    _x *= 2;
    _y *= 2;
    return _x * _x + _y * _y <= 6.25 && _mad <= .35;
  }

  void _splat(
    Float32List src,
    Float32List current,
    double sx,
    double sy,
    double time,
  ) {
    final ox = 2 * sx + .5, oy = 2 * sy + .5;
    final ix = ox.floor(), iy = oy.floor();
    for (int k = 0; k < 4; k++) {
      final i = ix + k % 2, j = iy + k ~/ 2;
      final u = i - ox, v = j - oy;
      final spatial = time * math.exp(-(u * u + v * v) / (2 * .65 * .65));
      for (int y = 0; y < 192; y++) {
        final hy = 2 * y + j;
        if (hy < 0 || hy >= 384) continue;
        for (int x = 0; x < 256; x++) {
          final hx = 2 * x + i;
          if (hx < 0 || hx >= 512) continue;
          final t = src[y * 256 + x];
          final delta = t - current[(hy ~/ 2) * 256 + hx ~/ 2];
          if (!delta.isFinite || delta.abs() > .85) continue;
          final weight = delta == 0
              ? spatial
              : spatial * math.exp(-delta * delta / (.35 * .35));
          final p = hy * 512 + hx;
          _sum[p] += weight * t;
          _weight[p] += weight;
        }
      }
    }
  }
}
