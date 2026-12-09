import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// A colour map sampled to 256 entries, stored as RGBA bytes packed into
/// little-endian uint32 (byte order R, G, B, A in memory).
class Palette {
  Palette._(this.name, this.rgba);

  final String name;
  final Uint32List rgba;

  ui.Image? _lutImage;
  Future<ui.Image>? _lutPending;

  /// Cached 256x1 RGBA8888 LUT texture for GPU shader lookup, or null until
  /// [loadLutImage] completes.
  ui.Image? get lutImage => _lutImage;

  /// Lazily decodes and caches the 256x1 LUT [ui.Image] for this palette.
  /// Safe to call repeatedly; concurrent callers share the same future.
  Future<ui.Image> loadLutImage() {
    final ui.Image? ready = _lutImage;
    if (ready != null) return Future<ui.Image>.value(ready);
    final Future<ui.Image>? pending = _lutPending;
    if (pending != null) return pending;

    final Completer<ui.Image> completer = Completer<ui.Image>();
    _lutPending = completer.future;
    ui.decodeImageFromPixels(
      rgba.buffer.asUint8List(),
      256,
      1,
      ui.PixelFormat.rgba8888,
      (ui.Image img) {
        _lutImage = img;
        _lutPending = null;
        if (!completer.isCompleted) completer.complete(img);
      },
    );
    return completer.future;
  }

  static Palette fromStops(String name, List<(double, ui.Color)> stops) {
    final Uint32List out = Uint32List(256);
    for (int i = 0; i < 256; i++) {
      final double x = i / 255.0;
      int k = 0;
      while (k < stops.length - 2 && x > stops[k + 1].$1) {
        k++;
      }
      final (double p0, ui.Color c0) = stops[k];
      final (double p1, ui.Color c1) = stops[k + 1];
      final double t = p1 == p0 ? 0 : ((x - p0) / (p1 - p0)).clamp(0.0, 1.0);
      final ui.Color c = ui.Color.lerp(c0, c1, t)!;
      final int r = (c.r * 255).round();
      final int g = (c.g * 255).round();
      final int b = (c.b * 255).round();
      out[i] = 0xFF000000 | (b << 16) | (g << 8) | r;
    }
    return Palette._(name, out);
  }

  static final Palette iron = fromStops('Iron', const <(double, ui.Color)>[
    (0.00, ui.Color(0xFF000000)),
    (0.15, ui.Color(0xFF20008C)),
    (0.35, ui.Color(0xFF8C00A0)),
    (0.55, ui.Color(0xFFD7262E)),
    (0.75, ui.Color(0xFFF68C0C)),
    (0.90, ui.Color(0xFFFCD836)),
    (1.00, ui.Color(0xFFFFFFFF)),
  ]);

  static final Palette whiteHot = fromStops(
    'White hot',
    const <(double, ui.Color)>[
      (0.0, ui.Color(0xFF000000)),
      (1.0, ui.Color(0xFFFFFFFF)),
    ],
  );

  static final Palette rainbow =
      fromStops('Rainbow', const <(double, ui.Color)>[
        (0.00, ui.Color(0xFF000080)),
        (0.20, ui.Color(0xFF0040FF)),
        (0.40, ui.Color(0xFF00E0E0)),
        (0.60, ui.Color(0xFF40E000)),
        (0.80, ui.Color(0xFFFFC000)),
        (1.00, ui.Color(0xFFFF0000)),
      ]);

  static final Palette birdAlert = fromStops('Bird alert', const [
    (0.00, ui.Color(0xFF08090C)),
    (0.28, ui.Color(0xFF242830)),
    (0.56, ui.Color(0xFF4B525E)),
    (0.82, ui.Color(0xFF727884)),
    (0.87, ui.Color(0xFFC43218)),
    (0.92, ui.Color(0xFFF57C00)),
    (0.96, ui.Color(0xFFFFE033)),
    (1.00, ui.Color(0xFFFFFFFF)),
  ]);

  static final Palette birdNight = fromStops('Bird dusk', const [
    (0.00, ui.Color(0xFF030712)),
    (0.30, ui.Color(0xFF0E1E3A)),
    (0.58, ui.Color(0xFF1E3A5F)),
    (0.72, ui.Color(0xFF8F3D0E)),
    (0.84, ui.Color(0xFFE87A14)),
    (0.94, ui.Color(0xFFFFD24C)),
    (1.00, ui.Color(0xFFFFFBE6)),
  ]);

  static final Palette blackHot = fromStops('Black hot', const [
    (0.0, ui.Color(0xFFFFFFFF)),
    (1.0, ui.Color(0xFF000000)),
  ]);

  static final List<Palette> all = <Palette>[
    iron,
    whiteHot,
    blackHot,
    rainbow,
    birdAlert,
    birdNight,
  ];
}
