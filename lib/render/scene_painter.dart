import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'geometry.dart';
import 'palette.dart';
import 'scene_layout.dart';
import 'thermal_enhance.dart';

/// The phone camera picture laid over or under the thermal image.
class OverlayLayer {
  const OverlayLayer({
    required this.image,
    required this.centerX,
    required this.centerY,
    required this.width,
    required this.mirrored,
    required this.blend,
    required this.strength,
  });

  /// Grey picture (blend) or white edges with alpha (edge mode).
  final ui.Image image;

  /// Where the thermal image lies in [image], as fractions of its size.
  final double centerX;
  final double centerY;
  final double width;

  /// The camera crop must be flipped to match the thermal image.
  final bool mirrored;

  /// Blend mode (grey picture under a translucent thermal image) instead
  /// of edges drawn over it.
  final bool blend;

  /// 0..1: edge opacity, or camera share in blend mode.
  final double strength;
}

/// A labelled spot drawn on the thermal image.
class SceneMarker {
  const SceneMarker({
    required this.x,
    required this.y,
    required this.temperature,
    required this.kind,
    this.label,
  });

  /// Sensor pixel coordinates (fractional while a marker glides).
  final double x;
  final double y;
  final double? temperature;
  final MarkerKind kind;

  /// Optional short tag shown before the temperature (e.g. "1").
  final String? label;
}

enum MarkerKind { hottest, coldest, user }

/// Everything needed to draw one frame of the viewer. The same data drives
/// the screen, photos, videos and the live stream, so they look identical.
class SceneData {
  const SceneData({
    required this.image,
    required this.sensorWidth,
    required this.sensorHeight,
    required this.quarterTurns,
    required this.palette,
    required this.scaleLow,
    required this.scaleHigh,
    required this.markers,
    required this.timestamp,
    this.uiTurns = 0,
    this.zoomFactor = 1.0,
    this.pureView = false,
    this.suppressScale = false,
    this.nightUi = false,
    this.crosshairTemp,
    this.highlightedMarker,
    this.layout = const SceneLayout(),
    this.editing = false,
    this.labelOutline = 1,
    this.mirror = false,
    this.overlay,
    this.scalarImage,
    this.paletteImage,
    this.enhanceProgram,
    this.enhanceEnabled = false,
    this.enhanceMode,
    this.enhanceStrength = 0.5,
  });

  final ui.Image image;
  final int sensorWidth;
  final int sensorHeight;
  final int quarterTurns;
  final int uiTurns;
  final double zoomFactor;
  final bool pureView;
  final bool suppressScale;
  final bool nightUi;

  Rect get crop => zoomCropRect(layout.crosshairPos, zoomFactor);
  final double? crosshairTemp;
  final Palette palette;
  final double scaleLow;
  final double scaleHigh;
  final List<SceneMarker> markers;
  final DateTime timestamp;

  /// Index into [markers] that is being dragged, drawn emphasised.
  final int? highlightedMarker;

  /// Visibility and position of clock, colour scale and markers.
  final SceneLayout layout;

  /// Layout edit mode: movable elements get an outline.
  final bool editing;

  /// Outline around marker labels: 0 shadow only, 1 normal, 2 thick.
  final int labelOutline;

  /// Thermal image flipped horizontally after rotation.
  final bool mirror;

  /// Phone camera layer, null when the overlay is off.
  final OverlayLayer? overlay;

  /// 16-bit packed scalar texture (R=hi, G=lo, B=valid) for GPU upscaling.
  final ui.Image? scalarImage;

  /// 256x1 RGBA8888 palette LUT texture for GPU colour lookup.
  final ui.Image? paletteImage;

  /// Compiled thermal upscaling & RCAS fragment program, null before load.
  final ui.FragmentProgram? enhanceProgram;

  /// Whether GPU scalar-domain enhancement is enabled.
  final bool enhanceEnabled;

