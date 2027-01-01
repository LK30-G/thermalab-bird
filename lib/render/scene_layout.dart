import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

/// Prefer the right side of a marker, then flip and clamp in display space.
Offset temperatureLabelOrigin(
  Size viewport,
  Offset marker,
  Size label, {
  required double reach,
  required double inset,
}) {
  final right = marker.dx + reach + inset;
  final lastX = math.max(inset, viewport.width - label.width - inset);
  final lastY = math.max(inset, viewport.height - label.height - inset);
  final x = right <= lastX ? right : marker.dx - reach - inset - label.width;
  return Offset(
    x.clamp(inset, lastX),
    (marker.dy - label.height / 2).clamp(inset, lastY),
  );
}

enum CrosshairStyle {
  dot('Dot'), crossDot('Cross + dot'), cross('Cross'), ring('Ring');
  const CrosshairStyle(this.label);
  final String label;
}

enum CrosshairColor {
  cyan('Cyan', 0xff18ffff), green('Green', 0xff00ff00),
  white('White', 0xffffffff), amber('Amber', 0xffd4a84b), red('Red', 0xffff3030);
  const CrosshairColor(this.label, this.argb);
  final String label;
  final int argb;
}

/// Which overlay elements are shown and where the movable ones sit.
///
/// Positions are fractions of the free space in the image: (0, 0) puts an
/// element flush into the top-left corner, (1, 1) into the bottom-right one,
/// whatever the element's size.
class SceneLayout {
  const SceneLayout({
    this.crosshairStyle = CrosshairStyle.crossDot,
    this.crosshairColor = CrosshairColor.cyan,
    this.showCrosshair = true,
    Offset crosshairPos = const Offset(0.5, 0.5),
    this.showClock = true,
    this.showScale = true,
    this.showCrosshairTemp = true,
    this.showHottest = true,
    this.showColdest = true,
    this.clockPos = const Offset(0, 1),
    this.scalePos = const Offset(1, 0.5),
  }) : _crosshairPos = crosshairPos;

  final CrosshairStyle crosshairStyle;
  final CrosshairColor crosshairColor;
  final bool showCrosshair;
  final Offset _crosshairPos;

  /// Normalised sensor coordinates, independent of display transforms.
  Offset get crosshairPos => Offset(
    _crosshairPos.dx.clamp(0.0, 1.0),
    _crosshairPos.dy.clamp(0.0, 1.0),
  );
  final bool showClock;
  final bool showScale;
  final bool showCrosshairTemp;
  bool get showCentre => showCrosshair;
  final bool showHottest;
  final bool showColdest;
  final Offset clockPos;
  final Offset scalePos;

  SceneLayout copyWith({
    CrosshairStyle? crosshairStyle,
    CrosshairColor? crosshairColor,
    bool? showCrosshair,
    Offset? crosshairPos,
    bool? showClock,
    bool? showScale,
    bool? showCrosshairTemp,
    bool? showHottest,
    bool? showColdest,
    Offset? clockPos,
    Offset? scalePos,
  }) => SceneLayout(
    crosshairStyle: crosshairStyle ?? this.crosshairStyle,
    crosshairColor: crosshairColor ?? this.crosshairColor,
    showCrosshair: showCrosshair ?? this.showCrosshair,
    crosshairPos: crosshairPos ?? this.crosshairPos,
    showClock: showClock ?? this.showClock,
    showScale: showScale ?? this.showScale,
    showCrosshairTemp: showCrosshairTemp ?? this.showCrosshairTemp,
    showHottest: showHottest ?? this.showHottest,
    showColdest: showColdest ?? this.showColdest,
    clockPos: clockPos ?? this.clockPos,
    scalePos: scalePos ?? this.scalePos,
  );

  Map<String, Object> toJson() => <String, Object>{
    'crosshairStyle': crosshairStyle.name,
    'crosshairColor': crosshairColor.name,
    'showCrosshair': showCrosshair,
    'crosshairX': crosshairPos.dx,
    'crosshairY': crosshairPos.dy,
    'showClock': showClock,
    'showScale': showScale,
    'showCentre': showCrosshair,
    'showCrosshairTemp': showCrosshairTemp,
    'showHottest': showHottest,
    'showColdest': showColdest,
    'clockX': clockPos.dx,
    'clockY': clockPos.dy,
    'scaleX': scalePos.dx,
    'scaleY': scalePos.dy,
  };

  /// Reads a full or partial map; missing entries keep the values of [base].
  static SceneLayout fromJson(
    Map<String, dynamic> j, [
    SceneLayout base = const SceneLayout(),
  ]) {
    bool b(String k, bool d) => j[k] is bool ? j[k] as bool : d;
    double n(String k, double d) =>
        j[k] is num ? (j[k] as num).toDouble().clamp(0.0, 1.0) : d;
    return SceneLayout(
      crosshairStyle: CrosshairStyle.values.firstWhere((v) => v.name == j['crosshairStyle'], orElse: () => base.crosshairStyle),
      crosshairColor: CrosshairColor.values.firstWhere((v) => v.name == j['crosshairColor'], orElse: () => base.crosshairColor),
      showCrosshair: b('showCrosshair', b('showCentre', base.showCrosshair)),
      crosshairPos: Offset(
        n('crosshairX', base.crosshairPos.dx),
        n('crosshairY', base.crosshairPos.dy),
      ),
      showClock: b('showClock', base.showClock),
      showScale: b('showScale', base.showScale),
      showCrosshairTemp: b('showCrosshairTemp', base.showCrosshairTemp),
      showHottest: b('showHottest', base.showHottest),
      showColdest: b('showColdest', base.showColdest),
      clockPos: Offset(
        n('clockX', base.clockPos.dx),
        n('clockY', base.clockPos.dy),
      ),
      scalePos: Offset(
        n('scaleX', base.scalePos.dx),
        n('scaleY', base.scalePos.dy),
      ),
    );
  }

  /// Layout matching the former fixed timestamp corners (0 top-left,
  /// 1 top-right, 2 bottom-left, 3 bottom-right).
  static SceneLayout fromTimestampCorner(int corner) => SceneLayout(
    clockPos: Offset(corner == 1 || corner == 3 ? 1 : 0, corner >= 2 ? 1 : 0),
  );
}

/// Snaps a dragged fraction to edges and centre when close.
double snapFraction(double v, {double threshold = 0.04}) {
  for (final double target in const <double>[0, 0.5, 1]) {
    if ((v - target).abs() < threshold) return target;
  }
  return v.clamp(0.0, 1.0);
}
