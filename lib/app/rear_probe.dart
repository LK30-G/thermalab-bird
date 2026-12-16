import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FrameTiming, FramePhase;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../probe/probe_controller.dart';
import 'app_strings.dart';
import 'night_ui.dart';
import 'rear_lens.dart';

export 'rear_lens.dart' show RearProbeData;

List<int> probeZoomSteps(num maximum) => maximum >= 10
    ? [1, 3, 6, 10]
    : [
        for (final z in [1, 3, 6, 8])
          if (z <= maximum) z,
      ];

/// One session shared by both shortcuts and the preview, owned by ViewerPage.
class RearProbeController extends ChangeNotifier {
  final ProbeController controller;
  bool get active => _info != null;
  bool get running => active || busy;
  bool get rearMain => active && mainRear && firstMs != null;
  List<String> get history => List.unmodifiable(_history);
  List<RearProbeData> get inventory => _inventory;
  RearProbeData? get info => _info;
  RearProbeData? get lens => _lens;
  int get zoom => _zoom;
  RearLensCatalog? _catalog;
  RearProbeData? _pinned;
  final _verified = <int, RearProbeData>{};
  final _outcomes = <int, String>{};
  final _failures = <int, String>{};
  RearZoomStatus _status = RearZoomStatus.unknown;
  int _zoomSerial = 0;
  bool get canTestLenses => active && _catalog != null;
  bool canTest(int target) {
    final catalog = _catalog;
    return active &&
        catalog != null &&
        (target <= catalog.maximum || catalog.candidates(target).isNotEmpty);
  }

  String get zoomMode {
    if (_pinned == null && _info?['mode'] == '数字') {
      return RearZoomStatus.digital.label;
    }
    if (!telephotoSteps.contains(zoom)) return 'System';
    return _status.label;
  }

  List<int> get zoomSteps {
    final max = _catalog?.maximum ?? _info?['max'] as num? ?? 1;
    final steps = {...probeZoomSteps(max), ..._verified.keys, zoom};
    if (steps.contains(10) && zoom != 8) steps.remove(8);
    return steps.toList()..sort();
  }

  int get evMin => _info?['evMin'] as int? ?? 0;
  int get evMax => _info?['evMax'] as int? ?? 0;
  double get evStep => (_info?['evStep'] as num?)?.toDouble() ?? 0;
  bool get supportsEv => evMin < evMax && evStep > 0;
  int get evIndex => _evIndex;
  int? get actualEv => _actualEv;
  int _evIndex = 0, _evSerial = 0;
  int? _actualEv;
  int? _afState;
  Timer? _firstDeadline;
  String get exposureLabel {
    final value = _evIndex * evStep;
    return '${value > 0 ? "+" : ""}${value.toStringAsFixed(1)}';
  }

  bool get mainRear => _mainRear;
  bool get busy => _busy;
  bool get low => _low;
  int? get firstMs => _first;
  int? get swapMs => _swapMs;
  String get summary => _summary;
  String get evidence => _evidence;
  String? get firstUv => _firstUv;
  String? get error => _error;
  static const releasedMessage = 'Rear camera released. Tap Dual to retry.';
  static const _channel = MethodChannel('bird/rear');
  final _clock = Stopwatch()..start();
  final _history = <String>[];
  List<RearProbeData> _inventory = const [];
  RearProbeData? _info;
  RearProbeData? _lens;
  int _generation = 0, _zoom = 1;
  bool _mainRear = true, _busy = false, _low = false;
  final statsTick = ValueNotifier<int>(0);
  int? _first, _swapMs;
  int _started = 0;
  final _swaps = <int, int>{};

  void _timings(List<FrameTiming> timings) {
    for (final timing in timings) {
      final submit = _swaps.remove(timing.frameNumber);
      if (submit == null) continue;
      final raster =
          timing.timestampInMicroseconds(FramePhase.rasterFinish) -
          timing.timestampInMicroseconds(FramePhase.buildFinish);
      _swapMs = ((submit + raster) / 1000).round();
      statsTick.value++;
      _log('swap raster estimate ${_swapMs}ms');
    }
  }

  Timer? _timer;
  String _summary = '';
  String _evidence = '';
  String? _firstUv;
  String? _error;

  RearProbeController({required this.controller}) {
    _channel.setMethodCallHandler((call) async {
      if (_info == null) return;
      final id = _info!['texture'];
      if (call.method == 'first' && call.arguments == id && _first == null) {
        _firstDeadline?.cancel();
        _first = _clock.elapsedMilliseconds - _started;
        notifyListeners();
        _log('first texture use ${_first}ms');
      } else if (call.method == 'failed' && call.arguments['texture'] == id) {
        _failed('${call.arguments}');
      }
    });
  }

