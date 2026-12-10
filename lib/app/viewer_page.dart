import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../capture/capture_service.dart';
import '../capture/csv_logger.dart';
import '../overlay/overlay_engine.dart';
import '../overlay/overlay_feature.dart';
import '../overlay/visible_camera.dart';
import '../probe/probe_controller.dart';
import '../render/geometry.dart';
import '../render/palette.dart';
import '../render/thermal_enhance.dart';
import '../render/scene_layout.dart';
import '../render/scene_painter.dart';
import 'edit_panel.dart';
import 'night_ui.dart';
import 'quick_actions.dart';
import 'scene_builder.dart';
import 'settings_page.dart';
import 'app_strings.dart';

const _focusBarSize = Size(120, 28);

/// Places the focus bar along the viewer's bottom edge, or the opposite edge
/// when the scene overlays leave no room there.
Rect? focusBarPlacement(
  Size sceneSize,
  SceneData data,
  Size barSize, {
  Rect? shortcuts,
}) {
  const double inset = 6;
  final bool sideways = data.uiTurns.isOdd;
  final double along = sideways ? sceneSize.height : sceneSize.width;
  final double across = sideways ? sceneSize.width : sceneSize.height;
  final double last = along - inset - barSize.width;
  final double far = across - inset - barSize.height;
  if (last < inset || far < inset) return null;

  final obstacles = [
    if (data.layout.showScale) scaleRect(sceneSize, data),
    if (data.layout.showClock) clockRect(sceneSize, data),
    if (shortcuts != null) shortcuts,
  ];
  final offsets = [
    (along - barSize.width) / 2,
    inset,
    last,
    for (final rect in obstacles) ...[
      (sideways ? rect.top : rect.left) - barSize.width,
      sideways ? rect.bottom : rect.right,
    ],
  ];
  final bool nearEdge = data.uiTurns == 1 || data.uiTurns == 2;
  // If both outer edges are blocked, try the closest obstacle boundaries.
  final innerEdges =
      [
        for (final rect in obstacles) ...[
          (sideways ? rect.left : rect.top) - barSize.height,
          sideways ? rect.right : rect.bottom,
        ],
      ]..sort((a, b) {
        final double aInset = math.min(a - inset, far - a);
        final double bInset = math.min(b - inset, far - b);
        final int byInset = aInset.compareTo(bInset);
        return byInset != 0
            ? byInset
            : (nearEdge ? a.compareTo(b) : b.compareTo(a));
      });
  final edges = [
    if (nearEdge) ...[inset, far] else ...[far, inset],
    ...innerEdges,
  ];
  for (final edge in edges) {
    if (edge < inset || edge > far) continue;
    for (final offset in offsets) {
      if (offset < inset || offset > last) continue;
      final rect = sideways
          ? Rect.fromLTWH(edge, offset, barSize.height, barSize.width)
          : Rect.fromLTWH(offset, edge, barSize.width, barSize.height);
      if (!obstacles.any(rect.overlaps)) return rect;
    }
  }
  return null;
}

/// Main screen: the thermal image with its overlays, and four actions.
class ViewerPage extends StatefulWidget {
  const ViewerPage({
    super.key,
    required this.controller,
    required this.capture,
    required this.overlay,
  });

  final ProbeController controller;
  final CaptureService capture;
  final OverlayEngine overlay;

  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> with WidgetsBindingObserver {
  static const _keys = MethodChannel('t2s_thermal/keys');

  bool _pureView = false;
  bool _keysEnabled = false;
  bool _foreground = true;
  bool _secondaryPage = false;
  double _startZoom = 1;
  Rect _dragCrop = Rect.zero;
  Offset? _pointerStart;
  final _scenePointers = <int>{};

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _foreground =
        binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    binding.addObserver(this);
    _keys.setMethodCallHandler((call) async {
      if (_keysEnabled && _canCaptureVolumeKeys) {
        await c.handleVolumeKey(call.method);
      }
    });
  }

  bool get _canCaptureVolumeKeys =>
      _foreground &&
      !_editing &&
      !_secondaryPage &&
      c.volumeKeysEnabled &&
      (ModalRoute.isCurrentOf(context) ?? true);

  void _setKeyCapture(bool enabled) {
    if (_keysEnabled == enabled) return;
    _keysEnabled = enabled;
    unawaited(_applyKeyCapture(enabled));
  }

