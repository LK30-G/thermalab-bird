import 'dart:math' as math;
import 'dart:typed_data';

/// DV-DP09 V1 preview only. All arguments are borrowed read-only. The returned
/// display buffer is valid until the next call. Never export it as RAW.
class T2ColdRecoverer {
  static const _w = 256, _h = 192, _n = _w * _h;
  // Keep the display within the viewer's existing 14-bit histogram.
  static const center = 8192;
  static const _terms = 15;

  final _beta = Float64List(_terms);
  final _poly = Float32List(_n);
  final _rows = Float32List(_h), _cols = Float32List(_w);
  final _pixel = Float32List(_n);
  final _visits = Uint8List(_n);
  int _steps = 0;
  int get calSteps => _steps;

  final _high = Uint16List(_n), _low = Uint16List(_n);
  final _dnr = Float32List(_n);
  bool _hasHigh = false, _pending = false, _hasDnr = false;

  // Per-frame workspace. The centred reference is only needed as a
  // difference, and motion is only needed for its two thresholds.
  final _diff = Float32List(_n), _rec = Float32List(_n);
  final _mask = Uint8List(_n);
  final _scratch = Float32List(_n);
  final _rowFit = Float32List(_h), _colFit = Float32List(_w);
  final _gram = Float64List(_terms * _terms);
  final _rhs = Float64List(_terms), _basis = Float64List(_terms);
  final _hist = Uint32List(65536);
  final _out = Uint16List(_n);

  void resetTemporal() {
    _hasHigh = _pending = _hasDnr = false;
  }

  void reset() {
    resetTemporal();
    _steps = 0;
    _beta.fillRange(0, _terms, 0);
    _poly.fillRange(0, _n, 0);
    _rows.fillRange(0, _h, 0);
    _cols.fillRange(0, _w, 0);
    _pixel.fillRange(0, _n, 0);
    _visits.fillRange(0, _n, 0);
  }

  Uint16List high(Uint16List raw) {
    if (_pending) {
      // _high still owns the high preceding _low. Finish the centred
      // update before replacing it, without waiting for a future frame.
      _calibrate(_low, raw);
      _pending = false;
    }
    _high.setAll(0, raw);
    _hasHigh = true;
    return _direct(raw);
  }

  /// No trustworthy phase (e.g. warming up or no high by the hold deadline).
  Uint16List unpaired(Uint16List raw) {
    resetTemporal();
    return _direct(raw);
  }

  Uint16List _direct(Uint16List raw) {
    for (int i = 0; i < _n; i++) {
      _rec[i] = raw[i].toDouble();
    }
    return _display();
  }

  Uint16List low(Uint16List raw, {Uint16List? previous}) {
    if (!_hasHigh) {
      // A falling edge can retrospectively identify a high below 8200.
      if (previous == null) return unpaired(raw);
      _high.setAll(0, previous);
      _hasHigh = true;
    }
    if (_steps == 0) _calibrate(raw, null);
    _low.setAll(0, raw);
    _pending = true;
    int n = 0;
    for (int i = 0; i < _n; i++) {
      final value =
          raw[i] + _poly[i] + _rows[i ~/ _w] + _cols[i % _w] + _pixel[i];
      _rec[i] = value;
      if (raw[i] > 25) _scratch[n++] = _high[i] - value;
    }
    // No usable DC estimate on a completely clipped frame.
    if (n == 0) return _direct(_high);
    final dc = _median(n);
    for (int i = 0; i < _n; i++) {
      double value = _rec[i] + dc;
      if (raw[i] < 28) {
        final weight = raw[i] / 28.0;
        final safe = _high[i] > value ? _minHigh(i) : _high[i];
        value += (1 - weight) * math.min(0.0, safe - value);
      }
      _rec[i] = value;
    }
    return _display();
  }

  int _minHigh(int i) {
    final x = i % _w;
    final left = x == 0 ? 0 : -1, right = x == _w - 1 ? 0 : 1;
    int result = _high[i];
    for (
      int j = math.max(i - _w, x);
      j <= math.min(i + _w, _n - _w + x);
      j += _w
    ) {
      for (int k = j + left; k <= j + right; k++) {
        result = math.min(result, _high[k]);
      }
    }
    return result;
  }

