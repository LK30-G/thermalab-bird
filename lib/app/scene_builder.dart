import 'dart:ui' as ui;

import '../overlay/visible_camera.dart';
import '../probe/probe_controller.dart';
import '../render/scene_layout.dart';
import '../render/scene_painter.dart';

/// Assembles the drawable scene from the controller's latest frame, or null
/// while there is nothing to show.
SceneData? buildScene(
  ProbeController c, {
  VisibleCamera? camera,
  int? highlightedPointId,
  bool editing = false,
  bool pureView = false,
  bool suppressScale = false,
}) {
  final ui.Image? image = c.image;
  final FrameStats? s = c.stats;
  final f = c.frame;
  if (image == null || s == null || f == null || c.calibrationPending) {
    return null;
  }

  final (double, double) cold =
      c.coldMarker ?? (s.coldest.$1.toDouble(), s.coldest.$2.toDouble());
  final (double, double) hot =
      c.hotMarker ?? (s.hottest.$1.toDouble(), s.hottest.$2.toDouble());
  final SceneLayout layout = c.layout;
  final List<SceneMarker> markers = <SceneMarker>[
    if (layout.showColdest)
      SceneMarker(
        x: cold.$1,
        y: cold.$2,
        temperature: s.minTemp,
        kind: MarkerKind.coldest,
      ),
    if (layout.showHottest)
      SceneMarker(
        x: hot.$1,
        y: hot.$2,
        temperature: s.maxTemp,
        kind: MarkerKind.hottest,
      ),
  ];
  int? highlighted;
  for (int i = 0; i < c.measurePoints.length; i++) {
    final MeasurePoint p = c.measurePoints[i];
    if (p.id == highlightedPointId) highlighted = markers.length;
    markers.add(
      SceneMarker(
        x: p.x.toDouble(),
        y: p.y.toDouble(),
        temperature: c.temperatureAt(p.x, p.y),
        kind: MarkerKind.user,
        label: '${i + 1}',
      ),
    );
  }

  return SceneData(
    image: image,
    sensorWidth: f.width,
    sensorHeight: f.height,
    quarterTurns: c.quarterTurns,
    uiTurns: c.effectiveUiTurns,
    zoomFactor: c.zoomFactor,
    pureView: pureView,
    suppressScale: suppressScale || c.coldPreview,
    nightUi: c.nightUi,
    editAccent: c.themeColor.accent,
    crosshairTemp: layout.showCrosshair && layout.showCrosshairTemp
        ? c.temperatureAt(
            (layout.crosshairPos.dx * f.width).floor().clamp(0, f.width - 1),
            (layout.crosshairPos.dy * f.height).floor().clamp(0, f.height - 1),
          )
        : null,
    palette: c.activePalette,
    scaleLow: c.scaleLow,
    scaleHigh: c.scaleHigh,
    markers: markers,
    timestamp: DateTime.now(),
    highlightedMarker: highlighted,
    layout: layout,
    editing: editing,
    labelOutline: c.labelOutline,
    mirror: c.mirror,
    overlay: _overlayLayer(camera),
    scalarImage: c.scalarImage,
    paletteImage: c.paletteLutImage,
    enhanceProgram: c.enhanceProgram,
    enhanceEnabled: c.enhanceEnabled,
    enhanceMode: c.enhanceMode,
    enhanceStrength: c.enhanceStrength,
  );
}

OverlayLayer? _overlayLayer(VisibleCamera? camera) {
  if (camera == null || !camera.enabled) return null;
  final bool blend = camera.mode == OverlayMode.blend;
  final ui.Image? img = blend ? camera.grey : camera.edges;
  if (img == null) return null;
  return OverlayLayer(
    image: img,
    centerX: camera.current.centerX,
    centerY: camera.current.centerY,
    width: camera.current.width,
    mirrored: camera.current.mirrored,
    blend: blend,
    strength: camera.strength,
  );
}
