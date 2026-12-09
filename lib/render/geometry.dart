import 'dart:ui';

Rect zoomCropRect(Offset crosshairPos, double zoomFactor) {
  final double extent = 1 / zoomFactor.clamp(1.0, 4.0);
  return Rect.fromLTWH(
    (crosshairPos.dx - extent / 2).clamp(0.0, 1 - extent),
    (crosshairPos.dy - extent / 2).clamp(0.0, 1 - extent),
    extent,
    extent,
  );
}

extension SensorCropMapping on Rect {
  Offset fromSensor(Offset position) =>
      Offset((position.dx - left) / width, (position.dy - top) / height);

  Offset toSensor(double u, double v) =>
      Offset(left + u * width, top + v * height);
}

/// Maps normalised sensor coordinates to the display after rotating the
/// image clockwise by [turns] quarter turns and, if [mirror] is set,
/// flipping it horizontally.
(double, double) sensorToDisplay(
  double u,
  double v,
  int turns, {
  bool mirror = false,
}) {
  final (double a, double b) = switch (turns % 4) {
    1 => (1 - v, u),
    2 => (1 - u, 1 - v),
    3 => (v, 1 - u),
    _ => (u, v),
  };
  return mirror ? (1 - a, b) : (a, b);
}

/// Inverse of [sensorToDisplay].
(double, double) displayToSensor(
  double a,
  double b,
  int turns, {
  bool mirror = false,
}) {
  if (mirror) a = 1 - a;
  return switch (turns % 4) {
    1 => (b, 1 - a),
    2 => (1 - a, 1 - b),
    3 => (1 - b, a),
    _ => (a, b),
  };
}