  void _calibrate(Uint16List low, Uint16List? next) {
    double dc = 0;
    if (next != null) {
      int n = 0;
      for (int i = 0; i < _n; i += 13) {
        _scratch[n++] = (next[i] - _high[i]).toDouble();
      }
      dc = _median(n);
    }
    int still = 0;
    for (int i = 0; i < _n; i++) {
      final delta = next == null ? 0.0 : next[i] - _high[i] - dc;
      final motion = delta.abs();
      _diff[i] = _high[i] + 0.5 * delta - low[i];
      // 0 clipped, 1 valid, 2 still, 3 still enough for pixel learning.
      final m = low[i] <= 25
          ? 0
          : motion < 25
          ? 3
          : motion < 35
          ? 2
          : 1;
      _mask[i] = m;
      if (m >= 2) still++;
    }
    final threshold = still < 1000 ? 1 : 2;
    if (!_fitPolynomial(threshold)) return;
    _steps++;
    final rate = math.max(0.05, 1.0 / _steps);
    for (int j = 0; j < _terms; j++) {
      _beta[j] += rate * (_rhs[j] - _beta[j]);
    }
    _evaluatePolynomial();
    int n = 0;
    for (int i = 0; i < _n; i++) {
      _diff[i] -= _poly[i];
      if (_mask[i] >= threshold) _scratch[n++] = _diff[i];
    }
    final residualDc = _median(n);
    for (int i = 0; i < _n; i++) {
      _diff[i] -= residualDc;
    }
    _colFit.fillRange(0, _w, 0);
    for (int pass = 0; pass < 2; pass++) {
      _fitLines(_rowFit, _colFit, _w, 1, threshold);
      _fitLines(_colFit, _rowFit, 1, _w, threshold);
    }
    final rcRate = math.max(0.06, 1.0 / _steps);
    _updateLines(_rows, _rowFit, rcRate);
    _updateLines(_cols, _colFit, rcRate);
    for (int i = 0; i < _n; i++) {
      if (_mask[i] != 3) continue;
      final target = _diff[i] - _rows[i ~/ _w] - _cols[i % _w];
      final count = math.min(20, _visits[i] + 1);
      _visits[i] = count;
      final innovation = (target - _pixel[i]).clamp(-22.0, 22.0);
      _pixel[i] = (_pixel[i] + innovation / count).clamp(-60.0, 60.0);
    }
  }

  void _fitLines(
    Float32List fit,
    Float32List other,
    int step,
    int stride,
    int threshold,
  ) {
    for (int line = 0; line < fit.length; line++) {
      int n = 0;
      for (int j = 0, i = line * step; j < other.length; j++, i += stride) {
        if (_mask[i] >= threshold) _scratch[n++] = _diff[i] - other[j];
      }
      fit[line] = n >= 20 ? _median(n) : 0;
    }
    _centerLines(fit);
  }

  void _updateLines(Float32List table, Float32List fit, double rate) {
    for (int i = 0; i < table.length; i++) {
      table[i] += rate * (fit[i] - table[i]);
    }
    _centerLines(table);
  }

  void _centerLines(Float32List lines) {
    _scratch.setRange(0, lines.length, lines);
    final mid = _median(lines.length);
    for (int i = 0; i < lines.length; i++) {
      lines[i] -= mid;
    }
  }

  // Lower triangle of A'A + I. Cholesky and both solves are in-place.
  bool _fitPolynomial(int threshold) {
    final a = _gram, b = _rhs, v = _basis;
    const m = _terms;
    a.fillRange(0, a.length, 0);
    b.fillRange(0, m, 0);
    for (int row = 0; row < _h; row += 4) {
      final y = 2 * row / (_h - 1) - 1, yy = y * y;
      for (int col = 0; col < _w; col += 4) {
        final i = row * _w + col;
        if (_mask[i] < threshold) continue;
        final x = 2 * col / (_w - 1) - 1, xx = x * x;
        v[0] = 1;
        v[1] = x;
        v[2] = y;
        v[3] = xx;
        v[4] = x * y;
        v[5] = yy;
        v[6] = xx * x;
        v[7] = xx * y;
        v[8] = x * yy;
        v[9] = yy * y;
        v[10] = xx * xx;
        v[11] = v[6] * y;
        v[12] = xx * yy;
        v[13] = x * v[9];
        v[14] = yy * yy;
        for (int j = 0; j < m; j++) {
          b[j] += v[j] * _diff[i];
          for (int k = 0; k <= j; k++) {
            a[j * m + k] += v[j] * v[k];
          }
        }
      }
    }
    if (a[0] == 0) return false;
    for (int j = 0; j < m; j++) {
      final base = j * m;
      a[base + j] += 1;
      for (int k = 0; k <= j; k++) {
        double sum = a[base + k];
        for (int l = 0; l < k; l++) {
          sum -= a[base + l] * a[k * m + l];
        }
        if (k == j) {
          a[base + j] = math.sqrt(sum);
          b[j] /= a[base + j];
        } else {
          a[base + k] = sum / a[k * m + k];
          b[j] -= a[base + k] * b[k];
        }
      }
    }
    for (int j = m - 1; j >= 0; j--) {
      for (int k = j + 1; k < m; k++) {
        b[j] -= a[k * m + j] * b[k];
      }
      b[j] /= a[j * m + j];
    }
    return true;
  }