  void _log(String line) {
    final message = '${_clock.elapsedMilliseconds}ms $line';
    debugPrint('[P9] $message');
    _history.add(message);
    if (_history.length > 120) _history.removeAt(0);
  }

  void _release() {
    _generation++;
    if (_timer != null) WidgetsBinding.instance.removeTimingsCallback(_timings);
    _firstDeadline?.cancel();
    _evIndex = 0;
    _actualEv = null;
    _afState = null;
    _timer?.cancel();
    _timer = null;
    _swaps.clear();
    if (_info != null || _busy) {
      unawaited(_channel.invokeMethod<void>('stop').catchError((Object _) {}));
    }
    _info = null;
    _busy = false;
    _first = null;
    _swapMs = null;
  }

  Future<void> toggle() async {
    if (running) {
      stop();
    } else {
      await start();
    }
  }

  void clearError() {
    _error = null;
    notifyListeners();
  }

  void stop([String? reason]) {
    _log(reason ?? 'stop');

    _release();
    _error = reason;
    notifyListeners();
  }

  void handleLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden) &&
        (_busy || _info != null)) {
      stop(releasedMessage);
    }
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    _release();
    statsTick.dispose();
    super.dispose();
  }

  Future<void> start({RearProbeData? selected, bool reduced = false}) {
    _catalog = null;
    _verified.clear();
    _outcomes.clear();
    _failures.clear();
    _mainRear = true;
    _low = reduced;
    return _open(selected: selected);
  }

  // Re-open only the RGB texture. The thermal controller stays connected.
  Future<void> _open({
    RearProbeData? selected,
    RearProbeData? pinned,
    int target = 1,
  }) async {
    _release();
    _pinned = pinned;
    _zoom = target;
    _status = RearZoomStatus.unknown;
    final token = _generation;
    final tapAt = _clock.elapsedMilliseconds;

    _busy = true;
    _error = null;
    _summary = _evidence = '';
    _firstUv = null;
    _first = _swapMs = null;
    notifyListeners();
    try {
      final catalog = _catalog;
      if (catalog == null) {
        final granted = await controller.ensureCameraPermission();
        if (token != _generation) return;
        if (!granted) return stop('Camera permission denied');
      }
      _started = _clock.elapsedMilliseconds;
      if (catalog == null) _log('permission ${_started - tapAt}ms');
      _firstDeadline = Timer(const Duration(seconds: 8), () {
        if (token == _generation && _first == null) {
          _log('首帧超时 $evidence');
          _failed('First frame timeout');
        }
      });
      if (catalog == null) {
        final devices = await _channel.invokeListMethod<RearProbeData>('list');
        if (token != _generation) return;
        _inventory = List.unmodifiable(
          (devices ?? <RearProbeData>[]).map(
            (d) => Map<Object?, Object?>.unmodifiable(d),
          ),
        );
        if (_inventory.isEmpty) return stop('No rear camera available');
        _lens = selected != null
            ? Map.unmodifiable(selected)
            : _inventory.firstWhere(
                (e) => e['logical'] == true && e['physical'] == null,
                orElse: () => _inventory.first,
              );
      } else {
        _lens = pinned ?? catalog.base;
      }
      _log(
        'request $label low=$_low T2 baseline fps=${controller.fps} gaps=${controller.sequenceGaps} skip=${controller.skippedLiveRenders}',
      );
      final data = await _channel.invokeMapMethod<Object?, Object?>('start', {
        'id': _lens!['id'],
        'physical': _lens!['physical'],
        'low': _low,
        'trial': pinned != null,
        'zoom': pinned == null ? target : 1,
      });
      if (token != _generation) return;
      if (data == null) return _failed('Preview unavailable');
      _log('texture allocated $data');

      _info = Map.unmodifiable(data);
      if (selected == null) {
        _catalog ??= RearLensCatalog(
          _lens!,
          _inventory,
          data['max'] as num? ?? 1,
        );
      }
      _busy = false;
      WidgetsBinding.instance.addTimingsCallback(_timings);
      _sample(token);
      notifyListeners();
    } catch (e) {
      if (token == _generation) _failed(e.toString());
    }
  }

  void _failed(String reason) {
    final catalog = _catalog;
    if (catalog == null || _zoom == 1) return stop(reason);
    final z = _zoom;
    _verified.remove(z);
    _outcomes[z] = 'Unavailable';
    _failures[z] = '$label $reason';
    // Some modules are advertised both standalone and as a logical child.
    // Retry only that same hardware ID via the other supported route.
    if (_pinned != null && _pinned!['physical'] == null) {
      final child = catalog
          .candidates(z)
          .where((d) => d['physical'] == _pinned!['id'])
          .firstOrNull;
      if (child != null) {
        _log('${z}x $label failed: $reason; trying matching logical child');
        unawaited(_open(pinned: child, target: z));
        return;
      }
    }
    // A failed pin may try the original route once. If that also fails,
    // restore the baseline; a 1x failure stops instead of retrying forever.
    final fallback = _pinned != null && z <= catalog.maximum ? z : 1;
    _log('${z}x $label failed: $reason; returning to base ${fallback}x');
    unawaited(_open(target: fallback));
  }

  String get label => "${_lens?['id']}/${_lens?['physical'] ?? 'auto'}";

  void _sample(int token) {
    final c = controller;
    int last = _clock.elapsedMilliseconds,
        frames = 0,
        used = 0,
        ticks = c.frameTick.value,
        received = c.framesReceived,
        gaps = c.sequenceGaps,
        skipped = c.skippedLiveRenders;
    bool polling = false;
    int stale = 0, matches = 0;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (polling) return;
      polling = true;
      final serial = _zoomSerial;
      try {
        final data = await _channel.invokeMapMethod<Object?, Object?>('stats');
        if (token != _generation || serial != _zoomSerial) return;
        if (data == null) return stop(releasedMessage);
        final now = _clock.elapsedMilliseconds;
        final n = data['frames'] as int, u = data['consumed'] as int;
        final dt = math.max(1, now - last);
        String fps(int delta) => (delta * 1000 / dt).toStringAsFixed(1);
        final t = c.frameTick.value;
        if (received > c.framesReceived ||
            gaps > c.sequenceGaps ||
            skipped > c.skippedLiveRenders) {
          received = gaps = skipped = 0;
          ticks = t;
        }
        final parallel =
            c.streaming &&
            c.framesReceived > received &&
            t > ticks &&
            n > frames &&
            u > used;
        _summary =
            'T2 ${fps(t - ticks)} skip ${c.skippedLiveRenders - skipped}  RGB ${fps(n - frames)}/${fps(u - used)}  ${parallel ? "并行" : "—"}';
        _firstUv ??= data['uv'] as String?;
        _actualEv = data['ev'] as int?;
        _afState = data['afState'] as int?;
        _evidence =
            'open=${data["opened"]} id=${data["openedId"]} session=${data["configured"]} '
            'active=${data["active"] ?? "?"} mm=${data["mm"]} physical=${data["physicalResults"]} '
            'requestZoom=${data["requestZoom"]} boundMm=${data["boundMm"]} '
            'ev=$_actualEv requested=$_evIndex afState=$_afState '
            'ratio=${data["ratio"]} crop=${data["crop"]} fail=${data["failures"]} lost=${data["lost"]}';
        _log(
          '$label ${_zoom}x $_summary rx=${c.framesReceived - received} gap=${c.sequenceGaps - gaps} $evidence',
        );
        final firstReady = _first == null && u > 0;
        if (firstReady) {
          _firstDeadline?.cancel();
          _first = now - _started;
          _log('first texture upper bound ${_first}ms');
        }
        final moving = n > frames && u > used;
        if (_pinned != null && _first != null && !moving) {
          if (++stale >= 3) return _failed('Pinned preview stopped advancing');
        } else {
          stale = 0;
        }
        final previousStatus = _status;
        final catalog = _catalog;
        if (catalog != null) {
          if (zoom == 1 && moving) catalog.observeBase(data);
          if (telephotoSteps.contains(zoom)) {
            _status = moving
                ? catalog.classify(zoom, _pinned, data)
                : RearZoomStatus.unknown;
            if (_pinned != null) {
              matches = _status == RearZoomStatus.physical ? matches + 1 : 0;
              if (matches < 2) _status = RearZoomStatus.unknown;
              if (_status == RearZoomStatus.physical) {
                _verified[zoom] = _pinned!;
              } else {
                _verified.remove(zoom);
              }
            }
            _outcomes[zoom] =
                '$zoomMode $label ${_info?["width"]}x${_info?["height"]} '
                'frames=$n consumed=$u moving=$moving $evidence';
          }
        }
        frames = n;
        used = u;
        gaps = c.sequenceGaps;
        ticks = t;
        skipped = c.skippedLiveRenders;
        received = c.framesReceived;
        last = now;
        statsTick.value++;
        if (firstReady || _status != previousStatus) notifyListeners();
      } catch (e) {
        if (token == _generation && serial == _zoomSerial) {
          _failed(e.toString());
        }
      } finally {
        polling = false;
      }
    });
  }

  Future<bool> focusAt(double x, double y) async {
    if (!rearMain) return false;
    final token = _generation;
    try {
      final ok = await _channel.invokeMethod<bool>('focus', {
        'x': x.clamp(0.0, 1.0),
        'y': y.clamp(0.0, 1.0),
      });
      if (token != _generation) return false;
      _log('focus $x,$y accepted=$ok');
      return ok == true;
    } catch (e) {
      if (token == _generation) _log('focus $e');
      return false;
    }
  }

  Future<void> resetEv() => setEv(0);

  Future<void> setEv(int value) async {
    if (!supportsEv) return;
    final target = value.clamp(evMin, evMax);
    if (target == _evIndex) return;
    final token = _generation, serial = ++_evSerial;
    final previous = _evIndex;
    _evIndex = target;
    notifyListeners();
    try {
      final accepted = await _channel.invokeMethod<int>('ev', target);
      if (token != _generation || serial != _evSerial) return;
      _evIndex = accepted ?? target;
      _error = null;
    } catch (e) {
      if (token != _generation || serial != _evSerial) return;
      _evIndex = _actualEv ?? previous;
      _error = e.toString();
      _log('ev $e');
    }
    notifyListeners();
  }

  Future<void> changeResolution() {
    if (!canTestLenses) return start(selected: lens, reduced: !low);
    _low = !low;
    return _open(pinned: _pinned, target: zoom);
  }

  /// Explicit diagnostic action. Normal zoom taps never select an unverified
  /// physical camera. A trial runs at that camera's own 1x, not 3x/10x again.
  Future<void> tryLens(int z) async {
    final catalog = _catalog;
    if (!active || catalog == null || !telephotoSteps.contains(z)) return;
    final candidate = catalog.candidates(z).firstOrNull;
    _failures.remove(z);
    _outcomes[z] = 'Unverified';
    if (candidate != null) {
      _log(
        'trial ${z}x approx=${catalog.relativeZoom(candidate)?.toStringAsFixed(2)}',
      );
      return _open(pinned: candidate, target: z);
    }
    if (z <= catalog.maximum) return setZoom(z);
    _outcomes[z] = 'Unavailable: no eligible public lens or system zoom';
    _log('${z}x ${_outcomes[z]}');
    statsTick.value++;
  }

  Future<void> setZoom(int z) async {
    if (!active) return;
    final pinned = _verified[z];
    if (pinned != null || _pinned != null) {
      if (z == _zoom) return;
      return _open(pinned: pinned, target: z);
    }
    final token = _generation, serial = ++_zoomSerial;
    try {
      await _channel.invokeMethod<void>('zoom', z);
      if (token == _generation && serial == _zoomSerial) {
        _zoom = z;
        _status = _info?['mode'] == '数字'
            ? RearZoomStatus.digital
            : RearZoomStatus.unknown;
        _error = null;
        notifyListeners();
      }
    } catch (e) {
      if (token == _generation && serial == _zoomSerial) {
        _log(e.toString());
        _error = e.toString();
        notifyListeners();
      }
    }
  }

  void swap() {
    if (!active) return;
    final token = _generation;
    final before = _clock.elapsedMicroseconds;
    _mainRear = !_mainRear;
    notifyListeners();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (token != _generation) return;
      final elapsed = _clock.elapsedMicroseconds - before;
      final frame =
          WidgetsBinding.instance.platformDispatcher.frameData.frameNumber;
      if (_swaps.length >= 12) _swaps.remove(_swaps.keys.first);
      _swaps[frame] = elapsed;
      _log('swap submit ${elapsed}us rear=$mainRear');
    });
  }

  String buildReport({required int uiTurns}) => [
    'P9 $label $_info uiTurns=$uiTurns firstUV=$firstUv',
    '$summary  first=${firstMs ?? "—"}ms swap=${swapMs ?? "—"}ms zoom=${zoom}x',
    'EV $exposureLabel index=$evIndex actual=$actualEv afState=$_afState',
    'T2 render fps / busy skips / queue gaps (interval); RGB capture / texture fps',
    'fail / lost = Camera2 totals; first = texture use; swap = submit + raster estimate',
    'AF 0 off, 1 auto, 2 macro, 3 continuous video, 4 continuous picture, 5 EDOF',
    for (final z in telephotoSteps)
      '${z}x: ${_outcomes[z] ?? (canTestLenses && !canTest(z) ? "Unavailable" : "Unverified")} ${_failures[z] ?? ""}',
    ...inventory.map((d) => d.toString()),
    ...history.reversed,
  ].join('\n');
}