  /// Explicit enhancement mode (`v1` or `v2`); when null, derived from
  /// [enhanceEnabled] (`v1` if true, `off` if false).
  final EnhanceMode? enhanceMode;

  /// Effective enhancement mode used for rendering.
  EnhanceMode get effectiveEnhanceMode =>
      enhanceMode ?? (enhanceEnabled ? EnhanceMode.v1 : EnhanceMode.off);

  /// RCAS sharpening strength in `0.0 .. 1.0`.
  final double enhanceStrength;

  /// True when all GPU shader resources are ready and enhancement is active.
  bool get usesEnhanceShader =>
      effectiveEnhanceMode != EnhanceMode.off &&
      enhanceProgram != null &&
      scalarImage != null &&
      paletteImage != null;

  SceneData withImage(
    ui.Image other, {
    OverlayLayer? overlay,
    ui.Image? scalarImage,
    ui.Image? paletteImage,
  }) => SceneData(
    image: other,
    sensorWidth: sensorWidth,
    sensorHeight: sensorHeight,
    quarterTurns: quarterTurns,
    uiTurns: uiTurns,
    zoomFactor: zoomFactor,
    pureView: pureView,
    suppressScale: suppressScale,
    nightUi: nightUi,
    crosshairTemp: crosshairTemp,
    palette: palette,
    scaleLow: scaleLow,
    scaleHigh: scaleHigh,
    markers: markers,
    timestamp: timestamp,
    highlightedMarker: highlightedMarker,
    layout: layout,
    editing: editing,
    labelOutline: labelOutline,
    mirror: mirror,
    overlay: overlay ?? this.overlay,
    scalarImage: scalarImage ?? this.scalarImage,
    paletteImage: paletteImage ?? this.paletteImage,
    enhanceProgram: enhanceProgram,
    enhanceEnabled: enhanceEnabled,
    enhanceMode: enhanceMode,
    enhanceStrength: enhanceStrength,
  );

  /// Aspect ratio (width / height) of the rotated image.
  double get aspectRatio => quarterTurns.isOdd
      ? sensorHeight / sensorWidth
      : sensorWidth / sensorHeight;
}

/// Draws [data] into a rectangle of [size] starting at the origin.
void paintScene(Canvas canvas, Size size, SceneData data) {
  final OverlayLayer? overlay = data.pureView ? null : data.overlay;
  if (overlay != null && overlay.blend) {
    _paintOverlay(canvas, size, data, overlay, 1.0);
    _paintImage(canvas, size, data, opacity: 1 - 0.75 * overlay.strength);
  } else {
    _paintImage(canvas, size, data);
    if (overlay != null) {
      _paintOverlay(canvas, size, data, overlay, overlay.strength);
    }
  }
  // Text and stroke sizes follow the output size so a 480 px video frame
  // and a phone screen look alike.
  final double unit = size.shortestSide / 360.0;
  if (data.pureView) {
    if (data.layout.showCrosshair) _paintCrosshair(canvas, size, data, unit);
    return;
  }
  for (int i = 0; i < data.markers.length; i++) {
    _paintMarker(
      canvas,
      size,
      data,
      data.markers[i],
      unit,
      highlighted: i == data.highlightedMarker,
    );
  }
  if (data.layout.showScale && !data.suppressScale) {
    _paintScale(canvas, size, data, unit);
  }
  if (data.layout.showClock) _paintTimestamp(canvas, size, data, unit);
  if (data.layout.showCrosshair) _paintCrosshair(canvas, size, data, unit);
  if (data.editing) {
    final Paint frame = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 * unit
      ..color = data.nightUi
          ? const Color(0xFFB71C1C)
          : const Color(0xFFD4A84B);
    if (data.layout.showScale && !data.suppressScale) {
      _dashedRect(canvas, scaleRect(size, data).inflate(2 * unit), frame, unit);
    }
    if (data.layout.showClock) {
      _dashedRect(canvas, clockRect(size, data).inflate(1 * unit), frame, unit);
    }
  }
}