  void _evaluatePolynomial() {
    final b = _beta;
    for (int row = 0; row < _h; row++) {
      final y = 2 * row / (_h - 1) - 1;
      final c0 = b[0] + y * (b[2] + y * (b[5] + y * (b[9] + y * b[14])));
      final c1 = b[1] + y * (b[4] + y * (b[8] + y * b[13]));
      final c2 = b[3] + y * (b[7] + y * b[12]);
      final c3 = b[6] + y * b[11];
      for (int col = 0; col < _w; col++) {
        final x = 2 * col / (_w - 1) - 1;
        _poly[row * _w + col] = c0 + x * (c1 + x * (c2 + x * (c3 + x * b[10])));
      }
    }
  }

  // Quickselect on workspace only. For even n the other middle value
  // is the largest element in the lower partition.
  double _median(int n) {
    final a = _scratch;
    final mid = n ~/ 2;
    int lo = 0, hi = n - 1;
    while (lo < hi) {
      final pivot = a[(lo + hi) ~/ 2];
      int i = lo, j = hi;
      while (i <= j) {
        while (a[i] < pivot) {
          i++;
        }
        while (a[j] > pivot) {
          j--;
        }
        if (i <= j) {
          final t = a[i];
          a[i++] = a[j];
          a[j--] = t;
        }
      }
      if (j >= mid) {
        hi = j;
      } else if (i <= mid) {
        lo = i;
      } else {
        break;
      }
    }
    if (n.isOdd) return a[mid];
    double lower = a[0];
    for (int i = 1; i < mid; i++) {
      if (a[i] > lower) lower = a[i];
    }
    return (lower + a[mid]) * 0.5;
  }

  // One count per bin in the original domain. Subtracting the same
  // frameDc from both percentiles leaves the NR span unchanged.
  int _percentile(int first, double q) {
    int rank = (_n * q).round();
    for (int i = first; i < _hist.length; i++) {
      rank -= _hist[i];
      if (rank < 0) return i - 16384;
    }
    return _hist.length - 1 - 16384;
  }

  Uint16List _display() {
    _hist.fillRange(0, _hist.length, 0);
    int first = _hist.length;
    for (int i = 0; i < _n; i++) {
      final bin = (_rec[i].round() + 16384).clamp(0, _hist.length - 1);
      _hist[bin]++;
      if (bin < first) first = bin;
    }
    final dc =
        (_percentile(first, .35) +
            _percentile(first, .50) +
            _percentile(first, .65) +
            _percentile(first, .80)) /
        4;
    if (_hasDnr) {
      final span = _percentile(first, .995) - _percentile(first, .02);
      final sigma = (.009 * span).clamp(7.5, 12.0);
      for (int i = 0; i < _n; i++) {
        _diff[i] = (_rec[i] - dc - _dnr[i]).abs();
      }
      // Separable 3x3 box with replicated borders. Read all differences
      // before updating the previous image in place.
      for (int row = 0; row < _n; row += _w) {
        for (int i = row; i < row + _w; i++) {
          _scratch[i] =
              _diff[math.max(i - 1, row)] +
              _diff[i] +
              _diff[math.min(i + 1, row + _w - 1)];
        }
      }
      for (int i = 0; i < _n; i++) {
        final sum =
            _scratch[i < _w ? i : i - _w] +
            _scratch[i] +
            _scratch[i >= _n - _w ? i : i + _w];
        final change = math.max(_diff[i], .1 * sum);
        final t = ((change - .9 * sigma) / (1.6 * sigma)).clamp(0.0, 1.0);
        final alpha = .28 + .72 * t * t * (3 - 2 * t);
        _dnr[i] += alpha * (_rec[i] - dc - _dnr[i]);
      }
    } else {
      for (int i = 0; i < _n; i++) {
        _dnr[i] = _rec[i] - dc;
      }
      _hasDnr = true;
    }
    for (int i = 0; i < _n; i++) {
      _out[i] = (_dnr[i] + center).round().clamp(0, 16383);
    }
    return _out;
  }
}