Future<void> showRearProbeDetailsDialog(
  BuildContext context,
  RearProbeController probe, {
  required int uiTurns,
}) async {
  String report() => probe.buildReport(uiTurns: uiTurns);
  final inventory = probe.inventory;
  final lens = probe.lens;
  final low = probe.low;
  final choice = await showDialog<(RearProbeData, bool)>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(AppStrings.of(ctx).text('Dual camera diagnostics')),
      children: [
        if (probe.canTestLenses)
          for (final z in telephotoSteps)
            ValueListenableBuilder(
              valueListenable: probe.statsTick,
              builder: (_, _, _) {
                final available = probe.canTest(z);
                return SimpleDialogOption(
                  onPressed: !available
                      ? null
                      : () {
                          Navigator.pop(ctx);
                          unawaited(probe.tryLens(z));
                        },
                  child: Text(
                    '${AppStrings.of(ctx).text(available ? "Test lens" : "Unavailable")} $z×',
                  ),
                );
              },
            ),
        if (probe.active && (!probe.canTestLenses || probe.zoom != 1))
          SimpleDialogOption(
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(
                probe.canTestLenses
                    ? probe.setZoom(1)
                    : probe.start(reduced: low),
              );
            },
            child: Text(AppStrings.of(ctx).text('Return to 1×')),
          ),
        for (final d in inventory)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, (d, low)),
            child: Text(
              "${d['id']} / ${d['physical'] ?? 'auto'}   ${d['mm']} mm  f/${d['apertures'] ?? '?'}  ${d['zoom'] ?? '—'}",
            ),
          ),
        if (lens != null)
          SimpleDialogOption(
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(probe.changeResolution());
            },
            child: Text(
              AppStrings.of(ctx).text(low ? 'Try 720p / 30' : 'Try 480p / 15'),
            ),
          ),
        TextButton(
          onPressed: () => Clipboard.setData(ClipboardData(text: report())),
          child: Text(AppStrings.of(ctx).text('Copy diagnostics')),
        ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: ListenableBuilder(
            listenable: Listenable.merge([probe, probe.statsTick]),
            builder: (_, _) =>
                Text(report(), style: const TextStyle(fontSize: 11)),
          ),
        ),
        ListenableBuilder(
          listenable: probe,
          builder: (_, _) => probe.error == null
              ? const SizedBox.shrink()
              : TextButton(
                  onPressed: () {
                    probe.clearError();
                    Navigator.pop(ctx);
                  },
                  child: Text(AppStrings.of(ctx).text('Dismiss error')),
                ),
        ),
      ],
    ),
  );
  if (context.mounted && choice != null) {
    await probe.start(selected: choice.$1, reduced: choice.$2);
  }
}

