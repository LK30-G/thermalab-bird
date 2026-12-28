import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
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
import 'rear_probe.dart';
import 'night_ui.dart';
import 'ui_tokens.dart';
import 'quick_actions.dart';
import 'scene_builder.dart';
import 'settings_page.dart';
import 'app_strings.dart';

/// Main screen: the thermal image with its overlays, and configurable shortcuts.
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

  late final RearProbeController _rearProbe;
  bool _calibratingGuide = false;
  bool _draggingDualGuide = false;
  String? _lastRearError;

  bool get _hasDualCameraShortcut =>
      c.primaryToolbarAction == QuickAction.dualCamera ||
      c.quickActions.contains(QuickAction.dualCamera);

  void _lockGuide() {
    if (!_calibratingGuide) return;
    _calibratingGuide = _draggingDualGuide = false;
    unawaited(c.setDualGuidePos(c.dualGuidePos));
  }

  void _guardRear() {
    if (!_secondaryPage && _rearProbe.running && !_hasDualCameraShortcut) {
      _rearProbe.stop();
    }
    if (!c.dualCenterGuide || !_rearProbe.rearMain) _lockGuide();
  }

  void _rearChanged() {
    _guardRear();
    final error = _rearProbe.error;
    if (error == _lastRearError) return;
    _lastRearError = error;
    if (error != null) {
      _toast(AppStrings.of(context).text(error), '');
    }
  }

  void _toggleCalibration() {
    if (!_rearProbe.rearMain) _rearProbe.swap();
    setState(() {
      if (_calibratingGuide) {
        _lockGuide();
      } else {
        _calibratingGuide = true;
      }
    });
  }

  QuickAction? _menu;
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
    _rearProbe = RearProbeController(controller: c);
    c.addListener(_guardRear);
    _rearProbe.addListener(_rearChanged);
    final binding = WidgetsBinding.instance;
    _foreground =
        binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    if (!_foreground) c.setUsbForeground(false);
    capture.addListener(_tasksChanged);
    capture.csv.addListener(_tasksChanged);
    c.rawCapture.addListener(_rawChanged);
    c.updateLifecycle(
      binding.lifecycleState,
      active: capture.needsThermalFrames,
    );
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

  void _tasksChanged() =>
      c.updateLifecycle(null, active: capture.needsThermalFrames);

  void _rawChanged() {
    _tasksChanged();
    final raw = c.rawCapture;
    if (!mounted || raw.busy) return;
    final l = AppStrings.of(context);
    final saved = raw.last;
    _toast(
      null,
      raw.error != null || saved == null
          ? l.text('RAW save failed')
          : l.text('{0} · {1} frames', [
              saved.path.split('/').last,
              saved.count,
            ]),
    );
  }

  void _rawAction(bool sequence) {
    if (c.rawCapture.recording) {
      unawaited(c.rawCapture.stop());
    } else if (!c.rawCapture.busy && !c.startRaw(sequence: sequence)) {
      _toast(null, 'Connect a camera and wait for live frames');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    _foreground = state == AppLifecycleState.resumed;
    c.setUsbForeground(_foreground);
    c.updateLifecycle(state, active: capture.needsThermalFrames);
    _setKeyCapture(_canCaptureVolumeKeys);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    capture.removeListener(_tasksChanged);
    capture.csv.removeListener(_tasksChanged);
    c.rawCapture.removeListener(_rawChanged);
    unawaited(c.rawCapture.stop());
    _setKeyCapture(false);
    _keys.setMethodCallHandler(null);
    c.removeListener(_guardRear);
    _rearProbe.removeListener(_rearChanged);
    _lockGuide();
    _rearProbe.dispose();
    _hintTimer?.cancel();
    if (_immersive) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    capture.pureView = false;
    super.dispose();
  }

  Timer? _hintTimer;
  bool _immersive = false;
  bool _hint = false;

  void _togglePureView() {
    _hintTimer?.cancel();
    setState(() {
      _menu = null;
      capture.pureView = _pureView = !_pureView;
      _hint = _pureView;
    });
    if (_pureView) {
      _hintTimer = Timer(const Duration(milliseconds: 1500), () {
        if (mounted) setState(() => _hint = false);
      });
    }
    if (_immersive || (_pureView && c.immersivePure)) {
      _immersive = _pureView;
      SystemChrome.setEnabledSystemUIMode(
        _immersive ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
    }
  }

  Color _night(Color normal, Color dim) => nightColor(context, normal, dim);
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
          icon: camera.enabled ? Symbols.layers_rounded : Symbols.layers_rounded,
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
          icon: csv.recording ? Symbols.pause_rounded : Symbols.fiber_manual_record_rounded,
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
            icon: Symbols.ios_share_rounded,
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
    HapticFeedback.lightImpact();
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
        c.rawCapture,
        camera,
        _rearProbe,
      ]),
      builder: (context, _) {
        _setKeyCapture(_canCaptureVolumeKeys);
        final int uiTurns = c.effectiveUiTurns;
        final bool sideways = uiTurns.isOdd;
        final bool upsideDown = uiTurns == 2;
        final bool sceneReady =
            c.streaming && c.image != null && !c.calibrationPending;
        final bool draggingLayout =
            (_dragElement != null && sceneReady) || _draggingDualGuide;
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
        final Widget viewport = ListenableBuilder(
          listenable: Listenable.merge([c.frameTick, c.overlayTick]),
          builder: (context, _) => Center(child: _sceneArea()),
        );
        final Widget page = Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: LayoutBuilder(
              builder: (context, bounds) => Stack(
                key: _viewerKey,
                fit: StackFit.expand,
                children: [
                  Column(
                    verticalDirection: upsideDown
                        ? VerticalDirection.up
                        : VerticalDirection.down,
                    children: [
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Column(
                              verticalDirection: upsideDown
                                  ? VerticalDirection.up
                                  : VerticalDirection.down,
                              children: [
                                if (!_pureView)
                                  _topBar(
                                    uiTurns,
                                    showInstruments:
                                        sceneReady && _dragging == null,
                                  ),
                                Expanded(
                                  child: ListenableBuilder(
                                    listenable: c.overlayTick,
                                    builder: (context, _) => RearProbeView(
                                      probe: _rearProbe,
                                      showCenterGuide: c.dualCenterGuide,
                                      guidePos: c.dualGuidePos,
                                      calibratingGuide: _calibratingGuide,
                                      tapToFocusEnabled: !_editing,
                                      onGuidePosChanged: (pos) => c
                                          .setDualGuidePos(pos, persist: false),
                                      onGuidePosCommitted: (pos) =>
                                          c.setDualGuidePos(pos),
                                      onGuideDraggingChanged: (dragging) =>
                                          setState(
                                            () => _draggingDualGuide = dragging,
                                          ),
                                      onTogglePureView: _editing
                                          ? null
                                          : _togglePureView,
                                      turns: uiTurns,
                                      controls: !_editing && !_pureView,
                                      thermal: viewport,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (_menu case final action?) ...[
                              Positioned.fill(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: _closeMenu,
                                ),
                              ),
                              CustomSingleChildLayout(
                                delegate: _MenuPosition(
                                  _anchorX,
                                  upsideDown,
                                  paletteExtent: action == QuickAction.palette
                                      ? (sideways
                                            ? _optionHeight
                                            : _paletteWidth)
                                      : null,
                                ),
                                child: RotatedBox(
                                  quarterTurns: uiTurns,
                                  child: _watchZoom(
                                    action,
                                    () => _actionStrip(action, sceneReady),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (!_pureView)
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _menu == null ? null : _closeMenu,
                          child: IgnorePointer(
                            ignoring: _menu != null,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              verticalDirection: upsideDown
                                  ? VerticalDirection.up
                                  : VerticalDirection.down,
                              children: [
                                _quickBar(sceneReady, upsideDown: upsideDown),
                                // Reserve the same space while editing.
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
                                controls,
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (_hint)
                    IgnorePointer(
                      child: Align(
                        alignment: const Alignment(0, .78),
                        child: RotatedBox(
                          quarterTurns: uiTurns,
                          child: _Badge(
                            color: Colors.black54,
                            text: AppStrings.of(context).text(
                              _rearProbe.rearMain
                                  ? 'Tap exit or Back'
                                  : 'Double-tap or Back to exit',
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (_editing)
                    Positioned(
                      left: 4,
                      right: 4,
                      top: uiTurns == 0 ? null : 4,
                      bottom: uiTurns == 0 ? 4 : null,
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
                                _ => EditPanelDock.bottom,
                              },
                              maxWidth: sideways
                                  ? (bounds.maxHeight * .36).clamp(0.0, 360.0)
                                  : null,
                              maxHeight: sideways
                                  ? math.max(0, bounds.maxWidth - 8)
                                  : math.min(200.0, bounds.maxHeight * .36),
                              controller: c,
                              dualRunning: _rearProbe.running,
                              calibrating: _calibratingGuide,
                              onCalibrate: _rearProbe.firstMs == null
                                  ? null
                                  : _toggleCalibration,
                              onDone: _finishEditing,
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
          canPop: _menu == null && !_pureView && !_editing,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (_menu != null) {
              _closeMenu();
            } else if (_editing) {
              _finishEditing();
            } else if (_pureView) {
              _togglePureView();
            }
          },
          child: page,
        );
      },
    );
  }

  void _finishEditing() {
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    _lockGuide();
    unawaited(c.setLayout(c.layout));
    setState(() {
      _editing = false;
      _dragElement = null;
    });
  }

  Widget _editButton() => IconButton(
    style: IconButton.styleFrom(
      backgroundColor: BirdUiTokens.of(context).well,
      disabledBackgroundColor: BirdUiTokens.of(context).well,
    ),
    tooltip: AppStrings.of(context).text('Arrange display'),
    onPressed: (c.image == null || c.calibrationPending) && !_rearProbe.running
        ? null
        : () {
            setState(() {
              _menu = null;
              _editing = true;
            });
            _setKeyCapture(false);
          },
    icon: _turnControl(
      Icon(
        Symbols.tune_rounded,
        color: _night(Colors.white70, instrumentNightInk),
      ),
    ),
  );

  Widget _topBar(int turns, {required bool showInstruments}) => Visibility(
    visible: !_editing,
    maintainSize: true,
    maintainAnimation: true,
    maintainState: true,
    child: SizedBox(
      key: const ValueKey('top-bar'),
      height: 80,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final flip = turns == 2;
            final inset = math.max(52.0, (bounds.maxWidth - 232) / 2);
            return Stack(
              alignment: Alignment.center,
              children: [
                Positioned(
                  left: flip ? null : 0,
                  right: flip ? 0 : null,
                  width: inset - 4,
                  top: 2,
                  bottom: 2,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: ListenableBuilder(
                      listenable: c.overlayTick,
                      builder: (_, _) => _badges(turns),
                    ),
                  ),
                ),
                if (showInstruments)
                  Positioned.fill(
                    left: inset,
                    right: inset,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: ListenableBuilder(
                        listenable: Listenable.merge([
                          c.frameTick,
                          c.overlayTick,
                        ]),
                        builder: (context, _) {
                          final scale = c.layout.showScale && !c.coldPreview;
                          return _hud(
                            turns,
                            bounds.maxWidth - 2 * inset,
                            scale && (turns.isOdd || c.marginScale),
                          );
                        },
                      ),
                    ),
                  ),
                Align(
                  alignment: flip
                      ? Alignment.centerLeft
                      : Alignment.centerRight,
                  child: SizedBox.square(dimension: 42, child: _editButton()),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );

  Widget _hud(int turns, double height, bool scale) {
    final focus = c.focusAssistEnabled;
    if (!scale && !focus) return const SizedBox.shrink();
    final vertical = turns.isOdd;
    final axis = vertical ? Axis.vertical : Axis.horizontal;
    final thickness = scale && focus ? 72.0 : 44.0;
    final length = (height - (vertical ? 54 : 76)).clamp(80.0, 170.0);
    final ink = _night(Colors.white, instrumentNightInk);
    Widget temperature(double value) => FittedBox(
      fit: BoxFit.scaleDown,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 34),
        child: Text(
          '${value.toStringAsFixed(1)}°',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: ink,
            fontSize: 11,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
    return RotatedBox(
      key: ValueKey(vertical ? 'landscape-hud' : 'portrait-hud'),
      quarterTurns: turns,
      child: Container(
        width: vertical ? thickness : height,
        height: vertical ? height : thickness,
        decoration: BoxDecoration(
          color: BirdUiTokens.of(context).low,
          borderRadius: BirdUiTokens.hudRadius,
          border: Border.all(color: BirdUiTokens.of(context).line),
        ),
        child: Flex(
          direction: vertical ? Axis.horizontal : Axis.vertical,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (scale)
              Expanded(
                child: Flex(
                  direction: axis,
                  key: ValueKey(
                    vertical ? 'margin-scale-bar' : 'portrait-scale',
                  ),
                  children: [
                    Expanded(
                      child: Center(
                        child: temperature(vertical ? c.scaleHigh : c.scaleLow),
                      ),
                    ),
                    Container(
                      key: const ValueKey('hud-temperature-track'),
                      width: vertical ? instrumentTrackWidth : length,
                      height: vertical ? length : instrumentTrackWidth,
                      decoration: BoxDecoration(
                        borderRadius: pillRadius,
                        gradient: LinearGradient(
                          begin: vertical
                              ? Alignment.topCenter
                              : Alignment.centerRight,
                          end: vertical
                              ? Alignment.bottomCenter
                              : Alignment.centerLeft,
                          colors: colourScaleStops(
                            c.activePalette,
                          ).map(BirdUiTokens.of(context).paletteInk).toList(),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Center(
                        child: temperature(vertical ? c.scaleLow : c.scaleHigh),
                      ),
                    ),
                  ],
                ),
              ),
            if (focus) Expanded(child: _focusBar(turns, length: length)),
          ],
        ),
      ),
    );
  }

  Widget _badges(int turns) {
    final badges = <Widget>[
      if (c.coldPreview)
        _Badge(
          color: _night(const Color(0xFF155165), const Color(0xFF7F1D1D)),
          text: AppStrings.of(context).text(
            c.coldShutterFailed
                ? 'Temperatures paused · retry shutter'
                : 'Cold preview · temperatures paused',
          ),
        ),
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
    ];
    if (badges.isEmpty && c.streaming) {
      final ui = BirdUiTokens.of(context);
      badges.add(
        Container(
          key: const ValueKey('fps-badge'),
          decoration: BoxDecoration(color: ui.well, borderRadius: pillRadius),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Symbols.circle_rounded,
                fill: 1,
                color: c.streamStalled
                    ? _night(Colors.amber, instrumentNightInk)
                    : ui.online,
                size: 6,
              ),
              const SizedBox(width: 4),
              ListenableBuilder(
                listenable: c.frameTick,
                builder: (_, _) => Text(
                  '${c.fps.round()}Hz',
                  style: const TextStyle(fontSize: 10, fontFeatures: digits),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      textDirection: turns == 2 ? TextDirection.rtl : TextDirection.ltr,
      spacing: 4,
      children: [
        for (final badge in badges)
          if (turns.isOdd)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 50, maxHeight: 80),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: RotatedBox(quarterTurns: turns, child: badge),
              ),
            )
          else
            RotatedBox(quarterTurns: turns, child: badge),
      ],
    );
  }

  ({
    String label,
    IconData? icon,
    Widget? swatch,
    bool active,
    VoidCallback? tap,
  })
  _describeAction(
    QuickAction action, {
    required bool ready,
    bool short = false,
    bool inStrip = false,
  }) {
    final strings = AppStrings.of(context);
    final orientation = c.orientationMode;
    final name = short
        ? strings.quickActionShortName(action)
        : strings.quickActionName(action);
    final (String label, bool active, VoidCallback? tap) = switch (action) {
      QuickAction.palette => (
        short ? name : strings.paletteName(c.palette.name),
        false,
        () => c.setPalette(
          Palette.all[(Palette.all.indexOf(c.palette) + 1) %
              Palette.all.length],
        ),
      ),
      QuickAction.enhanceMode => (
        strings.enhanceLabel(c.enhanceMode, compact: true),
        c.enhanceEnabled,
        () => c.setEnhanceMode(
          EnhanceMode.values[(c.enhanceMode.index + 1) %
              EnhanceMode.values.length],
        ),
      ),
      QuickAction.plateauHe => (
        name,
        c.plateauHe,
        () => c.setPlateauHe(!c.plateauHe),
      ),
      QuickAction.crosshair => (
        name,
        c.layout.showCrosshair,
        () => c.setLayout(
          c.layout.copyWith(showCrosshair: !c.layout.showCrosshair),
        ),
      ),
      QuickAction.orientation => (
        short && orientation != ScreenOrientationMode.auto
            ? name
            : strings.orientationName(orientation.name, short: true),
        orientation != ScreenOrientationMode.auto,
        () => c.setOrientationMode(
          ScreenOrientationMode.values[(orientation.index + 1) %
              ScreenOrientationMode.values.length],
        ),
      ),
      QuickAction.fixedScale => (name, c.fixedScale, c.toggleScaleLock),
      QuickAction.zoom => (_zoomLabel, c.zoomFactor != 1, c.cycleZoom),
      QuickAction.focusAssist => (
        name,
        c.focusAssistEnabled,
        () => c.setFocusAssistEnabled(!c.focusAssistEnabled),
      ),
      QuickAction.nightUi => (
        name,
        c.nightUi,
        () => c.applySetting('nightUi', !c.nightUi),
      ),
      QuickAction.highlight => (
        c.highlightSpan > 0
            ? strings.text('Hi {0}%', [(c.highlightSpan * 100).round()])
            : name,
        c.highlightSpan > 0,
        c.toggleHighlight,
      ),
      QuickAction.dualCamera => (
        _rearProbe.busy ? strings.text('Starting…') : name,
        _rearProbe.running,
        _rearProbe.toggle,
      ),
      QuickAction.rawCapture => (
        c.rawCapture.recording ? '■ RAW' : name,
        c.rawCapture.recording,
        () => _rawAction(false),
      ),
      QuickAction.shutter => (
        name,
        false,
        ready && !c.busy && c.canTriggerShutter ? c.runShutterCorrection : null,
      ),
    };
    return (
      label: label,
      icon: action == QuickAction.palette ? null : action.icon,
      swatch: short && action == QuickAction.palette
          ? PaletteSwatch(c.activePalette)
          : null,
      active: active,
      tap: tap == null
          ? null
          : () {
              if (!inStrip) {
                HapticFeedback.selectionClick();
              }
              tap();
            },
    );
  }

  static const _optionHeight = 46.0;
  static const _paletteWidth = 76.0;
  static const _tileSize = 60.0;
  static const _halo = 6.0;
  Widget _quickBar(bool ready, {required bool upsideDown}) {
    if (c.quickActions.isEmpty) return const SizedBox.shrink();
    return Visibility(
      visible: !_editing,
      maintainSize: true,
      maintainAnimation: true,
      maintainState: true,
      child: SizedBox(
        height: _tileSize + 2 * _halo,
        child: LayoutBuilder(
          builder: (context, bounds) => SingleChildScrollView(
            key: const ValueKey('quick-actions'),
            scrollDirection: Axis.horizontal,
            reverse: upsideDown,
            padding: const EdgeInsets.symmetric(horizontal: _halo),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: bounds.maxWidth - 2 * _halo,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                textDirection: upsideDown
                    ? TextDirection.rtl
                    : TextDirection.ltr,
                spacing: c.quickActions.length == 5
                    ? ((bounds.maxWidth - 2 * _halo - 5 * _tileSize) / 4).clamp(
                        2.0,
                        8.0,
                      )
                    : BirdUiTokens.gap,
                children: [
                  for (final action in c.quickActions)
                    AnimatedOpacity(
                      duration: BirdUiTokens.motion,
                      opacity:
                          _menu == null || (!_primaryMenu && _menu == action)
                          ? 1
                          : .72,
                      child: _quickTile(action, ready),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _watchZoom(QuickAction action, Widget Function() build) {
    if (action != QuickAction.zoom) return build();
    return ListenableBuilder(
      listenable: c.overlayTick,
      builder: (context, _) => build(),
    );
  }

  final _viewerKey = GlobalKey();
  double _anchorX = 0;
  bool _primaryMenu = false;
  void _actionMenu(
    BuildContext source,
    QuickAction action, {
    bool primary = false,
  }) {
    final tile = source.findRenderObject()! as RenderBox;
    _anchorX = tile
        .localToGlobal(
          tile.size.center(Offset.zero),
          ancestor: _viewerKey.currentContext!.findRenderObject(),
        )
        .dx;
    _primaryMenu = primary;
    HapticFeedback.mediumImpact();
    if (action == QuickAction.rawCapture) {
      _rawAction(true);
      return;
    }
    setState(() => _menu = action);
  }

  void _closeMenu() {
    if (_menu != null) setState(() => _menu = null);
  }

  Widget _actionStrip(QuickAction action, bool ready) {
    final strings = AppStrings.of(context);
    final item = _describeAction(action, ready: ready, inStrip: true);
    final ink = _night(Colors.white, instrumentNightInk);
    final ui = BirdUiTokens.of(context);
    final accent = ui.accent;
    final turns = c.effectiveUiTurns;
    final vertical = turns.isOdd;
    final rows = <Widget>[];
    final colors = <Widget>[];

    void option(
      String label,
      bool selected,
      VoidCallback? apply, {
      Widget? preview,
    }) {
      rows.add(
        Semantics(
          selected: selected,
          button: true,
          child: InkWell(
            borderRadius: chipRadius,
            onTap: apply == null
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    apply();
                  },
            child: AnimatedContainer(
              duration: BirdUiTokens.motion,
              curve: BirdUiTokens.curve,
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 5),
              width: action == QuickAction.palette
                  ? _paletteWidth
                  : vertical
                  ? 72
                  : null,
              height: _optionHeight,
              constraints: BoxConstraints(
                minWidth: 48,
                maxWidth: !vertical && action == QuickAction.crosshair
                    ? 62
                    : double.infinity,
              ),
              decoration: BoxDecoration(
                borderRadius: chipRadius,
                color: selected ? ui.chip : ui.raised,
                border: Border.all(
                  color: selected ? accent : Colors.transparent,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (preview != null) preview,
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 12,
                        color: apply == null
                            ? ink.withValues(alpha: .4)
                            : selected
                            ? accent
                            : ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    void toggle() {
      for (final on in [true, false]) {
        option(
          strings.text(on ? 'On' : 'Off'),
          item.active == on,
          item.active == on ? () {} : item.tap,
        );
      }
    }

    switch (action) {
      case QuickAction.palette:
        for (final p in Palette.all) {
          final swatch = PaletteSwatch(
            p,
            width: 64,
            borderColor: ink.withValues(alpha: .2),
          );
          option(
            strings.paletteName(p.name),
            c.palette == p,
            () => c.setPalette(p),
            preview: swatch,
          );
        }
      case QuickAction.enhanceMode:
        for (final mode in EnhanceMode.values) {
          option(
            strings.enhanceLabel(mode),
            c.enhanceMode == mode,
            () => c.setEnhanceMode(mode),
          );
        }
      case QuickAction.highlight:
        toggle();
        for (final percent in [5, 10, 15, 20, 30]) {
          option(
            '$percent%',
            c.highlightSpan == percent / 100,
            () => c.setHighlightSpan(percent / 100),
          );
        }
      case QuickAction.zoom:
        for (int i = 1; i <= 4; i++) {
          final zoom = i.toDouble();
          option('$i×', c.zoomFactor == zoom, () => c.setZoomFactor(zoom));
        }
      case QuickAction.orientation:
        for (final mode in ScreenOrientationMode.values) {
          option(
            strings.orientationName(mode.name),
            c.orientationMode == mode,
            () => c.setOrientationMode(mode),
          );
        }
      case QuickAction.crosshair:
        rows.add(
          Container(
            key: const ValueKey('aim-switch'),
            decoration: BoxDecoration(color: ui.low, borderRadius: pillRadius),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final on in [true, false])
                  Semantics(
                    selected: item.active == on,
                    button: true,
                    child: InkWell(
                      borderRadius: pillRadius,
                      onTap: () {
                        if (on != item.active) {
                          HapticFeedback.selectionClick();
                          item.tap?.call();
                        }
                      },
                      child: AnimatedContainer(
                        duration: BirdUiTokens.motion,
                        curve: BirdUiTokens.curve,
                        width: 36,
                        height: 40,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          borderRadius: pillRadius,
                          color: on == item.active ? ui.chip : null,
                          border: Border.fromBorderSide(
                            on == item.active
                                ? ui.activeBorder
                                : BorderSide.none,
                          ),
                        ),
                        child: Text(
                          strings.isZh ? (on ? '开' : '关') : (on ? 'On' : 'Off'),
                          style: TextStyle(
                            fontSize: 12,
                            color: on == item.active ? accent : ink,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );

        for (final style in CrosshairStyle.values) {
          final selected = c.layout.crosshairStyle == style;
          option(
            strings.isZh
                ? const ['圆点', '十字点', '纯十字', '空心环'][style.index]
                : style.label,
            selected,
            () => c.setLayout(
              c.layout.copyWith(showCrosshair: true, crosshairStyle: style),
            ),
            preview: CustomPaint(
              key: ValueKey(style),
              size: const Size.square(16),
              painter: _AimPreview(style, selected ? accent : ink),
            ),
          );
        }
        colors.add(
          SizedBox(
            width: 44,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                strings.isZh ? '配色' : 'Color',
                style: TextStyle(
                  fontSize: 11,
                  color: ink.withValues(alpha: .6),
                ),
              ),
            ),
          ),
        );
        for (final color in CrosshairColor.values) {
          final selected = color == c.layout.crosshairColor;
          colors.add(
            Semantics(
              label: strings.text(color.label),
              selected: selected,
              button: true,
              child: InkWell(
                key: ValueKey(color),
                onTap: () {
                  HapticFeedback.selectionClick();
                  c.setLayout(
                    c.layout.copyWith(
                      showCrosshair: true,
                      crosshairColor: color,
                    ),
                  );
                },
                child: SizedBox.square(
                  dimension: 44,
                  child: Center(
                    child: AnimatedContainer(
                      duration: BirdUiTokens.motion,
                      curve: BirdUiTokens.curve,
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: selected ? ink : Colors.transparent,
                          width: 2,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: c.nightUi
                          ? Container(
                              width: 20,
                              height: 20,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: accent,
                                shape: BoxShape.circle,
                              ),
                              child: Text(
                                strings.isZh
                                    ? const [
                                        '青',
                                        '绿',
                                        '白',
                                        '黄',
                                        '红',
                                      ][color.index]
                                    : color.label[0],
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Colors.black,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            )
                          : Icon(
                              Symbols.circle_rounded,
                              fill: 1,
                              size: 19,
                              color: Color(color.argb),
                            ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }
      case QuickAction.focusAssist:
        toggle();
        option(strings.text('Reset focus peak'), false, c.resetFocusPeak);
      case QuickAction.shutter:
        option(item.label, false, item.tap);
        option(
          strings.text('Auto shutter'),
          c.autoShutter,
          () => c.setAutoShutter(!c.autoShutter),
        );
      case QuickAction.plateauHe:
      case QuickAction.fixedScale:
      case QuickAction.nightUi:
      case QuickAction.dualCamera:
      case QuickAction.rawCapture:
        toggle();
    }
    // The scroll axis follows the physical toolbar after rotation.
    final axis = vertical ? Axis.vertical : Axis.horizontal;
    Widget rail(List<Widget> children) => SingleChildScrollView(
      key: ValueKey((action, children == colors)),
      scrollDirection: axis,
      child: Flex(
        direction: axis,
        mainAxisSize: MainAxisSize.min,
        spacing: BirdUiTokens.gap,
        children: children,
      ),
    );
    // Place the style controls on the edge closest to the shortcut.
    final stylesFirst = turns == 3;
    return TweenAnimationBuilder<double>(
      duration: BirdUiTokens.motion,
      curve: BirdUiTokens.curve,
      tween: Tween(begin: .95, end: 1),
      builder: (_, scale, child) => Transform.scale(
        scale: scale,
        alignment: Alignment.bottomCenter,
        child: child,
      ),
      child: Container(
        decoration: const BoxDecoration(
          borderRadius: panelRadius,
          boxShadow: [
            BoxShadow(
              color: Colors.black54,
              blurRadius: 5,
              offset: Offset(0, 1),
            ),
          ],
        ),
        child: Material(
          key: const ValueKey('action-menu'),
          color: ui.menu,
          shape: RoundedRectangleBorder(
            borderRadius: panelRadius,
            side: BorderSide(color: ui.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.all(BirdUiTokens.gap),
            child: Flex(
              direction: vertical ? Axis.horizontal : Axis.vertical,
              mainAxisSize: MainAxisSize.min,
              spacing: BirdUiTokens.gap,
              children: [
                if (colors.isNotEmpty && !stylesFirst) rail(colors),
                rail(rows),
                if (colors.isNotEmpty && stylesFirst) rail(colors),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _quickTile(QuickAction action, bool ready) => _watchZoom(action, () {
    final item = _describeAction(action, ready: ready, short: true);
    return _QuickTile(
      turns: c.effectiveUiTurns,
      anchored: !_primaryMenu && _menu == action,
      key: ValueKey(action),
      icon: item.icon,
      swatch: item.swatch,
      label: item.label,
      active: item.active,
      onPressed: item.tap,
      onLongPress: (source) => _actionMenu(source, action),
    );
  });

  String _stallMessage() {
    final strings = AppStrings.of(context);
    final time = c.lastPublishedAt;
    final stamp = time == null ? '—' : time.toString().substring(11, 19);
    return '${strings.text('Camera stream stalled')}\n${strings.text('Last update')} $stamp';
  }

  Widget _sceneArea() {
    if (_pureView &&
        !c.streamStalled &&
        (!c.streaming || c.image == null || c.calibrationPending)) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: _togglePureView,
        child: const SizedBox.expand(),
      );
    }
    if (c.streaming &&
        c.image == null &&
        (c.calibrationError != null || c.streamStalled)) {
      final retry = !c.streamStalled && c.calibrationError != null;
      return RotatedBox(
        quarterTurns: c.effectiveUiTurns,
        child: _NoCamera(
          status: retry ? c.calibrationError! : _stallMessage(),
          busy: c.busy,
          actionLabel: AppStrings.of(
            context,
          ).text(retry ? 'Retry' : 'Reconnect'),
          onRetry: c.busy ? null : (retry ? c.retryCalibration : c.reconnect),
        ),
      );
    }
    if (c.streaming && (c.image == null || c.calibrationPending)) {
      return RotatedBox(
        quarterTurns: c.effectiveUiTurns,
        child: const _Calibrating(),
      );
    }
    if (!_shadingHintChecked && c.streaming && c.image != null && !c.coldPreview) {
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
      suppressScale: c.effectiveUiTurns.isOdd || c.marginScale,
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
                      !data.suppressScale &&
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
                      dragOnly: true,
                    );
                    return;
                  }
                  // Free space the fraction is relative to (element size and
                  // edge margin as used by the painter).
                  final Rect r = el == 'clock'
                      ? clockRect(size, data)
                      : scaleRect(size, data);
                  final double margin = el == 'clock'
                      ? clockInset(size)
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
                    dragOnly: true,
                  );
                },
                onScaleEnd: (_) => _finishLayoutDrag(),
                child: CustomPaint(size: size, painter: ScenePainter(data)),
              ),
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
                        duration: BirdUiTokens.motion,
                        curve: BirdUiTokens.curve,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _overTrash
                              ? _night(
                                  Colors.red,
                                  const Color(0xff540909),
                                ).withValues(alpha: 0.85)
                              : Colors.black54,
                          border: Border.all(
                            color: _night(Colors.white70, instrumentNightInk),
                          ),
                        ),
                        child: RotatedBox(
                          quarterTurns: data.uiTurns,
                          child: Icon(
                            Symbols.delete_rounded,
                            color: _night(Colors.white, instrumentNightInk),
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
    if (c.streamStalled || (!_pureView && c.calibrationError != null)) {
      final stalled = c.streamStalled;
      return Stack(
        alignment: Alignment.center,
        children: [
          scene,
          Positioned.fill(
            child: RotatedBox(
              quarterTurns: c.effectiveUiTurns,
              child: Align(
                alignment: Alignment.topCenter,
                child: _StreamAlertBanner(
                  key: ValueKey(
                    stalled
                        ? 'stream-stalled-banner'
                        : 'calibration-error-banner',
                  ),
                  status: stalled ? _stallMessage() : c.calibrationError!,
                  action: stalled ? 'Reconnect' : 'Retry',
                  onPressed: c.busy
                      ? null
                      : (stalled ? c.reconnect : c.retryCalibration),
                ),
              ),
            ),
          ),
        ],
      );
    }
    return scene;
  }

  Widget _focusBar(int turns, {double length = 170}) {
    final double ratio = c.focusRatio;
    final Color color = ratio >= .85
        ? _night(Colors.lightGreenAccent, instrumentNightInk)
        : ratio >= .70
        ? _night(Colors.amber, const Color(0xFFB71C1C))
        : _night(Colors.deepOrangeAccent, const Color(0xFF7F1D1D));
    final trackLength = length;
    final ink = _night(Colors.white, instrumentNightInk);

    final vertical = turns.isOdd;
    final track = Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(
        width: trackLength,
        height: instrumentTrackWidth,
        child: Stack(
          clipBehavior: Clip.none,
          fit: StackFit.expand,
          children: [
            LinearProgressIndicator(
              value: ratio,
              color: color,
              backgroundColor: _night(Colors.white24, const Color(0xFF4A1010)),
              borderRadius: pillRadius,
              trackGap: 0,
              stopIndicatorRadius: 0,
              semanticsLabel: AppStrings.of(context).text('Focus assist'),
            ),
            Positioned(
              key: const ValueKey('focus-peak-tick'),
              left: trackLength * .85 - .5,
              width: 1,
              top: -2,
              bottom: -2,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: ink,
                  borderRadius: pillRadius,
                  boxShadow: [
                    BoxShadow(color: ink.withValues(alpha: .4), blurRadius: 3),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    final percent = SizedBox(
      width: 34,
      child: Text(
        '${(ratio * 100).round()}%',
        textAlign: TextAlign.center,
        style: TextStyle(
          color: ink,
          fontSize: 10.5,
          fontWeight: FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    return Tooltip(
      key: const ValueKey('focus-bar'),
      message: AppStrings.of(context).text('Reset focus peak'),
      child: Semantics(
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: c.resetFocusPeak,
          child: Flex(
            direction: vertical ? Axis.vertical : Axis.horizontal,
            children: [
              Expanded(
                child: Center(
                  child: FittedBox(fit: BoxFit.scaleDown, child: percent),
                ),
              ),
              if (vertical)
                RotatedBox(quarterTurns: 3, child: track)
              else
                track,
              Expanded(
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: BirdUiTokens.of(context).raised,
                      borderRadius: pillRadius,
                    ),
                    child: Icon(
                      Symbols.restart_alt_rounded,
                      size: 17,
                      color: ink,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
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
    _closeMenu();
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
            rear: _rearProbe,
          ),
        ),
      );
    } finally {
      await c.applyViewerOrientation();
      _secondaryPage = false;
      if (mounted) {
        _guardRear();
        _setKeyCapture(_canCaptureVolumeKeys);
      }
    }
  }

  Widget _toolbar({required bool upsideDown}) {
    final textDirection = upsideDown ? TextDirection.rtl : TextDirection.ltr;
    final bool ready = c.streaming && c.image != null && !c.calibrationPending;
    final bool recording = capture.recording;
    final Duration d = capture.recordingDuration;
    final accent = BirdUiTokens.of(context).accent;

    Widget orientedText(Widget text) => FittedBox(
      fit: BoxFit.scaleDown,
      child: RotatedBox(quarterTurns: c.effectiveUiTurns, child: text),
    );
    Widget modeLabel(String text, bool video) {
      final bool selected = _videoMode == video;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          setState(() => _videoMode = video);
        },
        child: SizedBox(
          width: 70,
          height: 38,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: orientedText(
              Text(
                text,
                style: TextStyle(
                  color: selected
                      ? accent
                      : _night(Colors.white70, const Color(0xFF7F1D1D)),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: c.effectiveUiTurns.isOdd ? 0 : 1.6,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final Widget modes = recording
        ? orientedText(
            Text(
              '● ${d.inMinutes.toString().padLeft(2, '0')}:'
              '${(d.inSeconds % 60).toString().padLeft(2, '0')}',
              style: TextStyle(
                color: _night(Colors.redAccent, instrumentNightInk),
                fontSize: 15,
                fontFeatures: digits,
              ),
            ),
          )
        : GestureDetector(
            onHorizontalDragUpdate: (d) {
              final video = (d.localPosition.dx > 70) != upsideDown;
              if (video != _videoMode) {
                HapticFeedback.selectionClick();
                setState(() => _videoMode = video);
              }
            },
            child: Container(
              key: const ValueKey("mode-switch"),
              width: 140,
              height: 38,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainer,
                borderRadius: BorderRadius.circular(24),
              ),
              child: Stack(
                children: [
                  AnimatedAlign(
                    curve: BirdUiTokens.curve,
                    duration: BirdUiTokens.motion,
                    alignment: _videoMode != upsideDown
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: Container(
                      width: 66,
                      height: 34,
                      margin: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        border: Border.fromBorderSide(
                          BirdUiTokens.of(context).activeBorder,
                        ),
                        color: BirdUiTokens.of(context).tonal,
                        borderRadius: BorderRadius.circular(24),
                      ),
                    ),
                  ),
                  Row(
                    textDirection: textDirection,
                    children: [
                      modeLabel(AppStrings.of(context).text('PHOTO'), false),
                      modeLabel(AppStrings.of(context).text('VIDEO'), true),
                    ],
                  ),
                ],
              ),
            ),
          );
    final List<Widget> buttons = [
      _watchZoom(c.primaryToolbarAction, () {
        final primary = _describeAction(c.primaryToolbarAction, ready: ready);
        return _ToolButton(
          anchored: _primaryMenu && _menu != null,
          key: const ValueKey('primary-toolbar-action'),
          icon: primary.icon,
          swatch: c.primaryToolbarAction == QuickAction.palette
              ? PaletteSwatch(
                  c.activePalette,
                  width: 34,
                  height: 14,
                  borderColor: _night(
                    Colors.white.withValues(alpha: .2),
                    instrumentNightBorder,
                  ),
                )
              : null,
          label: primary.label,
          active: primary.active,
          onPressed: primary.tap,
          onLongPress: (source) =>
              _actionMenu(source, c.primaryToolbarAction, primary: true),
        );
      }),
      _ReleaseButton(
        mode: recording
            ? _ReleaseMode.recording
            : (_videoMode ? _ReleaseMode.video : _ReleaseMode.photo),
        onPressed: ready || recording ? _release : null,
      ),
      _ToolButton(
        icon: Symbols.settings_rounded,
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
        SizedBox(
          key: const ValueKey("mode-slot"),
          // Keep the total height of the rail and mode slot unchanged.
          height: c.quickActions.isEmpty ? 58 : 58 - 2 * _halo,
          child: Center(child: modes),
        ),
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
    final accent = BirdUiTokens.of(context).accent;
    final red = nightColor(
      context,
      const Color(0xFFD9342B),
      instrumentNightInk,
    );
    final bool enabled = widget.onPressed != null;
    final _ReleaseMode mode = widget.mode;
    final Color photo = nightColor(
      context,
      Colors.white,
      const Color(0xFFB71C1C),
    );
    final Color ring = mode == _ReleaseMode.photo ? photo : accent;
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
        decoration: BoxDecoration(color: red, shape: BoxShape.circle),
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
            duration: BirdUiTokens.motion,
            curve: BirdUiTokens.curve,
            child: Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: ring, width: 2.5),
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

// Position in SafeArea coordinates before rotating the menu contents.
class _MenuPosition extends SingleChildLayoutDelegate {
  const _MenuPosition(this.anchorX, this.inverted, {this.paletteExtent});
  final double? paletteExtent;
  final double anchorX;
  final bool inverted;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final available = constraints.loosen().deflate(
      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    );
    // Keep whole swatches at both ends of the scroll range.
    final extent = paletteExtent;
    if (extent == null) return available;
    const gap = BirdUiTokens.gap;
    const padding = 2 * gap;
    final slots = ((available.maxWidth - padding + gap) / (extent + gap))
        .floor();
    if (slots < 1) return available;
    return available.copyWith(maxWidth: padding + slots * (extent + gap) - gap);
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    (anchorX - childSize.width / 2).clamp(
      12.0,
      math.max(12.0, size.width - childSize.width - 12),
    ),
    inverted ? 8 : size.height - childSize.height - 8,
  );

  @override
  bool shouldRelayout(_MenuPosition oldDelegate) =>
      oldDelegate.anchorX != anchorX ||
      oldDelegate.inverted != inverted ||
      oldDelegate.paletteExtent != paletteExtent;
}

class _QuickTile extends _ToolButton {
  const _QuickTile({
    required super.turns,
    super.key,
    super.icon,
    super.swatch,
    required super.label,
    required super.active,
    required super.onPressed,
    required super.onLongPress,
    required super.anchored,
  });
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    super.key,
    this.icon,
    this.swatch,
    this.active = false,
    this.turns,
    this.anchored = false,
    this.onLongPress,
    required this.label,
    required this.onPressed,
  });

  final IconData? icon;
  final Widget? swatch;
  final bool active;
  final int? turns;
  bool get compact => turns != null;
  final bool anchored;
  final ValueChanged<BuildContext>? onLongPress;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final ui = BirdUiTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final fg = active || anchored
        ? ui.accent
        : scheme.onSurface.withValues(alpha: onPressed == null ? .38 : 1);
    final glyph =
        swatch ??
        Icon(
          icon,
          color: fg,
          size: compact ? 21 : 24,
          fill: 0,
          weight: active ? 500 : 400,
          opticalSize: compact ? 20 : 24,
        );
    final well = BoxDecoration(
      color: active || anchored ? ui.tonal : ui.well,
      borderRadius: compact ? tileRadius : pillRadius,
      border: Border.fromBorderSide(
        anchored
            ? BorderSide(color: ui.accent, width: 2)
            : active
            ? ui.activeBorder
            : BorderSide(color: ui.line),
      ),
      boxShadow: anchored
          ? [
              BoxShadow(
                color: ui.accent.withValues(alpha: .22),
                blurRadius: compact ? 2.5 : 6,
              ),
            ]
          : null,
    );
    final content = Stack(
      fit: StackFit.expand,
      children: [
        Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (compact)
              glyph
            else
              AnimatedContainer(
                duration: BirdUiTokens.motion,
                curve: BirdUiTokens.curve,
                width: 48,
                height: 48,
                decoration: well,
                alignment: Alignment.center,
                child: glyph,
              ),
            const SizedBox(height: 3),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: SizedBox(
                height: 17,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: fg,
                      fontFeatures: digits,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (compact && active)
          Positioned(
            top: 6,
            right: 6,
            child: Container(
              width: 4,
              height: 4,
              decoration: BoxDecoration(
                color: ui.accent,
                shape: BoxShape.circle,
              ),
            ),
          ),
      ],
    );
    return SizedBox.square(
      dimension: compact ? _ViewerPageState._tileSize : 74,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: tileRadius,
          onTap: onPressed,
          onLongPress: onLongPress == null ? null : () => onLongPress!(context),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (compact)
                AnimatedContainer(
                  duration: BirdUiTokens.motion,
                  curve: BirdUiTokens.curve,
                  decoration: well,
                ),
              if (compact)
                _TurningControl(turns: turns!, child: content)
              else
                content,
            ],
          ),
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
      decoration: BoxDecoration(color: color, borderRadius: chipRadius),
      child: Text(
        text,
        style: TextStyle(
          color: nightColor(context, Colors.white, const Color(0xFFD32F2F)),
          fontSize: 12,
          fontFeatures: digits,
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

class _StreamAlertBanner extends StatelessWidget {
  const _StreamAlertBanner({
    super.key,
    required this.status,
    required this.action,
    required this.onPressed,
  });

  final String status;
  final String action;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final ink = nightColor(
      context,
      BirdUiTokens.of(context).accent,
      instrumentNightInk,
    );
    return Material(
      color: Colors.black87,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Symbols.warning_rounded, color: ink, size: 18),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                strings.text(status),
                style: TextStyle(color: ink, fontSize: 13),
              ),
            ),
            TextButton(
              onPressed: onPressed,
              style: TextButton.styleFrom(foregroundColor: ink),
              child: Text(strings.text(action)),
            ),
          ],
        ),
      ),
    );
  }
}

class _NoCamera extends StatelessWidget {
  const _NoCamera({
    required this.status,
    required this.busy,
    this.onRetry,
    this.actionLabel,
  });

  final String? actionLabel;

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
            Symbols.usb_rounded,
            color: nightColor(context, Colors.white38, const Color(0xFF7F1D1D)),
            size: 48,
          ),
          const SizedBox(height: 12),
          Text(
            status == 'Not connected'
                ? AppStrings.of(context).text('Plug in the camera')
                : AppStrings.of(context).localizeStatus(status),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 12),
          if (busy)
            const CircularProgressIndicator()
          else
            OutlinedButton(
              onPressed: onRetry,
              child: Text(
                actionLabel ?? AppStrings.of(context).text('Connect'),
              ),
            ),
        ],
      ),
    );
  }
}

class _ChipButton extends StatelessWidget {
  const _ChipButton({
    this.icon,
    required this.label,
    required this.onPressed,
    this.active = false,
    this.activeColor = Colors.redAccent,
  });

  final IconData? icon;
  final String label;
  final VoidCallback? onPressed;
  final bool active;
  final Color activeColor;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null;
    final Color fg = nightColor(
      context,
      enabled ? Colors.white : Colors.white30,
      enabled ? const Color(0xFFB71C1C) : const Color(0xFF7F1D1D),
    );
    const radius = chipRadius;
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
              if (icon != null) ...[
                Icon(icon, size: 18, color: fg),
                const SizedBox(width: 6),
              ],
              Text(label, style: TextStyle(color: fg, fontSize: 13)),
            ],
          ),
        ),
      ),
    );
  }
}

class _AimPreview extends CustomPainter {
  const _AimPreview(this.style, this.color);
  final CrosshairStyle style;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final ink = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    if (style == CrosshairStyle.ring) {
      canvas.drawCircle(center, 5, ink..style = PaintingStyle.stroke);
      return;
    }
    if (style != CrosshairStyle.dot) {
      for (final axis in const [
        Offset(1, 0),
        Offset(-1, 0),
        Offset(0, 1),
        Offset(0, -1),
      ]) {
        canvas.drawLine(
          center + axis * (style == CrosshairStyle.crossDot ? 3 : 0),
          center + axis * 7,
          ink,
        );
      }
    }
    if (style != CrosshairStyle.cross) {
      canvas.drawCircle(center, style == CrosshairStyle.dot ? 2.5 : 1.2, ink);
    }
  }

  @override
  bool shouldRepaint(_AimPreview old) =>
      old.style != style || old.color != color;
}