Offset crosshairOffset(Size size, SceneData data) {
  final Offset pos = data.crop.fromSensor(data.layout.crosshairPos);
  final (double x, double y) = sensorToDisplay(
    pos.dx,
    pos.dy,
    data.quarterTurns,
    mirror: data.mirror,
  );
  return Offset(x * size.width, y * size.height);
}

void _paintCrosshair(Canvas canvas, Size size, SceneData data, double unit) {
  final Offset center = crosshairOffset(size, data);
  final Paint paint = Paint();
  canvas.save();
  canvas.clipRect(Offset.zero & size);

  void draw(Color color, double width, double dot) {
    paint
      ..color = color
      ..strokeWidth = width * unit
      ..strokeCap = StrokeCap.round;
    for (final Offset direction in const [
      Offset(1, 0),
      Offset(-1, 0),
      Offset(0, 1),
      Offset(0, -1),
    ]) {
      canvas.drawLine(
        center + direction * (5 * unit),
        center + direction * (18 * unit),
        paint,
      );
    }
    canvas.drawCircle(center, dot * unit, paint);
  }

  final Color accent = data.nightUi
      ? const Color(0xFFB71C1C)
      : Colors.cyanAccent;
  draw(Colors.black, 2.6, 2);
  draw(accent, 1.2, 1.2);
  if (data.editing) {
    paint
      ..color = data.nightUi ? const Color(0xFFB71C1C) : const Color(0xFFD4A84B)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 * unit;
    final Rect ring = Rect.fromCircle(center: center, radius: 22 * unit);
    for (int i = 0; i < 16; i++) {
      canvas.drawArc(ring, i * math.pi / 8, math.pi / 13, false, paint);
    }
  }
  if (!data.pureView &&
      data.layout.showCrosshairTemp &&
      data.crosshairTemp != null) {
    _paintTemperature(
      canvas,
      size,
      data,
      center,
      18 * unit,
      data.crosshairTemp!,
      accent,
      unit,
    );
  }
  canvas.restore();
}

void _dashedRect(Canvas canvas, Rect r, Paint paint, double unit) {
  final double dash = 5 * unit;
  final double gap = 3.5 * unit;
  void line(Offset a, Offset b) {
    final double length = (b - a).distance;
    final Offset dir = (b - a) / length;
    for (double t = 0; t < length; t += dash + gap) {
      canvas.drawLine(a + dir * t, a + dir * math.min(t + dash, length), paint);
    }
  }

  line(r.topLeft, r.topRight);
  line(r.topRight, r.bottomRight);
  line(r.bottomRight, r.bottomLeft);
  line(r.bottomLeft, r.topLeft);
}

double _unit(Size size) => size.shortestSide / 360.0;

/// Places an element of [w] x [h] at fractional position [pos] inside the
/// image, keeping [margin] to the edges.
Size _turnedSize(Size size, int turns) =>
    turns.isOdd ? Size(size.height, size.width) : size;

Rect _placeTurnedCanvas(Canvas canvas, Rect bounds, int turns) {
  final Size local = _turnedSize(bounds.size, turns);
  canvas.translate(bounds.center.dx, bounds.center.dy);
  canvas.rotate(turns * math.pi / 2);
  canvas.translate(-local.width / 2, -local.height / 2);
  return Offset.zero & local;
}

Rect _place(Size size, Offset pos, double w, double h, double margin) {
  final double freeW = math.max(0, size.width - 2 * margin - w);
  final double freeH = math.max(0, size.height - 2 * margin - h);
  return Rect.fromLTWH(margin + pos.dx * freeW, margin + pos.dy * freeH, w, h);
}

/// Places an element from its normalized UI position on the physical canvas.
Rect _placeTurned(
  Size size,
  Offset uiPos,
  Size unrotated,
  int uiTurns,
  double margin,
) {
  final (double x, double y) = sensorToDisplay(uiPos.dx, uiPos.dy, uiTurns);
  final Size dimensions = _turnedSize(unrotated, uiTurns);
  return _place(
    size,
    Offset(x, y),
    dimensions.width,
    dimensions.height,
    margin,
  );
}