({Offset pos, bool clipped}) dualGuideDisplayPosition(Offset pos1x, int zoom) {
  final raw =
      const Offset(.5, .5) +
      (pos1x - const Offset(.5, .5)) * math.max(1, zoom).toDouble();
  final pos = Offset(raw.dx.clamp(.06, .94), raw.dy.clamp(.06, .94));
  return (
    pos: pos,
    clipped: (pos - raw).dx.abs() > 1e-4 || (pos - raw).dy.abs() > 1e-4,
  );
}

Offset applyDualGuideDrag(
  Offset currentPos1x,
  Offset deltaLocal,
  Size previewSize,
  int zoom,
) {
  if (previewSize.isEmpty) return currentPos1x;
  final z = math.max(1, zoom);
  return Offset(
    (currentPos1x.dx + deltaLocal.dx / previewSize.width / z).clamp(.05, .95),
    (currentPos1x.dy + deltaLocal.dy / previewSize.height / z).clamp(.05, .95),
  );
}

/// Diagnostics live only in the viewer. CaptureService renders its own scene.
class RearProbeView extends StatefulWidget {
  const RearProbeView({
    super.key,
    required this.probe,
    required this.turns,
    required this.controls,
    required this.showCenterGuide,
    required this.thermal,
    this.onTogglePureView,
    this.guidePos = const Offset(.5, .5),
    this.calibratingGuide = false,
    this.tapToFocusEnabled = true,
    this.onGuidePosChanged,
    this.onGuidePosCommitted,
    this.onGuideDraggingChanged,
  });
  final RearProbeController probe;
  final int turns;
  final bool controls;
  final Offset guidePos;
  final bool calibratingGuide, tapToFocusEnabled;
  final ValueChanged<Offset>? onGuidePosChanged, onGuidePosCommitted;
  final ValueChanged<bool>? onGuideDraggingChanged;
  final bool showCenterGuide;
  final Widget thermal;
  final VoidCallback? onTogglePureView;