  Future<void> _applyKeyCapture(bool enabled) async {
    try {
      await _keys.invokeMethod<void>('setVolumeKeysEnabled', enabled);
    } on MissingPluginException {
      // The channel is provided by Android only.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    _foreground = state == AppLifecycleState.resumed;
    _setKeyCapture(_canCaptureVolumeKeys);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _setKeyCapture(false);
    _keys.setMethodCallHandler(null);
    capture.pureView = false;
    super.dispose();
  }

  void _togglePureView() => setState(() {
    _pureView = !_pureView;
    capture.pureView = _pureView;
  });

  Color _night(Color normal, Color dim) => nightColor(context, normal, dim);
  Color get _accent => _night(const Color(0xFFD4A84B), const Color(0xFFD32F2F));
  String get _zoomLabel {
    final String rounded = c.zoomFactor.toStringAsFixed(1);
    return rounded.endsWith('.0')
        ? '${rounded.substring(0, rounded.length - 2)}x'
        : '${rounded}x';
  }

  ProbeController get c => widget.controller;
  CaptureService get capture => widget.capture;
  VisibleCamera get camera => widget.overlay.camera;

  MeasurePoint? _dragging;
  bool _overTrash = false;

  /// Release button mode: photo or video.
  bool _videoMode = false;

  /// White flash over the image when a photo is taken.
  double _flash = 0;

  /// Layout edit mode: toggle and move the overlay elements.
  bool _editing = false;

  /// The one-time lens shading hint was considered this session.
  bool _shadingHintChecked = false;

  /// Points out once, on the first start with a camera, that lens shading
  /// correction is not set up. Never again after that, also not when the
  /// correction is switched off later.
  Future<void> _maybeShowShadingHint() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!mounted || (prefs.getBool('shadingHintShown') ?? false)) return;
    await prefs.setBool('shadingHintShown', true);
    if (c.flatField != null || !mounted) return;
    final bool? setUp = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        scrollable: true,
        title: Text(AppStrings.of(context).text('Lens shading not set up')),
        content: Text(
          AppStrings.of(context).text(
            'Like most thermal cameras, this one reads the edges of the picture a few degrees warmer than the centre. A one-time measurement on an evenly warm surface corrects this. You can also do it later in Settings.',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(AppStrings.of(context).text('Later')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(AppStrings.of(context).text('Set up now')),
          ),
        ],
      ),
    );
    if (setUp == true && mounted) await measureLensShading(context, c);
  }

  /// Overlay element being dragged in edit mode.
  String? _dragElement;
  Offset _dragStartFraction = Offset.zero;
  Offset _dragStartLocal = Offset.zero;

  /// Touch distance (logical pixels) within which a point can be grabbed.
  static const double _grabRadius = 32;
  static const double _trashSize = 56;

  void _toast(String? error, String success) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            AppStrings.of(context).localizeResult(error ?? success),
          ),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  Future<void> _finishCsv() async {
    final File? file = await capture.csv.finish();
    if (file == null || !mounted) return;
    await SharePlus.instance.share(
      ShareParams(
        files: <XFile>[XFile(file.path, mimeType: 'text/csv')],
        subject: AppStrings.of(context).text('Thermal temperature log'),
      ),
    );
  }

  /// Second row: optional tools (CSV logging, camera overlay).
  Widget _secondaryBar() {
    final CsvLogger csv = capture.csv;
    final bool ready = c.streaming && c.image != null && !c.calibrationPending;
    final List<Widget> items = <Widget>[
      if (kCameraOverlayEnabled)
        _ChipButton(
          icon: camera.enabled ? Icons.layers : Icons.layers_outlined,
          label: camera.starting
              ? AppStrings.of(context).text('Overlay…')
              : (camera.calibrated == null && camera.enabled
                    ? AppStrings.of(context).text('Overlay (not calibrated)')
                    : AppStrings.of(context).text('Overlay')),
          active: camera.enabled,
          activeColor: _night(Colors.teal, const Color(0xFFB71C1C)),
          onPressed: () async {
            await camera.setEnabled(!camera.enabled);
            if (camera.error != null && mounted) _toast(camera.error, '');
          },
        ),
    ];
    if (csv.enabled) {
      final Duration d = csv.elapsed;
      items.add(
        _ChipButton(
          icon: csv.recording ? Icons.pause : Icons.fiber_manual_record,
          label: csv.recording
              ? 'CSV ${d.inMinutes.toString().padLeft(2, '0')}:'
                    '${(d.inSeconds % 60).toString().padLeft(2, '0')}'
              : (csv.hasData
                    ? AppStrings.of(context).text('CSV paused')
                    : 'CSV'),
          active: csv.recording,
          onPressed: ready || csv.recording ? csv.toggle : null,
        ),
      );
      if (csv.hasData) {
        items.add(
          _ChipButton(
            icon: Icons.ios_share,
            label: AppStrings.of(context).text('Save CSV ({0})', [csv.rows]),
            onPressed: _finishCsv,
          ),
        );
      }
    }
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        alignment: WrapAlignment.center,
        children: items,
      ),
    );
  }

  /// Takes a photo. Success is shown by a short flash over the image; only
  /// errors produce a message.
  Future<void> _photo() async {
    setState(() => _flash = 0.75);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _flash = 0);
    });
    final String? error = await capture.takePhoto();
    if (error != null && mounted) _toast(error, '');
  }

  Future<void> _toggleRecording() async {
    final String? error = capture.recording
        ? await capture.stopRecording()
        : await capture.startRecording();
    if (error != null && mounted) _toast(error, '');
  }

  void _release() {
    if (_videoMode || capture.recording) {
      _toggleRecording();
    } else {
      _photo();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        c,
        capture,
        capture.csv,
        camera,
      ]),
      builder: (context, _) {
        _setKeyCapture(_canCaptureVolumeKeys);
        final int uiTurns = c.effectiveUiTurns;
        final bool sideways = uiTurns.isOdd;
        final bool upsideDown = uiTurns == 2;
        final bool topOnRight = uiTurns == 1;
        final bool sceneReady =
            c.streaming && c.image != null && !c.calibrationPending;
        final bool draggingLayout = _dragElement != null && sceneReady;
        if (!sceneReady) {
          _scenePointers.clear();
          _pointerStart = null;
        }
        if (!sceneReady && (_dragElement != null || _dragging != null)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _finishLayoutDrag();
            if (_dragging != null) {
              setState(() {
                _dragging = null;
                _overTrash = false;
              });
            }
          });
        }
        final Widget controls = Visibility(
          visible: !_editing,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: _toolbar(upsideDown: upsideDown),
        );
        final Widget viewport = LayoutBuilder(
          builder: (context, viewportBounds) {
            final Size viewportSize = viewportBounds.biggest;
            Rect? shortcuts;
            if (!_editing &&
                !_pureView &&
                _dragging == null &&
                c.quickActions.isNotEmpty) {
              // Reserve the same text-scaled thickness for layout and avoidance.
              final double thickness =
                  14 +
                  math.max(
                    18.0,
                    MediaQuery.textScalerOf(context).scale(13) * 1.5,
                  );
              shortcuts = sideways
                  ? Rect.fromLTWH(
                      topOnRight ? viewportSize.width - 8 - thickness : 8,
                      12,
                      thickness,
                      math.max(0, viewportSize.height - 24),
                    )
                  : Rect.fromLTWH(
                      8,
                      upsideDown ? 6 : viewportSize.height - 6 - thickness,
                      math.max(0, viewportSize.width - 16),
                      thickness,
                    );
            }
            return Stack(
              fit: StackFit.expand,
              children: [
                ListenableBuilder(
                  listenable: c.frameTick,
                  builder: (context, _) =>
                      Center(child: _sceneArea(viewportSize, shortcuts)),
                ),
                if (!_editing && !_pureView) ...[
                  Positioned(
                    top: upsideDown ? null : 4,
                    bottom: upsideDown ? 4 : null,
                    left: 8,
                    right: 8,
                    child: Align(
                      alignment: upsideDown
                          ? Alignment.bottomRight
                          : (!sideways || topOnRight
                                ? Alignment.topLeft
                                : Alignment.topRight),
                      child: RotatedBox(
                        quarterTurns: uiTurns,
                        child: _badges(),
                      ),
                    ),
                  ),
                  if (shortcuts != null)
                    Positioned.fromRect(
                      rect: shortcuts,
                      child: RotatedBox(
                        quarterTurns: uiTurns,
                        child: _quickBar(),
                      ),
                    ),
                ],
              ],
            );
          },
        );
        final Widget page = Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: LayoutBuilder(
              builder: (context, bounds) => Stack(
                fit: StackFit.expand,
                children: [
                  Column(
                    verticalDirection: upsideDown
                        ? VerticalDirection.up
                        : VerticalDirection.down,
                    children: [
                      if (!_pureView)
                        SizedBox(
                          height: 44,
                          child: Visibility(
                            visible: !_editing,
                            child: Align(
                              alignment: upsideDown
                                  ? Alignment.centerLeft
                                  : Alignment.centerRight,
                              child: _editButton(),
                            ),
                          ),
                        ),
                      Expanded(child: viewport),
                      // Reserve the same space while editing.
                      if (!_pureView)
                        Visibility(
                          visible: !_editing,
                          maintainSize: true,
                          maintainAnimation: true,
                          maintainState: true,
                          child: RotatedBox(
                            quarterTurns: upsideDown ? 2 : 0,
                            child: _secondaryBar(),
                          ),
                        ),
                      if (!_pureView) controls,
                    ],
                  ),
                  if (_editing)
                    Positioned(
                      left: 4,
                      right: 4,
                      top: upsideDown ? null : 4,
                      bottom: upsideDown ? 4 : null,
                      child: IgnorePointer(
                        ignoring: draggingLayout,
                        child: AnimatedOpacity(
                          opacity: draggingLayout ? .12 : 1,
                          duration: const Duration(milliseconds: 140),
                          child: RotatedBox(
                            quarterTurns: uiTurns,
                            child: EditPanel(
                              dock: switch (uiTurns) {
                                1 => EditPanelDock.left,
                                3 => EditPanelDock.right,
                                _ => EditPanelDock.top,
                              },
                              maxWidth: sideways
                                  ? (bounds.maxHeight * .36).clamp(0.0, 360.0)
                                  : null,
                              maxHeight: sideways
                                  ? math.max(0, bounds.maxWidth - 8)
                                  : bounds.maxHeight * .36,
                              controller: c,
                              onDone: () {
                                c.setLayout(c.layout);
                                setState(() {
                                  _editing = false;
                                  _dragElement = null;
                                });
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
        return PopScope(
          canPop: !_pureView,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _pureView) _togglePureView();
          },
          child: page,
        );
      },
    );
  }

  Widget _editButton() => IconButton(
    tooltip: AppStrings.of(context).text('Arrange display'),
    onPressed: c.image == null || c.calibrationPending
        ? null
        : () {
            setState(() => _editing = true);
            _setKeyCapture(false);
          },
    icon: _turnControl(const _EditLayoutIcon()),
  );

  Widget _badges() => Wrap(
    spacing: 6,
    runSpacing: 4,
    children: [
      if (c.zoomFactor != 1)
        _Badge(
          color: _night(Colors.black54, const Color(0xFF4A1010)),
          text: _zoomLabel,
        ),
      if (capture.streaming)
        _Badge(
          color: _night(
            Colors.teal,
            const Color(0xFF7F1D1D),
          ).withValues(alpha: .75),
          text: capture.liveServer.hasViewers
              ? AppStrings.of(
                  context,
                ).text('LIVE · {0}', [capture.liveServer.viewerCount])
              : AppStrings.of(context).text('LIVE'),
        ),
      if (c.busy && c.streaming)
        _Badge(
          color: _night(Colors.blueGrey, const Color(0xFF7F1D1D)),
          text: c.status == 'Shutter correction…'
              ? AppStrings.of(context).text('Shutter…')
              : AppStrings.of(context).localizeStatus(c.status),
        ),
    ],
  );

  Widget _quickBar() {
    final AppStrings strings = AppStrings.of(context);
    final ScreenOrientationMode orientation = c.orientationMode;
    return SingleChildScrollView(
      key: const ValueKey('quick-actions'),
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 5,
        children: [
          for (final QuickAction action in c.quickActions)
            Builder(
              builder: (context) {
                final (
                  String label,
                  IconData? icon,
                  bool active,
                  VoidCallback tap,
                ) = switch (action) {
                  QuickAction.palette => (
                    strings.paletteName(c.palette.name),
                    null,
                    false,
                    () => c.setPalette(
                      Palette.all[(Palette.all.indexOf(c.palette) + 1) %
                          Palette.all.length],
                    ),
                  ),
                  QuickAction.enhanceMode => (
                    c.enhanceMode == EnhanceMode.off
                        ? strings.text('Off')
                        : c.enhanceMode.name.toUpperCase(),
                    Icons.auto_fix_high,
                    c.enhanceEnabled,
                    () => c.setEnhanceMode(
                      EnhanceMode.values[(c.enhanceMode.index + 1) %
                          EnhanceMode.values.length],
                    ),
                  ),
                  QuickAction.plateauHe => (
                    strings.quickActionName(action),
                    Icons.filter_hdr,
                    c.plateauHe,
                    () => c.setPlateauHe(!c.plateauHe),
                  ),
                  QuickAction.crosshair => (
                    strings.quickActionName(action),
                    Icons.gps_fixed,
                    c.layout.showCrosshair,
                    () => c.setLayout(
                      c.layout.copyWith(showCrosshair: !c.layout.showCrosshair),
                    ),
                  ),
                  QuickAction.orientation => (
                    strings.orientationName(orientation.name, short: true),
                    switch (orientation) {
                      ScreenOrientationMode.landscape =>
                        Icons.stay_current_landscape,
                      ScreenOrientationMode.portrait =>
                        Icons.stay_current_portrait,
                      ScreenOrientationMode.auto => Icons.screen_rotation_alt,
                    },
                    orientation != ScreenOrientationMode.auto,
                    () => c.setOrientationMode(
                      ScreenOrientationMode.values[(orientation.index + 1) %
                          ScreenOrientationMode.values.length],
                    ),
                  ),
                  QuickAction.fixedScale => (
                    strings.quickActionName(action),
                    Icons.thermostat,
                    c.fixedScale,
                    c.toggleScaleLock,
                  ),
                  QuickAction.zoom => (
                    _zoomLabel,
                    Icons.zoom_in,
                    c.zoomFactor != 1,
                    c.cycleZoom,
                  ),
                  QuickAction.focusAssist => (
                    strings.quickActionName(action),
                    Icons.center_focus_strong,
                    c.focusAssistEnabled,
                    () => c.setFocusAssistEnabled(!c.focusAssistEnabled),
                  ),
                  QuickAction.nightUi => (
                    strings.quickActionName(action),
                    Icons.dark_mode,
                    c.nightUi,
                    () => c.applySetting('nightUi', !c.nightUi),
                  ),
                };
                return _ChipButton(
                  key: ValueKey(action),
                  icon: icon,
                  label: label,
                  swatch: action == QuickAction.palette
                      ? PaletteSwatch(c.activePalette)
                      : null,
                  active: active,
                  activeColor: _accent,
                  capsule: true,
                  onPressed: tap,
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _sceneArea(Size viewportSize, Rect? shortcuts) {
    if (_pureView &&
        (!c.streaming || c.image == null || c.calibrationPending)) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: _togglePureView,
        child: const SizedBox.expand(),
      );
    }
    if (c.streaming && (c.image == null || c.calibrationPending)) {
      return RotatedBox(
        quarterTurns: c.effectiveUiTurns,
        child: const _Calibrating(),
      );
    }
    if (!_shadingHintChecked && c.streaming && c.image != null) {
      _shadingHintChecked = true;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _maybeShowShadingHint(),
      );
    }
    if (!c.streaming || c.image == null) {
      return RotatedBox(
        quarterTurns: c.effectiveUiTurns,
        child: _NoCamera(
          status: c.status,
          busy: c.busy,
          onRetry: c.busy ? null : c.autoConnect,
        ),
      );
    }
    final SceneData? data = buildScene(
      c,
      camera: camera,
      highlightedPointId: _dragging?.id,
      editing: _editing,
      pureView: _pureView,
    );
    if (data == null) return const CircularProgressIndicator();

    final Widget scene = AspectRatio(
      key: const ValueKey('thermal-image'),
      aspectRatio: data.aspectRatio,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints box) {
          final Size size = box.biggest;
          final Rect trash = Rect.fromCenter(
            center: switch (data.uiTurns) {
              1 => Offset(_trashSize, size.height / 2),
              2 => Offset(size.width / 2, _trashSize),
              3 => Offset(size.width - _trashSize, size.height / 2),
              _ => Offset(size.width / 2, size.height - _trashSize),
            },
            width: _trashSize,
            height: _trashSize,
          );

          (int, int) toSensor(Offset local) {
            final (double u, double v) = displayToSensor(
              (local.dx / size.width).clamp(0.0, 1.0),
              (local.dy / size.height).clamp(0.0, 1.0),
              data.quarterTurns,
              mirror: data.mirror,
            );
            final Offset sensor = data.crop.toSensor(u, v);
            return (
              (sensor.dx * data.sensorWidth).floor().clamp(
                0,
                data.sensorWidth - 1,
              ),
              (sensor.dy * data.sensorHeight).floor().clamp(
                0,
                data.sensorHeight - 1,
              ),
            );
          }

          MeasurePoint? pointNear(Offset local) {
            MeasurePoint? best;
            double bestDist = _grabRadius;
            for (final MeasurePoint p in c.measurePoints) {
              final Offset at = markerOffset(size, data, p.x, p.y);
              if (!(Offset.zero & size).contains(at)) continue;
              final double d = (at - local).distance;
              if (d < bestDist) {
                best = p;
                bestDist = d;
              }
            }
            return best;
          }

          void moveTo(Offset local) {
            final MeasurePoint? p = _dragging;
            if (p == null) return;
            final (int x, int y) = toSensor(local);
            c.moveMeasurePoint(p, x, y);
            final bool over = trash.inflate(8).contains(local);
            if (over != _overTrash) setState(() => _overTrash = over);
          }

          void endDrag() {
            final MeasurePoint? p = _dragging;
            if (p != null && _overTrash) c.removeMeasurePoint(p);
            setState(() {
              _dragging = null;
              _overTrash = false;
            });
          }

          void releasePointer(PointerEvent event) {
            _scenePointers.remove(event.pointer);
            _pointerStart = null;
          }

          Widget trackPointerStart(Widget child) => Listener(
            onPointerDown: (event) {
              _pointerStart = _scenePointers.isEmpty
                  ? event.localPosition
                  : null;
              _scenePointers.add(event.pointer);
            },
            onPointerUp: releasePointer,
            onPointerCancel: releasePointer,
            child: child,
          );

          if (_editing) {
            return trackPointerStart(
              GestureDetector(
                dragStartBehavior: DragStartBehavior.down,
                onScaleStart: (d) {
                  final Offset? at = _pointerStart;
                  if (d.pointerCount != 1 || at == null) return;
                  _dragCrop = data.crop;
                  final Offset crosshair = crosshairOffset(size, data);
                  String? hit;
                  if (data.layout.showCrosshair &&
                      (crosshair - at).distance <= _grabRadius) {
                    hit = 'crosshair';
                  } else if (data.layout.showClock &&
                      clockRect(size, data).inflate(14).contains(at)) {
                    hit = 'clock';
                  } else if (data.layout.showScale &&
                      scaleRect(size, data).inflate(14).contains(at)) {
                    hit = 'scale';
                  }
                  if (hit == null) return;
                  setState(() => _dragElement = hit);
                  _dragStartLocal = at;
                  _dragStartFraction = switch (hit) {
                    'clock' => c.layout.clockPos,
                    'scale' => c.layout.scalePos,
                    _ => Offset(
                      crosshair.dx / size.width,
                      crosshair.dy / size.height,
                    ),
                  };
                },
                onScaleUpdate: (d) {
                  if (d.pointerCount != 1) return;
                  final String? el = _dragElement;
                  if (el == null) return;
                  final Offset delta = d.localFocalPoint - _dragStartLocal;
                  if (el == 'crosshair') {
                    final (double u, double v) = displayToSensor(
                      _dragStartFraction.dx + delta.dx / size.width,
                      _dragStartFraction.dy + delta.dy / size.height,
                      data.quarterTurns,
                      mirror: data.mirror,
                    );
                    c.setLayout(
                      c.layout.copyWith(crosshairPos: _dragCrop.toSensor(u, v)),
                      persist: false,
                    );
                    return;
                  }
                  // Free space the fraction is relative to (element size and
                  // edge margin as used by the painter).
                  final Rect r = el == 'clock'
                      ? clockRect(size, data)
                      : scaleRect(size, data);
                  final double margin = el == 'clock'
                      ? 0
                      : 6 * size.shortestSide / 360;
                  final double freeW = size.width - 2 * margin - r.width;
                  final double freeH = size.height - 2 * margin - r.height;
                  final (double startX, double startY) = sensorToDisplay(
                    _dragStartFraction.dx,
                    _dragStartFraction.dy,
                    data.uiTurns,
                  );
                  final (double uiX, double uiY) = displayToSensor(
                    startX + (freeW > 0 ? delta.dx / freeW : 0),
                    startY + (freeH > 0 ? delta.dy / freeH : 0),
                    data.uiTurns,
                  );
                  final Offset pos = Offset(
                    snapFraction(uiX),
                    snapFraction(uiY),
                  );
                  c.setLayout(
                    el == 'clock'
                        ? c.layout.copyWith(clockPos: pos)
                        : c.layout.copyWith(scalePos: pos),
                    persist: false,
                  );
                },
                onScaleEnd: (_) => _finishLayoutDrag(),
                child: CustomPaint(size: size, painter: ScenePainter(data)),
              ),
            );
          }

          // The scene already rebuilds from frameTick, including this overlay.
          Rect? focusBar;
          if (!_pureView && _dragging == null && c.focusAssistEnabled) {
            final Offset sceneOrigin = Offset(
              (viewportSize.width - size.width) / 2,
              (viewportSize.height - size.height) / 2,
            );
            focusBar = focusBarPlacement(
              size,
              data,
              _focusBarSize,
              shortcuts: shortcuts?.shift(-sceneOrigin),
            );
          }
          return trackPointerStart(
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: DragStartBehavior.down,
              onDoubleTap: _togglePureView,
              onLongPressStart: _pureView
                  ? null
                  : (LongPressStartDetails d) {
                      MeasurePoint? p = pointNear(d.localPosition);
                      if (p == null) {
                        final (int x, int y) = toSensor(d.localPosition);
                        p = c.addMeasurePoint(x, y);
                        if (p == null) {
                          _toast(
                            AppStrings.of(context).text('At most {0} points', [
                              ProbeController.maxMeasurePoints,
                            ]),
                            '',
                          );
                          return;
                        }
                      }
                      setState(() => _dragging = p);
                    },
              onLongPressMoveUpdate: (LongPressMoveUpdateDetails d) =>
                  moveTo(d.localPosition),
              onLongPressEnd: (_) => endDrag(),
              onScaleStart: (d) {
                _startZoom = c.zoomFactor;
                if (d.pointerCount >= 2) _pointerStart = null;
                final Offset? start = _pointerStart;
                if (d.pointerCount != 1 || _pureView || start == null) return;
                final MeasurePoint? p = pointNear(start);
                if (p != null) setState(() => _dragging = p);
              },
              onScaleUpdate: (d) {
                if (d.pointerCount >= 2) {
                  _pointerStart = null;
                  c.setZoomFactor(_startZoom * d.scale);
                } else if (d.pointerCount == 1) {
                  moveTo(d.localFocalPoint);
                }
              },
              onScaleEnd: (d) {
                if (d.pointerCount == 0) {
                  _scenePointers.clear();
                  _pointerStart = null;
                  if (_dragging != null) endDrag();
                } else if (_dragging != null) {
                  // A second finger ended the one-finger point drag.
                  setState(() {
                    _dragging = null;
                    _overTrash = false;
                  });
                }
              },
              child: Stack(
                children: <Widget>[
                  Positioned.fill(
                    child: CustomPaint(painter: ScenePainter(data)),
                  ),
                  if (focusBar != null)
                    Positioned.fromRect(
                      rect: focusBar,
                      child: RotatedBox(
                        quarterTurns: data.uiTurns,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onDoubleTap: () {},
                          child: _focusBar(),
                        ),
                      ),
                    ),
                  if (!_pureView)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: _flash,
                          duration: _flash > 0
                              ? Duration.zero
                              : const Duration(milliseconds: 280),
                          curve: Curves.easeOut,
                          child: ColoredBox(
                            color: _night(
                              Colors.white,
                              const Color(0xFF7F1D1D),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (_dragging != null)
                    Positioned.fromRect(
                      rect: trash,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 120),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _overTrash
                              ? Colors.red.withValues(alpha: 0.85)
                              : Colors.black54,
                          border: Border.all(color: Colors.white70),
                        ),
                        child: RotatedBox(
                          quarterTurns: data.uiTurns,
                          child: const Icon(
                            Icons.delete_outline,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
    return scene;
  }

  Widget _focusBar() {
    final double ratio = c.focusRatio;
    final Color color = ratio >= .85
        ? _night(Colors.lightGreenAccent, const Color(0xFFEF5350))
        : ratio >= .70
        ? _night(Colors.amber, const Color(0xFFB71C1C))
        : _night(Colors.deepOrangeAccent, const Color(0xFF7F1D1D));
    return Material(
      color: Colors.black54,
      borderRadius: BorderRadius.circular(6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(width: 8),
          SizedBox(
            width: 84,
            height: 7,
            child: Stack(
              fit: StackFit.expand,
              children: [
                LinearProgressIndicator(
                  value: ratio,
                  color: color,
                  backgroundColor: _night(
                    Colors.white24,
                    const Color(0xFF4A1010),
                  ),
                  semanticsLabel: AppStrings.of(context).text('Focus assist'),
                ),
                Positioned(
                  left: 84 * .85,
                  width: 1,
                  top: 0,
                  bottom: 0,
                  child: ColoredBox(
                    color: _night(Colors.white, const Color(0xFFEF9A9A)),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: AppStrings.of(context).text('Reset focus peak'),
            onPressed: c.resetFocusPeak,
            iconSize: 16,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            visualDensity: VisualDensity.standard,
            style: const ButtonStyle(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            color: _night(Colors.white, const Color(0xFFEF9A9A)),
            icon: const Icon(Icons.restart_alt),
          ),
        ],
      ),
    );
  }

  void _finishLayoutDrag() {
    if (_dragElement == null) return;
    setState(() => _dragElement = null);
    c.setLayout(c.layout);
  }

  Widget _turnControl(Widget child) =>
      _TurningControl(turns: c.effectiveUiTurns, child: child);

  Future<void> _openSettings() async {
    _secondaryPage = true;
    _setKeyCapture(false);
    try {
      await c.applySecondaryPageOrientation();
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SettingsPage(
            controller: c,
            capture: capture,
            overlay: widget.overlay,
          ),
        ),
      );
    } finally {
      await c.applyViewerOrientation();
      _secondaryPage = false;
      if (mounted) _setKeyCapture(_canCaptureVolumeKeys);
    }
  }

  Widget _toolbar({required bool upsideDown}) {
    final textDirection = upsideDown ? TextDirection.rtl : TextDirection.ltr;
    final bool ready = c.streaming && c.image != null && !c.calibrationPending;
    final bool recording = capture.recording;
    final Duration d = capture.recordingDuration;
    final Color gold = nightColor(
      context,
      const Color(0xFFD4A84B),
      const Color(0xFFD32F2F),
    );

    Widget modeLabel(String text, bool video) {
      final bool selected = _videoMode == video;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _videoMode = video),
        child: SizedBox(
          width: 70,
          height: 58,
          child: Center(
            child: _turnControl(
              Text(
                text,
                style: TextStyle(
                  color: selected
                      ? gold
                      : _night(Colors.white70, const Color(0xFF7F1D1D)),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1.6,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final Widget modes = recording
        ? _turnControl(
            Text(
              '● ${d.inMinutes.toString().padLeft(2, '0')}:'
              '${(d.inSeconds % 60).toString().padLeft(2, '0')}',
              style: const TextStyle(color: Colors.redAccent, fontSize: 15),
            ),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            textDirection: textDirection,
            children: [
              modeLabel(AppStrings.of(context).text('PHOTO'), false),
              modeLabel(AppStrings.of(context).text('VIDEO'), true),
            ],
          );
    final List<Widget> buttons = [
      _ToolButton(
        icon: Icons.shutter_speed,
        label: AppStrings.of(context).text('Shutter'),
        onPressed: ready && !c.busy && c.canTriggerShutter
            ? c.runShutterCorrection
            : null,
      ),
      _ReleaseButton(
        mode: recording
            ? _ReleaseMode.recording
            : (_videoMode ? _ReleaseMode.video : _ReleaseMode.photo),
        onPressed: ready || recording ? _release : null,
      ),
      _ToolButton(
        icon: Icons.settings,
        label: AppStrings.of(context).text('Settings'),
        onPressed: _openSettings,
      ),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      verticalDirection: upsideDown
          ? VerticalDirection.up
          : VerticalDirection.down,
      children: [
        SizedBox(height: 58, child: Center(child: modes)),
        Row(
          textDirection: textDirection,
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: buttons.map(_turnControl).toList(),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

class _TurningControl extends StatefulWidget {
  const _TurningControl({required this.turns, required this.child});

  final int turns;
  final Widget child;

  @override
  State<_TurningControl> createState() => _TurningControlState();
}

class _TurningControlState extends State<_TurningControl> {
  late int _turns = widget.turns == 3 ? -1 : widget.turns;

  @override
  void didUpdateWidget(covariant _TurningControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    _turns += (widget.turns - _turns + 2) % 4 - 2;
  }

  @override
  Widget build(BuildContext context) => AnimatedRotation(
    turns: _turns / 4,
    duration: const Duration(milliseconds: 200),
    curve: Curves.easeOut,
    child: widget.child,
  );
}

enum _ReleaseMode { photo, video, recording }

/// The big round release button, styled after phone camera apps: white for
/// photos, red dot for video, red square to stop a recording.
class _ReleaseButton extends StatefulWidget {
  const _ReleaseButton({required this.mode, required this.onPressed});

  final _ReleaseMode mode;
  final VoidCallback? onPressed;

  @override
  State<_ReleaseButton> createState() => _ReleaseButtonState();
}

class _ReleaseButtonState extends State<_ReleaseButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final Color gold = nightColor(
      context,
      const Color(0xFFD4A84B),
      const Color(0xFFD32F2F),
    );
    const Color red = Color(0xFFD9342B);
    final bool enabled = widget.onPressed != null;
    final _ReleaseMode mode = widget.mode;
    final Color photo = nightColor(
      context,
      Colors.white,
      const Color(0xFFB71C1C),
    );
    final Color ring = mode == _ReleaseMode.photo ? photo : gold;
    final Widget inner = switch (mode) {
      _ReleaseMode.photo => Container(
        key: const ValueKey<String>('photo'),
        width: 58,
        height: 58,
        decoration: BoxDecoration(color: photo, shape: BoxShape.circle),
      ),
      _ReleaseMode.video => Container(
        key: const ValueKey<String>('video'),
        width: 54,
        height: 54,
        decoration: const BoxDecoration(color: red, shape: BoxShape.circle),
      ),
      _ReleaseMode.recording => Container(
        key: const ValueKey<String>('stop'),
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: red,
          borderRadius: BorderRadius.circular(5),
        ),
      ),
    };

    return Semantics(
      button: true,
      label: switch (mode) {
        _ReleaseMode.photo => AppStrings.of(context).text('Take photo'),
        _ReleaseMode.video => AppStrings.of(context).text('Start video'),
        _ReleaseMode.recording => AppStrings.of(context).text('Stop video'),
      },
      child: GestureDetector(
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapUp: enabled ? (_) => setState(() => _down = false) : null,
        onTapCancel: () => setState(() => _down = false),
        onTap: widget.onPressed,
        child: AnimatedOpacity(
          opacity: enabled ? 1 : 0.35,
          duration: const Duration(milliseconds: 150),
          child: AnimatedScale(
            scale: _down ? 0.88 : 1,
            duration: const Duration(milliseconds: 90),
            child: Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: ring, width: 3),
              ),
              alignment: Alignment.center,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 160),
                transitionBuilder: (Widget child, Animation<double> a) =>
                    ScaleTransition(scale: a, child: child),
                child: inner,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null;
    final Color fg = nightColor(
      context,
      enabled ? Colors.white : Colors.white24,
      enabled ? const Color(0xFFB71C1C) : const Color(0xFF7F1D1D),
    );
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onPressed,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, color: fg, size: 30),
            const SizedBox(height: 2),
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(color: fg, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.color, required this.text});

  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: nightColor(context, Colors.white, const Color(0xFFD32F2F)),
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Shown from connecting until the first shutter correction is done, so the
/// raw, striped sensor image never appears.
class _Calibrating extends StatelessWidget {
  const _Calibrating();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SizedBox.square(
            dimension: 48,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
          SizedBox(height: 16),
          Text(
            AppStrings.of(context).text('Calibrating camera…'),
            style: TextStyle(
              color: nightColor(
                context,
                Colors.white70,
                const Color(0xFFB71C1C),
              ),
              fontSize: 16,
            ),
          ),
          SizedBox(height: 4),
          Text(
            AppStrings.of(context).text('This takes a few seconds'),
            style: TextStyle(
              color: nightColor(
                context,
                Colors.white38,
                const Color(0xFF7F1D1D),
              ),
              fontSize: 13,
            ),
          ),
        ],
      ),
    );
  }
}

class _NoCamera extends StatelessWidget {
  const _NoCamera({required this.status, required this.busy, this.onRetry});

  final String status;
  final bool busy;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            Icons.usb,
            color: nightColor(context, Colors.white38, const Color(0xFF7F1D1D)),
            size: 48,
          ),
          const SizedBox(height: 12),
          Text(
            status == 'Not connected'
                ? AppStrings.of(context).text('Plug in the camera')
                : AppStrings.of(context).localizeStatus(status),
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, fontSize: 16),
          ),
          const SizedBox(height: 12),
          if (busy)
            const CircularProgressIndicator()
          else
            OutlinedButton(
              onPressed: onRetry,
              child: Text(AppStrings.of(context).text('Connect')),
            ),
        ],
      ),
    );
  }
}

class _ChipButton extends StatelessWidget {
  const _ChipButton({
    super.key,
    this.icon,
    this.swatch,
    this.capsule = false,
    required this.label,
    required this.onPressed,
    this.active = false,
    this.activeColor = Colors.redAccent,
  });

  final IconData? icon;
  final Widget? swatch;
  final bool capsule;
  final String label;
  final VoidCallback? onPressed;
  final bool active;
  final Color activeColor;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null;
    final Color fg = active && capsule
        ? Colors.black
        : nightColor(
            context,
            enabled ? Colors.white : Colors.white30,
            enabled ? const Color(0xFFB71C1C) : const Color(0xFF7F1D1D),
          );
    final radius = BorderRadius.circular(capsule ? 18 : 6);
    return Material(
      color: active
          ? activeColor.withValues(alpha: 0.85)
          : nightColor(context, const Color(0xB3161619), Colors.black87),
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (icon != null) Icon(icon, size: 18, color: fg),
              if (swatch != null) swatch!,
              if (icon != null || swatch != null) const SizedBox(width: 6),
              Text(label, style: TextStyle(color: fg, fontSize: 13)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Gear with a small pencil: "arrange the display".
class _EditLayoutIcon extends StatelessWidget {
  const _EditLayoutIcon();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: 28,
      height: 28,
      child: Stack(
        children: <Widget>[
          Positioned(
            left: 0,
            top: 0,
            child: Icon(
              Icons.settings_outlined,
              color: Colors.white70,
              size: 22,
            ),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black,
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: EdgeInsets.all(1),
                child: Icon(Icons.edit, color: Color(0xFFD4A84B), size: 13),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