/// Draws the part of the camera picture that matches the thermal view.
void _paintOverlay(
  Canvas canvas,
  Size size,
  SceneData data,
  OverlayLayer o,
  double opacity,
) {
  final ui.Image img = o.image;
  final double w = o.width * img.width;
  final double h = w * size.height / size.width;
  final Rect src = Rect.fromCenter(
    center: Offset(o.centerX * img.width, o.centerY * img.height),
    width: w,
    height: h,
  );
  canvas.save();
  canvas.clipRect(Offset.zero & size);
  if (data.zoomFactor != 1) {
    final Rect crop = data.crop;
    final (double a, double b) = sensorToDisplay(
      crop.left,
      crop.top,
      data.quarterTurns,
      mirror: data.mirror,
    );
    final (double x, double y) = sensorToDisplay(
      crop.right,
      crop.bottom,
      data.quarterTurns,
      mirror: data.mirror,
    );
    canvas.scale(data.zoomFactor);
    canvas.translate(
      -math.min(a, x) * size.width,
      -math.min(b, y) * size.height,
    );
  }
  if (o.mirrored) {
    canvas.translate(size.width, 0);
    canvas.scale(-1, 1);
  }
  canvas.drawImageRect(
    img,
    src,
    Offset.zero & size,
    Paint()
      ..filterQuality = FilterQuality.medium
      ..color = Color.fromRGBO(255, 255, 255, opacity.clamp(0.0, 1.0)),
  );
  canvas.restore();
}

void _paintImage(
  Canvas canvas,
  Size size,
  SceneData data, {
  double opacity = 1,
}) {
  final Rect crop = data.crop;
  if (data.usesEnhanceShader) {
    final ui.Image scalar = data.scalarImage!;
    final ui.Image pal = data.paletteImage!;
    final ui.FragmentShader shader = data.enhanceProgram!.fragmentShader();
    try {
      final double modeFloat = data.effectiveEnhanceMode == EnhanceMode.v2
          ? 2.0
          : 1.0;
      shader
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, scalar.width.toDouble())
        ..setFloat(3, scalar.height.toDouble())
        ..setFloat(4, (data.quarterTurns % 4).toDouble())
        ..setFloat(5, data.mirror ? 1.0 : 0.0)
        ..setFloat(6, data.enhanceStrength.clamp(0.0, 1.0) *
            (data.effectiveEnhanceMode == EnhanceMode.bird ? .30 : 1.0))
        ..setFloat(7, opacity.clamp(0.0, 1.0))
        ..setFloat(8, modeFloat)
        ..setFloat(9, crop.left)
        ..setFloat(10, crop.top)
        ..setFloat(11, crop.width)
        ..setFloat(12, crop.height)
        ..setImageSampler(0, scalar, filterQuality: FilterQuality.none)
        ..setImageSampler(1, pal, filterQuality: FilterQuality.low);
      canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
    } finally {
      shader.dispose();
    }
    return;
  }

  final ui.Image img = data.image;
  canvas.save();
  canvas.translate(size.width / 2, size.height / 2);
  if (data.mirror) canvas.scale(-1, 1);
  canvas.rotate(data.quarterTurns % 4 * math.pi / 2);
  // In the rotated frame the image spans the unrotated dimensions.
  final bool odd = data.quarterTurns.isOdd;
  final double w = odd ? size.height : size.width;
  final double h = odd ? size.width : size.height;
  canvas.drawImageRect(
    img,
    Rect.fromLTWH(
      crop.left * img.width,
      crop.top * img.height,
      crop.width * img.width,
      crop.height * img.height,
    ),
    Rect.fromCenter(center: Offset.zero, width: w, height: h),
    Paint()
      ..filterQuality = FilterQuality.medium
      ..color = Color.fromRGBO(255, 255, 255, opacity.clamp(0.0, 1.0)),
  );
  canvas.restore();
}

