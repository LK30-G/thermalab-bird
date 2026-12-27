import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';

typedef _Native = Void Function(Pointer<Float>, Int32, Int32, Pointer<Float>);
typedef _Run = void Function(Pointer<Float>, int, int, Pointer<Float>);

/// FSRCNN-small_x2 (Saafke/FSRCNN_Tensorflow, Apache-2.0).
/// The returned image is borrowed until the next run or dispose.
class ThermalAiSr {
  ThermalAiSr(this.w, this.h) {
    if (Platform.isAndroid) {
      _run = DynamicLibrary.open(
        'libfsrcnn_sr.so',
      ).lookupFunction<_Native, _Run>('fsrcnn_small_x2_run');
      _memory = calloc<Float>(5 * w * h);
      _input = _memory.asTypedList(w * h);
      _output = (_memory + w * h).asTypedList(4 * w * h);
    } else {
      _input = Float32List(w * h);
      _output = Float32List(4 * w * h);
    }
  }
  final int w, h;
  Pointer<Float> _memory = nullptr;
  _Run? _run;
  late final Float32List _input, _output;
  late final _scratch = Float32List(w * h);
  void dispose() {
    if (_memory != nullptr) calloc.free(_memory);
    _memory = nullptr;
  }

  Float32List run(Float32List src) {
    if (src.length != w * h) {
      throw ArgumentError('Unexpected AI input dimensions');
    }
    if (_run != null && _memory == nullptr) {
      throw StateError('Disposed AI buffer');
    }
    // Extend finite neighbours across the three-pixel receptive radius.
    var from = src;
    for (int pass = 0; pass < 3; pass++) {
      final to = pass == 1 ? _scratch : _input;
      var missing = false;
      for (int p = 0; p < src.length; p++) {
        if (from[p].isFinite) {
          to[p] = from[p];
          continue;
        }
        double sum = 0;
        int n = 0;
        for (int j = -1; j <= 1; j++) {
          for (int i = -1; i <= 1; i++) {
            final q = p + j * w + i;
            if (q < 0 ||
                q >= src.length ||
                p % w + i < 0 ||
                p % w + i >= w ||
                !from[q].isFinite) {
              continue;
            }
            sum += from[q];
            n++;
          }
        }
        to[p] = n > 0
            ? sum / n
            : pass == 2
            ? 0
            : double.nan;
        if (n == 0) missing = true;
      }
      if (!missing && pass == 0) break;
      from = to;
    }
    if (_run != null) {
      _run!(_memory, w, h, _memory + w * h);
    } else {
      _reference();
    }
    return _output;
  }

  // Host-only numerical reference using the same HWIO weights as CMake.
  late final _weights = File(
    'assets/models/fsrcnn_small_x2.f32',
  ).readAsBytesSync().buffer.asFloat32List();
  void _reference() {
    final k = _weights;
    Float32List layer(
      Float32List src,
      int radius,
      int ci,
      int co,
      int offset,
      int bias,
    ) {
      final dst = Float32List(w * h * co);
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final p = (y * w + x) * co;
          int f = offset;
          for (int j = -radius; j <= radius; j++) {
            for (int i = -radius; i <= radius; i++) {
              if (y + j < 0 || y + j >= h || x + i < 0 || x + i >= w) {
                f += ci * co;
                continue;
              }
              for (int c = 0; c < ci; c++) {
                final a = src[((y + j) * w + x + i) * ci + c];
                for (int o = 0; o < co; o++) {
                  dst[p + o] += a * k[f++];
                }
              }
            }
          }
          for (int o = 0; o < co; o++) {
            final a = dst[p + o] + k[bias + (co == 4 ? 0 : o)];
            dst[p + o] = a < 0 && co != 4 ? a * k[bias + co + o] : a;
          }
        }
      }
      return dst;
    }

    var z = layer(_input, 2, 1, 32, 0, 800);
    z = layer(z, 0, 32, 5, 864, 1024);
    z = layer(z, 1, 5, 5, 1034, 1259);
    z = layer(z, 0, 5, 32, 1269, 1429);
    z = layer(z, 0, 32, 4, 1493, 1621);
    for (int i = 0; i < z.length; i++) {
      _output[(2 * (i ~/ (4 * w)) + i % 4 ~/ 2) * 2 * w +
          2 * ((i ~/ 4) % w) +
          i % 2] = z[i].clamp(
        0,
        1,
      );
    }
  }
}