  @override
  State<RearProbeView> createState() => _RearProbeViewState();
}

class _RearProbeViewState extends State<RearProbeView>
    with WidgetsBindingObserver {
  RearProbeController get probe => widget.probe;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    probe.addListener(_onSession);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      probe.handleLifecycleState(state);

  @override
  void dispose() {
    probe.removeListener(_onSession);
    _fade?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Widget _pip(Widget child) => GestureDetector(
    key: const ValueKey('dual-camera-pip'),
    behavior: HitTestBehavior.opaque,
    onTap: probe.swap,
    child: IgnorePointer(child: child),
  );

  Timer? _fade;
  Offset? _point;
  bool _visible = false;

  @override
  void didUpdateWidget(RearProbeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.calibratingGuide || !widget.tapToFocusEnabled) _clearFocus();
    if (!widget.calibratingGuide) _dragPos = null;
    if (oldWidget.probe != probe) {
      oldWidget.probe.removeListener(_onSession);
      probe.addListener(_onSession);
      _clearFocus();
    }
  }

  void _onSession() {
    if (!probe.rearMain) _clearFocus();
  }

  bool _draggingEv = false;
  Offset? _dragPos;
  void _commit() {
    final pos = _dragPos;
    _dragPos = null;
    if (pos == null) return;
    widget.onGuideDraggingChanged?.call(false);
    widget.onGuidePosCommitted?.call(pos);
  }

  void _clearFocus() {
    _draggingEv = false;
    _point = null;
    _visible = false;
    _fade?.cancel();
  }

  void _keepVisible() {
    _fade?.cancel();
    _fade = Timer(const Duration(milliseconds: 1000), () {
      if (mounted) setState(() => _visible = false);
    });
  }

  void _focus(Offset local, Size size) {
    final point = Offset(
      (local.dx / size.width).clamp(0, 1),
      (local.dy / size.height).clamp(0, 1),
    );
    setState(() {
      _point = point;
      _visible = true;
    });
    _keepVisible();
    unawaited(probe.focusAt(point.dx, point.dy));
  }

  bool get _inverted => widget.turns == 2;
  Color get _ink => nightColor(context, Colors.white, const Color(0xFFEF9A9A));
  Color get _accent =>
      nightColor(context, Colors.amber, const Color(0xFFD32F2F));
  BoxDecoration get _pill => BoxDecoration(
    color: nightColor(
      context,
      const Color(0x99000000),
      const Color(0xCC1A0404),
    ),
    borderRadius: BorderRadius.circular(24),
    border: Border.all(width: .8, color: _ink.withValues(alpha: .55)),
  );

  Widget _small(Widget child) => Align(
    alignment: _inverted ? Alignment.bottomLeft : Alignment.topRight,
    child: FractionallySizedBox(
      widthFactor: .32,
      heightFactor: .32,
      child: child,
    ),
  );

  Widget _texture(RearProbeData data) {
    // SurfaceTexture already orients the pixels in the portrait display.
    final calibrating = probe.rearMain && widget.calibratingGuide;
    final display = dualGuideDisplayPosition(widget.guidePos, probe.zoom);
    final color = calibrating
        ? _accent
        : nightColor(
            context,
            Colors.white.withValues(alpha: .88),
            const Color(0xFFD32F2F),
          );
    final texture = Stack(
      fit: StackFit.expand,
      children: [
        Texture(textureId: data['texture'] as int),
        if (widget.showCenterGuide)
          IgnorePointer(
            key: const ValueKey('dual-center-guide'),
            child: ClipRect(
              child: Opacity(
                opacity: display.clipped ? 0.45 : 1,
                child: CustomPaint(
                  painter: _CenterGuidePainter(color, display.pos, calibrating),
                ),
              ),
            ),
          ),
      ],
    );
    return Center(
      child: AspectRatio(
        aspectRatio: _aspect(data),
        child: probe.rearMain
            ? LayoutBuilder(
                builder: (context, bounds) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: calibrating ? null : widget.onTogglePureView,
                  onTapUp: calibrating || !widget.tapToFocusEnabled
                      ? null
                      : (d) => _focus(d.localPosition, bounds.biggest),
                  onPanStart: calibrating
                      ? (_) {
                          _dragPos = widget.guidePos;
                          widget.onGuideDraggingChanged?.call(true);
                        }
                      : null,
                  onPanUpdate: calibrating
                      ? (d) {
                          final pos = applyDualGuideDrag(
                            _dragPos ?? widget.guidePos,
                            d.delta,
                            bounds.biggest,
                            probe.zoom,
                          );
                          _dragPos = pos;
                          widget.onGuidePosChanged?.call(pos);
                        }
                      : null,
                  onPanEnd: calibrating ? (_) => _commit() : null,
                  onPanCancel: calibrating ? _commit : null,
                  child: texture,
                ),
              )
            : texture,
      ),
    );
  }

  double _aspect(RearProbeData data) {
    final w = data['width'] as int, h = data['height'] as int;
    return (data['turns'] as int).isOdd ? h / w : w / h;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: probe,
    builder: (context, _) {
      final data = probe.info;
      final rear = probe.rearMain;
      final l = AppStrings.of(context);
      return Stack(
        fit: StackFit.expand,
        children: [
          if (rear) _texture(data!) else widget.thermal,
          if (rear && _point != null) _focusLayer(data!, _point!, l),
          if (rear)
            _small(_pip(widget.thermal))
          else if (data != null)
            _small(
              probe.firstMs == null
                  ? IgnorePointer(child: _texture(data))
                  : _pip(_texture(data)),
            ),
          if (data != null &&
              probe.firstMs != null &&
              (widget.controls || widget.calibratingGuide))
            _zoomPill(l),
          if (probe.evIndex != 0 && !_visible) _badge(l),
        ],
      );
    },
  );

  Widget _zoomPill(AppStrings l) {
    final mode = l.text(probe.zoomMode);
    return Align(
      alignment: _inverted ? Alignment.topCenter : Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Container(
          key: const ValueKey('dual-zoom-pill'),
          decoration: _pill,
          height: 29,
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            textDirection: _inverted ? TextDirection.rtl : TextDirection.ltr,
            children: [
              for (final z in probe.zoomSteps)
                Semantics(
                  button: true,
                  selected: probe.zoom == z,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => probe.setZoom(z),
                    child: Container(
                      width: 36,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(18),
                        color: probe.zoom == z ? _accent : null,
                      ),
                      child: RotatedBox(
                        quarterTurns: widget.turns,
                        child: Text(
                          '$z×',
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 10.5,
                            color: probe.zoom == z ? Colors.black : _ink,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (probe.zoom > 1)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: RotatedBox(
                    quarterTurns: widget.turns,
                    child: Text(
                      mode,
                      style: TextStyle(
                        fontSize: widget.turns.isOdd && !l.isZh ? 7.4 : 9.5,
                        color: _ink,
                      ),
                      textScaler: TextScaler.noScaling,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _badge(AppStrings l) => Align(
    alignment: _inverted ? Alignment.centerRight : Alignment.centerLeft,
    child: Padding(
      padding: const EdgeInsets.all(8),
      child: RotatedBox(
        quarterTurns: widget.turns,
        child: Tooltip(
          message: l.text('Reset exposure'),
          child: GestureDetector(
            key: const ValueKey('dual-ev-badge'),
            onTap: probe.resetEv,
            child: Container(
              decoration: _pill,
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
              child: Text(
                '☀ ${probe.exposureLabel}',
                style: TextStyle(fontSize: 11, color: _ink),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  // Rotate only the controls. Convert the point from the letterboxed preview
  // to the rotated overlay's local coordinates, never to the camera's UI axes.
  Widget _focusLayer(RearProbeData data, Offset p, AppStrings l) =>
      LayoutBuilder(
        builder: (context, bounds) {
          final viewport = bounds.biggest;
          final preview = applyBoxFit(
            BoxFit.contain,
            Size(_aspect(data), 1),
            viewport,
          ).destination;
          final x = (viewport.width - preview.width) / 2 + p.dx * preview.width;
          final y =
              (viewport.height - preview.height) / 2 + p.dy * preview.height;
          final point = switch (widget.turns) {
            1 => Offset(y, viewport.width - x),
            2 => Offset(viewport.width - x, viewport.height - y),
            3 => Offset(viewport.height - y, x),
            _ => Offset(x, y),
          };
          final size = widget.turns.isOdd ? viewport.flipped : viewport;
          // In visual coordinates keep the EV track out of the shutter strip,
          // PiP. Try both sides before moving along the edge.
          final sideways = widget.turns.isOdd;
          final left = widget.turns == 3 ? 44.0 : 4.0;
          final right = size.width - (widget.turns == 1 ? 44 : 4);
          const top = 4.0;
          final bottom = size.height - (sideways ? 4 : 44);
          final h = math.min(154.0, math.max(0.0, bottom - top));
          final pip = switch (widget.turns) {
            1 => Alignment.topLeft,
            3 => Alignment.bottomRight,
            _ => Alignment.topRight,
          }.inscribe(size * .32, Offset.zero & size);
          Rect track(double x) => Rect.fromLTWH(
            x.clamp(left, math.max(left, right - 48)),
            (point.dy - h / 2).clamp(top, math.max(top, bottom - h)),
            48,
            h,
          );
          final candidates = [
            track(point.dx + 34),
            track(point.dx - 82),
            track(size.width / 2 - 24),
          ];
          final frame = Rect.fromCenter(center: point, width: 56, height: 56);
          final slider = candidates.firstWhere(
            (rect) => !rect.overlaps(pip) && !rect.overlaps(frame),
            orElse: () => candidates.firstWhere(
              (rect) => !rect.overlaps(pip),
              orElse: () => candidates.last,
            ),
          );
          return IgnorePointer(
            ignoring: !_visible,
            child: AnimatedOpacity(
              key: const ValueKey('dual-focus-ev-overlay'),
              duration: const Duration(milliseconds: 160),
              opacity: _visible ? 1 : 0,
              onEnd: () {
                if (!_visible && mounted) setState(() => _point = null);
              },
              child: RotatedBox(
                quarterTurns: widget.turns,
                child: Stack(
                  children: [
                    Positioned(
                      left: (point.dx - 28).clamp(
                        0,
                        math.max(0.0, size.width - 56),
                      ),
                      top: (point.dy - 28).clamp(
                        0,
                        math.max(0.0, size.height - 56),
                      ),
                      child: IgnorePointer(
                        child: Container(
                          width: 56,
                          height: 56,
                          decoration: BoxDecoration(
                            border: Border.all(color: _accent, width: 1.4),
                          ),
                        ),
                      ),
                    ),
                    if (probe.supportsEv && h >= 64)
                      Positioned.fromRect(rect: slider, child: _evControl(l)),
                  ],
                ),
              ),
            ),
          );
        },
      );

  Widget _evControl(AppStrings l) => DecoratedBox(
    decoration: _pill,
    child: Column(
      children: [
        Tooltip(
          message: l.text('Reset exposure'),
          child: GestureDetector(
            key: const ValueKey('dual-ev-reset'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              _keepVisible();
              probe.resetEv();
            },
            child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                children: [
                  Icon(Icons.wb_sunny_outlined, color: _accent, size: 16),
                  Text(
                    probe.exposureLabel,
                    style: TextStyle(color: _ink, fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: RotatedBox(
            quarterTurns: 3,
            child: Slider(
              min: probe.evMin.toDouble(),
              max: probe.evMax.toDouble(),
              divisions: probe.evMax - probe.evMin,
              value: probe.evIndex.toDouble(),
              activeColor: _accent,
              inactiveColor: _ink.withValues(alpha: .6),
              onChangeStart: (_) {
                _draggingEv = true;
                _fade?.cancel();
              },
              onChanged: (value) {
                if (!_draggingEv) _keepVisible();
                probe.setEv(value.round());
              },
              onChangeEnd: (_) {
                _draggingEv = false;
                _keepVisible();
              },
            ),
          ),
        ),
      ],
    ),
  );
}

class _CenterGuidePainter extends CustomPainter {
  const _CenterGuidePainter(this.color, this.pos, this.calibrating);
  final Offset pos;
  final bool calibrating;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromCenter(
      center: Offset(pos.dx * size.width, pos.dy * size.height),
      width: (size.shortestSide * .18).clamp(16, 104),
      height: (size.shortestSide * .18).clamp(16, 104),
    );
    final paint = Paint()..style = PaintingStyle.stroke;
    for (final stroke in [
      (Colors.black54, size.shortestSide < 180 ? 1.8 : 2.4),
      (
        color,
        calibrating
            ? 1.8
            : size.shortestSide < 180
            ? 1.0
            : 1.2,
      ),
    ]) {
      paint
        ..color = stroke.$1
        ..strokeWidth = stroke.$2;
      for (int i = 0; i < 4; i++) {
        canvas.drawArc(
          rect,
          (10 + 90 * i) * math.pi / 180,
          70 * math.pi / 180,
          false,
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_CenterGuidePainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.pos != pos ||
      oldDelegate.calibrating != calibrating;
}