Offset markerOffset(Size size, SceneData data, num x, num y) {
  final Offset position = data.crop.fromSensor(
    Offset((x + 0.5) / data.sensorWidth, (y + 0.5) / data.sensorHeight),
  );
  final (double a, double b) = sensorToDisplay(
    position.dx,
    position.dy,
    data.quarterTurns,
    mirror: data.mirror,
  );
  return Offset(a * size.width, b * size.height);
}

const List<Shadow> _textShadow = <Shadow>[
  Shadow(blurRadius: 3, color: Colors.black),
  Shadow(blurRadius: 1, color: Colors.black),
];

TextPainter _text(
  String s,
  double fontSize,
  Color color, {
  FontWeight weight = FontWeight.w600,
}) {
  return TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(
        color: color,
        fontSize: fontSize,
        fontWeight: weight,
        shadows: _textShadow,
        fontFeatures: const <ui.FontFeature>[ui.FontFeature.tabularFigures()],
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
}

String formatTemp(double? t) =>
    t == null || t.isNaN ? '--' : '${t.toStringAsFixed(1)}°';

void _paintMarker(
  Canvas canvas,
  Size size,
  SceneData data,
  SceneMarker m,
  double unit, {
  required bool highlighted,
}) {
  final Offset o = markerOffset(size, data, m.x, m.y);
  if (!(Offset.zero & size).contains(o)) return;
  final Color color = switch (m.kind) {
    MarkerKind.hottest => const Color(0xFFFF5252),
    MarkerKind.coldest => const Color(0xFF40C4FF),
    MarkerKind.user => const Color(0xFFFFEB3B),
  };
  final double r = (highlighted ? 11 : 7) * unit;
  final Paint outline = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3.2 * unit
    ..color = Colors.black54;
  final Paint stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.6 * unit
    ..color = color;

  // Measurement points are a numbered disc centred on the measured pixel.
  double reach = r;
  if (m.kind == MarkerKind.user) {
    final TextPainter number = TextPainter(
      text: TextSpan(
        text: m.label ?? '',
        style: TextStyle(
          color: Colors.black,
          fontSize: (highlighted ? 13 : 10.5) * unit,
          fontWeight: FontWeight.w800,
          height: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final double radius = math.max(
      (highlighted ? 10.5 : 8) * unit,
      number.width / 2 + 3.5 * unit,
    );
    canvas.drawCircle(o, radius, Paint()..color = color);
    canvas.drawCircle(
      o,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4 * unit
        ..color = Colors.black,
    );
    canvas.save();
    canvas.translate(o.dx, o.dy);
    canvas.rotate(data.uiTurns * math.pi / 2);
    number.paint(canvas, Offset(-number.width / 2, -number.height / 2));
    canvas.restore();
    reach = radius;
  } else {
    void shape(Paint p) {
      switch (m.kind) {
        case MarkerKind.hottest:
        case MarkerKind.coldest:
          final bool up = m.kind == MarkerKind.hottest;
          final Path tri = Path()
            ..moveTo(o.dx, o.dy + (up ? -r : r))
            ..lineTo(o.dx - r * 0.9, o.dy + (up ? r * 0.6 : -r * 0.6))
            ..lineTo(o.dx + r * 0.9, o.dy + (up ? r * 0.6 : -r * 0.6))
            ..close();
          canvas.drawPath(tri, p);
        case MarkerKind.user:
          break;
      }
    }

    shape(outline);
    shape(stroke);
  }

  _paintTemperature(canvas, size, data, o, reach, m.temperature, color, unit);
}

void _paintTemperature(
  Canvas canvas,
  Size size,
  SceneData data,
  Offset anchor,
  double reach,
  double? temperature,
  Color color,
  double unit,
) {
  final String text = formatTemp(temperature);
  final TextPainter tp = _text(text, 12.5 * unit, color);
  final Size local = _turnedSize(size, data.uiTurns);
  final (x, y) = displayToSensor(
    anchor.dx / size.width,
    anchor.dy / size.height,
    data.uiTurns,
  );
  final Offset o = Offset(x * local.width, y * local.height);
  final double margin = 3 * unit;
  double dx = o.dx + reach + margin;
  if (dx + tp.width > local.width - margin) {
    dx = o.dx - reach - margin - tp.width;
  }
  final Offset textAt = Offset(
    dx.clamp(margin, math.max(margin, local.width - tp.width - margin)),
    (o.dy - tp.height / 2).clamp(
      margin,
      math.max(margin, local.height - tp.height - margin),
    ),
  );
  canvas.save();
  canvas.clipRect(Offset.zero & size);
  _placeTurnedCanvas(canvas, Offset.zero & size, data.uiTurns);
  if (data.labelOutline > 0) {
    _outlined(
      text,
      12.5 * unit,
      data.labelOutline == 2 ? 4.5 * unit : 2.6 * unit,
    ).paint(canvas, textAt);
  }
  tp.paint(canvas, textAt);
  canvas.restore();
}

/// Black stroked copy of a label, drawn underneath it for contrast.
TextPainter _outlined(String s, double fontSize, double strokeWidth) {
  return TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: FontWeight.w600,
        fontFeatures: const <ui.FontFeature>[ui.FontFeature.tabularFigures()],
        foreground: Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..strokeJoin = StrokeJoin.round
          ..color = Colors.black,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
}

class _ScaleGeometry {
  _ScaleGeometry(this.plate, this.bar, this.labels, this.unitLabel);
  final Rect plate;
  final Rect bar;
  final List<TextPainter> labels;
  final TextPainter unitLabel;
}

_ScaleGeometry _scaleGeometry(Size size, SceneData data) {
  final double unit = _unit(size);
  final double barW = 9 * unit;
  final double barH = math.min(size.height * 0.42, 170 * unit);
  return _colourScaleGeometry(unit, barW, barH, data.scaleLow, data.scaleHigh);
}

_ScaleGeometry _colourScaleGeometry(
  double unit,
  double barW,
  double barH,
  double low,
  double high, {
  Size? margin,
  Color ink = Colors.white70,
}) {
  // Labels: top, 3 intermediate, bottom.
  const int ticks = 5;
  final List<TextPainter> labels = <TextPainter>[
    for (int i = 0; i < ticks; i++)
      _text(
        (high - (high - low) * i / (ticks - 1)).toStringAsFixed(1),
        10.5 * unit,
        margin == null ? Colors.white : ink,
        weight: FontWeight.w500,
      ),
  ];
  final double labelW = labels.map((TextPainter t) => t.width).reduce(math.max);
  final TextPainter unitLabel = _text(
    '°C',
    10 * unit,
    ink,
    weight: FontWeight.w500,
  );
  final double plateW = margin?.width ?? labelW + 10 * unit + barW + 4 * unit;
  final double top = 6 * unit + unitLabel.height + 2 * unit;
  final double plateH = margin?.height ?? top + barH + 8 * unit;
  final Rect plate = Rect.fromLTWH(0, 0, plateW, plateH);
  final Rect bar = Rect.fromLTWH(
    plate.right - 4 * unit - barW,
    plate.top + top,
    barW,
    margin == null ? barH : plateH - top - 10 * unit,
  );
  return _ScaleGeometry(plate, bar, labels, unitLabel);
}

/// Box of the colour scale for the given output size.
Rect scaleRect(Size size, SceneData data) =>
    _scaleBounds(size, data, _scaleGeometry(size, data));

Rect _scaleBounds(Size size, SceneData data, _ScaleGeometry geometry) {
  return _placeTurned(
    size,
    data.layout.scalePos,
    geometry.plate.size,
    data.uiTurns,
    6 * _unit(size),
  );
}

void _paintScale(Canvas canvas, Size size, SceneData data, double unit) {
  final _ScaleGeometry g = _scaleGeometry(size, data);
  canvas.save();
  _placeTurnedCanvas(canvas, _scaleBounds(size, data, g), data.uiTurns);
  _paintColourScale(canvas, g, data.palette, unit);
  canvas.restore();
}

const instrumentPlateColor = Color(0xFF181818);
const instrumentRadius = 5.0;
const instrumentStroke = .8;
const instrumentTrackWidth = 9.0;
const instrumentNightInk = Color(0xFFEF9A9A);
const instrumentNightBorder = Color(0xFFB71C1C);

class MarginColourScalePainter extends CustomPainter {
  const MarginColourScalePainter({
    required this.palette,
    required this.low,
    required this.high,
    required this.nightUi,
  });

  final Palette palette;
  final double low;
  final double high;
  final bool nightUi;

  @override
  void paint(Canvas canvas, Size size) {
    final ink = nightUi ? instrumentNightInk : Colors.white70;
    final geometry = _colourScaleGeometry(
      1,
      instrumentTrackWidth,
      0,
      low,
      high,
      margin: size,
      ink: ink,
    );
    _paintColourScale(
      canvas,
      geometry,
      palette,
      1,
      ink: ink,
      plateBorder: nightUi ? instrumentNightBorder : Colors.white38,
    );
  }

  @override
  bool shouldRepaint(MarginColourScalePainter oldDelegate) =>
      palette != oldDelegate.palette ||
      low != oldDelegate.low ||
      high != oldDelegate.high ||
      nightUi != oldDelegate.nightUi;
}

List<Color> colourScaleStops(Palette palette) => [
  for (int i = 255; i >= 0; i -= 17) Color(_rgbaToArgb(palette.rgba[i])),
];

void _paintColourScale(
  Canvas canvas,
  _ScaleGeometry g,
  Palette palette,
  double unit, {
  Color ink = Colors.white70,
  Color? plateBorder,
}) {
  final Rect bar = g.bar;
  final plate = RRect.fromRectAndRadius(
    g.plate,
    Radius.circular(instrumentRadius * unit),
  );
  canvas.drawRRect(
    plate,
    Paint()
      ..color = plateBorder == null
          ? const Color(0x66000000)
          : instrumentPlateColor,
  );
  if (plateBorder != null) {
    canvas.drawRRect(
      plate.deflate(instrumentStroke / 2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = instrumentStroke
        ..color = plateBorder,
    );
  }

  final colors = colourScaleStops(palette);
  canvas.drawRect(
    bar,
    Paint()
      ..shader = ui.Gradient.linear(
        bar.topCenter,
        bar.bottomCenter,
        colors,
        <double>[
          for (int i = 0; i < colors.length; i++) i / (colors.length - 1),
        ],
      ),
  );
  canvas.drawRect(
    bar,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = instrumentStroke * unit
      ..color = ink,
  );
  final int ticks = g.labels.length;
  for (int i = 0; i < ticks; i++) {
    final double y = bar.top + bar.height * i / (ticks - 1);
    final TextPainter tp = g.labels[i];
    tp.paint(canvas, Offset(bar.left - 5 * unit - tp.width, y - tp.height / 2));
    canvas.drawLine(
      Offset(bar.left - 3 * unit, y),
      Offset(bar.left, y),
      Paint()
        ..color = ink
        ..strokeWidth = instrumentStroke * unit,
    );
  }
  final double minUnitX = g.plate.left + 2 * unit;
  final double maxUnitX = math.max(
    minUnitX,
    g.plate.right - 2 * unit - g.unitLabel.width,
  );
  final double unitX =
      (bar.center.dx - g.unitLabel.width / 2).clamp(minUnitX, maxUnitX);
  g.unitLabel.paint(
    canvas,
    Offset(unitX, bar.top - 2 * unit - g.unitLabel.height),
  );
}

int _rgbaToArgb(int v) =>
    (v & 0xFF00FF00) | ((v & 0xFF) << 16) | ((v >> 16) & 0xFF);

String formatTimestamp(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} '
      '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

TextPainter _clockText(Size size, SceneData data) => _text(
  formatTimestamp(data.timestamp),
  11 * _unit(size),
  Colors.white,
  weight: FontWeight.w500,
);

/// Box of the timestamp; it sits flush against the image edges.
Rect clockRect(Size size, SceneData data) {
  final double unit = _unit(size);
  final TextPainter tp = _clockText(size, data);
  return _clockBounds(size, data, tp, unit);
}

Rect _clockBounds(Size size, SceneData data, TextPainter text, double unit) {
  return _placeTurned(
    size,
    data.layout.clockPos,
    Size(text.width + 10 * unit, text.height + 5 * unit),
    data.uiTurns,
    0,
  );
}

void _paintTimestamp(Canvas canvas, Size size, SceneData data, double unit) {
  final TextPainter tp = _clockText(size, data);
  canvas.save();
  final Rect plate = _placeTurnedCanvas(
    canvas,
    _clockBounds(size, data, tp, unit),
    data.uiTurns,
  );
  canvas.drawRect(plate, Paint()..color = const Color(0x8C000000));
  tp.paint(canvas, plate.topLeft + Offset(5 * unit, 2.5 * unit));
  canvas.restore();
}

/// Screen painter wrapper around [paintScene].
class ScenePainter extends CustomPainter {
  ScenePainter(this.data);

  final SceneData data;

  @override
  void paint(Canvas canvas, Size size) => paintScene(canvas, size, data);

  @override
  bool shouldRepaint(ScenePainter oldDelegate) => true;
}

/// Renders [data] off-screen at [size] (for photos, video and streaming).
///
/// Draws from a private copy of the thermal image, because the live image
/// is replaced (and disposed) by the next camera frame while this runs.
Future<ui.Image> renderScene(SceneData data, Size size) async {
  final ui.Image own = data.image.clone();
  final ui.Image? ownScalar = data.scalarImage?.clone();
  final ui.Image? ownPalette = data.paletteImage?.clone();
  final OverlayLayer? o = data.overlay;
  final ui.Image? ownOverlay = o?.image.clone();
  try {
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(recorder);
    paintScene(
      canvas,
      size,
      data.withImage(
        own,
        scalarImage: ownScalar,
        paletteImage: ownPalette,
        overlay: o == null
            ? null
            : OverlayLayer(
                image: ownOverlay!,
                centerX: o.centerX,
                centerY: o.centerY,
                width: o.width,
                mirrored: o.mirrored,
                blend: o.blend,
                strength: o.strength,
              ),
      ),
    );
    final ui.Picture picture = recorder.endRecording();
    try {
      return await picture.toImage(size.width.round(), size.height.round());
    } finally {
      picture.dispose();
    }
  } finally {
    own.dispose();
    ownScalar?.dispose();
    ownPalette?.dispose();
    ownOverlay?.dispose();
  }
}

class PortraitScalePainter extends CustomPainter {
  const PortraitScalePainter(this.palette, this.low, this.high, this.night);
  final Palette palette;
  final double low, high;
  final bool night;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(4, 18, size.width - 8, 5);
    canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(3)),
      Paint()..shader = ui.Gradient.linear(rect.centerRight, rect.centerLeft,
        colourScaleStops(palette), [for (int i = 0; i < 16; i++) i / 15]));
    for (final t in [0.0, .5, 1.0]) {
      final label = TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(text: '${(low + (high - low) * t).toStringAsFixed(1)}°',
          style: TextStyle(fontSize: 11, color: night ? instrumentNightInk : Colors.white70)),
      )..layout();
      label.paint(canvas, Offset((size.width - label.width) * t, 0));
      label.dispose();
    }
  }

  @override
  bool shouldRepaint(PortraitScalePainter old) => old.palette != palette ||
      old.low != low || old.high != high || old.night != night;
}
